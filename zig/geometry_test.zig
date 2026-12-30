//! End-to-end checks measure the triangles of the serialized IFC, including
//! instances, clipping results and voids. All expected dimensions are metres.
const std = @import("std");
const ifc = @import("slopifc");
const eval = @import("eval.zig");
const components = @import("components.zig");
const assembly = @import("assembly.zig");
const f = @import("frames.zig");
const g = @import("geometry.zig");
const io = std.testing.io;
const Text = []const u8;
const header =
    \\import "std:profiles" as sections
    \\import "std:roofs" as roofs
    \\import "std:stairs" as stairs
    \\import "std:windows" as win
    \\import "std:layout" as layout
    \\ground = level("Ground", 0m)
    \\top = ground + 3m
    \\plan = rect(4m, 4m)
    \\layered = layers("Wall", [layer("A", 50mm), layer("B", 150mm)])
    \\gable = roofs.gable(plan, top, 45deg, overhang: 1m, thickness: 200mm, material: "Steel")
    \\face = pts -> part(kind: :slab, body: panel(pts, 160mm, edges: :plumb))
    \\
;
fn evaluate(a: std.mem.Allocator, body: Text) !@import("value.zig").Value {
    const src = try std.mem.concat(a, u8, &.{ header, body });
    var diag: eval.Diagnostic = .{};
    const entry = "geometry.slopifc";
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
    try components.write(a, raw, "Geometry", "test", file);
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

test "named stock offsets stay in the solid placement for extrusions and sweeps" {
    try measure(
        \\s = rectangle(200mm,500mm) |> named_profile("R")
        \\assemble(a:part(kind: :beam,body:extrude(s,6m)),
        \\         b:part(kind: :beam,body:extrude(s |> move(1m,0m),7m)))
    , 1.3, .{ -0.1, -0.25, 0 }, .{ 1.1, 0.25, 7 });
    try measure(
        \\s = rectangle(200mm,500mm) |> named_profile("R")
        \\beam = by -> sweep(s |> move(by,0m),line((0m,0m,0m),(6m,0m,0m)),x: :y)
        \\assemble(a:part(kind: :beam,body:[beam(-1m),beam(1m)]))
    , 1.2, .{ 0, -1.1, -0.25 }, .{ 6, 1.1, 0.25 });
}

test "standard steel sections span their stated envelope and keep their axes" {
    const lo = f.V{ -0.05, -0.06, 0 };
    const hi = f.V{ 0.05, 0.06, 1 };
    for ([_]struct { Text, f64 }{
        .{ "rhs(100mm, 120mm, 8mm)", 3264 },
        .{ "wide_flange(100mm, 120mm, 8mm, 10mm)", 2800 },
        .{ "channel(100mm, 120mm, 8mm, 10mm)", 2800 },
        .{ "tee(100mm, 120mm, 8mm, 10mm)", 1880 },
        .{ "zed(100mm, 120mm, 8mm, 10mm)", 1880 },
        .{ "angle(100mm, 120mm, 8mm)", 1696 },
    }) |case| {
        const section, const area_mm2 = case;
        const angle = std.mem.startsWith(u8, section, "angle");
        const source = try std.fmt.allocPrint(std.testing.allocator, "part(kind: :beam, body: extrude(sections.{s}, 1m))", .{section});
        defer std.testing.allocator.free(source);
        try measure(source, area_mm2 / 1e6, if (angle) .{ 0, 0, 0 } else lo, if (angle) .{ 0.1, 0.12, 1 } else hi);
    }
}

test "standard sections explain impossible walls, webs and flanges before drawing a ring" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const entry = "invalid.slopifc";
    for ([_]struct { Text, Text, Text }{
        .{ "rhs(100mm, 100mm, 99mm)", "rhs wall is 99mm", "50mm" },
        .{ "rhs(120mm, 100mm, 50mm)", "rhs wall is 50mm", "50mm" },
        .{ "rhs(100mm, 120mm, -1mm)", "rhs wall is -1mm", "50mm" },
        .{ "angle(90mm, 100mm, 90mm)", "angle thickness is 90mm", "90mm" },
        .{ "tee(100mm, 120mm, 100mm, 5mm)", "tee web is 100mm", "100mm" },
        .{ "tee(100mm, 120mm, 5mm, 121mm)", "tee flange is 121mm", "120mm" },
        .{ "wide_flange(100mm, 120mm, 101mm, 5mm)", "wide_flange web is 101mm", "100mm" },
        .{ "wide_flange(100mm, 120mm, 5mm, 60mm)", "wide_flange flange is 60mm", "60mm" },
        .{ "channel(100mm, 120mm, 0mm, 5mm)", "channel web is 0mm", "100mm" },
        .{ "channel(100mm, 120mm, 5mm, 61mm)", "channel flange is 61mm", "60mm" },
        .{ "zed(100mm, 120mm, 100mm, 5mm)", "zed web is 100mm", "100mm" },
        .{ "zed(100mm, 120mm, 5mm, 60mm)", "zed flange is 60mm", "60mm" },
    }) |case| {
        const source = try std.mem.concat(a, u8, &.{ "import \"std:profiles\" as s\ns.", case[0] });
        var diag: eval.Diagnostic = .{};
        try std.testing.expectError(error.EvaluationFailed, eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = source }}));
        try std.testing.expect(std.mem.indexOf(u8, diag.message, case[1]) != null);
        const limit = try std.mem.concat(a, u8, &.{ case[2], " (in std:profiles:" });
        try std.testing.expect(std.mem.indexOf(u8, diag.message, limit) != null);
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
        \\walk = (i, x, z) -> (x, i * 250mm, z)
        \\stairs.flight(walk, 16, 187.5mm, 1m, 250mm, tread: 50mm)
    , 15 * 0.25 * 0.05, .{ 0, 0, 0.1375 }, .{ 1, 3.75, 2.8125 });
}

test "rejected geometry includes source coordinates, paths and measured dimensions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wall = "wall((0m,0m),(4m,0m),200mm,from: ground,to: top)";
    const front = "walls(plan,200mm,from: ground,to: top)";
    const part = "part(kind: :plate, body: ";
    const a_section = "a section is a rectangle, circle, chs or profile. Write profile(ring([...])) for an outline";
    const beam = "part(kind: :beam, body: box(1m,1m,1m))";
    const cheek = "wall((0m,0m),(0m,4m),200mm,from: gable,to: ground + 6m)";
    for ([_]struct { Text, Text }{
        .{ "assemble(south: " ++ wall ++ " |> host({light: opening(ring([(0m,0m),(1m,0m),(1m,1m)])) |> at(2m)}))", "south/light: opening: " ++ a_section },
        .{ "assemble(south: " ++ wall ++ " |> host({light: opening(box(1m,1m,1m)) |> at(2m)}))", "south/light: opening: " ++ a_section },
        .{ part ++ "extrude(ring([(0m,0m),(1m,0m),(1m,1m)]), 1m))", "ring: " ++ a_section },
        .{ part ++ "sweep(circle(100mm), polyline([(0m,0m,0m),(1m,0m,0m),(0m,0m,0m)])))", "sweep: the path turns back at point 2" },
        .{ part ++ "sweep(rectangle(1m,1m), line((0m,0m,0m),(1m,0m,0m)), x: :x))", "sweep: the path runs along x: at point 1. Choose another x:" },
        .{ part ++ "subtract(box(1m,1m,1m), 5))", "subtract: cut with a solid or a list of solids" },
        .{ part ++ "loft(5))", "loft: supply a list of sections, each a list of 3D points" },
        .{ part ++ "surface([1, 2], 1m))", "surface: supply a list of rows, each a list of 3D points" },
        .{ part ++ "sweep(circle(1m), polyline(5)))", "sweep: a polyline or curve takes a list of 3D points" },
        .{ part ++ "extrude(profile(plan, holes: [rectangle(1m,1m)]), 1m))", "profile: hole 1 is a rectangle. Holes are rings or circles" },
        .{ part ++ "extrude(profile(plan, holes: [circle(1m) |> move(1m,1m), chs(1m, wall: 10mm)]), 1m))", "profile: hole 2 is a chs. Holes are rings or circles" },
        .{ part ++ "extrude(profile(plan, holes: circle(1m)), 1m))", "profile: holes: takes a list of rings or circles" },
        .{ part ++ "panel([(0m,0m,0m),(1m,0m,0m),(1m,1m,0m),(0m,1m,12mm)], 1m))", "panel: point 4 is 12 mm off the plane of points 1 to 3" },
        .{ part ++ "panel([(0m,0m,0m),(1m,0m,0m),(1m,0m,1m)], 1m,edges: :plumb))", "panel: a vertical face cannot have plumb edges" },
        .{ part ++ "sweep(rectangle(1m,1m),line((0m,0m,0m),(1m,0m,0m))))", "sweep: a rectangle needs x: to orient it" },
        .{ part ++ "sweep(rectangle(1m,1m),polyline([(0m,0m,0m),(1m,0m,0m)])))", "sweep: a rectangle needs x: to orient it" },
        .{ "rail = l -> part(\"Rail\",kind: :member,body: box(1m,1m,l))\nassemble(left: rail(4.2m),right: rail(1960mm))", "part \"Rail\": left (4200 mm) and right (1960 mm) differ. Drop the code or use two." },
        .{ "assemble(front: " ++ wall ++ ") |> move(0m,0m,300mm)", "front: Ground fixes this wall's height, but the move around it lifts it 300 mm" },
        .{ "assemble(west: wall((0m,0m),(0m,4m),300mm,from: ground,to: roofs.gable(plan,top,45deg,overhang: 0m)))", "west: the roof stops 150 mm short of the wall's outer face" },
        .{ "assemble(left: wall((0m,0m),(1.3m,0m),200mm,from: ground,to: face([(0m,-1m,1m),(1.3m,-1m,-40mm),(1.3m,1m,-40mm),(0m,1m,1m)])))", "left: the wall top is 40 mm below its base, 1.3 m along the wall" },
        .{ "r = assemble(vault: part(kind: :slab, body: sweep(circle(1m),line((0m,0m,0m),(0m,0m,2m)))))\nassemble(east: wall((0m,0m),(0m,4m),200mm,from: ground,to: r))", "east: roof/vault is a sweep. Only panels can trim a wall." },
        .{ "assemble(east: wall((0m,0m),(0m,4m),200mm,from: ground,to: gable) |> host({W08: opening(1m,3.64m) |> at(3m)}))", "east/W08: opening head 3.64 m is 140 mm above the roof underside at its north jamb" },
        .{ "assemble(walls: " ++ front ++ " |> host(south: {door: opening(1m,2m) |> at(540mm)}))", "walls/south/door: the opening starts 60 mm inside the corner with walls/west" },
        .{ "assemble(left: " ++ cheek ++ " |> host({light: opening(1m,1m) |> at(2m)}))", "left/light: an opening needs a wall that starts on a level" },
        .{ "assemble(kitchen: " ++ wall ++ ",hall: wall((2m,-1m),(2m,1m),200mm,from: ground,to: top)) |> join()", "join: kitchen and hall cross at (2 m, 0 m). End one of them there." },
        .{ "assemble(hall: " ++ wall ++ ",kitchen: wall((2m,1m),(2m,60mm),200mm,from: ground,to: top)) |> join()", "join: kitchen ends 40 mm inside hall. End it on hall's line or at its face." },
        .{ "assemble(first: slab(plan,200mm,top: ground) |> cut({stair: ring([(5m,5m),(6m,5m),(6m,6m)])}))", "first: cut \"stair\" overlaps no product" },
        .{ "assemble(south: " ++ wall ++ " |> host({door: opening(1m,2m,fill: assemble(x: " ++ beam ++ ")) |> at(2m)}))", "south/door: a fill is one product. Wrap the group in aggregate(…, :door)." },
        .{ beam ++ " |> properties(\"Pset_X\",{FireRating: [1]})", "properties: FireRating is a list. Use text, true or false, a number, a length, an area, a volume or an angle." },
    }) |case| {
        var diag: eval.Diagnostic = .{};
        const raw = try evaluate(a, case[0]);
        try std.testing.expectError(error.InvalidGeometry, assembly.resolveWith(a, raw, &diag, null));
        try std.testing.expectEqualStrings(case[1], diag.message);
        try std.testing.expect(diag.line > 1 and diag.column > 0 and diag.file.len != 0);
    }
}

