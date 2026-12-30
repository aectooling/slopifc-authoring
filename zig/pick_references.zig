//! Build selectable edges from solved construction geometry. Mesh triangles
//! change when an opening moves, so none of their indices enter the source.
const std = @import("std");
const api = @import("assembly.zig");
const f = @import("frames.zig");
const g = @import("geometry.zig");
const plan = @import("plan.zig");
const rules = @import("constraints.zig");
const sizes = @import("shape_rules.zig");
const V = f.V;
const Text = []const u8;

pub const Segment = struct { name: Text, feature: Text, a: V, b: V };
pub const Segments = std.ArrayList(Segment);

pub fn dimensions(p: *const api.Product) ?[]const Text {
    if (!sizes.resizable(p)) return null;
    return if (p.opening != null) &.{ "width", "height" } else &.{ "width", "depth", "height" };
}

const Picker = struct {
    allocator: std.mem.Allocator,
    segments: *Segments,
    name: Text,
    pose: f.Frame,

    fn line(self: Picker, feature: Text, a: V, b: V) !void {
        try self.segments.append(self.allocator, .{ .name = self.name, .feature = feature, .a = self.pose.pointAt(a), .b = self.pose.pointAt(b) });
    }
    fn point(self: Picker, feature: Text, at: V) !void {
        try self.line(feature, at, at);
    }

    fn opening(self: Picker, o: api.Opening) !void {
        const wall = o.host.host.?.wall.?;
        // The opening placement starts at the first jamb, at mid-depth.
        // The constraint points refer to the authored wall line instead.
        const baseline = -wall.middle();
        const x = o.width;
        const z = o.height;
        try self.point("centre", .{ x / 2, baseline, z / 2 });
        // A shaped opening has no guarantee of straight edges at its bounds.
        if (o.section != null) return;
        try self.point("start_sill", .{ 0, baseline, 0 });
        try self.point("end_sill", .{ x, baseline, 0 });
        try self.point("start_head", .{ 0, baseline, z });
        try self.point("end_head", .{ x, baseline, z });
        // Either side of the wall names the same feature.
        for ([_]f64{ -o.depth / 2, o.depth / 2 }) |y| {
            try self.line("start_jamb", .{ 0, y, 0 }, .{ 0, y, z });
            try self.line("end_jamb", .{ x, y, 0 }, .{ x, y, z });
            try self.line("sill", .{ 0, y, 0 }, .{ x, y, 0 });
            try self.line("head", .{ 0, y, z }, .{ x, y, z });
        }
    }

    fn wallEdges(self: Picker, h: *const api.Host, w: plan.Wall) !void {
        const z = h.height;
        if (h.from.level != null) {
            try self.point("start", .{ 0, 0, 0 });
            try self.point("end", .{ w.length, 0, 0 });
        }
        try self.line("axis", .{ 0, 0, z / 2 }, .{ w.length, 0, z / 2 });
        if (h.from.level == null or h.to.level == null) return;
        try self.point("centre", .{ w.length / 2, 0, z / 2 });
        for ([_]f64{ w.right, w.left() }, [_]Text{ "exterior", "interior" }) |y, face| {
            const a = w.ends[0].at(y);
            const b = w.ends[1].at(y);
            try self.line("base", .{ a, y, 0 }, .{ b, y, 0 });
            try self.line("top", .{ a, y, z }, .{ b, y, z });
            try self.line(face, .{ a, y, 0 }, .{ a, y, z });
            try self.line(face, .{ b, y, 0 }, .{ b, y, z });
        }
    }

    fn floor(self: Picker, h: *const api.Host) !void {
        if (h.height <= 0 or h.ring.len < 3) return;
        if (h.section.thickness == 0 and (h.from.level == null or h.to.level == null)) return;
        var box = g.Box{};
        for (h.ring, 0..) |a, i| {
            const b = h.ring[(i + 1) % h.ring.len];
            try self.line("base", .{ a[0], a[1], 0 }, .{ b[0], b[1], 0 });
            try self.line("top", .{ a[0], a[1], h.height }, .{ b[0], b[1], h.height });
            box.add(self.pose.pointAt(.{ a[0], a[1], 0 }));
            box.add(self.pose.pointAt(.{ a[0], a[1], h.height }));
        }
        try self.point("centre", self.pose.inverse().pointAt(f.mul(f.add(box.lo, box.hi), 0.5)));
    }

    fn part(self: Picker, p: *const api.Product) !void {
        var box = g.Box{};
        if (!rules.shape(p, &box) or !std.math.isFinite(box.lo[0])) return;
        var world = self;
        world.pose = .{};
        try world.point("centre", f.mul(f.add(box.lo, box.hi), 0.5));
        const def = p.definition orelse return;
        if (f.norm(f.sub(p.pose.z, f.Z)) <= 1e-10) {
            var extent = g.Box{};
            for (def.body) |solid| {
                const local = solid.box();
                extent.add(local.lo);
                extent.add(local.hi);
            }
            try self.line("axis", .{ extent.lo[0], 0, 0 }, .{ extent.hi[0], 0, 0 });
        }
        // A rotated part's bounding box corners need not lie on the part.
        // Only offer physical edges for an aligned rectangular extrusion.
        if (def.body.len != 1 or !p.pose.upright()) return;
        const s = def.body[0];
        if (s.section.kind != .rectangle or s.section.wall != 0 or s.cuts.len > 0 or s.mesh != null or s.turn != 0 or s.radius != 0 or !std.meta.eql(s.direction, f.Z)) return;
        const a = box.lo;
        const b = box.hi;
        for ([_]f64{ a[1], b[1] }, [_]Text{ "min_y", "max_y" }) |y, side| {
            try world.line("min_x", .{ a[0], y, a[2] }, .{ a[0], y, b[2] });
            try world.line("max_x", .{ b[0], y, a[2] }, .{ b[0], y, b[2] });
            try world.line(side, .{ a[0], y, a[2] }, .{ b[0], y, a[2] });
            try world.line("top", .{ a[0], y, b[2] }, .{ b[0], y, b[2] });
        }
        for ([_]f64{ a[0], b[0] }) |x| try world.line("base", .{ x, a[1], a[2] }, .{ x, b[1], a[2] });
    }
};

pub fn append(a: std.mem.Allocator, list: *Segments, p: *const api.Product, name: Text) !void {
    const target = Picker{ .allocator = a, .segments = list, .name = name, .pose = p.pose };
    if (p.opening) |opening| {
        if (opening.ring.len == 0) try target.opening(opening);
    } else if (p.host) |h| {
        if (h.wall) |w| try target.wallEdges(h, w) else try target.floor(h);
    } else try target.part(p);
}
