//! Resolve the authoring values at the boundary of the residential solver.
//! No Python or JSON bridge. Placement identity comes from the containing map.
const std = @import("std");
const d = @import("design.zig");
const val = @import("value.zig");
const V = val.Value;
const Text = []const u8;
const Allocator = std.mem.Allocator;
const eq = val.eq;

const Read = struct {
    a: Allocator,
    msg: *Text,
    fn bad(r: Read, comptime fmt: Text, args: anytype) error{InvalidDesign} {
        r.msg.* = std.fmt.allocPrint(r.a, fmt, args) catch "invalid design";
        return error.InvalidDesign;
    }
    fn expect(r: Read, v: V, name: Text) !void {
        if (v != .record or !eq(v.record.name, name)) return r.bad("expected {s}", .{name});
    }
    fn get(r: Read, v: V, k: Text) !V {
        return val.field(v, k) orelse r.bad("missing {s}", .{k});
    }
    fn obj(r: Read, v: V, k: Text, name: Text) !V {
        const x = try r.get(v, k);
        try r.expect(x, name);
        return x;
    }
    fn text(r: Read, v: V, k: Text) !Text {
        const x = try r.get(v, k);
        if (x != .text or x.text.len == 0 or x.text.len > 512 or std.mem.indexOfScalar(u8, x.text, 0) != null) return r.bad("{s} expects nonempty text", .{k});
        return x.text;
    }
    fn code(r: Read, v: V, k: Text) !Text {
        const x = try r.get(v, k);
        if (x != .symbol) return r.bad("{s} expects a symbol", .{k});
        return x.symbol;
    }
    fn flag(r: Read, v: V, k: Text) !bool {
        const x = try r.get(v, k);
        if (x != .boolean) return r.bad("{s} expects a boolean", .{k});
        return x.boolean;
    }
    fn num(r: Read, v: V, k: Text, comptime tag: std.meta.Tag(V)) !f64 {
        const x = try r.get(v, k);
        if (x != tag or !std.math.isFinite(@field(x, @tagName(tag)))) return r.bad("{s} expects a finite {s}", .{ k, @tagName(tag) });
        return @field(x, @tagName(tag));
    }
    fn m(r: Read, v: V, k: Text) !f64 {
        return r.num(v, k, .length);
    }
    fn elevation(r: Read, v: V, k: Text, name: Text) !f64 {
        const x = try r.get(v, k);
        if (x != .level or !eq(x.level.name, name)) return r.bad("{s} expects level {s}", .{ k, name });
        return x.level.elevation;
    }
    fn storey(r: Read, v: V, first: f64) !bool {
        const x = try r.get(v, "storey");
        if (x == .level) {
            if (eq(x.level.name, "Ground floor") and x.level.elevation == 0) return false;
            if (eq(x.level.name, "First floor") and x.level.elevation == first) return true;
        }
        return r.bad("unknown occupied storey", .{});
    }
    fn tuple(r: Read, v: V, n: usize) ![]const V {
        if (v != .tuple or v.tuple.len != n) return r.bad("expected {d} coordinates", .{n});
        return v.tuple;
    }
    fn coords(r: Read, v: V, comptime n: usize) ![n]f64 {
        var result: [n]f64 = undefined;
        for (try r.tuple(v, n), 0..) |x, i| {
            if (x != .length or !std.math.isFinite(x.length)) return r.bad("expected length coordinates", .{});
            // Match the native solver's micrometre grid before measuring areas.
            result[i] = @round(x.length * 1e6) / 1e6;
        }
        return result;
    }
    fn xy(r: Read, v: V, k: Text) ![2]f64 {
        return r.coords(try r.get(v, k), 2);
    }
    fn list(r: Read, v: V, k: Text) ![]const V {
        const x = try r.get(v, k);
        if (x != .list or x.list.len > 256) return r.bad("{s} requires a list of at most 256 rows", .{k});
        return x.list;
    }
    fn less(_: void, a: val.Field, b: val.Field) bool {
        return std.mem.lessThan(u8, a.name, b.name);
    }
    fn keyed(r: Read, v: V, k: Text) ![]const val.Field {
        const x = try r.get(v, k);
        if (x != .map or x.map.len > 256) return r.bad("{s} expects a keyed map of at most 256 rows", .{k});
        const rows = try r.a.dupe(val.Field, x.map);
        std.mem.sort(val.Field, rows, {}, less);
        return rows;
    }
    fn floor(r: Read, v: V) !d.Floor {
        const parts = try r.list(v, "partitions");
        const walls = try r.a.alloc(d.Partition, parts.len);
        for (parts, walls) |p, *out| {
            try r.expect(p, "Partition");
            out.* = .{ .mark = try r.text(p, "mark"), .title = try r.text(p, "title"), .start = try r.xy(p, "start"), .finish = try r.xy(p, "finish") };
        }
        const pairs = try r.list(v, "joins");
        const joins = try r.a.alloc([2]Text, pairs.len);
        for (pairs, joins) |p, *out| {
            const keys = try r.tuple(p, 2);
            if (keys[0] != .text or keys[1] != .text) return r.bad("join requires two wall keys", .{});
            out.* = .{ keys[0].text, keys[1].text };
        }
        const schedule = try r.keyed(v, "openings");
        const openings = try r.a.alloc(d.Opening, schedule.len);
        for (schedule, openings) |row, *out| {
            const x = row.value;
            try r.expect(x, "Opening");
            out.* = .{ .mark = row.name, .host = try r.text(x, "host"), .kind = try r.code(x, "kind"), .centre = try r.m(x, "centre"), .sill = try r.m(x, "sill"), .hand = try r.code(x, "hand") };
        }
        return .{ .partitions = walls, .joins = joins, .openings = openings };
    }
    fn dms(r: Read, v: V, max: i32) ![3]i32 {
        var result: [3]i32 = undefined;
        var sign: i32 = 0;
        for (try r.tuple(v, 3), 0..) |x, i| {
            const limit: f64 = if (i == 0) @floatFromInt(max) else 59;
            if (x != .scalar or @trunc(x.scalar) != x.scalar or @abs(x.scalar) > limit) return r.bad("invalid geographic coordinate", .{});
            result[i] = @intFromFloat(x.scalar);
            if (result[i] != 0) {
                if (sign * result[i] < 0 or (i > 0 and @abs(result[0]) == max)) return r.bad("inconsistent geographic coordinate", .{});
                sign = result[i];
            }
        }
        return result;
    }
};

