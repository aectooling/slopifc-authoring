//! Editor diagnostics use the same in-memory module graph as the compiler.
//! Stop at input validation: this module never opens a native IFC model.
const std = @import("std");
const editor = @import("editor.zig");
const parser = @import("parser.zig");
const eval = @import("eval.zig");
const lower = @import("lower.zig");
const validate = @import("validate.zig").validate;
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
    if (node.kind == .binary and std.mem.eql(u8, node.value, "|>")) node = node.children[1];
    return .{ .doc = i, .range = at(source, node.line, node.column) };
}

fn locate(a: Allocator, docs: []const Document, entry: usize, diag: eval.Diagnostic) !Location {
    if (editor.find(docs, diag.file)) |i| return .{ .doc = i, .range = at(docs[i].source, diag.line, diag.column) };
    // The failing module can be a bundled library, or a disk-only import.
    // Map callback errors carry the schedule mark from the calling document.
    if (std.mem.startsWith(u8, diag.message, "map key '")) return designLocation(a, docs, entry, diag.message);
    return finalCall(a, docs, entry);
}

// Validation diagnostics name an opening, room or placed item when available.
// Only highlight a mark that occurs exactly once in a reachable schedule.
fn markIn(message: Text) ?Text {
    const prefix = "map key '";
    if (std.mem.startsWith(u8, message, prefix)) {
        const tail = message[prefix.len..];
        return tail[0 .. std.mem.find(u8, tail, "':") orelse return null];
    }
    var parts = std.mem.tokenizeScalar(u8, message, ' ');
    while (parts.next()) |part| {
        if (part.len >= 3 and (part[0] == 'W' or part[0] == 'D') and std.ascii.isDigit(part[1])) return part;
        if (part.len > 2 and part[0] == '\'' and part[part.len - 1] == '\'') return part[1 .. part.len - 1];
    }
    return null;
}

fn markNode(n: *const parser.Node, key: Text, count: *usize) ?*const parser.Node {
    var hit: ?*const parser.Node = null;
    if (n.kind == .map or n.kind == .call) {
        for (n.children) |arg| {
            if (!arg.named) continue;
            const candidate = if (n.kind == .map) arg else if ((std.mem.eql(u8, arg.value, "mark") or std.mem.eql(u8, arg.value, "number")) and arg.children[0].kind == .string) arg.children[0] else continue;
            if (std.mem.eql(u8, candidate.value, key)) {
                count.* += 1;
                hit = candidate;
            }
        }
    }
    for (n.children) |child| {
        if (markNode(child, key, count)) |found| hit = found;
    }
    return hit;
}

fn designLocation(a: Allocator, docs: []const Document, entry: usize, message: Text) !Location {
    const key = markIn(message) orelse return finalCall(a, docs, entry);
    var pending: std.ArrayList(usize) = .empty;
    try pending.append(a, entry);
    var count: usize = 0;
    var hit: ?Location = null;
    var k: usize = 0;
    while (k < pending.items.len) : (k += 1) {
        const i = pending.items[k];
        const doc = docs[i];
        var diag: parser.Diagnostic = .{};
        const tree = parser.parse(a, doc.source, i != entry, &diag) catch continue;
        if (markNode(tree, key, &count)) |node| hit = .{ .doc = i, .range = at(doc.source, node.line, node.column) };
        if (count > 1) break;
        for (doc.index.imports) |imp| {
            const target = editor.resolve(docs, doc, imp.alias) orelse continue;
            if (std.mem.findScalar(usize, pending.items, target) == null) try pending.append(a, target);
        }
    }
    if (count == 1) return hit.?;
    return finalCall(a, docs, entry);
}

