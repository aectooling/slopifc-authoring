//! LSP navigation over the editor snapshot. All offsets before rendering are
//! UTF-8 byte positions. A symbol is identified by its defining document and
//! declaration index, never by a workspace-wide search for its spelling.
const std = @import("std");
const analysis = @import("analysis.zig");
const editor = @import("editor.zig");
const Text = []const u8;
const Allocator = std.mem.Allocator;
const Document = editor.Document;
const Json = std.json.Value;

const Location = struct { uri: Text, range: editor.Range };
// Symbol and reference lists are in source order. Advance through each
// document once instead of re-scanning the whole prefix for every result.
const Cursor = struct {
    doc: Document,
    at: usize = 0,
    pos: editor.Position = .{ .line = 0, .character = 0 },

    fn advance(self: *Cursor, byte: usize) editor.Position {
        if (byte < self.at) return editor.position(self.doc.source, byte);
        const delta = editor.position(self.doc.source[self.at..byte], byte - self.at);
        self.pos.line += delta.line;
        self.pos.character = if (delta.line == 0) self.pos.character + delta.character else delta.character;
        self.at = byte;
        return self.pos;
    }

    fn span(self: *Cursor, start: usize, end: usize) editor.Range {
        const first = self.advance(start);
        return .{ .start = first, .end = self.advance(end) };
    }

    fn loc(self: *Cursor, start: usize, end: usize) Location {
        return .{ .uri = self.doc.uri, .range = self.span(start, end) };
    }
};

const Target = struct {
    doc: usize,
    symbol: usize,

    fn declaration(t: Target, docs: []const Document) analysis.Symbol {
        return docs[t.doc].index.symbols[t.symbol];
    }

    fn matches(t: Target, docs: []const Document, i: usize, r: analysis.Ref) bool {
        if (r.alias) |alias| {
            const decl = t.declaration(docs);
            if (!decl.public or !eq(decl.name, r.name)) return false;
            return editor.resolve(docs, docs[i], alias) == t.doc;
        }
        return i == t.doc and r.target == t.symbol;
    }
};

const Hit = struct { target: Target, start: usize, end: usize };

fn eq(x: Text, y: Text) bool {
    return std.mem.eql(u8, x, y);
}

fn get(obj: Json, key: Text) Json {
    return if (obj == .object) obj.object.get(key) orelse .null else .null;
}

fn string(obj: Json, key: Text) ?Text {
    const v = get(obj, key);
    return if (v == .string) v.string else null;
}

fn json(a: Allocator, value: anytype) !Text {
    return std.json.Stringify.valueAlloc(a, value, .{});
}

fn location(doc: Document, start: usize, end: usize) Location {
    return .{ .uri = doc.uri, .range = editor.range(doc.source, start, end) };
}

fn follow(docs: []const Document, current: usize, r: analysis.Ref) ?Target {
    if (r.alias) |alias| {
        const imported = editor.resolve(docs, docs[current], alias) orelse return null;
        for (docs[imported].index.symbols, 0..) |decl, n| {
            if (decl.public and eq(decl.name, r.name)) return .{ .doc = imported, .symbol = n };
        }
        return null;
    }
    return .{ .doc = current, .symbol = r.target orelse return null };
}

fn hitAt(docs: []const Document, current: usize, offset: usize) ?Hit {
    const doc = docs[current];
    // Also accept the caret immediately after the last identifier character.
    for (doc.index.symbols, 0..) |decl, n| {
        if (decl.start <= offset and offset <= decl.end)
            return .{ .target = .{ .doc = current, .symbol = n }, .start = decl.start, .end = decl.end };
    }
    for (doc.index.refs) |r| {
        if (r.start <= offset and offset <= r.end)
            return .{ .target = follow(docs, current, r) orelse return null, .start = r.start, .end = r.end };
    }
    return null;
}

