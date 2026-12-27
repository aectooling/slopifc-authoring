//! Validation runs before allocating a native model or writing any IFC.
const std = @import("std");
const design = @import("design.zig");
const Text = []const u8;
const XY = [2]f64;
const eps = 1e-6;
const half = 0.1575; // Exterior wall centreline to inside face.

fn same(x: Text, y: Text) bool {
    return std.mem.eql(u8, x, y);
}
fn oneOf(x: Text, names: Text) bool {
    var it = std.mem.tokenizeScalar(u8, names, ' ');
    while (it.next()) |name| if (same(name, x)) return true;
    return false;
}
fn between(x: f64, min: f64, max: f64) bool {
    return x >= min - eps and x <= max + eps;
}
fn close(a: f64, b: f64) bool {
    return @abs(a - b) <= eps;
}
fn validKey(k: Text) bool {
    if (k.len == 0 or k.len > 128) return false;
    for (k) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    return true;
}
fn validName(name: Text) bool {
    if (name.len == 0 or name.len > 512 or name[0] == ' ' or name[name.len - 1] == ' ') return false;
    for (name) |c| if (c < 32 or c == 127) return false;
    return true;
}
fn validDms(parts: [3]i32, limit: u32) bool {
    const d, const m, const s = parts;
    return (@abs(d) < limit or (@abs(d) == limit and m == 0 and s == 0)) and @abs(m) < 60 and @abs(s) < 60 and (@min(d, m, s) >= 0 or @max(d, m, s) <= 0);
}

const Axis = struct {
    start: XY,
    finish: XY,
    trim: XY = .{ 0, 0 },
    fn along(self: Axis) usize {
        return @intFromBool(close(self.start[0], self.finish[0]));
    }
    fn contains(self: Axis, p: XY) bool {
        for (0..2) |i| if (!between(p[i], @min(self.start[i], self.finish[i]), @max(self.start[i], self.finish[i]))) return false;
        return true;
    }
    fn fits(self: Axis, lo: f64, hi: f64) bool {
        const i = self.along();
        const fwd = self.start[i] < self.finish[i];
        const start = if (fwd) self.start[i] + self.trim[0] else self.finish[i] + self.trim[1];
        const end = if (fwd) self.finish[i] - self.trim[1] else self.start[i] - self.trim[0];
        return lo >= start - eps and hi <= end + eps;
    }
};

const Size = struct { name: Text, width: f64, height: f64 };
const windows = [_]Size{
    .{ .name = "W18", .width = 1.8, .height = 1.35 }, .{ .name = "W15", .width = 1.5, .height = 1.2 },
    .{ .name = "W12", .width = 1.2, .height = 1.2 },  .{ .name = "WK", .width = 1.2, .height = 1.05 },
    .{ .name = "W09", .width = 0.9, .height = 1.2 },  .{ .name = "W06", .width = 0.6, .height = 0.9 },
    .{ .name = "WG", .width = 0.9, .height = 0.9 },   .{ .name = "WD", .width = 1, .height = 1 },
};
const doors = [_]Size{
    .{ .name = "internal", .width = 0.8, .height = 2.05 }, .{ .name = "front", .width = 1, .height = 2.1 },
    .{ .name = "double", .width = 1.5, .height = 2.05 },   .{ .name = "patio", .width = 1.8, .height = 2.1 },
    .{ .name = "fire", .width = 0.9, .height = 2.05 },     .{ .name = "garage", .width = 2.3, .height = 2.1 },
};
fn lookup(opening: design.Opening) ?Size {
    const window = same(opening.hand, "fixed");
    const mark = opening.mark;
    if ((mark.len != 3 and mark.len != 4) or mark[0] != (if (window) @as(u8, 'W') else 'D') or (mark.len == 4 and mark[1] == '0') or same(mark[1..], "00")) return null;
    for (mark[1..]) |c| if (!std.ascii.isDigit(c)) return null;
    if (!window and (!oneOf(opening.hand, "left right") or opening.sill != 0)) return null;
    const catalogue: []const Size = if (window) &windows else &doors;
    for (catalogue) |item| if (same(item.name, opening.kind)) return item;
    return null;
}

