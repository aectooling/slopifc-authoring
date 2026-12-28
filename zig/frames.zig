//! Right-handed rigid transforms in metres. IFC axes store X and Z.
const std = @import("std");
const val = @import("value.zig");
const Value = val.Value;
const eq = val.eq;
const Text = []const u8;
pub const V = [3]f64;
pub const X: V = .{ 1, 0, 0 };
pub const Y: V = .{ 0, 1, 0 };
pub const Z: V = .{ 0, 0, 1 };
const eps = 1e-10;
pub fn add(a: V, b: V) V {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}
pub fn sub(a: V, b: V) V {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}
pub fn mul(a: V, k: f64) V {
    return .{ a[0] * k, a[1] * k, a[2] * k };
}
pub fn dot(a: V, b: V) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}
pub fn cross(a: V, b: V) V {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}
pub fn norm(v: V) f64 {
    return @sqrt(dot(v, v));
}
pub fn unit(v: V) !V {
    const m = @max(@abs(v[0]), @abs(v[1]), @abs(v[2]));
    if (m == 0 or !std.math.isFinite(m)) return error.ZeroDirection;
    const scaled: V = .{ v[0] / m, v[1] / m, v[2] / m };
    return mul(scaled, 1 / norm(scaled));
}
fn is(v: Value, name: Text) bool {
    return v == .record and v.record.schema == null and eq(v.record.name, name);
}
fn arity(v: Value, count: usize) !void {
    if (v != .record or v.record.fields.len != count) return error.InvalidGeometryArguments;
}
pub fn arg(v: Value, key: Text) !Value {
    return val.field(v, key) orelse error.InvalidGeometryArguments;
}
pub fn length(v: Value) !f64 {
    return if (v == .length and std.math.isFinite(v.length)) v.length else error.ExpectedLength;
}
pub fn point(v: Value) !V {
    if (v != .tuple or v.tuple.len != 3) return error.ExpectedPoint;
    return .{ try length(v.tuple[0]), try length(v.tuple[1]), try length(v.tuple[2]) };
}
pub fn vector(v: Value) !V {
    if (v == .symbol) {
        if (eq(v.symbol, "x")) return X;
        if (eq(v.symbol, "y")) return Y;
        if (eq(v.symbol, "z")) return Z;
    }
    if (v != .tuple or v.tuple.len != 3) return error.ExpectedDirection;
    var d: V = undefined;
    for (&d, v.tuple) |*x, item| x.* = if (item == .scalar) item.scalar else return error.ExpectedDirection;
    return unit(d);
}
pub fn reason(err: anyerror) Text {
    return switch (err) {
        error.ZeroDirection => "E_FRAME: use nonzero directions.",
        error.ExpectedDirection => "E_FRAME: use three dimensionless numbers or :x, :y, :z.",
        error.ParallelReference => "E_FRAME: choose an X reference that stays perpendicular or oblique to the tangent or Z axis.",
        error.ExpectedPoint => "E_FRAME: supply three lengths for a point.",
        error.DegenerateArc => "E_PATH: use three distinct non-collinear points for an arc.",
        error.UnsupportedArcReference => "E_CAPABILITY: choose X normal to the plane of the arc.",
        error.ExpectedAngle => "turn: needs an angle and cannot be combined with a frame",
        error.ExpectedFrame => "place at a point or a frame",
        error.ExpectedSource => "from: needs a point or a frame in the object's own axes",
        error.ExpectedLength => "Use a length such as 1m or 30mm.",
        else => "Check the dimensions and directions of this geometry.",
    };
}

