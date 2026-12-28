//! SDK-free assembly validation shared by the editor and native IFC writer.
const std = @import("std");
const values = @import("value.zig");
const Value = values.Value;
const eq = values.eq;
const shell = @import("shell.zig");
const materials_api = @import("material.zig");
const layers_api = @import("layers.zig");
const Alloc = std.mem.Allocator;
const Text = []const u8;
const Path = []const Text;
const XYZ = [3]f64;
const List = std.ArrayList;
pub fn child(a: Alloc, path: Path, key: Text) !Path {
    if (key.len == 0 or path.len > 64) return error.InvalidComponentPath;
    const result = try a.alloc(Text, path.len + 1);
    @memcpy(result[0..path.len], path);
    result[path.len] = key;
    return result;
}
fn arg(v: Value, key: Text) !Value {
    return values.field(v, key) orelse error.MissingComponentArgument;
}
fn is(v: Value, name: Text) bool {
    return v == .record and v.record.schema == null and eq(v.record.name, name);
}
fn expect(v: Value, name: Text, n: usize) !void {
    if (!is(v, name) or v.record.fields.len != n) return error.UnsupportedComponent;
}
fn metres(v: Value) !f64 {
    if (v != .length or !std.math.isFinite(v.length)) return error.ExpectedLength;
    return v.length;
}
fn dim(v: Value, key: Text) !f64 {
    return metres(try arg(v, key));
}
fn size(v: Value, key: Text) !f64 {
    const d = try dim(v, key);
    if (d <= 0) return error.NonpositiveDimension;
    return d;
}
fn label(v: Value, key: Text) !Text {
    const x = try arg(v, key);
    if (x != .text or x.text.len == 0) return error.ExpectedText;
    return x.text;
}
fn symbol(v: Value, key: Text) !Text {
    const x = try arg(v, key);
    if (x != .symbol) return error.ExpectedSymbol;
    return x.symbol;
}
fn number(v: Value, key: Text) !f64 {
    const x = try arg(v, key);
    if (x != .scalar or !std.math.isFinite(x.scalar)) return error.ExpectedNumber;
    return x.scalar;
}
fn point(comptime n: usize, v: Value) ![n]f64 {
    if (v != .tuple or v.tuple.len != n) return error.ExpectedPoint;
    var p: [n]f64 = undefined;
    for (&p, v.tuple) |*d, x| d.* = try metres(x);
    return p;
}

