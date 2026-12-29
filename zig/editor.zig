//! One immutable workspace snapshot per change. Only follow explicit imports.
const std = @import("std");
const infer = @import("infer.zig");
const analysis = @import("analysis.zig");
const parser = @import("parser.zig");
const eq = @import("value.zig").eq;
const Allocator = std.mem.Allocator;
const Text = []const u8;
const path = std.fs.path;
const windows = @import("builtin").os.tag == .windows;
pub const Position = struct { line: usize, character: usize };
pub const Range = struct { start: Position, end: Position };
pub const Document = struct {
    uri: Text,
    path: Text,
    source: Text,
    index: analysis.Index,
    version: ?i64 = null,
    complete: bool = true,
    entry: bool = false,
    tree: ?*const parser.Node = null,
    /// The tree, or what can be read of an unfinished text.
    hints: ?*const parser.Node = null,
    library: bool = true,
    revision: usize = 0,
    inferred: infer.Type = .{},
    issue: ?infer.Issue = null,
    semantic: usize = 0,
    candidates: []const Text = &.{},
    reuse_candidates: bool = false,
    selected: ?Text = null,
    problem: ?parser.Diagnostic = null,
    links: ?[]?usize = null,
};

pub fn utf16Units(b: u8) u32 {
    return if (b >= 0xf0) 2 else @intFromBool(b & 0xc0 != 0x80);
}

pub fn position(source: Text, byte: usize) Position {
    var result = Position{ .line = 0, .character = 0 };
    for (source[0..@min(source.len, byte)]) |b| {
        if (b == '\n') {
            result.line += 1;
            result.character = 0;
        } else if (b != '\r') result.character += utf16Units(b);
    }
    return result;
}
pub fn range(source: Text, start: usize, end: usize) Range {
    return .{ .start = position(source, start), .end = position(source, end) };
}

fn locate(source: Text, line: usize, character: usize, utf16: bool) usize {
    var i: usize = 0;
    for (0..line) |_| i = (std.mem.findScalarPos(u8, source, i, '\n') orelse return source.len) + 1;
    var column: usize = 0;
    while (i < source.len and source[i] != '\n' and source[i] != '\r' and column < character) {
        column += if (utf16 and source[i] >= 0xf0) @as(usize, 2) else 1;
        i += 1;
        while (i < source.len and source[i] & 0xc0 == 0x80) i += 1;
    }
    return i;
}
pub fn offset(source: Text, pos: Position) usize {
    return locate(source, pos.line, pos.character, true);
}
pub fn compilerOffset(source: Text, line: usize, col: usize) usize {
    return locate(source, line -| 1, col -| 1, false);
}

