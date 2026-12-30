//! SDK-free project datums. Project +Y is north at a zero grid bearing.
const std = @import("std");
const val = @import("value.zig");
const V = val.Value;
const Text = []const u8;
const Alloc = std.mem.Allocator;
const eq = val.eq;
const field = val.field;
const XYZ = [3]f64;
pub const Axis = struct { tag: Text, offset: f64 };
pub const Grid = struct { name: Text, x: []const Axis, y: []const Axis, extension: f64, elevation: f64, origin: [2]f64, x_axis: [2]f64 };
pub const Mark = struct { name: Text, point: XYZ, surveyed: XYZ, residual: XYZ };
pub const Survey = struct {
    crs: Text,
    vertical_datum: ?Text,
    map_unit: Text = "m",
    anchor: XYZ,
    surveyed: XYZ,
    origin: XYZ,
    grid_bearing: f64,
    x_axis: [2]f64,
    scale: f64,
    true_north: ?f64,
    tolerance: f64,
    checks: []const Mark,
    pub fn map(s: Survey, p: XYZ) XYZ {
        const u = s.x_axis[0];
        const v = s.x_axis[1];
        return .{ s.origin[0] + s.scale * (u * p[0] - v * p[1]), s.origin[1] + s.scale * (v * p[0] + u * p[1]), s.origin[2] + s.scale * p[2] };
    }
};
pub const Data = struct {
    grids: []const Grid = &.{},
    levels: []const val.Level = &.{},
    survey: ?Survey = null,
};
pub fn is(v: V, name: Text) bool {
    return v == .record and v.record.schema == null and eq(v.record.name, name);
}
pub fn unwrap(v: V) V {
    return if (is(v, "project")) field(v, "model").? else v;
}
fn bad(msg: *Text, reason: Text) error{InvalidCoordinates} {
    msg.* = reason;
    return error.InvalidCoordinates;
}
fn text(v: V, msg: *Text) !Text {
    if (v != .text or std.mem.trim(u8, v.text, " \t\r\n").len == 0 or v.text.len > 255) return bad(msg, "Expected a nonblank name up to 255 bytes");
    return v.text;
}
fn distance(v: V, msg: *Text) !f64 {
    if (v != .length or !std.math.isFinite(v.length)) return bad(msg, "Expected a finite length, e.g. 3m");
    return v.length;
}
fn point(v: V, msg: *Text) !XYZ {
    if (v != .tuple or v.tuple.len != 3) return bad(msg, "Expected (x, y, z) with three lengths");
    return .{ try distance(v.tuple[0], msg), try distance(v.tuple[1], msg), try distance(v.tuple[2], msg) };
}
fn axes(a: Alloc, v: V, msg: *Text) ![]const Axis {
    if (v != .map or v.map.len < 2 or v.map.len > 512) return bad(msg, "Each grid direction needs 2 to 512 named axes, e.g. {A: 0m, B: 4m}");
    const result = try a.alloc(Axis, v.map.len);
    for (v.map, 0..) |f, i| {
        const x = try distance(f.value, msg);
        for (result[0..i]) |other| if (@abs(other.offset - x) < 1e-6) return bad(msg, "Grid axes in the same direction must have distinct offsets");
        result[i] = .{ .tag = try text(.{ .text = f.name }, msg), .offset = x };
    }
    std.mem.sort(Axis, result, {}, struct {
        fn lt(_: void, l: Axis, r: Axis) bool {
            return l.offset < r.offset;
        }
    }.lt);
    return result;
}
const frames = @import("frames.zig");
fn basis(v: V, msg: *Text) !frames.Frame {
    const f = if (field(v, "frame")) |raw| frames.parse(raw) catch return bad(msg, "Expected a horizontal grid frame") else frames.Frame{};
    if (@abs(f.z[0]) > 1e-10 or @abs(f.z[1]) > 1e-10 or f.z[2] < 0) return bad(msg, "Grid frame must be horizontal with +Z up");
    return f;
}
fn grid(a: Alloc, v: V, msg: *Text) !Grid {
    if (!is(v, "grid")) return bad(msg, "Expected grid(name, x: ..., y: ...)");
    const ext = if (field(v, "extension")) |e| try distance(e, msg) else 0.6;
    if (ext < 0) return bad(msg, "Grid extension cannot be negative");
    const f = try basis(v, msg);
    if (f.origin[2] != 0 and field(v, "elevation") != null) return bad(msg, "Specify elevation once, in the grid frame or the elevation field");
    const z = if (field(v, "elevation")) |e| if (e == .level) e.level.elevation else try distance(e, msg) else f.origin[2];
    return .{ .origin = .{ f.origin[0], f.origin[1] }, .x_axis = .{ f.x[0], f.x[1] }, .name = try text(field(v, "name").?, msg), .x = try axes(a, field(v, "x").?, msg), .y = try axes(a, field(v, "y").?, msg), .extension = ext, .elevation = z };
}
pub fn at(a: Alloc, v: V, args: []const V, kwargs: []const val.Field, msg: *Text) !V {
    if (kwargs.len != 0 or (args.len != 2 and args.len != 3)) return bad(msg, "Use grid.at(column, row) or grid.at(column, row, level)");
    const p = try a.alloc(V, args.len);
    inline for (.{ "x", "y" }, 0..) |key, i| {
        const tag = try text(args[i], msg);
        p[i] = field(field(v, key).?, tag) orelse return bad(msg, try std.fmt.allocPrint(a, "Unknown {s} axis '{s}'", .{ key, tag }));
    }
    const f = try basis(v, msg);
    const delta = f.apply(.{ p[0].length, p[1].length, 0 });
    p[0].length = f.origin[0] + delta[0];
    p[1].length = f.origin[1] + delta[1];
    if (args.len == 3) {
        if (args[2] != .level) return bad(msg, "The third argument to grid.at must be a level");
        p[2] = .{ .length = args[2].level.elevation };
    }
    return .{ .tuple = p };
}
fn mark(v: V, msg: *Text) !Mark {
    if (!is(v, "control_mark")) return bad(msg, "Expected control_mark(name, point, surveyed)");
    return .{ .name = try text(field(v, "name").?, msg), .point = try point(field(v, "point").?, msg), .surveyed = try point(field(v, "surveyed").?, msg), .residual = .{ 0, 0, 0 } };
}
fn angle(v: V, msg: *Text) !f64 {
    if (v != .angle or !std.math.isFinite(v.angle)) return bad(msg, "Expected an angle in degrees");
    return v.angle;
}
/// In millimetres, without a tail of zeros.
fn mm(x: f64) f64 {
    return @round(@abs(x) * 1e5) / 100;
}
fn metres(x: f64) f64 {
    return @round(x * 1000) / 1000;
}
fn strayed(a: Alloc, name: Text, d: XYZ, off: f64, tol: f64) !Text {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, try std.fmt.allocPrint(a, "Survey check: '{s}' in the model is {d} mm away from its surveyed position (", .{ name, mm(off) }));
    const ways = [3][2]Text{ .{ "east", "west" }, .{ "north", "south" }, .{ "too high", "too low" } };
    var first = true;
    for (d, ways) |n, way| if (mm(n) > 0) {
        try out.appendSlice(a, try std.fmt.allocPrint(a, "{s}{d} mm {s}", .{ if (first) "" else ", ", mm(n), way[@intFromBool(n < 0)] }));
        first = false;
    };
    try out.appendSlice(a, try std.fmt.allocPrint(a, "). Only {d} mm is allowed. Move it back, or change the surveyed position.", .{mm(tol)}));
    return out.items;
}
fn survey(a: Alloc, v: V, msg: *Text) !Survey {
    if (!is(v, "survey_map")) return bad(msg, "Expected survey_map(...)");
    const anchor = try point(field(v, "anchor").?, msg);
    const target: XYZ = .{ try distance(field(v, "easting").?, msg), try distance(field(v, "northing").?, msg), try distance(field(v, "elevation").?, msg) };
    const tol = if (field(v, "tolerance")) |x| try distance(x, msg) else 0.001;
    if (tol <= 0) return bad(msg, "Survey tolerance must be positive");
    const scale = field(v, "scale") orelse V{ .scalar = 1 };
    if (scale != .scalar or !(scale.scalar > 0) or !std.math.isFinite(scale.scalar)) return bad(msg, "Survey scale must be a positive scalar");
    const second = field(v, "second");
    const bearing = field(v, "grid_bearing");
    if ((second == null) == (bearing == null)) return bad(msg, "Specify exactly one of grid_bearing or second control mark");
    const extra = field(v, "checks") orelse V{ .list = &.{} };
    if (extra != .list or extra.list.len > 512) return bad(msg, "Survey checks must be a list of at most 512 control marks");
    const checks = try a.alloc(Mark, extra.list.len + @as(usize, @intFromBool(second != null)));
    const degrees = if (bearing) |b| try angle(b, msg) else blk: {
        const m = try mark(second.?, msg);
        checks[0] = m;
        const x = m.point[0] - anchor[0];
        const y = m.point[1] - anchor[1];
        const e = m.surveyed[0] - target[0];
        const n = m.surveyed[1] - target[1];
        if (std.math.hypot(x, y) < 1e-6 or std.math.hypot(e, n) < 1e-6) return bad(msg, "Second survey mark needs a distinct horizontal position");
        break :blk std.math.radiansToDegrees(std.math.atan2(y, x) - std.math.atan2(n, e));
    };
    for (extra.list, checks[checks.len - extra.list.len ..]) |raw, *m| m.* = try mark(raw, msg);
    const rad = std.math.degreesToRadians(@mod(degrees, 360.0));
    var result = Survey{ .anchor = anchor, .surveyed = target, .origin = .{ 0, 0, 0 }, .grid_bearing = @mod(degrees, 360.0), .x_axis = .{ @cos(rad), -@sin(rad) }, .scale = scale.scalar, .checks = checks, .tolerance = tol, .crs = if (field(v, "crs")) |s| try text(s, msg) else "Local survey grid", .vertical_datum = if (field(v, "vertical_datum")) |s| try text(s, msg) else null, .true_north = if (field(v, "true_north")) |t| try angle(t, msg) else null };
    const offset = result.map(anchor);
    for (&result.origin, target, offset) |*o, t, d| {
        o.* = t - d;
        if (!std.math.isFinite(o.*)) return bad(msg, "Survey offset overflow");
    }
    for (checks, 0..) |*m, i| {
        for (checks[0..i]) |prev| if (eq(m.name, prev.name)) return bad(msg, "Duplicate control mark name");
        for (&m.residual, result.map(m.point), m.surveyed) |*r, p, t| r.* = p - t;
        const d = m.residual;
        const off = std.math.hypot(std.math.hypot(d[0], d[1]), d[2]);
        if (!(off <= tol)) return bad(msg, try strayed(a, m.name, d, off, tol));
    }
    return result;
}
pub fn convert(a: Alloc, v: V, msg: *Text) !V {
    const s = try survey(a, field(v, "survey").?, msg);
    const p = try point(field(v, "point").?, msg);
    const q = if (is(v, "to_survey")) s.map(p) else blk: {
        const dx = (p[0] - s.origin[0]) / s.scale;
        const dy = (p[1] - s.origin[1]) / s.scale;
        break :blk XYZ{ dx * s.x_axis[0] + dy * s.x_axis[1], -dx * s.x_axis[1] + dy * s.x_axis[0], (p[2] - s.origin[2]) / s.scale };
    };
    const items = try a.alloc(V, 3);
    for (items, q) |*item, n| {
        if (!std.math.isFinite(n)) return bad(msg, "Coordinate overflow");
        item.* = .{ .length = n };
    }
    return .{ .tuple = items };
}
pub fn parse(a: Alloc, v: V, msg: *Text) !Data {
    if (!is(v, "project")) return .{};
    if (field(v, "identity")) |key| {
        _ = text(key, msg) catch return bad(msg, "project identity must be nonblank text up to 255 bytes");
    }
    const root = unwrap(v);
    if (is(root, "project") or (root != .map and root != .record)) return bad(msg, "project requires one assembly, without nested projects");
    const levels = field(v, "levels") orelse V{ .list = &.{} };
    if (levels != .list or levels.list.len > 512) return bad(msg, "Expected a list of named levels (up to 512)");
    const ls = try a.alloc(val.Level, levels.list.len);
    for (levels.list, 0..) |l, i| {
        if (l != .level) return bad(msg, try std.fmt.allocPrint(a, "project: levels entry {d} is not a level. Give it a name and an elevation, such as level(\"First\", {d}m).", .{ i + 1, if (l == .length) metres(l.length) else 3 }));
        if (l.level.base) |base| {
            const up = l.level.elevation - base;
            return bad(msg, try std.fmt.allocPrint(a, "project: levels entry {d} is {s} {s} {d} m, an offset without a name of its own. Write level(\"Name\", {d}m), or leave it out if it is not a storey.", .{ i + 1, l.level.name, if (up < 0) @as(Text, "-") else "+", metres(@abs(up)), metres(l.level.elevation) }));
        }
        for (ls[0..i], 1..) |other, j| if (eq(other.name, l.level.name)) return bad(msg, try std.fmt.allocPrint(a, "project: levels entries {d} and {d} are both named \"{s}\". Give each storey its own name.", .{ j, i + 1, other.name }));
        ls[i] = l.level;
    }
    const gs = field(v, "grids") orelse V{ .list = &.{} };
    if (gs != .list or gs.list.len > 64) return bad(msg, "Expected a list of up to 64 grids");
    const single = field(v, "grid");
    if (single != null and field(v, "grids") != null) return bad(msg, "Supply grid or grids, not both");
    const grids = try a.alloc(Grid, if (single != null) 1 else gs.list.len);
    for (grids, 0..) |*g, i| {
        g.* = try grid(a, single orelse gs.list[i], msg);
        for (grids[0..i]) |other| if (eq(other.name, g.name)) return bad(msg, "Duplicate project grid name");
    }
    return .{ .levels = ls, .grids = grids, .survey = if (field(v, "survey")) |s| try survey(a, s, msg) else null };
}
pub fn validate(a: Alloc, v: V, msg: *Text) !void {
    if (is(v, "grid")) {
        _ = try grid(a, v, msg);
    }
    if (is(v, "survey_map")) {
        _ = try survey(a, v, msg);
    }
    if (is(v, "control_mark")) {
        _ = try mark(v, msg);
    }
    if (is(v, "project")) {
        _ = try parse(a, v, msg);
    }
}
