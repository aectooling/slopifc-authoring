//! Plan geometry in metres. Wall ends are lines x = station + slope * y
//! in wall coordinates. All layer interfaces use the very same two lines.
const std = @import("std");
const Alloc = std.mem.Allocator;
pub const eps = 0.00001;
pub const Point = [2]f64;
pub const Ring = []const Point;
pub fn sub(a: Point, b: Point) Point {
    return .{ a[0] - b[0], a[1] - b[1] };
}
pub fn dot(a: Point, b: Point) f64 {
    return a[0] * b[0] + a[1] * b[1];
}
pub fn cross(a: Point, b: Point) f64 {
    return a[0] * b[1] - a[1] * b[0];
}
pub fn len(a: Point) f64 {
    return @sqrt(dot(a, a));
}
pub fn along(a: Point, v: Point, t: f64) Point {
    return .{ a[0] + t * v[0], a[1] + t * v[1] };
}
pub fn rect(x: f64, y: f64, w: f64, d: f64) [4]Point {
    return .{ .{ x, y }, .{ x + w, y }, .{ x + w, y + d }, .{ x, y + d } };
}
fn distance(p: Point, a: Point, b: Point) f64 {
    const v = sub(b, a);
    return len(sub(p, along(a, v, std.math.clamp(dot(sub(p, a), v) / dot(v, v), 0, 1))));
}
pub fn edgeDistance(r: Ring, p: Point) f64 {
    var d = std.math.inf(f64);
    for (r, 0..) |a, i| d = @min(d, distance(p, a, r[(i + 1) % r.len]));
    return d;
}
pub fn inside(r: Ring, p: Point) bool {
    var hit = false;
    for (r, 0..) |a, i| {
        const b = r[(i + 1) % r.len];
        if ((a[1] > p[1]) != (b[1] > p[1]) and p[0] < a[0] + (p[1] - a[1]) * (b[0] - a[0]) / (b[1] - a[1])) hit = !hit;
    }
    return hit;
}
fn intersect(a: Point, b: Point, c: Point, d: Point) bool {
    const u = sub(b, a);
    const v = sub(d, c);
    return (cross(u, sub(c, a)) * cross(u, sub(d, a)) < 0 and cross(v, sub(a, c)) * cross(v, sub(b, c)) < 0) or @min(distance(a, c, d), distance(b, c, d), distance(c, a, b), distance(d, a, b)) <= eps;
}
pub fn touch(a: Ring, b: Ring) bool {
    for (a, 0..) |p, i| for (b, 0..) |q, j| {
        if (intersect(p, a[(i + 1) % a.len], q, b[(j + 1) % b.len])) return true;
    };
    return false;
}
pub fn area(r: Ring) f64 {
    var result: f64 = 0;
    for (r, 0..) |p, i| result += cross(sub(p, r[0]), sub(r[(i + 1) % r.len], r[0]));
    return result / 2;
}
pub fn validate(r: Ring) !void {
    if (r.len < 3 or !(area(r) > eps * eps)) return error.InvalidProfileWinding;
    for (r, 0..) |a, i| {
        const b = r[(i + 1) % r.len];
        const c = r[(i + 2) % r.len];
        if (len(sub(b, a)) <= eps or distance(a, b, c) <= eps or distance(c, a, b) <= eps) return error.DegenerateProfile;
        for (r[i + 1 ..], i + 1..) |p, j| {
            if (j == i + 1 or (i == 0 and j + 1 == r.len)) continue;
            if (intersect(a, b, p, r[(j + 1) % r.len])) return error.SelfIntersectingProfile;
        }
    }
}

