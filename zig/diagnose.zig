//! Editor diagnostics use the same in-memory module graph as the compiler.
//! Stop at input validation: this module never opens a native IFC model.
const std = @import("std");
const editor = @import("editor.zig");
const parser = @import("parser.zig");
const eval = @import("eval.zig");
const Text = []const u8;
const Allocator = std.mem.Allocator;
const Document = editor.Document;

pub const Finding = struct {
    range: editor.Range,
    code: Text,
    message: Text,
    severity: u8,
    source: Text = "slopifc",
};

const List = std.ArrayList(Finding);

fn add(a: Allocator, list: *List, finding: Finding) !void {
    // The same library can be reached by several entries. Prefer the first
    // local error at an offset while preserving independent warnings there.
    for (list.items) |old| {
        if (!std.meta.eql(old.range.start, finding.range.start)) continue;
        if (old.severity == 1 and finding.severity == 1) return;
        if (std.mem.eql(u8, old.code, finding.code) and std.mem.eql(u8, old.message, finding.message)) return;
    }
    try list.append(a, finding);
}

fn at(source: Text, line: usize, column: usize) editor.Range {
    const start = editor.compilerOffset(source, line, column);
    if (start < source.len and std.ascii.isDigit(source[start])) {
        const units = @import("units.zig");
        return editor.range(source, start, units.suffixEnd(source, units.suffixStart(source, start)));
    }
    var end = start;
    while (end < source.len and (std.ascii.isAlphanumeric(source[end]) or source[end] == '_')) end += 1;
    if (end == start and start < source.len and source[start] != '\n' and source[start] != '\r')
        end = @min(source.len, start + (std.unicode.utf8ByteSequenceLength(source[start]) catch 1));
    return editor.range(source, start, end);
}

const Location = struct { doc: usize, range: editor.Range };

fn finalCall(a: Allocator, docs: []const Document, i: usize) Location {
    const source = docs[i].source;
    var diagnostic: parser.Diagnostic = .{};
    const tree = parser.parse(a, source, false, &diagnostic) catch return .{ .doc = i, .range = at(source, 1, 1) };
    var node = tree.children[tree.children.len - 1];
    if (node.kind == .binary and std.mem.eql(u8, node.value, "|>")) node = node.children[node.children.len - 1];
    return .{ .doc = i, .range = at(source, node.line, node.column) };
}

fn locate(a: Allocator, docs: []const Document, entry: usize, diag: eval.Diagnostic) Location {
    if (editor.find(docs, diag.file)) |i| return .{ .doc = i, .range = at(docs[i].source, diag.line, diag.column) };
    return finalCall(a, docs, entry);
}

fn checkEntry(a: Allocator, scratch: Allocator, io: std.Io, docs: []const Document, entry: usize, overlays: []const eval.Overlay, lists: []List) !void {
    const file = docs[entry].path;
    var diagnostic: eval.Diagnostic = .{};
    const evaluated = eval.evaluateWithOverlays(scratch, io, file, &diagnostic, overlays) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        const where = locate(scratch, docs, entry, diagnostic);
        const message = if (diagnostic.message.len == 0) @errorName(err) else diagnostic.message;
        var code: Text = if (err == error.Syntax) "E_SYNTAX" else "E_EVAL";
        for ([_]Text{ "E_FRAME", "E_PATH", "E_CAPABILITY" }) |tag| if (std.mem.startsWith(u8, message, tag)) {
            code = tag;
        };
        if (docs[entry].issue != null or docs[where.doc].issue != null) {
            const issue = docs[entry].issue orelse docs[where.doc].issue.?;
            if (std.mem.eql(u8, issue.file, diagnostic.file) and issue.node.line == diagnostic.line and issue.node.column == diagnostic.column) code = "E_DIMENSION";
        }
        return add(a, &lists[where.doc], .{ .range = where.range, .severity = 1, .code = code, .message = try a.dupe(u8, message) });
    };
    const root = @import("coordinates.zig").unwrap(evaluated);
    if (root == .map or root == .record) {
        _ = @import("assembly.zig").resolveWith(scratch, evaluated, &diagnostic, null) catch |err| {
            if (err == error.OutOfMemory) return err;
            const where = locate(scratch, docs, entry, diagnostic);
            try add(a, &lists[where.doc], .{ .range = where.range, .severity = 1, .code = "E_ASSEMBLY", .message = try a.dupe(u8, diagnostic.message) });
        };
    }
    for (diagnostic.warnings.items) |w| {
        const i = editor.find(docs, w.file) orelse continue;
        // Mark the whole entry, up to its comma or bracket.
        const source = docs[i].source;
        const start = editor.compilerOffset(source, w.line, w.column);
        var end = start;
        var depth: usize = 0;
        for (docs[i].index.tokens) |token| {
            if (token.start < start) continue;
            if (token.is("(") or token.is("[") or token.is("{")) depth += 1;
            if (token.is(")") or token.is("]") or token.is("}")) {
                if (depth == 0) break;
                depth -= 1;
            } else if (depth == 0 and (token.is(",") or token.tag == .eol)) break;
            end = token.end;
        }
        try add(a, &lists[i], .{ .range = editor.range(source, start, end), .severity = 2, .code = "W_ORDER", .message = try a.dupe(u8, w.message) });
    }
}