test "upright keeps a level section X through a change of slope and requires a vertical reference" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const setup =
        \\start = (0m,0m,0m)
        \\section = sections.wide_flange(200mm,500mm,10mm,16mm)
        \\beam = end_point -> layout.upright(start,end_point,section,"Steel",kind: :beam)
        \\
    ;
    const m = try assembly.resolve(a, try evaluate(a, setup ++
        \\assemble(before: beam((6m,0m,2.90m)), after: beam((6m,0m,2.91m)),
        \\  across: beam((0m,4m,-1m)), post: layout.upright(start,(0m,0m,3m),section,"Steel",x: :x))
    ));
    for ([_]Text{ "before", "after", "across", "post" }, [_]f.V{ f.Y, f.Y, .{ -1, 0, 0 }, f.X }) |name, expected| {
        const p = try product(m, name);
        try std.testing.expectApproxEqAbs(0, f.norm(f.sub(expected, p.pose.x)), 1e-10);
        if (p.pose.z[2] != 1) try std.testing.expect(f.cross(p.pose.z, p.pose.x)[2] > 0);
    }
    const entry = "vertical.slopifc";
    var diag: eval.Diagnostic = .{};
    try std.testing.expectError(error.EvaluationFailed, eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = header ++ setup ++ "beam((0m,0m,3m))" }}));
    try std.testing.expect(std.mem.find(u8, diag.message, "give x: for a vertical member") != null);
}

test "wall openings compare actual circles and profiles in the elevation of the wall" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const setup =
        \\w = wall((1m,2m),(1m,6m),200mm,from: ground,to: top)
        \\first = opening(circle(1m),sill: 0.5m) |> at(1.5m)
        \\square = opening(1m,1m,sill: 0.5m) |> at(1.5m)
        \\round = opening(circle(1m) |> move(2m,3m),sill: 1.3m) |> at(2.3m)
        \\low = opening(profile(ring([(0m,0m),(1m,0m),(0m,1m)])),sill: 0.5m) |> at(1.5m)
        \\high = opening(profile(ring([(1m,0m),(1m,1m),(0m,1m)])),sill: 0.6m) |> at(1.6m)
        \\
    ;
    for ([_]Text{
        "w |> host({a:first,b:round})",
        "w |> host({a:first,b:opening(circle(1m),sill:1.3m) |> at(2.1m)})", // tangent
        "w |> host({a:square,b:opening(circle(1m),sill:1.4m) |> at(2.4m)})",
        "w |> host({a:opening(circle(1m),sill:1.4m) |> at(2.4m),b:square})",
        "w |> host({a:low,b:high})",
    }) |case| {
        const raw = try evaluate(a, try std.mem.concat(a, u8, &.{ setup, case }));
        const model = try components.author(a, raw, "Wall", "test");
        defer model.close();
        try std.testing.expectEqual(2, (try model.ofType("IfcRelVoidsElement")).len);
    }
    try refuse(setup ++ "w |> host({a:first,b:opening(circle(1m),sill:1.3m) |> at(2.09m)})", "opening overlaps");
    try refuse(setup ++ "w |> host({a:square,b:round})", "opening overlaps");
    try refuse(setup ++ "w |> host({a:low,b:square})", "opening overlaps");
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
        try @import("coordinate_ifc.zig").attach(a, model, "Example", data, false);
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

test "window marks and a scheduled type survive sill and placement edits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]Text{ "900mm", "950mm" }) |sill| {
        const source = try std.mem.concat(a, u8, &.{
            joined_wall ++
                "rows = { W01: win.Station(code: \"Custom\", centre: 1m, sill: 750mm), W02: win.Station(code: \"Custom\", centre: 4m, sill: ",
            sill,
            ") }\nassemble(front: w |> host(win.schedule(rows, {Custom: win.W18}))) |> place(turn: 32deg)",
        });
        const model = try components.author(a, try evaluate(a, source), "House", "test");
        defer model.close();
        const saved = try ifc.Model.openBytes(a, try model.bytes());
        defer saved.close();
        const types = try saved.ofType("IfcWindowType");
        try std.testing.expectEqual(1, types.len);
        try std.testing.expectEqualStrings("Custom", try saved.get(.text, types[0], "Name"));
        const windows = try saved.ofType("IfcWindow");
        try std.testing.expectEqual(2, windows.len);
        for (windows, [_]Text{ "W01", "W02" }) |id, mark| {
            try std.testing.expectEqualStrings(mark, try saved.get(.text, id, "Tag"));
            const expected = components.guid("test", "IfcWindow", &.{ "front", mark, "fill" });
            try std.testing.expectEqualStrings(&expected, try saved.get(.text, id, "GlobalId"));
        }
        const links = try saved.read(struct { RelatingType: u64, RelatedObjects: []const u64 }, try saved.ofType("IfcRelDefinesByType"));
        for (links) |link| {
            if (link.RelatingType != types[0]) continue;
            try std.testing.expectEqualSlices(u64, windows, link.RelatedObjects);
            break;
        } else return error.MissingTypeRelation;
    }
}

test "joinery catalogue checks compare specifications in the local frame" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pair = joined_wall ++
        \\front = w |> host({W01:win.at_centre(win.W18,1m,900mm),D01:win.door(1m,2m,code:"D-A") |> at(4m)})
        \\assemble(a:front, b:front |> place((8m,3m),turn:37deg))
    ;
    const model = try components.author(a, try evaluate(a, pair), "House", "test");
    defer model.close();
    inline for (.{ .{ "IfcWindowType", "W18" }, .{ "IfcDoorType", "D-A" } }) |row| {
        const types = try model.ofType(row[0]);
        try std.testing.expectEqual(1, types.len);
        try std.testing.expectEqualStrings(row[1], try model.get(.text, types[0], "Name"));
    }
    const uncoded = try assembly.resolve(a, try evaluate(a, joined_wall ++
        \\doors = w |> host({a:win.door(1m,2m) |> at(1m),b:win.door(1m,2m,role: :single_swing_right) |> at(4m)})
        \\assemble(a:doors, b:doors |> place((8m,3m),turn:37deg))
    ));
    try std.testing.expectEqual(2, uncoded.joinery.count());
    for (uncoded.joinery.values()) |item| try std.testing.expectEqual(2, item.members.items.len);
    const prefix = joined_wall ++ "w |> host({a:win.door(1m,2m,code:\"D\") |> at(1m),b:";
    for ([_]Text{
        "win.door(900mm,2m,code:\"D\")",
        "win.door(1m,2m,role: :single_swing_right,code:\"D\")",
        "win.door(1m,2m,material:\"Steel\",code:\"D\")",
    }) |other| try refuse(try std.mem.concat(a, u8, &.{ prefix, other, " |> at(4m)})" }), "different specification");
    try refuse("part(kind: :plate, body:box(1m,1m,1m)) |> aggregate(:assembly,code:\"A\")", "only to doors and windows");
    const rated =
        \\d = (ref, rating) -> aggregate(assemble(leaf:part(kind: :plate,body:box(1m,50mm,2m))),:door,code:"D1")
        \\  |> properties("Pset_DoorCommon",{FireRating:rating,Reference:ref})
        \\
    ;
    try refuse(rated ++ "assemble(a:d(\"A\",\"EI30\"),b:d(\"B\",\"EI60\"))", "different specification");
    const same = try assembly.resolve(a, try evaluate(a, rated ++ "assemble(a:d(\"A\",\"EI30\"),b:d(\"B\",\"EI30\"))"));
    try std.testing.expectEqual(1, same.joinery.count());
    try refuse(joined_wall ++ "assemble(a:w,b:w |> move(0m,2m)) |> quantities(\"Order\",{Cubes:3})", "choose one product");
}

test "join refuses coincident, reversed and offset parallel walls" {
    inline for (.{ "w", "wall((5m,0m),(0m,0m),200mm,from:ground,to:top)", "w |> move(0m,150mm)" }) |b|
        try refuse(joined_wall ++ "assemble(a:w,b:" ++ b ++ ") |> join()", "a and b overlap");
}

test "an angled end on the face would leave a wedge of overlap" {
    try refuse(joined_wall ++ "assemble(a:w,b:wall((1m,100mm),(3m,2.1m),200mm,from:ground,to:top)) |> join()", "the other wall's line");
}

test "walls on successive storeys keep square ends even where their axes meet or cross" {
    inline for (.{ "0m", "2m" }) |x|
        try measure(joined_wall ++ "assemble(a:w,b:wall((" ++ x ++ ",-1m),(" ++ x ++ ",1m),200mm,from:top,to:top+3m)) |> join()", 4.2, .{ if (x[0] == '0') -0.1 else 0, -1, 0 }, .{ 5, 1, 6 });
}

test "a body of several kinds takes a representation type that admits them all" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const solids =
        \\b = box(1m,1m,1m)
        \\c = b |> subtract(box(500mm,500mm,2m))
        \\l = loft([[(5m,0m,0m),(6m,0m,0m),(5m,1m,0m)], (5m,0m,1m)])
        \\rod = sweep(circle(50mm), polyline([(0m,3m,0m),(1m,3m,0m),(1m,4m,0m)]))
        \\
    ;
    for ([_]struct { Text, Text, []const Text }{
        .{ "[b, b |> move(2m,0m,0m)]", "SweptSolid", &.{ "IfcExtrudedAreaSolid", "IfcExtrudedAreaSolid" } },
        .{ "[rod, b]", "AdvancedSweptSolid", &.{ "IfcSweptDiskSolidPolygonal", "IfcExtrudedAreaSolid" } },
        .{ "[c]", "CSG", &.{"IfcBooleanResult"} },
        .{ "[l]", "Tessellation", &.{"IfcTriangulatedFaceSet"} },
        .{ "[c, b]", "SolidModel", &.{ "IfcCsgSolid", "IfcExtrudedAreaSolid" } },
        .{ "[l, b]", "SurfaceOrSolidModel", &.{ "IfcTriangulatedFaceSet", "IfcExtrudedAreaSolid" } },
        .{ "[c, l]", "SurfaceOrSolidModel", &.{ "IfcCsgSolid", "IfcTriangulatedFaceSet" } },
    }) |case| {
        const model = try components.author(a, try evaluate(a, try std.mem.concat(a, u8, &.{ solids, "part(kind: :beam, body: ", case[0], ")" })), "Mix", "test");
        defer model.close();
        const map = (try model.ofType("IfcRepresentationMap"))[0];
        const rep = try model.get(.ref, map, "MappedRepresentation");
        try std.testing.expectEqualStrings(case[1], try model.get(.text, rep, "RepresentationType"));
        const row = try model.read(struct { Items: []const u64 }, &.{rep});
        try std.testing.expectEqual(case[2].len, row[0].Items.len);
        for (case[2], row[0].Items) |class, id| try std.testing.expect(std.ascii.eqlIgnoreCase(class, try model.typeName(id)));
    }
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
    const raw = try evaluate(a, joined_wall ++ "w |> host({a:win.window(2m,1m,panes:4) |> at(2m)})");
    const model = try components.author(a, raw, "House", "test");
    defer model.close();
    try std.testing.expect(std.mem.find(u8, try model.bytes(), ".WINDOW.,.NOTDEFINED.") != null);
}

const hole = " |> cut({x:ring([(200mm,200mm),(800mm,200mm),(800mm,800mm),(200mm,800mm)])})";