pub fn fromUri(a: Allocator, uri: Text) !Text {
    if (!std.mem.startsWith(u8, uri, "file:///")) return error.InvalidUri;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = if (windows) 8 else 7;
    while (i < uri.len) : (i += 1) {
        var c = uri[i];
        if (c == '%') {
            if (i + 2 >= uri.len) return error.InvalidUri;
            const hi = try std.fmt.charToDigit(uri[i + 1], 16);
            const lo = try std.fmt.charToDigit(uri[i + 2], 16);
            c = hi * 16 + lo;
            i += 2;
        }
        if (c == 0) return error.InvalidUri;
        try out.append(a, if (windows and c == '/') '\\' else c);
    }
    if (!path.isAbsolute(out.items) or !std.unicode.utf8ValidateSlice(out.items)) return error.InvalidUri;
    return out.items;
}
pub fn toUri(a: Allocator, name: Text) !Text {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, if (windows) "file:///" else "file://");
    const hex = "0123456789ABCDEF";
    for (name) |c| {
        if (path.isSep(c)) try out.append(a, '/') else if (std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "-._~:", c) != null) {
            try out.append(a, c);
        } else try out.appendSlice(a, &.{ '%', hex[c / 16], hex[c % 16] });
    }
    return out.items;
}
pub fn canonical(a: Allocator, io: std.Io, name: Text) !Text {
    const dir = std.Io.Dir.cwd();
    return dir.realPathFileAlloc(io, name, a) catch |err| {
        if (err != error.FileNotFound) return err;
        const parent = try dir.realPathFileAlloc(io, path.dirname(name) orelse ".", a);
        return path.join(a, &.{ parent, path.basename(name) });
    };
}
pub fn find(docs: []const Document, name: Text) ?usize {
    for (docs, 0..) |doc, i| if (eq(doc.path, name)) return i;
    return null;
}
pub fn resolve(docs: []const Document, doc: Document, alias: Text) ?usize {
    for (doc.index.imports, 0..) |imp, i| {
        if (!eq(imp.alias, alias)) continue;
        if (doc.links) |links| return links[i];
        // In-memory fixtures can lack a filesystem-backed graph.
        var buf: [8192]u8 = undefined;
        var fba = std.heap.FixedBufferAllocator.init(&buf);
        const a = fba.allocator();
        const dest = path.resolve(a, &.{ path.dirname(doc.path) orelse ".", imp.path }) catch return null;
        for (docs, 0..) |other, j| {
            if (std.mem.eql(u8, dest, other.path)) return j;
            if (other.path.len == dest.len) {
                for (dest, other.path) |l, r| {
                    if (l != r and !(path.isSep(l) and path.isSep(r))) break;
                } else return j;
            }
        }
    }
    return null;
}
pub fn document(a: Allocator, uri: Text, file: Text, source: Text, version: ?i64) !Document {
    var doc = Document{ .uri = uri, .path = file, .source = source, .version = version, .index = try analysis.analyze(a, source) };
    var diag: parser.Diagnostic = .{};
    if (parser.parse(a, source, false, &diag)) |tree| {
        doc.tree = tree;
        doc.entry = true;
        doc.library = false;
    } else |_| {
        var lib: parser.Diagnostic = .{};
        doc.tree = parser.parse(a, source, true, &lib) catch blk: {
            doc.problem = diag;
            doc.complete = false;
            break :blk null;
        };
    }
    doc.links = try a.alloc(?usize, doc.index.imports.len);
    @memset(doc.links.?, null);
    return doc;
}

/// The statements that parse on their own, each in its place. The rest is blank.
/// Only for hints and colours. Never compile or rename it.
fn recover(a: Allocator, source: Text) !?*const parser.Node {
    const text = try a.dupe(u8, source);
    const blank = struct {
        fn out(part: []u8) void {
            for (part) |*c| if (c.* != '\n' and c.* != '\r') {
                c.* = ' ';
            };
        }
    }.out;
    var diag: parser.Diagnostic = .{};
    var value: ?[]u8 = null; // the expression at the end
    var start: usize = 0;
    while (start < text.len) {
        // A statement begins with a name at the margin.
        var end = start;
        while (true) {
            end = (std.mem.findScalarPos(u8, text, end, '\n') orelse text.len - 1) + 1;
            if (end == text.len or ((std.ascii.isAlphabetic(text[end]) or text[end] == '_') and !std.mem.startsWith(u8, text[end..], "end"))) break;
        }
        const form = text[start..end];
        start = end;
        if (parser.parse(a, form, true, &diag)) |tree| {
            if (tree.children.len == 0) continue;
            if (value) |old| blank(old);
            value = null;
        } else |_| if (parser.parse(a, form, false, &diag)) |_| {
            if (value) |old| blank(old);
            value = form;
        } else |_| blank(form);
    }
    return parser.parse(a, text, value == null, &diag) catch null;
}