fn turn(a: XY, b: XY, p: XY) f64 {
    return (b[0] - a[0]) * (p[1] - a[1]) - (p[0] - a[0]) * (b[1] - a[1]);
}
fn intersects(a: XY, b: XY, c: XY, d: XY) bool {
    for (0..2) |i| if (@min(a[i], b[i]) > @max(c[i], d[i]) + eps or @min(c[i], d[i]) > @max(a[i], b[i]) + eps) return false;
    return turn(a, b, c) * turn(a, b, d) <= 0 and turn(c, d, a) * turn(c, d, b) <= 0;
}
fn validRing(points: []const XY, w: f64, d: f64) bool {
    const n = points.len;
    if (n < 3 or n > 64) return false;
    var twice_area: f64 = 0;
    for (points, 0..) |a, i| {
        if (!between(a[0], 0, w) or !between(a[1], 0, d)) return false;
        const b = points[(i + 1) % n];
        if (close(a[0], b[0]) and close(a[1], b[1])) return false;
        twice_area += a[0] * b[1] - a[1] * b[0];
        for (i + 2..@max(n, i + 2)) |j| {
            if (i == 0 and j == n - 1) continue;
            if (intersects(a, b, points[j], points[(j + 1) % n])) return false;
        }
    }
    return @abs(twice_area) > eps * eps;
}

const Check = struct {
    a: std.mem.Allocator,
    msg: *Text,
    keys: std.StringHashMapUnmanaged(void) = .empty,
    tags: std.StringHashMapUnmanaged(void) = .empty,

    fn fail(self: *Check, comptime fmt: Text, args: anytype) error{InvalidDesign} {
        self.msg.* = std.fmt.allocPrint(self.a, fmt, args) catch "invalid residential input";
        return error.InvalidDesign;
    }

    fn reserve(self: *Check, k: Text) !void {
        if ((try self.keys.getOrPut(self.a, k)).found_existing) return self.fail("duplicate or reserved product mark '{s}'", .{k});
    }

    fn product(self: *Check, k: Text) !void {
        if (!validKey(k)) return self.fail("invalid product mark '{s}'", .{k});
        try self.reserve(k);
    }

    fn storey(self: *Check, d: design.Design, upper: bool) !void {
        const spec = if (upper) d.upper else d.lower;
        if (spec.partitions.len > 256 or spec.joins.len > 256 or spec.openings.len > 256) return self.fail("oversized storey plan", .{});
        var axes: std.StringHashMapUnmanaged(Axis) = .empty;
        defer axes.deinit(self.a);
        const east = d.width - half;
        const north = d.depth - half;
        const corners = [_]XY{ .{ half, half }, .{ east, half }, .{ east, north }, .{ half, north } };
        for ([_]Text{ "front", "right", "back", "left" }, 0..) |side, i| {
            try axes.put(self.a, side, .{ .start = corners[i], .finish = corners[(i + 1) % 4], .trim = .{ half, half } });
        }
        for (spec.partitions) |p| {
            try self.product(p.mark);
            const a = p.start;
            const b = p.finish;
            if (axes.contains(p.mark) or !validName(p.title) or close(a[0], b[0]) == close(a[1], b[1]) or
                @max(@abs(a[0] - b[0]), @abs(a[1] - b[1])) <= 0.315 or
                !between(a[0], half, east) or !between(b[0], half, east) or !between(a[1], half, north) or !between(b[1], half, north))
                return self.fail("invalid orthogonal partition '{s}'", .{p.mark});
            try axes.put(self.a, p.mark, .{ .start = a, .finish = b });
        }
        const sides = "front right back left";
        for (spec.joins, 0..) |pair, i| {
            const k, const h = pair;
            const wall = axes.getPtr(k) orelse return self.fail("unknown partition '{s}'", .{k});
            const host = axes.get(h) orelse return self.fail("unknown host '{s}'", .{h});
            if (oneOf(k, sides) or wall.along() == host.along() or !(host.contains(wall.start) or host.contains(wall.finish)))
                return self.fail("partition '{s}' must meet '{s}' at right angles", .{ k, h });
            for (spec.joins[0..i]) |prior| {
                if ((same(prior[0], k) and same(prior[1], h)) or (same(prior[0], h) and same(prior[1], k))) return self.fail("duplicate join '{s}' to '{s}'", .{ k, h });
            }
            const end: usize = @intFromBool(!host.contains(wall.start));
            if (wall.trim[end] != 0) return self.fail("duplicate join on end of '{s}'", .{k});
            wall.trim[end] = if (oneOf(h, sides)) half else 0.05;
        }
        var ranges: [256]XY = undefined;
        for (spec.openings, 0..) |o, i| {
            const host = axes.get(o.host) orelse return self.fail("{s} has unknown host '{s}'", .{ o.mark, o.host });
            const size = lookup(o) orelse return self.fail("invalid opening {s} ({s})", .{ o.mark, o.kind });
            if (oneOf(o.mark, "D10 D16 W13") or (try self.tags.getOrPut(self.a, o.mark)).found_existing)
                return self.fail("duplicate or reserved opening {s}", .{o.mark});
            const prefix: Text = if (o.mark[0] == 'W') "window" else "door";
            const number = if (o.mark[1] == '0') o.mark[2..] else o.mark[1..];
            try self.reserve(try std.fmt.allocPrint(self.a, "{s}{s}", .{ prefix, number }));
            const lo = o.centre - size.width / 2;
            const hi = o.centre + size.width / 2;
            if (!host.fits(lo, hi)) return self.fail("{s} leaves host '{s}'", .{ o.mark, o.host });
            const height = if (upper and oneOf(o.host, "left right")) d.first - 0.1 + @min(lo, d.depth - hi) * @tan(d.pitch * std.math.pi / 180.0) else d.first - 0.25;
            if (!between(o.sill, 0, height - size.height)) return self.fail("{s} exceeds available height on '{s}'", .{ o.mark, o.host });
            for (spec.openings[0..i], 0..) |prior, j| {
                if (same(o.host, prior.host) and hi > ranges[j][0] + eps and lo < ranges[j][1] - eps)
                    return self.fail("{s} overlaps {s} on '{s}'", .{ o.mark, prior.mark, o.host });
            }
            ranges[i] = .{ lo, hi };
        }
    }
};

