//! Closed solids of flat faces: lofts, skins and the sweeps that IFC cannot
//! state exactly. Points within the modelling tolerance are one point, faces
//! without area vanish, and what remains must be closed.
const std = @import("std");
const f = @import("frames.zig");
const plan = @import("plan.zig");
const V = f.V;
const Frame = f.Frame;
const Point = plan.Point;
const eps = plan.eps;
const Alloc = std.mem.Allocator;
const List = std.ArrayList;
const Text = []const u8;

pub const Loop = []const u32;
/// The outer loop, then its voids.
pub const Face = []const Loop;
pub const Mesh = struct { points: []const V, faces: []const Face };

/// A straight segment strays at most `chord` from its curve and turns at most `turn`.
pub const chord = 0.002;
pub const turn = std.math.pi / 8.0;
pub fn segments(radius: f64, angle: f64) usize {
    const step = if (radius > chord) @min(turn, 2 * std.math.acos(1 - chord / radius)) else turn;
    return @max(1, @as(usize, @intFromFloat(@ceil(angle / step - 1e-9))));
}
pub fn circle(a: Alloc, radius: f64, at: Point) ![]Point {
    return polygon(a, radius, at, @max(8, segments(radius, 2 * std.math.pi)));
}
pub fn polygon(a: Alloc, radius: f64, at: Point, sides: usize) ![]Point {
    const pts = try a.alloc(Point, sides);
    for (pts, 0..) |*p, i| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(pts.len));
        p.* = .{ at[0] + radius * @cos(t), at[1] + radius * @sin(t) };
    }
    return pts;
}
fn mm(x: f64) f64 {
    return @round(x * 100000) / 100;
}

