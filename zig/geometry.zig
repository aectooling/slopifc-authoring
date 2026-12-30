//! Geometry shared by assembly validation, roof trimming and IFC lowering.
const std = @import("std");
const values = @import("value.zig");
const Value = values.Value;
const eq = values.eq;
const field = values.field;
const is = @import("coordinates.zig").is;
const f = @import("frames.zig");
const Frame = f.Frame;
const V = f.V;
const arg = f.arg;
const plan = @import("plan.zig");
const eps = plan.eps;
const Point = plan.Point;
const Ring = plan.Ring;
const mesh = @import("mesh.zig");
pub const Mesh = mesh.Mesh;
const Alloc = std.mem.Allocator;
const Text = []const u8;
pub const Path = []const Text;
pub const Diagnostic = struct {
    a: Alloc,
    out: *@import("diagnostic.zig").Diagnostic,
    /// What the code raising an error knows beyond its name, for explain.
    note: Text = "",
    pub fn fail(d: *Diagnostic, v: Value, path: Path, comptime fmt: Text, args: anytype) error{ InvalidGeometry, OutOfMemory } {
        d.out.fail(d.a, v, path, fmt, args) catch return error.OutOfMemory;
        return error.InvalidGeometry;
    }
    pub fn explain(d: *Diagnostic, v: Value, path: Path, err: anyerror) anyerror {
        if (err == error.OutOfMemory or d.out.message.len != 0) return err;
        const reason: Text = if (d.note.len != 0) d.note else switch (err) {
            error.ExpectedNamedLevel => "use a named level such as level(\"Ground\", 0m)",
            error.ConflictingLevel => "each level name needs one consistent elevation",
            error.CurveLimit => "the curve exceeds the precision available for a vertical cut",
            error.ConflictingMaterialDefinition => "a material name must have one consistent definition throughout the assembly",
            error.ConflictingLayerSetDefinition => "reuse the same ordered materials and thicknesses for a layer set name",
            error.MaterialWithLayerSet => "Remove the material argument when using layers. Each layer already specifies its material",
            error.ExpectedLayerSet, error.ExpectedLayer, error.EmptyLayerSet, error.InvalidLayerSetName => "supply a positive thickness or layers(name, [layer(material, thickness), ...])",
            error.ExpectedPositiveMaterialProperty => "material density, conductivity, specific heat, modulus and strength must be positive",
            error.ExpectedMaterial, error.ExpectedMaterialText => "use a material definition or a nonempty material name",
            error.InvalidProfileWinding, error.DegenerateProfile, error.SelfIntersectingProfile => "use a simple ring of at least three distinct points, without repeating the first",
            error.InvalidPath => "use a path with distinct endpoints and no reversals",
            error.InvalidWallLength => "use two distinct wall endpoints",
            error.CollapsedTube => "the tube wall leaves no hollow section. Reduce its thickness",
            error.FoldedSweep => "the section reaches the bend axis. Increase the radius",
            error.ExpectedLength => "supply a dimension in length units",
            error.ExpectedPositiveLength, error.InvalidLayerThickness => "supply a length greater than 0.01 mm",
            error.ExpectedPoint => "supply a point with the required number of length coordinates",
            error.ExpectedSection => "a section is a rectangle, circle, chs or profile. Write profile(ring([...])) for an outline",
            error.ExpectedList => if (is(v, "subtract")) "cut with a solid or a list of solids" else if (is(v, "loft")) "supply a list of sections, each a list of 3D points" else if (is(v, "surface")) "supply a list of rows, each a list of 3D points" else "a polyline or curve takes a list of 3D points",
            error.ExpectedSymbol => "use a symbol such as :member",
            error.ExpectedText => "use nonempty text",
            error.ExpectedPlanShift => "a plan, ring or section moves in its own plane. Give dx and dy, or a pair of lengths",
            error.ExpectedAngle, error.ExpectedFrame, error.ExpectedSource, error.ExpectedDirection, error.ZeroDirection, error.ParallelReference, error.DegenerateArc, error.UnsupportedArcReference => f.reason(err),
            else => "check the arguments, units and required fields of this call",
        };
        return d.fail(v, path, "{s}: {s}", .{ if (v == .record) v.record.name else @tagName(v), reason });
    }
};
pub fn size(v: Value, key: Text) !f64 {
    const n = try f.length(try arg(v, key));
    if (n <= eps) return error.ExpectedPositiveLength;
    return n;
}
pub fn symbol(v: Value, key: Text) !Text {
    const x = try arg(v, key);
    if (x != .symbol) return error.ExpectedSymbol;
    return x.symbol;
}
pub fn label(v: Value, key: Text) !Text {
    const x = try arg(v, key);
    if (x != .text or x.text.len == 0) return error.ExpectedText;
    return x.text;
}
pub fn point(v: Value) !Point {
    if (v != .tuple or v.tuple.len != 2) return error.ExpectedPoint;
    return .{ try f.length(v.tuple[0]), try f.length(v.tuple[1]) };
}
pub fn outline(a: Alloc, input: Value) !Ring {
    return readOutline(a, input, null, &.{});
}
pub fn hostOutline(d: *Diagnostic, input: Value, path: Path) !Ring {
    return readOutline(d.a, input, d, path);
}
fn readOutline(a: Alloc, input: Value, diag: ?*Diagnostic, path: Path) !Ring {
    var v = input;
    var x: f64 = 0;
    var y: f64 = 0;
    while (is(v, "move")) {
        const t = try f.translation(v);
        if (t.origin[2] != 0) return error.ExpectedPlanShift;
        x += t.origin[0];
        y += t.origin[1];
        v = try arg(v, "0");
    }
    if (is(v, "rect")) return a.dupe(Point, &plan.rect(x + (try arg(v, "x")).length, y + (try arg(v, "y")).length, try size(v, "width"), try size(v, "depth")));
    if (!is(v, "ring")) return error.InvalidProfileWinding;
    const raw = try arg(v, "0");
    if (raw != .list) return error.InvalidProfileWinding;
    const pts = try a.alloc(Point, raw.list.len);
    for (pts, raw.list) |*p, item| p.* = plan.along(try point(item), .{ x, y }, 1);
    const reversed = plan.area(pts) < 0;
    if (reversed) std.mem.reverse(Point, pts);
    var edges: [2]usize = undefined;
    plan.validateAt(pts, &edges) catch |err| {
        const d = diag orelse return err;
        if (err == error.InvalidProfileWinding) return d.fail(v, path, "This outline encloses no usable area. Give at least three corners and check their order.", .{});
        if (reversed) for (&edges) |*i| {
            i.* = (2 * pts.len - 2 - i.*) % pts.len;
        };
        const one = edges[0] + 1;
        const two = edges[1] + 1;
        if (err == error.DegenerateProfile) return d.fail(v, path, "The outline collapses at edges {d} and {d}. Check for a repeated corner or an edge that doubles back.", .{ one, two });
        return d.fail(v, path, "Outline edges {d} and {d} cross or touch. Check corners {d}–{d} and {d}–{d} in the ring.", .{ one, two, one, one % pts.len + 1, two, two % pts.len + 1 });
    };
    return pts;
}
/// A list, or the values of a map in their order.
pub fn items(a: Alloc, v: Value) ![]const Value {
    if (v == .list) return v.list;
    if (v != .map) return error.ExpectedList;
    const out = try a.alloc(Value, v.map.len);
    for (out, v.map) |*o, entry| o.* = entry.value;
    return out;
}
fn points(a: Alloc, v: Value) ![]V {
    const raw = try items(a, v);
    const out = try a.alloc(V, raw.len);
    for (out, raw) |*o, item| o.* = try f.point(item);
    return out;
}
pub const Disc = struct { radius: f64, at: Point = .{ 0, 0 } };
pub const Hole = union(enum) { circle: Disc, ring: Ring };
pub const Box = struct {
    lo: V = @splat(std.math.inf(f64)),
    hi: V = @splat(-std.math.inf(f64)),
    pub fn add(b: *Box, p: V) void {
        inline for (0..3) |k| {
            b.lo[k] = @min(b.lo[k], p[k]);
            b.hi[k] = @max(b.hi[k], p[k]);
        }
    }
    fn apart(b: Box, o: Box) bool {
        inline for (0..3) |k| if (b.hi[k] <= o.lo[k] + eps or o.hi[k] <= b.lo[k] + eps) return true;
        return false;
    }
};
pub const Section = struct {
    kind: enum { rectangle, circle, chs, profile } = .profile,
    width: f64 = 0,
    depth: f64 = 0,
    wall: f64 = 0,
    outer: Ring = &.{},
    holes: []const Hole = &.{},
    /// Where a rectangle, a circle or a tube has its centre.
    at: Point = .{ 0, 0 },
    /// A stock section name, independent of the cut length.
    stock: ?Text = null,
    pub fn round(s: Section) bool {
        return s.kind == .circle or s.kind == .chs;
    }
    /// Lower left and upper right corner.
    pub fn box(s: Section) [2]Point {
        if (s.kind != .profile) return .{ .{ s.at[0] - s.width / 2, s.at[1] - s.depth / 2 }, .{ s.at[0] + s.width / 2, s.at[1] + s.depth / 2 } };
        var lo = s.outer[0];
        var hi = s.outer[0];
        for (s.outer) |p| inline for (0..2) |k| {
            lo[k] = @min(lo[k], p[k]);
            hi[k] = @max(hi[k], p[k]);
        };
        return .{ lo, hi };
    }
    pub fn shift(s: Section, a: Alloc, by: Point) !Section {
        var out = s;
        out.at = plan.along(s.at, by, 1);
        const outer = try a.alloc(Point, s.outer.len);
        for (outer, s.outer) |*p, q| p.* = plan.along(q, by, 1);
        out.outer = outer;
        const holes = try a.alloc(Hole, s.holes.len);
        for (holes, s.holes) |*h, old| h.* = switch (old) {
            .circle => |c| .{ .circle = .{ .radius = c.radius, .at = plan.along(c.at, by, 1) } },
            .ring => |r| blk: {
                const ring = try a.alloc(Point, r.len);
                for (ring, r) |*p, q| p.* = plan.along(q, by, 1);
                break :blk .{ .ring = ring };
            },
        };
        out.holes = holes;
        return out;
    }
    /// The outer ring and then the holes, all counterclockwise, with curves as segments.
    pub fn rings(s: Section, a: Alloc) ![]const []const Point {
        var out: std.ArrayList([]const Point) = .empty;
        switch (s.kind) {
            .rectangle => try out.append(a, try a.dupe(Point, &plan.rect(s.at[0] - s.width / 2, s.at[1] - s.depth / 2, s.width, s.depth))),
            .circle, .chs => {
                try out.append(a, try mesh.circle(a, s.width / 2, s.at));
                if (s.wall > 0) try out.append(a, try mesh.circle(a, s.width / 2 - s.wall, s.at));
            },
            .profile => {
                try out.append(a, s.outer);
                for (s.holes) |h| try out.append(a, switch (h) {
                    .circle => |c| try mesh.circle(a, c.radius, c.at),
                    .ring => |r| r,
                });
            },
        }
        return out.items;
    }
    fn moved(input: Value, by: *Point) !Value {
        var v = input;
        while (is(v, "move")) {
            const t = try f.translation(v);
            if (t.origin[2] != 0) return error.ExpectedPlanShift;
            by.* = plan.along(by.*, .{ t.origin[0], t.origin[1] }, 1);
            v = try arg(v, "0");
        }
        return v;
    }
    /// `note` says which hole is wrong when the error is InvalidHole.
    pub fn parse(a: Alloc, input: Value, note: *Text) !Section {
        var by = Point{ 0, 0 };
        const v = try moved(input, &by);
        if (is(v, "rectangle")) return .{ .kind = .rectangle, .width = try size(v, "0"), .depth = try size(v, "1"), .at = by };
        if (is(v, "circle") or is(v, "chs")) {
            const d = try size(v, "0");
            const t = if (is(v, "chs")) try size(v, "wall") else 0;
            if (d - 2 * t <= eps) return error.CollapsedTube;
            return .{ .kind = if (t > 0) .chs else .circle, .width = d, .depth = d, .wall = t, .at = by };
        }
        if (!is(v, "profile")) return error.ExpectedSection;
        const outer = try outline(a, try arg(v, "0"));
        const raw = field(v, "holes") orelse Value{ .list = &.{} };
        if (raw != .list) return bad(a, note, "holes: takes a list of rings or circles", .{});
        const holes = try a.alloc(Hole, raw.list.len);
        for (holes, raw.list, 1..) |*hole, item, i| {
            var at = Point{ 0, 0 };
            const h = try moved(item, &at);
            if (is(h, "circle")) {
                const r = try size(h, "0") / 2;
                if (!plan.inside(outer, at)) return bad(a, note, "hole {d} is not inside the outer ring", .{i});
                if (plan.edgeDistance(outer, at) <= r + eps) return bad(a, note, "hole {d} touches the outer ring", .{i});
                hole.* = .{ .circle = .{ .radius = r, .at = at } };
            } else {
                if (!is(h, "ring") and !is(h, "rect")) return bad(a, note, "hole {d} is a {s}. Holes are rings or circles", .{ i, if (h == .record) h.record.name else @tagName(h) });
                const base = try outline(a, h);
                const ring = try a.alloc(Point, base.len);
                for (ring, base) |*q, b| q.* = plan.along(b, at, 1);
                if (!plan.inside(outer, ring[0])) return bad(a, note, "hole {d} is not inside the outer ring", .{i});
                if (plan.touch(ring, outer)) return bad(a, note, "hole {d} touches the outer ring", .{i});
                hole.* = .{ .ring = ring };
            }
            for (holes[0 .. i - 1], 1..) |other, j| {
                const clash = switch (hole.*) {
                    .circle => |c| switch (other) {
                        .circle => |o| plan.len(plan.sub(c.at, o.at)) <= c.radius + o.radius + eps,
                        .ring => |b| plan.inside(b, c.at) or plan.edgeDistance(b, c.at) <= c.radius + eps,
                    },
                    .ring => |b| switch (other) {
                        .circle => |c| plan.inside(b, c.at) or plan.edgeDistance(b, c.at) <= c.radius + eps,
                        .ring => |c| plan.touch(b, c) or plan.inside(b, c[0]) or plan.inside(c, b[0]),
                    },
                };
                if (clash) return bad(a, note, "hole {d} overlaps hole {d}", .{ i, j });
            }
        }
        const section = Section{ .kind = .profile, .outer = outer, .holes = holes };
        return if (by[0] == 0 and by[1] == 0) section else section.shift(a, by);
    }
    fn bad(a: Alloc, note: *Text, comptime fmt: Text, args: anytype) error{ InvalidHole, OutOfMemory } {
        note.* = try std.fmt.allocPrint(a, fmt, args);
        return error.InvalidHole;
    }
};
pub const Solid = struct {
    section: Section = .{},
    pose: Frame = .{},
    depth: f64 = 0,
    direction: V = f.Z,
    panel: bool = false,
    radius: f64 = 0,
    radians: f64 = 0,
    line: []const V = &.{},
    /// Faces in the solid's own frame: a loft, a skin or a sweep IFC cannot state exactly.
    mesh: ?Mesh = null,
    /// Radians of a revolve about the section's Y axis, which is the solid's Z.
    turn: f64 = 0,
    /// Solids taken out of this one, placed in its frame.
    cuts: []const Solid = &.{},
    pub fn parse(d: *Diagnostic, path: Path, input: Value) anyerror!Solid {
        var v = input;
        var pose: Frame = .{};
        while (is(v, "move") or is(v, "place")) {
            if (field(v, "on") != null) return d.fail(v, path, "place a part on a level, not its solid", .{});
            pose = pose.compose(f.placement(v) catch |err| return d.explain(v, path, err));
            v = try arg(v, "0");
        }
        var s = read(d, path, v) catch |err| return d.explain(v, path, err);
        s.pose = pose.compose(s.pose);
        return s;
    }
    /// A box around the solid in the frame its pose stands in. Curves are bounded from outside.
    pub fn box(s: Solid) Box {
        var b = Box{};
        if (s.mesh) |m| {
            for (m.points) |p| b.add(s.pose.pointAt(p));
            return b;
        }
        if (s.line.len > 0) {
            const r = s.section.width / 2;
            for (s.line) |p| for ([_]f64{ -r, r }) |x| for ([_]f64{ -r, r }) |y| for ([_]f64{ -r, r }) |z| b.add(s.pose.pointAt(f.add(p, .{ x, y, z })));
            return b;
        }
        const c = s.section.box();
        const curved = s.radius != 0 or s.turn != 0;
        const steps: usize = if (curved) 16 else 1;
        const angle = if (s.turn != 0) s.turn else s.radians;
        const grow = 1 / @cos(angle / 32);
        for (0..steps + 1) |i| {
            const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(steps));
            for ([_]f64{ c[0][0], c[1][0] }) |x| for ([_]f64{ c[0][1], c[1][1] }) |y| {
                if (s.turn != 0) {
                    b.add(s.pose.pointAt(.{ x * grow * @cos(angle * t), x * grow * @sin(angle * t), y }));
                } else if (s.radius != 0) {
                    const out = (s.radius + y) * grow;
                    b.add(s.pose.pointAt(.{ x, out * @cos(angle * t) - s.radius, (if (s.radius > 0) out else -out) * @sin(angle * t) }));
                } else b.add(s.pose.pointAt(f.add(.{ x, y, 0 }, f.mul(s.direction, s.depth * t))));
            };
        }
        return b;
    }
    fn shell(b: *mesh.Builder) !Solid {
        var pose: Frame = .{};
        const m = try b.result(&pose);
        return .{ .mesh = m, .pose = pose };
    }
    fn sectionOf(d: *Diagnostic, path: Path, profile: Value) !Section {
        var note: Text = "";
        return Section.parse(d.a, profile, &note) catch |err| {
            if (err == error.InvalidHole) return d.fail(profile, path, "profile: {s}", .{note});
            return d.explain(profile, path, err);
        };
    }
    fn read(d: *Diagnostic, path: Path, v: Value) !Solid {
        const a = d.a;
        if (is(v, "box")) {
            const w = try size(v, "0");
            const b = try size(v, "1");
            return .{ .section = .{ .kind = .rectangle, .width = w, .depth = b }, .depth = try size(v, "2"), .pose = if ((field(v, "centred") orelse Value{ .boolean = false }).boolean) .{} else .{ .origin = .{ w / 2, b / 2, 0 } } };
        }
        if (is(v, "panel")) {
            const pts = try arg(v, "0");
            if (pts != .list or pts.list.len < 3) return d.fail(v, path, "panel: supply at least three 3D points", .{});
            const o = try f.point(pts.list[0]);
            const x = f.sub(try f.point(pts.list[1]), o);
            // The plane is that of the first three points that are not in one line.
            var normal = V{ 0, 0, 0 };
            var third: usize = 3;
            for (pts.list[2..], 3..) |pt, i| {
                normal = f.cross(x, f.sub(try f.point(pt), o));
                third = i;
                if (f.norm(normal) > eps * f.norm(x)) break;
            }
            var pose = Frame.basis(o, normal, x) catch return d.fail(v, path, "panel: the points lie in one line. They must define a plane", .{});
            const ring = try a.alloc(Point, pts.list.len);
            for (pts.list, ring, 1..) |pt, *p, i| {
                const q = pose.inverse().pointAt(try f.point(pt));
                if (@abs(q[2]) > eps) {
                    if (third == 3) return d.fail(v, path, "panel: point {d} is {d} mm off the plane of points 1 to 3", .{ i, mm(@abs(q[2])) });
                    return d.fail(v, path, "panel: point {d} is {d} mm off the plane of points 1, 2 and {d}", .{ i, mm(@abs(q[2])), third });
                }
                p.* = .{ q[0], q[1] };
            }
            // The first corner can be reflex. Orient the face by its signed area.
            if (plan.area(ring) < 0) {
                pose.z = f.mul(pose.z, -1);
                for (ring) |*p| p[1] = -p[1];
            }
            try plan.validate(ring);
            const edges = if (field(v, "edges") != null) try symbol(v, "edges") else "square";
            const plumb = eq(edges, "plumb");
            if (!plumb and !eq(edges, "square")) return d.fail(v, path, "panel: choose :square or :plumb edges", .{});
            if (plumb and @abs(pose.z[2]) < 1e-10) return d.fail(v, path, "panel: a vertical face cannot have plumb edges", .{});
            const dir = if (plumb) pose.inverse().apply(f.mul(f.Z, if (pose.z[2] > 0) 1 else -1)) else f.Z;
            return .{ .section = .{ .kind = .profile, .outer = ring }, .panel = true, .pose = pose, .depth = try size(v, "1") / dir[2], .direction = dir };
        }
        if (is(v, "subtract")) {
            var base = try parse(d, path, try arg(v, "0"));
            const raw = try arg(v, "1");
            const list: []const Value = if (raw == .record) &.{raw} else try items(a, raw);
            if (list.len == 0) return d.fail(v, path, "subtract: supply at least one solid to cut with", .{});
            const cuts = try a.alloc(Solid, base.cuts.len + list.len);
            @memcpy(cuts[0..base.cuts.len], base.cuts);
            const reach = base.box();
            for (list, cuts[base.cuts.len..], 1..) |item, *cut, i| {
                cut.* = try parse(d, path, item);
                if (reach.apart(cut.box())) return d.fail(item, path, "subtract: cut {d} does not reach the solid", .{i});
                cut.pose = base.pose.inverse().compose(cut.pose);
            }
            base.cuts = cuts;
            return base;
        }
        if (is(v, "loft") or is(v, "surface")) {
            const raw = try items(a, try arg(v, "0"));
            const rows = try a.alloc([]const V, raw.len);
            for (raw, rows) |item, *row| row.* = if (item == .tuple) try a.dupe(V, &.{try f.point(item)}) else try points(a, item);
            var b = mesh.Builder{ .a = a, .name = v.record.name };
            _ = (if (is(v, "loft")) b.loft(rows) else b.surface(rows, try size(v, "1"))) catch |err| return if (err == error.InvalidMesh) d.fail(v, path, "{s}", .{b.note}) else err;
            return shell(&b);
        }
        if (is(v, "revolve")) {
            const section = try sectionOf(d, path, try arg(v, "0"));
            const angle = if (field(v, "angle")) |x| (if (x == .angle) x.angle else 0) else 360;
            if (!(angle > 1e-9 and angle <= 360 + 1e-9)) return d.fail(v, path, "revolve: angle: takes an angle above 0deg, up to 360deg", .{});
            const lo = section.box()[0][0];
            if (lo < -eps) return d.fail(v, path, "revolve: the section reaches {d} mm across the axis. Keep it on the positive side of X.", .{mm(-lo)});
            if (section.box()[1][0] <= eps) return d.fail(v, path, "revolve: the section lies on the axis. Keep it on the positive side of X.", .{});
            return .{ .section = section, .turn = std.math.degreesToRadians(@min(angle, 360)) };
        }
        if (!is(v, "extrude") and !is(v, "sweep")) return d.fail(v, path, "part: body must be a solid or a list of solids", .{});
        const raw = try arg(v, "0");
        var by = Point{ 0, 0 };
        const base = try Section.moved(raw, &by);
        var section = if (is(base, "named_profile")) blk: {
            const name = try label(base, "1");
            if (std.mem.trim(u8, name, " \t\r\n").len == 0 or try std.unicode.utf8CountCodepoints(name) > 255)
                return d.fail(base, path, "named_profile: use a nonblank name of at most 255 characters", .{});
            var named = try sectionOf(d, path, try Section.moved(try arg(base, "0"), &by));
            named.stock = name;
            break :blk named;
        } else try sectionOf(d, path, base);
        // An offset of named stock belongs to the solid placement. Keep
        // the shared IFC profile at its own origin for every cut length.
        var offset: Frame = .{};
        if (section.stock != null) {
            offset.origin = .{ by[0], by[1], 0 };
        } else if (by[0] != 0 or by[1] != 0) section = try section.shift(a, by);
        if (is(v, "extrude")) return .{ .section = section, .depth = try size(v, "1"), .pose = offset };
        const route = try arg(v, "1");
        if (section.stock != null and !is(route, "line"))
            return d.fail(v, path, "named_profile: use an extrusion or a straight sweep along a line", .{});
        const ref = if (field(v, "x")) |dir| try f.vector(dir) else null;
        // Only a round section on its own centre can be a swept disk.
        const disk = section.round() and section.at[0] == 0 and section.at[1] == 0 and offset.origin[0] == 0 and offset.origin[1] == 0;
        if (ref == null and !disk) return d.fail(v, path, "sweep: a {s} needs x: to orient it", .{if (section.round()) "moved circle" else @tagName(section.kind)});
        if (is(route, "arc")) {
            const arc = try f.bend(route, ref);
            if (disk and @abs(arc.radius) <= section.depth / 2 + eps) return error.FoldedSweep;
            for (section.box()) |p| if ((arc.radius + p[1]) * arc.radius <= 0) return error.FoldedSweep;
            return .{ .section = section, .pose = arc.pose, .depth = arc.depth, .radius = arc.radius, .radians = arc.radians };
        }
        if (is(route, "polyline") or is(route, "curve")) {
            const ctrl = try points(a, try arg(route, "0"));
            if (ctrl.len < 2) return error.InvalidPath;
            for (ctrl[1..], 1..) |p, i| if (f.norm(f.sub(p, ctrl[i - 1])) <= eps) {
                if (is(route, "polyline")) return error.InvalidPath;
                return d.fail(route, path, "curve: points {d} and {d} coincide", .{ i, i + 1 });
            };
            const closed = ctrl.len > 3 and f.norm(f.sub(ctrl[0], ctrl[ctrl.len - 1])) <= eps;
            const open = if (closed) ctrl[0 .. ctrl.len - 1] else ctrl;
            var way = mesh.Path{ .points = open, .source = &.{}, .closed = closed };
            if (is(route, "curve")) way = try mesh.spline(a, open, closed) else {
                const source = try a.alloc(usize, open.len);
                for (source, 1..) |*n, i| n.* = i;
                way.source = source;
            }
            var b = mesh.Builder{ .a = a, .name = "sweep" };
            const tube = disk and !closed;
            const length = (if (tube) b.tube(way, section.width / 2) else b.sweep(try section.rings(a), way, ref)) catch |err| return if (err == error.InvalidMesh) d.fail(route, path, "{s}", .{b.note}) else err;
            return if (tube) polygonal(a, section, way.points, length) else shell(&b);
        }
        if (!is(route, "line")) return d.fail(v, path, "sweep: choose a line, arc, polyline or curve", .{});
        const start = try f.point(try arg(route, "0"));
        const delta = f.sub(try f.point(try arg(route, "1")), start);
        const l = f.norm(delta);
        if (l <= eps) return error.InvalidPath;
        const frame = Frame.basis(start, delta, ref orelse if (@abs(delta[0]) < 0.9 * l) f.X else f.Y) catch return d.fail(route, path, "sweep: the path runs along x: at point 1. Choose another x:", .{});
        return .{ .section = section, .depth = l, .pose = if (section.stock != null) frame.compose(offset) else frame };
    }
    /// A round section along an open path of straight segments is an exact swept disk.
    fn polygonal(a: Alloc, section: Section, line: []const V, length: f64) !Solid {
        const pts = try a.dupe(V, line);
        const axis = try f.unit(f.sub(pts[1], pts[0]));
        var x: V = if (@abs(axis[0]) < 0.9) f.X else f.Y;
        for (pts[2..]) |p| {
            const n = f.cross(axis, f.sub(p, pts[0]));
            if (f.norm(n) > eps) {
                x = n;
                break;
            }
        }
        const pose = try Frame.basis(pts[0], axis, x);
        for (pts) |*p| p.* = pose.inverse().pointAt(p.*);
        return .{ .section = section, .pose = pose, .line = pts, .depth = length };
    }
};
pub fn mm(x: f64) f64 {
    const whole = @round(x * 1000);
    return if (whole == 0) @round(x * 100000) / 100 else whole;
}
pub fn metres(x: f64) f64 {
    return @round(x * 1000) / 1000;
}
