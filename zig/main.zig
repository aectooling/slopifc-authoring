//! Native CLI. A successful build publishes one verified generation.
const std = @import("std");
const ifc = @import("slopifc");
const coords = @import("coordinates.zig");
const exchange = @import("coordinate_ifc.zig");
const eval = @import("eval.zig");
const val = @import("value.zig");
const lower = @import("lower.zig");
const validate = @import("validate.zig").validate;
const house = @import("house.zig");
const components = @import("components.zig");
const Text = []const u8;
const Allocator = std.mem.Allocator;
const eq = val.eq;
const cwd = std.Io.Dir.cwd;
const usage = "slopifc-authoring check|compile|build FILE.slopifc [--project NAME] [--identity KEY] [-o NEW_DIRECTORY]\n" ++
    "slopifc-authoring preview FILE.slopifc | build-buffers FILE.slopifc -o NEW_DIRECTORY (JSON buffers on stdin)\n" ++
    "slopifc-authoring fmt|lint|reference [OPTIONS] [PATH...]\n";

fn json(a: Allocator, x: anytype) !Text {
    return std.json.Stringify.valueAlloc(a, x, .{ .whitespace = .indent_2 });
}
fn digest(bytes: Text) [64]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}
fn publish(init: std.process.Init, file: Text, plan: Text, identity: Text, design: ?@import("design.zig").Design, datums: ?coords.Data) !usize {
    const a = init.arena.allocator();
    const data = try cwd().readFileAlloc(init.io, file, a, .unlimited);
    var model = try ifc.Model.openBytes(a, data);
    defer model.close();
    if (datums) |d| try exchange.verify(model, d);
    const products = try model.ofType("IfcProduct");
    if (products.len == 0) return error.EmptyModel;
    var keys: std.StringHashMapUnmanaged(Text) = .empty;
    if (design) |d| {
        inline for (.{ d.furniture, d.trees }) |items| {
            for (items) |item| {
                const guid = try house.placementGuid(a, identity, item.mark);
                try keys.put(a, try a.dupe(u8, &guid), item.mark);
            }
        }
    }
    const Row = struct { GlobalId: Text, class: Text, name: Text, mark: ?Text };
    const rows = try a.alloc(Row, products.len);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (try model.ofType("IfcRoot")) |id| {
        const guid = try model.get(.text, id, "GlobalId");
        if (guid.len != 22 or (try seen.getOrPut(a, guid)).found_existing) return error.InvalidIdentity;
    }
    for (products, rows) |id, *row| {
        const guid = try model.get(.text, id, "GlobalId");
        row.* = .{ .mark = keys.get(guid), .GlobalId = guid, .class = try model.typeName(id), .name = model.get(.text, id, "Name") catch "" };
    }
    var marks = keys.keyIterator();
    while (marks.next()) |guid| if (!seen.contains(guid.*)) return error.MissingPlacement;
    const hash = digest(data);
    const p_hash = digest(plan);
    const manifest = try json(a, .{ .format = "slopifc-native-export/1", .schema = "IFC4", .identity = identity, .ifc_sha256 = @as(Text, &hash), .plan_sha256 = @as(Text, &p_hash), .identities = rows, .coordinates = datums });
    const dir = std.fs.path.dirname(file).?;
    try cwd().writeFile(init.io, .{ .sub_path = try std.fs.path.join(a, &.{ dir, "plan.json" }), .data = plan });
    try cwd().writeFile(init.io, .{ .sub_path = try std.fs.path.join(a, &.{ dir, "manifest.json" }), .data = manifest });
    return products.len;
}
fn run(init: std.process.Init, diag: *eval.Diagnostic) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    const stdout = std.Io.File.stdout();
    if (args.len == 2 and eq(args[1], "--help")) return stdout.writeStreamingAll(io, usage);
    if (args.len < 3) return error.Usage;
    const command = args[1];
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
    const residential = root == .record and eq(root.record.name, "residential.detached");
    const design = if (residential) try lower.lower(a, root, project, &diag.message) else null;
    var assembly: @import("assembly.zig").Assembly = undefined;
    if (design) |d| {
        if (namespace != null) {
            diag.message = "Set the residential identity in plot(identity: ...)";
            return error.InvalidArguments;
        }
        try validate(a, d, &diag.message);
        if (datums) |*metadata| try coords.houseLevels(a, d, metadata, &diag.message);
    } else {
        assembly = try @import("assembly.zig").resolveWith(a, raw, diag, if (preview) &sources.products else null);
        if (datums) |*metadata| metadata.levels = assembly.levels.items;
    }
    const identity = if (design) |d| d.identity else namespace orelse project;
    if (preview) {
        const model = if (design) |d| try house.author(init.gpa, a, d) else try components.emit(a, assembly, project, identity);
        defer model.close();
        if (datums) |d| try exchange.attach(a, model, identity, d);
        return @import("preview.zig").emit(a, io, try model.bytes(), sources, design, datums orelse .{});
    }
    if (eq(command, "check")) return stdout.writeStreamingAll(io, "OK\n");
    const plan = if (datums) |data| if (design) |d| try json(a, .{ .format = "slopifc-native/1", .units = "m", .house = d, .coordinates = data }) else try json(a, .{ .format = "slopifc-native/1", .units = "m", .assembly = root, .coordinates = data }) else if (design) |d| try json(a, .{ .format = "slopifc-native/1", .units = "m", .house = d }) else try json(a, .{ .format = "slopifc-native/1", .units = "m", .assembly = root });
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
    const model = if (design) |d| try house.author(init.gpa, a, d) else try components.emit(a, assembly, project, identity);
    defer model.close();
    if (datums) |d| try exchange.attach(a, model, identity, d);
    try model.save(path);
    const count = try publish(init, path, plan, identity, design, datums);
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
    _ = eval;
    _ = val;
    _ = @import("parser.zig");
    _ = @import("validate.zig");
    _ = components;
}