/// The outline with every edge moved out by d, or in where d is negative.
/// Edges keep their direction and corners meet in a mitre. Null where an
/// edge has no length left or the outline meets itself.
pub fn offset(a: Alloc, r: Ring, d: f64) !?Ring {
    const out = try a.alloc(Point, r.len);
    for (out, r, 0..) |*q, p, i| {
        const u = unit(sub(p, r[(i + r.len - 1) % r.len]));
        const v = unit(sub(r[(i + 1) % r.len], p));
        // The outside of a counterclockwise outline is on the right.
        q.* = along(p, .{ u[1] + v[1], -u[0] - v[0] }, d / (1 + dot(u, v)));
    }
    for (r, out, 0..) |p, q, i| {
        const j = (i + 1) % r.len;
        if (dot(sub(r[j], p), sub(out[j], q)) <= 0) return null;
    }
    validate(out) catch return null;
    return out;
}
fn unit(v: Point) Point {
    return .{ v[0] / len(v), v[1] / len(v) };
}
/// The largest distance toward d that offset can still move the outline.
pub fn furthest(a: Alloc, r: Ring, d: f64) !f64 {
    var good: f64 = 0;
    var bad = d;
    for (0..40) |_| {
        const mid = (good + bad) / 2;
        if (try offset(a, r, mid) != null) good = mid else bad = mid;
    }
    return good;
}

