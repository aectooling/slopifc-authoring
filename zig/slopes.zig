//! The planes that rise from the edges of an outline, each cut where it meets
//! the others. A level line is drawn round the roof and raised. Every edge of
//! it moves in as fast as its slope is flat, a gable stays where it is, and
//! what an edge passes over is its face. The line changes its corners only
//! where an edge has no length left or a corner reaches an edge.
const std = @import("std");
const plan = @import("plan.zig");
const Alloc = std.mem.Allocator;
const Point = plan.Point;
const Ring = plan.Ring;
const tol = 1e-6;
const inf = std.math.inf(f64);

/// `run` is the way in for one metre up, 0 for a gable. `out` is the overhang.
pub const Edge = struct { run: f64, out: f64 };
pub const Face = struct { edge: usize, points: []const [3]f64 };
/// An edge of the level line and the corner it starts from.
const Side = struct { edge: usize, p: Point };
const Line = []const Side;

const Roof = struct {
    a: Alloc,
    ring: Ring,
    edges: []const Edge,
    dirs: []Point,
    /// The height at which each slope begins, below the outline by its overhang.
    starts: []f64,
    /// The first of the edges that lie in one plane and have met.
    face: []usize,

    fn normal(m: Roof, e: usize) Point {
        return .{ -m.dirs[e][1], m.dirs[e][0] };
    }
    fn speed(m: Roof, e: usize, z: f64) f64 {
        return if (z >= m.starts[e] - 1e-9) m.edges[e].run else 0;
    }
    fn height(m: Roof, e: usize, p: Point) f64 {
        return plan.dot(plan.sub(p, m.ring[e]), m.normal(e)) / m.edges[e].run;
    }
    fn root(m: Roof, e: usize) usize {
        var i = e;
        while (m.face[i] != i) i = m.face[i];
        return i;
    }
    /// How the corner between edges e and f moves when they move in by s and t.
    fn corner(m: Roof, e: usize, f: usize, s: f64, t: f64) !Point {
        const n = m.normal(e);
        const o = m.normal(f);
        if (m.parallel(e, f)) return if (@abs(s - t) < 1e-9) .{ n[0] * s, n[1] * s } else error.InLine;
        const c = plan.cross(n, o);
        if (@abs(c) < 1e-9) return error.TooFine;
        return .{ (s * o[1] - t * n[1]) / c, (t * n[0] - s * o[0]) / c };
    }
    fn parallel(m: Roof, e: usize, f: usize) bool {
        return @abs(plan.cross(m.dirs[e], m.dirs[f])) < 1e-7 and plan.dot(m.dirs[e], m.dirs[f]) > 0;
    }

    /// Add a corner wherever the line touches itself, and part it there.
    fn part(m: Roof, moved: Line, out: *std.ArrayList(Line)) !void {
        var all: std.ArrayList(Side) = .empty;
        for (moved, 0..) |s, i| {
            const q = moved[(i + 1) % moved.len].p;
            try all.append(m.a, s);
            const from = all.items.len;
            for (moved) |v| if (on(v.p, s.p, q)) try all.append(m.a, .{ .edge = s.edge, .p = v.p });
            std.mem.sort(Side, all.items[from..], s.p, struct {
                fn less(p: Point, x: Side, y: Side) bool {
                    return plan.len(plan.sub(x.p, p)) < plan.len(plan.sub(y.p, p));
                }
            }.less);
        }
        var walk: std.ArrayList(Side) = .empty;
        for (all.items) |s| {
            for (walk.items, 0..) |w, k| if (plan.len(plan.sub(w.p, s.p)) <= tol) {
                try m.keep(walk.items[k..], out);
                walk.items.len = k;
                break;
            };
            try walk.append(m.a, s);
        }
        try m.keep(walk.items, out);
    }
    fn keep(m: Roof, loop: Line, out: *std.ArrayList(Line)) !void {
        if (loop.len < 3) return;
        var ring: std.ArrayList(Point) = .empty;
        var around: f64 = 0;
        for (loop, 0..) |s, i| {
            try ring.append(m.a, s.p);
            around += plan.len(plan.sub(s.p, loop[(i + 1) % loop.len].p));
        }
        if (plan.area(ring.items) <= tol * around) return;
        var line: std.ArrayList(Side) = .empty;
        try line.appendSlice(m.a, loop);
        // Two edges have come into one line. The flatter slope goes on across
        // both. Two slopes alike are one plane, so they become one face.
        var i: usize = 0;
        while (line.items.len >= 3 and i < line.items.len) {
            const j = (i + 1) % line.items.len;
            const e = line.items[i].edge;
            const f = line.items[j].edge;
            if (!m.parallel(e, f)) {
                i += 1;
                continue;
            }
            if (e != f and m.edges[e].run > 0 and @abs(m.edges[e].run - m.edges[f].run) < 1e-9) {
                const x = m.root(e);
                const y = m.root(f);
                m.face[@max(x, y)] = @min(x, y);
            }
            if (m.edges[f].run > m.edges[e].run) line.items[i].edge = f;
            _ = line.orderedRemove(j);
            i = 0;
        }
        if (line.items.len >= 3) try out.append(m.a, line.items);
    }
};
/// Whether p lies on the segment from a to b, clear of both ends.
fn on(p: Point, a: Point, b: Point) bool {
    const v = plan.sub(b, a);
    const l = plan.len(v);
    if (plan.len(plan.sub(p, a)) <= tol or plan.len(plan.sub(p, b)) <= tol) return false;
    const s = plan.dot(plan.sub(p, a), v) / l;
    return s > 0 and s < l and @abs(plan.cross(plan.sub(p, a), v)) / l <= tol;
}