const frames = @import("frames.zig");
const Frame = frames.Frame;
const XY = [2]f64;
fn orient2(a: XY, b: XY, c: XY) f64 {
    return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
}
fn polygon(a: Alloc, v: Value) ![]const XY {
    try expect(v, "ring", 1);
    const input = try arg(v, "0");
    if (input != .list or input.list.len < 3 or input.list.len > 512) return error.InvalidProfile;
    const pts = try a.alloc(XY, input.list.len);
    for (pts, input.list) |*p, x| p.* = try point(2, x);
    var area: f64 = 0;
    for (pts, 0..) |p, i| {
        const q = pts[(i + 1) % pts.len];
        if (@abs(orient2(p, q, pts[(i + 2) % pts.len])) <= 1e-14) return error.DegenerateProfile;
        area += orient2(pts[0], p, q);
        for (i + 2..@max(i + 2, pts.len)) |j| {
            if (i == 0 and j == pts.len - 1) continue;
            const r = pts[j];
            const s = pts[(j + 1) % pts.len];
            if (@max(p[0], q[0]) < @min(r[0], s[0]) or @max(r[0], s[0]) < @min(p[0], q[0]) or @max(p[1], q[1]) < @min(r[1], s[1]) or @max(r[1], s[1]) < @min(p[1], q[1])) continue;
            if (orient2(p, q, r) * orient2(p, q, s) <= 0 and orient2(r, s, p) * orient2(r, s, q) <= 0) return error.SelfIntersectingProfile;
        }
    }
    if (area <= 0 or !std.math.isFinite(area)) return error.InvalidProfileWinding;
    return pts;
}
const Role = enum { mullion, brace, post, rafter, member, bolt, washer, nut };
fn isMember(role: Role) bool {
    return role != .bolt and role != .washer and role != .nut;
}
pub const Part = struct {
    role: Role,
    code: Text,
    material: materials_api.Material,
    section: enum { rhs, chs, tee, circle, rectangle, polygon } = .rhs,
    pose: Frame = .{},
    radius: f64 = 0,
    radians: f64 = 0,
    outline: []const XY = &.{},

    width: f64,
    depth: f64,
    height: f64,
    extra: f64 = 0,
    flange: f64 = 0,
    pub fn member(p: Part) bool {
        return isMember(p.role);
    }
    fn parse(a: Alloc, v: Value) !Part {
        const code = try label(v, "0");
        const material = try materials_api.Material.parse(try arg(v, "material"));
        const kind = try symbol(v, "kind");
        const explicit = values.field(v, "role") != null;
        const role = if (explicit) std.meta.stringToEnum(Role, try symbol(v, "role")) orelse return error.UnknownPart else Role.member;
        if (!eq(kind, if (isMember(role)) "member" else "fastener")) return error.InvalidPartKind;
        try expect(v, "part", if (role == .bolt) 7 else if (explicit) 5 else 4);
        var p = Part{ .code = code, .material = material, .role = role, .width = 0, .depth = 0, .height = 0 };
        if (role == .bolt) {
            const bodies = try arg(v, "bodies");
            if (bodies != .map or bodies.map.len != 2) return error.ExpectedBoltHeadAndShank;
            const shank = try arg(bodies, "shank");
            const moved = try arg(bodies, "head");
            try expect(moved, "move", 4);
            const head = try arg(moved, "0");
            try expect(shank, "extrude", 2);
            try expect(head, "extrude", 2);
            try expect(try arg(head, "0"), "circle", 1);
            try expect(try arg(shank, "0"), "circle", 1);
            p.width = try size(try arg(shank, "0"), "0");
            p.height = try size(shank, "1");
            p.depth = try size(try arg(head, "0"), "0");
            p.extra = try size(head, "1");
            if (try dim(moved, "1") != 0 or try dim(moved, "2") != 0 or try dim(moved, "3") != -p.extra or try dim(v, "diameter") != p.width or try dim(v, "length") != p.height) return error.InvalidBolt;
            return p;
        }
        const extrusion = try arg(v, "body");
        if (!isMember(role)) try expect(extrusion, "extrude", 2);
        const solid = try frames.body(extrusion, 0);
        p.height = solid.depth;
        p.pose = solid.pose;
        p.radius = solid.radius;
        p.radians = solid.radians;
        const profile = solid.profile;
        switch (role) {
            .mullion, .brace, .member, .rafter, .post => {
                if (is(profile, "rectangle")) {
                    try expect(profile, "rectangle", 2);
                    p.section = .rectangle;
                    p.width = try size(profile, "0");
                    p.depth = try size(profile, "1");
                } else if (is(profile, "circle")) {
                    try expect(profile, "circle", 1);
                    p.section = .circle;
                    p.width = try size(profile, "0");
                    p.depth = p.width;
                } else if (is(profile, "profile")) {
                    try expect(profile, "profile", 1);
                    p.section = .polygon;
                    p.outline = try polygon(a, try arg(profile, "0"));
                } else if (is(profile, "chs")) {
                    try expect(profile, "chs", 2);
                    p.section = .chs;
                    p.width = try size(profile, "0");
                    p.extra = try size(profile, "wall");
                    if (2 * p.extra >= p.width) return error.CollapsedTube;
                } else if (is(profile, "tee")) {
                    try expect(profile, "tee", 4);
                    p.section = .tee;
                    p.width = try size(profile, "0");
                    p.depth = try size(profile, "1");
                    p.extra = try size(profile, "web");
                    p.flange = try size(profile, "flange");
                    if (p.extra >= p.width or p.flange >= p.depth) return error.InvalidTee;
                } else {
                    try expect(profile, "rhs", 3);
                    p.width = try size(profile, "0");
                    p.depth = try size(profile, "1");
                    p.extra = try size(profile, "wall");
                    if (2 * p.extra >= @min(p.width, p.depth)) return error.CollapsedTube;
                }
            },
            .washer => {
                try expect(profile, "chs", 2);
                p.width = try size(profile, "0");
                p.depth = try size(profile, "wall");
                if (2 * p.depth >= p.width) return error.CollapsedTube;
            },
            .nut => {
                try expect(profile, "profile", 2);
                const poly = try arg(profile, "0");
                try expect(poly, "regular_polygon", 2);
                const holes = try arg(profile, "holes");
                if (try number(poly, "0") != 6 or holes != .list or holes.list.len != 1) return error.ExpectedHexNut;
                const hole = holes.list[0];
                try expect(hole, "hole", 2);
                const centre = try point(2, try arg(hole, "0"));
                p.width = try size(poly, "across_flats");
                p.depth = try size(hole, "1");
                if (centre[0] != 0 or centre[1] != 0 or p.depth >= p.width) return error.InvalidNutBore;
            },
            .bolt => unreachable,
        }
        if (p.radius != 0) {
            if (@abs(p.radius) <= (if (p.section == .chs) p.width else p.depth) / 2) return error.FoldedSweep;
            for (p.outline) |pt| if ((p.radius + pt[1]) * p.radius <= 0) return error.FoldedSweep;
        }
        return p;
    }
    fn same(p: Part, b: Part) bool {
        return std.meta.eql(p.pose, b.pose) and p.radius == b.radius and p.radians == b.radians and std.mem.eql(u8, std.mem.sliceAsBytes(p.outline), std.mem.sliceAsBytes(b.outline)) and p.role == b.role and p.section == b.section and p.material.same(b.material) and
            p.width == b.width and p.depth == b.depth and p.height == b.height and
            p.extra == b.extra and p.flange == b.flange;
    }
};