pub fn validate(a: std.mem.Allocator, d: design.Design, msg: *Text) !void {
    var check = Check{ .a = a, .msg = msg };
    defer check.keys.deinit(a);
    defer check.tags.deinit(a);
    if (!validName(d.street) or !validName(d.identity) or !validName(d.project) or !validName(d.name)) return check.fail("invalid house or project name", .{});
    if (d.location) |loc| {
        if (!validDms(loc.latitude, 90) or !validDms(loc.longitude, 180) or !std.math.isFinite(loc.elevation)) return check.fail("invalid geographic location", .{});
    }
    if (!between(d.width, 9, 30) or !between(d.depth, 8, 30) or !between(d.hall, 3, d.width - 4)) return check.fail("unsupported house or hall size", .{});
    if (!between(d.first, 2.6, 3.2) or !close(d.loft, 2 * d.first) or !between(d.foundation, -3, -0.5))
        return check.fail("expected equal occupied storey heights and foundations below ground", .{});
    if (!oneOf(d.brick, "red buff grey") or !oneOf(d.tile, "slate clay") or !between(d.pitch, 30, 50))
        return check.fail("unsupported brick, tile or roof pitch", .{});
    const y, const dx, const dy = d.chimney;
    if (!(y >= 0.5 and y + dy < d.depth / 2) or !between(dx, 0.35, 1) or !between(dy, 0.35, 1.5))
        return check.fail("chimney must fit on front slope", .{});
    if (!between(d.garage_width, 3, 4) or !(d.garage_start >= 0.4 and d.garage_start < d.garage_end - 3 and d.garage_end <= d.depth - 0.4) or !between(d.garage_floor, -0.3, 0) or !between(d.garage_pitch, 10, 15))
        return check.fail("unsupported garage dimensions or pitch", .{});
    if (!between(d.frontage, d.width + d.garage_width + 1, 100) or !between(d.setback, 2, 20) or !between(d.plot_depth, d.depth + d.setback + 3, 100))
        return check.fail("house and paving must fit plot", .{});
    if (d.risers < 12 or d.risers > 20 or !between(d.going, 0.2, 0.32)) return check.fail("unsupported straight stair", .{});
    const run = @as(f64, @floatFromInt(d.risers - 1)) * d.going;
    if (!(d.stair_start >= 0.5 and d.stair_start + run < d.depth - 0.5)) return check.fail("stair must fit inside house", .{});
    if (!close(d.well[0][0], d.hall + 0.05) or !close(d.well[0][1], d.stair_start - 0.02) or !close(d.well[1][0], d.hall + 1) or !close(d.well[1][1], d.stair_start + run + 0.015))
        return check.fail("stairwell does not match flight", .{});
    if (d.rooms.len > 256 or d.furniture.len > 256 or d.trees.len > 256) return check.fail("oversized residential schedule", .{});
    // Reserve generated products before accepting user-supplied keys in the same namespace.
    var fixed = std.mem.tokenizeScalar(u8, "zone rainwater ground Foundations Loft roof chimney-opening garage-roof flashing door10 room-L01 " ++
        "ground-slab first-slab loft-slab garage-slab hatch-opening hatch fw-front fw-right fw-back fw-left gw-front gw-right gw-back gw-left " ++
        "gf-front gf-side gf-back ga-front ga-side ga-back uw-front uw-right uw-back uw-left footing garage-footing chimney " ++
        "stair flight stair-rail guard gutter-front downpipe-front gutter-back downpipe-back gutter-garage downpipe-garage garden drive path patio", ' ');
    while (fixed.next()) |k| try check.product(k);
    if (d.dormer) {
        var reserved = std.mem.tokenizeScalar(u8, "dormer cheek-left cheek-right dormer-roof dormer-opening window13", ' ');
        while (reserved.next()) |k| try check.product(k);
    }
    try check.storey(d, false);
    try check.storey(d, true);
    var heated = false;
    for (d.rooms) |r| {
        if (!validKey(r.number) or same(r.number, "L01") or !validName(r.title) or !between(r.base, -0.3, 0)) return check.fail("invalid room '{s}'", .{r.number});
        try check.reserve(try std.fmt.allocPrint(a, "room-{s}", .{r.number}));
        if (!validRing(r.outline, d.width + d.garage_width, d.depth)) return check.fail("invalid room outline '{s}'", .{r.number});
        heated = heated or r.heated;
    }
    if (!heated) return check.fail("expected at least one heated room", .{});
    for (d.furniture) |f| {
        try check.product(f.mark);
        if (!oneOf(f.kind, "base corner sinkbase wallunit worktop sink oven dishwasher washer fridge table chair sofa armchair coffee sideboard bookcase desk double single bedside wardrobe bath basin wc shower") or
            !oneOf(f.facing, "north south east west") or !between(f.position[0], 0, d.width) or !between(f.position[1], 0, d.depth) or
            (same(f.kind, "worktop") and !same(f.facing, "north"))) return check.fail("invalid placement '{s}' ({s})", .{ f.mark, f.kind });
    }
    for (d.trees) |t| {
        try check.product(t.mark);
        if (!oneOf(t.species, "maple birch") or !between(t.scale, 0.1, 5) or !between(t.position[0], -100, 100) or !between(t.position[1], -100, 100)) return check.fail("invalid planting '{s}'", .{t.mark});
    }
}

