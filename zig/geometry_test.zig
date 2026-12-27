//! End-to-end checks measure the triangles of the serialized IFC, including
//! instances, clipping results and voids. All expected dimensions are metres.
const std = @import("std");
const ifc = @import("slopifc");
const eval = @import("eval.zig");
const components = @import("components.zig");
const assembly = @import("assembly.zig");
const f = @import("frames.zig");
const io = std.testing.io;
const Text = []const u8;
const header =
    \\import "std:roofs" as roofs
    \\import "std:stairs" as stairs
    \\ground = level("Ground", 0m)
    \\top = ground + 3m
    \\plan = rect(4m, 4m)
    \\layered = layers("Wall", [layer("A", 50mm), layer("B", 150mm)])
    \\gable = roofs.gable(plan, 200mm, top, 45deg, 1m, "Steel")
    \\face = pts -> part(kind: :slab, body: panel(pts, 160mm, edges: :plumb))
    \\
;
fn evaluate(a: std.mem.Allocator, body: Text) !@import("value.zig").Value {
    var diag: eval.Diagnostic = .{};
    const entry = "geometry.slopifc";
    const src = try std.mem.concat(a, u8, &.{ header, body });
    return eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = src }}) catch |err| {
        std.debug.print("{s}:{d}: {s}\n", .{ diag.file, diag.line, diag.message });
        return err;
    };
}
fn measure(body: Text, volume: f64, lo: f.V, hi: f.V) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const file = try std.fs.path.join(a, &.{ try tmp.dir.realPathFileAlloc(io, ".", a), "check.ifc" });
    const raw = try evaluate(a, body);
    try components.write(std.testing.allocator, a, raw, "Geometry", "test", file);
    const triangles = try ifc.triangles(a, file);
    var min: f.V = @splat(std.math.inf(f64));
    var max: f.V = @splat(-std.math.inf(f64));
    var actual: f64 = 0;
    for (triangles) |t| {
        actual += f.dot(t[0], f.cross(t[1], t[2])) / 6;
        for (t) |p| inline for (0..3) |i| {
            min[i] = @min(min[i], p[i]);
            max[i] = @max(max[i], p[i]);
        };
    }
    const curved = std.mem.find(u8, body, "sweep") != null;
    try std.testing.expectApproxEqAbs(volume, actual, if (curved) @as(f64, 0.0004) else 0.00001);
    for (min, max, lo, hi) |m, n, l, h| {
        const tol: f64 = if (curved) 0.0006 else 0.00001;
        try std.testing.expectApproxEqAbs(l, m, tol);
        try std.testing.expectApproxEqAbs(h, n, tol);
    }
}

test "volume and bounds: corner" {
    try measure(
        \\assemble(a: wall((0m,0m),(4m,0m),layered,from: ground,to: top), b: wall((4m,0m),(4m,3m),400mm,from: ground,to: top)) |> join()
    , (4 * 0.2 + 3 * 0.4) * 3, .{ 0, -0.1, 0 }, .{ 4.2, 3, 3 });
}

test "volume and bounds: tee" {
    try measure(
        \\assemble(a: wall((0m,0m),(4m,0m),400mm,from: ground,to: top), b: wall((2m,2m),(2m,0m),200mm,from: ground,to: top)) |> join()
    , (4 * 0.4 + 1.8 * 0.2) * 3, .{ 0, -0.2, 0 }, .{ 4, 2, 3 });
}

test "volume and bounds: end" {
    try measure(
        \\wall((0m,0m),(0m,4m),200mm,from: ground,to: gable)
    , 4 * 0.2 * 4, .{ -0.1, 0, 0 }, .{ 0.1, 4, 5 });
}

test "volume and bounds: side" {
    try measure(
        \\wall((0m,0m),(4m,0m),200mm,from: ground,to: gable)
    , 4 * 0.2 * 3, .{ 0, -0.1, 0 }, .{ 4, 0.1, 3.1 });
}

test "volume and bounds: layers" {
    try measure(
        \\wall((0m,0m),(0m,4m),layered,from: ground,to: gable)
    , 4 * 0.2 * 4, .{ -0.1, 0, 0 }, .{ 0.1, 4, 5 });
}