/// A name inside a bundled library, or its first line without a name. The
/// VS Code extension and the playground show these read-only.
fn library(a: Allocator, path: Text, name: ?Text) !?Text {
    const source = @import("eval.zig").bundled(path) orelse return null;
    var place = editor.Range{ .start = .{ .line = 0, .character = 0 }, .end = .{ .line = 0, .character = 0 } };
    if (name) |wanted| {
        const index = try analysis.analyze(a, source);
        for (index.symbols) |decl| {
            if (!decl.public or !eq(decl.name, wanted)) continue;
            place = editor.range(source, decl.start, decl.end);
            break;
        } else return null;
    }
    const uri = try std.fmt.allocPrint(a, "slopifc-std:/{s}.slopifc", .{path["std:".len..]});
    return try json(a, Location{ .uri = uri, .range = place });
}

fn symbolKind(kind: Text) u8 {
    if (eq(kind, "import")) return 2; // Module
    if (eq(kind, "function")) return 12;
    if (eq(kind, "record")) return 23; // Struct
    return 13; // Variable
}

fn documentSymbols(a: Allocator, doc: Document) !Text {
    const Symbol = struct {
        name: Text,
        detail: Text,
        kind: u8,
        range: editor.Range,
        selectionRange: editor.Range,
    };
    var result: std.ArrayList(Symbol) = .empty;
    var cursor = Cursor{ .doc = doc };
    for (doc.index.symbols) |s| {
        if (eq(s.kind, "parameter")) continue;
        const span = cursor.span(s.start, s.end);
        try result.append(a, .{ .name = s.name, .detail = s.detail, .kind = symbolKind(s.kind), .range = span, .selectionRange = span });
    }
    return json(a, result.items);
}

fn workspaceSymbols(a: Allocator, docs: []const Document, query: Text) !Text {
    const Symbol = struct { name: Text, kind: u8, location: Location };
    var result: std.ArrayList(Symbol) = .empty;
    for (docs) |doc| {
        var cursor = Cursor{ .doc = doc };
        for (doc.index.symbols) |s| {
            if (!s.public or std.ascii.findIgnoreCase(s.name, query) == null) continue;
            try result.append(a, .{ .name = s.name, .kind = symbolKind(s.kind), .location = cursor.loc(s.start, s.end) });
        }
    }
    return json(a, result.items);
}

fn references(a: Allocator, docs: []const Document, target: Target, include_decl: bool) !Text {
    var result: std.ArrayList(Location) = .empty;
    const decl = target.declaration(docs);
    if (include_decl) try result.append(a, location(docs[target.doc], decl.start, decl.end));
    for (docs, 0..) |doc, i| {
        if (i != target.doc and !decl.public) continue;
        var cursor = Cursor{ .doc = doc };
        for (doc.index.refs) |r| {
            if (target.matches(docs, i, r)) try result.append(a, cursor.loc(r.start, r.end));
        }
    }
    return json(a, result.items);
}

pub fn publicTarget(docs: []const Document, i: usize, offset: usize) ?usize {
    const hit = hitAt(docs, i, offset) orelse return null;
    return if (hit.target.declaration(docs).public) hit.target.doc else null;
}

fn editable(docs: []const Document, t: Target) bool {
    const decl = t.declaration(docs);
    // Named arguments aren't simple identifier references. Avoid partial
    // renames until parameter labels at all call sites can be resolved.
    if (eq(decl.kind, "parameter")) return false;
    for (docs, 0..) |doc, i| {
        if (i != t.doc and !decl.public) continue;
        if (!doc.complete) return false;
        if (i != t.doc) {
            var imports_target = false;
            for (doc.index.imports) |imp| {
                if (editor.resolve(docs, doc, imp.alias) == t.doc) {
                    imports_target = true;
                    break;
                }
            }
            if (!imports_target) continue;
        }
        for (doc.index.diagnostics) |d| if (d.severity == 1) return false;
    }
    return true;
}

fn validName(name: Text) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0])) return false;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    return !analysis.isKeyword(name) and !analysis.isBuiltin(name);
}