pub const Frame = struct {
    origin: V = .{ 0, 0, 0 },
    x: V = X,
    z: V = Z,
    pub fn basis(o: V, normal: V, ref: V) !Frame {
        const z = try unit(normal);
        const y = cross(z, try unit(ref));
        if (norm(y) <= eps) return error.ParallelReference;
        return .{ .origin = o, .x = try unit(cross(y, z)), .z = z };
    }
    pub fn upright(f: Frame) bool {
        return std.meta.eql(f.x, X) and std.meta.eql(f.z, Z);
    }
    pub fn apply(f: Frame, v: V) V {
        return add(mul(f.x, v[0]), add(mul(cross(f.z, f.x), v[1]), mul(f.z, v[2])));
    }
    pub fn pointAt(f: Frame, v: V) V {
        return add(f.origin, f.apply(v));
    }
    pub fn inverse(f: Frame) Frame {
        const y = cross(f.z, f.x);
        var rev = Frame{ .x = .{ f.x[0], y[0], f.z[0] }, .z = .{ f.x[2], y[2], f.z[2] } };
        rev.origin = rev.apply(mul(f.origin, -1));
        return rev;
    }
    pub fn compose(f: Frame, child: Frame) Frame {
        return .{ .origin = add(f.origin, f.apply(child.origin)), .x = f.apply(child.x), .z = f.apply(child.z) };
    }
};
pub fn translation(v: Value) !Frame {
    if (!is(v, "move") or (v.record.fields.len != 3 and v.record.fields.len != 4)) return error.InvalidGeometryArguments;
    return .{ .origin = .{ try length(try arg(v, "1")), try length(try arg(v, "2")), if (v.record.fields.len == 4) try length(try arg(v, "3")) else 0 } };
}
pub fn parse(v: Value) !Frame {
    if (v == .tuple) return .{ .origin = try point(v) };
    if (is(v, "frame")) {
        try arity(v, 3);
        return Frame.basis(try point(try arg(v, "0")), try vector(try arg(v, "z")), try vector(try arg(v, "x")));
    }
    return error.ExpectedFrame;
}
// Rodrigues' rotation about a unit axis.
fn rotate(v: V, axis: V, c: f64, s: f64) V {
    return add(add(mul(v, c), mul(cross(axis, v), s)), mul(axis, dot(axis, v) * (1 - c)));
}
fn spot(v: Value) !Frame {
    if (v == .tuple and v.tuple.len == 2) return .{ .origin = .{ try length(v.tuple[0]), try length(v.tuple[1]), 0 } };
    return parse(v);
}
/// Where `place` puts the origin, or the plane given as `from:`.
pub fn target(v: Value) !Frame {
    const where = val.field(v, "1") orelse val.field(v, "where");
    var f = if (where) |p| try spot(p) else Frame{};
    if (val.field(v, "turn")) |angle| {
        if (angle != .angle or (where != null and where.? != .tuple)) return error.ExpectedAngle;
        const axis = if (val.field(v, "about")) |raw| try vector(raw) else Z;
        const a = std.math.degreesToRadians(@rem(angle.angle, 360));
        f.x = rotate(X, axis, @cos(a), @sin(a));
        f.z = if (std.meta.eql(axis, Z)) Z else rotate(Z, axis, @cos(a), @sin(a));
    }
    return f;
}
pub fn placement(v: Value) !Frame {
    if (is(v, "move")) return translation(v);
    const f = try target(v);
    const source = spot(val.field(v, "from") orelse return f) catch return error.ExpectedSource;
    return f.compose(source.inverse());
}
fn triple(a: std.mem.Allocator, v: V, comptime unitless: bool) !Value {
    const out = try a.alloc(Value, 3);
    for (out, v) |*o, n| o.* = if (unitless) .{ .scalar = n } else .{ .length = n };
    return .{ .tuple = out };
}
/// `plane.origin` as a point, `plane.x`, `plane.y` and `plane.z` as unit directions.
pub fn member(a: std.mem.Allocator, v: Value, key: Text) !Value {
    const f = try parse(v);
    if (eq(key, "origin")) return triple(a, f.origin, false);
    return triple(a, if (eq(key, "x")) f.x else if (eq(key, "z")) f.z else cross(f.z, f.x), true);
}
/// The frame that a `move` or `place` of a frame gives.
pub fn moved(a: std.mem.Allocator, v: Value) !Value {
    const f = (try placement(v)).compose(try parse(try arg(v, "0")));
    return .{ .record = .{ .name = "frame", .fields = try a.dupe(val.Field, &.{
        .{ .name = "0", .value = try triple(a, f.origin, false) },
        .{ .name = "z", .value = try triple(a, f.z, true) },
        .{ .name = "x", .value = try triple(a, f.x, true) },
    }) } };
}
const Bend = struct {
    pose: Frame = .{},
    depth: f64,
    // Signed radius encodes which way the plane normal points along local X.
    radius: f64 = 0,
    radians: f64 = 0,
};
pub fn bend(curve: Value, reference: ?V) !Bend {
    try arity(curve, 3);
    const a = try point(try arg(curve, "0"));
    const u = sub(try point(try arg(curve, "1")), a);
    const v = sub(try point(try arg(curve, "2")), a);
    const n = cross(u, v);
    if (norm(cross(try unit(u), try unit(v))) <= eps) return error.DegenerateArc;
    const normal = try unit(n);
    const ref = reference orelse normal;
    const offset = mul(add(mul(cross(v, n), dot(u, u)), mul(cross(n, u), dot(v, v))), 0.5 / dot(n, n));
    const r = norm(offset);
    if (!(r > eps) or !std.math.isFinite(r)) return error.DegenerateArc;
    const radial = mul(offset, -1 / r);
    const tangent = cross(normal, radial);
    const end = try unit(sub(v, offset));
    var theta = std.math.atan2(dot(tangent, end), dot(radial, end));
    if (theta < 0) theta += 2 * std.math.pi;
    if (theta <= eps or theta >= 2 * std.math.pi - eps) return error.DegenerateArc;
    // Only an axial fixed reference is an exact surface of revolution.
    if (norm(cross(normal, ref)) > eps) {
        if (@abs(dot(normal, ref)) <= eps) {
            var singular = @mod(std.math.atan2(-dot(radial, ref), dot(tangent, ref)), std.math.pi);
            if (singular > std.math.pi - eps) singular = 0;
            if (singular <= theta + eps) return error.ParallelReference;
        }
        return error.UnsupportedArcReference;
    }
    return .{ .depth = r * theta, .pose = try Frame.basis(a, tangent, ref), .radius = if (dot(normal, ref) > 0) r else -r, .radians = theta };
}
test "projection is right handed, inner offsets follow rotated axes" {
    const f = try Frame.basis(.{ 1, 2, 3 }, .{ 3, 0, 4 }, .{ 3, 7, 4 });
    try std.testing.expectApproxEqAbs(1, f.x[1], eps);
    const end = f.compose(.{ .origin = .{ 0, 0, 5 } }).origin;
    for (end, V{ 4, 2, 7 }) |a, b| try std.testing.expectApproxEqAbs(b, a, eps);
    try std.testing.expectError(error.ParallelReference, Frame.basis(.{ 0, 0, 0 }, X, X));
}