// Immutable syntax and indexes live across snapshots. Only links, versions
// and the choice of entry belong to the current graph.
pub const Cache = struct {
    const Item = struct { arena: std.heap.ArenaAllocator, doc: Document, used: bool = true, types: ?std.heap.ArenaAllocator = null, deps: []const usize = &.{} };
    items: std.ArrayList(Item) = .empty,
    gpa: Allocator,
    standard: std.StringHashMapUnmanaged(infer.Type) = .empty,
    storage: ?std.heap.ArenaAllocator = null,
    serial: usize = 0,
    next_type: usize = 0,
    fn standardType(c: *Cache, name: Text, source: Text) !infer.Type {
        if (c.standard.get(name)) |ty| return ty;
        if (c.storage == null) c.storage = std.heap.ArenaAllocator.init(c.gpa);
        const a = c.storage.?.allocator();
        const key = try a.dupe(u8, name);
        var diag: parser.Diagnostic = .{};
        var check = infer.Check{ .a = a, .file = key };
        const t = try check.module(try parser.parse(a, source, true, &diag), &.{});
        try c.standard.put(a, key, t);
        return t;
    }

    fn importTypes(c: *Cache, a: Allocator, docs: []const Document, i: usize) ![]infer.Field {
        const imports = docs[i].index.imports;
        const types = try a.alloc(infer.Field, imports.len);
        for (imports, docs[i].links.?, types) |imp, link, *f| {
            f.* = .{ .name = imp.alias, .ty = if (link) |j| docs[j].inferred else .{} };
            if (@import("eval.zig").bundled(imp.path)) |source| f.ty = try c.standardType(imp.path, source);
        }
        return types;
    }

    /// What each name in a document is, also as the files that use it know it.
    pub fn looks(c: *Cache, a: Allocator, docs: []const Document, i: usize) !infer.Looks {
        // The text of a library is known by its name, not by where it is shown.
        const library = for (@import("library.zig").modules) |name| {
            if (eq(@import("eval.zig").bundled(name).?, docs[i].source)) break name;
        } else null;
        var found = infer.Looks{ .file = library orelse docs[i].path };
        for (docs, 0..) |doc, j| {
            const uses = i == j or (if (library) |name| for (doc.index.imports) |imp| {
                if (eq(imp.path, name)) break true;
            } else false else reaches(docs, j, i, 0));
            if (!uses) continue;
            var check = infer.Check{ .a = a, .file = if (i == j) found.file else doc.path, .looks = &found, .steps = 300_000 };
            if (doc.hints) |tree| _ = try check.module(tree, try c.importTypes(a, docs, j));
        }
        return found;
    }
    fn reaches(docs: []const Document, from: usize, to: usize, depth: usize) bool {
        if (from == to) return true;
        if (depth == 8) return false;
        for (docs[from].links.?) |link| if (link) |next| if (reaches(docs, next, to, depth + 1)) return true;
        return false;
    }

    fn inferDoc(c: *Cache, docs: []Document, i: usize, visiting: *[128]bool) anyerror!void {
        const d = &docs[i];
        if (d.semantic != 0 or visiting[i]) return;
        visiting[i] = true;
        defer visiting[i] = false;
        var deps: [128]usize = @splat(0);
        const links = d.links.?;
        if (links.len > 128) return;
        for (links, 0..) |link, k| if (link) |j| {
            try c.inferDoc(docs, j, visiting);
            deps[k] = docs[j].semantic;
        };
        const item = for (c.items.items) |*it| {
            if (it.doc.revision == d.revision) break it;
        } else unreachable;
        if (item.types == null or !std.mem.eql(usize, item.deps, deps[0..links.len])) {
            var arena = std.heap.ArenaAllocator.init(c.gpa);
            errdefer arena.deinit();
            const mem = arena.allocator();
            const imports = try c.importTypes(mem, docs, i);
            var check = infer.Check{ .a = mem, .file = d.path };
            var tree = d.tree;
            if (tree == null) tree = try recover(mem, d.source);
            const result = if (tree) |node| try check.module(node, imports) else infer.Type{};
            const saved = try mem.dupe(usize, deps[0..links.len]);
            if (item.types) |old| old.deinit();
            item.types = arena;
            item.deps = saved;
            c.next_type += 1;
            item.doc.semantic = c.next_type;
            item.doc.inferred = result;
            item.doc.hints = tree;
            item.doc.issue = if (d.tree != null) check.issue else null;
        }
        d.inferred = item.doc.inferred;
        d.hints = item.doc.hints;
        d.issue = item.doc.issue;
        d.semantic = item.doc.semantic;
    }
    pub fn inferAll(c: *Cache, docs: []Document) !void {
        var visiting: [128]bool = @splat(false);
        for (0..docs.len) |i| try c.inferDoc(docs, i, &visiting);
    }
    pub fn sweep(c: *Cache, all: bool) void {
        var i = c.items.items.len;
        while (i > 0) {
            i -= 1;
            const item = &c.items.items[i];
            if (all or !item.used) {
                if (item.types) |types| types.deinit();
                item.arena.deinit();
                _ = c.items.swapRemove(i);
            } else item.used = false;
        }
        if (all) {
            c.items.deinit(c.gpa);
            if (c.storage) |arena| arena.deinit();
        }
    }
    pub fn get(c: *Cache, a: Allocator, uri: Text, file: Text, source: Text, version: ?i64) !Document {
        var doc = for (c.items.items) |*item| {
            if (eq(item.doc.path, file) and eq(item.doc.source, source)) {
                item.used = true;
                break item.doc;
            }
        } else blk: {
            var arena = std.heap.ArenaAllocator.init(c.gpa);
            errdefer arena.deinit();
            const mem = arena.allocator();
            var fresh = try document(mem, "", try mem.dupe(u8, file), try mem.dupe(u8, source), null);
            c.serial += 1;
            fresh.revision = c.serial;
            try c.items.append(c.gpa, .{ .doc = fresh, .arena = arena });
            break :blk fresh;
        };
        doc.semantic = 0;
        doc.inferred = .{};
        doc.hints = null;
        doc.issue = null;
        doc.uri = try a.dupe(u8, uri);
        doc.version = version;
        doc.links = try a.alloc(?usize, doc.index.imports.len);
        @memset(doc.links.?, null);
        return doc;
    }
};