test "keys for hosted openings and cuts share the product namespace" {
    try refuse(plate ++ "p" ++ hole ++ hole, "duplicate opening key");
    const hosted = " |> host({x:opening(1m,2m) |> at(3m)})";
    try refuse(joined_wall ++ "w" ++ hosted ++ hosted, "duplicate opening key");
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
    try refuse("f = x -> part(\"X\",kind: :beam,body:box(x,1m,1m))\nassemble(a:f(1m),b:f(1000.02mm))", "1000.02 mm");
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

fn catalogue(a: std.mem.Allocator, entry: Text, changes: []const struct { Text, Text }) !assembly.Assembly {
    var source: Text = try std.Io.Dir.cwd().readFileAlloc(io, entry, a, .limited(1 << 20));
    for (changes) |edit| {
        try std.testing.expectEqual(1, std.mem.count(u8, source, edit[0]));
        source = try std.mem.replaceOwned(u8, a, source, edit[0], edit[1]);
    }
    var diag: eval.Diagnostic = .{};
    errdefer std.debug.print("{s}\n{s}:{d}: {s}\n", .{ source, diag.file, diag.line, diag.message });
    const raw = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = source }});
    return assembly.resolveWith(a, raw, &diag, null);
}

fn onStep(stair: *assembly.Product, foot: f.V) bool {
    for (stair.children.items) |p| {
        if (!std.mem.eql(u8, p.class, "IfcStairFlight") and !std.mem.eql(u8, p.class, "IfcSlab")) continue;
        for (p.definition.?.body) |s| {
            const q = p.pose.compose(s.pose).inverse().pointAt(foot);
            if (@abs(q[2] - s.depth) > 1e-6) continue;
            if (s.panel) {
                if (@import("plan.zig").inside(s.section.outer, q[0..2].*)) return true;
            } else if (@abs(q[0]) <= s.section.width / 2 and @abs(q[1]) <= s.section.depth / 2) return true;
        }
    }
    return false;
}

test "stair catalogue edits keep posts on steps and handrails on posts" {
    for ([_]Text{ "2.4m", "2.8m", "3.5m", "3m" }, [_]usize{ 14, 16, 20, 17 }) |height, risers|
        for ([_]Text{ "0.8m", "1.4m" }) |width|
            for ([_]Text{ "15deg", "30deg" }) |step|
                for ([_]Text{ "250mm", "300mm" }) |going| {
                    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
                    defer arena.deinit();
                    const m = try catalogue(arena.allocator(), "examples/stairs.slopifc", &.{
                        .{ "2.8m", height },  .{ "width = 1m", try std.mem.concat(arena.allocator(), u8, &.{ "width = ", width }) },
                        .{ "22.5deg", step }, .{ "280mm", going },
                    });
                    try checkStairs(m, risers);
                };
}

fn checkStairs(m: assembly.Assembly, risers: usize) !void {
    var stairs: usize = 0;
    var rails: usize = 0;
    for (m.products.items) |p| {
        if (std.mem.eql(u8, p.class, "IfcStair")) {
            var steps: usize = 0;
            for (p.children.items) |child| {
                if (std.mem.eql(u8, child.class, "IfcStairFlight")) steps += child.definition.?.body.len + 1;
            }
            try std.testing.expectEqual(risers, steps);
            stairs += 1;
        }
        if (!std.mem.eql(u8, p.class, "IfcRailing")) continue;
        rails += 1;
        const solids = p.definition.?.body;
        const grip = solids[solids.len - 1];
        try std.testing.expectEqual(solids.len - 1, grip.line.len);
        for (solids[0 .. solids.len - 1], grip.line) |post, vertex| {
            const foot = p.pose.pointAt(post.pose.origin);
            try std.testing.expect(onStep(p.parent.?, foot));
            const head = post.pose.pointAt(.{ 0, 0, post.depth });
            try std.testing.expect(f.norm(f.sub(head, grip.pose.pointAt(vertex))) < 1e-6);
        }
    }
    try std.testing.expectEqual(4, stairs);
    try std.testing.expectEqual(7, rails);
}

test "roof catalogue edits cover every joined wall and keep both windows" {
    for ([_]Text{ "10deg", "30deg", "60deg" }) |pitch|
        for ([_]struct { Text, Text }{ .{ "6m", "6m" }, .{ "12m", "5m" }, .{ "5m", "12m" } }) |size|
            for ([_]Text{ "0mm", "800mm" }) |overhang|
                for ([_]Text{ "150mm", "400mm" }) |wall|
                    for ([_]Text{ "2", "6" }, [_]usize{ 4, 12 }) |teeth, slopes| {
                        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
                        defer arena.deinit();
                        const a = arena.allocator();
                        const m = try catalogue(a, "examples/roofs.slopifc", &.{
                            .{ "25deg", pitch },    .{ "7m", size[0] }, .{ "depth = 5m", try std.mem.concat(a, u8, &.{ "depth = ", size[1] }) },
                            .{ "450mm", overhang }, .{ "250mm", wall }, .{ "teeth = 3", try std.mem.concat(a, u8, &.{ "teeth = ", teeth }) },
                        });
                        // The sawtooth has one flat eave more when it overhangs.
                        try checkRoofs(m, slopes + @intFromBool(!std.mem.eql(u8, overhang, "0mm")));
                    };
}

fn checkRoofs(m: assembly.Assembly, faces: usize) !void {
    var roofs: usize = 0;
    var walls: usize = 0;
    var windows: usize = 0;
    for (m.products.items) |p| {
        if (std.mem.eql(u8, p.class, "IfcRoof")) {
            roofs += 1;
            if (std.mem.eql(u8, p.path[0], "sawtooth")) try std.testing.expectEqual(faces, p.children.items.len);
        }
        if (std.mem.eql(u8, p.class, "IfcWall")) {
            try std.testing.expect(p.host.?.to.panels.items.len > 0);
            walls += 1;
        }
        if (std.mem.eql(u8, p.class, "IfcWindow")) windows += 1;
    }
    try std.testing.expectEqual(7, roofs);
    try std.testing.expectEqual(28, walls);
    try std.testing.expectEqual(14, windows);
}

// Edit the same top-level assignments that a reader would change, one at a time.
fn editExample(a: std.mem.Allocator, name: Text, before: Text, after: Text) !assembly.Assembly {
    errdefer std.debug.print("{s}: {s} -> {s}\n", .{ name, before, after });
    return catalogue(a, try std.fmt.allocPrint(a, "examples/{s}.slopifc", .{name}), &.{.{ before, after }});
}

fn product(m: assembly.Assembly, name: Text) !*assembly.Product {
    for (m.products.items) |p| if (std.mem.eql(u8, try p.name(m.a), name)) return p;
    return error.MissingProduct;
}

test "Farnsworth: the grid, panes and both flights follow their dimensions" {
    for ([_]struct { Text, Text, usize, f64, f64, usize }{
        .{ "bay = 6.7056m", "bay = 6m", 12, 6, 2.8956, 4 },
        .{ "bay = 6.7056m", "bay = 8m", 12, 8, 2.8956, 4 },
        .{ "clear = 2.8956m", "clear = 2.6m", 12, 6.7056, 2.6, 4 },
        .{ "clear = 2.8956m", "clear = 3.4m", 12, 6.7056, 3.4, 4 },
        .{ "bays = 3", "bays = 2", 10, 6.7056, 2.8956, 4 },
        .{ "bays = 3", "bays = 4", 14, 6.7056, 2.8956, 4 },
        .{ "steps = 4", "steps = 3", 12, 6.7056, 2.8956, 3 },
        .{ "steps = 4", "steps = 6", 12, 6.7056, 2.8956, 6 },
    }) |case| {
        const before, const after, const posts, const bay, const clear, const steps = case;
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const m = try editExample(a, "farnsworth", before, after);
        const model = try components.emit(a, m, "House", "House");
        defer model.close();
        try std.testing.expectEqual(posts, (try model.ofType("IfcColumn")).len);
        const pane = (try product(m, "walls/south/middle/0/glass")).definition.?.body[0];
        try std.testing.expectApproxEqAbs(bay / 2 - 0.05, pane.section.width, 1e-8);
        try std.testing.expectApproxEqAbs(clear - 0.05, pane.depth, 1e-8);
        for ([_]Text{ "lower/treads", "upper/treads" }) |path|
            try std.testing.expectEqual(steps, (try product(m, path)).definition.?.body.len);
    }
}

test "office: cassette totals, lift cuts and vision heights survive each edit" {
    for ([_]struct { Text, Text, usize, usize, f64 }{
        .{ "bays = 6", "bays = 3", 564, 7, 1.03 },
        .{ "bays = 6", "bays = 9", 1068, 7, 1.03 },
        .{ "storeys = 7", "storeys = 2", 240, 2, 1.03 },
        .{ "storeys = 7", "storeys = 20", 2220, 20, 1.03 },
        .{ "units_per_bay = 6", "units_per_bay = 4", 544, 7, 1.03 },
        .{ "units_per_bay = 6", "units_per_bay = 8", 1088, 7, 1.03 },
        .{ "spandrel = 1.03m", "spandrel = 0.6m", 816, 7, 0.6 },
        .{ "spandrel = 1.03m", "spandrel = 1.4m", 816, 7, 1.4 },
        .{ "setback_at = 5", "setback_at = 3", 792, 7, 1.03 },
        .{ "setback_at = 5", "setback_at = 0", 840, 7, 1.03 },
    }) |case| {
        const before, const after, const units, const storeys, const spandrel = case;
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const m = try editExample(a, "office", before, after);
        const model = try components.emit(a, m, "Office", "Office");
        defer model.close();
        try std.testing.expectEqual(units, (try model.ofType("IfcElementAssembly")).len);
        try std.testing.expectEqual(4 * storeys, (try model.ofType("IfcCurtainWall")).len);
        try std.testing.expectEqual(2 * storeys, (try model.ofType("IfcRelVoidsElement")).len);
        const pane = try product(m, "levels/0/south/units/0/lower/vision");
        try std.testing.expectApproxEqAbs(5.4 - spandrel - 0.09, pane.definition.?.body[0].depth, 1e-8);
    }
}

test "warehouse: portal grid, sheet pitch, eaves and dock openings follow the parameters" {
    for ([_]struct { Text, Text, usize, f64, f64, f64, usize }{
        .{ "bays = 12", "bays = 4", 15, 24, 6, 8.5, 3 },
        .{ "bays = 12", "bays = 20", 63, 24, 6, 8.5, 23 },
        .{ "spans = 2", "spans = 1", 26, 24, 6, 8.5, 13 },
        .{ "spans = 2", "spans = 4", 65, 24, 6, 8.5, 13 },
        .{ "span = 24m", "span = 18m", 39, 18, 6, 8.5, 13 },
        .{ "span = 24m", "span = 36m", 39, 36, 6, 8.5, 13 },
        .{ "pitch = 6deg", "pitch = 3deg", 39, 24, 3, 8.5, 13 },
        .{ "pitch = 6deg", "pitch = 12deg", 39, 24, 12, 8.5, 13 },
        .{ "eaves = 8.5m", "eaves = 6m", 39, 24, 6, 6, 13 },
        .{ "eaves = 8.5m", "eaves = 12m", 39, 24, 6, 12, 13 },
        .{ "docks = true", "docks = false", 39, 24, 6, 8.5, 0 },
    }) |case| {
        const before, const after, const columns, const span, const pitch, const eaves, const docks = case;
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const m = try editExample(a, "warehouse", before, after);
        const model = try components.emit(a, m, "Warehouse", "Warehouse");
        defer model.close();
        try std.testing.expectEqual(columns, (try model.ofType("IfcColumn")).len);
        try std.testing.expectEqual(docks, (try model.ofType("IfcDoor")).len);
        try std.testing.expectEqual(docks, (try model.ofType("IfcRelVoidsElement")).len);
        const roof = try product(m, "roof/0/front/sheet");
        const ridge = roof.definition.?.body[0].section.outer[2];
        const point = roof.pose.pointAt(.{ ridge[0], ridge[1], 0 });
        const angle = std.math.degreesToRadians(pitch);
        try std.testing.expectApproxEqAbs(span / 2, point[1], 1e-8);
        try std.testing.expectApproxEqAbs(eaves + span / 2 * @tan(angle) + 0.425 / @cos(angle), point[2], 1e-8);
    }
}

