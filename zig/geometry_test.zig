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

const roof_panel = "r = face([(-1m,-1m,0m),(6m,-1m,0m),(6m,2m,0m),(-1m,2m,0m)])\n";
const trimmed = "wall((0m,0m),(5m,0m),200mm,from:ground,to:a)";

test "the inner storey fixes both the panel and the wall top" {
    try measure(roof_panel ++ "a = r |> place(on:top) |> place(on:level(\"Upper\",9m))\nassemble(roof:a,w:" ++ trimmed ++ ")", 3 + 21 * 0.16, .{ -1, -1, 0 }, .{ 6, 2, 3.16 });
}

test "the roof value inherits the group's storey" {
    try measure(roof_panel ++ "a = r |> move(0m,0m,2m)\nassemble(roof:a,w:" ++ trimmed ++ ") |> place(on:top)", 5 + 21 * 0.16, .{ -1, -1, 0 }, .{ 6, 2, 5.16 });
}

fn refuse(body: Text, reason: Text) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: eval.Diagnostic = .{};
    try std.testing.expectError(error.InvalidGeometry, assembly.resolveWith(a, try evaluate(a, body), &diag, null));
    try std.testing.expect(diag.line > 1 and std.mem.find(u8, diag.message, reason) != null);
}

test "a roof used only as a limit registers and obeys levels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const model = try components.author(a, try evaluate(a, roof_panel ++ "a = r |> place(on:level(\"H\",3m))\n" ++ trimmed), "House", "test");
    defer model.close();
    try std.testing.expectEqual(2, (try model.ofType("IfcBuildingStorey")).len);
    try refuse(roof_panel ++ "a = r |> place(on:top) |> move(0m,0m,1m)\n" ++ trimmed, "lifts it");
    try refuse(roof_panel ++ "a = r |> place(on:level(\"Ground\",3m))\n" ++ trimmed, "consistent elevation");
}

test "non-products in roof values are rejected before serialization" {
    inline for (.{ "x -> x", "1m" }) |extra| try refuse(roof_panel ++ "a = assemble(panel:r |> place(on:top),extra:" ++ extra ++ ")\n" ++ trimmed, "roof/extra");
}

test "the part of a lower roof beyond the wall cannot block the upper roof" {
    try measure(roof_panel ++ "a = assemble(high:r |> place(on:top),low:face([(0m,-1m,-2m),(10m,-1m,1m),(10m,1m,1m),(0m,1m,-2m)]))\n" ++ trimmed, 3, .{ 0, -0.1, 0 }, .{ 5, 0.1, 3 });
}

const joined_wall = "w = wall((0m,0m),(5m,0m),200mm,from:ground,to:top)\n";

test "join refuses coincident, reversed and offset parallel walls" {
    inline for (.{ "w", "wall((5m,0m),(0m,0m),200mm,from:ground,to:top)", "w |> move(0m,150mm)" }) |b|
        try refuse(joined_wall ++ "assemble(a:w,b:" ++ b ++ ") |> join()", "a and b overlap");
}

test "an angled end on the face would leave a wedge of overlap" {
    try refuse(joined_wall ++ "assemble(a:w,b:wall((1m,100mm),(3m,2.1m),200mm,from:ground,to:top)) |> join()", "centreline");
}

test "walls on successive storeys keep square ends even where their axes meet or cross" {
    inline for (.{ "0m", "2m" }) |x|
        try measure(joined_wall ++ "assemble(a:w,b:wall((" ++ x ++ ",-1m),(" ++ x ++ ",1m),200mm,from:top,to:top+3m)) |> join()", 4.2, .{ if (x[0] == '0') -0.1 else 0, -1, 0 }, .{ 5, 1, 6 });
}

test "sweep mitres must leave material along the full section" {
    try refuse("part(kind: :beam,body:sweep(circle(1m),polyline([(0m,0m,0m),(0m,0m,100mm),(0m,3m,100mm)])))", "points 1 and 2 needs more than 500 mm");
    try refuse("part(kind: :beam,body:sweep(circle(1m),polyline([(0m,0m,0m),(2m,0m,0m),(2m,1m,0m),(0m,1m,0m)])))", "points 2 and 3 needs more than 1000 mm");
}

test "slabs use the solid dimension tolerance" {
    try refuse("slab(plan,0.00000001mm,top:ground)", "greater than 0.01 mm");
}

test "a reflex first turn does not reverse the panel" {
    try measure("part(kind: :plate,body:panel([(3m,1m,0m),(1m,1m,0m),(1m,3m,0m),(0m,3m,0m),(0m,0m,0m),(3m,0m,0m)],1m))", 5, .{ 0, 0, 0 }, .{ 3, 3, 1 });
}