test "volume and bounds: hip" {
    try measure(
        \\hip = assemble(
        \\ a: face([(-1m,-3m,2m),(2m,0m,5m),(-1m,3m,2m)]),
        \\ b: face([(5m,3m,2m),(2m,0m,5m),(5m,-3m,2m)]),
        \\ c: face([(-1m,-3m,2m),(5m,-3m,2m),(2m,0m,5m)]),
        \\ d: face([(5m,3m,2m),(-1m,3m,2m),(2m,0m,5m)]))
        \\wall((0m,0m),(4m,0m),200mm,from: ground,to: hip)
    , 3.2 - 2 * 0.001 / 3.0, .{ 0, -0.1, 0 }, .{ 4, 0.1, 5 });
}

test "volume and bounds: valley" {
    try measure(
        \\valley = assemble(
        \\ a: face([(0m,-1m,4m),(2m,-1m,2m),(2m,1m,2m),(0m,1m,4m)]),
        \\ b: face([(2m,-1m,2m),(4m,-1m,4m),(4m,1m,4m),(2m,1m,2m)]))
        \\wall((0m,0m),(4m,0m),200mm,from: ground,to: valley)
    , 4 * 0.2 * 3, .{ 0, -0.1, 0 }, .{ 4, 0.1, 4 });
}

test "volume and bounds: cheek" {
    try measure(
        \\base = face([(0m,-1m,1m),(4m,-1m,4m),(4m,1m,4m),(0m,1m,1m)])
        \\wall((0m,0m),(4m,0m),200mm,from: base,to: ground + 4.2m)
    , 4 * 0.2 * 3 / 2.0, .{ 0, -0.1, 1.2 }, .{ 4, 0.1, 4.2 });
}

test "volume and bounds: cut" {
    try measure(
        \\slab(plan, 200mm, top: ground) |> cut({hole: ring([(1m,1m),(2m,1m),(2m,3m),(1m,3m)])})
    , (16 - 2) * 0.2, .{ 0, 0, -0.2 }, .{ 4, 4, 0 });
}

test "volume and bounds: tube" {
    try measure(
        \\part(kind: :railing, body: sweep(chs(100mm, wall: 10mm), polyline([(0m,0m,0m),(2m,0m,0m),(2m,2m,0m)])))
    , 4 * std.math.pi * (0.05 * 0.05 - 0.04 * 0.04), .{ 0, -0.05, -0.05 }, .{ 2.05, 2, 0.05 });
}

test "volume and bounds: arc" {
    try measure(
        \\part(kind: :railing, body: sweep(circle(100mm), arc((1m,0m,0m),(0.8m,0.6m,0m),(0m,1m,0m))))
    , std.math.pi * std.math.pi * 0.05 * 0.05 / 2.0, .{ 0, 0, -0.05 }, .{ 1.05, 1.05, 0.05 });
}

test "volume and bounds: square" {
    try measure(
        \\part(kind: :plate, body: panel([(0m,0m,0m),(2m,0m,0m),(2m,4m,3m),(0m,4m,3m)], 200mm, edges: :square))
    , 2 * 5 * 0.2, .{ 0, -0.12, 0 }, .{ 2, 4, 3.16 });
}

test "volume and bounds: plumb" {
    try measure(
        \\part(kind: :plate, body: panel([(0m,0m,0m),(2m,0m,0m),(2m,4m,3m),(0m,4m,3m)], 200mm, edges: :plumb))
    , 2 * 4 * 0.25, .{ 0, 0, 0 }, .{ 2, 4, 3.25 });
}

test "volume and bounds: stairs" {
    try measure(
        \\stairs.straight(16, 250mm, 1m, 50mm, ground, top, "Timber")
    , 15 * 0.25 * 0.05, .{ 0, 0, 0.1375 }, .{ 1, 3.75, 2.8125 });
}

