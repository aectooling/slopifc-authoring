//! What of a cell or a line lies inside an outline and outside its holes.
//! The lines of all edges near a cell cut it into convex pieces that lie
//! wholly in or out. The edges two kept pieces share cancel, and the rest
//! are the outlines of the result.
const std = @import("std");
const plan = @import("plan.zig");
const Alloc = std.mem.Allocator;
const Point = plan.Point;
const Ring = plan.Ring;
const snap = 1e-7;

pub const Piece = struct { outer: Ring, holes: []const Ring };

fn within(outline: Ring, holes: []const Ring, p: Point) bool {
    if (!plan.inside(outline, p)) return false;
    for (holes) |h| if (plan.inside(h, p)) return false;
    return true;
}

pub fn segment(a: Alloc, from: Point, to: Point, outline: Ring, holes: []const Ring) ![]const [2]Point {
    const v = plan.sub(to, from);
    const length = plan.len(v);
    var stops: std.ArrayList(f64) = .empty;
    try stops.appendSlice(a, &.{ 0, 1 });
    for (0..holes.len + 1) |k| {
        const r = if (k == 0) outline else holes[k - 1];
        for (r, 0..) |p, i| {
            const w = plan.sub(r[(i + 1) % r.len], p);
            const s = plan.cross(v, w);
            if (@abs(s) <= 1e-12 * length * plan.len(w)) {
                // An edge along the line. Its ends are where the line leaves it.
                for ([_]Point{ p, plan.along(p, w, 1) }) |q| try stops.append(a, plan.dot(plan.sub(q, from), v) / (length * length));
            } else try stops.append(a, plan.cross(plan.sub(p, from), w) / s);
        }
    }
    std.mem.sort(f64, stops.items, {}, std.sort.asc(f64));
    var out: std.ArrayList([2]Point) = .empty;
    var open: ?f64 = null;
    var last: f64 = 0;
    for (stops.items) |t| {
        if (t <= last or (t - last) * length <= snap or t > 1) continue;
        const mid = plan.along(from, v, (last + t) / 2);
        var in = within(outline, holes, mid) and plan.edgeDistance(outline, mid) > plan.eps;
        for (holes) |h| in = in and plan.edgeDistance(h, mid) > plan.eps;
        if (in and open == null) open = last;
        if (!in) if (open) |start| {
            try add(a, &out, from, v, start, last);
            open = null;
        };
        last = t;
    }
    if (open) |start| try add(a, &out, from, v, start, last);
    return out.items;
}
fn add(a: Alloc, out: *std.ArrayList([2]Point), from: Point, v: Point, s: f64, t: f64) !void {
    if ((t - s) * plan.len(v) > plan.eps) try out.append(a, .{ plan.along(from, v, s), plan.along(from, v, t) });
}

const Edge = struct { from: usize, to: usize, live: bool = true };