const plate = "p = part(kind: :plate,body:box(1m,2m,3m))\n";
fn uniqueIds(body: Text) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const model = try components.author(a, try evaluate(a, body), "House", "test");
    defer model.close();
    const saved = try ifc.Model.openBytes(a, try model.bytes());
    defer saved.close();
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (try saved.ofType("IfcRoot")) |id| {
        const gid = try saved.get(.text, id, "GlobalId");
        try std.testing.expect(!(try seen.getOrPut(a, gid)).found_existing);
    }
}

test "relationships and properties distinguish owners sharing a key path" {
    try uniqueIds(plate ++ "p |> properties(\"S\",{K:1}) |> aggregate(:roof) |> properties(\"S\",{K:2}) |> aggregate(:assembly)");
}

test "space decomposition cannot collide with aggregate keys" {
    try uniqueIds(plate ++ "assemble(spaces:assemble(x:p) |> aggregate(:assembly),r:space(plan,\"R\",from:level(\"children\",0m),to:top))");
}

test "material relationships distinguish types from products" {
    try uniqueIds("assemble(a:part(\"M\",kind: :member,material:\"A\",body:box(1m,1m,1m)),definitions:{\"code/M\":slab(plan,100mm,top:ground,material:\"B\")})");
}

test "spaces are spatial structure, never aggregate components" {
    try refuse("assemble(room:space(plan,\"R\",from:ground,to:top)) |> aggregate(:assembly)", "belongs to a storey");
}

test "only a cut after host passes through the filling" {
    const hosted = " |> host({a:opening(1m,2m,fill:part(kind: :plate,body:box(1m,100mm,2m))) |> at(2m)})";
    const cut = " |> cut({b:ring([(1.75m,-200mm),(2.25m,-200mm),(2.25m,200mm),(1.75m,200mm)])})";
    try measure(joined_wall ++ "w" ++ hosted ++ cut, 2.6, .{ 0, -0.1, 0 }, .{ 5, 0.1, 3 });
    try measure(joined_wall ++ "w" ++ cut ++ hosted, 2.7, .{ 0, -0.1, 0 }, .{ 5, 0.1, 3 });
}

test "four panes have no matching IFC4 partition enumeration" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const entry = "panes.slopifc";
    var diag: eval.Diagnostic = .{};
    const raw = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = "import \"std:windows\" as win\n" ++ header ++ joined_wall ++ "w |> host({a:win.window(2m,1m,panes:4) |> at(2m)})" }});
    const model = try components.author(a, raw, "House", "test");
    defer model.close();
    try std.testing.expect(std.mem.find(u8, try model.bytes(), ".WINDOW.,.NOTDEFINED.") != null);
}

const hole = " |> cut({x:ring([(200mm,200mm),(800mm,200mm),(800mm,800mm),(200mm,800mm)])})";

test "keys for hosted openings and cuts share the product namespace" {
    try refuse(plate ++ "p" ++ hole ++ hole, "duplicate opening key");
    try refuse(joined_wall ++ "w |> host({x:opening(1m,2m) |> at(3m)}) |> cut({x:rect(1m,1m)})", "duplicate opening key");
    try refuse(plate ++ "p |> aggregate(:assembly) |> aggregate(:assembly)", "duplicate aggregate");
}

test "invalid space relationships and oversized IFC names fail during check" {
    const room = "space(plan,\"R\",from:ground,to:top)";
    try refuse(room ++ hole, "space cannot have a cut");
    try refuse(joined_wall ++ "w |> host({x:opening(1m,2m,fill:" ++ room ++ ") |> at(2m)})", "space cannot fill");
    try refuse(plate ++ "{\"" ++ @as([256]u8, @splat('x')) ++ "\":p}", "at most 255");
}

test "type conflict names the differing dimension and keys cannot be empty" {
    try refuse("f = x -> part(\"X\",kind: :beam,body:box(x,1m,1m))\nassemble(a:f(1m),b:f(2m))", "a (width 1000 mm) and b (width 2000 mm)");
    try refuse(plate ++ "{\"\":p}", "key cannot be empty");
}

test "an empty placement creates no storey and a turn defaults to the origin" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const model = try components.author(a, try evaluate(a, plate ++ "{a:p,b:{} |> place(on:top)}"), "House", "test");
    defer model.close();
    try std.testing.expectEqual(0, (try model.ofType("IfcBuildingStorey")).len);
    try measure(plate ++ "p |> place(turn:90deg)", 6, .{ -2, 0, 0 }, .{ 0, 1, 3 });
}

test "a long pipeline evaluates sequentially and still serializes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const stages: [180]Text = @splat(" |> move(1m,0m)");
    const body = try std.mem.concat(a, u8, &.{ plate ++ "p", try std.mem.concat(a, u8, &stages) });
    try measure(body, 6, .{ 180, 0, 0 }, .{ 181, 2, 3 });
    _ = try std.json.Stringify.valueAlloc(a, try evaluate(a, body), .{});
}