pub fn lower(a: Allocator, root: V, project: Text, msg: *Text) !d.Design {
    const r = Read{ .a = a, .msg = msg };
    try r.expect(root, "residential.detached");
    const site = try r.obj(root, "plot", "residential.plot");
    const ground = try r.obj(root, "ground", "residential.storey_plan");
    const upper = try r.obj(root, "first", "residential.storey_plan");
    const garage = try r.obj(root, "garage", "residential.garage");
    const roof = try r.obj(root, "roof", "residential.gable");
    const stair = try r.obj(root, "stair", "residential.straight_stair");
    const size = try r.xy(root, "size");
    const well = try r.tuple(try r.get(stair, "well"), 2);
    const risers = try r.num(stair, "risers", .scalar);
    if (@trunc(risers) != risers or risers < 1 or risers > 256) return r.bad("invalid riser count", .{});
    const first = try r.elevation(upper, "level", "First floor");
    if (try r.elevation(ground, "level", "Ground floor") != 0) return r.bad("ground level must be zero", .{});
    const rooms = try r.list(root, "rooms");
    const spaces = try a.alloc(d.Room, rooms.len);
    for (rooms, spaces) |x, *out| {
        try r.expect(x, "Room");
        const outline = try r.list(x, "outline");
        const points = try a.alloc([2]f64, outline.len);
        for (outline, points) |p, *pt| pt.* = try r.coords(p, 2);
        out.* = .{ .first = try r.storey(x, first), .number = try r.text(x, "number"), .title = try r.text(x, "title"), .outline = points, .heated = try r.flag(x, "heated"), .base = try r.m(x, "base") };
    }
    const objects = try r.keyed(root, "furniture");
    const furniture = try a.alloc(d.Placement, objects.len);
    for (objects, furniture) |row, *out| {
        const x = row.value;
        try r.expect(x, "Placement");
        out.* = .{ .mark = row.name, .first = try r.storey(x, first), .kind = try r.code(x, "kind"), .position = try r.xy(x, "position"), .facing = try r.code(x, "facing") };
    }
    const planting = try r.keyed(site, "trees");
    const trees = try a.alloc(d.Tree, planting.len);
    for (planting, trees) |row, *out| {
        const x = row.value;
        try r.expect(x, "Tree");
        out.* = .{ .mark = row.name, .species = try r.code(x, "species"), .position = try r.xy(x, "position"), .scale = try r.num(x, "scale", .scalar) };
    }
    var location: ?d.Location = null;
    if (val.field(site, "location")) |loc| {
        const geo = try r.tuple(loc, 3);
        if (geo[2] != .length) return r.bad("site elevation expects a length", .{});
        location = .{ .latitude = try r.dms(geo[0], 90), .longitude = try r.dms(geo[1], 180), .elevation = geo[2].length };
    }
    const street = try r.text(site, "street");
    return .{
        .project = project,
        .finishes = try @import("residential_materials.zig").Schedule.resolve(a, root, msg),
        .street = street,
        .identity = if (val.field(site, "identity") != null) try r.text(site, "identity") else street,
        .location = location,
        .frontage = try r.m(site, "frontage"),
        .plot_depth = try r.m(site, "depth"),
        .setback = try r.m(site, "setback"),
        .trees = trees,
        .name = try r.text(root, "name"),
        .width = size[0],
        .depth = size[1],
        .hall = try r.m(root, "hall"),
        .brick = try r.code(root, "brick"),
        .tile = try r.code(roof, "tile"),
        .pitch = try r.num(roof, "pitch", .angle),
        .dormer = try r.flag(roof, "dormer"),
        .chimney = try r.coords(try r.get(roof, "chimney"), 3),
        .foundation = try r.elevation(root, "foundation", "Foundations"),
        .first = first,
        .loft = try r.elevation(root, "loft", "Loft"),
        .garage_width = try r.m(garage, "width"),
        .garage_start = try r.m(garage, "start"),
        .garage_end = try r.m(garage, "finish"),
        .garage_floor = try r.m(garage, "floor"),
        .garage_pitch = try r.num(garage, "pitch", .angle),
        .going = try r.m(stair, "going"),
        .risers = @intFromFloat(risers),
        .stair_start = try r.m(stair, "start"),
        .well = .{ try r.coords(well[0], 2), try r.coords(well[1], 2) },
        .lower = try r.floor(ground),
        .upper = try r.floor(upper),
        .rooms = spaces,
        .furniture = furniture,
    };
}