/// Where a wall stops: at `station` on its line, from there along one slope
/// toward its right face and along another toward its left face.
pub const End = struct {
    station: f64,
    slopes: [2]f64 = .{ 0, 0 },
    neighbour: ?usize = null,
    pub fn at(e: End, y: f64) f64 {
        return e.station + y * e.slopes[@intFromBool(y > 0)];
    }
    fn bent(e: End) bool {
        return @abs(e.slopes[0] - e.slopes[1]) > 1e-9;
    }
};
/// A wall drawn from a to b. Its right face lies at y = right, its left face
/// a width further, so the line may be a face, the middle or any other layer.
pub const Wall = struct {
    a: Point,
    b: Point,
    axis: Point,
    length: f64,
    width: f64,
    right: f64,
    ends: [2]End,
    pub fn init(a: Point, b: Point, width: f64, right: f64) !Wall {
        const d = sub(b, a);
        const l = len(d);
        if (!(l > eps) or !std.math.isFinite(l)) return error.InvalidWallLength;
        return .{ .a = a, .b = b, .axis = .{ d[0] / l, d[1] / l }, .length = l, .width = width, .right = right, .ends = .{ .{ .station = 0 }, .{ .station = l } } };
    }
    pub fn left(w: Wall) f64 {
        return w.right + w.width;
    }
    pub fn middle(w: Wall) f64 {
        return w.right + w.width / 2;
    }
    /// The outline of the slice from y to y + t.
    pub fn outline(w: Wall, a: Alloc, y: f64, t: f64) !Ring {
        const s = w.ends[0];
        const e = w.ends[1];
        const across = y < -eps and y + t > eps;
        var out: std.ArrayList(Point) = .empty;
        try out.appendSlice(a, &.{ .{ s.at(y), y }, .{ e.at(y), y } });
        if (across and e.bent()) try out.append(a, .{ e.station, 0 });
        try out.appendSlice(a, &.{ .{ e.at(y + t), y + t }, .{ s.at(y + t), y + t } });
        if (across and s.bent()) try out.append(a, .{ s.station, 0 });
        return out.items;
    }
    fn centred(w: Wall) Wall {
        var c = w;
        c.a = along(w.a, .{ -w.axis[1], w.axis[0] }, w.middle());
        c.b = along(w.b, .{ -w.axis[1], w.axis[0] }, w.middle());
        return c;
    }
    fn endpoint(w: Wall, t: f64) ?usize {
        return if (@abs(t) <= eps) 0 else if (@abs(t - w.length) <= eps) 1 else null;
    }
};
pub const Contact = union(enum) {
    none,
    overlap,
    crossing: Point,
    penetration: struct { first: bool, depth: f64 },
    connection: struct { a: ?usize, b: ?usize, first: End, second: End },
};
fn face(a: Wall, b: Wall, at: usize, other: ?usize) End {
    const s = cross(a.axis, b.axis);
    const c = dot(a.axis, b.axis);
    const x: f64 = if (at == 0) 0 else a.length;
    if (@abs(s) < 1e-10) return .{ .station = x };
    // At a corner a face of a meets the face of b that carries on from it. The
    // cut runs from there to the point where both lines end and on to the
    // other pair of faces.
    if (other) |j| {
        var end = End{ .station = x };
        const faces = if (at == j) [2]f64{ b.left(), b.right } else [2]f64{ b.right, b.left() };
        for (&end.slopes, [_]f64{ a.right, a.left() }, faces) |*slope, y, f| {
            if (@abs(y) > eps) slope.* = (c * y - f) / s / y;
        }
        return end;
    }
    // At a T stop at the nearer face only.
    const near = if ((s < 0) == (at == 0)) b.left() else b.right;
    return .{ .station = x - near / s, .slopes = .{ c / s, c / s } };
}
// Project both unjoined rectangles on each wall's length and width axes.
// This also finds overlaps where neither line enters the other wall.
fn separated(first: Wall, second: Wall) bool {
    const a = first.centred();
    const b = second.centred();
    const u = sub(b.a, a.a);
    const v = sub(b.b, a.a);
    const dx = @abs(cross(a.axis, b.axis)) * b.width / 2;
    const x = dot(a.axis, u);
    const y = dot(a.axis, v);
    if (@max(x, y) + dx <= eps or @min(x, y) - dx >= a.length - eps) return true;
    const reach = (a.width + @abs(dot(a.axis, b.axis)) * b.width) / 2;
    const p = cross(a.axis, u);
    const q = cross(a.axis, v);
    return @max(p, q) <= -reach + eps or @min(p, q) >= reach - eps;
}
pub fn contact(a: Wall, b: Wall) Contact {
    const d = sub(b.a, a.a);
    const s = cross(a.axis, b.axis);
    if (@abs(s) > 1e-10) {
        const t = cross(d, b.axis) / s;
        const u = cross(d, a.axis) / s;
        if (t >= -eps and u >= -eps and t <= a.length + eps and u <= b.length + eps) {
            const i = a.endpoint(t);
            const j = b.endpoint(u);
            if (i == null and j == null) return .{ .crossing = along(a.a, a.axis, t) };
            return .{ .connection = .{ .a = i, .b = j, .first = if (i) |k| face(a, b, k, j) else undefined, .second = if (j) |k| face(b, a, k, i) else undefined } };
        }
    } else {
        for ([_]Point{ a.a, a.b }, 0..) |p, i| for ([_]Point{ b.a, b.b }, 0..) |q, j| {
            if (len(sub(p, q)) <= eps and (dot(a.axis, b.axis) > 0) == (i != j)) return .{ .connection = .{ .a = i, .b = j, .first = a.ends[i], .second = b.ends[j] } };
        };
    }
    for ([_]Wall{ a, b }, [_]Wall{ b, a }, 0..) |w, v, i| for ([_]Point{ w.a, w.b }) |p| {
        const off = sub(p, v.a);
        const x = dot(off, v.axis);
        const y = cross(v.axis, off);
        const depth = @min(y - v.right, v.left() - y);
        if (x > eps and x < v.length - eps and depth > eps) return .{ .penetration = .{ .first = i == 0, .depth = depth } };
    };
    return if (separated(a, b) or separated(b, a)) .none else .overlap;
}