test "warehouse names the cap and pitch before constructing an inverted bearing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const entry = "examples/warehouse.slopifc";
    const source = try std.Io.Dir.cwd().readFileAlloc(io, entry, a, .limited(1 << 20));
    const edited = try std.mem.replaceOwned(u8, a, source, "pitch = 6deg", "pitch = -6deg");
    var d: eval.Diagnostic = .{};
    try std.testing.expectError(error.EvaluationFailed, eval.evaluateWithOverlays(a, io, entry, &d, &.{.{ .path = entry, .source = edited }}));
    try std.testing.expect(std.mem.find(u8, d.message, "Column cap: a negative pitch") != null);
}

test "right-handed turns precede translation and leave anchored products upright" {
    const box = "part(kind: :plate, body: box(2m, 4m, 3m, centred: true))";
    try measure(box ++ " |> place((1m,2m,3m), turn:90deg, about: :x)", 24, .{ 0, -1, 1 }, .{ 2, 2, 5 });
    try measure(box ++ " |> place(turn:90deg, about: (0,2,0))", 24, .{ 0, -2, -1 }, .{ 3, 2, 1 });
    try refuse(box ++ " |> place(on:ground) |> place(turn:15deg, about: :x)", "tilts");
    try refuse(box ++ " |> place(on:ground, turn:15deg, about: :y)", "tilt");
    try refuse(box ++ " |> place(turn:15deg, about:(0,0,0))", "nonzero");
}

const plate_b = "b = part(kind: :plate, body: box(2m,1m,1m, centred: true))\n";
// Quarter turns: this plane has its X along Y and its Z along X.
const side = "side = frame((0m,0m,2m), z: :x, x: :y)\n";
fn lands(body: Text, name: Text, origin: f.V, x: f.V, z: f.V) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    errdefer std.debug.print("{s}\n", .{body});
    const p = try product(try assembly.resolve(a, try evaluate(a, try std.mem.concat(a, u8, &.{ plate_b, side, body }))), name);
    for (origin ++ x ++ z, p.pose.origin ++ p.pose.x ++ p.pose.z) |want, got| try std.testing.expectApproxEqAbs(want, got, 1e-9);
}

test "from: carries a point or a frame of the component onto the target" {
    const c = [_]struct { Text, f.V, f.V, f.V }{
        // (1,0,0) goes to (0,0,5), b's X to Y and b's Z to X.
        .{ "place(frame((0m,0m,5m), z: :y, x: :z), from: frame((1m,0m,0m), z: :x, x: :y))", .{ 0, -1, 5 }, f.Y, f.X },
        // Two slopes of 3:4:5. b's (1,2,3) turns to (-1, -0.2, 3.6).
        .{ "place(frame((5m,0m,0m), z: (0,-3,4), x: :x), from: frame((1m,2m,3m), z: (3,0,4), x: (4,0,-3)))", .{ 6, 0.2, -3.6 }, .{ 0.8, -0.36, 0.48 }, .{ -0.6, -0.48, 0.64 } },
        .{ "place((10m,0m,0m), from: (1m,2m,0m))", .{ 9, -2, 0 }, f.X, f.Z },
        .{ "place((10m,0m), from: (1m,2m))", .{ 9, -2, 0 }, f.X, f.Z },
        .{ "place(from: (1m,2m,3m))", .{ -1, -2, -3 }, f.X, f.Z },
        // The turn takes (1,2,0) to (-2,1,0) before the shift.
        .{ "place((10m,0m,0m), from: (1m,2m,0m), turn: 90deg)", .{ 12, -1, 0 }, f.Y, f.Z },
        .{ "place((1m,1m,1m), from: (0m,2m,1m), turn: 90deg, about: :x)", .{ 1, 2, -1 }, f.X, .{ 0, -1, 0 } },
        .{ "place((1m,1m,1m), from: side, turn: 90deg)", .{ 3, 1, 1 }, f.Z, .{ -1, 0, 0 } },
        .{ "place((1m,2m,0m), from: (0m,0m,1m), on: top)", .{ 1, 2, 2 }, f.X, f.Z },
        .{ "place((1m,1m,1m), from: side, turn: 90deg, on: top)", .{ 3, 1, 4 }, f.Z, .{ -1, 0, 0 } },
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for (c) |case| try lands(try std.mem.concat(arena.allocator(), u8, &.{ "assemble(p: b |> ", case[0], ")" }), "p", case[1], case[2], case[3]);
    // Inside a group that turns and then rises.
    try lands("assemble(g: assemble(p: b |> place((10m,0m,0m), from: (1m,2m,0m), turn: 90deg)) |> place(turn: 90deg) |> move(0m,0m,1m))", "g/p", .{ 1, 12, 1 }, .{ -1, 0, 0 }, f.Z);
    // On a solid: the end face X = 2 lies on the ground and faces up.
    try measure("part(kind: :plate, body: box(2m,1m,1m) |> place((0m,0m,0m), from: frame((2m,0m,0m), z: :x, x: :y)))", 2, .{ 0, 0, -2 }, .{ 1, 1, 0 });
    try refuse(plate_b ++ "b |> place((0m,0m,0m), from: 1m)", "place: from: needs a point or a frame in the object's own axes");
    try refuse(plate_b ++ side ++ "b |> place(side, from: (0m,0m,0m), turn: 1deg)", "turn: needs an angle and cannot be combined with a frame");
    try refuse(plate_b ++ side ++ "assemble(p: b |> place(on: ground)) |> place(from: side)", "tilts");
    try refuse(plate_b ++ "b |> place((0m,0m,0m), from: (0m,0m,1m), turn: 5deg, about: :x, on: ground)", "cannot tilt");
}

test "one pair or triple moves whatever separate lengths move" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2]Text{
        .{ "rect(2m,1m)", "1m,2m" },
        .{ "ring([(0m,0m),(1m,0m),(0m,1m)])", "1m,2m" },
        .{ "circle(1m)", "1m,2m" },
        .{ "profile(ring([(0m,0m),(1m,0m),(0m,1m)]))", "1m,2m" },
        .{ "box(1m,1m,1m)", "1m,2m,3m" },
        .{ "part(kind: :plate, body: box(1m,1m,1m))", "1m,2m" },
        .{ "frame((1m,0m,0m), z: :x, x: :y)", "1m,2m,3m" },
    }) |case| {
        const pair = try evaluate(a, try std.fmt.allocPrint(a, "(({s}) |> move(({s})), ({s}) |> move({s}))", .{ case[0], case[1], case[0], case[1] }));
        try std.testing.expectEqualStrings(try std.json.Stringify.valueAlloc(a, pair.tuple[0], .{}), try std.json.Stringify.valueAlloc(a, pair.tuple[1], .{}));
    }
    try measure("part(kind: :plate, body: rectangle(2m,1m) |> move((1m,2m)) |> extrude(3m) |> move((0m,0m,1m)))", 6, .{ 0, 1.5, 1 }, .{ 2, 2.5, 4 });
    try measure("wall((0m,0m),(4m,0m),200mm,from:ground,to:top) |> host({w: opening(rectangle(1m,1m) |> move((5m,6m)), sill: 1m) |> at(2m)})", 2.2, .{ 0, -0.1, 0 }, .{ 4, 0.1, 3 });
    try refuse("part(kind: :plate, body: circle(1m) |> move((0m,0m,1m)) |> extrude(1m))", "moves in its own plane");
}

test "an outline moves out and in with its edges parallel" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = "ring([(0m,0m),(4m,0m),(4m,1m),(1m,1m),(1m,3m),(0m,3m)])";
    const same = struct {
        fn check(al: std.mem.Allocator, got: Text, want: []const [2]f64) !void {
            const ring = try g.outline(al, try evaluate(al, got));
            try std.testing.expectEqual(want.len, ring.len);
            for (ring, want) |p, q| for (p, q) |x, y| try std.testing.expectApproxEqAbs(y, x, 1e-9);
        }
    }.check;
    try same(a, l ++ " |> offset(-200mm)", &.{ .{ 0.2, 0.2 }, .{ 3.8, 0.2 }, .{ 3.8, 0.8 }, .{ 0.8, 0.8 }, .{ 0.8, 2.8 }, .{ 0.2, 2.8 } });
    try same(a, l ++ " |> offset(200mm)", &.{ .{ -0.2, -0.2 }, .{ 4.2, -0.2 }, .{ 4.2, 1.2 }, .{ 1.2, 1.2 }, .{ 1.2, 3.2 }, .{ -0.2, 3.2 } });
    try same(a, l ++ " |> move(1m,2m) |> offset(-200mm) |> offset(200mm)", &.{ .{ 1, 2 }, .{ 5, 2 }, .{ 5, 3 }, .{ 2, 3 }, .{ 2, 5 }, .{ 1, 5 } });
    // Clockwise points turn round first, so out is still out. This 3:4:5 triangle holds a circle of radius 1 m, so 1 m more doubles it.
    try same(a, "ring([(0m,0m),(0m,3m),(4m,0m)]) |> offset(1m)", &.{ .{ 7, -1 }, .{ -1, 5 }, .{ -1, -1 } });
    // A rect keeps its fields, wherever it is.
    const r = try evaluate(a, "r = rect(4m,3m) |> move(1m,2m) |> offset(-250mm)\n(r.x, r.y, r.width, r.depth)");
    for (r.tuple, [_]f64{ 1.25, 2.25, 3.5, 2.5 }) |v, want| try std.testing.expectApproxEqAbs(want, v.length, 1e-12);
    // A skirting is the room less the room moved in.
    try measure("room = " ++ l ++ "\npart(kind: :covering, role: :skirtingboard, body: extrude(profile(room, holes: [room |> offset(-100mm)]), 1m))", 6 - 3.8 * 0.8 - 0.8 * 2, .{ 0, 0, 0 }, .{ 4, 3, 1 });
    // A name of the reader's own still wins.
    _ = try evaluate(a, plate_b ++ "offset = 20mm\nb |> move(offset, 0m)");
}

