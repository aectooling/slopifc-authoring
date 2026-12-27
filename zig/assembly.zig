//! SDK-free assembly validation shared by the editor and native IFC writer.
const std = @import("std");
const diagnostic = @import("diagnostic.zig");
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

fn mm(metres_value: f64) f64 {
    return @round(metres_value * 1e9) / 1e6;
}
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
    products: usize = 0,
    sources: ?*diagnostic.Products = null,
    diag: ?*diagnostic.Diagnostic = null,
    current: Value = .{ .boolean = false },
    current_path: Path = &.{},
    codes: std.StringHashMapUnmanaged(usize) = .empty,
    levels: List(values.Level) = .empty,
    on: ?Text = null,
    fn site(self: *Assembly, v: Value, path: Path) void {
        if (v == .record) self.current = v;
        self.current_path = path;
    }

    fn reject(self: *Assembly, err: anyerror, comptime format: Text, args: anytype) anyerror {
        if (self.diag) |d| d.fail(self.a, self.current, self.current_path, format, args) catch return error.OutOfMemory;
        return err;
    }

    // A hosted opening and its filling are distinct IfcProducts at the same path.
    fn product(self: *Assembly, v: Value, path: Path, count: usize) !void {
        self.site(v, path);
        if (self.products + count > 1_000_000) return error.ProductLimit;
        self.products += count;
        if (self.sources) |sources| if (v.record.at) |span| {
            try sources.put(self.a, try diagnostic.displayName(self.a, path), span);
        };
    }

    fn register(self: *Assembly, v: Value) !values.Level {
        if (v != .level or v.level.name.len == 0 or !std.math.isFinite(v.level.elevation)) return error.ExpectedNamedLevel;
        const l = v.level;
        const z = l.base orelse l.elevation;
        for (self.levels.items) |prev| if (eq(l.name, prev.name)) {
            if (@abs(prev.elevation - z) > 1e-8) return self.reject(error.ConflictingLevel, "level '{s}' is at {d} m, previously {d} m. Use one elevation per name.", .{ l.name, z, prev.elevation });
            return l;
        };
        if (self.levels.items.len >= 512) return error.LevelLimit;
        try self.levels.append(self.a, .{ .name = l.name, .elevation = z });
        return l;
    }

    fn addShell(self: *Assembly, v: Value, path: Path, at: XYZ) !void {
        const block = try shell.Shell.parse(self.a, &self.catalog, v, path, at);
        var walls = v;
        while (!is(walls, "walls")) : (walls = try arg(walls, "0")) {
            if (is(walls, "floor") or is(walls, "roof"))
                try self.product(walls, try child(self.a, path, walls.record.name), 1);
        }
        self.site(walls, path);
        if (self.shells.items.len > 0) {
            const previous = self.shells.items[0];
            if (!values.eq(previous.lower.name, block.lower.name) or !values.eq(previous.upper.name, block.upper.name) or previous.lower.elevation != block.lower.elevation or previous.upper.elevation != block.upper.elevation) return self.reject(error.InconsistentLevels, "shell uses {s} ({d} m) to {s} ({d} m). All shells must use {s} ({d} m) to {s} ({d} m).", .{ block.lower.name, block.lower.elevation, block.upper.name, block.upper.elevation, previous.lower.name, previous.lower.elevation, previous.upper.name, previous.upper.elevation });
        }
        if (block.lower.base != null or block.upper.base != null) return self.reject(error.ExpectedNamedLevel, "shell offsets are unsupported. Use two named levels without offsets.", .{});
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
            try self.product(walls, side_path, 1);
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
        const capacity = (1_000_000 - self.products) / 2;
        if (entries.len > capacity) {
            const excess = entries[capacity];
            self.site(excess.value, try child(self.a, path, excess.name));
            return error.ProductLimit;
        }
        const lights = try self.a.alloc(Light, entries.len);
        for (entries, 0..) |entry, i| {
            const light_path = try child(self.a, path, entry.name);
            self.site(entry.value, light_path);
            if (!is(entry.value, "at")) return error.ExpectedDoorOrWindow;
            try expect(entry.value, "at", 2);
            const station = try dim(entry.value, "1");
            const win = try arg(entry.value, "0");
            const door = is(win, "door");
            if (!door and !is(win, "window")) return error.ExpectedDoorOrWindow;
            self.site(win, light_path);
            for (win.record.fields) |f| {
                if (eq(f.name, "0") or eq(f.name, "height") or eq(f.name, "frame_width") or eq(f.name, "frame_depth")) continue;
                if (!door and (eq(f.name, "panes") or eq(f.name, "sill"))) continue;
                return self.reject(error.UnknownOpeningArgument, "unknown {s} argument '{s}'. Use width, height, frame_width or frame_depth{s}.", .{ win.record.name, f.name, if (door) @as(Text, "") else ", or sill and panes" });
            }
            const w = try size(win, "0");
            const h = if (values.field(win, "height") != null) try size(win, "height") else if (door) @as(f64, 2.1) else @as(f64, 1.4);
            const sill = if (values.field(win, "sill") != null) try dim(win, "sill") else if (door) @as(f64, 0) else @as(f64, 0.9);
            const n = if (values.field(win, "panes") != null) try number(win, "panes") else @as(f64, 1);
            const bar = if (values.field(win, "frame_width") != null) try size(win, "frame_width") else @min(0.05, w / (2 * (n + 1)), h / 4);
            const frame = if (values.field(win, "frame_depth") != null) try size(win, "frame_depth") else @min(0.08, width);
            if (n < 1 or n > 64 or @trunc(n) != n) return self.reject(error.InvalidWindowFrame, "panes is {d}. Use an integer from 1 to 64.", .{n});
            if (bar * (n + 1) >= w or 2 * bar >= h) return self.reject(error.InvalidWindowFrame, "frame width {d} mm must be below {d} mm for {d} panes.", .{ mm(bar), mm(@min(w / (n + 1), h / 2)), n });
            if (frame > width + 1e-9) return self.reject(error.InvalidWindowFrame, "frame depth {d} mm exceeds the wall thickness of {d} mm.", .{ mm(frame), mm(width) });
            if (station < inset - 1e-9 or station + w > length - inset + 1e-9) {
                self.site(entry.value, light_path);
                return self.reject(error.OpeningOutsideWall, "{s} spans {d} to {d} mm. Keep both jambs between {d} and {d} mm.", .{ win.record.name, mm(station), mm(station + w), mm(inset), mm(length - inset) });
            }
            if (sill < 0) return self.reject(error.OpeningOutsideWall, "sill {d} mm is below the wall base. Use at least 0 mm.", .{mm(sill)});
            if (sill + h > height + 1e-9) return self.reject(error.OpeningOutsideWall, "{s} head {d} m is {d} mm above the wall top {d} m.", .{ win.record.name, mm(sill + h) / 1000, mm(sill + h - height), mm(height) / 1000 });
            for (lights[0..i]) |other| {
                const dx = @min(station + w, other.station + other.width) - @max(station, other.station);
                const dy = @min(sill + h, other.sill + other.height) - @max(sill, other.sill);
                if (dx > 1e-9 and dy > 1e-9) {
                    self.site(entry.value, light_path);
                    return self.reject(error.OverlappingWindows, "{s} and {s} overlap by {d} mm horizontally. Separate their interiors.", .{ other.path[other.path.len - 1], entry.name, mm(dx) });
                }
            }
            try self.product(win, light_path, 2);
            lights[i] = .{ .path = light_path, .station = station, .sill = sill, .width = w, .height = h, .bar = bar, .depth = frame, .panes = @intFromFloat(n), .door = door };
        }
        return lights;
    }
    fn add(self: *Assembly, v: Value, path: Path, at: XYZ, depth: usize) anyerror!void {
        return self.visit(v, path, .{ .origin = at }, depth);
    }
    fn visit(self: *Assembly, v: Value, path: Path, pose: Frame, depth: usize) anyerror!void {
        const at = pose.origin;
        self.site(v, path);
        if (depth > 64) return error.ComponentDepth;
        for (at) |coordinate| if (!std.math.isFinite(coordinate)) return error.InvalidPlacement;
        if (is(v, "assemble")) {
            for (v.record.fields) |entry| {
                self.site(v, path);
                try self.visit(entry.value, try child(self.a, path, entry.name), pose, depth + 1);
            }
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
            const entry = try self.codes.getOrPut(self.a, p.code);
            if (!entry.found_existing) {
                entry.value_ptr.* = self.defs.items.len;
                try self.defs.append(self.a, .{ .part = p });
            }
            const def = &self.defs.items[entry.value_ptr.*];
            if (entry.found_existing and !p.same(def.part)) {
                const other = try diagnostic.displayName(self.a, diagnostic.keys(def.instances.items[0].path));
                if (p.height != def.part.height) return self.reject(error.ConflictingPartDefinition, "part '{s}' is {d} mm long, but {s} is {d} mm. Use different codes for different lengths.", .{ p.code, mm(p.height), other, mm(def.part.height) });
                if (!std.meta.eql(p.pose, def.part.pose)) return self.reject(error.ConflictingPartDefinition, "part '{s}' differs from {s} in local origin or direction. Place the same local body twice or use distinct codes.", .{ p.code, other });
                return self.reject(error.ConflictingPartDefinition, "part '{s}' differs from {s}. Reuse one section, role and material per code or choose another code.", .{ p.code, other });
            }
            try self.product(v, path, 1);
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
            self.site(wall, path);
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
            if (!(height > 0) or !std.math.isFinite(height)) return self.reject(error.InvalidWallHeight, "wall top {d} m must be above the base {d} m.", .{ z + height, z });
            const section = try self.catalog.resolve(self.a, try arg(wall, "2"), material);
            try self.product(wall, path, 1);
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
    return resolveWith(a, raw, null, null);
}

pub fn resolveWith(a: Alloc, raw: Value, diag: ?*diagnostic.Diagnostic, sources: ?*diagnostic.Products) !Assembly {
    var result = Assembly{ .a = a, .diag = diag, .sources = sources, .current = raw };
    if (diag) |d| d.message = "";
    build(&result, raw) catch |err| {
        if (diag) |d| if (d.message.len == 0 and err != error.OutOfMemory) {
            try diagnostic.explain(d, a, result.current, result.current_path, err);
        };
        return err;
    };
    return result;
}

fn build(result: *Assembly, raw: Value) !void {
    const coords = @import("coordinates.zig");
    const root = coords.unwrap(raw);
    if (!is(root, "assemble")) return error.ExpectedAssembly;
    if (coords.is(raw, "project")) if (values.field(raw, "levels")) |levels| {
        if (levels != .list) return error.ExpectedNamedLevel;
        for (levels.list) |l| _ = try result.register(l);
    };
    try result.add(root, &.{"objects"}, .{ 0, 0, 0 }, 0);
    if (result.products == 0) {
        result.site(root, &.{});
        return error.EmptyAssembly;
    }
    if (result.levels.items.len == 0) try result.levels.append(result.a, .{ .name = "Ground", .elevation = 0 });
    std.mem.sort(values.Level, result.levels.items, {}, struct {
        fn lt(_: void, x: values.Level, y: values.Level) bool {
            if (x.elevation == y.elevation) return std.mem.lessThan(u8, x.name, y.name);
            return x.elevation < y.elevation;
        }
    }.lt);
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
    try std.testing.expectEqual(5, result.products);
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

test "a group may still vanish after the millionth product" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var model = Assembly{ .a = arena.allocator(), .products = 999_999 };
    const wall = Value{ .record = .{ .name = "wall", .fields = &.{} } };
    try model.product(wall, &.{"last"}, 1);
    try model.add(.{ .record = .{ .name = "assemble", .fields = &.{} } }, &.{"empty"}, .{ 0, 0, 0 }, 0);
    try std.testing.expectEqual(1_000_000, model.products);
    try std.testing.expectError(error.ProductLimit, model.product(wall, &.{"extra"}, 1));
}