pub const Builder = struct {
    a: Alloc,
    name: Text,
    note: Text = "",
    points: List(V) = .empty,
    faces: List(Face) = .empty,
    cells: std.AutoHashMapUnmanaged([3]i64, List(u32)) = .empty,

    pub const Error = error{ InvalidMesh, OutOfMemory };
    pub fn fail(b: *Builder, comptime fmt: Text, args: anytype) Error {
        b.note = try std.fmt.allocPrint(b.a, "{s}: " ++ fmt, .{b.name} ++ args);
        return error.InvalidMesh;
    }
    pub fn vertex(b: *Builder, p: V) !u32 {
        const h = 4 * eps;
        var base: [3]i64 = undefined;
        for (&base, p) |*c, x| c.* = @intFromFloat(@floor(x / h));
        var n: usize = 0;
        while (n < 27) : (n += 1) {
            const key = [3]i64{ base[0] + @as(i64, @intCast(n % 3)) - 1, base[1] + @as(i64, @intCast(n / 3 % 3)) - 1, base[2] + @as(i64, @intCast(n / 9)) - 1 };
            const list = b.cells.get(key) orelse continue;
            for (list.items) |id| if (f.norm(f.sub(b.points.items[id], p)) <= eps) return id;
        }
        const id: u32 = @intCast(b.points.items.len);
        try b.points.append(b.a, p);
        const slot = try b.cells.getOrPut(b.a, base);
        if (!slot.found_existing) slot.value_ptr.* = .empty;
        try slot.value_ptr.append(b.a, id);
        return id;
    }
    fn at(b: *Builder, id: u32) V {
        return b.points.items[id];
    }
    /// Without neighbours that coincide. Null when fewer than three points remain.
    fn loop(b: *Builder, ids: []const u32, reverse: bool) !?Loop {
        var out: List(u32) = .empty;
        for (0..ids.len) |i| {
            const id = ids[if (reverse) ids.len - 1 - i else i];
            if (out.items.len == 0 or out.items[out.items.len - 1] != id) try out.append(b.a, id);
        }
        while (out.items.len > 1 and out.items[0] == out.items[out.items.len - 1]) _ = out.pop();
        return if (out.items.len < 3) null else out.items;
    }
    pub fn polygon(b: *Builder, outer: []const u32, reverse: bool, voids: []const []const u32) !void {
        var loops: List(Loop) = .empty;
        try loops.append(b.a, (try b.loop(outer, reverse)) orelse return);
        for (voids) |v| if (try b.loop(v, !reverse)) |l| try loops.append(b.a, l);
        try b.faces.append(b.a, loops.items);
    }
    /// One face where the four points share a plane, else four triangles
    /// around their mean, which lies on the twisted face between them. Two
    /// triangles would lean to one side of it by the length of the twist.
    pub fn quad(b: *Builder, q: [4]u32) !void {
        const l = (try b.loop(&q, false)) orelse return;
        if (l.len == 4) {
            const u = f.sub(b.at(l[2]), b.at(l[0]));
            const v = f.sub(b.at(l[3]), b.at(l[1]));
            const n = f.cross(u, v);
            const size = f.norm(n);
            if (size > 0 and @abs(f.dot(f.sub(b.at(l[1]), b.at(l[0])), n)) / size > eps) {
                var mean = V{ 0, 0, 0 };
                for (l) |id| mean = f.add(mean, f.mul(b.at(id), 0.25));
                const centre = try b.vertex(mean);
                for (l, 0..) |id, i| try b.polygon(&.{ id, l[(i + 1) % 4], centre }, false, &.{});
                return;
            }
        }
        try b.faces.append(b.a, try b.a.dupe(Loop, &.{l}));
    }
    /// Checks that every edge is used once each way, and returns the volume.
    /// `outward` turns the faces when the loops were listed inside out.
    pub fn finish(b: *Builder, outward: bool) Error!f64 {
        var edges: std.AutoHashMapUnmanaged(u64, i32) = .empty;
        var volume: f64 = 0;
        const o = if (b.points.items.len > 0) b.points.items[0] else V{ 0, 0, 0 };
        for (b.faces.items) |face| for (face) |l| {
            for (l, 0..) |from, i| {
                const to = l[(i + 1) % l.len];
                const key = @as(u64, @min(from, to)) << 32 | @max(from, to);
                const slot = try edges.getOrPut(b.a, key);
                if (!slot.found_existing) slot.value_ptr.* = 0;
                slot.value_ptr.* += if (from < to) 1 else -1;
                if (i > 0 and i + 1 < l.len) volume += f.dot(f.sub(b.at(l[0]), o), f.cross(f.sub(b.at(from), o), f.sub(b.at(to), o))) / 6;
            }
        };
        var it = edges.iterator();
        while (it.next()) |e| if (e.value_ptr.* != 0) {
            const p = b.at(@intCast(e.key_ptr.* >> 32));
            return b.fail("the faces do not close at ({d}, {d}, {d}) m", .{ metres(p[0]), metres(p[1]), metres(p[2]) });
        };
        if (@abs(volume) <= 1e-12 or (!outward and volume < 0)) return error.InvalidMesh;
        if (volume < 0) for (b.faces.items) |face| for (face) |l| std.mem.reverse(u32, @constCast(l));
        return @abs(volume);
    }
    /// The mesh in a frame of its own, taken from its first points that are
    /// not in one line, so that turned copies share one geometry.
    pub fn result(b: *Builder, pose: *Frame) !Mesh {
        const pts = b.points.items;
        var frame = Frame{ .origin = pts[0] };
        var x: ?V = null;
        for (pts[1..]) |p| {
            const d = f.sub(p, pts[0]);
            if (x == null) {
                if (f.norm(d) > eps) x = d;
            } else if (f.norm(f.cross(x.?, d)) > eps * f.norm(x.?)) {
                frame = Frame.basis(pts[0], f.cross(x.?, d), x.?) catch frame;
                break;
            }
        }
        pose.* = frame;
        const inverse = frame.inverse();
        for (pts) |*p| p.* = inverse.pointAt(p.*);
        return .{ .points = pts, .faces = b.faces.items };
    }

    fn ring(b: *Builder, pts: []const V) ![]u32 {
        const ids = try b.a.alloc(u32, pts.len);
        for (ids, pts) |*id, p| id.* = try b.vertex(p);
        return ids;
    }
    /// Area vector of a closed ring, twice its area long.
    fn normal(pts: []const V) V {
        var n = V{ 0, 0, 0 };
        for (pts, 0..) |p, i| n = f.add(n, f.cross(f.sub(p, pts[0]), f.sub(pts[(i + 1) % pts.len], pts[0])));
        return n;
    }
    fn end(b: *Builder, pts: []const V, ids: []const u32, index: usize, reverse: bool) !void {
        const l = (try b.loop(ids, false)) orelse return;
        const n = normal(pts);
        const along = f.sub(b.at(l[1]), b.at(l[0]));
        if (f.norm(n) <= eps * eps) {
            // An end on one line needs no face, but its points still close the sides.
            for (l[2..]) |id| if (f.norm(f.cross(along, f.sub(b.at(id), b.at(l[0])))) > eps * f.norm(along)) return b.fail("section {d} crosses itself or has no area", .{index});
        } else {
            const frame = Frame.basis(pts[0], n, f.sub(b.at(l[1]), b.at(l[0]))) catch Frame.basis(pts[0], n, f.sub(b.at(l[2]), b.at(l[0]))) catch return b.fail("section {d} crosses itself or has no area", .{index});
            const flat = try b.a.alloc(Point, l.len);
            for (pts, 1..) |p, k| {
                const q = frame.inverse().pointAt(p);
                if (@abs(q[2]) > eps) return b.fail("point {d} of section {d} is {d} mm off the plane of that end. The first and last sections are flat.", .{ k, index, mm(@abs(q[2])) });
            }
            for (l, flat) |id, *p| p.* = frame.inverse().pointAt(b.at(id))[0..2].*;
            plan.validate(flat) catch return b.fail("section {d} crosses itself or has no area", .{index});
        }
        try b.polygon(ids, reverse, &.{});
    }
    pub fn loft(b: *Builder, sections: []const []const V) Error!f64 {
        var count: usize = 1;
        var first: usize = 0;
        for (sections, 1..) |s, i| if (s.len != 1) {
            if (count == 1) {
                count = s.len;
                first = i;
            } else if (s.len != count) return b.fail("section {d} has {d} points, section {d} has {d}", .{ i, s.len, first, count });
        };
        if (sections.len < 2 or count < 3) return b.fail("supply at least two sections of at least three points", .{});
        const rings = try b.a.alloc([]u32, sections.len);
        for (rings, sections) |*r, s| {
            r.* = try b.a.alloc(u32, count);
            for (r.*, 0..) |*id, k| id.* = try b.vertex(s[if (s.len == 1) 0 else k]);
        }
        var before: ?usize = null;
        for (sections, 0..) |s, i| {
            const n = normal(s);
            if (s.len == 1 or f.norm(n) <= eps * eps) continue;
            if (before) |j| if (f.dot(n, normal(sections[j])) < 0) return b.fail("section {d} runs the other way round than section {d}, or turns more than 90° from it. List both the same way round, or add a section between", .{ i + 1, j + 1 });
            before = i;
        }
        for (rings[1..], 1..) |r, i| for (0..count) |k| {
            const j = (k + 1) % count;
            try b.quad(.{ rings[i - 1][k], rings[i - 1][j], r[j], r[k] });
        };
        const last = sections.len - 1;
        if (sections.len < 3 or !std.mem.eql(u32, rings[0], rings[last])) {
            try b.end(sections[0], rings[0], 1, true);
            try b.end(sections[last], rings[last], last + 1, false);
        }
        return b.finish(true) catch |err| if (b.note.len == 0 and err == error.InvalidMesh) b.fail("the sections enclose no volume", .{}) else err;
    }
    pub fn surface(b: *Builder, rows: []const []const V, thickness: f64) Error!f64 {
        const m = rows.len;
        if (m < 2 or rows[0].len < 2) return b.fail("supply at least two rows of at least two points", .{});
        const n = rows[0].len;
        for (rows, 1..) |r, i| if (r.len != n) return b.fail("row {d} has {d} points, row 1 has {d}", .{ i, r.len, n });
        const ids = try b.a.alloc([]u32, m);
        for (ids, rows) |*r, row| r.* = try b.ring(row);
        const face = b.points.items.len;
        const normals = try b.a.alloc(V, face);
        @memset(normals, .{ 0, 0, 0 });
        for (0..m - 1) |i| for (0..n - 1) |j| {
            const q = [4]u32{ ids[i][j], ids[i][j + 1], ids[i + 1][j + 1], ids[i + 1][j] };
            const area = f.cross(f.sub(b.at(q[2]), b.at(q[0])), f.sub(b.at(q[3]), b.at(q[1])));
            for (q, 0..) |id, k| {
                if (k > 0 and std.mem.findScalar(u32, q[0..k], id) != null) continue;
                normals[id] = f.add(normals[id], area);
            }
        };
        const outer = try b.a.alloc([]u32, m);
        for (outer, ids, 1..) |*r, row, i| {
            r.* = try b.a.alloc(u32, n);
            for (r.*, row, 1..) |*id, from, j| {
                const direction = f.unit(normals[from]) catch return b.fail("point {d} of row {d} has no face with area around it", .{ j, i });
                id.* = try b.vertex(f.add(b.at(from), f.mul(direction, thickness)));
            }
        }
        var around = n > 2;
        for (ids) |r| around = around and r[0] == r[n - 1];
        const along = m > 2 and std.mem.eql(u32, ids[0], ids[m - 1]);
        for (0..m - 1) |i| for (0..n - 1) |j| {
            const q = [4]u32{ ids[i][j], ids[i][j + 1], ids[i + 1][j + 1], ids[i + 1][j] };
            const o = [4]u32{ outer[i][j], outer[i][j + 1], outer[i + 1][j + 1], outer[i + 1][j] };
            const flat = f.cross(f.sub(b.at(q[2]), b.at(q[0])), f.sub(b.at(q[3]), b.at(q[1])));
            const grown = f.cross(f.sub(b.at(o[2]), b.at(o[0])), f.sub(b.at(o[3]), b.at(o[1])));
            if (f.norm(flat) > eps * eps and f.dot(flat, grown) <= 0) return b.fail("{d} mm is too thick at point {d} of row {d}. The skin curves tighter than that.", .{ mm(thickness), j + 1, i + 1 });
            try b.quad(.{ q[0], q[3], q[2], q[1] });
            try b.quad(o);
            if (!around and j == 0) try b.quad(.{ q[3], q[0], o[0], o[3] });
            if (!around and j == n - 2) try b.quad(.{ q[1], q[2], o[2], o[1] });
            if (!along and i == 0) try b.quad(.{ q[0], q[1], o[1], o[0] });
            if (!along and i == m - 2) try b.quad(.{ q[2], q[3], o[3], o[2] });
        };
        return b.finish(false) catch |err| if (b.note.len == 0 and err == error.InvalidMesh) b.fail("the rows enclose no volume. Check that they do not fold back", .{}) else err;
    }
    /// `mitre` is square to the plane that halves the corner and reaches 1 along either leg.
    const Corner = struct { before: ?V, after: ?V, cosine: f64, tangent: V, mitre: V };
    fn corner(b: *Builder, path: Path, i: usize) Error!Corner {
        const pts = path.points;
        const n = pts.len;
        const before: ?V = if (i > 0 or path.closed) f.unit(f.sub(pts[i], pts[(i + n - 1) % n])) catch unreachable else null;
        const after: ?V = if (i + 1 < n or path.closed) f.unit(f.sub(pts[(i + 1) % n], pts[i])) catch unreachable else null;
        const sum = f.add(before orelse after.?, after orelse before.?);
        const cosine = f.norm(sum) / 2;
        if (cosine < 0.05) return b.fail("the path turns back at point {d}", .{path.source[i]});
        const tangent = f.mul(sum, 0.5 / cosine);
        return .{ .before = before, .after = after, .cosine = cosine, .tangent = tangent, .mitre = f.mul(tangent, 1 / cosine) };
    }
    /// The leg from point i to point j is shorter than its two mitres.
    fn tight(b: *Builder, path: Path, i: usize, j: usize, needed: f64, length: f64) Error {
        return b.fail("the mitre between points {d} and {d} needs more than {d} mm, but the segment is {d} mm", .{ path.source[i], if (path.source[j] == path.source[i]) path.source[i] + 1 else path.source[j], mm(needed), mm(length) });
    }
    /// Checks a round section of this radius along an open path, and returns the path's length.
    pub fn tube(b: *Builder, path: Path, radius: f64) Error!f64 {
        var total: f64 = 0;
        var start = (try b.corner(path, 0)).mitre;
        for (path.points[1..], 1..) |p, i| {
            const next = (try b.corner(path, i)).mitre;
            const length = f.norm(f.sub(p, path.points[i - 1]));
            // Both end planes have unit projection along the segment. Their
            // difference gives the maximum loss of length per unit radius.
            const needed = radius * f.norm(f.sub(next, start));
            if (length <= needed + eps) return b.tight(path, i - 1, i, needed, length);
            total += length;
            start = next;
        }
        return total;
    }
    /// `outline` is the section's outer ring and then its holes, all counterclockwise.
    pub fn sweep(b: *Builder, outline: []const []const Point, path: Path, reference: ?V) Error!f64 {
        const pts = path.points;
        const n = pts.len;
        const rings = try b.a.alloc([][]u32, n);
        const places = try b.a.alloc([][]V, n);
        var x: V = reference orelse f.X;
        if (reference == null and path.closed) {
            x = normal(pts);
            if (f.norm(x) <= eps * eps) return b.fail("the closed path has no plane. Give x: to orient the section", .{});
        }
        for (0..n) |i| {
            const c = try b.corner(path, i);
            const tangent = c.tangent;
            const bend = f.sub(c.after orelse c.before.?, c.before orelse c.after.?);
            const across: V = if (f.norm(bend) > 1e-12) f.mul(bend, 1 / f.norm(bend)) else .{ 0, 0, 0 };
            var side = f.sub(x, f.mul(tangent, f.dot(x, tangent)));
            if (f.norm(side) < 1e-6) {
                if (reference != null or path.closed) return b.fail("the path runs along x: at point {d}. Choose another x:", .{path.source[i]});
                side = f.cross(tangent, if (@abs(tangent[0]) < 0.9) f.X else f.Y);
            }
            side = f.mul(side, 1 / f.norm(side));
            // A round section keeps the previous X, squared to the new direction.
            if (reference == null and !path.closed) x = side;
            const up = f.cross(tangent, side);
            rings[i] = try b.a.alloc([]u32, outline.len);
            places[i] = try b.a.alloc([]V, outline.len);
            for (outline, rings[i], places[i]) |shape, *r, *q| {
                q.* = try b.a.alloc(V, shape.len);
                for (shape, q.*) |p, *at_| {
                    const off = f.add(f.mul(side, p[0]), f.mul(up, p[1]));
                    at_.* = f.add(pts[i], f.add(off, f.mul(across, (1 / c.cosine - 1) * f.dot(off, across))));
                }
                r.* = try b.ring(q.*);
            }
        }
        const steps = if (path.closed) n else n - 1;
        for (0..steps) |i| {
            const j = (i + 1) % n;
            const leg = f.sub(pts[j], pts[i]);
            const length = f.norm(leg);
            for (rings[i], rings[j], places[i], places[j], 0..) |from, to, p, q, hole| for (0..from.len) |k| {
                const advance = f.dot(f.sub(q[k], p[k]), leg) / length;
                if (advance <= eps) return b.tight(path, i, j, length - advance, length);
                const l = (k + 1) % from.len;
                try b.quad(if (hole == 0) .{ from[k], from[l], to[l], to[k] } else .{ from[l], from[k], to[k], to[l] });
            };
        }
        if (!path.closed) {
            try b.polygon(rings[0][0], true, rings[0][1..]);
            try b.polygon(rings[n - 1][0], false, rings[n - 1][1..]);
        }
        return b.finish(false) catch |err| if (b.note.len == 0 and err == error.InvalidMesh) b.fail("the section encloses no volume along this path", .{}) else err;
    }
};