test "a cell and a line are cut to an outline with holes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const u = "u = ring([(0m,0m),(3m,0m),(3m,2m),(2m,2m),(2m,1m),(1m,1m),(1m,2m),(0m,2m)])\n";
    const h = "h = rect(1m,1m) |> move(1m,1m)\n";
    for ([_]struct { Text, []const []const [2]f64 }{
        // Wholly in, with its corners as drawn, and wholly out.
        .{ "clip(rect(500mm,500mm), rect(2m,2m))", &.{&.{ .{ 0, 0 }, .{ 0.5, 0 }, .{ 0.5, 0.5 }, .{ 0, 0.5 } }} },
        .{ "clip(rect(1m,1m) |> move(2m,0m), rect(2m,2m))", &.{} },
        // Across a U the cell falls into two pieces, the left one first.
        .{ u ++ "clip(rect(3m,500mm) |> move(0m,1.2m), u)", &.{ &.{ .{ 0, 1.2 }, .{ 1, 1.2 }, .{ 1, 1.7 }, .{ 0, 1.7 } }, &.{ .{ 2, 1.2 }, .{ 3, 1.2 }, .{ 3, 1.7 }, .{ 2, 1.7 } } } },
        // A notch at a corner, and a slanted edge.
        .{ h ++ "clip(rect(1.5m,1.5m), rect(3m,3m), holes: [h])", &.{&.{ .{ 0, 0 }, .{ 1.5, 0 }, .{ 1.5, 1 }, .{ 1, 1 }, .{ 1, 1.5 }, .{ 0, 1.5 } }} },
        .{ "clip(rect(1m,1m), ring([(0m,0m),(1.5m,0m),(0m,1.5m)]))", &.{&.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 0.5 }, .{ 0.5, 1 }, .{ 0, 1 } }} },
    }) |case| {
        const got = (try evaluate(a, case[0])).list;
        try std.testing.expectEqual(case[1].len, got.len);
        for (got, case[1]) |piece, want| {
            const ring = try g.outline(a, piece.record.fields[0].value);
            try std.testing.expectEqual(want.len, ring.len);
            for (ring, want) |p, q| for (p, q) |x, y| try std.testing.expectApproxEqAbs(y, x, 1e-9);
        }
    }
    // A hole within the cell stays a hole. One that touches the cell at a corner stands just clear.
    try measure(h ++ "part(kind: :plate, body: clip(rect(3m,3m), rect(3m,3m), holes: [h]) |> map(s -> extrude(s, 1m)))", 8, .{ 0, 0, 0 }, .{ 3, 3, 1 });
    const pinched = try evaluate(a, "clip(rect(2m,2m), rect(4m,4m), holes: [ring([(0m,1m),(1m,500mm),(1.5m,1m),(1m,1.5m)])])");
    try std.testing.expectEqual(1, pinched.list.len);
    try std.testing.expectEqual(1, pinched.list[0].record.fields[1].value.list.len);
    for ([_]struct { Text, []const [2]f64 }{
        .{ u ++ "clip(((-1m,1.5m),(9m,1.5m)), u)", &.{ .{ 0, 1 }, .{ 2, 3 } } },
        .{ h ++ "clip(((-1m,1.5m),(9m,1.5m)), rect(3m,3m), holes: [h])", &.{ .{ 0, 1 }, .{ 2, 3 } } },
        // Along the bottom of the notch the line has material on one side only.
        .{ u ++ "clip(((-1m,1m),(9m,1m)), u)", &.{ .{ 0, 1 }, .{ 2, 3 } } },
        .{ "clip(((0m,5m),(9m,5m)), rect(3m,3m))", &.{} },
    }) |case| {
        const got = (try evaluate(a, case[0])).list;
        try std.testing.expectEqual(case[1].len, got.len);
        for (got, case[1]) |line, want| for (line.tuple, want) |p, x| try std.testing.expectApproxEqAbs(x, p.tuple[0].length, 1e-9);
    }
    const read = try evaluate(a, "r = rect(2m,1m) |> move(1m,1m)\n(count(r.points), r.points[2].x, (ring([(0m,0m),(0m,1m),(1m,0m)]) |> move(1m,0m)).points[0].x)");
    for (read.tuple[1..]) |v| try std.testing.expect(v == .length);
    try std.testing.expectEqual(4, read.tuple[0].scalar);
    try std.testing.expectEqual(3, read.tuple[1].length);
}

test "slopes rise from every edge of an outline" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = "l = ring([(0m,0m),(10m,0m),(10m,4m),(4m,4m),(4m,9m),(0m,9m)])\n";
    for ([_]struct { Text, []const Text, f64 }{
        // The key of each face and the height of the ridge.
        .{ "slopes(rect(10m,6m), 45deg)", &.{ "south", "east", "north", "west" }, 3 },
        .{ "slopes(rect(10m,6m), [45deg,90deg,45deg,90deg], overhang: 1m)", &.{ "south", "north" }, 3 },
        .{ "slopes(rect(10m,6m), [45deg,90deg,90deg,90deg])", &.{"south"}, 6 },
        .{ l ++ "slopes(l, 45deg)", &.{ "0", "1", "2", "3", "4", "5" }, 2 },
        .{ l ++ "slopes(l, [45deg,90deg,45deg,45deg,90deg,45deg], overhang: 500mm)", &.{ "0", "2", "3", "5" }, 2 },
        // The wall beside a bay is one line, and so is the roof above it.
        .{ "slopes(ring([(0m,0m),(4m,0m),(4m,-2m),(6m,-2m),(6m,0m),(10m,0m),(10m,6m),(0m,6m)]), 45deg)", &.{ "0", "1", "2", "3", "5", "6", "7" }, 3 },
        .{ "slopes(ring([(0m,0m),(5m,0m),(10m,0m),(10m,6m),(0m,6m)]), 45deg)", &.{ "0", "2", "3", "4" }, 3 },
    }) |case| {
        const got = (try evaluate(a, case[0])).list;
        try std.testing.expectEqual(case[1].len, got.len);
        var top: f64 = 0;
        for (got, case[1]) |face, key| {
            try std.testing.expectEqualStrings(key, face.tuple[0].text);
            for (face.tuple[2].list) |p| top = @max(top, p.tuple[2].length);
        }
        try std.testing.expectApproxEqAbs(case[2], top, 1e-6);
    }
}

test "the line of a wall stays while the wall grows away from it" {
    const l = "l = ring([(0m,0m),(6m,0m),(6m,3m),(3m,3m),(3m,5m),(0m,5m)])\n";
    // The plan is 24 m2 and 22 m round. A face moved in by t loses 22 t - 4 t2.
    try measure(l ++ "l |> walls(300mm, from: ground, to: top, line: :outside)", 3 * (22 * 0.3 - 4 * 0.09), .{ 0, 0, 0 }, .{ 6, 5, 3 });
    try measure(l ++ "l |> walls(300mm, from: ground, to: top, line: :inside)", 3 * (22 * 0.3 + 4 * 0.09), .{ -0.3, -0.3, 0 }, .{ 6.3, 5.3, 3 });
    try measure(l ++ "l |> walls(300mm, from: ground, to: top, line: 100mm)", 3 * (22 * 0.3 + 4 * (0.01 - 0.04)), .{ -0.1, -0.1, 0 }, .{ 6.1, 5.1, 3 });
    try measure(l ++ "brick = layers(\"Wall\", [layer(\"Brick\", 100mm), layer(\"Block\", 200mm)])\nl |> walls(brick, from: ground, to: top, line: :outside)", 3 * (22 * 0.3 - 4 * 0.09), .{ 0, 0, 0 }, .{ 6, 5, 3 });
    // Two lines and two widths: 4.1 x 0.3 along, 0.2 x 2.7 up.
    const mixed = "a = wall((0m,0m),(4m,0m),300mm,from: ground,to: top,line: :outside)\n";
    try measure(mixed ++ "assemble(a: a, b: wall((4m,0m),(4m,3m),200mm,from: ground,to: top)) |> join()", 3 * (4.1 * 0.3 + 0.2 * 2.7), .{ 0, 0, 0 }, .{ 4.1, 3, 3 });
    try measure(mixed ++ "assemble(a: a, b: wall((4m,3m),(4m,0m),200mm,from: ground,to: top,line: :inside)) |> join()", 3 * (4 * 0.3 + 0.2 * 2.7), .{ 0, 0, 0 }, .{ 4, 3, 3 });
    // A T stops at the face it reaches, from either side.
    try measure(mixed ++ "assemble(a: a, b: wall((2m,0m),(2m,2m),200mm,from: ground,to: top)) |> join()", 3 * (4 * 0.3 + 0.2 * 1.7), .{ 0, 0, 0 }, .{ 4, 2, 3 });
    try measure(mixed ++ "assemble(a: a, b: wall((2m,-2m),(2m,0m),200mm,from: ground,to: top)) |> join()", 3 * (4 * 0.3 + 0.2 * 2), .{ 0, -2, 0 }, .{ 4, 0.3, 3 });
    for ([_][2]Text{
        .{ "walls(rect(4m,3m), 300mm, from: ground, to: top, line: 400mm)", "line: 400 mm from the outside is beyond this wall, which is 300 mm thick" },
        .{ "walls(rect(4m,3m), 300mm, from: ground, to: top, line: :left)", "line: is :outside, :middle, :inside" },
        .{ "walls(rect(4m,3m), 300mm, from: ground, to: top) |> host([{}, {}])", "host: the list has 2 maps and the group 4 walls" },
        .{ "walls(circle(4m), 300mm, from: ground, to: top)", "walls: give a rect or a ring" },
    }) |case| try refuse(case[0], case[1]);
    // Openings by the order of the walls. The hole is as deep as the wall.
    try measure(l ++ "l |> walls(300mm, from: ground, to: top, line: :outside) |> host([{a: opening(1m,2m) |> at(1m)},{},{},{},{},{b: opening(1m,1m) |> at(2m)}])", 3 * (22 * 0.3 - 4 * 0.09) - 0.9, .{ 0, 0, 0 }, .{ 6, 5, 3 });
}

test "quoted wall numbers host openings by key" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const walls = "ring([(0m,0m),(4m,0m),(4m,4m),(0m,4m)]) |> walls(layered,from:ground,to:top,line: :outside)";
    try refuse(walls ++ " |> host(bogus: [{},{},{},{}])", "host: supply a map");
    try refuse("plan |> walls(layered,from:ground,to:top) |> host(south: [{},{},{},{}])", "host: supply a map");
    const raw = try evaluate(a, walls ++ " |> host(\"0\": {door: opening(1m,2m) |> at(2m)}, \"1\": {light: opening(1m,1m) |> at(2m)})");
    const model = try components.author(a, raw, "House", "test");
    defer model.close();
    const saved = try ifc.Model.openBytes(a, try model.bytes());
    defer saved.close();
    const holes = try saved.ofType("IfcOpeningElement");
    try std.testing.expectEqual(2, holes.len);
    for (holes, [_]Text{ "0/door", "1/light" }) |id, name| try std.testing.expectEqualStrings(name, try saved.get(.text, id, "Name"));
    const usages = try saved.ofType("IfcMaterialLayerSetUsage");
    try std.testing.expectEqual(4, usages.len);
    for (usages) |id| try std.testing.expectEqual(0, try saved.get(.real, id, "OffsetFromReferenceLine"));
}

test "an outer join replaces the connections inside it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = try evaluate(a,
        \\w = p -> wall((0m,0m),p,200mm,from:ground,to:top)
        \\inner = assemble(a:w((0m,2m)),b:w((0m,-2m)),c:wall((0m,0m),(2m,0m),300mm,from:ground,to:top)) |> join()
        \\assemble(inner:inner,d:wall((0m,0m),(-2m,0m),300mm,from:ground,to:top)) |> join()
    );
    const model = try components.author(a, raw, "House", "test");
    defer model.close();
    try std.testing.expectEqual(5, (try model.ofType("IfcRelConnectsPathElements")).len);
}