pub fn faces(a: Alloc, r: Ring, edges: []const Edge) ![]const Face {
    const n = r.len;
    const m = Roof{ .a = a, .ring = r, .edges = edges, .dirs = try a.alloc(Point, n), .starts = try a.alloc(f64, n), .face = try a.alloc(usize, n) };
    var z = inf;
    for (r, edges, 0..) |p, e, i| {
        const v = plan.sub(r[(i + 1) % n], p);
        m.dirs[i] = .{ v[0] / plan.len(v), v[1] / plan.len(v) };
        m.starts[i] = if (e.run > 0) -e.out / e.run else inf;
        m.face[i] = i;
        z = @min(z, m.starts[i]);
    }
    if (z == inf) return error.NoSlope;
    const eaves = try a.alloc(Side, n);
    const outer = try a.alloc(Point, n);
    for (eaves, outer, r, 0..) |*s, *q, p, i| {
        const before = (i + n - 1) % n;
        if (m.parallel(before, i) and @abs(edges[before].run - edges[i].run) > 1e-9) return error.InLine;
        q.* = plan.along(p, try m.corner(before, i, edges[before].out, edges[i].out), -1);
        s.* = .{ .edge = i, .p = q.* };
    }
    for (m.dirs, outer, 0..) |d, p, i| if (plan.dot(d, plan.sub(outer[(i + 1) % n], p)) <= 0) return error.Overhang;
    plan.validate(outer) catch return error.Overhang;

    const swept = try a.alloc(std.ArrayList(Ring), n);
    @memset(swept, .empty);
    var lines: std.ArrayList(Line) = .empty;
    try m.keep(eaves, &lines);
    var steps: usize = 0;
    while (lines.items.len > 0) : (steps += 1) {
        if (steps > 20 * n + 100) return error.TooFine;
        // The next height at which something changes.
        var rise = inf;
        for (m.starts) |s| if (s > z + 1e-9) {
            rise = @min(rise, s - z);
        };
        const ways = try a.alloc([]Point, lines.items.len);
        for (lines.items, ways) |line, *way| {
            way.* = try a.alloc(Point, line.len);
            for (way.*, line, 0..) |*v, s, i| {
                const e = line[(i + line.len - 1) % line.len].edge;
                v.* = try m.corner(e, s.edge, m.speed(e, z), m.speed(s.edge, z));
            }
            for (line, way.*, 0..) |s, v, i| {
                const j = (i + 1) % line.len;
                const d = m.dirs[s.edge];
                const length = plan.dot(d, plan.sub(line[j].p, s.p));
                const change = plan.dot(d, plan.sub(way.*[j], v));
                if (change < -1e-12) rise = @min(rise, @max(0, -length / change));
                for (line, way.*, 0..) |c, w, k| {
                    if (k == i or k == j) continue;
                    const away = plan.dot(plan.sub(c.p, s.p), m.normal(s.edge));
                    const closing = plan.dot(plan.sub(w, v), m.normal(s.edge));
                    if (away < -tol or closing > -1e-12) continue;
                    const t = @max(0, -away / closing);
                    if (t >= rise) continue;
                    const along = plan.dot(d, plan.sub(plan.along(c.p, w, t), plan.along(s.p, v, t)));
                    if (along >= -tol and along <= length + change * t + tol) rise = t;
                }
            }
        }
        if (rise == inf) return error.Open;
        var next: std.ArrayList(Line) = .empty;
        for (lines.items, ways) |line, way| {
            const moved = try a.alloc(Side, line.len);
            for (moved, line, way) |*q, s, v| q.* = .{ .edge = s.edge, .p = plan.along(s.p, v, rise) };
            for (line, 0..) |s, i| {
                if (m.speed(s.edge, z) == 0) continue;
                const j = (i + 1) % line.len;
                var cell: std.ArrayList(Point) = .empty;
                for ([_]Point{ s.p, line[j].p, moved[j].p, moved[i].p }) |p| {
                    for (cell.items) |q| {
                        if (plan.len(plan.sub(p, q)) <= tol) break;
                    } else try cell.append(a, p);
                }
                if (cell.items.len > 2) try swept[s.edge].append(a, cell.items);
            }
            try m.part(moved, &next);
        }
        lines = next;
        z += rise;
    }

    for (swept, 0..) |s, i| if (m.root(i) != i) try swept[m.root(i)].appendSlice(a, s.items);
    var out: std.ArrayList(Face) = .empty;
    for (swept, 0..) |cells, e| {
        if (m.root(e) != e or cells.items.len == 0) continue;
        // Pieces above each other share their corners before they are united.
        const full = try a.alloc(Ring, cells.items.len);
        for (full, cells.items) |*ring, cell| {
            var points: std.ArrayList(Point) = .empty;
            for (cell, 0..) |p, i| {
                const q = cell[(i + 1) % cell.len];
                try points.append(a, p);
                const from = points.items.len;
                for (cells.items) |other| for (other) |v| if (on(v, p, q)) try points.append(a, v);
                std.mem.sort(Point, points.items[from..], p, struct {
                    fn less(o: Point, x: Point, y: Point) bool {
                        return plan.len(plan.sub(x, o)) < plan.len(plan.sub(y, o));
                    }
                }.less);
            }
            ring.* = points.items;
        }
        for (try @import("clip.zig").unite(a, full, tol)) |piece| {
            // Begin at the foot of the slope, so equal faces are written alike.
            const count = piece.outer.len;
            var foot: usize = 0;
            for (piece.outer, 0..) |p, i| {
                const d = m.height(e, p) - m.height(e, piece.outer[foot]);
                if (d < -tol or (d < tol and plan.dot(m.dirs[e], plan.sub(p, piece.outer[foot])) < 0)) foot = i;
            }
            const points = try a.alloc([3]f64, count);
            for (points, 0..) |*q, i| {
                const p = piece.outer[(foot + i) % count];
                q.* = .{ p[0], p[1], m.height(e, p) };
            }
            try out.append(a, .{ .edge = e, .points = points });
        }
    }
    return out.items;
}

