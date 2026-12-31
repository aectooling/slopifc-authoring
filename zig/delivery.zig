//! The native folder and the playground ZIP describe the same verified IFC.
const std = @import("std");
const coords = @import("coordinates.zig");
const design = @import("design.zig");
const ifc = @import("slopifc");
const Text = []const u8;
const Allocator = std.mem.Allocator;

fn json(a: Allocator, x: anytype) !Text {
    // A repeated assembly can spend hundreds of MiB on indentation alone.
    // Measure without retaining it before growing the 32-bit WASM arena.
    if (@import("builtin").cpu.arch == .wasm32) {
        var scratch: [8192]u8 = undefined;
        var size: std.Io.Writer.Discarding = .init(&scratch);
        try std.json.Stringify.value(x, .{ .whitespace = .indent_2 }, &size.writer);
        if (size.fullCount() > 16 * 1024 * 1024)
            return std.json.Stringify.valueAlloc(a, x, .{});
    }
    return std.json.Stringify.valueAlloc(a, x, .{ .whitespace = .indent_2 });
}

pub fn plan(a: Allocator, d: design.Design, identity: Text) !Text {
    const root = coords.unwrap(d.raw);
    if (d.declaredIdentity() != null)
        return json(a, .{ .format = "slopifc-native/1", .units = "m", .identity = identity, .assembly = root, .coordinates = d.datums });
    if (d.datums) |data|
        return json(a, .{ .format = "slopifc-native/1", .units = "m", .assembly = root, .coordinates = data });
    return json(a, .{ .format = "slopifc-native/1", .units = "m", .assembly = root });
}

fn digest(bytes: Text) [64]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}

const Manifest = struct { bytes: Text, count: usize };

pub fn manifest(a: Allocator, data: Text, resolved: Text, identity: Text, datums: ?coords.Data) !Manifest {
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
    const p_hash = digest(resolved);
    const bytes = try json(a, .{ .format = "slopifc-native-export/1", .schema = "IFC4", .identity = identity, .ifc_sha256 = @as(Text, &hash), .plan_sha256 = @as(Text, &p_hash), .identities = rows, .coordinates = datums });
    return .{ .bytes = bytes, .count = products.len };
}
