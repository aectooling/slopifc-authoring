//! Equal-pitch hip roofs and rectangular wall centrelines, in metres.
const std = @import("std");

const values = @import("value.zig");
const layers = @import("layers.zig");
const Material = @import("material.zig").Material;
const Value = values.Value;
const Text = []const u8;
const XYZ = [3]f64;
pub const sides = [_]Text{ "south", "east", "north", "west" };

fn arg(v: Value, key: Text) !Value {
    return values.field(v, key) orelse error.MissingShellArgument;
}
fn is(v: Value, name: Text) bool {
    return v == .record and v.record.schema == null and values.eq(v.record.name, name);
}
fn size(v: Value, key: Text) !f64 {
    const x = try arg(v, key);
    if (x != .length or !std.math.isFinite(x.length) or x.length <= 0) return error.ExpectedPositiveLength;
    return x.length;
}

pub const Shell = struct {
    path: []const Text,
    at: XYZ,
    width: f64,
    depth: f64,
    thickness: f64,
    wall_material: ?Material = null,
    wall_layers: ?layers.Stack = null,
    lower: values.Level,
    upper: values.Level,
    floor: ?f64,
    floor_material: ?Material = null,
    floor_layers: ?layers.Stack = null,
    rise: ?f64,
    cuts: [4][]const values.Field,

    pub fn parse(a: std.mem.Allocator, catalog: *layers.Catalog, v: Value, path: []const Text, at: XYZ) !Shell {
        var current = v;
        var pitch: ?f64 = null;
        var floor: ?layers.Section = null;
        var cuts: [4][]const values.Field = @splat(&.{});
        while (!is(current, "walls")) {
            if (is(current, "roof")) {
                if (current.record.fields.len != 3 or pitch != null) return error.UnsupportedRoof;
                const kind = try arg(current, "1");
                const angle = try arg(current, "pitch");
                if (kind != .symbol or !values.eq(kind.symbol, "hip") or angle != .angle or !(angle.angle > 0 and angle.angle < 90)) return error.InvalidHipRoof;
                pitch = angle.angle;
            } else if (is(current, "floor")) {
                const material = values.field(current, "material");
                if (current.record.fields.len != 2 + @as(usize, @intFromBool(material != null)) or floor != null) return error.InvalidFloor;
                floor = try catalog.resolve(a, try arg(current, "1"), material);
            } else if (is(current, "host")) {
                for (current.record.fields) |f| {
                    if (values.eq(f.name, "0")) continue;
                    for (sides, 0..) |side, i| {
                        if (values.eq(side, f.name)) {
                            if (f.value != .map or cuts[i].len != 0) return error.InvalidSideSchedule;
                            cuts[i] = f.value.map;
                            break;
                        }
                    } else return error.UnknownWallSide;
                }
            } else return error.ExpectedWallShell;
            current = try arg(current, "0");
        }
        const rect = try arg(current, "0");
        const material = values.field(current, "material");
        if (!is(rect, "rect") or rect.record.fields.len != 2 or current.record.fields.len != 4 + @as(usize, @intFromBool(material != null))) return error.ExpectedRectangle;
        const width = try size(rect, "0");
        const depth = try size(rect, "1");
        const wall = try catalog.resolve(a, try arg(current, "1"), material);
        if (wall.thickness >= @min(width, depth)) return error.CollapsedWallInterior;
        const lower = try arg(current, "from");
        const upper = try arg(current, "to");
        if (lower != .level or upper != .level or !(upper.level.elevation > lower.level.elevation)) return error.InvalidShellLevels;
        if (values.eq(lower.level.name, upper.level.name)) return error.DuplicateLevel;
        const rise = if (pitch) |degrees| try hipRise(width, depth, degrees) else null;
        return .{
            .path = path,
            .at = at,
            .width = width,
            .depth = depth,
            .thickness = wall.thickness,
            .wall_material = wall.material,
            .wall_layers = wall.layers,
            .lower = lower.level,
            .upper = upper.level,
            .cuts = cuts,
            .floor = if (floor) |f| f.thickness else null,
            .floor_material = if (floor) |f| f.material else null,
            .floor_layers = if (floor) |f| f.layers else null,
            .rise = rise,
        };
    }

    pub fn height(s: Shell) f64 {
        return s.upper.elevation - s.lower.elevation;
    }

    pub fn hip(s: Shell, tx: anytype) !u64 {
        const w = s.width;
        const d = s.depth;
        const z = s.rise.?;
        const run = @min(w, d) / 2;
        const vertices = [_]XYZ{ .{ 0, 0, 0 }, .{ w, 0, 0 }, .{ w, d, 0 }, .{ 0, d, 0 }, .{ run, run, z }, .{ w - run, d - run, z } };
        var ids: [6]u64 = undefined;
        for (vertices, 0..) |p, i| {
            if (i == 5 and w == d) break;
            ids[i] = try tx.create("IfcCartesianPoint", .{p});
        }
        // One vertex for a square pyramid; otherwise share the two ridge ends.
        const slopes: [4][]const usize = if (w == d)
            .{ &.{ 0, 1, 4 }, &.{ 1, 2, 4 }, &.{ 2, 3, 4 }, &.{ 3, 0, 4 } }
        else if (w > d)
            .{ &.{ 0, 1, 5, 4 }, &.{ 1, 2, 5 }, &.{ 2, 3, 4, 5 }, &.{ 3, 0, 4 } }
        else
            .{ &.{ 0, 1, 4 }, &.{ 1, 2, 5, 4 }, &.{ 2, 3, 5 }, &.{ 3, 0, 4, 5 } };
        var faces: [5]u64 = undefined;
        for (&faces, 0..) |*face, i| {
            const loop: []const usize = if (i == 0) &.{ 3, 2, 1, 0 } else slopes[i - 1];
            var polygon: [4]u64 = undefined;
            for (loop, 0..) |index, j| polygon[j] = ids[index];
            const border = try tx.create("IfcPolyLoop", .{polygon[0..loop.len]});
            const bound = try tx.create("IfcFaceOuterBound", .{ border, true });
            face.* = try tx.create("IfcFace", .{.{bound}});
        }
        const solid = try tx.create("IfcClosedShell", .{faces});
        return tx.create("IfcFacetedBrep", .{solid});
    }
};