fn checkCapture(docs: []const Document, t: Target, name: Text) !void {
    const decl = t.declaration(docs);
    const doc = docs[t.doc];
    if (!validName(name)) return error.InvalidRename;
    if (eq(decl.name, name)) return;
    // A rename must not change a top-level binding's export visibility.
    if (!eq(decl.kind, "import") and decl.top_level and
        (decl.name[0] == '_') != (name[0] == '_')) return error.InvalidRename;
    for (doc.index.symbols, 0..) |other, n| {
        if (n == t.symbol or !eq(name, other.name)) continue;
        if (decl.scope_start < other.scope_end and other.scope_start < decl.scope_end)
            return error.InvalidRename;
    }
    // Also avoid silently resolving a formerly missing exported member.
    if (decl.public) {
        for (docs) |owner| {
            for (owner.index.refs) |r| {
                const alias = r.alias orelse continue;
                if (eq(name, r.name) and editor.resolve(docs, owner, alias) == t.doc)
                    return error.InvalidRename;
            }
        }
    }
}

fn rename(a: Allocator, docs: []const Document, target: Target, name: Text) !Text {
    try checkCapture(docs, target, name);
    const Edit = struct { range: editor.Range, newText: Text };
    const Change = struct {
        textDocument: struct { uri: Text, version: ?i64 },
        edits: []const Edit,
    };
    var changes: std.ArrayList(Change) = .empty;
    for (docs, 0..) |doc, i| {
        const decl = target.declaration(docs);
        if (i != target.doc and !decl.public) continue;
        var cursor = Cursor{ .doc = doc };
        var edits: std.ArrayList(Edit) = .empty;
        if (i == target.doc) {
            try edits.append(a, .{ .range = cursor.span(decl.start, decl.end), .newText = name });
        }
        for (doc.index.refs) |r| {
            if (!target.matches(docs, i, r)) continue;
            try edits.append(a, .{ .range = cursor.span(r.start, r.end), .newText = name });
        }
        if (edits.items.len == 0) continue;
        try changes.append(a, .{ .textDocument = .{ .uri = doc.uri, .version = doc.version }, .edits = edits.items });
    }
    return json(a, .{ .documentChanges = changes.items });
}

pub fn respond(a: Allocator, method: Text, docs: []const Document, current: usize, offset: usize, params: Json) !?Text {
    if (eq(method, "workspace/symbol")) return try workspaceSymbols(a, docs, string(params, "query") orelse "");
    if (current >= docs.len) return null;
    if (eq(method, "textDocument/documentSymbol")) return try documentSymbols(a, docs[current]);
    if (eq(method, "textDocument/definition")) {
        for (docs[current].index.imports) |imp| {
            if (imp.path_start <= offset and offset < imp.path_end) {
                const dest = editor.resolve(docs, docs[current], imp.alias) orelse return library(a, imp.path, null);
                return try json(a, location(docs[dest], 0, 0));
            }
        }
        for (docs[current].index.refs) |r| {
            if (r.alias == null or offset < r.start or offset > r.end) continue;
            for (docs[current].index.imports) |imp| {
                if (eq(imp.alias, r.alias.?) and std.mem.startsWith(u8, imp.path, "std:")) return library(a, imp.path, r.name);
            }
        }
    }
    const hit = hitAt(docs, current, offset) orelse {
        if (eq(method, "textDocument/references")) return "[]";
        if (eq(method, "textDocument/rename")) return error.InvalidRename;
        return null;
    };
    const t = hit.target;
    const decl = t.declaration(docs);
    if (eq(method, "textDocument/definition")) return try json(a, location(docs[t.doc], decl.start, decl.end));
    if (eq(method, "textDocument/references")) {
        const include = get(get(params, "context"), "includeDeclaration");
        return try references(a, docs, t, include == .bool and include.bool);
    }
    if (eq(method, "textDocument/prepareRename")) {
        if (!editable(docs, t)) return null;
        // Projects that are not open can use a public name too.
        const shared: ?Text = if (decl.public and docs[t.doc].library) docs[t.doc].uri else null;
        return try json(a, .{ .range = editor.range(docs[current].source, hit.start, hit.end), .placeholder = decl.name, .shared = shared });
    }
    if (eq(method, "textDocument/rename")) {
        if (!editable(docs, t)) return error.InvalidRename;
        return try rename(a, docs, t, string(params, "newName") orelse return error.InvalidRename);
    }
    return null;
}