fn checkEntry(a: Allocator, scratch: Allocator, io: std.Io, docs: []const Document, entry: usize, overlays: []const eval.Overlay, lists: []List) !void {
    const file = docs[entry].path;
    var diagnostic: eval.Diagnostic = .{};
    const evaluated = eval.evaluateWithOverlays(scratch, io, file, &diagnostic, overlays) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        const where = try locate(scratch, docs, entry, diagnostic);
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
    if (root == .record and std.mem.eql(u8, root.record.name, "assemble")) {
        @import("assembly.zig").check(scratch, evaluated) catch |err| {
            const reason: Text = switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.ConflictingLevel => "Each level name must have one consistent elevation.",
                error.ExpectedNamedLevel => "Use a named level, e.g. level(\"Ground\", 0m).",
                error.ExpectedWallHeight, error.InvalidWallHeight => "Provide a positive height or a top level above the wall base.",
                error.ExpectedPositiveMaterialProperty => "Material density, conductivity, specific heat, Young's modulus and yield strength must be positive finite numbers in SI units.",
                error.ExpectedMaterialText => "Use nonblank text for material names and categories.",
                error.InvalidPoissonRatio => "Use a Poisson ratio greater than 0 and less than 0.5.",
                error.InvalidMaterialAppearance => "Use rgb(red, green, blue, opacity: ...) with integer channels from 0 to 255 and optional opacity from 0 to 1.",
                error.InvalidMaterialProperties => "Use nonempty named property sets containing text, Boolean or numeric values with supported units.",
                error.DuplicateMaterialProperty => "Use unique names for property sets and their properties.",
                error.ReservedMaterialPropertySet => "Choose a custom property set name without the reserved Pset_ prefix.",
                error.ConflictingMaterialDefinition => "A material name must have one consistent definition throughout the assembly.",
                error.InvalidMaterialSchema, error.ExpectedMaterial => "Supply a material name, a material(...) definition or a record with name, category, density_kg_m3 and conductivity_w_mk.",
                error.ExpectedLayerSet => "Supply a length or layers(name, [layer(material, thickness), ...]).",
                error.InvalidLayerSetName => "Use nonblank text for the layer set name.",
                error.EmptyLayerSet => "Supply at least one layer in layers(...).",
                error.ExpectedLayer => "Use layer(material, thickness) for each item in a layer set.",
                error.InvalidLayerThickness => "Each layer thickness and the total must be positive finite lengths.",
                error.ConflictingLayerSetDefinition => "Reuse the same ordered materials and thicknesses for a layer set name.",
                error.MaterialWithLayerSet => "Remove the material argument when using layers(...). Each layer already specifies its material.",
                error.FoldedSweep => "The section reaches the bend axis. Reduce its radial extent or increase the radius.",
                error.InvalidProfileWinding, error.SelfIntersectingProfile, error.DegenerateProfile => "Use a simple counterclockwise ring with distinct, non-collinear consecutive points.",
                error.UnsupportedHostOrientation => "Only parts and assemblies of parts support oriented placement.",
                error.LevelConstrainedMove => "Change the shell levels instead of translating a level-constrained shell vertically.",
                error.CollapsedTube => "The tube wall leaves no hollow section. Reduce the wall thickness.",
                error.OpeningOutsideWall => "An opening extends beyond its host wall.",
                else => @errorName(err),
            };
            const where = finalCall(scratch, docs, entry);
            try add(a, &lists[entry], .{ .range = where.range, .severity = 1, .code = "E_ASSEMBLY", .message = reason });
        };
        return;
    }
    if (root != .record or !std.mem.eql(u8, root.record.name, "residential.detached")) return;
    var message: Text = "";
    const project = std.Io.Dir.path.stem(file);
    if (lower.lower(scratch, root, project, &message)) |design| {
        if (@import("coordinates.zig").is(evaluated, "project")) {
            const coords = @import("coordinates.zig");
            var data = try coords.parse(scratch, evaluated, &message);
            coords.houseLevels(scratch, design, &data, &message) catch |err| {
                if (err == error.OutOfMemory) return err;
                const where = finalCall(scratch, docs, entry);
                return add(a, &lists[entry], .{ .range = where.range, .severity = 1, .code = "E_DESIGN", .message = try a.dupe(u8, message) });
            };
        }
        if (validate(scratch, design, &message)) |_| return else |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            if (message.len == 0) message = @errorName(err);
        }
    } else |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        if (message.len == 0) message = @errorName(err);
    }
    const where = try designLocation(scratch, docs, entry, message);
    try add(a, &lists[where.doc], .{ .range = where.range, .severity = 1, .code = "E_DESIGN", .message = try a.dupe(u8, message) });
}

pub fn check(a: Allocator, io: std.Io, docs: []const Document) ![]const []const Finding {
    var count: usize = 0;
    return incremental(a, io, docs, &.{}, try a.alloc(Checked, docs.len), &count);
}

pub const Checked = struct {
    revisions: []const usize = &.{},
    path: Text = "",
    issue: ?Finding = null,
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
            if (saved.issue) |issue| {
                const j = editor.find(docs, saved.path) orelse continue;
                var copy = issue;
                copy.message = try a.dupe(u8, issue.message);
                checked[i].path = docs[j].path;
                checked[i].issue = copy;
            }
            break;
        } else {
            evaluated.* += 1;
            const own = try scratch.allocator().alloc(List, docs.len);
            @memset(own, .empty);
            try checkEntry(a, scratch.allocator(), io, docs, i, overlays, own);
            for (own, docs) |list, d| if (list.items.len > 0) {
                checked[i].path = d.path;
                checked[i].issue = list.items[0];
                break;
            };
        }
        if (checked[i].issue) |issue| try add(a, &lists[editor.find(docs, checked[i].path).?], issue);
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
        const src = try std.fmt.allocPrint(a, "assemble(front: wall((0m, 0m), (4m, 0m), {s}, height: 3m))", .{case[0]});
        const docs = [_]Document{try sample(a, path, src, true)};
        const findings = (try check(a, io, &docs))[0];
        try std.testing.expectEqual(@as(usize, 1), findings.len);
        try std.testing.expect(std.mem.find(u8, findings[0].message, case[1]) != null);
    }
}

test "an embedded catalogue error points at the bad key in the calling file" {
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
    const start = std.mem.find(u8, src, "W24").?;
    try std.testing.expectEqualDeep(editor.range(src, start, start + 3), findings[0].range);
}

test "a failing residential opening is marked in the edited schedule" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();
    const house = try cwd.realPathFileAlloc(io, "examples/scratch/alder/house.slopifc", a);
    const schedule = try cwd.realPathFileAlloc(io, "examples/scratch/alder/lib/ground.slopifc", a);
    const src = try cwd.readFileAlloc(io, house, a, .limited(1 << 20));
    const rows = try cwd.readFileAlloc(io, schedule, a, .limited(1 << 20));
    const mark = std.mem.find(u8, rows, "W01:").?;
    @memcpy(rows[mark..][0..3], "W13");
    const docs = [_]Document{ try sample(a, house, src, true), try sample(a, schedule, rows, false) };
    const result = try check(a, io, &docs);
    for (result[1]) |issue| {
        if (!std.mem.eql(u8, issue.code, "E_DESIGN")) continue;
        try std.testing.expectEqualDeep(editor.range(rows, mark, mark + 3), issue.range);
        return;
    }
    return error.ExpectedDesignFailure;
}