test "three and more walls meet in one point" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = "w = (p, t) -> wall((0m,0m),p,t,from: ground,to: top)\nv = (p, t) -> wall(p,(0m,0m),t,from: ground,to: top)\n";
    // Two walls in one line run through and the third stops at their face, whichever way they are drawn.
    for ([_]Text{ "a: w((2m,0m),200mm), b: w((-2m,0m),200mm), c: w((0m,2m),200mm)", "a: v((2m,0m),200mm), c: v((0m,2m),200mm), b: w((-2m,0m),200mm)" }) |walls|
        try measure(try std.mem.concat(a, u8, &.{ w, "assemble(", walls, ") |> join()" }), 3 * (0.8 + 0.38), .{ -2, -0.1, 0 }, .{ 2, 2, 3 });
    // At a step the two halves of a square branch meet different faces.
    try measure(w ++ "assemble(a: w((-2m,0m),600mm), b: w((2m,0m),200mm), c: v((0m,2m),100mm)) |> join()", 3 * (1.6 + 0.05 * (1.7 + 1.9)), .{ -2, -0.3, 0 }, .{ 2, 2, 3 });
    try measure(w ++ "assemble(a: w((-2m,0m),600mm), b: w((2m,0m),200mm), c: w((2m,2m),100mm)) |> join()", 3 * (1.6 + 0.19 * @sqrt(2.0)), .{ -2, -0.3, 0 }, .{ 2 + 0.05 / @sqrt(2.0), 2 + 0.05 / @sqrt(2.0), 3 });
    try measure(w ++ "assemble(a: wall((-2m,0m),(0m,0m),200mm,from:ground,to:top,line: :outside), b: w((2m,0m),200mm), c: v((2m,2m),100mm)) |> join()", 3 * (0.8 + 0.19 * @sqrt(2.0)), .{ -2, -0.1, 0 }, .{ 2 + 0.05 / @sqrt(2.0), 2 + 0.05 / @sqrt(2.0), 3 });
    // One edge of this branch runs into the step itself.
    try refuse(w ++ "assemble(a: w((-2m,0m),200mm), b: w((2m,0m),600mm), c: w((2m,2m),200mm)) |> join()", "an edge of the branch meets the step");
    // At a crossing the thicker pair runs through.
    try measure(w ++ "assemble(a: w((2m,0m),200mm), b: w((-2m,0m),200mm), c: w((0m,2m),300mm), d: v((0m,-2m),300mm)) |> join()", 3 * (4 * 0.3 + 2 * 1.85 * 0.2), .{ -2, -2, 0 }, .{ 2, 2, 3 });
    // Three walls at a third of a turn each lose a triangle on both sides.
    const y = "w = i -> wall((0m,0m),(2m * cos(i * 120deg), 2m * sin(i * 120deg)),200mm,from: ground,to: top)\nassemble(a: w(0), b: w(1), c: w(2)) |> join()";
    const half = @sqrt(@as(f64, 3)) / 2;
    const lost = 0.005 / half;
    try measure(y, 9 * (0.4 - lost), .{ -1 - 0.1 * half, -2 * half - 0.05, 0 }, .{ 2, 2 * half + 0.05, 3 });
    for ([_][2]Text{
        .{ "w = (p,q) -> wall(p,q,200mm,from: ground,to: top)\nassemble(hall: w((0m,0m),(4m,0m)),b: w((2m,0m),(2m,2m)),c: w((2m,0m),(3m,2m))) |> join()", "join: b and c meet at (2 m, 0 m) on the side of a wall that passes by." },
        .{ "w = (q,a,b) -> wall((0m,0m),q,200mm,from: a,to: b)\nassemble(tall: w((2m,0m),ground,top + 3m),low: w((0m,2m),ground,top),high: w((-2m,0m),top,top + 3m)) |> join()", "join: low and high end on (0 m, 0 m) at different heights" },
        .{ "w = (q,t) -> wall((0m,0m),q,t,from: ground,to: top)\nassemble(a: w((2m,0m),200mm),b: w((0m,2m),200mm),c: w((3m,0m),200mm)) |> join()", "join: a ends 100 mm inside c" },
    }) |case| try refuse(case[0], case[1]);
    // Joined twice it stays the same, and each pair has one relationship.
    for ([_]Text{ "", " |> join()" }) |again| {
        const m = try assembly.resolve(a, try evaluate(a, try std.mem.concat(a, u8, &.{ y, again })));
        try std.testing.expectEqual(3, m.joins.items.len);
    }
}

test "a curtain wall has one mullion at each corner and nothing twice" {
    const open = "open = (w, h, side, bay, row) -> {}\n";
    // Corners are 120 mm square. Two and one mullions divide the sides, and two rails run between.
    const rails = 2 * (2 * (4 - 0.12 - 0.1) + 2 * (3 - 0.12 - 0.05));
    try measure(open ++ "win.curtain(rect(4m,3m).points, 3m, closed: true, pane: open)", 4 * 0.12 * 0.12 * 3 + 6 * 0.006 * 3 + rails * 0.006, .{ -0.06, -0.06, 0 }, .{ 4.06, 3.06, 3 });
    // A gentle corner is as large as a straight mullion, half on each side.
    const c = @cos(std.math.degreesToRadians(30.0));
    try measure(open ++ "win.curtain([(0m,0m),(2m,0m),(2m + 2m * cos(30deg),1m)], 3m, spacing: 2m, pane: open)", 3 * 0.006 * 3 + 4 * 1.95 * 0.006, .{ -0.025, -0.06, 0 }, .{ 2 + 2 * c + 0.025 * c + 0.03, 1 + 0.0125 + 0.06 * c, 3 });
    // The glass fills what the bars leave: one row under a transom at 2 m, one above it.
    try measure("win.curtain([(0m,0m),(1m,0m)], 3m, transoms: [2m])", 3 * 0.95 * 0.006 + 2 * 0.006 * 3 + 0.95 * 0.028 * 2.85, .{ -0.025, -0.06, 0 }, .{ 1.025, 0.06, 3 });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A half circle of 2 m radius, both ways round.
    for ([_]Text{ "(0m,-2m)", "(0m,2m)" }, [_]f64{ -1, 1 }) |through, sign| {
        const points = (try evaluate(a, try std.fmt.allocPrint(a, "layout.bow((-2m,0m),{s},(2m,0m), spacing: 1m)", .{through}))).list;
        try std.testing.expectEqual(8, points.len);
        for (points, 0..) |p, i| {
            const t = std.math.pi * @as(f64, @floatFromInt(i)) / 7;
            try std.testing.expectApproxEqAbs(-2 * @cos(t), p.tuple[0].length, 1e-9);
            try std.testing.expectApproxEqAbs(sign * 2 * @sin(t), p.tuple[1].length, 1e-9);
        }
    }
}

const fill_test =
    \\import "std:fill" as fill
    \\import "std:layout" as layout
    \\t = (s, i, j) -> part(kind: :covering, material: "Stone", body: extrude(s, 1m))
    \\bar = (a, b) -> layout.member(a, b, rectangle(100mm, 100mm), "Pine", kind: :beam)
    \\
;
fn filled(a: std.mem.Allocator, body: Text) !assembly.Assembly {
    var diag: eval.Diagnostic = .{};
    errdefer std.debug.print("{s}\n{s}\n", .{ body, diag.message });
    const entry = "geometry.slopifc";
    const raw = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = try std.mem.concat(a, u8, &.{ fill_test, body }) }});
    return assembly.resolveWith(a, raw, &diag, null);
}
fn typeCount(m: assembly.Assembly) !usize {
    var seen: std.AutoArrayHashMapUnmanaged(*const anyopaque, void) = .empty;
    for (m.products.items) |p| if (p.definition) |d| try seen.put(m.a, @ptrCast(d), {});
    return seen.count();
}

test "tiles leave opposite edges alike and equal ones share a type" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 2.2 m takes three tiles of 600 and two cuts of 200, or two tiles and two cuts of 500. The wider cut wins.
    const even = try filled(a, "rect(2.2m, 1.2m) |> fill.tiles(600mm, 600mm, t)");
    try std.testing.expectEqual(8, even.products.items.len);
    // Left cuts, whole tiles and right cuts.
    try std.testing.expectEqual(3, try typeCount(even));
    // An exact fit has no cuts, with joints too: 3 * 600 + 2 * 10.
    const exact = try filled(a, "rect(1.82m, 600mm) |> move(3m, 5m) |> fill.tiles(600mm, 600mm, t, joint: 10mm)");
    try std.testing.expectEqual(3, exact.products.items.len);
    try std.testing.expectEqual(1, try typeCount(exact));
    // From a corner the cut is on one side.
    try std.testing.expectEqual(4, (try filled(a, "rect(2m, 600mm) |> fill.tiles(600mm, 600mm, t, from: (0m, 0m))")).products.items.len);
    // Half a tile further in every second row.
    try std.testing.expectEqual(2 + 3, (try filled(a, "rect(1.2m, 1.2m) |> fill.tiles(600mm, 600mm, t, from: (0m, 0m), shift: 0.5)")).products.items.len);
}

test "joists are framed round a hole" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Joists at 0.5, 1 … 3.5. The hole with its gap runs from 1.4 to 2.1, so its frame lies at 1.35 and 2.15.
    const one = try filled(a, "rect(6m, 4m) |> fill.joists(500mm, 100mm, bar, first: 500mm, clear: 50mm, holes: [rect(1m, 600mm) |> move(2m, 1.45m)])");
    for ([_]Text{ "joists/0", "joists/1", "joists/2", "joists/2-2", "joists/3", "joists/3-2", "joists/4", "joists/6", "sides/1a", "sides/1b", "trimmers/1start", "trimmers/1end" }) |name| _ = try product(one, name);
    // The cut joists end on the outer faces of the trimmers.
    const cut = try product(one, "joists/2");
    try std.testing.expectApproxEqAbs(1.85, cut.definition.?.body[0].depth, 1e-9);
    try std.testing.expectApproxEqAbs(0.7, (try product(one, "trimmers/1start")).definition.?.body[0].depth, 1e-9);
    // At a wall there is no joist or trimmer beyond it.
    const wall = try filled(a, "rect(6m, 4m) |> fill.joists(500mm, 100mm, bar, holes: [rect(1m, 600mm)])");
    try std.testing.expectError(error.MissingProduct, product(wall, "sides/1a"));
    try std.testing.expectError(error.MissingProduct, product(wall, "trimmers/1start"));
    // Two holes in a line share the joists beside them.
    const two = try filled(a, "rect(6m, 4m) |> fill.joists(500mm, 100mm, bar, holes: [rect(600mm, 600mm) |> move(1m, 1m), rect(600mm, 600mm) |> move(4m, 1m)])");
    try std.testing.expectError(error.MissingProduct, product(two, "sides/2a"));
    _ = try product(two, "trimmers/2end");
}

test "the filled room follows its numbers" {
    for ([_][2]Text{
        .{ "every = 450mm", "every = 300mm" }, .{ "every = 450mm", "every = 600mm" },
        .{ "tile = 300mm", "tile = 200mm" },   .{ "tile = 300mm", "tile = 600mm" },
        .{ "turn = 45deg", "turn = 0deg" },    .{ "turn = 45deg", "turn = 90deg" },
        .{ "flue_x = 2.1m", "flue_x = 1m" },   .{ "flue_x = 2.1m", "flue_x = 3m" },
        .{ "(5.5m, 4.5m)", "(6.5m, 4.5m)" },
    }) |edit| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        _ = try product(try editExample(arena.allocator(), "fill", edit[0], edit[1]), "joists/trimmers/1end");
    }
}

test "the studio follows its line, its walls and its overhang" {
    for ([_][2]Text{
        .{ "thick = 300mm", "thick = 150mm" },                   .{ "thick = 300mm", "thick = 500mm" },
        .{ "height = 2.7m", "height = 2.3m" },                   .{ "overhang = 450mm", "overhang = 900mm" },
        .{ "(8m, 3m), (6.5m, 4.5m)", "(9m, 2m), (6.5m, 4.5m)" },
    }) |edit| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const m = try editExample(arena.allocator(), "outline", edit[0], edit[1]);
        for ([_]Text{ "slab", "floor", "skirting", "ceiling", "roof", "room" }) |name| _ = try product(m, name);
    }
}

test "a frame moves and turns like a component and reads as a point and directions" {
    // Up along the group's Z, though the plane's own Z is X. Then a quarter turn about the origin.
    try lands("q = side |> move(1m,0m,3m) |> place(turn: 90deg)\nassemble(p: b |> place(q))", "p", .{ 0, 1, 5 }, .{ -1, 0, 0 }, f.Y);
    try lands("q = side |> place(frame((0m,0m,5m), z: :y, x: :z))\nassemble(p: b |> place(q))", "p", .{ 0, 2, 5 }, f.X, f.Z);
    try lands("q = side |> place((1m,2m,3m), turn: 90deg, from: (0m,0m,2m))\nassemble(p: b |> place(q, from: side))", "p", .{ 1, 2, 1 }, f.Y, f.Z);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const read = try evaluate(a, "q = frame((1m,2m,3m), z: (3,0,4), x: (3,7,4))\n(q.origin, q.x, q.y, q.z, frame(q.origin, z: :z, x: :x).x, (q |> move(0m,0m,q.origin.z)).origin)");
    for (read.tuple, [_]f.V{ .{ 1, 2, 3 }, f.Y, .{ -0.8, 0, 0.6 }, .{ 0.6, 0, 0.8 }, f.X, .{ 1, 2, 6 } }, 0..) |got, want, i| {
        for (got.tuple, want) |v, w| try std.testing.expectApproxEqAbs(w, if (i == 0 or i == 5) v.length else v.scalar, 1e-12);
    }
}