test "room outlines reject duplicated points, crossing edges and touching returns" {
    try std.testing.expect(validRing(&.{ .{ 0, 0 }, .{ 3, 0 }, .{ 3, 2 }, .{ 1, 1 }, .{ 0, 2 } }, 3, 2));
    try std.testing.expect(!validRing(&.{ .{ 0, 0 }, .{ 3, 0 }, .{ 3, 0 }, .{ 0, 2 } }, 3, 2));
    try std.testing.expect(!validRing(&.{ .{ 0, 0 }, .{ 3, 2 }, .{ 3, 0 }, .{ 1, 2 } }, 3, 2));
    try std.testing.expect(!validRing(&.{ .{ 0, 0 }, .{ 3, 0 }, .{ 3, 2 }, .{ 1, 0 }, .{ 0, 2 } }, 3, 2));
}

test "opening catalogue and direction-independent host trims" {
    var o = design.Opening{ .mark = "W01", .host = "front", .kind = "W18", .centre = 2.3, .sill = 0.75, .hand = "fixed" };
    try std.testing.expectEqual(@as(f64, 1.8), lookup(o).?.width);
    o.mark = "D01";
    try std.testing.expect(lookup(o) == null);
    o.mark = "W001";
    try std.testing.expect(lookup(o) == null);
    const reversed = Axis{ .start = .{ 5, 1 }, .finish = .{ 1, 1 }, .trim = .{ 0.1, 0.25 } };
    try std.testing.expect(reversed.fits(1.25, 4.9));
    try std.testing.expect(!reversed.fits(1.24, 4.9));
}

