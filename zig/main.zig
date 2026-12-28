//! Native CLI. A successful build publishes one verified generation.
const std = @import("std");
const ifc = @import("slopifc");
const coords = @import("coordinates.zig");
const exchange = @import("coordinate_ifc.zig");
const eval = @import("eval.zig");
const val = @import("value.zig");
const components = @import("components.zig");
const Text = []const u8;
const Allocator = std.mem.Allocator;
const eq = val.eq;
const cwd = std.Io.Dir.cwd;
const usage = "slopifc-authoring check|compile|build FILE.slopifc [--project NAME] [--identity KEY] [-o NEW_DIRECTORY]\n" ++
    "slopifc-authoring preview FILE.slopifc | build-buffers FILE.slopifc -o NEW_DIRECTORY (JSON buffers on stdin)\n" ++
    "slopifc-authoring compare OLD NEW [--identity KEY] (each a .slopifc program or an .ifc file)\n" ++
    "slopifc-authoring fmt|lint|reference [OPTIONS] [PATH...]\n";

fn json(a: Allocator, x: anytype) !Text {
    return std.json.Stringify.valueAlloc(a, x, .{ .whitespace = .indent_2 });
}
fn digest(bytes: Text) [64]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}
fn publish(init: std.process.Init, file: Text, plan: Text, identity: Text, datums: ?coords.Data) !usize {
    const a = init.arena.allocator();
    const data = try cwd().readFileAlloc(init.io, file, a, .unlimited);
    var model = try ifc.Model.openBytes(a, data);
    defer model.close();
    if (datums) |d| try exchange.verify(model, d);
    const products = try model.ofType("IfcProduct");
    if (products.len == 0) return error.EmptyModel;
    const Row = struct { GlobalId: Text, class: Text, name: Text };
    const rows = try a.alloc(Row, products.len);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (try model.ofType("IfcRoot")) |id| {
        const guid = try model.get(.text, id, "GlobalId");
        if (guid.len != 22 or (try seen.getOrPut(a, guid)).found_existing) return error.InvalidIdentity;
    }
    for (products, rows) |id, *row| {
        const guid = try model.get(.text, id, "GlobalId");
        row.* = .{ .GlobalId = guid, .class = try model.typeName(id), .name = model.get(.text, id, "Name") catch "" };
    }
    const hash = digest(data);
    const p_hash = digest(plan);
    const manifest = try json(a, .{ .format = "slopifc-native-export/1", .schema = "IFC4", .identity = identity, .ifc_sha256 = @as(Text, &hash), .plan_sha256 = @as(Text, &p_hash), .identities = rows, .coordinates = datums });
    const dir = std.fs.path.dirname(file).?;
    try cwd().writeFile(init.io, .{ .sub_path = try std.fs.path.join(a, &.{ dir, "plan.json" }), .data = plan });
    try cwd().writeFile(init.io, .{ .sub_path = try std.fs.path.join(a, &.{ dir, "manifest.json" }), .data = manifest });
    return products.len;
}
/// One issue of a design: a program, compiled under the shared identity, or a file as it was issued.
fn issue(init: std.process.Init, path: Text, identity: Text, diag: *eval.Diagnostic) !ifc.Model {
    const a = init.arena.allocator();
    diag.file = path;
    if (std.ascii.endsWithIgnoreCase(path, ".ifc")) return ifc.Model.open(a, path);
    const raw = try eval.evaluateMapped(a, init.io, path, diag, &.{}, null);
    const assembly = try @import("assembly.zig").resolveWith(a, raw, diag, null);
    const model = try components.emit(a, assembly, identity, identity);
    if (coords.is(raw, "project")) try exchange.attach(a, model, identity, try coords.parse(a, raw, &diag.message), assembly.buildings.items.len > 0);
    return model;
}
fn revisionOf(model: ifc.Model) Text {
    const docs = model.ofType("IfcDocumentInformation") catch return "";
    return if (docs.len == 1) model.get(.text, docs[0], "Revision") catch "" else "";
}
/// What differs between two issues, product by product, by GlobalId.
fn compare(init: std.process.Init, args: []const []const u8, diag: *eval.Diagnostic) !void {
    const a = init.arena.allocator();
    if (args.len != 4 and !(args.len == 6 and eq(args[4], "--identity"))) return error.Usage;
    const identity = if (args.len == 6) args[5] else std.fs.path.stem(args[3]);
    const from = try issue(init, args[2], identity, diag);
    defer from.close();
    const to = try issue(init, args[3], identity, diag);
    defer to.close();
    var out = std.Io.Writer.Allocating.init(a);
    const w = &out.writer;
    const labels = [_]Text{ revisionOf(from), revisionOf(to) };
    if (labels[0].len != 0 or labels[1].len != 0) try w.print("revision {s} -> {s}\n", .{ if (labels[0].len != 0) labels[0] else "?", if (labels[1].len != 0) labels[1] else "?" });
    var counts = [_]usize{ 0, 0, 0 };
    const Line = struct { name: Text, text: Text };
    var lines: std.ArrayList(Line) = .empty;
    for (try ifc.compare(from, to)) |d| {
        const kind: usize = if (eq(d.status, "added")) 0 else if (eq(d.status, "removed")) 1 else 2;
        counts[kind] += 1;
        const side = if (kind == 1) from else to;
        const id = try side.byGuid(d.guid);
        const name = side.get(.text, id, "Name") catch "";
        try lines.append(a, .{ .name = name, .text = try std.fmt.allocPrint(a, "{s}\t{s}\t{s}\t{s}\t{s}\n", .{ d.status, d.guid, try side.typeName(id), name, try std.mem.join(a, ", ", d.categories) }) });
    }
    std.mem.sort(Line, lines.items, {}, struct {
        fn before(_: void, x: Line, y: Line) bool {
            return std.mem.order(u8, x.name, y.name) == .lt;
        }
    }.before);
    for (lines.items) |line| try w.writeAll(line.text);
    const total = (try to.ofType("IfcProduct")).len;
    try w.print("{d} added, {d} removed, {d} changed, {d} unchanged\n", .{ counts[0], counts[1], counts[2], total - counts[0] - counts[2] });
    try std.Io.File.stdout().writeStreamingAll(init.io, out.written());
}
fn run(init: std.process.Init, diag: *eval.Diagnostic) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    const stdout = std.Io.File.stdout();
    if (args.len == 2 and eq(args[1], "--help")) return stdout.writeStreamingAll(io, usage);
    if (args.len < 3) return error.Usage;
    const command = args[1];
    if (eq(command, "compare")) return compare(init, args, diag);
    const entry = args[2];
    diag.file = entry;
    var project: Text = std.fs.path.stem(entry);
    var namespace: ?Text = null;
    var dest: ?Text = null;
    const preview = eq(command, "preview");
    const stdin = preview or eq(command, "build-buffers");
    const build = eq(command, "build") or eq(command, "build-buffers");
    var i: usize = 3;
    while (i < args.len) : (i += 2) {
        if (i + 1 >= args.len or args[i + 1].len == 0) return error.Usage;
        if (eq(args[i], "--project")) project = args[i + 1] else if (eq(args[i], "--identity")) namespace = args[i + 1] else if (eq(args[i], "-o")) dest = args[i + 1] else return error.Usage;
    }
    if (build != (dest != null) or !(eq(command, "check") or eq(command, "compile") or build or preview)) return error.Usage;
    var sources: eval.Sources = .{};
    const overlays = if (stdin) try @import("preview.zig").buffers(a, io) else &.{};
    const raw = try eval.evaluateMapped(a, io, entry, diag, overlays, if (preview) &sources else null);
    const root = coords.unwrap(raw);
    var datums = if (coords.is(raw, "project")) try coords.parse(a, raw, &diag.message) else null;
    const assembly = try @import("assembly.zig").resolveWith(a, raw, diag, if (preview) &sources.products else null);
    const named = assembly.buildings.items.len > 0;
    if (datums) |*metadata| {
        const levels = try a.alloc(val.Level, if (named) 0 else assembly.levels.items.len);
        for (levels, assembly.levels.items[0..levels.len]) |*to, l| to.* = .{ .name = l.name, .elevation = l.elevation };
        metadata.levels = levels;
    }
    const identity = namespace orelse project;
    if (preview) {
        const model = try components.emit(a, assembly, project, identity);
        defer model.close();
        if (datums) |d| try exchange.attach(a, model, identity, d, named);
        return @import("preview.zig").emit(a, io, try model.bytes(), sources, diag, datums orelse .{}, assembly);
    }
    if (eq(command, "check")) return stdout.writeStreamingAll(io, "OK\n");
    const plan = if (datums) |data| try json(a, .{ .format = "slopifc-native/1", .units = "m", .assembly = root, .coordinates = data }) else try json(a, .{ .format = "slopifc-native/1", .units = "m", .assembly = root });
    if (eq(command, "compile")) return stdout.writeStreamingAll(io, plan);
    const output = dest.?;
    if (cwd().access(io, output, .{})) |_| return error.DestinationExists else |err| if (err != error.FileNotFound) return err;
    const parent = std.fs.path.dirname(output) orelse ".";
    try cwd().createDirPath(io, parent);
    var token: [12]u8 = undefined;
    io.random(&token);
    const tmp = try std.fs.path.join(a, &.{ parent, try std.fmt.allocPrint(a, ".slopifc-{s}", .{std.fmt.bytesToHex(token, .lower)}) });
    try cwd().createDir(io, tmp, .default_dir);
    errdefer cwd().deleteTree(io, tmp) catch {};
    const path = try std.fs.path.join(a, &.{ tmp, "model.ifc" });
    const model = try components.emit(a, assembly, project, identity);
    defer model.close();
    if (datums) |d| try exchange.attach(a, model, identity, d, named);
    try model.save(path);
    const count = try publish(init, path, plan, identity, datums);
    try cwd().renamePreserve(tmp, cwd(), output, io);
    try stdout.writeStreamingAll(io, try std.fmt.allocPrint(a, "{s}  ({d} IFC products)\n", .{ output, count }));
}
pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len >= 2 and (eq(args[1], "fmt") or eq(args[1], "lint") or eq(args[1], "reference")))
        return @import("tool_cli.zig").run(a, init.io, args[1..]);
    var diag: eval.Diagnostic = .{};
    run(init, &diag) catch |err| {
        const msg = if (err == error.Usage) usage else if (diag.message.len != 0) diag.message else @errorName(err);
        try std.Io.File.stderr().writeStreamingAll(init.io, try std.fmt.allocPrint(init.arena.allocator(), "{s}:{d}:{d}: {s}\n", .{ diag.file, diag.line, diag.column, msg }));
        return 1;
    };
    return 0;
}

test {
    _ = @import("integration.zig");
    _ = @import("geometry_test.zig");
    _ = @import("solids_test.zig");
    _ = @import("mesh.zig");
    _ = eval;
    _ = val;
    _ = @import("parser.zig");
    _ = components;
}