test "faces cover any outline once and meet at one height" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var random = std.Random.DefaultPrng.init(7);
    const rand = random.random();
    for (0..300) |round| {
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        // A star of corners, one on whole metres, or a skyline of wings.
        var corners: std.ArrayList(Point) = .empty;
        const count = 3 + rand.uintLessThan(usize, 12);
        if (round % 4 == 0) {
            const wings = 2 + count / 2;
            try corners.appendSlice(a, &.{ .{ 0, 0 }, .{ @floatFromInt(2 * wings), 0 } });
            var last: usize = 0;
            for (0..wings) |i| {
                var deep = 2 + rand.uintLessThan(usize, 7);
                if (deep == last) deep += 1;
                last = deep;
                const x: f64 = @floatFromInt(2 * (wings - i));
                try corners.appendSlice(a, &.{ .{ x, @floatFromInt(deep) }, .{ x - 2, @floatFromInt(deep) } });
            }
        } else for (0..count) |i| {
            const t = (@as(f64, @floatFromInt(i)) + 0.8 * rand.float(f64)) * 2 * std.math.pi / @as(f64, @floatFromInt(count));
            const d = 2 + 10 * rand.float(f64);
            const p = Point{ d * @cos(t), d * @sin(t) };
            try corners.append(a, if (round % 4 == 1) .{ @round(p[0]), @round(p[1]) } else p);
        }
        const ring = corners.items;
        const n = ring.len;
        plan.validate(ring) catch continue;
        const mixed = round % 3;
        // Eaves at different heights leave a step where they meet in an inner corner.
        const out: f64 = if (mixed == 1) 0 else 0.2;
        const edges = try a.alloc(Edge, n);
        for (edges) |*e| e.* = .{ .run = if (mixed == 0) 1 else 0.5 + 2 * rand.float(f64), .out = out };
        if (mixed == 2) for (edges[1..]) |*e| if (rand.float(f64) < 0.3) {
            e.run = 0;
        };
        const result = faces(a, ring, edges) catch |err| switch (err) {
            error.Overhang, error.InLine => continue,
            // Gables that lean apart leave a part open. Slopes never do.
            error.Open => if (mixed == 2) continue else return err,
            else => {
                std.debug.print("round {d}: {any}\n", .{ round, ring });
                return err;
            },
        };
        const eaves = try a.alloc(Point, n);
        const flat = try a.alloc(Ring, result.len);
        var sum: f64 = 0;
        for (result, flat) |f, *q| {
            const points = try a.alloc(Point, f.points.len);
            for (points, f.points) |*p, x| p.* = x[0..2].*;
            q.* = points;
            sum += plan.area(points);
        }
        for (eaves, ring, 0..) |*q, p, i| {
            const u = plan.sub(p, ring[(i + n - 1) % n]);
            const v = plan.sub(ring[(i + 1) % n], p);
            const o = Point{ u[1] / plan.len(u) + v[1] / plan.len(v), -u[0] / plan.len(u) - v[0] / plan.len(v) };
            q.* = plan.along(p, o, out / (1 + plan.dot(u, v) / plan.len(u) / plan.len(v)));
        }
        errdefer std.debug.print("round {d}: {any} {any}\n", .{ round, ring, edges });
        try std.testing.expectApproxEqAbs(plan.area(eaves), sum, 1e-3);
        if (mixed == 2) continue;
        for (result, flat) |f, r| for (r, 0..) |p, i| {
            const v = plan.sub(r[(i + 1) % r.len], p);
            if (plan.len(v) < 0.01) continue;
            const mid = plan.along(p, v, 0.5);
            const beyond = plan.along(mid, .{ v[1], -v[0] }, 1e-4 / plan.len(v));
            for (result, flat) |g, s| if (plan.inside(s, beyond)) {
                const at = struct {
                    fn at(e: Edge, w: Point, x: Point, y: Point) f64 {
                        const d = plan.sub(x, w);
                        return plan.cross(d, plan.sub(y, w)) / plan.len(d) / e.run;
                    }
                }.at;
                try std.testing.expectApproxEqAbs(at(edges[f.edge], ring[f.edge], ring[(f.edge + 1) % n], mid), at(edges[g.edge], ring[g.edge], ring[(g.edge + 1) % n], mid), 1e-3);
            };
        };
    }
}
