//! Every program in tests/solids states the volume worked out by hand, or the
//! error it must give. Volumes are measured on the triangles of the saved IFC.
const std = @import("std");
const ifc = @import("slopifc");
const eval = @import("eval.zig");
const components = @import("components.zig");
const assembly = @import("assembly.zig");
const f = @import("frames.zig");
const io = std.testing.io;
const Text = []const u8;

fn after(source: Text, key: Text) ?Text {
    const start = (std.mem.find(u8, source, key) orelse return null) + key.len;
    const end = std.mem.findAnyPos(u8, source, start, " \r\n") orelse source.len;
    return source[start..end];
}

test "solids are closed and enclose the volumes worked out by hand" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try tmp.dir.realPathFileAlloc(io, ".", a);
    var dir = try std.Io.Dir.cwd().openDir(io, "tests/solids", .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    var count: usize = 0;
    var failed: usize = 0;
    while (try it.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".slopifc")) continue;
        count += 1;
        const path = try std.fs.path.join(a, &.{ "tests/solids", entry.name });
        const source = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20));
        var diag: eval.Diagnostic = .{};
        const raw = try eval.evaluateWithOverlays(a, io, path, &diag, &.{});
        if (std.mem.find(u8, source, "# error: ")) |at| {
            const want = source[at + 9 .. std.mem.findAnyPos(u8, source, at, "\r\n").?];
            const result = assembly.resolveWith(a, raw, &diag, null);
            if (result) |_| {} else |_| if (std.mem.find(u8, diag.message, want) != null and diag.line > 0) continue;
            std.debug.print("{s}: expected the error \"{s}\", got \"{s}\"\n", .{ entry.name, want, diag.message });
            failed += 1;
            continue;
        }
        const want = try std.fmt.parseFloat(f64, after(source, "# volume: ").?);
        const tolerance = try std.fmt.parseFloat(f64, after(source, " tol ").?);
        const file = try std.fs.path.join(a, &.{ out, try std.mem.concat(a, u8, &.{ entry.name, ".ifc" }) });
        try components.write(a, raw, "Solids", "test", file);
        const triangles = try ifc.triangles(a, file);
        // Work near the first corner: far from the origin the products lose digits.
        const origin = triangles[0][0];
        var volume: f64 = 0;
        var open = f.V{ 0, 0, 0 };
        var area: f64 = 0;
        for (triangles) |t| {
            const p = [3]f.V{ f.sub(t[0], origin), f.sub(t[1], origin), f.sub(t[2], origin) };
            volume += f.dot(p[0], f.cross(p[1], p[2])) / 6;
            const face = f.cross(f.sub(p[1], p[0]), f.sub(p[2], p[0]));
            open = f.add(open, face);
            area += f.norm(face);
        }
        // The faces of a closed surface add up to nothing.
        if (@abs(volume - want) > tolerance * want + 1e-12 or f.norm(open) > 1e-5 * area) {
            std.debug.print("{s}: volume {d}, expected {d} within {d}; open by {d} of the area\n", .{ entry.name, volume, want, tolerance, f.norm(open) / area });
            failed += 1;
        }
    }
    try std.testing.expect(count >= 40);
    try std.testing.expectEqual(0, failed);
}

test "equal lofts and sweeps share one geometry however they are turned, and keep their cuts" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]Text{ "tests/solids/share.slopifc", "tests/solids/sub-moved-shared.slopifc" }) |path| {
        var diag: eval.Diagnostic = .{};
        const raw = try eval.evaluateWithOverlays(a, io, path, &diag, &.{});
        const model = try components.author(a, raw, "Solids", "test");
        defer model.close();
        const saved = try ifc.Model.openBytes(a, try model.bytes());
        defer saved.close();
        try std.testing.expectEqual(1, (try saved.ofType("IfcRepresentationMap")).len);
        try std.testing.expect((try saved.ofType("IfcBeam")).len >= 3);
    }
}