const Light = struct { path: Path, station: f64, sill: f64, width: f64, height: f64, bar: f64, depth: f64, panes: usize, door: bool };
pub const Wall = struct {
    path: Path,
    at: XYZ,
    dx: f64,
    dy: f64,
    length: f64,
    width: f64,
    height: f64,
    lights: []const Light,
    mitre: bool = false,
    storey: ?Text = null,
    material: ?materials_api.Material = null,
    layers: ?layers_api.Stack = null,
};
const Occurrence = struct { path: Path, pose: Frame, storey: ?Text = null };
pub const Definition = struct { part: Part, instances: List(Occurrence) = .empty };
pub const Assembly = struct {
    a: Alloc,
    walls: List(Wall) = .empty,
    shells: List(shell.Shell) = .empty,
    defs: List(Definition) = .empty,
    catalog: layers_api.Catalog = .{},
    remaining: usize = 10_000,
    levels: List(values.Level) = .empty,
    on: ?Text = null,
    fn register(self: *Assembly, v: Value) !values.Level {
        if (v != .level or v.level.name.len == 0 or !std.math.isFinite(v.level.elevation)) return error.ExpectedNamedLevel;
        const l = v.level;
        const z = l.base orelse l.elevation;
        for (self.levels.items) |prev| if (eq(l.name, prev.name)) {
            if (@abs(prev.elevation - z) > 1e-8) return error.ConflictingLevel;
            return l;
        };
        if (self.levels.items.len >= 512) return error.ComponentLimit;
        try self.levels.append(self.a, .{ .name = l.name, .elevation = z });
        return l;
    }

    // One shared construction can expand into many separate solids per use.
    fn chargeLayers(self: *Assembly, stack: ?layers_api.Stack, copies: usize) !void {
        const count = (stack orelse return).items.len * copies;
        if (count > self.remaining) return error.ComponentLimit;
        self.remaining -= count;
    }

    fn addShell(self: *Assembly, v: Value, path: Path, at: XYZ) !void {
        const block = try shell.Shell.parse(self.a, &self.catalog, v, path, at);
        try self.chargeLayers(block.wall_layers, 4);
        try self.chargeLayers(block.floor_layers, 1);
        if (self.shells.items.len > 0) {
            const previous = self.shells.items[0];
            if (!values.eq(previous.lower.name, block.lower.name) or !values.eq(previous.upper.name, block.upper.name) or previous.lower.elevation != block.lower.elevation or previous.upper.elevation != block.upper.elevation) return error.InconsistentLevels;
        }
        if (block.lower.base != null or block.upper.base != null) return error.ExpectedNamedLevel;
        _ = try self.register(.{ .level = block.lower });
        _ = try self.register(.{ .level = block.upper });
        try self.shells.append(self.a, block);
        const walls_path = try child(self.a, path, "walls");
        const w = block.width;
        const d = block.depth;
        const corners = [_][2]f64{ .{ 0, 0 }, .{ w, 0 }, .{ w, d }, .{ 0, d } };
        const directions = [_][2]f64{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } };
        for (shell.sides, 0..) |side, i| {
            const length = if (i % 2 == 0) w else d;
            const side_path = try child(self.a, walls_path, side);
            const lights = try self.schedule(block.cuts[i], side_path, length, block.height(), block.thickness, block.thickness / 2);
            try self.walls.append(self.a, .{
                .path = side_path,
                .at = .{ at[0] + corners[i][0], at[1] + corners[i][1], at[2] },
                .dx = directions[i][0],
                .dy = directions[i][1],
                .length = length,
                .width = block.thickness,
                .height = block.height(),
                .lights = lights,
                .mitre = true,
                .material = block.wall_material,
                .layers = block.wall_layers,
            });
        }
    }
    fn schedule(self: *Assembly, entries: []const values.Field, path: Path, length: f64, height: f64, width: f64, inset: f64) ![]const Light {
        if (entries.len > self.remaining) return error.ComponentLimit;
        self.remaining -= entries.len;
        const lights = try self.a.alloc(Light, entries.len);
        for (entries, 0..) |entry, i| {
            try expect(entry.value, "at", 2);
            const station = try dim(entry.value, "1");
            const win = try arg(entry.value, "0");
            const door = is(win, "door");
            if (!door and !is(win, "window")) return error.ExpectedDoorOrWindow;
            for (win.record.fields) |f| {
                if (eq(f.name, "0") or eq(f.name, "height") or eq(f.name, "frame_width") or eq(f.name, "frame_depth")) continue;
                if (!door and (eq(f.name, "panes") or eq(f.name, "sill"))) continue;
                return error.UnknownOpeningArgument;
            }
            const w = try size(win, "0");
            const h = if (values.field(win, "height") != null) try size(win, "height") else if (door) @as(f64, 2.1) else @as(f64, 1.4);
            const sill = if (values.field(win, "sill") != null) try dim(win, "sill") else if (door) @as(f64, 0) else @as(f64, 0.9);
            const n = if (values.field(win, "panes") != null) try number(win, "panes") else @as(f64, 1);
            const bar = if (values.field(win, "frame_width") != null) try size(win, "frame_width") else @min(0.05, w / (2 * (n + 1)), h / 4);
            const frame = if (values.field(win, "frame_depth") != null) try size(win, "frame_depth") else @min(0.08, width);
            if (n < 1 or n > 64 or @trunc(n) != n or bar * (n + 1) >= w or 2 * bar >= h or frame > width) return error.InvalidWindowFrame;
            if (station < inset or station + w > length - inset + 1e-9 or sill < 0 or sill + h > height + 1e-9) return error.OpeningOutsideWall;
            for (lights[0..i]) |other| if (station < other.station + other.width and station + w > other.station and sill < other.sill + other.height and sill + h > other.sill) return error.OverlappingWindows;
            lights[i] = .{ .path = try child(self.a, path, entry.name), .station = station, .sill = sill, .width = w, .height = h, .bar = bar, .depth = frame, .panes = @intFromFloat(n), .door = door };
        }
        return lights;
    }
    fn add(self: *Assembly, v: Value, path: Path, at: XYZ, depth: usize) anyerror!void {
        return self.visit(v, path, .{ .origin = at }, depth);
    }
    fn visit(self: *Assembly, v: Value, path: Path, pose: Frame, depth: usize) anyerror!void {
        const at = pose.origin;
        if (self.remaining == 0 or depth > 64) return error.ComponentLimit;
        for (at) |coordinate| if (!std.math.isFinite(coordinate)) return error.InvalidPlacement;
        self.remaining -= 1;
        if (is(v, "assemble")) {
            if (v.record.fields.len == 0) return error.EmptyAssembly;
            for (v.record.fields) |entry| try self.visit(entry.value, try child(self.a, path, entry.name), pose, depth + 1);
        } else if (is(v, "place")) {
            const previous = self.on;
            defer self.on = previous;
            if (values.field(v, "on")) |anchor| {
                try expect(v, "place", 3);
                if (previous != null or !pose.upright() or at[2] != 0) return error.LevelConstrainedMove;
                const l = try self.register(anchor);
                self.on = l.name;
                var local = try frames.parse(try arg(v, "1"), 0);
                local.origin[2] += l.elevation;
                return self.visit(try arg(v, "0"), path, pose.compose(local), depth + 1);
            }
            try expect(v, "place", 2);
            try self.visit(try arg(v, "0"), path, pose.compose(try frames.parse(try arg(v, "1"), 0)), depth + 1);
        } else if (is(v, "move")) {
            try self.visit(try arg(v, "0"), path, pose.compose(try frames.translation(v)), depth + 1);
        } else if (is(v, "part")) {
            const p = try Part.parse(self.a, v);
            try self.catalog.materials.register(self.a, p.material);
            const def = for (self.defs.items) |*d| {
                if (eq(d.part.code, p.code)) {
                    if (!p.same(d.part)) return error.ConflictingPartDefinition;
                    break d;
                }
            } else blk: {
                const d = try self.defs.addOne(self.a);
                d.* = .{ .part = p };
                break :blk d;
            };
            try def.instances.append(self.a, .{ .path = path, .pose = pose, .storey = self.on });
        } else if (is(v, "roof") or is(v, "floor") or is(v, "walls") or (is(v, "host") and !is(try arg(v, "0"), "wall"))) {
            if (!pose.upright()) return error.UnsupportedHostOrientation;
            if (at[2] != 0 or self.on != null) return error.LevelConstrainedMove;
            try self.addShell(v, path, at);
        } else if (is(v, "wall") or is(v, "host")) {
            if (!pose.upright()) return error.UnsupportedHostOrientation;
            const hosted = is(v, "host");
            if (hosted) try expect(v, "host", 2);
            const wall = if (hosted) try arg(v, "0") else v;
            const material = values.field(wall, "material");
            const lower = values.field(wall, "from");
            const upper = values.field(wall, "to");
            if ((upper == null) == (values.field(wall, "height") == null)) return error.ExpectedWallHeight;
            if ((lower != null or upper != null) and (self.on != null or at[2] != 0)) return error.LevelConstrainedMove;
            try expect(wall, "wall", 4 + @as(usize, @intFromBool(material != null)) + @as(usize, @intFromBool(lower != null)));
            const from = if (lower) |x| try self.register(x) else null;
            const z = if (from) |l| l.elevation else at[2];
            const start = try point(2, try arg(wall, "0"));
            const end = try point(2, try arg(wall, "1"));
            const dx = end[0] - start[0];
            const dy = end[1] - start[1];
            const length = @sqrt(dx * dx + dy * dy);
            if (length == 0 or !std.math.isFinite(length)) return error.InvalidWallLength;
            const height = if (upper) |x| (try self.register(x)).elevation - z else try size(wall, "height");
            if (!(height > 0) or !std.math.isFinite(height)) return error.InvalidWallHeight;
            const section = try self.catalog.resolve(self.a, try arg(wall, "2"), material);
            try self.chargeLayers(section.layers, 1);
            const cuts = if (hosted) try arg(v, "1") else Value{ .map = &.{} };
            if (cuts != .map) return error.ExpectedWindowSchedule;
            const lights = try self.schedule(cuts.map, path, length, height, section.thickness, 0);
            try self.walls.append(self.a, .{
                .path = path,
                .at = .{ at[0] + start[0], at[1] + start[1], z },
                .storey = if (from) |l| l.name else self.on,
                .dx = dx / length,
                .dy = dy / length,
                .length = length,
                .width = section.thickness,
                .height = height,
                .lights = lights,
                .material = section.material,
                .layers = section.layers,
            });
        } else return error.UnsupportedComponent;
    }
};

