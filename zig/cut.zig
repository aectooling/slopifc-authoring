//! The vertical cutter lives in the frame of the call. Project faces only for
//! deciding which products it intersects and how far it has to reach. The IFC
//! operands stay analytical, including arcs and swept disks.
const std = @import("std");
const g = @import("geometry.zig");
const f = @import("frames.zig");
const plan = @import("plan.zig");
const Point = plan.Point;
const Ring = plan.Ring;
const Frame = f.Frame;
const eps = plan.eps;

pub const Projection = struct {
    a: std.mem.Allocator,
    ring: Ring,
    hit: bool = false,
    lo: f64 = std.math.inf(f64),
    hi: f64 = -std.math.inf(f64),

    fn vertex(r: *Projection, p: f.V) Point {
        r.lo = @min(r.lo, p[2]);
        r.hi = @max(r.hi, p[2]);
        return p[0..2].*;
    }
    fn sides(r: *Projection, lower: Ring, upper: Ring) !void {
        if (r.hit) return;
        for (lower, upper, 0..) |a, b, i| {
            const j = (i + 1) % lower.len;
            const side = [_]Point{ a, lower[j], upper[j], b };
            if (@abs(plan.area(&side)) > eps * eps and try plan.overlaps(r.a, r.ring, &side)) {
                r.hit = true;
                return;
            }
        }
    }
    pub fn prism(r: *Projection, pose: Frame, outline: Ring, offset: f.V) !void {
        const lower = try r.a.alloc(Point, outline.len);
        const upper = try r.a.alloc(Point, outline.len);
        for (outline, lower, upper) |q, *a, *b| {
            const base = pose.pointAt(.{ q[0], q[1], 0 });
            a.* = r.vertex(base);
            b.* = r.vertex(f.add(base, pose.apply(offset)));
        }
        if (!r.hit) r.hit = try plan.overlaps(r.a, r.ring, lower) or try plan.overlaps(r.a, r.ring, upper);
        try r.sides(lower, upper);
    }
    fn segments(radius: f64, angle: f64) !usize {
        // Sagitta <= half the modelling tolerance.
        const n = @ceil(angle * @sqrt(radius / eps));
        if (n > 1_000_000) return error.CurveLimit;
        return @max(8, @as(usize, @intFromFloat(n)));
    }
    fn section(r: *Projection, s: g.Section) !Ring {
        if (s.kind == .profile) return s.outer;
        if (!s.round()) return r.a.dupe(Point, &plan.rect(s.at[0] - s.width / 2, s.at[1] - s.depth / 2, s.width, s.depth));
        const radius = s.width / 2;
        const pts = try r.a.alloc(Point, try segments(radius, 2 * std.math.pi));
        for (pts, 0..) |*p, i| {
            const theta = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(pts.len));
            p.* = .{ s.at[0] + radius * @cos(theta), s.at[1] + radius * @sin(theta) };
        }
        return pts;
    }
    fn insideVoid(r: *Projection, pose: Frame, s: g.Section) !bool {
        if (s.wall == 0 and s.holes.len == 0) return false;
        const local = try r.a.alloc(Point, r.ring.len);
        for (local, r.ring) |*q, p| q.* = pose.inverse().pointAt(.{ p[0], p[1], pose.origin[2] })[0..2].*;
        if (s.wall > 0 and reach(local, s.at) <= s.width / 2 - s.wall + eps) return true;
        for (s.holes) |hole| switch (hole) {
            .circle => |c| if (reach(local, c.at) <= c.radius + eps) return true,
            .ring => |ring| if (plan.inside(ring, local[0]) and !plan.touch(ring, local)) return true,
        };
        return false;
    }
    fn reach(ring: Ring, centre: Point) f64 {
        var radius: f64 = 0;
        for (ring) |p| radius = @max(radius, plan.len(plan.sub(p, centre)));
        return radius;
    }
    /// Cuts taken out of a solid are ignored: a ring over one still counts as a hit.
    pub fn body(r: *Projection, pose: Frame, s: g.Solid) !void {
        const shape = s.section;
        if (s.mesh) |m| {
            for (m.faces) |face| {
                const side = try r.a.alloc(Point, face[0].len);
                for (face[0], side) |id, *p| p.* = r.vertex(pose.pointAt(m.points[id]));
                if (!r.hit) r.hit = try plan.overlaps(r.a, r.ring, side);
            }
            return;
        }
        if (s.radius == 0 and s.line.len == 0 and s.turn == 0) {
            if (@abs(pose.z[2]) > 1 - 1e-12 and try r.insideVoid(pose, shape)) return;
            if (shape.round() and @abs(pose.z[2]) > 1 - 1e-12) {
                const c = pose.pointAt(.{ shape.at[0], shape.at[1], 0 })[0..2].*;
                if (plan.inside(r.ring, c) or plan.edgeDistance(r.ring, c) < shape.width / 2 - eps) r.hit = true;
                _ = r.vertex(pose.pointAt(.{ shape.at[0], shape.at[1], 0 }));
                _ = r.vertex(pose.pointAt(.{ shape.at[0], shape.at[1], s.depth }));
                return;
            }
            return r.prism(pose, try r.section(shape), f.mul(s.direction, s.depth));
        }
        const outline = try r.section(shape);
        var previous = try r.a.alloc(Point, outline.len);
        var next = try r.a.alloc(Point, outline.len);
        var radius = @abs(s.radius);
        for (outline) |q| radius = @max(radius, if (s.turn != 0) @abs(q[0]) else @abs(s.radius + q[1]));
        const n = if (s.turn != 0) try segments(radius, s.turn) else if (s.radius != 0) try segments(radius, s.radians) else s.line.len - 1;
        for (0..n + 1) |i| {
            if (s.turn != 0) {
                const theta = s.turn * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
                for (outline, next) |q, *p| p.* = r.vertex(pose.pointAt(.{ q[0] * @cos(theta), q[0] * @sin(theta), q[1] }));
            } else if (s.radius != 0) {
                const sign: f64 = if (s.radius > 0) 1 else -1;
                const theta = s.radians * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
                for (outline, next) |q, *p| {
                    const y = s.radius + q[1];
                    p.* = r.vertex(pose.pointAt(.{ q[0], y * @cos(theta) - s.radius, sign * y * @sin(theta) }));
                }
            } else {
                const j = if (i == 0) 0 else i - 1;
                const axis = try f.unit(f.sub(s.line[j + 1], s.line[j]));
                const normal = if (i == 0 or i == n) axis else try f.unit(f.add(axis, try f.unit(f.sub(s.line[i + 1], s.line[i]))));
                const section_pose = try Frame.basis(s.line[i], axis, if (@abs(axis[0]) < 0.9) f.X else f.Y);
                for (outline, next) |q, *p| {
                    const off = section_pose.apply(.{ q[0], q[1], 0 });
                    const shift = -f.dot(normal, off) / f.dot(axis, normal);
                    p.* = r.vertex(pose.pointAt(f.add(s.line[i], f.add(off, f.mul(axis, shift)))));
                }
            }
            if (!r.hit and (i == 0 or i == n)) r.hit = try plan.overlaps(r.a, r.ring, next);
            if (i > 0) try r.sides(previous, next);
            std.mem.swap([]Point, &next, &previous);
        }
    }
};