const Workspace = struct {
    cache: *Cache,
    docs: std.ArrayList(Document),
    a: Allocator,
    io: std.Io,
    active: [128]bool = @splat(false),
    fn load(self: *Workspace, parent: Text, imp: Text, root: Text) !usize {
        if (path.isAbsolute(imp) or path.isAbsoluteWindows(imp) or std.mem.findScalar(u8, imp, ':') != null or
            std.mem.findScalar(u8, imp, 0) != null or !std.mem.endsWith(u8, imp, ".slopifc")) return error.InvalidImport;
        const file = try canonical(self.a, self.io, try path.join(self.a, &.{ parent, imp }));
        if (file.len <= root.len or !std.mem.startsWith(u8, file, root) or
            !(path.isSep(root[root.len - 1]) or path.isSep(file[root.len]))) return error.OutsideProject;
        if (find(self.docs.items, file)) |i| return i;
        if (self.docs.items.len >= 128) return error.TooManyDocuments;
        const source = try std.Io.Dir.cwd().readFileAlloc(self.io, file, self.a, .limited(1 << 20));
        if (!std.unicode.utf8ValidateSlice(source)) return error.InvalidEncoding;
        try self.docs.append(self.a, try self.cache.get(self.a, try toUri(self.a, file), file, source, null));
        return self.docs.items.len - 1;
    }
    fn visit(self: *Workspace, id: usize, root: Text, seen: *[128]bool) !void {
        if (self.active[id]) {
            self.docs.items[id].complete = false;
            return;
        }
        if (seen[id]) return;
        self.active[id] = true;
        defer self.active[id] = false;
        seen[id] = true;
        const doc = self.docs.items[id];
        const parent = path.dirname(doc.path) orelse return;
        for (doc.index.imports, 0..) |imp, i| {
            if (std.mem.startsWith(u8, imp.path, "std:")) continue;
            const target = self.load(parent, imp.path, root) catch {
                self.docs.items[id].complete = false;
                continue;
            };
            if (self.docs.items[target].entry) self.docs.items[id].complete = false;
            doc.links.?[i] = target;
            try self.visit(target, root, seen);
        }
    }
};
fn within(root: Text, file: Text) bool {
    return file.len > root.len and std.mem.startsWith(u8, file, root) and (path.isSep(root[root.len - 1]) or path.isSep(file[root.len]));
}