pub fn check(a: Allocator, io: std.Io, docs: []const Document) ![]const []const Finding {
    var count: usize = 0;
    return incremental(a, io, docs, &.{}, try a.alloc(Checked, docs.len), &count);
}

const Issue = struct { path: Text, finding: Finding };
pub const Checked = struct {
    revisions: []const usize = &.{},
    issues: []const Issue = &.{},
};
fn dependencies(docs: []const Document, i: usize, seen: *[128]bool, revisions: *std.ArrayList(usize), a: Allocator) !void {
    if (seen[i]) return;
    seen[i] = true;
    try revisions.append(a, docs[i].revision);
    for (docs[i].links orelse return) |link| {
        try revisions.append(a, if (link) |j| docs[j].revision else 0);
        if (link) |j| try dependencies(docs, j, seen, revisions, a);
    }
}
pub fn incremental(a: Allocator, io: std.Io, docs: []const Document, previous: []const Checked, checked: []Checked, evaluated: *usize) ![]const []const Finding {
    @memset(checked, .{});
    const lists = try a.alloc(List, docs.len);
    const overlays = try a.alloc(eval.Overlay, docs.len);
    for (docs, lists, overlays) |doc, *list, *overlay| {
        list.* = .empty;
        overlay.* = .{ .path = doc.path, .source = doc.source, .tree = doc.tree, .library = doc.library, .inferred = if (doc.semantic != 0) doc.inferred else null, .issue = doc.issue };
        if (doc.problem) |p| try add(a, list, .{ .range = at(doc.source, p.line, p.column), .code = "E_SYNTAX", .message = p.message, .severity = 1 });
        for (doc.index.diagnostics) |d| try add(a, list, .{ .range = editor.range(doc.source, d.start, d.end), .code = d.code, .message = d.message, .severity = d.severity });
    }
    // Free each entry's parsed modules and evaluated values before the next.
    // Only the small diagnostic messages belong to the snapshot's arena.
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    for (docs, 0..) |doc, i| {
        if (!doc.entry or doc.problem != null) continue;
        var seen: [128]bool = @splat(false);
        var rev: std.ArrayList(usize) = .empty;
        try dependencies(docs, i, &seen, &rev, a);
        checked[i].revisions = rev.items;
        for (previous) |saved| {
            if (!doc.complete or !std.mem.eql(usize, saved.revisions, rev.items)) continue;
            const issues = try a.dupe(Issue, saved.issues);
            for (issues) |*issue| {
                issue.path = docs[editor.find(docs, issue.path) orelse break].path;
                issue.finding.message = try a.dupe(u8, issue.finding.message);
            } else checked[i].issues = issues;
            if (checked[i].issues.len < issues.len) continue;
            break;
        } else {
            evaluated.* += 1;
            const own = try scratch.allocator().alloc(List, docs.len);
            @memset(own, .empty);
            try checkEntry(a, scratch.allocator(), io, docs, i, overlays, own);
            var issues: std.ArrayList(Issue) = .empty;
            for (own, docs) |list, d| for (list.items) |finding| try issues.append(a, .{ .path = d.path, .finding = finding });
            checked[i].issues = issues.items;
        }
        for (checked[i].issues) |issue| try add(a, &lists[editor.find(docs, issue.path).?], issue.finding);
        _ = scratch.reset(.retain_capacity);
    }
    for (docs) |doc| if (doc.issue) |issue| {
        const target = editor.find(docs, issue.file) orelse continue;
        try add(a, &lists[target], .{ .range = at(docs[target].source, issue.node.line, issue.node.column), .code = "E_DIMENSION", .severity = 1, .message = issue.message });
    };
    const result = try a.alloc([]const Finding, docs.len);
    for (result, lists) |*out, list| out.* = list.items;
    return result;
}

fn sample(a: Allocator, path: Text, source: Text, entry: bool) !Document {
    return .{
        .path = path,
        .uri = try std.fmt.allocPrint(a, "file:///{s}", .{path}),
        .source = source,
        .entry = entry,
        .index = try @import("analysis.zig").analyze(a, source),
    };
}