test "rejected geometry includes source coordinates, paths and measured dimensions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wall = "wall((0m,0m),(4m,0m),200mm,from: ground,to: top)";
    const front = "walls(plan,200mm,from: ground,to: top)";
    const part = "part(kind: :plate, body: ";
    const beam = "part(kind: :beam, body: box(1m,1m,1m))";
    const cheek = "wall((0m,0m),(0m,4m),200mm,from: gable,to: ground + 6m)";
    for ([_]struct { Text, Text }{
        .{ part ++ "panel([(0m,0m,0m),(1m,0m,0m),(1m,1m,0m),(0m,1m,12mm)], 1m))", "panel: point 4 is 12 mm off the plane of points 1 to 3" },
        .{ part ++ "panel([(0m,0m,0m),(1m,0m,0m),(1m,0m,1m)], 1m,edges: :plumb))", "panel: a vertical face cannot have plumb edges" },
        .{ part ++ "sweep(rectangle(1m,1m),line((0m,0m,0m),(1m,0m,0m))))", "sweep: a rectangle needs x: to orient it" },
        .{ part ++ "sweep(rectangle(1m,1m),polyline([(0m,0m,0m),(1m,0m,0m)])))", "sweep: only circle and chs can follow a polyline" },
        .{ "rail = l -> part(\"Rail\",kind: :member,body: box(1m,1m,l))\nassemble(left: rail(4.2m),right: rail(1960mm))", "part \"Rail\": left (4200 mm) and right (1960 mm) differ. Drop the code or use two." },
        .{ "assemble(front: " ++ wall ++ ") |> move(0m,0m,300mm)", "front: Ground fixes this wall's height, but the move around it lifts it 300 mm" },
        .{ "assemble(west: wall((0m,0m),(0m,4m),300mm,from: ground,to: roofs.gable(plan,200mm,top,45deg,0m,\"Slate\")))", "west: the roof stops 150 mm short of the wall's outer face" },
        .{ "assemble(left: wall((0m,0m),(1.3m,0m),200mm,from: ground,to: face([(0m,-1m,1m),(1.3m,-1m,-40mm),(1.3m,1m,-40mm),(0m,1m,1m)])))", "left: the wall top is 40 mm below its base, 1.3 m along the wall" },
        .{ "r = assemble(vault: part(kind: :slab, body: sweep(circle(1m),line((0m,0m,0m),(0m,0m,2m)))))\nassemble(east: wall((0m,0m),(0m,4m),200mm,from: ground,to: r))", "east: roof/vault is a sweep. Only panels can trim a wall." },
        .{ "assemble(east: wall((0m,0m),(0m,4m),200mm,from: ground,to: gable) |> host({W08: opening(1m,3.64m) |> at(3m)}))", "east/W08: window head 3.64 m is 140 mm above the roof underside at its north jamb" },
        .{ "assemble(walls: " ++ front ++ " |> host(south: {door: opening(1m,2m) |> at(540mm)}))", "walls/south/door: the opening starts 60 mm inside the corner with walls/west" },
        .{ "assemble(left: " ++ cheek ++ " |> host({light: opening(1m,1m) |> at(2m)}))", "left/light: an opening needs a wall that starts on a level" },
        .{ "assemble(kitchen: " ++ wall ++ ",hall: wall((2m,-1m),(2m,1m),200mm,from: ground,to: top)) |> join()", "join: kitchen and hall cross at (2 m, 0 m). End one of them there." },
        .{ "assemble(hall: " ++ wall ++ ",kitchen: wall((2m,1m),(2m,60mm),200mm,from: ground,to: top)) |> join()", "join: kitchen ends 40 mm inside hall. End it on hall's centreline or at its face." },
        .{ "w = q -> wall((0m,0m),q,200mm,from: ground,to: top)\nassemble(a: w((1m,0m)),b: w((0m,1m)),c: w((-1m,0m))) |> join()", "join: three walls end at (0 m, 0 m). A corner takes two." },
        .{ "assemble(first: slab(plan,200mm,top: ground) |> cut({stair: ring([(5m,5m),(6m,5m),(6m,6m)])}))", "first: cut \"stair\" overlaps no product" },
        .{ "assemble(south: " ++ wall ++ " |> host({door: opening(1m,2m,fill: assemble(x: " ++ beam ++ ")) |> at(2m)}))", "south/door: a fill is one product. Wrap the group in aggregate(…, :door)." },
        .{ beam ++ " |> properties(\"Pset_X\",{FireRating: [1]})", "properties: FireRating is a list. Use text, true or false, a number, a length or an angle." },
    }) |case| {
        var diag: eval.Diagnostic = .{};
        const raw = try evaluate(a, case[0]);
        try std.testing.expectError(error.InvalidGeometry, assembly.resolveWith(a, raw, &diag, null));
        try std.testing.expectEqualStrings(case[1], diag.message);
        try std.testing.expect(diag.line > 1 and diag.column > 0 and diag.file.len != 0);
    }
}