test "wrong shifts and frames name the argument" {
    const shift = "move: give a pair or triple of lengths, or dx, dy and dz";
    for ([_][2]Text{
        .{ "b |> move(1m)", shift },
        .{ "b |> move((1,2,3))", shift },
        .{ "b |> move((1m,2m),3m)", shift },
        .{ "b |> move((1m,2m,3m,4m))", shift },
        .{ "b |> move(1m,2)", shift },
        .{ "if(true, b, b |> move(2deg, 1m))", shift },
        .{ "b |> move()", "move: missing dx" },
        .{ "rect(2m,1m) |> move((1m,2m,3m))", "move: a plan, ring or section moves in its own plane" },
        .{ "rect(2m,1m) |> offset(-600mm)", "offset: moved in by 600 mm this outline closes up or meets itself. It can move 499 mm at most" },
        .{ "ring([(0m,0m),(4m,0m),(4m,3m),(2.2m,3m),(2.2m,1m),(1.8m,1m),(1.8m,3m),(0m,3m)]) |> offset(300mm)", "It can move 199 mm at most" },
        // Two halls joined by a passage 1 m wide.
        .{ "ring([(0m,0m),(4m,0m),(4m,2m),(8m,2m),(8m,0m),(12m,0m),(12m,5m),(8m,5m),(8m,3m),(4m,3m),(4m,5m),(0m,5m)]) |> offset(-600mm)", "It can move 499 mm at most" },
        .{ "rect(2m,1m) |> offset(2)", "offset: the distance is a length" },
        .{ "clip(circle(1m), rect(1m,1m))", "clip: give a rect, a ring or a pair of 2D points" },
        .{ "clip(rect(1m,1m), circle(1m))", "clip: give a rect or a ring" },
        .{ "clip(rect(1m,1m), rect(1m,1m), holes: rect(1m,1m))", "clip: holes: takes a list" },
        .{ "clip(((0m,0m),(0m,0m)), rect(1m,1m))", "clip: a line needs two distinct points" },
        .{ "slopes(circle(1m), 45deg)", "slopes: give a rect or a ring" },
        .{ "slopes(rect(2m,1m), 95deg)", "slopes: a pitch is an angle from 0.5deg to 90deg" },
        .{ "slopes(rect(2m,1m), [45deg, 45deg])", "slopes: the list has 2 pitch values and the outline 4 edges" },
        .{ "slopes(rect(2m,1m), 90deg)", "slopes: every edge is a gable" },
        .{ "slopes(rect(2m,1m), 45deg, overhang: -100mm)", "slopes: overhang: is a length, at least 0" },
        .{ "slopes(ring([(0m,0m),(5m,0m),(10m,0m),(10m,6m),(0m,6m)]), [45deg,30deg,45deg,45deg,45deg])", "neighbouring edges lie in one line" },
        .{ "circle(1m).points", "unknown member" },
        .{ "circle(1m) |> offset(100mm)", "offset: give a rect or a ring" },
        .{ "ring([(0m,0m),(1m,1m),(1m,0m),(0m,1m)]) |> offset(100mm)", "offset: use a simple ring" },
        .{ "side |> place(on: ground)", "place: a frame belongs to no storey and takes no on:" },
        .{ "side |> place(3m)", "place: place at a point or a frame" },
        .{ "side |> place((0m,0m,0m), from: 3m)", "place: from: needs a point or a frame" },
        .{ "side |> place(side, turn: 3deg)", "place: turn: needs an angle and cannot be combined with a frame" },
        .{ "side.orign", "unknown member 'side.orign'" },
    }) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var diag: eval.Diagnostic = .{};
        const entry = "geometry.slopifc";
        const src = try std.mem.concat(a, u8, &.{ header, plate_b, side, case[0] });
        errdefer std.debug.print("{s}: {s}\n", .{ case[0], diag.message });
        try std.testing.expectError(error.EvaluationFailed, eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = src }}));
        try std.testing.expect(std.mem.find(u8, diag.message, case[1]) != null);
    }
}

test "the bracket's back lies on both slopes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const m = try catalogue(arena.allocator(), "examples/components/bracket.slopifc", &.{.{ "pitch = 25deg", "pitch = 40deg" }});
    for ([_]Text{ "low", "high" }) |storey| {
        const beam = try product(m, try std.mem.concat(m.a, u8, &.{ storey, "/beam" }));
        const bracket = try product(m, try std.mem.concat(m.a, u8, &.{ storey, "/bracket" }));
        // The back's middle and its foot, seen from the beam: on top, 150 mm apart along it.
        // A box has its pose at the centre of its base: 12 mm in from the back, and halfway the beam.
        const local = beam.pose.inverse().compose(bracket.pose);
        for ([_]f.V{ .{ -0.012, 0, 0.15 }, .{ -0.012, 0, 0 } }, [_]f.V{ .{ 0, 0, 0.24 }, .{ -0.15, 0, 0.24 } }) |own, want|
            for (local.pointAt(own), want) |got, w| try std.testing.expectApproxEqAbs(w, got, 1e-9);
    }
}

test "every IFC4 kind exports its occurrence and mapped type or decomposed parent" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var src = std.Io.Writer.Allocating.init(a);
    const w = &src.writer;
    try w.writeAll("p = part(kind: :plate, body: box(1m,1m,1m))\nassemble(");
    for (@import("kinds.zig").table) |k| {
        const role = std.mem.sliceTo(k.roles, ' ');
        const word = if (role.len > 0) role else "custom";
        if (k.accepts(false)) try w.print("item_{s}: part(kind: :{s}, role: :{s}, body: box(1m,1m,1m)),", .{ k.name, k.name, word });
        if (k.accepts(true)) try w.print("parent_{s}: assemble(child:p) |> aggregate(:{s},role: :{s}),", .{ k.name, k.name, word });
    }
    try w.writeAll(")");
    const m = try assembly.resolve(a, try evaluate(a, src.written()));
    const model = try components.emit(a, m, "Kinds", "Kinds");
    defer model.close();
    for (@import("kinds.zig").table) |k| {
        errdefer std.debug.print("{s}\n", .{k.name});
        try std.testing.expect((try model.ofType(k.class)).len > 0);
        if (k.accepts(false)) try std.testing.expect((try model.ofType(try std.mem.concat(a, u8, &.{ k.class, "Type" }))).len > 0);
    }
}

fn runLine(a: std.mem.Allocator, d: *eval.Diagnostic, body: Text) !assembly.Assembly {
    const entry = "runs.slopifc";
    const source = try std.mem.concat(a, u8, &.{ "import \"std:runs\" as runs\nz = [(0m,0m),(3m,0m),(3m,2m),(5m,2m)]\n", body });
    return assembly.resolveWith(a, try eval.evaluateWithOverlays(a, io, entry, d, &.{.{ .path = entry, .source = source }}), d, null);
}

test "a run has the lengths, turns and joints worked out by hand" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: eval.Diagnostic = .{};
    const near = std.testing.expectApproxEqAbs;
    // Level: every bend is a quarter of radius 400 mm and takes 400 mm from both legs. The tee takes 1.5 times its 50 mm.
    var m = try runLine(a, &d, "runs.pipe(z,110mm,bend:400mm,tees:[runs.tee(\"basin\",1.2m,d:50mm)])");
    for ([_]struct { Text, f64 }{ .{ "legs/start", 1.1625 }, .{ "legs/basin", 1.3625 }, .{ "legs/bend2", 1.2 }, .{ "legs/end", 1.6 }, .{ "tees/basin", 0.075 } }) |leg|
        try near(leg[1], (try product(m, leg[0])).definition.?.body[0].depth, 1e-9);
    for ([_]Text{ "bends/2", "bends/3" }) |name| {
        const bend = (try product(m, name)).definition.?.body[0];
        try near(0.4, @abs(bend.radius), 1e-9);
        try near(std.math.pi / 2.0, @abs(bend.radians), 1e-9);
    }
    try std.testing.expectEqual(7, m.products.items.len);
    try std.testing.expectEqual(6, m.links.items.len);
    try std.testing.expectEqualStrings("start", (try product(m, "legs/start")).path[1]);
    try std.testing.expectEqual(try product(m, "legs/start"), m.links.items[0].from);

    // Seven metres of plan at a fall of 2 % end 140 mm lower.
    m = try runLine(a, &d, "assemble(run: runs.pipe(z,110mm,bend:400mm,fall:0.02), mark: part(kind: :plate, body: box(1m,1m,1m,centred:true)) |> place(runs.point(runs.falling(z,0.02),3m*sqrt(1.0004))))");
    const end = try product(m, "run/legs/end");
    const tip = end.pose.pointAt(.{ 0, 0, end.definition.?.body[0].depth });
    for (tip, f.V{ 5, 2, -0.14 }) |got, want| try near(want, got, 1e-9);
    for ((try product(m, "mark")).pose.origin, f.V{ 3, 0, -0.06 }) |got, want| try near(want, got, 1e-9);
    // Each piece starts where the one before ended, and in the same direction.
    const names = [_]Text{ "run/legs/start", "run/bends/2", "run/legs/bend2", "run/bends/3", "run/legs/end" };
    var at = f.V{ 0, 0, 0 };
    var way = (try product(m, names[0])).pose.z;
    for (names) |name| {
        const p = try product(m, name);
        const s = p.definition.?.body[0];
        const pose = p.pose.compose(s.pose);
        try near(0, f.norm(f.sub(pose.origin, at)), 1e-9);
        try near(0, f.norm(f.sub(pose.z, way)), 1e-9);
        if (s.radius == 0) at = pose.pointAt(.{ 0, 0, s.depth }) else {
            // The chord of an arc halves the turn between its ends and is 2 r sin(turn / 2) long.
            const next = (try product(m, if (std.mem.endsWith(u8, name, "2")) names[2] else names[4])).pose;
            const middle = f.add(way, next.z);
            const chord = 2 * @abs(s.radius) * @sin(@abs(s.radians) / 2);
            for (next.origin, at, middle) |got, from, m1| try near(from + m1 * chord / f.norm(middle), got, 1e-9);
            way = next.z;
            at = next.origin;
        }
    }

    // A duct keeps its width level through a riser and a flat turn.
    m = try runLine(a, &d, "runs.duct([(0m,0m,0m),(0m,0m,2m),(0m,3m,2m),(4m,3m,2m)],300mm,200mm,bend:400mm,across:(1,0,0))");
    const last = try product(m, "legs/end");
    try near(3.6, last.definition.?.body[0].depth, 1e-9);
    try near(0, @abs(last.pose.x[2]), 1e-9);
    try near(1, @abs(last.pose.x[1]), 1e-9);
    // Flow the other way round, one leg alone, and a leg its bends use up.
    m = try runLine(a, &d, "runs.pipe(z,110mm,back:true)");
    try std.testing.expectEqual(try product(m, "legs/start"), m.links.items[0].to);
    m = try runLine(a, &d, "runs.pipe([(0m,0m,0m),(0m,0m,3m)],110mm)");
    try std.testing.expectEqual(1, m.products.items.len);
    m = try runLine(a, &d, "runs.pipe(z,110mm,bend:1m)");
    try std.testing.expectEqual(4, m.products.items.len);
    try std.testing.expectEqual(3, m.links.items.len);
}