test "house validation rejects oversized openings and duplicate product keys" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: Text = "";
    const no_walls = design.Floor{ .partitions = &.{}, .joins = &.{}, .openings = &.{} };
    var windows_schedule = [_]design.Opening{.{ .mark = "W01", .host = "front", .kind = "W18", .centre = 2.3, .sill = 0.75, .hand = "fixed" }};
    var d = design.Design{
        .project = "Alder",
        .street = "Lane",
        .identity = "1",
        .name = "Alder",
        .brick = "red",
        .tile = "slate",
        .location = null,
        .frontage = 18,
        .plot_depth = 26.5,
        .setback = 6,
        .width = 11,
        .depth = 9,
        .hall = 4.5,
        .foundation = -0.9,
        .first = 2.7,
        .loft = 5.4,
        .pitch = 40,
        .garage_width = 3.3,
        .garage_start = 0.6,
        .garage_end = 6.6,
        .garage_floor = -0.1,
        .garage_pitch = 15,
        .going = 0.25,
        .stair_start = 1.3,
        .risers = 15,
        .well = .{ .{ 4.55, 1.28 }, .{ 5.5, 4.815 } },
        .dormer = true,
        .chimney = .{ 2.2, 0.45, 0.9 },
        .lower = no_walls,
        .upper = no_walls,
        .rooms = &.{.{ .first = false, .number = "G01", .title = "Room", .outline = &.{ .{ 1, 1 }, .{ 2, 1 }, .{ 2, 2 }, .{ 1, 2 } }, .heated = true, .base = 0 }},
        .furniture = &.{.{ .mark = "chair1", .first = false, .kind = "chair", .position = .{ 1, 1 }, .facing = "north" }},
        .trees = &.{},
    };
    d.lower.openings = &windows_schedule;
    try validate(a, d, &msg);
    windows_schedule[0].sill = 30;
    try std.testing.expectError(error.InvalidDesign, validate(a, d, &msg));
    try std.testing.expect(std.mem.indexOf(u8, msg, "W01") != null);
    windows_schedule[0].sill = 0.75;
    d.trees = &.{.{ .mark = "chair1", .species = "maple", .position = .{ 1, -2 }, .scale = 1 }};
    try std.testing.expectError(error.InvalidDesign, validate(a, d, &msg));
    try std.testing.expect(std.mem.indexOf(u8, msg, "chair1") != null);
    for ([_]Text{ "zone", "rainwater", "window1", "room-G01" }) |key| {
        d.trees = &.{.{ .mark = key, .species = "maple", .position = .{ 1, -2 }, .scale = 1 }};
        try std.testing.expectError(error.InvalidDesign, validate(a, d, &msg));
        try std.testing.expect(std.mem.indexOf(u8, msg, key) != null);
    }
}