// Test the import closure of a candidate without leaking its modules or
// links into the chosen project. Stop at the nearest matching directory.
fn discover(ws: *Workspace, id: usize, boundary: ?Text, opened: []const Document) ![]const Text {
    const file = opened[id].path;
    var folder = path.dirname(file) orelse return &.{};
    var matches: std.ArrayList(Text) = .empty;
    var remaining: usize = 64;
    var budget: usize = 4096;
    for (0..6) |_| {
        if (boundary) |root| {
            if (!within(root, file) or (!eq(root, folder) and !within(root, folder))) break;
        }
        var dir = std.Io.Dir.cwd().openDir(ws.io, folder, .{ .iterate = true }) catch break;
        defer dir.close(ws.io);
        var walk = try dir.walkSelectively(ws.a);
        defer walk.deinit();
        var paths: std.ArrayList(Text) = .empty;
        for (opened) |d| if (d.entry and eq(path.dirname(d.path) orelse "", folder)) {
            try paths.append(ws.a, d.path);
        };
        while (try walk.next(ws.io)) |e| {
            if (budget == 0) return &.{};
            budget -= 1;
            if (e.kind != .file or !std.mem.endsWith(u8, e.basename, ".slopifc")) continue;
            if (remaining == 0) return &.{};
            remaining -= 1;
            const candidate = try path.join(ws.a, &.{ folder, e.basename });
            if (find(opened, candidate) == null) try paths.append(ws.a, candidate);
        }
        for (paths.items) |candidate| {
            var trial = Workspace{ .a = ws.a, .io = ws.io, .cache = ws.cache, .docs = .empty };
            for (opened) |d| {
                var copy = d;
                copy.links = try ws.a.alloc(?usize, d.index.imports.len);
                @memset(copy.links.?, null);
                try trial.docs.append(ws.a, copy);
            }
            const index = trial.load(folder, path.basename(candidate), folder) catch continue;
            if (!trial.docs.items[index].entry) continue;
            var seen: [128]bool = @splat(false);
            try trial.visit(index, folder, &seen);
            if (seen[id]) try matches.append(ws.a, candidate);
        }
        if (matches.items.len > 0 or boundary == null) break;
        folder = path.dirname(folder) orelse break;
    }
    return matches.items;
}
// Public renames span sibling entries even when only one is being evaluated.
// Copy graph edges so a navigation request cannot change the live project.
pub fn consumers(a: Allocator, io: std.Io, docs: []const Document, id: usize, cache: *Cache, boundary: ?Text) ![]const Document {
    if (!docs[id].complete or !docs[id].library) return docs;
    var ws = Workspace{ .a = a, .io = io, .cache = cache, .docs = .empty };
    try ws.docs.appendSlice(a, docs);
    for (ws.docs.items) |*d| d.links = try a.dupe(?usize, d.links.?);
    const entries = try discover(&ws, id, boundary, docs);
    for (entries) |entry| {
        if (find(ws.docs.items, entry) != null) continue;
        const folder = path.dirname(entry).?;
        const idx = ws.load(folder, path.basename(entry), folder) catch return error.InvalidRename;
        var seen: [128]bool = @splat(false);
        try ws.visit(idx, folder, &seen);
        if (!seen[id]) return error.InvalidRename;
    }
    return ws.docs.items;
}

