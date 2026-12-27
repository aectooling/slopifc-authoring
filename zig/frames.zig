//! Right-handed rigid transforms in metres. IFC axes store X and Z.
const std = @import("std");
const val = @import("value.zig");
const Value = val.Value;
const eq = val.eq;
const Text = []const u8;
pub const V = [3]f64;
const X: V = .{ 1, 0, 0 };
const Y: V = .{ 0, 1, 0 };
const Z: V = .{ 0, 0, 1 };
const eps = 1e-10;
fn add(a: V, b: V) V {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}
fn sub(a: V, b: V) V {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}
fn mul(a: V, k: f64) V {
    return .{ a[0] * k, a[1] * k, a[2] * k };
}
fn dot(a: V, b: V) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}
fn cross(a: V, b: V) V {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}
fn norm(v: V) f64 {
    return @sqrt(dot(v, v));
}
fn unit(v: V) !V {
    const m = @max(@abs(v[0]), @abs(v[1]), @abs(v[2]));
    if (m == 0 or !std.math.isFinite(m)) return error.ZeroDirection;
    const scaled: V = .{ v[0] / m, v[1] / m, v[2] / m };
    return mul(scaled, 1 / norm(scaled));
}
fn turn(v: V, k: V, a: f64) V {
    return add(add(mul(v, @cos(a)), mul(cross(k, v), @sin(a))), mul(k, dot(k, v) * (1 - @cos(a))));
}
fn is(v: Value, name: Text) bool {
    return v == .record and v.record.schema == null and eq(v.record.name, name);
}
fn arity(v: Value, count: usize) !void {
    if (v != .record or v.record.fields.len != count) return error.InvalidGeometryArguments;
}
fn arg(v: Value, key: Text) !Value {
    return val.field(v, key) orelse error.InvalidGeometryArguments;
}
fn length(v: Value) !f64 {
    return if (v == .length and std.math.isFinite(v.length)) v.length else error.ExpectedLength;
}
fn point(v: Value) !V {
    if (v != .tuple or v.tuple.len != 3) return error.ExpectedPoint;
    return .{ try length(v.tuple[0]), try length(v.tuple[1]), try length(v.tuple[2]) };
}
fn vector(v: Value) !V {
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
        error.ZeroDirection, error.CollinearPlane => "E_FRAME: use distinct non-collinear points and nonzero directions.",
        error.ExpectedDirection => "E_FRAME: use three dimensionless numbers or :x, :y, :z.",
        error.ParallelReference => "E_FRAME: choose an X reference that stays perpendicular or oblique to the tangent or Z axis.",
        error.ExpectedAngle => "E_FRAME: use an angle such as 30deg for rotation.",
        error.ExpectedPoint => "E_FRAME: supply three lengths for a point.",
        error.DisconnectedPath, error.NonTangentPath => "E_PATH: successive lines must meet and have the same forward tangent.",
        error.ZeroLengthPath, error.DegenerateArc, error.InvalidPath => "E_PATH: use a nonempty path with distinct endpoints and non-collinear arc points.",
        error.UnsupportedMixedPath, error.UnsupportedArcReference => "E_CAPABILITY: use forward collinear lines or one arc with X normal to its plane.",
        error.UnsupportedExtrusionDirection => "E_CAPABILITY: extrusion supports only :local_z. Use sweep for a directed path.",
        error.InvalidGeometryArguments => "Check the geometry arguments. A sweep requires a path and x: reference.",
        error.FrameLimit => "Frame nesting exceeds 64 levels.",
        error.ExpectedLength => "Use a length such as 1m or 30mm.",
        error.NonpositiveDimension => "Use a length greater than zero.",
        error.ExpectedPlane => "Use :xy, :yz, :zx or three ordered 3D points.",
        error.ExpectedFrame => "Use a 3D point, frame or plane for placement.",
        error.ExpectedSweep => "Supply an extrusion or a sweep as the body.",
        error.InvalidPlacement => "Placement coordinates must be finite.",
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
    pub fn compose(f: Frame, child: Frame) Frame {
        return .{ .origin = add(f.origin, f.apply(child.origin)), .x = f.apply(child.x), .z = f.apply(child.z) };
    }
};
pub fn translation(v: Value) !Frame {
    if (!is(v, "move") or (v.record.fields.len != 3 and v.record.fields.len != 4)) return error.InvalidGeometryArguments;
    return .{ .origin = .{ try length(try arg(v, "1")), try length(try arg(v, "2")), if (v.record.fields.len == 4) try length(try arg(v, "3")) else 0 } };
}
pub fn parse(v: Value, depth: usize) anyerror!Frame {
    if (depth > 64) return error.FrameLimit;
    if (v == .tuple) return .{ .origin = try point(v) };
    if (is(v, "frame")) {
        try arity(v, 3);
        return Frame.basis(try point(try arg(v, "0")), try vector(try arg(v, "z")), try vector(try arg(v, "x")));
    }
    if (is(v, "plane")) {
        const a = try arg(v, "0");
        if (a == .symbol) {
            try arity(v, 1);
            if (eq(a.symbol, "xy")) return .{};
            if (eq(a.symbol, "yz")) return .{ .x = Y, .z = X };
            if (eq(a.symbol, "zx")) return .{ .x = Z, .z = Y };
            return error.ExpectedPlane;
        }
        try arity(v, 3);
        const o = try point(a);
        const x = try unit(sub(try point(try arg(v, "1")), o));
        const z = cross(x, try unit(sub(try point(try arg(v, "2")), o)));
        if (norm(z) <= eps) return error.CollinearPlane;
        return Frame.basis(o, z, x);
    }
    if (is(v, "move")) return (try translation(v)).compose(try parse(try arg(v, "0"), depth + 1));
    if (is(v, "rotate")) {
        try arity(v, 3);
        const f = try parse(try arg(v, "0"), depth + 1);
        const k = try vector(try arg(v, "axis"));
        const angle = try arg(v, "angle");
        if (angle != .angle) return error.ExpectedAngle;
        const rad = std.math.degreesToRadians(angle.angle);
        return Frame.basis(f.origin, turn(f.z, k, rad), turn(f.x, k, rad));
    }
    return error.ExpectedFrame;
}
pub const Body = struct {
    profile: Value,
    pose: Frame = .{},
    depth: f64,
    // Signed radius encodes which way the plane normal points along local X.
    radius: f64 = 0,
    radians: f64 = 0,
};
fn bend(profile: Value, curve: Value, ref: V) !Body {
    try arity(curve, 3);
    const a = try point(try arg(curve, "0"));
    const u = sub(try point(try arg(curve, "1")), a);
    const v = sub(try point(try arg(curve, "2")), a);
    const n = cross(u, v);
    if (norm(cross(try unit(u), try unit(v))) <= eps) return error.DegenerateArc;
    const normal = try unit(n);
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
    return .{ .profile = profile, .depth = r * theta, .pose = try Frame.basis(a, tangent, ref), .radius = if (dot(normal, ref) > 0) r else -r, .radians = theta };
}
pub fn body(v: Value, depth: usize) anyerror!Body {
    if (depth > 64) return error.FrameLimit;
    if (is(v, "move") or is(v, "orient")) {
        var inner = try body(try arg(v, "0"), depth + 1);
        if (is(v, "orient")) try arity(v, 2);
        const outer = if (is(v, "move")) try translation(v) else try parse(try arg(v, "1"), 0);
        inner.pose = outer.compose(inner.pose);
        for (inner.pose.origin) |x| if (!std.math.isFinite(x)) return error.InvalidPlacement;
        return inner;
    }
    const profile = try arg(v, "0");
    if (is(v, "extrude")) {
        if (val.field(v, "along")) |axis| {
            try arity(v, 3);
            if (axis != .symbol or !eq(axis.symbol, "local_z")) return error.UnsupportedExtrusionDirection;
        } else try arity(v, 2);
        const d = try length(try arg(v, "1"));
        if (d <= 0) return error.NonpositiveDimension;
        return .{ .profile = profile, .depth = d };
    }
    if (!is(v, "sweep")) return error.ExpectedSweep;
    try arity(v, 3);
    const ref = try vector(try arg(v, "x"));
    const route = try arg(v, "1");
    const segments: []const Value = if (is(route, "path")) blk: {
        try arity(route, 1);
        const list = try arg(route, "0");
        if (list != .list or list.list.len == 0 or list.list.len > 1024) return error.InvalidPath;
        break :blk list.list;
    } else &.{route};
    if (segments.len == 1 and is(segments[0], "arc")) return bend(profile, segments[0], ref);
    var start: V = undefined;
    var end: V = undefined;
    var z: V = undefined;
    for (segments, 0..) |seg, i| {
        if (!is(seg, "line")) return error.UnsupportedMixedPath;
        try arity(seg, 2);
        const a = try point(try arg(seg, "0"));
        const b = try point(try arg(seg, "1"));
        const d = sub(b, a);
        if (norm(d) <= eps) return error.ZeroLengthPath;
        const t = try unit(d);
        if (i == 0) {
            start = a;
            z = t;
        } else {
            if (norm(sub(a, end)) > eps) return error.DisconnectedPath;
            if (norm(sub(t, z)) > eps or norm(cross(sub(b, start), z)) > eps) return error.NonTangentPath;
        }
        end = b;
    }
    const span = norm(sub(end, start));
    if (!std.math.isFinite(span)) return error.InvalidPath;
    return .{ .profile = profile, .pose = try Frame.basis(start, z, ref), .depth = span };
}
test "projection is right handed, inner offsets follow rotated axes" {
    const f = try Frame.basis(.{ 1, 2, 3 }, .{ 3, 0, 4 }, .{ 3, 7, 4 });
    try std.testing.expectApproxEqAbs(1, f.x[1], eps);
    const end = f.compose(.{ .origin = .{ 0, 0, 5 } }).origin;
    for (end, V{ 4, 2, 7 }) |a, b| try std.testing.expectApproxEqAbs(b, a, eps);
    try std.testing.expectError(error.ParallelReference, Frame.basis(.{ 0, 0, 0 }, X, X));
}