fn sample(a: Allocator, filename: Text, source: Text) !Document {
    const path = try std.fmt.allocPrint(a, "C:/navigation/{s}.slopifc", .{filename});
    return .{
        .source = source,
        .path = path,
        .uri = try std.fmt.allocPrint(a, "file:///{s}", .{path}),
        .index = try analysis.analyze(a, source),
    };
}

fn parsed(a: Allocator, text: Text) !Json {
    return std.json.parseFromSliceLeaky(Json, a, text, .{});
}

test "qualified navigation distinguishes two aliases and an unrelated name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "import \"./grid.slopifc\" as d\nimport \"./other.slopifc\" as o\npair = (\"\u{1f3e0}\", d.span, o.span)\npair\n";
    const docs = [_]Document{
        try sample(a, "grid", "span = 3m\nwidth = span + 5m\n"),
        try sample(a, "other", "span = 1m\n"),
        try sample(a, "house", src),
    };
    const off = std.mem.find(u8, src, "d.span").? + 3;
    const module = try parsed(a, (try respond(a, "textDocument/definition", &docs, 2, 10, .null)).?);
    try std.testing.expectEqualStrings(docs[0].uri, module.object.get("uri").?.string);
    const definition = try parsed(a, (try respond(a, "textDocument/definition", &docs, 2, off, .null)).?);
    try std.testing.expectEqualStrings(docs[0].uri, definition.object.get("uri").?.string);
    const context = try parsed(a, "{\"context\":{\"includeDeclaration\":true}}");
    const refs = try parsed(a, (try respond(a, "textDocument/references", &docs, 2, off, context)).?);
    try std.testing.expectEqual(@as(usize, 3), refs.array.items.len);
    const first_ref = refs.array.items[1].object.get("range").?.object.get("start").?.object;
    try std.testing.expectEqual(@as(i64, 1), first_ref.get("line").?.integer);
    try std.testing.expectEqual(@as(i64, 8), first_ref.get("character").?.integer);
    const no_decl = try parsed(a, (try respond(a, "textDocument/references", &docs, 0, 1, .null)).?);
    try std.testing.expectEqual(@as(usize, 2), no_decl.array.items.len);
    const prepare = try parsed(a, (try respond(a, "textDocument/prepareRename", &docs, 2, off, .null)).?);
    try std.testing.expectEqualStrings("span", prepare.object.get("placeholder").?.string);
    const here = prepare.object.get("range").?.object.get("start").?.object;
    try std.testing.expectEqual(@as(i64, 2), here.get("line").?.integer);
    try std.testing.expectEqual(@as(i64, 16), here.get("character").?.integer);
}

test "versioned rename edits only the bound tokens and rejects unsafe names" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "import \"./grid.slopifc\" as d\nspan = d.span\n# d.span\n(span, \"d.span\")\n";
    var docs = [_]Document{
        try sample(a, "grid", "span = 3m\nwidth = span + 5m\n"),
        try sample(a, "house", src),
    };
    docs[1].version = 9;
    const params = try parsed(a, "{\"newName\":\"distance\"}");
    const offset = std.mem.find(u8, src, "d.span").? + 3;
    const edit = try parsed(a, (try respond(a, "textDocument/rename", &docs, 1, offset, params)).?);
    const changes = edit.object.get("documentChanges").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), changes.len);
    try std.testing.expectEqual(@as(usize, 2), changes[0].object.get("edits").?.array.items.len);
    try std.testing.expectEqual(@as(usize, 1), changes[1].object.get("edits").?.array.items.len);
    try std.testing.expectEqual(@as(i64, 9), changes[1].object.get("textDocument").?.object.get("version").?.integer);
    for ([_]Text{ "width", "1st", "do", "_hidden", "level", "a.b", "" }) |bad| {
        const invalid = try parsed(a, try json(a, .{ .newName = bad }));
        try std.testing.expectError(error.InvalidRename, respond(a, "textDocument/rename", &docs, 0, 1, invalid));
    }
    docs[1].complete = false;
    try std.testing.expect((try respond(a, "textDocument/prepareRename", &docs, 0, 1, .null)) == null);
    try std.testing.expectError(error.InvalidRename, respond(a, "textDocument/rename", &docs, 0, 1, params));
}