pub fn resolve(a: Alloc, raw: Value) !Assembly {
    const coords = @import("coordinates.zig");
    const root = coords.unwrap(raw);
    if (!is(root, "assemble")) return error.ExpectedAssembly;
    var result = Assembly{ .a = a };
    if (coords.is(raw, "project")) if (values.field(raw, "levels")) |levels| {
        if (levels != .list) return error.ExpectedNamedLevel;
        for (levels.list) |l| _ = try result.register(l);
    };
    try result.add(root, &.{"objects"}, .{ 0, 0, 0 }, 0);
    if (result.levels.items.len == 0) try result.levels.append(a, .{ .name = "Ground", .elevation = 0 });
    std.mem.sort(values.Level, result.levels.items, {}, struct {
        fn lt(_: void, x: values.Level, y: values.Level) bool {
            if (x.elevation == y.elevation) return std.mem.lessThan(u8, x.name, y.name);
            return x.elevation < y.elevation;
        }
    }.lt);
    return result;
}
pub fn check(arena: Alloc, root: Value) !void {
    _ = try resolve(arena, root);
}

test "layer depths drive shell, deck and hosted wall checks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: Text = "";
    const skin = try values.call(a, .{ .builtin = "layer" }, &.{ .{ .text = "Lining" }, .{ .length = 0.01 } }, &.{}, &msg);
    const core = try values.call(a, .{ .builtin = "layer" }, &.{ .{ .text = "Core" }, .{ .length = 0.14 } }, &.{}, &msg);
    const stack = try values.call(a, .{ .builtin = "layers" }, &.{ .{ .text = "Panel" }, .{ .list = &.{ skin, core } } }, &.{}, &msg);
    const rect = try values.call(a, .{ .builtin = "rect" }, &.{ .{ .length = 5 }, .{ .length = 3 } }, &.{}, &msg);
    const levels = [_]values.Field{
        .{ .name = "from", .value = .{ .level = .{ .name = "Ground", .elevation = 0 } } },
        .{ .name = "to", .value = .{ .level = .{ .name = "First", .elevation = 3 } } },
    };
    const walls = try values.call(a, .{ .builtin = "walls" }, &.{ rect, stack }, &levels, &msg);
    const deck = try values.call(a, .{ .builtin = "floor" }, &.{ walls, stack }, &.{}, &msg);
    var result = Assembly{ .a = a };
    try result.add(deck, &.{"wing"}, .{ 0, 0, 0 }, 0);
    try std.testing.expectEqual(4, result.walls.items.len);
    const block = result.shells.items[0];
    try std.testing.expectApproxEqAbs(0.15, block.floor.?, 1e-12);
    for (result.walls.items) |wall| {
        try std.testing.expectEqual(block.floor.?, wall.width);
        try std.testing.expect(wall.layers.?.items.ptr == block.floor_layers.?.items.ptr);
        try std.testing.expect(wall.material == null);
    }
    const start = Value{ .tuple = &.{ .{ .length = 0 }, .{ .length = 0 } } };
    const end = Value{ .tuple = &.{ .{ .length = 4 }, .{ .length = 0 } } };
    const height = values.Field{ .name = "height", .value = .{ .length = 3 } };
    const standalone = try values.call(a, .{ .builtin = "wall" }, &.{ start, end, stack }, &.{height}, &msg);
    const window = try values.call(a, .{ .builtin = "window" }, &.{.{ .length = 1 }}, &.{.{ .name = "frame_depth", .value = .{ .length = 0.16 } }}, &msg);
    const placed = try values.call(a, .{ .builtin = "at" }, &.{ window, .{ .length = 1 } }, &.{}, &msg);
    const schedule = Value{ .map = &.{.{ .name = "W01", .value = placed }} };
    const hosted = try values.call(a, .{ .builtin = "host" }, &.{ standalone, schedule }, &.{}, &msg);
    try std.testing.expectError(error.InvalidWindowFrame, result.add(hosted, &.{"front"}, .{ 0, 0, 0 }, 0));
    const plain = try values.call(a, .{ .builtin = "wall" }, &.{ start, end, .{ .length = 0.2 } }, &.{ height, .{ .name = "material", .value = .{ .text = "Core" } } }, &msg);
    try result.add(plain, &.{"back"}, .{ 0, 0, 0 }, 0);
    try std.testing.expectEqualStrings("Core", result.walls.items[4].material.?.name);
    try std.testing.expect(result.walls.items[4].layers == null);
}