test "target house includes a space, joined walls and two independently filled openings" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: eval.Diagnostic = .{};
    const raw = try eval.evaluate(a, io, "examples/house.slopifc", &diag);
    const model = try components.author(a, raw, "House", "House");
    defer model.close();
    const saved = try ifc.Model.openBytes(a, try model.bytes());
    defer saved.close();
    try std.testing.expectEqual(4, (try saved.ofType("IfcRelConnectsPathElements")).len);
    try std.testing.expectEqual(2, (try saved.ofType("IfcRelFillsElement")).len);
    try std.testing.expectEqual(1, (try saved.ofType("IfcSpace")).len);
    try std.testing.expectEqual(1, (try saved.ofType("IfcBuildingStorey")).len);
    const window = (try saved.ofType("IfcWindow"))[0];
    try std.testing.expectApproxEqAbs(1.6, try saved.get(.real, window, "OverallWidth"), 1e-9);
}

test "poses factor out of types, and only an uncoded type changes on resize" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var previous: [2]Text = undefined;
    for ([_]Text{ "3m", "4m" }, 0..) |length, i| {
        const src = try std.mem.concat(a, u8, &.{
            "l = ", length,
            \\
            \\s = rectangle(100mm,200mm)
            \\p = part(kind: :beam,body: extrude(s,l))
            \\q = part(kind: :beam,body: sweep(s,line((0m,1m,0m),(l,1m,0m)),x: :z))
            \\r = part("Rail",kind: :beam,body: extrude(s,l))
            \\assemble(a: p,b: q,c: r)
        });
        const model = try components.author(a, try evaluate(a, src), if (i == 0) "Original" else "Renamed", "stable");
        defer model.close();
        const saved = try ifc.Model.openBytes(a, try model.bytes());
        defer saved.close();
        const types = try saved.ofType("IfcBeamType");
        try std.testing.expectEqual(2, types.len);
        try std.testing.expectEqual(2, (try saved.ofType("IfcRepresentationMap")).len);
        try std.testing.expectEqual(0, (try saved.ofType("IfcBuildingStorey")).len);
        for ([_]Text{ "a", "b", "c" }) |key| _ = try saved.byGuid(&components.guid("stable", "IfcBeam", &.{key}));
        for (types, 0..) |id, j| {
            const guid = try saved.get(.text, id, "GlobalId");
            if (i == 0) previous[j] = guid else try std.testing.expect(std.mem.eql(u8, previous[j], guid) == (j == 1));
        }
    }
}

test "length precision in representation maps" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = try evaluate(a,
        \\beam = l -> part(kind: :beam,body: box(1m,1m,l))
        \\assemble(first: beam(1m), close: beam(1000.004mm), longer: beam(1000.02mm))
    );
    const parts = (try assembly.resolve(a, raw)).products.items;
    try std.testing.expect(parts[0].definition == parts[1].definition);
    try std.testing.expect(parts[0].definition != parts[2].definition);
}

// Apply one editor override at a time, including edits that keep every key.
// Compare the resolved type and pose so a disconnected slider fails the test.
const Edit = struct { Text, Text, usize };
fn edits(entry: Text, cases: []const Edit) !void {
    var baseline: u64 = undefined;
    for (cases, 0..) |case, i| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const original = try std.Io.Dir.cwd().readFileAlloc(io, entry, a, .limited(1 << 20));
        const source = if (i == 0) original else try std.mem.replaceOwned(u8, a, original, case[0], case[1]);
        errdefer std.debug.print("editing {s}: {s} -> {s}\n", .{ entry, case[0], case[1] });
        var diag: eval.Diagnostic = .{};
        const raw = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = source }});
        const parts = (try assembly.resolve(a, raw)).products.items;
        try std.testing.expectEqual(case[2], parts.len);
        var h = std.hash.Wyhash.init(0);
        for (parts) |p| {
            if (p.definition) |def| h.update(def.key);
            h.update(std.mem.asBytes(&p.pose));
        }
        if (i == 0) baseline = h.final() else try std.testing.expect(h.final() != baseline);
    }
}