test "symbol lists filter private and local names from workspace search" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const docs = [_]Document{try sample(a, "grid", "_span = 3m\nclearSpan = _span + 1m\nother = 1\n")};
    const symbols = try parsed(a, (try respond(a, "textDocument/documentSymbol", &docs, 0, 0, .null)).?);
    try std.testing.expectEqual(@as(usize, 3), symbols.array.items.len);
    const params = try parsed(a, "{\"query\":\"SPAN\"}");
    const workspace = try parsed(a, (try respond(a, "workspace/symbol", &docs, docs.len, 0, params)).?);
    try std.testing.expectEqual(@as(usize, 1), workspace.array.items.len);
    try std.testing.expectEqualStrings("clearSpan", workspace.array.items[0].object.get("name").?.string);
}

test "aliases are file local and parameters still allow definition lookup" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "import \"./grid.slopifc\" as axes\nshift = amount -> axes.span + amount\nshift(amount: 1m)\n";
    const docs = [_]Document{
        try sample(a, "grid", "span = 3m\n"),
        try sample(a, "house", src),
    };
    const param = std.mem.find(u8, src, "+ amount").? + 3;
    const definition = (try respond(a, "textDocument/definition", &docs, 1, param, .null)).?;
    try std.testing.expectEqualStrings(docs[1].uri, (try parsed(a, definition)).object.get("uri").?.string);
    try std.testing.expect((try respond(a, "textDocument/prepareRename", &docs, 1, param, .null)) == null);
    const alias = std.mem.find(u8, src, "axes.span").? + 1;
    const reserved = try parsed(a, "{\"newName\":\"grid\"}");
    try std.testing.expectError(error.InvalidRename, respond(a, "textDocument/rename", &docs, 1, alias, reserved));
    const params = try parsed(a, "{\"newName\":\"datums\"}");
    const edit = try parsed(a, (try respond(a, "textDocument/rename", &docs, 1, alias, params)).?);
    const changes = edit.object.get("documentChanges").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), changes.len);
    try std.testing.expectEqual(@as(usize, 2), changes[0].object.get("edits").?.array.items.len);
}

test "definitions lead into the bundled libraries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "import \"std:roofs\" as roofs\nroof = roofs.gable\nodd = roofs.missing\n";
    const docs = [_]Document{try sample(a, "house", src)};
    for ([_]Text{ "std:roofs", "gable" }, 0..) |needle, i| {
        const at = std.mem.find(u8, src, needle).? + 1;
        const place = try parsed(a, (try respond(a, "textDocument/definition", &docs, 0, at, .null)).?);
        try std.testing.expectEqualStrings("slopifc-std:/roofs.slopifc", place.object.get("uri").?.string);
        const line = place.object.get("range").?.object.get("start").?.object.get("line").?.integer;
        try std.testing.expect((line > 0) == (i == 1));
    }
    const missing = std.mem.find(u8, src, "missing").? + 1;
    try std.testing.expect(try respond(a, "textDocument/definition", &docs, 0, missing, .null) == null);
}

test "renaming a captured binding cannot shadow a parameter" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "offset = 1m\nshift = delta -> offset + delta\nshift(3m)\n";
    const docs = [_]Document{try sample(a, "house", src)};
    const params = try parsed(a, "{\"newName\":\"delta\"}");
    try std.testing.expectError(error.InvalidRename, respond(a, "textDocument/rename", &docs, 0, 1, params));
    const offset = std.mem.find(u8, src, "offset +").? + 1;
    const refs = try parsed(a, (try respond(a, "textDocument/references", &docs, 0, offset, .null)).?);
    try std.testing.expectEqual(@as(usize, 1), refs.array.items.len);
}
