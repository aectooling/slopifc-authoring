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
    var edges: [2]usize = undefined;
    return validateAt(r, &edges);
}
pub fn validateAt(r: Ring, edges: *[2]usize) !void {
    if (r.len < 3 or !(area(r) > eps * eps)) return error.InvalidProfileWinding;
    for (r, 0..) |a, i| {
        const b = r[(i + 1) % r.len];
        const c = r[(i + 2) % r.len];
        if (len(sub(b, a)) <= eps or distance(a, b, c) <= eps or distance(c, a, b) <= eps) {
            edges.* = .{ i, (i + 1) % r.len };
            return error.DegenerateProfile;
        }
        for (r[i + 1 ..], i + 1..) |p, j| {
            if (j == i + 1 or (i == 0 and j + 1 == r.len)) continue;
            if (intersect(a, b, p, r[(j + 1) % r.len])) {
                edges.* = .{ i, j };
                return error.SelfIntersectingProfile;
            }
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
    /// Two ends on one point, or one end on the line of the other wall and
    /// where it stops there.
    connection: struct { a: ?usize, b: ?usize, stop: End = .{ .station = 0 } },
};
/// Where end `at` of a stops at the nearer face of b, whose line it reaches.
fn face(a: Wall, b: Wall, at: usize) End {
    const s = cross(a.axis, b.axis);
    const c = dot(a.axis, b.axis);
    const near = if ((s < 0) == (at == 0)) b.left() else b.right;
    return .{ .station = (if (at == 0) 0 else a.length) - near / s, .slopes = .{ c / s, c / s } };
}
/// A wall seen from the end that lies in a joint.
pub const Arm = struct {
    wall: *Wall,
    end: usize,
    /// The next arm counterclockwise, and whether the arm runs through.
    next: usize = 0,
    through: bool = false,
    pub fn out(m: Arm) Point {
        const d = m.wall.axis;
        return if (m.end == 0) d else .{ -d[0], -d[1] };
    }
    fn side(m: Arm, left: bool) f64 {
        return if (m.end == 0) (if (left) m.wall.left() else m.wall.right) else if (left) -m.wall.right else -m.wall.left();
    }
    /// The cut goes from the point of the joint to `x` out along one face.
    fn slope(m: Arm, left: bool, x: f64) void {
        const y = m.side(left);
        if (@abs(y) > eps) m.wall.ends[m.end].slopes[@intFromBool(left == (m.end == 0))] = x / y;
    }
    pub fn same(m: Arm, o: Arm) bool {
        return @abs(cross(m.out(), o.out())) < 1e-10 and dot(m.out(), o.out()) > 0;
    }
    pub fn alike(m: Arm, o: Arm) bool {
        return @abs(m.side(true) - o.side(true)) <= eps and @abs(m.side(false) - o.side(false)) <= eps;
    }
};
/// Cut two or more walls that end on one point, each pointing another way.
/// Neighbours part along the line from the point to where their faces meet.
/// Two walls in one line run through if at most one other stands on each side.
pub fn meet(arms: []Arm) error{EdgeOnStep}!void {
    for (arms, 0..) |*m, i| {
        m.wall.ends[m.end] = .{ .station = if (m.end == 0) 0 else m.wall.length };
        var least = std.math.inf(f64);
        for (arms, 0..) |o, j| {
            if (i == j) continue;
            var turn = std.math.atan2(cross(m.out(), o.out()), dot(m.out(), o.out()));
            if (turn <= 0) turn += 2 * std.math.pi;
            if (turn < least) {
                least = turn;
                m.next = j;
            }
        }
    }
    var line: ?[2]usize = null;
    if (arms.len > 2) for (arms, 0..) |m, i| for (arms[i + 1 ..], i + 1..) |o, j| {
        const u = m.out();
        if (@abs(cross(u, o.out())) > 1e-10) continue;
        var sides = [_]usize{ 0, 0 };
        for (arms, 0..) |x, k| {
            if (k != i and k != j) sides[@intFromBool(cross(u, x.out()) > 0)] += 1;
        }
        if (@max(sides[0], sides[1]) > 1) continue;
        if (line) |l| if (@min(m.wall.width, o.wall.width) <= @min(arms[l[0]].wall.width, arms[l[1]].wall.width) + eps) continue;
        line = .{ i, j };
    };
    if (line) |l| {
        for (l) |k| arms[k].through = true;
        for (l) |k| {
            const right = arms[k];
            const branch = arms[right.next];
            if (branch.through) continue;
            const left = arms[branch.next];
            const h = right.side(true);
            const other = -left.side(false);
            // At the lower face, does the branch lie wholly on one wall?
            const turn = dot(right.out(), branch.out());
            const across = turn * @min(h, other);
            if (@abs(h - other) <= eps or (turn >= 0 and across >= branch.side(true))) {
                branch.wall.ends[branch.end] = face(branch.wall.*, right.wall.*, branch.end);
            } else if (turn <= 0 and across <= branch.side(false)) {
                branch.wall.ends[branch.end] = face(branch.wall.*, left.wall.*, branch.end);
            } else {
                // If an edge of the branch meets the step below its top, a mitre
                // would cut a notch or push the taller wall out past the branch.
                const top = turn * @max(h, other);
                if (top > branch.side(true) + eps or top < branch.side(false) - eps) return error.EdgeOnStep;
                // The branch straddles the step. Mitre it to both walls.
                mitre(right, branch);
                mitre(branch, left);
            }
        }
        return;
    }
    for (arms) |m| mitre(m, arms[m.next]);
}
fn mitre(m: Arm, o: Arm) void {
    const u = m.out();
    const v = o.out();
    const s = cross(u, v);
    if (@abs(s) < 1e-10) return;
    const y = m.side(true);
    const x = (dot(u, v) * y - o.side(false)) / s;
    m.slope(true, x);
    o.slope(false, x * dot(u, v) + y * s);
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
            return .{ .connection = .{ .a = i, .b = j, .stop = if (i != null and j != null) .{ .station = 0 } else if (i) |k| face(a, b, k) else face(b, a, j.?) } };
        }
    } else {
        for ([_]Point{ a.a, a.b }, 0..) |p, i| for ([_]Point{ b.a, b.b }, 0..) |q, j| {
            if (len(sub(p, q)) <= eps and (dot(a.axis, b.axis) > 0) == (i != j)) return .{ .connection = .{ .a = i, .b = j } };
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
    var a = try Wall.init(.{ 0, 0 }, .{ 4, 0 }, 0.2, -0.1);
    var b = try Wall.init(.{ 4, 0 }, .{ 4, 3 }, 0.4, -0.2);
    var arms = [_]Arm{ .{ .wall = &a, .end = 1 }, .{ .wall = &b, .end = 0 } };
    try meet(&arms);
    try std.testing.expectApproxEqAbs(4.2, a.ends[1].at(-0.1), eps);
    try std.testing.expectApproxEqAbs(-0.1, b.ends[0].at(-0.2), eps);
    const t = contact(a, try Wall.init(.{ 1, 2 }, .{ 1, 0 }, 0.2, -0.1)).connection;
    try std.testing.expectApproxEqAbs(1.9, t.stop.at(0), eps);
}
test "a branch meets the face under it at a change of thickness" {
    var a = try Wall.init(.{ 0, 0 }, .{ -2, 0 }, 0.6, -0.3);
    var b = try Wall.init(.{ 0, 0 }, .{ 2, 0 }, 0.2, -0.1);
    var c = try Wall.init(.{ 0, 0 }, .{ 2, 2 }, 0.1, -0.05);
    var arms = [_]Arm{ .{ .wall = &a, .end = 0 }, .{ .wall = &b, .end = 0 }, .{ .wall = &c, .end = 0 } };
    try meet(&arms);
    for ([_]f64{ -0.05, 0.05 }) |y| try std.testing.expectApproxEqAbs(0.1, c.ends[0].at(y) * c.axis[1] + y * c.axis[0], eps);
}

test "a branch with an edge on the step is refused, whichever way it leans" {
    for ([_]f64{ 2, -2 }) |x| for ([_][2]f64{ .{ 0.6, 0.2 }, .{ 0.2, 0.6 } }) |widths| {
        var a = try Wall.init(.{ 0, 0 }, .{ -2, 0 }, widths[0], -widths[0] / 2);
        var b = try Wall.init(.{ 0, 0 }, .{ 2, 0 }, widths[1], -widths[1] / 2);
        var c = try Wall.init(.{ 0, 0 }, .{ x, 2 }, 0.3, -0.15);
        var arms = [_]Arm{ .{ .wall = &a, .end = 0 }, .{ .wall = &b, .end = 0 }, .{ .wall = &c, .end = 0 } };
        try std.testing.expectError(error.EdgeOnStep, meet(&arms));
    };
}

test "walls that meet in a point share it without a gap or an overlap" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var random = std.Random.DefaultPrng.init(3);
    const rand = random.random();
    for (0..400) |round| {
        _ = arena.reset(.retain_capacity);
        const n = 2 + rand.uintLessThan(usize, 5);
        var walls: [6]Wall = undefined;
        var arms: [6]Arm = undefined;
        // Turn in steps of 15 or 45 degrees, so that some run in one line.
        const step: f64 = if (round % 2 == 0) 15 else 45;
        const middles = round % 3 == 0;
        var used: [24]bool = @splat(false);
        for (walls[0..n], arms[0..n]) |*w, *m| {
            var k = rand.uintLessThan(usize, 8);
            while (used[k]) k = (k + 1) % 8;
            used[k] = true;
            const t = std.math.degreesToRadians(step * @as(f64, @floatFromInt(k)));
            const p = Point{ 9 * @cos(t), 9 * @sin(t) };
            const width = 0.1 + 0.4 * rand.float(f64);
            const right = if (middles) -width / 2 else -width * ([_]f64{ 0, 0.5, 1, rand.float(f64) })[rand.uintLessThan(usize, 4)];
            const end = rand.uintLessThan(usize, 2);
            w.* = if (end == 0) try Wall.init(.{ 0, 0 }, p, width, right) else try Wall.init(p, .{ 0, 0 }, width, right);
            m.* = .{ .wall = w, .end = end };
        }
        meet(arms[0..n]) catch |err| switch (err) {
            error.EdgeOnStep => continue,
        };
        var through = false;
        for (arms[0..n]) |m| through = through or m.through;
        for (0..400) |_| {
            const p = Point{ 3 * rand.float(f64) - 1.5, 3 * rand.float(f64) - 1.5 };
            var raw: usize = 0;
            var cut: usize = 0;
            for (walls[0..n]) |w| {
                const d = sub(p, w.a);
                const x = dot(d, w.axis);
                const y = cross(w.axis, d);
                if (y < w.right + eps or y > w.left() - eps) continue;
                if (x > eps and x < w.length - eps) raw += 1;
                if (x > w.ends[0].at(y) + eps and x < w.ends[1].at(y) - eps) cut += 1;
            }
            try std.testing.expect(cut <= 1);
            // What two walls both reach belongs to one of them.
            if (raw > 1 and cut == 0 and (through or (middles and step == 45 and n < 4))) {
                for (walls[0..n]) |w| {
                    const d = sub(p, w.a);
                    const y = cross(w.axis, d);
                    const x = dot(d, w.axis);
                    if (y > w.right - 1e-4 and y < w.left() + 1e-4 and (@abs(x - w.ends[0].at(y)) < 1e-3 or @abs(x - w.ends[1].at(y)) < 1e-3)) break;
                } else return error.Gap;
            }
        }
    }
}
test "concave footprint and boundary contact" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const r = &[_]Point{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } };
    try validate(r);
    try std.testing.expect(!try overlaps(arena.allocator(), r, &rect(1, 1, 2, 2)));
    try std.testing.expect(try overlaps(arena.allocator(), r, &rect(0.5, 1, 2, 2)));
}