test "tower edits include a single-storey final band" {
    try edits("examples/diagrid.slopifc", &.{
        .{ "", "", 1711 },
        .{ "storeys = 36", "storeys = 8", 395 },
        .{ "storeys = 36", "storeys = 40", 1899 },
        .{ "storeys = 36", "storeys = 21", 1051 },
        .{ "bays = 18", "bays = 12", 1165 },
        .{ "bays = 18", "bays = 30", 2803 },
        .{ "belly = 29m", "belly = 24m", 1711 },
        .{ "belly = 29m", "belly = 34m", 1711 },
        .{ "crown = 12m", "crown = 7m", 1711 },
        .{ "crown = 12m", "crown = 17m", 1711 },
        .{ "rise = 4.2m", "rise = 3.2m", 1711 },
        .{ "rise = 4.2m", "rise = 5m", 1711 },
    });
}

test "dome edits change the supports, mesh, curvature and opening" {
    try edits("examples/dome.slopifc", &.{
        .{ "", "", 6591 },
        .{ "legs = 36", "legs = 24", 4395 },
        .{ "legs = 36", "legs = 48", 8787 },
        .{ "rows = 15", "rows = 8", 3567 },
        .{ "rows = 15", "rows = 20", 8751 },
        .{ "sphere = 47.79m", "sphere = 40m", 6591 },
        .{ "sphere = 47.79m", "sphere = 60m", 6591 },
        .{ "eye = 5.3m", "eye = 9m", 6591 },
    });
}

test "lattice edits include a partial top block and a larger room" {
    try edits("examples/lattice.slopifc", &.{
        .{ "", "", 5484 },
        .{ "pitch = 500mm", "pitch = 400mm", 5484 },
        .{ "pitch = 500mm", "pitch = 700mm", 5484 },
        .{ "height = 16", "height = 8", 2556 },
        .{ "height = 16", "height = 24", 8520 },
        .{ "height = 16", "height = 17", 6020 },
        .{ "room_width = 8", "room_width = 10", 5988 },
        .{ "room_depth = 12", "room_depth = 16", 4956 },
        .{ "width = 60mm", "width = 95mm", 5484 },
    });
}

test "overlapping roof faces switch within a wall, ignoring a storey below" {
    try measure(
        \\a = face([(0m,-1m,2m),(4m,-1m,6m),(4m,1m,6m),(0m,1m,2m)])
        \\b = face([(0m,-1m,6m),(4m,-1m,2m),(4m,1m,2m),(0m,1m,6m)])
        \\wall((0m,0m),(4m,0m),200mm,from: ground,to: assemble(up: a,down: b,below: a |> move(0m,0m,-7m)))
    , 4 * 0.2 * 3, .{ 0, -0.1, 0 }, .{ 4, 0.1, 4 });
}
test "a cut in its call frame misses a hollow core and reaches a second product" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = try evaluate(a,
        \\tube = part(kind: :member, body: extrude(chs(1m,wall: 10mm),2m))
        \\block = part(kind: :beam, body: box(1m,1m,1m)) |> move(-500mm,-500mm,3m)
        \\hole = ring([(-50mm,-50mm),(50mm,-50mm),(50mm,50mm),(-50mm,50mm)])
        \\assemble(shaft: tube,beam: block) |> cut({bore: hole}) |> place((4m,2m,0m),turn: 90deg)
    );
    const m = try assembly.resolve(a, raw);
    try std.testing.expectEqual(3, m.products.items.len);
    try std.testing.expectEqualStrings("beam/bore", try m.products.items[2].name(a));
}

test "every language reference block authors IFC4" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try std.Io.Dir.cwd().readFileAlloc(io, "docs/language-reference.md", a, .limited(1 << 20));
    var sections = std.mem.splitSequence(u8, doc, "~~~slopifc");
    _ = sections.next();
    var count: usize = 0;
    while (sections.next()) |block| {
        const end = std.mem.find(u8, block, "~~~") orelse return error.MissingEndFence;
        const entry = "reference.slopifc";
        var diag: eval.Diagnostic = .{};
        const raw = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = block[0..end] }});
        const model = try components.author(a, raw, "Example", "Example");
        defer model.close();
        const data = try @import("coordinates.zig").parse(a, raw, &diag.message);
        try @import("coordinate_ifc.zig").attach(a, model, "Example", data);
        const saved = try ifc.Model.openBytes(a, try model.bytes());
        defer saved.close();
        try @import("coordinate_ifc.zig").verify(saved, data);
        count += 1;
    }
    try std.testing.expect(count > 0);
}
