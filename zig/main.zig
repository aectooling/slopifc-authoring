//! Native CLI. A successful build publishes one verified generation.
const std = @import("std");
const ifc = @import("slopifc");
const coords = @import("coordinates.zig");
const eval = @import("eval.zig");
const val = @import("value.zig");
const design = @import("design.zig");
const schedules = @import("schedules.zig");
const Text = []const u8;
const Allocator = std.mem.Allocator;
const eq = val.eq;
const cwd = std.Io.Dir.cwd;
const usage = "slopifc-authoring check|compile|build FILE.slopifc [--project NAME] [--identity KEY] [-o NEW_DIRECTORY]\n" ++
    "slopifc-authoring schedule|orders|takeoff FILE.slopifc [--identity KEY] (CSV on stdout)\n" ++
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
    try design.verify(a, model, datums);
    const products = try model.ofType("IfcProduct");
    const Row = struct { GlobalId: Text, class: Text, name: Text };
    const rows = try a.alloc(Row, products.len);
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
fn sourceIssue(init: std.process.Init, path: Text, diag: *eval.Diagnostic) !?design.Design {
    diag.file = path;
    if (std.ascii.endsWithIgnoreCase(path, ".ifc")) return null;
    return try design.Design.read(init.arena.allocator(), init.io, path, &.{}, null, diag);
}
fn issue(a: Allocator, path: Text, source: ?design.Design, title: Text, override: ?Text, diag: *eval.Diagnostic) !ifc.Model {
    diag.file = path;
    const d = source orelse return ifc.Model.open(a, path);
    return d.author(a, title, override orelse d.declaredIdentity() orelse title);
}
fn revisionOf(model: ifc.Model) Text {
    const docs = model.ofType("IfcDocumentInformation") catch return "";
    return if (docs.len == 1) model.get(.text, docs[0], "Revision") catch "" else "";
}
/// What differs between two issues, product by product, by GlobalId.
fn compare(init: std.process.Init, args: []const []const u8, diag: *eval.Diagnostic) !void {
    const a = init.arena.allocator();
    if (args.len != 4 and !(args.len == 6 and eq(args[4], "--identity"))) return error.Usage;
    const override = if (args.len == 6) args[5] else null;
    const left = try sourceIssue(init, args[2], diag);
    const right = try sourceIssue(init, args[3], diag);
    // Two unnamed programs share a fallback across renames. If either side
    // already has an identity, the other must reproduce its own build IDs.
    const use_left = right == null or (left != null and left.?.declaredIdentity() == null and right.?.declaredIdentity() != null);
    const title = std.fs.path.stem(if (use_left) args[2] else args[3]);
    const from = try issue(a, args[2], left, title, override, diag);
    defer from.close();
    const to = try issue(a, args[3], right, title, override, diag);
    defer to.close();
    var out = std.Io.Writer.Allocating.init(a);
    const w = &out.writer;
    const labels = [_]Text{ revisionOf(from), revisionOf(to) };
    if (labels[0].len != 0 or labels[1].len != 0) try w.print("revision {s} -> {s}\n", .{ if (labels[0].len != 0) labels[0] else "?", if (labels[1].len != 0) labels[1] else "?" });
    const incomplete = try @import("compare.zig").write(a, w, from, to);
    try std.Io.File.stdout().writeStreamingAll(init.io, out.written());
    if (incomplete) |message| {
        diag.message = message;
        return error.IncompleteComparison;
    }
}
fn roomWarnings(a: Allocator, io: std.Io, d: design.Design) !void {
    const report = try @import("rooms.zig").analyze(a, d.assembly);
    for (report.overlaps) |overlap| {
        const first = d.assembly.products.items[overlap.first];
        const second = d.assembly.products.items[overlap.second];
        var location = eval.Diagnostic{};
        if (second.source.record.at) |span| location.locate(a, span);
        const label = @import("geometry.zig").label;
        const area = if (overlap.area < 1e-6) overlap.area else @round(overlap.area * 1e6) / 1e6;
        try std.Io.File.stderr().writeStreamingAll(io, try std.fmt.allocPrint(a, "{s}:{d}:{d}: warning: rooms {s} ({s}) and {s} ({s}) overlap by {d} m² in plan\n", .{
            location.file, location.line, location.column, try label(first.source, "1"), try first.name(a), try label(second.source, "1"), try second.name(a), area,
        }));
    }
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
    const report = std.meta.stringToEnum(schedules.Report, command);
    var i: usize = 3;
    while (i < args.len) : (i += 2) {
        if (i + 1 >= args.len or args[i + 1].len == 0) return error.Usage;
        if (eq(args[i], "--project")) project = args[i + 1] else if (eq(args[i], "--identity")) namespace = args[i + 1] else if (eq(args[i], "-o")) dest = args[i + 1] else return error.Usage;
    }
    if (build != (dest != null) or !(eq(command, "check") or eq(command, "compile") or build or preview or report != null)) return error.Usage;
    var sources: eval.Sources = .{};
    const overlays = if (stdin) try @import("preview.zig").buffers(a, io) else &.{};
    const d = try design.Design.read(a, io, entry, overlays, if (preview) &sources else null, diag);
    const root = coords.unwrap(d.raw);
    const datums = d.datums;
    const identity = namespace orelse d.declaredIdentity() orelse project;
    if (preview) {
        var buf: [1 << 16]u8 = undefined;
        var out = stdout.writerStreaming(io, &buf);
        try @import("preview.zig").emit(a, &out.interface, try d.bytes(a, project, identity), sources, diag, d);
        return out.interface.flush();
    }
    if (eq(command, "check") or build or report != null) try roomWarnings(a, io, d);
    if (eq(command, "check")) return stdout.writeStreamingAll(io, "OK\n");
    if (report) |kind| return stdout.writeStreamingAll(io, try schedules.csv(a, kind, d.assembly, identity));
    const plan = if (d.declaredIdentity() != null)
        try json(a, .{ .format = "slopifc-native/1", .units = "m", .identity = identity, .assembly = root, .coordinates = datums })
    else if (datums) |data|
        try json(a, .{ .format = "slopifc-native/1", .units = "m", .assembly = root, .coordinates = data })
    else
        try json(a, .{ .format = "slopifc-native/1", .units = "m", .assembly = root });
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
    const model = try d.author(a, project, identity);
    defer model.close();
    try model.save(path);
    const count = try publish(init, path, plan, identity, datums);
    // Publish the schedules atomically with the exact generation they describe.
    for (std.meta.tags(schedules.Report)) |kind| {
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        const csv = try schedules.csv(scratch.allocator(), kind, d.assembly, identity);
        const filename = try std.fmt.allocPrint(a, "{s}.csv", .{@tagName(kind)});
        try cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ tmp, filename }), .data = csv });
    }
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
    _ = schedules;
    _ = @import("rooms.zig");
    _ = @import("integration.zig");
    _ = @import("geometry_test.zig");
    _ = @import("solids_test.zig");
    _ = @import("mesh.zig");
    _ = eval;
    _ = val;
    _ = @import("parser.zig");
    _ = @import("components.zig");
}
