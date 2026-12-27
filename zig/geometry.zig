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
const Alloc = std.mem.Allocator;
const Text = []const u8;
pub const Path = []const Text;
pub const Diagnostic = struct {
    a: Alloc,
    out: *@import("diagnostic.zig").Diagnostic,
    pub fn fail(d: *Diagnostic, v: Value, path: Path, comptime fmt: Text, args: anytype) error{ InvalidGeometry, OutOfMemory } {
        d.out.fail(d.a, v, path, fmt, args) catch return error.OutOfMemory;
        return error.InvalidGeometry;
    }
    pub fn explain(d: *Diagnostic, v: Value, path: Path, err: anyerror) anyerror {
        if (err == error.OutOfMemory or d.out.message.len != 0) return err;
        const reason: Text = switch (err) {
            error.ExpectedNamedLevel => "use a named level such as level(\"Ground\", 0m)",
            error.ConflictingLevel => "each level name needs one consistent elevation",
            error.ConflictingMaterialDefinition => "a material name must have one consistent definition throughout the assembly",
            error.ConflictingLayerSetDefinition => "reuse the same ordered materials and thicknesses for a layer set name",
            error.MaterialWithLayerSet => "Remove the material argument when using layers. Each layer already specifies its material",
            error.ExpectedLayerSet, error.ExpectedLayer, error.EmptyLayerSet, error.InvalidLayerSetName => "supply a positive thickness or layers(name, [layer(material, thickness), ...])",
            error.ExpectedPositiveMaterialProperty => "material density, conductivity, specific heat, modulus and strength must be positive",
            error.ExpectedMaterial, error.ExpectedMaterialText => "use a material definition or a nonempty material name",
            error.InvalidProfileWinding, error.DegenerateProfile, error.SelfIntersectingProfile => "use a simple counterclockwise ring of at least three distinct points, without repeating the first",
            error.CurveLimit => "the curve exceeds the precision available for a vertical cut",
            error.InvalidPath => "use a path with distinct endpoints and no reversals",
            error.InvalidWallLength => "use two distinct wall endpoints",
            error.CollapsedTube => "the tube wall leaves no hollow section. Reduce its thickness",
            error.FoldedSweep => "the section reaches the bend axis. Increase the radius",
            error.ExpectedLength => "supply a dimension in length units",
            error.ExpectedPositiveLength, error.InvalidLayerThickness => "supply a length greater than 0.01 mm",
            error.ExpectedPoint => "supply a point with the required number of length coordinates",
            error.ExpectedSymbol => "use a symbol such as :member",
            error.ExpectedText => "use nonempty text",
            error.ExpectedAngle => "turn: needs an angle and cannot be combined with a frame",
            error.ExpectedFrame => "place at a point or a frame",
            error.ExpectedDirection, error.ZeroDirection, error.ParallelReference, error.DegenerateArc, error.UnsupportedArcReference => f.reason(err),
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
    var v = input;
    var x: f64 = 0;
    var y: f64 = 0;
    while (is(v, "move")) {
        const t = try f.translation(v);
        if (t.origin[2] != 0) return error.ExpectedPoint;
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
    try plan.validate(pts);
    return pts;
}
pub const Hole = union(enum) { circle: f64, ring: Ring };
pub const Section = struct {
    kind: enum { rectangle, circle, chs, profile },
    width: f64 = 0,
    depth: f64 = 0,
    wall: f64 = 0,
    outer: Ring = &.{},
    holes: []const Hole = &.{},
    pub fn round(s: Section) bool {
        return s.kind == .circle or s.kind == .chs;
    }
    fn parse(a: Alloc, v: Value) !Section {
        if (is(v, "rectangle")) return .{ .kind = .rectangle, .width = try size(v, "0"), .depth = try size(v, "1") };
        if (is(v, "circle") or is(v, "chs")) {
            const d = try size(v, "0");
            const t = if (is(v, "chs")) try size(v, "wall") else 0;
            if (d - 2 * t <= eps) return error.CollapsedTube;
            return .{ .kind = if (t > 0) .chs else .circle, .width = d, .depth = d, .wall = t };
        }
        if (!is(v, "profile")) return error.InvalidProfileWinding;
        const outer = try outline(a, try arg(v, "0"));
        const raw = field(v, "holes") orelse Value{ .list = &.{} };
        if (raw != .list) return error.InvalidProfileWinding;
        const holes = try a.alloc(Hole, raw.list.len);
        const zero = Point{ 0, 0 };
        for (holes, raw.list, 0..) |*hole, h, i| {
            if (is(h, "circle")) {
                const r = try size(h, "0") / 2;
                if (!plan.inside(outer, zero) or plan.edgeDistance(outer, zero) <= r + eps) return error.InvalidHole;
                hole.* = .{ .circle = r };
            } else {
                const ring = try outline(a, h);
                if (!plan.inside(outer, ring[0]) or plan.touch(ring, outer)) return error.InvalidHole;
                hole.* = .{ .ring = ring };
            }
            for (holes[0..i]) |other| {
                const clash = switch (hole.*) {
                    .circle => |r| switch (other) {
                        .circle => true,
                        .ring => |b| plan.inside(b, zero) or plan.edgeDistance(b, zero) <= r + eps,
                    },
                    .ring => |b| switch (other) {
                        .circle => |r| plan.inside(b, zero) or plan.edgeDistance(b, zero) <= r + eps,
                        .ring => |c| plan.touch(b, c) or plan.inside(b, c[0]) or plan.inside(c, b[0]),
                    },
                };
                if (clash) return error.InvalidHole;
            }
        }
        return .{ .kind = .profile, .outer = outer, .holes = holes };
    }
};
fn mitre(axis: V, adjacent: V) !V {
    const tangent = try f.unit(adjacent);
    const scale = 1 + f.dot(axis, tangent);
    if (scale <= 1e-10) return error.InvalidPath;
    return f.mul(f.add(axis, tangent), 1 / scale);
}
pub const Solid = struct {
    section: Section,
    pose: Frame = .{},
    depth: f64,
    direction: V = f.Z,
    panel: bool = false,
    radius: f64 = 0,
    radians: f64 = 0,
    line: []const V = &.{},
    pub fn parse(d: *Diagnostic, path: Path, input: Value) !Solid {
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
            const normal = f.cross(x, f.sub(try f.point(pts.list[2]), o));
            var pose = Frame.basis(o, normal, x) catch return d.fail(v, path, "panel: points 1 to 3 must define a plane", .{});
            const ring = try a.alloc(Point, pts.list.len);
            for (pts.list, ring, 1..) |pt, *p, i| {
                const q = pose.inverse().pointAt(try f.point(pt));
                if (@abs(q[2]) > eps) return d.fail(v, path, "panel: point {d} is {d} mm off the plane of points 1 to 3", .{ i, mm(@abs(q[2])) });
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
        if (!is(v, "extrude") and !is(v, "sweep")) return d.fail(v, path, "part: body must be a solid or a list of solids", .{});
        const profile = try arg(v, "0");
        const section = Section.parse(a, profile) catch |err| {
            if (err == error.InvalidHole) return d.fail(profile, path, "profile: holes must lie strictly inside the outer ring and clear each other", .{});
            return d.explain(profile, path, err);
        };
        if (is(v, "extrude")) return .{ .section = section, .depth = try size(v, "1") };
        const route = try arg(v, "1");
        if (is(route, "polyline") and !section.round()) return d.fail(v, path, "sweep: only circle and chs can follow a polyline", .{});
        const ref = if (field(v, "x")) |dir| try f.vector(dir) else null;
        if (ref == null and !section.round()) return d.fail(v, path, "sweep: a {s} needs x: to orient it", .{profile.record.name});
        if (is(route, "arc")) {
            const arc = try f.bend(route, ref);
            if (@abs(arc.radius) <= section.depth / 2 + eps) return error.FoldedSweep;
            for (section.outer) |p| if ((arc.radius + p[1]) * arc.radius <= 0) return error.FoldedSweep;
            return .{ .section = section, .pose = arc.pose, .depth = arc.depth, .radius = arc.radius, .radians = arc.radians };
        }
        if (is(route, "polyline")) {
            const raw = try arg(route, "0");
            if (raw != .list or raw.list.len < 2) return error.InvalidPath;
            const pts = try a.alloc(V, raw.list.len);
            var length: f64 = 0;
            for (raw.list, pts) |p, *q| q.* = try f.point(p);
            for (pts[1..], 1..) |p, i| {
                const delta = f.sub(p, pts[i - 1]);
                const l = f.norm(delta);
                if (l <= eps) return error.InvalidPath;
                const axis = try f.unit(delta);
                // Both end planes have unit projection along the segment. Their
                // difference gives the maximum loss of length per unit radius.
                const start = if (i == 1) axis else try mitre(axis, f.sub(pts[i - 1], pts[i - 2]));
                const end = if (i + 1 == pts.len) axis else try mitre(axis, f.sub(pts[i + 1], p));
                const needed = section.width / 2 * f.norm(f.sub(end, start));
                if (l <= needed + eps) return d.fail(route, path, "sweep: the mitre between points {d} and {d} needs more than {d} mm, but the segment is {d} mm", .{ i, i + 1, mm(needed), mm(l) });
                length += l;
            }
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
        if (!is(route, "line")) return d.fail(v, path, "sweep: choose a line, arc or polyline", .{});
        const start = try f.point(try arg(route, "0"));
        const delta = f.sub(try f.point(try arg(route, "1")), start);
        const l = f.norm(delta);
        if (l <= eps) return error.InvalidPath;
        return .{ .section = section, .depth = l, .pose = try Frame.basis(start, delta, ref orelse if (@abs(delta[0]) < 0.9 * l) f.X else f.Y) };
    }
};
pub fn mm(x: f64) f64 {
    const whole = @round(x * 1000);
    return if (whole == 0) @round(x * 100000) / 100 else whole;
}
pub fn metres(x: f64) f64 {
    return @round(x * 1000) / 1000;
}