/// Points of a path, and for each the number of the point it was written
/// from, counted from one.
pub const Path = struct {
    points: []const V,
    source: []const usize,
    closed: bool,
};
/// A centripetal Catmull-Rom spline through the points. Each span between two
/// points takes as many segments as its length and turn need.
pub fn spline(a: Alloc, ctrl: []const V, closed: bool) !Path {
    var pts: List(V) = .empty;
    var src: List(usize) = .empty;
    const n = ctrl.len;
    for (0..if (closed) n else n - 1) |s| {
        const p1 = ctrl[s];
        const p2 = ctrl[(s + 1) % n];
        const p0 = if (s > 0 or closed) ctrl[(s + n - 1) % n] else f.sub(f.mul(p1, 2), p2);
        const p3 = if (s + 2 < n or closed) ctrl[(s + 2) % n] else f.sub(f.mul(p2, 2), p1);
        const t1 = @sqrt(f.norm(f.sub(p1, p0)));
        const t2 = t1 + @sqrt(f.norm(f.sub(p2, p1)));
        const t3 = t2 + @sqrt(f.norm(f.sub(p3, p2)));
        const span = Span{ .p = .{ p0, p1, p2, p3 }, .t = .{ 0, t1, t2, t3 } };
        var length: f64 = 0;
        var angle: f64 = 0;
        var last = p1;
        var heading: ?V = null;
        for (1..33) |i| {
            const q = span.at(@as(f64, @floatFromInt(i)) / 32);
            const d = f.sub(q, last);
            length += f.norm(d);
            const dir = f.unit(d) catch continue;
            if (heading) |h| angle += std.math.atan2(f.norm(f.cross(h, dir)), f.dot(h, dir));
            heading = dir;
            last = q;
        }
        const count = @min(512, @max(@ceil(angle / turn - 1e-9), @ceil(@sqrt(length * angle / (8 * chord)) - 1e-9), 1));
        const steps: usize = @intFromFloat(count);
        for (0..steps) |i| {
            try pts.append(a, if (i == 0) p1 else span.at(@as(f64, @floatFromInt(i)) / count));
            try src.append(a, s + 1);
        }
    }
    if (!closed) {
        try pts.append(a, ctrl[n - 1]);
        try src.append(a, n);
    }
    return .{ .points = pts.items, .source = src.items, .closed = closed };
}
const Span = struct {
    p: [4]V,
    t: [4]f64,
    fn mix(a: V, b: V, ta: f64, tb: f64, t: f64) V {
        if (tb - ta <= 0) return a;
        return f.add(f.mul(a, (tb - t) / (tb - ta)), f.mul(b, (t - ta) / (tb - ta)));
    }
    /// Barry and Goldman's pyramid, between the two middle points.
    fn at(s: Span, u: f64) V {
        const t = s.t[1] + u * (s.t[2] - s.t[1]);
        const a1 = mix(s.p[0], s.p[1], s.t[0], s.t[1], t);
        const a2 = mix(s.p[1], s.p[2], s.t[1], s.t[2], t);
        const a3 = mix(s.p[2], s.p[3], s.t[2], s.t[3], t);
        const b1 = mix(a1, a2, s.t[0], s.t[2], t);
        const b2 = mix(a2, a3, s.t[1], s.t[3], t);
        return mix(b1, b2, s.t[1], s.t[2], t);
    }
};
fn metres(x: f64) f64 {
    return @round(x * 1000) / 1000;
}

test "a circle takes sixteen sides until two millimetres ask for more" {
    try std.testing.expectEqual(16, segments(0.024, 2 * std.math.pi));
    try std.testing.expectEqual(16, segments(0.104, 2 * std.math.pi));
    try std.testing.expectEqual(36, segments(0.5, 2 * std.math.pi));
    try std.testing.expectEqual(112, segments(5, 2 * std.math.pi));
}