fn hipRise(width: f64, depth: f64, pitch: f64) !f64 {
    const run = @min(width, depth) / 2;
    const rise = run * @tan(pitch * std.math.pi / 180.0);
    if (!std.math.isFinite(rise) or @min(run, rise) <= 1e-5 or (width != depth and @abs(width - depth) <= 1e-5)) return error.HipRoofPrecision;
    return rise;
}

pub fn mitre(tx: anytype, length: f64, thickness: f64) !u64 {
    const t = thickness / 2;
    const points = [_][2]f64{ .{ -t, -t }, .{ length + t, -t }, .{ length - t, t }, .{ t, t } };
    var loop: [5]u64 = undefined;
    for (points, 0..) |p, i| loop[i] = try tx.create("IfcCartesianPoint", .{p});
    loop[4] = loop[0];
    return tx.create("IfcArbitraryClosedProfileDef", .{ .AREA, null, try tx.create("IfcPolyline", .{loop}) });
}

test "hip rise follows the shorter span" {
    try std.testing.expectApproxEqAbs(@sqrt(3.0), try hipRise(8, 6, 30), 1e-10);
    try std.testing.expectApproxEqAbs(@sqrt(3.0), try hipRise(6, 8, 30), 1e-10);
    try std.testing.expectApproxEqAbs(3.0, try hipRise(6, 6, 45), 1e-10);
    try std.testing.expectError(error.HipRoofPrecision, hipRise(6.000001, 6, 30));
}