test "the same unsaved library error reaches its own UTF-16 span once" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    const entry = "import \"./grid.slopifc\" as d\nd.height";
    const grid = "height = (\"\u{1f3e0}\", 1m + 1deg)";
    const docs = [_]Document{
        try sample(a, try std.Io.Dir.path.join(a, &.{ dir, "one.slopifc" }), entry, true),
        try sample(a, try std.Io.Dir.path.join(a, &.{ dir, "two.slopifc" }), entry, true),
        try sample(a, try std.Io.Dir.path.join(a, &.{ dir, "grid.slopifc" }), grid, false),
    };
    const result = try check(a, io, &docs);
    try std.testing.expectEqual(@as(usize, 3), result.len);
    try std.testing.expectEqual(@as(usize, 0), result[0].len + result[1].len);
    try std.testing.expectEqual(@as(usize, 1), result[2].len);
    const issue = result[2][0];
    try std.testing.expectEqualStrings("E_EVAL", issue.code);
    const plus = std.mem.findScalar(u8, grid, '+').?;
    try std.testing.expectEqualDeep(editor.range(grid, plus, plus + 1), issue.range);
}

test "order warnings include a quoted label and stop before comments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const label = "\"C,D\": 1m";
    const src = "axes = grid(\"G\", x: {A: 0m, B: 2m, " ++ label ++ " # (\n}, y: {E: 0m, F: 1m})\naxes.at(\"A\", \"E\")";
    const doc = try sample(a, try editor.canonical(a, std.testing.io, "grid.slopifc"), src, true);
    const findings = (try check(a, std.testing.io, &.{doc}))[0];
    try std.testing.expectEqual(1, findings.len);
    const start = std.mem.find(u8, src, label).?;
    try std.testing.expectEqualDeep(editor.range(src, start, start + label.len), findings[0].range);
}

test "syntax and index findings survive independently of an entry" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const src = "_unused = 1m\nx = @";
    var doc = try sample(a, "lib.slopifc", src, false);
    doc.problem = .{ .line = 2, .column = 5, .message = "invalid character" };
    const results = try check(a, std.testing.io, &.{doc});
    try std.testing.expectEqual(@as(usize, 2), results[0].len);
    try std.testing.expectEqualStrings("E_SYNTAX", results[0][0].code);
    try std.testing.expectEqualStrings("W_UNUSED", results[0][1].code);
}

test "material and wall composition errors describe the fix before export" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const io = std.testing.io;
    const path = try editor.canonical(a, io, "studio.slopifc");
    const cases = [_]struct { Text, Text }{
        .{ "layers(\"Skin\", [layer(\"Clay\", 0mm)])", "positive" },
        .{ "layers(\"Skin\", [layer(\"Clay\", 20mm)]), material: \"Wood\"", "Remove the material" },
        .{ "100mm, material: material(\"Clay\", appearance: rgb(300, 0, 0))", "255" },
    };
    for (cases) |case| {
        const src = try std.fmt.allocPrint(a, "assemble(front: wall((0m, 0m), (4m, 0m), {s}, from: level(\"G\", 0m), to: level(\"T\", 3m)))", .{case[0]});
        const docs = [_]Document{try sample(a, path, src, true)};
        const findings = (try check(a, io, &docs))[0];
        try std.testing.expectEqual(@as(usize, 1), findings.len);
        try std.testing.expect(std.mem.find(u8, findings[0].message, case[1]) != null);
    }
}

test "a name with two meanings is quoted with the difference and the earlier use" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const io = std.testing.io;
    const path = try editor.canonical(a, io, "names.slopifc");
    const base =
        \\g = level("G", 0m)
        \\w = (y, size, from, stuff) -> wall((0m, y), (4m, y), size, from: from, to: from + 3m, material: stuff)
        \\skin = (y, items) -> wall((0m, y), (4m, y), layers("Skin", items), from: g, to: g + 3m)
        \\oak = material("Oak", density: 700kg/m3, appearance: rgb(150, 110, 70))
        \\dark = material("Oak", density: 700kg/m3, appearance: rgb(90, 60, 40))
        \\light = material("Oak", density: 600kg/m3, appearance: rgb(150, 110, 70))
        \\
    ;
    const share = "Share one definition or give this one its own name";
    for ([_][2]Text{
        .{ "assemble(front: w(0m, 200mm, g, oak), back: w(3m, 200mm, g, dark))", "back: wall: material \"Oak\" already has a different appearance on front. " ++ share },
        .{ "assemble(front: w(0m, 200mm, g, oak), post: part(kind: :column, material: light, body: box(1m, 1m, 1m)))", "post: part: material \"Oak\" already has a different density on front. " ++ share },
        .{ "assemble(inner: {front: skin(0m, [layer(oak, 20mm)])}, back: w(3m, 200mm, g, dark))", "back: wall: material \"Oak\" already has a different appearance on inner/front. " ++ share },
        .{ "assemble(front: skin(0m, [layer(oak, 20mm), layer(dark, 20mm)]))", "front: wall: material \"Oak\" already has a different appearance earlier in this product. " ++ share },
        .{ "assemble(front: skin(0m, [layer(oak, 20mm)]), back: skin(3m, [layer(oak, 30mm)]))", "back: wall: layers \"Skin\" already has different materials or thicknesses on front. " ++ share },
        .{ "assemble(front: w(0m, 200mm, g, oak), back: w(3m, 200mm, level(\"G\", 100mm), oak))", "back: wall: level \"G\" is at 0.1 m here but 0 m earlier, and each level name needs one consistent elevation" },
    }) |case| {
        const docs = [_]Document{try sample(a, path, try std.mem.concat(a, u8, &.{ base, case[0] }), true)};
        const findings = (try check(a, io, &docs))[0];
        try std.testing.expectEqualStrings(case[1], findings[0].message);
    }
}

