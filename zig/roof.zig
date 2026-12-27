//! Interpret the roof value in the frame of the wall's points. The exported
//! clipping planes and the checks below use identical projected boundaries.
const std = @import("std");
const val = @import("value.zig");
const Value = val.Value;
const field = val.field;
const is = @import("coordinates.zig").is;
const f = @import("frames.zig");
const Frame = f.Frame;
const arg = f.arg;
const g = @import("geometry.zig");
const plan = @import("plan.zig");
const Point = plan.Point;
const Ring = plan.Ring;
const Text = []const u8;
const eps = plan.eps;
pub const Plane = struct {
    ring: Ring,
    normal: f.V,
    origin: f.V,
    base: bool,
    pub fn z(p: Plane, at: Point) f64 {
        return p.origin[2] - ((at[0] - p.origin[0]) * p.normal[0] + (at[1] - p.origin[1]) * p.normal[1]) / p.normal[2];
    }
};
pub const Limit = struct {
    level: ?f64 = null,
    panels: std.ArrayList(Plane) = .empty,
    pub fn read(l: *Limit, d: *g.Diagnostic, path: g.Path, v: Value, pose: Frame, base: bool, key: Text) anyerror!void {
        const a = d.a;
        if (is(v, "assemble") or v == .map) {
            for (if (v == .map) v.map else v.record.fields) |entry| try l.read(d, path, entry.value, pose, base, try std.fmt.allocPrint(a, "{s}/{s}", .{ key, entry.name }));
        } else if (is(v, "place") or is(v, "move")) {
            var local = try f.placement(v);
            if (field(v, "on")) |on| {
                if (on != .level) return error.ExpectedNamedLevel;
                local.origin[2] += on.level.elevation;
            }
            try l.read(d, path, try arg(v, "0"), pose.compose(local), base, key);
        } else if (is(v, "aggregate") or is(v, "cut") or is(v, "join")) try l.read(d, path, try arg(v, "0"), pose, base, key) else if (is(v, "properties")) try l.read(d, path, try arg(v, "material"), pose, base, key) else if (is(v, "part") and val.eq(try g.symbol(v, "kind"), "slab")) {
            const body = try arg(v, "body");
            const list: []const Value = if (body == .list) body.list else &.{body};
            for (list) |item| {
                const s = try g.Solid.parse(d, path, item);
                if (!s.panel) {
                    var raw = item;
                    while (is(raw, "place") or is(raw, "move")) raw = try arg(raw, "0");
                    return d.fail(raw, path, "{s} is a {s}. Only panels can trim a wall.", .{ key, raw.record.name });
                }
                var frame = pose.compose(s.pose);
                if (frame.z[2] <= 1e-10) return d.fail(item, path, "{s} must face upwards to trim a wall", .{key});
                if (base) frame.origin = frame.pointAt(f.mul(s.direction, s.depth));
                const ring = try a.alloc(Point, s.section.outer.len);
                for (ring, s.section.outer) |*p, q| p.* = frame.pointAt(.{ q[0], q[1], 0 })[0..2].*;
                try l.panels.append(a, .{ .ring = ring, .origin = frame.origin, .normal = frame.z, .base = base });
            }
        }
    }
    // Ignore complete lower storeys in a roof value. A plane which crosses
    // the base still participates, so the crossing is diagnosed below.
    pub fn select(l: *Limit, a: std.mem.Allocator, ring: Ring, base: ?f64) !void {
        if (l.panels.items.len == 0) return;
        var relevant: std.ArrayList(Plane) = .empty;
        for (l.panels.items) |p| {
            if (plan.disjoint(ring, p.ring)) continue;
            if (base) |floor| {
                for (p.ring) |q| {
                    if (p.z(q) >= floor - eps) break;
                } else continue;
            }
            try relevant.append(a, p);
        }
        if (relevant.items.len > 0) l.panels = relevant;
    }
    fn height(l: Limit, centre: Point, p: Point) ?f64 {
        if (l.level) |z| return z;
        var best: ?f64 = null;
        for (l.panels.items) |panel| if (plan.inside(panel.ring, centre)) {
            const z = panel.z(p);
            if (best == null or (if (panel.base) z > best.? else z < best.?)) best = z;
        };
        return best;
    }
    fn distance(l: Limit, p: Point) f64 {
        var gap = std.math.inf(f64);
        for (l.panels.items) |panel| gap = @min(gap, plan.edgeDistance(panel.ring, p));
        return gap;
    }
};
pub const Range = struct {
    bottom: f64 = std.math.inf(f64),
    top: f64 = -std.math.inf(f64),
    low: f64 = std.math.inf(f64),
    at: Point = .{ 0, 0 },
};
pub fn bounds(d: *g.Diagnostic, v: Value, path: g.Path, ring: Ring, from: Limit, to: Limit) !Range {
    var cells = try plan.Cells.init(d.a, ring);
    for ([_]Limit{ from, to }) |limit| {
        if (limit.level == null and limit.panels.items.len == 0) return d.fail(v, path, "the roof needs at least one slab with a panel body", .{});
        for (limit.panels.items, 0..) |p, i| {
            try cells.partition(p.ring);
            // With overlapping faces the controlling plane can switch
            // inside a cell. Split along the line where the heights agree.
            for (limit.panels.items[0..i]) |q| {
                if (plan.disjoint(p.ring, q.ring)) continue;
                const gradient = Point{ q.normal[0] / q.normal[2] - p.normal[0] / p.normal[2], q.normal[1] / q.normal[2] - p.normal[1] / p.normal[2] };
                if (plan.len(gradient) < 1e-10) continue;
                const offset = q.z(.{ 0, 0 }) - p.z(.{ 0, 0 });
                const anchor = plan.along(.{ 0, 0 }, gradient, offset / plan.dot(gradient, gradient));
                try cells.split(anchor, .{ -gradient[1], gradient[0] });
            }
        }
    }
    var gap: f64 = 0;
    var below: f64 = 0;
    var station: f64 = 0;
    var result = Range{};
    for (cells.pieces.items) |cell| {
        const mid = plan.centre(cell);
        for (cell) |p| {
            const z0 = from.height(mid, p) orelse {
                gap = @max(gap, from.distance(p), from.distance(mid));
                continue;
            };
            const z1 = to.height(mid, p) orelse {
                gap = @max(gap, to.distance(p), to.distance(mid));
                continue;
            };
            if (z0 - z1 > below) {
                below = z0 - z1;
                station = p[0];
            }
            result.bottom = @min(result.bottom, z0);
            result.top = @max(result.top, z1);
            if (z1 < result.low) {
                result.low = z1;
                result.at = p;
            }
        }
    }
    if (gap > eps) return d.fail(v, path, "the roof stops {d} mm short of the {s}'s outer face", .{ g.mm(gap), if (is(v, "space")) "space" else "wall" });
    if (below > eps) return d.fail(v, path, "the wall top is {d} mm below its base, {d} m along the wall", .{ g.mm(below), g.metres(station) });
    if (!(result.top - result.bottom > eps)) return d.fail(v, path, "the top must rise above the base", .{});
    return result;
}