// Split convex cells along outline edges. Membership is constant inside each
// cell. A linear height reaches both extrema at vertices, including at seams
// and intersections wholly inside a wall. No sampling grid or convexity
// assumption on the input outlines is needed.
pub const Cells = struct {
    a: Alloc,
    pieces: std.ArrayList(Ring) = .empty,
    pub fn init(a: Alloc, r: Ring) !Cells {
        var self = Cells{ .a = a };
        var lo = r[0];
        var hi = r[0];
        for (r) |p| inline for (0..2) |k| {
            lo[k] = @min(lo[k], p[k]);
            hi[k] = @max(hi[k], p[k]);
        };
        try self.pieces.append(a, try a.dupe(Point, &rect(lo[0], lo[1], hi[0] - lo[0], hi[1] - lo[1])));
        try self.partition(r);
        var n: usize = 0;
        for (self.pieces.items) |cell| if (inside(r, centre(cell))) {
            self.pieces.items[n] = cell;
            n += 1;
        };
        self.pieces.items.len = n;
        return self;
    }
    pub fn partition(self: *Cells, r: Ring) !void {
        for (r, 0..) |p, i| try self.split(p, sub(r[(i + 1) % r.len], p));
    }
    pub fn split(self: *Cells, p: Point, v: Point) !void {
        const tol = len(v) * 1e-10;
        for (0..self.pieces.items.len) |i| {
            const cell = self.pieces.items[i];
            var low = false;
            var high = false;
            for (cell) |q| {
                const d = cross(v, sub(q, p));
                low = low or d < -tol;
                high = high or d > tol;
            }
            if (!low or !high) continue;
            var left: std.ArrayList(Point) = .empty;
            var right: std.ArrayList(Point) = .empty;
            for (cell, 0..) |q, j| {
                const t = cell[(j + 1) % cell.len];
                const d = cross(v, sub(q, p));
                const e = cross(v, sub(t, p));
                if (d >= -tol) try left.append(self.a, q);
                if (d <= tol) try right.append(self.a, q);
                if ((d > tol and e < -tol) or (e > tol and d < -tol)) {
                    const at = along(q, sub(t, q), d / (d - e));
                    try left.append(self.a, at);
                    try right.append(self.a, at);
                }
            }
            self.pieces.items[i] = left.items;
            try self.pieces.append(self.a, right.items);
        }
    }
};
pub fn centre(r: Ring) Point {
    var sum: Point = .{ 0, 0 };
    for (r) |p| sum = along(sum, p, 1 / @as(f64, @floatFromInt(r.len)));
    return sum;
}
pub fn disjoint(r: Ring, other: Ring) bool {
    inline for (0..2) |k| {
        var low = r[0][k];
        var high = r[0][k];
        for (r) |p| {
            low = @min(low, p[k]);
            high = @max(high, p[k]);
        }
        var lo = other[0][k];
        var hi = other[0][k];
        for (other) |p| {
            lo = @min(lo, p[k]);
            hi = @max(hi, p[k]);
        }
        if (hi <= low + eps or high <= lo + eps) return true;
    }
    return false;
}
pub fn overlaps(a: Alloc, r: Ring, other: Ring) !bool {
    if (disjoint(r, other) or @abs(area(other)) <= eps * eps) return false;
    for (other) |p| if (inside(r, p) and edgeDistance(r, p) > eps) return true;
    for (r) |p| if (inside(other, p) and edgeDistance(other, p) > eps) return true;
    var cells = try Cells.init(a, r);
    try cells.partition(other);
    for (cells.pieces.items) |cell| if (inside(other, centre(cell)) and area(cell) > eps * eps) return true;
    return false;
}
test "unequal mitres and a tee meet on both faces" {
    const a = try Wall.init(.{ 0, 0 }, .{ 4, 0 }, 0.2, -0.1);
    const b = try Wall.init(.{ 4, 0 }, .{ 4, 3 }, 0.4, -0.2);
    const c = contact(a, b).connection;
    try std.testing.expectApproxEqAbs(4.2, c.first.at(-0.1), eps);
    try std.testing.expectApproxEqAbs(-0.1, c.second.at(-0.2), eps);
    const t = contact(a, try Wall.init(.{ 1, 2 }, .{ 1, 0 }, 0.2, -0.1)).connection;
    try std.testing.expectApproxEqAbs(1.9, t.second.at(0), eps);
}
test "concave footprint and boundary contact" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const r = &[_]Point{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } };
    try validate(r);
    try std.testing.expect(!try overlaps(arena.allocator(), r, &rect(1, 1, 2, 2)));
    try std.testing.expect(try overlaps(arena.allocator(), r, &rect(0.5, 1, 2, 2)));
}