test "project levels identify the entry to change and the level to write" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const io = std.testing.io;
    const path = try editor.canonical(a, io, "storeys.slopifc");
    for ([_][2]Text{
        .{ "[floor, floor + slab_height]", "project: levels entry 2 is Ground + 3.2 m, an offset without a name of its own. Write level(\"Name\", 3.3m), or leave it out if it is not a storey." },
        .{ "[floor - 500mm, floor]", "project: levels entry 1 is Ground - 0.5 m, an offset without a name of its own. Write level(\"Name\", -0.4m), or leave it out if it is not a storey." },
        .{ "[floor, slab_height]", "project: levels entry 2 is not a level. Give it a name and an elevation, such as level(\"First\", 3.2m)." },
        .{ "[floor, \"First\"]", "project: levels entry 2 is not a level. Give it a name and an elevation, such as level(\"First\", 3m)." },
        .{ "[floor, level(\"First\", 3m), level(\"Ground\", 6m)]", "project: levels entries 1 and 3 are both named \"Ground\". Give each storey its own name." },
    }) |case| {
        const src = try std.fmt.allocPrint(a, "floor = level(\"Ground\", 100mm)\nslab_height = 3.2m\nproject(assemble(w: wall((0m, 0m), (4m, 0m), 200mm, from: floor, to: floor + slab_height)), levels: {s})", .{case[0]});
        const docs = [_]Document{try sample(a, path, src, true)};
        const findings = (try check(a, io, &docs))[0];
        try std.testing.expectEqual(1, findings.len);
        try std.testing.expectEqualStrings(case[1], findings[0].message);
        try std.testing.expectEqual(2, findings[0].range.start.line);
    }
}

test "an embedded catalogue error points at the schedule call and names the bad key" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const io = std.testing.io;
    const path = try editor.canonical(a, io, "casements.slopifc");
    const src =
        \\import "std:windows" as kit
        \\rows = {W24: kit.Station(code: "missing", centre: 2m, sill: 1m)}
        \\kit.schedule(rows,kit.catalog)
    ;
    const docs = [_]Document{try sample(a, path, src, true)};
    const findings = (try check(a, io, &docs))[0];
    try std.testing.expectEqual(@as(usize, 1), findings.len);
    const start = std.mem.find(u8, src, "kit.schedule").?;
    try std.testing.expectEqualDeep(editor.range(src, start, start + 3), findings[0].range);
    try std.testing.expect(std.mem.find(u8, findings[0].message, "W24") != null);
}

test "assembly errors highlight the imported constructor in the editor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    const library = "make = code ->\n  part(code, kind: :unknown, material: \"S\", body: extrude(circle(1m), 1m))";
    const docs = [_]Document{
        try sample(a, try editor.canonical(a, io, "scene.slopifc"), "import \"kit.slopifc\" as kit\nassemble(beam: kit.make(\"A\"))", true),
        try sample(a, try editor.canonical(a, io, "kit.slopifc"), library, false),
    };
    const issues = try check(a, io, &docs);
    try std.testing.expectEqual(0, issues[0].len);
    try std.testing.expectEqual(1, issues[1].len);
    const offset = std.mem.find(u8, library, "part(").?;
    try std.testing.expectEqualDeep(editor.range(library, offset, offset + 4), issues[1][0].range);
    try std.testing.expectEqualStrings("E_ASSEMBLY", issues[1][0].code);
    try std.testing.expect(std.mem.startsWith(u8, issues[1][0].message, "beam: part: unknown kind :unknown"));
}