pub fn sameImports(old: Document, new: Document) bool {
    if (old.entry != new.entry or old.index.imports.len != new.index.imports.len) return false;
    for (old.index.imports, new.index.imports) |a, b| if (!eq(a.path, b.path)) return false;
    return true;
}
pub fn workspace(a: Allocator, io: std.Io, opened: []const Document, cache: *Cache, boundary: ?Text, choices: []const Text) ![]Document {
    if (opened.len > 128) return error.TooManyDocuments;
    var ws = Workspace{ .a = a, .io = io, .docs = .empty, .cache = cache };
    try ws.docs.appendSlice(a, opened);
    var reachable: [128]bool = @splat(false);
    for (opened, 0..) |doc, i| if (doc.entry) {
        try ws.visit(i, path.dirname(doc.path) orelse continue, &reachable);
        ws.docs.items[i].selected = doc.path;
        ws.docs.items[i].candidates = try a.dupe(Text, &.{doc.path});
    };
    for (opened, 0..) |doc, i| {
        if (doc.entry) continue;
        const entries = if (doc.reuse_candidates) doc.candidates else try discover(&ws, i, boundary, opened);
        ws.docs.items[i].candidates = entries;
        var selected: ?Text = if (entries.len == 1) entries[0] else null;
        for (entries) |candidate| {
            if (find(opened, candidate) != null) {
                if (selected != null and !eq(selected.?, candidate)) {
                    selected = null;
                    break;
                }
                selected = candidate;
            }
        }
        outer: for (choices) |choice| for (entries) |candidate| {
            if (eq(choice, candidate)) {
                selected = candidate;
                break :outer;
            }
        };
        if (selected) |choice| {
            const folder = path.dirname(choice).?;
            const entry = try ws.load(folder, path.basename(choice), folder);
            ws.docs.items[i].selected = choice;
            if (reachable[entry]) continue;
            var seen: [128]bool = @splat(false);
            try ws.visit(entry, folder, &seen);
            for (&reachable, seen) |*r, v| r.* = r.* or v;
        } else if (entries.len > 1) ws.docs.items[i].complete = false;
    }
    var visited = reachable;
    for (opened, 0..) |doc, i| if (!visited[i]) {
        try ws.visit(i, path.dirname(doc.path) orelse continue, &visited);
    };
    for (ws.docs.items, 0..) |*doc, i| {
        if (!reachable[i]) doc.complete = false;
        if (doc.entry and doc.version == null and doc.selected == null) {
            var chosen = false;
            for (ws.docs.items[0..opened.len]) |d| if (eq(d.selected orelse "", doc.path)) {
                chosen = true;
                break;
            };
            doc.entry = chosen;
        }
    }
    try cache.inferAll(ws.docs.items);
    return ws.docs.items;
}

test "LSP UTF-16, parser codepoints and escaped paths" {
    const s = "a\r\n😀ç abc";
    const idx = std.mem.find(u8, s, "abc").?;
    try std.testing.expectEqual(idx, offset(s, .{ .line = 1, .character = 4 }));
    try std.testing.expectEqual(idx, compilerOffset(s, 2, 4));
    try std.testing.expectEqual(Position{ .line = 1, .character = 4 }, position(s, idx));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const name = if (windows) "C:\\A #😀%\\b.slopifc" else "/A #😀%/b.slopifc";
    try std.testing.expectEqualStrings(name, try fromUri(a, try toUri(a, name)));
}

test "unfinished statements do not hide the others" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tree = (try recover(a, "a = 1m\nb = f(\n  2,\nc = a.\nfo\nd = [\n  a\n]\n# end\nassemble(\n  x: d\n)\nd.")).?;
    try std.testing.expectEqual(3, tree.children.len);
    try std.testing.expectEqualStrings("d", tree.children[1].value);
    try std.testing.expectEqual(6, tree.children[1].line);
    try std.testing.expectEqual(parser.Kind.call, tree.children[2].kind);
}