pub fn cell(a: Alloc, shape: Ring, outline: Ring, holes: []const Ring) ![]const Piece {
    var cells = try plan.Cells.init(a, shape);
    var crossed = false;
    for (0..holes.len + 1) |k| {
        const r = if (k == 0) outline else holes[k - 1];
        for (r, 0..) |p, i| {
            const q = r[(i + 1) % r.len];
            if (plan.disjoint(shape, &.{ p, q })) continue;
            try cells.split(p, plan.sub(q, p));
            crossed = true;
        }
    }
    if (!crossed) {
        // No edge comes near, so one point decides for all of it.
        if (!within(outline, holes, plan.centre(cells.pieces.items[0]))) return &.{};
        const whole = try a.alloc(Piece, 1);
        whole[0] = .{ .outer = try first(a, shape), .holes = &.{} };
        return whole;
    }
    var kept: std.ArrayList(Ring) = .empty;
    for (cells.pieces.items) |c| if (within(outline, holes, plan.centre(c))) try kept.append(a, c);
    return unite(a, kept.items, snap);
}
/// The outlines of cells that share their edges corner to corner.
pub fn unite(a: Alloc, cells: []const Ring, tol: f64) ![]const Piece {
    var points: std.ArrayList(Point) = .empty;
    var edges: std.ArrayList(Edge) = .empty;
    for (cells) |c| {
        const ids = try a.alloc(usize, c.len);
        for (ids, c) |*id, p| id.* = for (points.items, 0..) |q, i| {
            if (plan.len(plan.sub(p, q)) <= tol) break i;
        } else blk: {
            try points.append(a, p);
            break :blk points.items.len - 1;
        };
        for (ids, 0..) |from, i| {
            const to = ids[(i + 1) % ids.len];
            if (from == to) continue;
            for (edges.items) |*e| {
                if (e.live and e.from == to and e.to == from) {
                    e.live = false;
                    break;
                }
            } else try edges.append(a, .{ .from = from, .to = to });
        }
    }
    var outer: std.ArrayList(Ring) = .empty;
    var inner: std.ArrayList(Ring) = .empty;
    for (edges.items) |*start| {
        if (!start.live) continue;
        // Walk with the inside on the left. Where the outline comes back to a
        // point it has passed, the loop between is one of its own.
        var walk: std.ArrayList(usize) = .empty;
        start.live = false;
        try walk.append(a, start.from);
        var at = start.*;
        while (true) {
            if (std.mem.findScalar(usize, walk.items, at.to)) |i| {
                const loop = try a.alloc(Point, walk.items.len - i);
                for (loop, walk.items[i..]) |*p, id| p.* = points.items[id];
                try keep(a, loop, i > 0, &outer, &inner);
                walk.items.len = i;
                if (i == 0) break;
            }
            try walk.append(a, at.to);
            const e = next(points.items, edges.items, at) orelse return error.OpenOutline;
            e.live = false;
            at = e.*;
        }
    }
    const out = try a.alloc(Piece, outer.items.len);
    for (out, outer.items) |*piece, ring| {
        var own: std.ArrayList(Ring) = .empty;
        for (inner.items) |h| if (plan.inside(ring, h[0])) try own.append(a, h);
        piece.* = .{ .outer = try first(a, ring), .holes = own.items };
    }
    std.mem.sort(Piece, out, {}, struct {
        fn less(_: void, x: Piece, y: Piece) bool {
            return before(x.outer[0], y.outer[0]);
        }
    }.less);
    return out;
}
/// The first edge met when turning clockwise from the way back, so pieces
/// that only share a corner stay apart.
fn next(points: []const Point, edges: []Edge, at: Edge) ?*Edge {
    const back = plan.sub(points[at.from], points[at.to]);
    var best: ?*Edge = null;
    var least: f64 = std.math.inf(f64);
    for (edges) |*e| {
        if (!e.live or e.from != at.to) continue;
        const d = plan.sub(points[e.to], points[e.from]);
        var turn = -std.math.atan2(plan.cross(back, d), plan.dot(back, d));
        if (turn <= 0) turn += 2 * std.math.pi;
        if (turn < least) {
            least = turn;
            best = e;
        }
    }
    return best;
}
fn keep(a: Alloc, loop: []Point, pinched: bool, outer: *std.ArrayList(Ring), inner: *std.ArrayList(Ring)) !void {
    var r: std.ArrayList(Point) = .empty;
    try r.appendSlice(a, loop);
    // Drop the points that cutting lines left on straight edges.
    var i: usize = 0;
    while (r.items.len >= 3 and i < r.items.len) {
        const n = r.items.len;
        const p = r.items[(i + n - 1) % n];
        const u = plan.sub(r.items[(i + 1) % n], p);
        const w = plan.sub(r.items[i], p);
        if (plan.len(w) <= 2 * plan.eps or @abs(plan.cross(u, w)) <= snap * plan.len(u)) {
            _ = r.orderedRemove(i);
            i -|= 1;
        } else i += 1;
    }
    var around: f64 = 0;
    for (r.items, 0..) |p, k| around += plan.len(plan.sub(p, r.items[(k + 1) % r.items.len]));
    const area = plan.area(r.items);
    if (r.items.len < 3 or @abs(area) <= plan.eps * around) return;
    if (area > 0) {
        try plan.validate(r.items);
        return outer.append(a, r.items);
    }
    std.mem.reverse(Point, r.items);
    try plan.validate(r.items);
    // A hole that touches at one corner shrinks by 0.05 mm to stand clear.
    try inner.append(a, if (pinched) try plan.offset(a, r.items, -5 * plan.eps) orelse return else r.items);
}
fn before(p: Point, q: Point) bool {
    return if (@abs(p[1] - q[1]) > plan.eps) p[1] < q[1] else p[0] < q[0] - plan.eps;
}
/// Start at the lowest corner, the left one of two, so equal pieces are written alike.
fn first(a: Alloc, r: Ring) !Ring {
    var k: usize = 0;
    for (r, 0..) |p, i| if (before(p, r[k])) {
        k = i;
    };
    return std.mem.concat(a, Point, &.{ r[k..], r[0..k] });
}