test "tube catalog rejects a collapsed void and distinguishes different sections" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: Text = "";
    const rhs = try values.call(a, .{ .builtin = "rhs" }, &.{ .{ .length = 0.08 }, .{ .length = 0.12 } }, &.{.{ .name = "wall", .value = .{ .length = 0.004 } }}, &msg);
    const chs = try values.call(a, .{ .builtin = "chs" }, &.{.{ .length = 0.06 }}, &.{.{ .name = "wall", .value = .{ .length = 0.003 } }}, &msg);
    const invalid = try values.call(a, .{ .builtin = "chs" }, &.{.{ .length = 0.06 }}, &.{.{ .name = "wall", .value = .{ .length = 0.03 } }}, &msg);
    var assembly = Assembly{ .a = a };
    for ([_]Value{ rhs, chs, invalid }, 0..) |profile, i| {
        const extrusion = try values.call(a, .{ .builtin = "extrude" }, &.{ profile, .{ .length = 3 } }, &.{}, &msg);
        const member = try values.call(a, .{ .builtin = "part" }, &.{.{ .text = "shared" }}, &.{
            .{ .name = "kind", .value = .{ .symbol = "member" } },
            .{ .name = "role", .value = .{ .symbol = "mullion" } },
            .{ .name = "material", .value = .{ .text = "steel" } },
            .{ .name = "body", .value = extrusion },
        }, &msg);
        const added = assembly.add(member, &.{ "objects", "post" }, .{ 0, 0, 0 }, 0);
        switch (i) {
            0 => try added,
            1 => try std.testing.expectError(error.ConflictingPartDefinition, added),
            else => try std.testing.expectError(error.CollapsedTube, added),
        }
    }
}