test "a run that does not fit names the corner and the length it needs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2]Text{
        .{ "pipe(z,110mm,bend:1.3m)", "pipe: the leg from corner 2 to 3 is 2000 mm long, but its bends need 2600 mm. Move a corner, or use a bend of at most 1000 mm" },
        .{ "pipe(z,110mm,bend:50mm)", "pipe: a bend of 50 mm is too tight. Make it more than 55 mm" },
        .{ "pipe([(0m,0m),(1m,0m),(2m,0m)],110mm)", "corner 2 lies on a straight line" },
        .{ "pipe([(0m,0m),(1m,0m),(0m,0m)],110mm)", "the line turns back at corner 2" },
        .{ "pipe([(0m,0m),(0m,0m)],110mm)", "points 1 and 2 are the same" },
        .{ "pipe([(0m,0m)],110mm)", "a line needs at least two points" },
        .{ "pipe(z,110mm,bend:400mm,tees:[runs.tee(\"basin\",2.7m)])", "pipe: tee basin at 2700 mm overlaps the bend at corner 2 by 183 mm" },
        .{ "pipe(z,110mm,tees:[runs.tee(\"b\",1.1m),runs.tee(\"a\",1m)])", "tee a at 1000 mm overlaps tee b by 65 mm" },
        .{ "pipe(z,110mm,tees:[runs.tee(\"a\",9m)])", "there is no point at 9000 mm. The line is 7000 mm long" },
        .{ "pipe(z,110mm,tees:[runs.tee(\"a\",1m,d:200mm)])", "tee a is wider than the run" },
        .{ "pipe(z,110mm,tees:[runs.tee(\"a\",1m,toward:(1,0,0))])", "tee a leaves along the run" },
        .{ "pipe(z,110mm,tees:[runs.tee(\"a\",1m,reach:50mm)])", "tee a ends inside the run. Make reach: more than 55 mm" },
        .{ "pipe(z,110mm,tees:[runs.tee(\"a\",1m,toward:(1,0,1),reach:60mm)])", "tee a ends inside the run" },
        .{ "duct(z,300mm,200mm,tees:[runs.tee(\"a\",1m,d:100mm,toward:(0,1,0),reach:120mm)])", "tee a ends inside the run. Make reach: more than 150 mm" },
        .{ "pipe(z,110mm,tees:[runs.tee(\"a\",1m,reach:-1m)])", "tee a has a negative reach:" },
        .{ "pipe(z,110mm,tees:[runs.tee(\"bend2\",1m)])", "two pieces would be called bend2" },
        .{ "pipe([],110mm)", "a line needs at least two points" },
        .{ "pipe(z,0mm)", "the size must be more than 0 mm" },
        .{ "duct(z,300mm,200mm,across:(1,0,0))", "across: runs along the duct" },
        .{ "duct(z,300mm,200mm,fall:0.004)", "would twist the duct" },
        .{ "duct(z,300mm,200mm,fall:0.02)", "duct: the bend at corner 2 would twist the duct" },
        .{ "duct(z,300mm,200mm,bend:150mm)", "duct: a bend of 150 mm is too tight. Make it more than 150 mm" },
    }) |case| {
        var d: eval.Diagnostic = .{};
        if (runLine(a, &d, try std.mem.concat(a, u8, &.{ "runs.", case[0] }))) |_| return error.TestExpectedError else |_| {}
        if (std.mem.find(u8, d.message, case[1]) == null) {
            std.debug.print("{s}: {s}\n", .{ case[0], d.message });
            return error.TestUnexpectedResult;
        }
    }
}

test "layout uses global stations, outgoing tangents and unique corners" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: eval.Diagnostic = .{};
    const entry = "layout.slopifc";
    const source =
        \\import "std:layout" as l
        \\import "std:windows" as win
        \\p = part(kind: :column, body: box(1m,1m,1m,centred:true))
        \\assemble(
        \\  path: l.along([(0m,0m,0m),(3m,0m,0m),(3m,1m,0m),(3m,1m,2m)],2m,
        \\    (q,d) -> p |> place(frame(q,z:d,x:(1,1,1)))),
        \\  posts: l.posts(p,4m,2m),
        \\  row: l.row(p,(0m,0m),(3m,0m),spacing:2m),
        \\  grid: l.grid(2,3,1m,2m,p),
        \\  arc: l.around(p,4,radius:2m),
        \\  samples: l.catalogue([("a",p),("b",p),("c",p)],p,columns:2),
        \\  bars: win.screen(1m,1m,columns:2,rows:3,pane:0mm),
        \\  pane: win.screen(1m,1m))
    ;
    const raw = eval.evaluateWithOverlays(a, io, entry, &d, &.{.{ .path = entry, .source = source }}) catch |err| {
        std.debug.print("{s}:{d}: {s}\n", .{ d.file, d.line, d.message });
        return err;
    };
    const m = try assembly.resolve(a, raw);
    try std.testing.expectEqual(4 + 6 + 3 + 6 + 4 + 6 + 11 + 5, m.products.items.len);
    try std.testing.expectEqualDeep(f.V{ 3, 1, 0 }, (try product(m, "path/2/0")).pose.origin);
    try std.testing.expectEqualDeep(f.Z, (try product(m, "path/2/0")).pose.z);
    try std.testing.expectEqualDeep(f.V{ 3, 1, 2 }, (try product(m, "path/2/1")).pose.origin);
    try std.testing.expectEqualDeep(f.V{ 0, 9, 0 }, (try product(m, "samples/c/sample")).pose.origin);
    try std.testing.expectEqualDeep(f.V{ 1.5, 0, 0 }, (try product(m, "row/1")).pose.origin);
    try std.testing.expectEqualDeep(f.V{ 0, 2, 0 }, (try product(m, "arc/1")).pose.origin);
}

const homes =
    \\first = level("First", 3m)
    \\home = assemble(walls: walls(rect(6m, 4m), 200mm, from: ground, to: first), room: space(rect(6m, 4m), "Room", from: ground, to: first),
    \\  step: part(kind: :slab, body: box(1m, 1m, 100mm)), post: part(kind: :column, body: box(1m, 1m, 1m)) |> place(on: first))
    \\
;

test "each building holds its own storeys and the site holds the rest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const model = try components.author(a, try evaluate(a, homes ++
        \\tree = part(kind: :geographic_element, role: :tree, body: box(1m, 1m, 5m))
        \\assemble(low: home |> building("House") |> properties("Pset_BuildingCommon", {NumberOfStoreys: 2}), high: home |> building("House") |> place((9m, 0m), turn: 90deg, on: level("Terrace", 2m)),
        \\  tree: tree |> place((0m, 9m), on: level("Lawn", 1m)), yard: space(rect(2m, 2m) |> move(0m, 20m), "Yard", from: ground, to: first), none: {} |> building("Empty"))
    ), "Site", "test");
    defer model.close();
    const saved = try ifc.Model.openBytes(a, try model.bytes());
    defer saved.close();
    try std.testing.expectEqual(2, (try saved.ofType("IfcBuilding")).len);
    // Ground and First of each. The terrace and the lawn are heights on the site.
    try std.testing.expectEqual(4, (try saved.ofType("IfcBuildingStorey")).len);
    try std.testing.expectEqual(1, (try saved.ofType("IfcPropertySet")).len);
    const site = (try saved.ofType("IfcSite"))[0];
    var held: usize = 0;
    for (try saved.ofType("IfcRelContainedInSpatialStructure")) |id| {
        const whole = try saved.get(.ref, id, "RelatingStructure");
        const inside = (try saved.read(struct { RelatedElements: []const u64 }, &.{id}))[0].RelatedElements;
        const class = try saved.typeName(whole);
        // The step names no level, so the building holds it. The site holds the tree.
        const count: usize = if (std.ascii.eqlIgnoreCase(class, "IfcBuildingStorey")) (if (std.mem.eql(u8, try saved.get(.text, whole, "Name"), "Ground")) 4 else 1) else 1;
        try std.testing.expectEqual(count, inside.len);
        if (whole == site) try std.testing.expect(std.ascii.eqlIgnoreCase(try saved.typeName(inside[0]), "IfcGeographicElement"));
        held += 1;
    }
    try std.testing.expectEqual(7, held);
}

test "a building stands anywhere with all that is in it" {
    // The same program as it is, and as a building that is turned and lifted.
    const base = try f.Frame.basis(.{ 7, -4, 3.3 }, f.Z, .{ @cos(0.7), @sin(0.7), 0 });
    for ([_]Text{ "house", "office", "roofs", "pipes", "fill", "outline", "alder/house", "models/school", "models/clinic" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "examples/{s}.slopifc", .{name});
        const source = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
        const angle = std.math.radiansToDegrees(@as(f64, 0.7));
        const tail = try std.fmt.allocPrint(a, "\n  |> building(\"B\") |> place((7m, -4m, 3.3m), turn: {d}deg)\n", .{angle});
        var d: eval.Diagnostic = .{};
        const plain = try assembly.resolveWith(a, try eval.evaluateWithOverlays(a, io, path, &d, &.{.{ .path = path, .source = source }}), &d, null);
        const moved = try assembly.resolveWith(a, try eval.evaluateWithOverlays(a, io, path, &d, &.{.{ .path = path, .source = try std.mem.concat(a, u8, &.{ source, tail }) }}), &d, null);
        try std.testing.expectEqual(plain.products.items.len, moved.products.items.len);
        try std.testing.expectEqual(plain.joins.items.len, moved.joins.items.len);
        try std.testing.expectEqual(plain.defs.count(), moved.defs.count());
        try std.testing.expect(moved.levels.items.len == plain.levels.items.len);
        for (plain.products.items, moved.products.items) |p, q| {
            const want = base.compose(p.pose);
            inline for (.{ "origin", "x", "z" }) |axis| for (@field(want, axis), @field(q.pose, axis)) |x, y| try std.testing.expectApproxEqAbs(x, y, 1e-6);
            if (p.host) |h| try std.testing.expectApproxEqAbs(h.height, q.host.?.height, 1e-6);
            if (p.opening) |o| try std.testing.expectApproxEqAbs(o.height, q.opening.?.height, 1e-6);
            try std.testing.expect(q.building != null);
        }
    }
}

test "a building in the wrong place is refused" {
    inline for (.{
        .{ "assemble(a: assemble(b: home |> building(\"Shed\")) |> building(\"House\"))", "a/b: building \"Shed\" stands inside building \"House\"" },
        .{ "assemble(a: assemble(b: home |> building(\"Core\")) |> aggregate(:assembly))", "a/b: building \"Core\" is part of another product" },
        .{ "assemble(a: home |> building(\"Barn\") |> place(turn: 5deg, about: :x))", "a: building \"Barn\" is tilted" },
        .{ "assemble(a: home |> move(0m, 0m, 1m) |> building(\"Barn\"))", "lifts it 1000 mm" },
        .{ "assemble(a: home |> building(\"Barn\")) |> project(levels: [ground])", "each building has its own storeys" },
    }) |case| try refuse(homes ++ case[0], case[1]);
}

test "the street follows its numbers" {
    for ([_][2]Text{
        .{ "houses = 6", "houses = 2" },  .{ "houses = 6", "houses = 14" },
        .{ "slope = 9", "slope = 0" },    .{ "slope = 9", "slope = 15" },
        .{ "plot = 11m", "plot = 9m" },   .{ "hall_turn = 12deg", "hall_turn = -30deg" },
        .{ "deep = 8.4m", "deep = 10m" },
    }) |edit| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const m = try editExample(arena.allocator(), "street", edit[0], edit[1]);
        // The second house stands one plot further up the hill than the first.
        const low = (try product(m, "houses/0/low/south")).pose.origin;
        const high = (try product(m, "houses/1/low/south")).pose.origin;
        const rise: f64 = if (std.mem.eql(u8, edit[1], "slope = 0")) 0 else if (std.mem.eql(u8, edit[1], "slope = 15")) 0.15 else 0.09;
        try std.testing.expectApproxEqAbs((high[0] - low[0]) * rise, high[2] - low[2], 1e-9);
    }
}
