//! Resolve immutable DSL values into products before starting an IFC transaction.
const std = @import("std");
const val = @import("value.zig");
const Value = val.Value;
const Field = val.Field;
const field = val.field;
const eq = val.eq;
const coords = @import("coordinates.zig");
const is = coords.is;
const layers = @import("layers.zig");
const Material = @import("material.zig").Material;
const kinds = @import("kinds.zig");
const roof = @import("roof.zig");
const f = @import("frames.zig");
const Frame = f.Frame;
const arg = f.arg;
const g = @import("geometry.zig");
const Path = g.Path;
const plan = @import("plan.zig");
const qto = @import("quantities.zig");
const eps = plan.eps;
const Point = plan.Point;
const Ring = plan.Ring;
const Alloc = std.mem.Allocator;
const Text = []const u8;
const List = std.ArrayList;
pub const Role = struct {
    predefined: Text,
    custom: ?Text = null,
    fn init(k: kinds.Kind, v: Value) !Role {
        const raw = if (field(v, "role") != null) try g.symbol(v, "role") else null;
        const predefined = k.role(raw);
        return .{ .predefined = predefined, .custom = if (eq(predefined, "USERDEFINED")) raw else null };
    }
};
pub const Definition = struct {
    key: Text,
    code: ?Text,
    content: Text,
    first: Path,
    class: Text,
    role: Role,
    material: ?Material,
    body: []const g.Solid,
    nominal_diameter: ?f64 = null,
    nominal_length: ?f64 = null,
};
pub const Host = struct {
    section: layers.Section,
    wall: ?plan.Wall = null,
    join_group: bool = false,
    ring: Ring = &.{},
    from: roof.Limit = .{},
    to: roof.Limit = .{},
    height: f64 = 0,
    lights: List(Light) = .empty,
};
pub const Opening = struct { host: *Product, width: f64 = 0, height: f64, depth: f64 = 0, ring: Ring = &.{}, section: ?g.Section = null };
pub const Joinery = struct {
    code: Text,
    content: [32]u8,
    members: List(*Product) = .empty,
};
pub const Product = struct {
    path: Path,
    source: Value,
    class: Text,
    pose: Frame,
    level: ?Text,
    parent: ?*Product = null,
    fill: ?*Product = null,
    building: ?*Building = null,
    role: Role = .{ .predefined = "NOTDEFINED" },
    definition: ?*Definition = null,
    joinery: ?*Joinery = null,
    host: ?*Host = null,
    opening: ?Opening = null,
    sets: []const Field = &.{},
    quantities: []const qto.Row = &.{},
    measurement_warning: ?Text = null,
    children: List(*Product) = .empty,
    /// The stages that build and remove it, by their place in the list.
    built: ?usize = null,
    removed: ?usize = null,
    /// Its entity in the file, once that is written.
    id: u64 = 0,
    pub fn name(p: *const Product, a: Alloc) !Text {
        return diagnostic.displayName(a, p.path);
    }
    /// A hosted door or window takes the mark of its opening, not the key "fill".
    pub fn mark(p: *const Product) Text {
        const path = if (p.fill) |opening| opening.path else p.path;
        return if (path.len == 0) "" else path[path.len - 1];
    }
    pub const Status = enum { NEW, EXISTING, DEMOLISH, TEMPORARY };
    pub fn stageStatus(p: *const Product) Status {
        if (p.built != null) return if (p.removed != null) .TEMPORARY else .NEW;
        return if (p.removed != null) .DEMOLISH else .EXISTING;
    }
};
/// The base it stands on, in the model. Its own levels count from there.
pub const Building = struct { name: Text, path: Path, pose: Frame, sets: []const Field = &.{}, quantities: []const qto.Row = &.{} };
pub const Storey = struct { name: Text, elevation: f64, building: ?*Building };
pub const Join = struct { a: *Product, b: *Product, first: ?usize, second: ?usize };
/// Flow runs from one product to the other through a port on each.
pub const Link = struct { from: *Product, to: *Product, medium: kinds.Medium };
pub const System = struct { name: Text, role: Role, source: Value, members: std.AutoArrayHashMapUnmanaged(*Product, void) = .empty };
pub const Stage = struct { name: Text, days: ?f64 = null, start: ?Text = null, finish: ?Text = null, built: List(*Product) = .empty, removed: List(*Product) = .empty };
pub const Revision = struct { label: Text, reason: ?Text, date: ?Text };
const constraints = @import("constraints.zig");
const Request = struct { v: Value, path: Path };
pub const Light = struct { field: Field, shift: Point = .{ 0, 0 }, cuts: List(*Cut) = .empty };
const Cut = struct {
    v: Value,
    path: Path,
    pose: Frame,
    targets: List(*Product) = .empty,

    // Fills are resolved after joins. Remember which openings already existed
    // at this call so a later host does not change an earlier cut.
    fn include(cut: *Cut, a: Alloc, products: []const *Product) !void {
        for (products) |p| {
            if (p.host == null and p.definition == null) continue;
            try cut.targets.append(a, p);
            if (p.host) |h| for (h.lights.items) |*light| try light.cuts.append(a, cut);
        }
    }
};
const Context = struct {
    pose: Frame = .{},
    on: ?val.Level = null,
    parent: ?*Product = null,
    fill: ?*Product = null,
    building: ?*Building = null,
    fn lift(c: Context) f64 {
        return if (c.building) |b| b.pose.origin[2] else 0;
    }
    fn world(c: Context) Frame {
        var pose = c.pose;
        if (c.on) |l| pose.origin[2] += l.elevation;
        return pose;
    }
};
/// Resizing a single occurrence must use the same IFC type key as an
/// equivalent part authored directly at the solved size.
pub fn partContent(a: Alloc, name: Text, role: Role, mat: ?Material, body: []const g.Solid, diameter: ?f64, length: ?f64) !Text {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    hash(&h, .{ name, role, if (mat) |material| material.name else @as(Text, ""), body }, false);
    if (diameter != null or length != null) hash(&h, .{ diameter, length }, false);
    return a.dupe(u8, &std.fmt.bytesToHex(h.finalResult(), .lower));
}
// Use the plan resolution for lengths, but preserve axis and angle precision.
// Rounding a unit vector like a length could displace a long member by millimetres.
fn hash(h: *std.crypto.hash.sha2.Sha256, x: anytype, comptime angular: bool) void {
    const T = @TypeOf(x);
    switch (@typeInfo(T)) {
        .float => h.update(std.mem.asBytes(&@as(f64, @round(x / (if (angular) 1e-10 else eps)) + 0.0))),
        // The same bytes on every target, WebAssembly included.
        .int => h.update(std.mem.asBytes(&@as(if (@TypeOf(x) == usize) u64 else @TypeOf(x), x))),
        .@"enum", .bool => h.update(std.mem.asBytes(&x)),
        .pointer => {
            h.update(std.mem.asBytes(&@as(u64, x.len)));
            if (std.meta.Elem(T) == u8) h.update(x) else for (x) |item| hash(h, item, angular);
        },
        .array => for (x) |item| hash(h, item, angular),
        .optional => {
            hash(h, x != null, angular);
            if (x) |item| hash(h, item, angular);
        },
        .@"struct" => inline for (comptime std.meta.fieldNames(T)) |key| {
            const unitless = comptime (T == Frame and !eq(key, "origin")) or
                (T == g.Solid and (eq(key, "direction") or eq(key, "radians") or eq(key, "turn")));
            // What the first solids did not have counts only where it is used,
            // so every type they made keeps its GlobalId.
            const later = comptime (T == g.Solid and (eq(key, "mesh") or eq(key, "turn") or eq(key, "cuts"))) or
                ((T == g.Section or T == g.Disc) and eq(key, "at")) or
                (T == g.Section and eq(key, "stock"));
            if (!later or !unused(@field(x, key))) hash(h, @field(x, key), unitless);
        },
        .@"union" => {
            hash(h, std.meta.activeTag(x), angular);
            switch (x) {
                inline else => |item| hash(h, item, angular),
            }
        },
        else => @compileError(@typeName(T)),
    }
}
fn unused(x: anytype) bool {
    return switch (@typeInfo(@TypeOf(x))) {
        .optional => x == null,
        .float => x == 0,
        .pointer => x.len == 0,
        .array => x[0] == 0 and x[1] == 0,
        else => false,
    };
}
/// Compare the parts in their parent's frame. Installation marks, the order of
/// keys, the wall's orientation and the sill do not change the catalogue type.
fn joineryContent(a: Alloc, p: *const Product) ![32]u8 {
    const Sha = std.crypto.hash.sha2.Sha256;
    var h = Sha.init(.{});
    hash(&h, .{ p.class, p.role }, false);
    // Ratings affect the supplied unit. Reference, Status and other
    // occurrence annotations can legitimately differ between installations.
    if (eq(p.class, "IfcDoor") or eq(p.class, "IfcWindow")) {
        const common = if (eq(p.class, "IfcDoor")) "Pset_DoorCommon" else "Pset_WindowCommon";
        if (val.get(p.sets, common)) |props| {
            for ([_]Text{ "FireRating", "AcousticRating", "SecurityRating", "ThermalTransmittance", "SmokeStop", "SelfClosing", "GlazingAreaFraction", "Infiltration" }) |key| {
                const property = val.get(props.map, key) orelse continue;
                hash(&h, key, false);
                hash(&h, std.meta.activeTag(property), false);
                switch (property) {
                    inline .text, .boolean, .scalar, .length, .area, .volume, .angle => |v| hash(&h, v, false),
                    else => unreachable, // checked by properties()
                }
            }
        }
    }
    if (p.fill) |o| {
        const hole = o.opening.?;
        hash(&h, .{ hole.width, hole.height, hole.section }, false);
    }
    if (p.definition) |def| hash(&h, def.content, false);
    if (p.host) |host| {
        const material = if (host.section.material) |mat| mat.name else if (host.section.layers) |stack| stack.name else "";
        hash(&h, .{ host.ring, host.height, material }, false);
    }
    if (p.children.items.len > 0) {
        const parts = try a.alloc([32]u8, p.children.items.len);
        const local = p.pose.inverse();
        for (p.children.items, parts) |child, *digest| {
            var item = Sha.init(.{});
            hash(&item, local.compose(child.pose), false);
            item.update(&try joineryContent(a, child));
            digest.* = item.finalResult();
        }
        std.mem.sort([32]u8, parts, {}, struct {
            fn less(_: void, x: [32]u8, y: [32]u8) bool {
                return std.mem.order(u8, &x, &y) == .lt;
            }
        }.less);
        h.update(std.mem.sliceAsBytes(parts));
    }
    return h.finalResult();
}
pub const Assembly = struct {
    a: Alloc,
    diag: *g.Diagnostic,
    levels: List(Storey) = .empty,
    buildings: List(*Building) = .empty,
    catalog: layers.Catalog = .{},
    products: List(*Product) = .empty,
    openings: std.StringHashMapUnmanaged(void) = .empty,
    defs: std.StringHashMapUnmanaged(*Definition) = .empty,
    joinery: std.StringArrayHashMapUnmanaged(*Joinery) = .empty,
    profiles: std.StringHashMapUnmanaged([32]u8) = .empty,
    joins: List(Join) = .empty,
    cuts: List(*Cut) = .empty,
    links: List(Link) = .empty,
    linked: std.AutoHashMapUnmanaged([2]*Product, void) = .empty,
    systems: std.StringArrayHashMapUnmanaged(*System) = .empty,
    rules: List(constraints.Rule) = .empty,
    plan: ?Request = null,
    stages: []Stage = &.{},
    revision: ?Revision = null,
    fn registerJoinery(m: *Assembly, p: *Product) !void {
        const content = try joineryContent(m.a, p);
        const code = if (field(p.source, "code")) |given| given.text else try std.fmt.allocPrint(m.a, "{s}-{s}", .{
            if (eq(p.class, "IfcDoor")) @as(Text, "D") else "W", std.fmt.bytesToHex(content[0..6].*, .upper),
        });
        const entry = try m.joinery.getOrPut(m.a, code);
        if (entry.found_existing) {
            const prev = entry.value_ptr.*;
            if (!std.mem.eql(u8, &prev.content, &content))
                return m.diag.fail(p.source, p.path, "catalogue code \"{s}\" has a different specification at {s}. Use separate codes", .{ code, try prev.members.items[0].name(m.a) });
        } else {
            const item = try m.a.create(Joinery);
            item.* = .{ .code = code, .content = content };
            entry.value_ptr.* = item;
        }
        const item = entry.value_ptr.*;
        try item.members.append(m.a, p);
        p.joinery = item;
    }
    fn keyed(m: *Assembly, v: Value, path: Path, entry: Field) !Path {
        const key = try std.mem.concat(m.a, Text, &.{ path, &.{entry.name} });
        var count: usize = path.len;
        for (key) |part_key| {
            count += try std.unicode.utf8CountCodepoints(part_key);
            for (part_key) |ch| count += @intFromBool(ch == '/' or ch == '~');
        }
        if (entry.name.len != 0 and count <= 255) return key;
        const err = if (entry.name.len == 0)
            m.diag.fail(v, path, "a product key cannot be empty", .{})
        else
            m.diag.fail(v, path, "the product path has {d} characters. Shorten it to at most 255", .{count});
        if (entry.key_at) |at| m.diag.out.locate(m.a, at.*);
        return err;
    }
    fn openingPath(m: *Assembly, v: Value, path: Path, entry: Field) !Path {
        const key = try m.keyed(v, path, entry);
        const name = try diagnostic.displayName(m.a, key);
        if ((try m.openings.getOrPut(m.a, name)).found_existing) {
            const err = m.diag.fail(v, key, "duplicate opening key. Give each cut or opening on this product a different key", .{});
            if (entry.key_at) |at| m.diag.out.locate(m.a, at.*);
            return err;
        }
        return key;
    }
    fn register(m: *Assembly, v: Value, building: ?*Building) !val.Level {
        if (v != .level or v.level.name.len == 0) return error.ExpectedNamedLevel;
        const l = v.level;
        const z = l.base orelse l.elevation;
        for (m.levels.items) |prev| if (prev.building == building and eq(l.name, prev.name)) {
            if (@abs(z - prev.elevation) > eps) {
                m.diag.note = try std.fmt.allocPrint(m.a, "level \"{s}\" is at {d} m here but {d} m earlier, and each level name needs one consistent elevation", .{ l.name, g.metres(z), g.metres(prev.elevation) });
                return error.ConflictingLevel;
            }
            return l;
        };
        try m.levels.append(m.a, .{ .name = l.name, .elevation = z, .building = building });
        return l;
    }
    /// Name the material or layers that two products define differently.
    fn clash(m: *Assembly, err: anyerror, dimension: ?Value) anyerror {
        const stack = err == error.ConflictingLayerSetDefinition;
        if (!stack and err != error.ConflictingMaterialDefinition) return err;
        const conflict = m.catalog.materials.conflict;
        const name = if (stack) field(dimension.?, "name").?.text else conflict.name;
        const where = for (m.products.items) |p| {
            if (uses(p, name, stack)) break try std.fmt.allocPrint(m.a, "on {s}", .{try p.name(m.a)});
        } else "earlier in this product";
        m.diag.note = if (stack)
            try std.fmt.allocPrint(m.a, "layers \"{s}\" already has different materials or thicknesses {s}. Share one definition or give this one its own name", .{ name, where })
        else
            try std.fmt.allocPrint(m.a, "material \"{s}\" already has a different {s} {s}. Share one definition or give this one its own name", .{ name, conflict.difference, where });
        return err;
    }
    fn uses(p: *const Product, name: Text, stack: bool) bool {
        const single = if (p.definition) |def| def.material else if (p.host) |h| h.section.material else null;
        if (single) |material| return !stack and eq(material.name, name);
        const set = (p.host orelse return false).section.layers orelse return false;
        if (stack) return eq(set.name, name);
        return for (set.items) |layer| {
            if (eq(layer.material.name, name)) break true;
        } else false;
    }
    fn constrain(m: *Assembly, v: Value, path: Path, c: Context, l: val.Level) !void {
        const noun = if (is(v, "wall") or is(v, "walls")) "wall" else "product";
        if (f.norm(f.sub(c.pose.z, f.Z)) > 1e-10) return m.diag.fail(v, path, "{s} fixes this {s}'s height, but the frame around it tilts it", .{ l.name, noun });
        const up = c.pose.origin[2] - c.lift();
        if (@abs(up) > eps) return m.diag.fail(v, path, "{s} fixes this {s}'s height, but the move around it lifts it {d} mm", .{ l.name, noun, g.mm(up) });
    }
    fn add(m: *Assembly, v: Value, path: Path, c: Context, class: Text) !*Product {
        if (m.products.items.len >= 1_000_000) return m.diag.fail(v, path, "the model exceeds 1000000 products", .{});
        const p = try m.a.create(Product);
        p.* = .{ .source = v, .path = path, .class = class, .pose = c.world(), .level = if (c.on) |l| l.name else null, .parent = c.parent, .fill = c.fill, .building = c.building };
        try m.products.append(m.a, p);
        if (c.parent) |parent| try parent.children.append(m.a, p);
        return p;
    }
    fn registerStock(m: *Assembly, v: Value, path: Path, s: g.Solid) !void {
        if (s.section.stock) |name| {
            var digest = std.crypto.hash.sha2.Sha256.init(.{});
            hash(&digest, s.section, false);
            const shape = digest.finalResult();
            const entry = try m.profiles.getOrPut(m.a, name);
            if (entry.found_existing and !std.mem.eql(u8, entry.value_ptr, &shape))
                return m.diag.fail(v, path, "named_profile: \"{s}\" already describes another section. Use a different name for this shape", .{name});
            entry.value_ptr.* = shape;
        }
        for (s.cuts) |tool| try m.registerStock(v, path, tool);
    }
    fn part(m: *Assembly, v: Value, path: Path, c: Context) !void {
        const name = try g.symbol(v, "kind");
        const kind = kinds.find(name, false) orelse return m.diag.fail(v, path, "part: unknown kind :{s}. Choose a product class such as :member or :slab", .{name});
        const role = try Role.init(kind, v);
        const code = if (field(v, "0") != null) try g.label(v, "0") else if (field(v, "code") != null) try g.label(v, "code") else null;
        const mat = if (field(v, "material")) |raw| try Material.parse(raw) else null;
        if (mat) |material| m.catalog.materials.register(m.a, material) catch |err| return m.clash(err, null);
        const diameter = if (field(v, "nominal_diameter") != null) try g.size(v, "nominal_diameter") else null;
        const length = if (field(v, "nominal_length") != null) try g.size(v, "nominal_length") else null;
        const nominal = diameter != null or length != null;
        if (nominal and !eq(name, "fastener") and !eq(name, "reinforcing_bar"))
            return m.diag.fail(v, path, "part: nominal_diameter and nominal_length apply only to :fastener and :reinforcing_bar", .{});
        const raw = try arg(v, "body");
        const items: []const Value = if (raw == .list) raw.list else &.{raw};
        if (items.len == 0) return m.diag.fail(v, path, "part: body needs at least one solid", .{});
        const body = try m.a.alloc(g.Solid, items.len);
        for (items, body) |item, *solid| {
            solid.* = try g.Solid.parse(m.diag, path, item);
            try m.registerStock(item, path, solid.*);
        }
        const pose = body[0].pose;
        for (body) |*s| s.pose = pose.inverse().compose(s.pose);
        body[0].pose = .{};
        const content = try partContent(m.a, name, role, mat, body, diameter, length);
        const key = if (code) |id| try std.fmt.allocPrint(m.a, "code/{s}", .{id}) else content;
        const slot = try m.defs.getOrPut(m.a, key);
        if (slot.found_existing) {
            const prev = slot.value_ptr.*;
            if (!eq(prev.content, content)) {
                const first = try diagnostic.displayName(m.a, prev.first);
                const second = try diagnostic.displayName(m.a, path);
                for (0..@min(prev.body.len, body.len)) |i| {
                    const x = prev.body[i];
                    const y = body[i];
                    for ([_]f64{ x.section.width, x.section.depth, x.section.wall, x.depth }, [_]f64{ y.section.width, y.section.depth, y.section.wall, y.depth }, [_]Text{ "width ", "section depth ", "wall thickness ", "" }) |left, right, label| {
                        // Report the same hundredth of a millimetre used for type equality.
                        const lhs = @round(left / eps);
                        const rhs = @round(right / eps);
                        if (lhs == rhs) continue;
                        return m.diag.fail(v, &.{}, "part \"{s}\": {s} ({s}{d} mm) and {s} ({s}{d} mm) differ. Drop the code or use two.", .{ code.?, first, label, lhs / 100, second, label, rhs / 100 });
                    }
                }
                return m.diag.fail(v, &.{}, "part \"{s}\": {s} and {s} differ in geometry, kind, role, material or nominal dimensions. Drop the code or use two.", .{ code.?, first, second });
            }
        } else {
            const def = try m.a.create(Definition);
            def.* = .{ .key = key, .code = code, .content = content, .first = path, .class = kind.class, .role = role, .material = mat, .body = body, .nominal_diameter = diameter, .nominal_length = length };
            slot.value_ptr.* = def;
        }
        const p = try m.add(v, path, c, kind.class);
        p.definition = slot.value_ptr.*;
        p.role = role;
        p.pose = p.pose.compose(pose);
    }
    fn limit(m: *Assembly, v: Value, path: Path, key: Text, local: Frame, c: Context) !roof.Limit {
        const raw = try arg(v, key);
        if (raw == .level) return .{ .level = (try m.register(raw, c.building)).elevation + c.lift() };
        var result = roof.Limit{};
        // Resolve in the frame of the wall points, inheriting only the surrounding
        // storey. Share the level registry, but never emit these products or cuts.
        var value = Assembly{ .a = m.a, .diag = m.diag, .levels = m.levels };
        try value.visit(raw, &.{"roof"}, .{ .on = c.on, .building = c.building, .pose = .{ .origin = .{ 0, 0, c.lift() } } });
        if (value.rules.items.len != 0) try constraints.solve(&value);
        m.levels = value.levels;
        for (value.products.items) |p| {
            const def = p.definition orelse continue;
            if (!eq(def.class, "IfcSlab")) continue;
            try result.add(m.diag, path, p.source, def.body, local.inverse().compose(p.pose), eq(key, "from"), try p.name(m.a));
        }
        return result;
    }
    fn host(m: *Assembly, v: Value, path: Path, c: Context, points: ?[2]Point) !void {
        const wall = points != null;
        const slab = is(v, "slab");
        const space = is(v, "space");
        if (space and c.fill != null) return m.diag.fail(v, path, "a space cannot fill an opening. Use a physical product", .{});
        if (space and c.parent != null) return m.diag.fail(v, path, "a space belongs to a storey and cannot be a child of an aggregate", .{});
        const base = try arg(v, if (slab) "top" else "from");
        const level = if (base == .level) try m.register(base, c.building) else if (field(v, "to")) |t| if (t == .level) try m.register(t, c.building) else null else return error.ExpectedNamedLevel;
        if (level orelse c.on) |l| try m.constrain(v, path, c, l) else if (@abs(c.pose.origin[2] - c.lift()) > eps or f.norm(f.sub(c.pose.z, f.Z)) > eps) return m.diag.fail(v, path, "move a roof-trimmed wall in plan only", .{});
        const section = if (space) layers.Section{ .thickness = 0 } else blk: {
            const dimension = try arg(v, if (is(v, "wall")) "2" else "1");
            break :blk m.catalog.resolve(m.a, dimension, field(v, "material")) catch |err| return m.clash(err, dimension);
        };
        const p = try m.add(v, path, c, if (wall) "IfcWall" else if (slab) "IfcSlab" else "IfcSpace");
        if (level) |l| p.level = l.name;
        const b = try m.a.create(Host);
        p.host = b;
        b.* = .{ .section = section };
        var local = Frame{};
        if (points) |ends| {
            const a = c.pose.pointAt(.{ ends[0][0], ends[0][1], 0 });
            const z = c.pose.pointAt(.{ ends[1][0], ends[1][1], 0 });
            b.wall = try plan.Wall.init(a[0..2].*, z[0..2].*, section.thickness, try m.lineOf(v, path, section.thickness));
            const axis = b.wall.?.axis;
            p.pose = .{ .origin = a, .x = .{ axis[0], axis[1], 0 } };
            local = c.pose.inverse().compose(p.pose);
        } else {
            b.ring = try g.hostOutline(m.diag, try arg(v, "0"), path);
            p.pose = c.pose;
            if (space) _ = try g.label(v, "1");
        }
        if (slab) {
            b.height = section.thickness;
            p.pose.origin[2] = level.?.elevation + c.lift() - b.height;
        } else {
            b.from = try m.limit(v, path, "from", local, c);
            b.to = try m.limit(v, path, "to", local, c);
        }
    }
    /// The right face of a wall, measured from its line toward the left.
    fn lineOf(m: *Assembly, v: Value, path: Path, thickness: f64) !f64 {
        const line = field(v, "line") orelse return -thickness / 2;
        if (line == .symbol) {
            if (eq(line.symbol, "outside")) return 0;
            if (eq(line.symbol, "middle")) return -thickness / 2;
            if (eq(line.symbol, "inside")) return -thickness;
        }
        if (line == .length) {
            if (line.length >= -eps and line.length <= thickness + eps) return -line.length;
            return m.diag.fail(v, path, "line: {d} mm from the outside is beyond this wall, which is {d} mm thick", .{ g.mm(line.length), g.mm(thickness) });
        }
        return m.diag.fail(v, path, "line: is :outside, :middle, :inside or a distance from the outside face", .{});
    }
    fn connect(m: *Assembly, v: Value, path: Path, start: usize) !void {
        const list = m.products.items;
        var corners: List(Join) = .empty;
        for (list[start..], start..) |p, i| {
            const a = if ((p.host orelse continue).wall) |*wall| wall else continue;
            p.host.?.join_group = true;
            for (list[i + 1 ..], i + 1..) |q, j| {
                const b = if ((q.host orelse continue).wall) |*wall| wall else continue;
                const contact = plan.contact(a.*, b.*);
                if (contact == .none) continue;
                const x_host = p.host.?;
                const y_host = q.host.?;
                if (try x_host.to.extent(m.a, a.*, true) <= try y_host.from.extent(m.a, b.*, false) + eps or
                    try y_host.to.extent(m.a, b.*, true) <= try x_host.from.extent(m.a, a.*, false) + eps) continue;
                switch (contact) {
                    .none => unreachable,
                    .overlap => return m.diag.fail(v, path, "join: {s} and {s} overlap. Separate parallel walls or end a T on the other wall's line.", .{ try p.name(m.a), try q.name(m.a) }),
                    .crossing => |pt| return m.diag.fail(v, path, "join: {s} and {s} cross at ({d} m, {d} m). End one of them there.", .{ try p.name(m.a), try q.name(m.a), g.metres(pt[0]), g.metres(pt[1]) }),
                    .penetration => |hit| {
                        const x = try p.name(m.a);
                        const y = try q.name(m.a);
                        return m.diag.fail(v, path, "join: {s} ends {d} mm inside {s}. End it on {s}'s line or at its face.", .{ if (hit.first) x else y, g.mm(hit.depth), if (hit.first) y else x, if (hit.first) y else x });
                    },
                    .connection => |hit| {
                        if (hit.a != null and hit.b != null) {
                            try corners.append(m.a, .{ .a = p, .b = q, .first = hit.a, .second = hit.b });
                            continue;
                        }
                        const w, const k, const n = if (hit.a) |k| .{ a, k, j } else .{ b, hit.b.?, i };
                        if (w.ends[k].neighbour) |other| return m.diag.fail(v, path, "join: {s} ends on {s} and on {s}. Shift one of them.", .{ try (if (n == j) p else q).name(m.a), try list[other].name(m.a), try list[n].name(m.a) });
                        w.ends[k] = hit.stop;
                        w.ends[k].neighbour = n;
                        try m.joins.append(m.a, .{ .a = p, .b = q, .first = hit.a, .second = hit.b });
                    },
                }
            }
        }
        // Walls that end on one point are cut together.
        var at: std.AutoHashMapUnmanaged(*Product, usize) = .empty;
        for (list[start..], start..) |p, i| if (p.host != null) try at.put(m.a, p, i);
        for (corners.items, 0..) |first, begin| {
            if (first.a == first.b) continue;
            var ends: List(plan.Arm) = .empty;
            var owners: List(*Product) = .empty;
            var pairs: List(Join) = .empty;
            var grown = true;
            while (grown) {
                grown = false;
                for (corners.items[begin..]) |*pair| {
                    if (pair.a == pair.b) continue;
                    const x = plan.Arm{ .wall = &pair.a.host.?.wall.?, .end = pair.first.? };
                    const y = plan.Arm{ .wall = &pair.b.host.?.wall.?, .end = pair.second.? };
                    var has = [_]bool{ false, false };
                    for (ends.items) |e| {
                        has[0] = has[0] or (e.wall == x.wall and e.end == x.end);
                        has[1] = has[1] or (e.wall == y.wall and e.end == y.end);
                    }
                    if (ends.items.len > 0 and !has[0] and !has[1]) continue;
                    for ([_]plan.Arm{ x, y }, [_]*Product{ pair.a, pair.b }, has) |e, owner, known| if (!known) {
                        try ends.append(m.a, e);
                        try owners.append(m.a, owner);
                    };
                    try pairs.append(m.a, pair.*);
                    // Taken: a pair of one product with itself is passed over.
                    pair.b = pair.a;
                    grown = true;
                }
            }
            try m.joint(v, path, ends.items, owners.items, pairs.items, &at);
        }
    }
    fn joint(m: *Assembly, v: Value, path: Path, ends: []plan.Arm, owners: []const *Product, pairs: []const Join, at: *const std.AutoHashMapUnmanaged(*Product, usize)) !void {
        const w = ends[0].wall;
        const pt = if (ends[0].end == 0) w.a else w.b;
        // Ends that stop at a wall passing by are cut already.
        var stopped: usize = 0;
        for (ends) |e| stopped += @intFromBool(e.wall.ends[e.end].neighbour != null);
        if (stopped > 0) {
            if (stopped == ends.len and ends.len == 2) {
                const n = ends[0].wall.ends[ends[0].end].neighbour.?;
                const passing = m.products.items[n];
                const u = passing.host.?.wall.?.axis;
                if (ends[1].wall.ends[ends[1].end].neighbour == n and plan.cross(u, ends[0].out()) * plan.cross(u, ends[1].out()) < 0) return;
            }
            return m.diag.fail(v, path, "join: {s} and {s} meet at ({d} m, {d} m) on the side of a wall that passes by. End that wall there and start another, so that all of them end on one point.", .{ try owners[0].name(m.a), try owners[1].name(m.a), g.metres(pt[0]), g.metres(pt[1]) });
        }
        // Walls above each other share a direction and one cut.
        var arms: List(plan.Arm) = .empty;
        const slot = try m.a.alloc(usize, ends.len);
        for (ends, slot, owners) |e, *k, owner| k.* = for (arms.items, 0..) |o, n| {
            if (!e.same(o)) continue;
            if (!e.alike(o)) return m.diag.fail(v, path, "join: {s} leaves ({d} m, {d} m) the same way as another wall of another thickness or line. Give both the same.", .{ try owner.name(m.a), g.metres(pt[0]), g.metres(pt[1]) });
            break n;
        } else blk: {
            try arms.append(m.a, e);
            break :blk arms.items.len - 1;
        };
        for (owners, ends, slot, 0..) |p, e, k, i| for (owners[i + 1 ..], ends[i + 1 ..], slot[i + 1 ..]) |q, o, n| {
            if (k == n) continue;
            for (pairs) |x| {
                if ((x.a == p and x.first.? == e.end and x.b == q and x.second.? == o.end) or (x.a == q and x.first.? == o.end and x.b == p and x.second.? == e.end)) break;
            } else return m.diag.fail(v, path, "join: {s} and {s} end on ({d} m, {d} m) at different heights, but another wall there passes both. Divide it at the level between them.", .{ try p.name(m.a), try q.name(m.a), g.metres(pt[0]), g.metres(pt[1]) });
        };
        plan.meet(arms.items) catch return m.diag.fail(v, path, "join: at ({d} m, {d} m) an edge of the branch meets the step between the wall faces. Align the faces with line: or change the angle.", .{ g.metres(pt[0]), g.metres(pt[1]) });
        for (ends, slot) |e, k| {
            const arm = arms.items[k];
            const own = &e.wall.ends[e.end];
            const one = arm.wall.ends[arm.end];
            // The other wall may run the opposite way.
            const turned = e.end != arm.end;
            const reach = one.station - (if (arm.end == 0) 0 else arm.wall.length);
            own.* = .{
                .station = (if (e.end == 0) 0 else e.wall.length) + (if (turned) -reach else reach),
                .slopes = if (turned) .{ one.slopes[1], one.slopes[0] } else one.slopes,
            };
            const next = for (slot, 0..) |s, n| {
                if (s == arm.next) break n;
            } else unreachable;
            own.neighbour = at.get(owners[next]);
        }
        for (pairs) |pair| {
            var k = [_]usize{ 0, 0 };
            for (owners, ends, slot) |o, e, s| {
                if (o == pair.a and e.end == pair.first.?) k[0] = s;
                if (o == pair.b and e.end == pair.second.?) k[1] = s;
            }
            const x = arms.items[k[0]];
            const y = arms.items[k[1]];
            if (x.next != k[1] and y.next != k[0] and !(x.through and y.through)) continue;
            try m.joins.append(m.a, pair);
        }
    }
    fn visit(m: *Assembly, input: Value, path: Path, context: Context) anyerror!void {
        var v = input;
        var c = context;
        if (val.emptyGroup(v)) return;
        while (is(v, "place") or is(v, "move")) {
            if (field(v, "on")) |raw| {
                const l = m.register(raw, c.building) catch |err| return m.diag.explain(v, path, err);
                try m.constrain(v, path, c, l);
                c.on = l;
            }
            c.pose = c.pose.compose(f.placement(v) catch |err| return m.diag.explain(v, path, err));
            if (field(v, "on") != null and field(v, "turn") != null and f.norm(f.sub((try f.target(v)).z, f.Z)) > 1e-10)
                return m.diag.fail(v, path, "{s} fixes this product's height. Its placement cannot tilt it", .{c.on.?.name});
            v = try arg(v, "0");
        }
        m.walk(v, path, c) catch |err| return m.diag.explain(v, path, err);
    }
    fn walk(m: *Assembly, v: Value, path: Path, c: Context) anyerror!void {
        const start = m.products.items.len;
        if (v == .map or is(v, "assemble")) {
            for (if (v == .map) v.map else v.record.fields) |entry| {
                const key = try m.keyed(v, path, entry);
                if (entry.value != .record and entry.value != .map) return m.diag.fail(v, key, "expected a part, wall, slab, space or group of products", .{});
                try m.visit(entry.value, key, c);
            }
        } else if (is(v, "part")) try m.part(v, path, c) else if (is(v, "aggregate")) {
            const name = try g.symbol(v, "1");
            const kind = kinds.find(name, true) orelse return m.diag.fail(v, path, "aggregate: unknown parent kind :{s}", .{name});
            if (field(v, "code")) |code| {
                if (!eq(kind.class, "IfcDoor") and !eq(kind.class, "IfcWindow")) return m.diag.fail(v, path, "aggregate: code: applies only to doors and windows", .{});
                if (code != .text or std.mem.trim(u8, code.text, " \t\r\n").len == 0 or try std.unicode.utf8CountCodepoints(code.text) > 255)
                    return m.diag.fail(v, path, "aggregate: use a nonempty catalogue code of at most 255 characters", .{});
            }
            var ancestor = c.parent;
            while (ancestor) |parent| : (ancestor = parent.parent) {
                if (parent.path.len != path.len) break;
                if (eq(parent.class, kind.class)) return m.diag.fail(parent.source, path, "duplicate aggregate :{s} at the same key. Give the inner aggregate its own key", .{name});
            }
            const p = try m.add(v, path, c, kind.class);
            p.role = try Role.init(kind, v);
            var next = c;
            next.parent = p;
            next.fill = null;
            try m.visit(try arg(v, "0"), path, next);
            if (p.children.items.len == 0) {
                _ = m.products.pop();
                if (p.parent) |parent| _ = parent.children.pop();
            }
        } else if (is(v, "building")) {
            const name = try g.label(v, "1");
            if (c.building) |outer| return m.diag.fail(v, path, "building \"{s}\" stands inside building \"{s}\". Put them side by side", .{ name, outer.name });
            if (c.parent != null or c.fill != null) return m.diag.fail(v, path, "building \"{s}\" is part of another product. A building stands on the site", .{name});
            const b = try m.a.create(Building);
            b.* = .{ .name = name, .path = path, .pose = c.world() };
            if (f.norm(f.sub(b.pose.z, f.Z)) > 1e-10) return m.diag.fail(v, path, "building \"{s}\" is tilted. Turn it about :z only", .{name});
            try m.buildings.append(m.a, b);
            try m.visit(try arg(v, "0"), path, .{ .pose = b.pose, .building = b });
            if (m.products.items.len == start) _ = m.buildings.pop();
        } else if (is(v, "quantities")) {
            const first = m.buildings.items.len;
            try m.visit(try arg(v, "component"), path, c);
            const rows = try qto.declared(m.diag, v, path);
            var owners = m.buildings.items.len - first;
            for (m.products.items[start..]) |p| {
                if (p.parent == c.parent and p.building == c.building) owners += 1;
            }
            if (owners > 1) return m.diag.fail(v, path, "quantities: choose one product, aggregate or building. Apply quantities to each member explicitly for a per-item amount", .{});
            for (m.products.items[start..]) |p| if (p.parent == c.parent and p.building == c.building) {
                try qto.attach(m.diag, v, p, rows);
            };
            for (m.buildings.items[first..]) |b| try qto.attach(m.diag, v, b, rows);
        } else if (is(v, "properties")) {
            const first = m.buildings.items.len;
            try m.visit(try arg(v, "material"), path, c);
            const name = try arg(v, "name");
            const fields = try arg(v, "fields");
            if (fields != .map or name != .text or name.text.len == 0 or fields.map.len == 0) return m.diag.fail(v, path, "properties: supply a name and a nonempty map", .{});
            if (std.ascii.startsWithIgnoreCase(name.text, "Qto_")) return m.diag.fail(v, path, "properties: use quantities for {s} and give each measure its units", .{name.text});
            for (fields.map) |item| switch (item.value) {
                .text, .boolean, .scalar, .length, .area, .volume, .angle => {},
                else => return m.diag.fail(v, path, "properties: {s} is a {s}. Use text, true or false, a number, a length, an area, a volume or an angle.", .{ item.name, @tagName(item.value) }),
            };
            var msg: Text = "";
            for (m.products.items[start..]) |p| if (p.parent == c.parent and p.building == c.building) {
                try qto.checkProperty(m.diag, v, p, name.text);
                p.sets = (val.extendSet(m.a, p.sets, name, fields, &msg) catch return m.diag.fail(v, p.path, "properties: {s}", .{msg})).map;
            };
            // A building counts as itself alone, as an aggregate does.
            for (m.buildings.items[first..]) |b| {
                try qto.checkProperty(m.diag, v, b, name.text);
                b.sets = (val.extendSet(m.a, b.sets, name, fields, &msg) catch return m.diag.fail(v, b.path, "properties: {s}", .{msg})).map;
            }
        } else if (is(v, "cut")) {
            try m.visit(try arg(v, "0"), path, c);
            const request = try m.a.create(Cut);
            request.* = .{ .v = v, .path = path, .pose = c.world() };
            try request.include(m.a, m.products.items[start..]);
            try m.cuts.append(m.a, request);
        } else if (is(v, "join")) {
            const before = m.joins.items.len;
            try m.visit(try arg(v, "0"), path, c);
            // Recut the whole group, including any walls already joined inside it.
            if (m.joins.items.len > before) {
                m.joins.shrinkRetainingCapacity(before);
                for (m.products.items[start..]) |p| {
                    if ((p.host orelse continue).wall) |*w| w.ends = .{ .{ .station = 0 }, .{ .station = w.length } };
                }
            }
            try m.connect(v, path, start);
        } else if (v == .record and v.record.schema == null and val.known(v.record.name, val.constraint_calls)) {
            if (c.fill != null) return m.diag.fail(v, path, "Apply constraints to the opening on its wall, outside the fill.", .{});
            try m.visit(try arg(v, "0"), path, c);
            try m.rules.append(m.a, try constraints.Rule.read(m.diag, v, path));
        } else if (is(v, "feed")) {
            try m.visit(try arg(v, "0"), path, c);
            try m.feed(v, path, start);
        } else if (is(v, "system")) {
            try m.visit(try arg(v, "0"), path, c);
            try m.system(v, path, start);
        } else if (is(v, "stages")) {
            try m.visit(try arg(v, "0"), path, c);
            if (m.plan != null) return m.diag.fail(v, path, "stages: a model has one list of stages. Join the lists with <>", .{});
            m.plan = .{ .v = v, .path = path };
        } else if (is(v, "revision")) {
            try m.visit(try arg(v, "0"), path, c);
            if (m.revision != null) return m.diag.fail(v, path, "revision: a file is one issue. Name it once", .{});
            m.revision = .{ .label = try g.label(v, "1"), .reason = if (field(v, "reason")) |r| r.text else null, .date = if (field(v, "date")) |d| d.text else null };
        } else if (is(v, "wall")) try m.host(v, path, c, .{ try g.point(try arg(v, "0")), try g.point(try arg(v, "1")) }) else if (is(v, "walls")) {
            const around = try arg(v, "0");
            if (!val.isOutline(around)) return m.diag.fail(v, path, "walls: give a rect or a ring, or join individual walls", .{});
            const pts = try g.hostOutline(m.diag, around, path);
            for (pts, 0..) |p, i| try m.host(v, try m.keyed(v, path, .{ .name = try val.sideKey(m.a, around, i), .value = v }), c, .{ p, pts[(i + 1) % pts.len] });
            try m.connect(v, path, start);
        } else if (is(v, "slab") or is(v, "space")) try m.host(v, path, c, null) else if (is(v, "host")) {
            try m.visit(try arg(v, "0"), path, c);
            for (v.record.fields[1..], 1..) |item, i| {
                const single = i < v.record.positional;
                if (single and item.value == .list) {
                    // One map for each wall, in the order of the group.
                    var n: usize = 0;
                    for (m.products.items[start..]) |p| {
                        if (p.host == null or p.host.?.wall == null or p.path.len != path.len + 1) continue;
                        if (n < item.value.list.len) {
                            const maps = item.value.list[n];
                            if (maps != .map) return m.diag.fail(v, path, "host: the list holds a map of openings for each wall, {{}} for none", .{});
                            for (maps.map) |light| try p.host.?.lights.append(m.a, .{ .field = light });
                        }
                        n += 1;
                    }
                    if (n != item.value.list.len) return m.diag.fail(v, path, "host: the list has {d} maps and the group {d} walls. Give one for each, {{}} for none", .{ item.value.list.len, n });
                    continue;
                }
                if (item.value != .map) return m.diag.fail(v, path, "host: supply a map of openings for each wall", .{});
                for (m.products.items[start..]) |p| {
                    if (p.host == null or p.host.?.wall == null) continue;
                    if (single and p.path.len != path.len) continue;
                    if (!single and (p.path.len != path.len + 1 or !eq(p.path[path.len], item.name))) continue;
                    for (item.value.map) |light| try p.host.?.lights.append(m.a, .{ .field = light });
                    break;
                } else return m.diag.fail(v, path, "host: no wall with key {s}", .{item.name});
            }
        } else return m.diag.fail(v, path, "expected a part, wall, slab, space or group of products", .{});
    }

    /// Products below `base` whose next keys fit the pattern. `*` fits any one key.
    fn select(m: *Assembly, products: []const *Product, base: Path, pattern: Text) ![]const *Product {
        var keys: List(Text) = .empty;
        var parts = std.mem.splitScalar(u8, pattern, '/');
        while (parts.next()) |raw| {
            const tilde = try std.mem.replaceOwned(u8, m.a, raw, "~1", "/");
            try keys.append(m.a, try std.mem.replaceOwned(u8, m.a, tilde, "~0", "~"));
        }
        var found: List(*Product) = .empty;
        next: for (products) |p| {
            if (p.path.len < base.len + keys.items.len) continue;
            for (base, p.path[0..base.len]) |x, y| if (!eq(x, y)) continue :next;
            for (keys.items, p.path[base.len..][0..keys.items.len]) |key, own| if (!eq(key, own) and !eq(key, "*")) continue :next;
            try found.append(m.a, p);
        }
        return found.items;
    }
    fn keyCount(pattern: Text) usize {
        return std.mem.count(u8, pattern, "/") + 1;
    }
    /// The single products a path names, one for each way its `*` can be read.
    fn named(m: *Assembly, v: Value, path: Path, start: usize, pattern: Text) ![]const *Product {
        const all = try m.select(m.products.items[start..], path, pattern);
        if (all.len == 0) return m.diag.fail(v, path, "feed: nothing is called {s}", .{pattern});
        var found: List(*Product) = .empty;
        const depth = path.len + keyCount(pattern);
        for (all) |p| {
            if (p.path.len != depth) continue;
            // An aggregate and a part directly in it share one path. The parent is the product.
            if (p.parent) |parent| if (parent.path.len == depth) continue;
            if (kinds.medium(p.class) == null) return m.diag.fail(v, path, "feed: {s} is an {s}. Only ducts, pipes, cables, their fittings, terminals and equipment connect.", .{ try p.name(m.a), p.class });
            try found.append(m.a, p);
        }
        if (found.items.len == 0) return m.diag.fail(v, path, "feed: {s} is a group of {d} products. Name one, such as {s}", .{ pattern, all.len, try diagnostic.displayName(m.a, all[0].path[path.len..]) });
        return found.items;
    }
    /// A box around a product in the model. Rotated parts are bounded from outside.
    fn bounds(p: *const Product, box: *g.Box) void {
        if (p.definition) |def| for (def.body) |s| {
            const b = s.box();
            for ([_]f64{ b.lo[0], b.hi[0] }) |x| for ([_]f64{ b.lo[1], b.hi[1] }) |y| for ([_]f64{ b.lo[2], b.hi[2] }) |z| box.add(p.pose.pointAt(.{ x, y, z }));
        };
        for (p.children.items) |child| bounds(child, box);
    }
    fn feed(m: *Assembly, v: Value, path: Path, start: usize) !void {
        var prev: []const *Product = &.{};
        var before: Text = "";
        const back = if (field(v, "back")) |b| b.boolean else false;
        for (v.record.fields[1..]) |item| {
            if (eq(item.name, "back")) continue;
            const pattern = item.value.text;
            const next = try m.named(v, path, start, pattern);
            if (prev.len > 1 and next.len > 1) return m.diag.fail(v, path, "feed: {s} names {d} products and {s} names {d}. One side of a connection is one product.", .{ before, prev.len, pattern, next.len });
            for (prev) |from| for (next) |to| try m.link(v, path, if (back) to else from, if (back) from else to);
            prev = next;
            before = pattern;
        }
    }
    fn link(m: *Assembly, v: Value, path: Path, from: *Product, to: *Product) !void {
        const a = try from.name(m.a);
        const b = try to.name(m.a);
        if (from == to) return m.diag.fail(v, path, "feed: {s} cannot feed itself", .{a});
        const x = kinds.medium(from.class).?;
        const y = kinds.medium(to.class).?;
        const noun = [_]Text{ "equipment", "duct", "pipe", "cable", "cable carrier" };
        if (x != .any and y != .any and x != y) return m.diag.fail(v, path, "feed: {s} is a {s} and {s} is a {s}", .{ a, noun[@backingInt(x)], b, noun[@backingInt(y)] });
        if ((try m.linked.getOrPut(m.a, .{ from, to })).found_existing) return m.diag.fail(v, path, "feed: {s} already feeds {s}", .{ a, b });
        var p = g.Box{};
        var q = g.Box{};
        bounds(from, &p);
        bounds(to, &q);
        var gap: f.V = undefined;
        inline for (0..3) |k| gap[k] = @max(0, @max(p.lo[k] - q.hi[k], q.lo[k] - p.hi[k]));
        if (f.norm(gap) > 0.001) return m.diag.fail(v, path, "feed: {s} stops {d} mm short of {s}", .{ a, g.mm(f.norm(gap)), b });
        try m.links.append(m.a, .{ .from = from, .to = to, .medium = if (x != .any) x else y });
    }
    fn system(m: *Assembly, v: Value, path: Path, start: usize) !void {
        const name = try g.label(v, "1");
        const role = try Role.init(kinds.system, v);
        const slot = try m.systems.getOrPut(m.a, name);
        if (slot.found_existing) {
            const prev = slot.value_ptr.*;
            if (!eq(prev.role.predefined, role.predefined) or !eq(prev.role.custom orelse "", role.custom orelse ""))
                return m.diag.fail(v, path, "system \"{s}\" has two roles, {s} and {s}. Give it one", .{ name, prev.role.custom orelse prev.role.predefined, role.custom orelse role.predefined });
        } else {
            slot.value_ptr.* = try m.a.create(System);
            slot.value_ptr.*.* = .{ .name = name, .role = role, .source = v };
        }
        var count: usize = 0;
        for (m.products.items[start..]) |p| if (kinds.medium(p.class) != null) {
            try slot.value_ptr.*.members.put(m.a, p, {});
            count += 1;
        };
        if (count == 0) return m.diag.fail(v, path, "system \"{s}\": nothing here is a duct, pipe, cable, fitting, terminal or piece of equipment", .{name});
    }
    /// Stages are read last, when doors, windows and cuts exist.
    fn schedule(m: *Assembly) !void {
        const request = m.plan orelse return;
        const v = request.v;
        const steps = (try arg(v, "1")).list;
        m.stages = try m.a.alloc(Stage, steps.len);
        for (steps, m.stages, 0..) |step, *stage, i| {
            const name = try g.label(step, "0");
            for (m.stages[0..i]) |prev| if (eq(prev.name, name)) return m.diag.fail(step, request.path, "stages: two stages are called \"{s}\"", .{name});
            stage.* = .{ .name = name, .days = if (field(step, "days")) |d| d.scalar else null, .start = if (field(step, "start")) |d| d.text else null, .finish = if (field(step, "finish")) |d| d.text else null };
            for ([_]Text{ "built", "removed" }, [_]Text{ "builds", "removes" }, 0..) |key, verb, removes| {
                const raw = field(step, key) orelse continue;
                const paths: []const Value = if (raw == .list) raw.list else &.{raw};
                for (paths) |pattern| {
                    var any = false;
                    for (try m.select(m.products.items, request.path, pattern.text)) |p| {
                        if (p.opening != null) continue;
                        any = true;
                        const slot = if (removes == 1) &p.removed else &p.built;
                        if (slot.*) |earlier| return m.diag.fail(step, request.path, "stages: \"{s}\" {s} {s}, which \"{s}\" already {s}", .{ name, verb, try p.name(m.a), m.stages[earlier].name, verb });
                        slot.* = i;
                        try (if (removes == 1) &stage.removed else &stage.built).append(m.a, p);
                    }
                    if (!any) return m.diag.fail(step, request.path, "stages: \"{s}\" {s} {s}, which names nothing", .{ name, verb, pattern.text });
                }
            }
        }
        for (m.products.items) |p| {
            if (p.built) |made| if (p.removed) |gone| if (gone <= made)
                return m.diag.fail(steps[gone], request.path, "stages: \"{s}\" removes {s}, which \"{s}\" builds {s}", .{ m.stages[gone].name, try p.name(m.a), m.stages[made].name, if (gone == made) "in the same stage" else "later" });
            if (p.opening != null) continue;
            const set = try kinds.statusSet(m.a, p.class) orelse continue;
            if (val.get(p.sets, set)) |fields| if (val.get(fields.map, "Status") != null)
                return m.diag.fail(p.source, p.path, "properties: {s}.Status comes from the stages. Leave it out", .{set});
        }
    }
    fn finish(m: *Assembly, p: *Product) !void {
        const h = p.host orelse return;
        if (eq(p.class, "IfcSlab")) return;
        if (h.wall) |w| {
            for ([_]f64{ w.right, 0, w.left() }) |y| if (y > w.right - eps and y < w.left() + eps and w.ends[1].at(y) - w.ends[0].at(y) <= eps) return m.diag.fail(p.source, p.path, "the joins consume this wall. Increase its length or reduce the thickness", .{});
            h.ring = try w.outline(m.a, w.right, w.width);
        }
        try h.from.select(m.a, h.ring, null);
        try h.to.select(m.a, h.ring, h.from.level);
        const range = try roof.bounds(m.diag, p.source, p.path, h.ring, h.from, h.to);
        p.pose.origin[2] = range.bottom;
        h.height = range.top - range.bottom;
        const start = m.products.items.len;
        for (h.lights.items) |entry| {
            const light = entry.field;
            const offset = m.products.items.len;
            const path = try m.openingPath(light.value, p.path, light);
            m.openLight(p, light.value, path, start, entry.shift) catch |err| return m.diag.explain(light.value, path, err);
            for (entry.cuts.items) |request| try request.include(m.a, m.products.items[offset..]);
        }
    }
    // Sections have already been shifted to put their lower left bounds at
    // zero. Work in the elevation of the first opening, even on a turned wall.
    fn shapedOverlap(a: Alloc, first: g.Section, second: g.Section, delta: Point) !bool {
        if (first.round() and second.round()) {
            const centres = plan.sub(plan.along(second.at, delta, 1), first.at);
            return plan.len(centres) < (first.width + second.width) / 2 - eps;
        }
        if (second.round()) return shapedOverlap(a, second, first, .{ -delta[0], -delta[1] });
        const box = plan.rect(0, 0, second.width, second.depth);
        const outline = if (second.kind == .profile) second.outer else &box;
        if (first.round()) {
            const centre = plan.sub(first.at, delta);
            return plan.inside(outline, centre) or plan.edgeDistance(outline, centre) < first.width / 2 - eps;
        }
        const other = plan.rect(0, 0, first.width, first.depth);
        const shifted = try a.alloc(Point, outline.len);
        for (shifted, outline) |*q, pt| q.* = plan.along(pt, delta, 1);
        return plan.overlaps(a, if (first.kind == .profile) first.outer else &other, shifted);
    }
    pub const LightShape = struct { section: ?g.Section, width: f64, height: f64, x: f64, sill: f64 };
    pub fn lightShape(m: *Assembly, v: Value, path: Path) !LightShape {
        if (!is(v, "at") or !is(try arg(v, "0"), "opening")) return m.diag.fail(v, path, "use opening(width, height) |> at(centre)", .{});
        const win = try arg(v, "0");
        // A section stands in for width and height by its box, wherever it is drawn.
        var section: ?g.Section = null;
        if ((try arg(win, "0")) == .record) {
            if (field(win, "1") != null) return m.diag.fail(win, path, "opening: a section brings its own height. Drop the second argument", .{});
            var note: Text = "";
            const drawn = g.Section.parse(m.a, try arg(win, "0"), &note) catch |err| return if (err == error.InvalidHole) m.diag.fail(win, path, "profile: {s}", .{note}) else m.diag.explain(win, path, err);
            if (drawn.holes.len > 0 or drawn.wall > 0) return m.diag.fail(win, path, "opening: use a section without holes", .{});
            const corner = drawn.box();
            section = try drawn.shift(m.a, .{ -corner[0][0], -corner[0][1] });
        } else if (field(win, "1") == null) return m.diag.fail(win, path, "opening: supply a width and a height, or one section", .{});
        const size: [2]Point = if (section) |drawn| drawn.box() else .{ .{ 0, 0 }, .{ try g.size(win, "0"), try g.size(win, "1") } };
        const width = size[1][0];
        const height = size[1][1];
        const x = try f.length(try arg(v, "1")) - width / 2;
        const sill = if (field(win, "sill")) |s| try f.length(s) else 0;
        return .{ .section = section, .width = width, .height = height, .x = x, .sill = sill };
    }
    fn openLight(m: *Assembly, p: *Product, v: Value, path: Path, start: usize, shift: Point) !void {
        const h = p.host.?;
        const w = h.wall.?;
        const shape = try m.lightShape(v, path);
        const win = try arg(v, "0");
        const z = h.from.level orelse return m.diag.fail(win, path, "an opening needs a wall that starts on a level", .{});
        const section = shape.section;
        const width = shape.width;
        const height = shape.height;
        const x = shape.x + shift[0];
        const sill = shape.sill + shift[1];
        const head = z + sill + height;
        const lift = (Context{ .building = p.building }).lift();
        if (sill < -eps) return m.diag.fail(win, path, "sill is {d} mm below the wall base", .{g.mm(-sill)});
        for (w.ends, 0..) |end, i| {
            const stops = [_]f64{ end.at(w.right), end.at(w.left()), end.at(std.math.clamp(0, w.right, w.left())) };
            const depth = if (i == 0) std.mem.max(f64, &stops) - x else x + width - std.mem.min(f64, &stops);
            if (depth > eps) {
                if (end.neighbour) |n| return m.diag.fail(v, path, "the opening {s} {d} mm inside the corner with {s}", .{ if (i == 0) "starts" else "ends", g.mm(depth), try m.products.items[n].name(m.a) });
                return m.diag.fail(v, path, "the opening extends {d} mm beyond the wall at its {s}. The opening is {d} mm wide and the wall is {d} mm long. {s}", .{ g.mm(depth), if (i == 0) @as(Text, "start") else "end", g.mm(width), g.mm(w.length), if (width > w.length + eps) @as(Text, "Make the wall longer or the opening narrower.") else "Move the centre inward or make the opening narrower." });
            }
        }
        const limits = try roof.bounds(m.diag, win, path, &plan.rect(x, w.right, width, w.width), h.from, h.to);
        if (head > limits.low + eps) {
            if (h.to.level) |top| return m.diag.fail(win, path, "opening head {d} m is {d} mm above the wall top {d} m", .{ g.metres(head - lift), g.mm(head - top), g.metres(top - lift) });
            const sign: f64 = if (limits.at[0] < x + width / 2) -1 else 1;
            const jamb: Text = if (@abs(w.axis[0]) > @abs(w.axis[1])) (if (w.axis[0] * sign > 0) "east" else "west") else if (w.axis[1] * sign > 0) "north" else "south";
            return m.diag.fail(win, path, "opening head {d} m is {d} mm above the roof underside at its {s} jamb", .{ g.metres(head - lift), g.mm(head - limits.low), jamb });
        }
        for (m.products.items[start..]) |prev| {
            const hole = prev.opening orelse continue;
            if (hole.host != p) continue;
            const at = p.pose.inverse().pointAt(prev.pose.origin);
            const overlap = @min(x + width, at[0] + hole.width) - @max(x, at[0]);
            if (overlap <= eps or sill >= at[2] + hole.height - eps or sill + height <= at[2] + eps) continue;
            const first = section orelse g.Section{ .kind = .rectangle, .width = width, .depth = height };
            const second = hole.section orelse g.Section{ .kind = .rectangle, .width = hole.width, .depth = hole.height };
            if (first.kind == .rectangle and second.kind == .rectangle)
                return m.diag.fail(v, path, "opening overlaps {s} by {d} mm", .{ try prev.name(m.a), g.mm(overlap) });
            if (try shapedOverlap(m.a, first, second, .{ at[0] - x, at[2] - sill }))
                return m.diag.fail(v, path, "opening overlaps {s}", .{try prev.name(m.a)});
        }
        const pose = p.pose.compose(.{ .origin = .{ x, w.middle(), sill } });
        const opening = try m.add(win, path, .{ .pose = pose, .building = p.building }, "IfcOpeningElement");
        opening.opening = .{ .host = p, .width = width, .height = height, .depth = w.width, .section = section };
        if (field(win, "fill")) |fill| {
            const offset = m.products.items.len;
            try m.visit(fill, try m.keyed(win, path, .{ .name = "fill", .value = fill }), .{ .pose = pose, .fill = opening, .building = p.building });
            if (m.products.items.len == offset or m.products.items[offset].path.len != path.len + 1 or is(fill, "assemble") or fill == .map) return m.diag.fail(win, path, "a fill is one product. Wrap the group in aggregate(…, :door).", .{});
            for (m.products.items[offset..]) |item| if (item.level == null) {
                item.level = p.level;
            };
        }
    }
    fn cut(m: *Assembly, request: *Cut) !void {
        const raw = try arg(request.v, "1");
        if (raw != .map) return m.diag.fail(request.v, request.path, "cut: supply a map of keyed rings", .{});
        for (raw.map) |item| {
            const ring = try g.outline(m.a, item.value);
            var hit = false;
            for (request.targets.items) |p| {
                var range = Projection{ .a = m.a, .ring = ring };
                const pose = request.pose.inverse().compose(p.pose);
                if (p.host) |h| try range.prism(pose, h.ring, .{ 0, 0, h.height }) else for (p.definition.?.body) |s| {
                    const local = pose.compose(s.pose);
                    try range.body(local, s);
                }
                if (!range.hit) continue;
                if (eq(p.class, "IfcSpace")) return m.diag.fail(request.v, p.path, "a space cannot have a cut. Draw its boundary with a ring", .{});
                hit = true;
                const path = try m.openingPath(request.v, p.path, item);
                const hole = try m.add(request.v, path, .{ .pose = request.pose.compose(.{ .origin = .{ 0, 0, range.lo - 0.01 } }), .building = p.building }, "IfcOpeningElement");
                hole.opening = .{ .host = p, .height = range.hi - range.lo + 0.02, .ring = ring };
            }
            if (!hit) return m.diag.fail(request.v, request.path, "cut \"{s}\" overlaps no product", .{item.name});
        }
    }
};
const Projection = @import("cut.zig").Projection;
const diagnostic = @import("diagnostic.zig");
pub fn resolveWith(a: Alloc, raw: Value, diag: ?*diagnostic.Diagnostic, sources: ?*diagnostic.Products) !Assembly {
    const d = try a.create(g.Diagnostic);
    d.* = .{ .a = a, .out = diag orelse try a.create(diagnostic.Diagnostic) };
    if (diag == null) d.out.* = .{};
    d.out.message = "";
    var m = Assembly{ .a = a, .diag = d };
    const root = coords.unwrap(raw);
    if (coords.is(raw, "project")) if (field(raw, "levels")) |levels| {
        for (levels.list) |l| _ = m.register(l, null) catch |err| return d.explain(raw, &.{}, err);
    };
    if (sources) |map| if (coords.is(raw, "project")) {
        const grids = field(raw, "grids") orelse Value{ .list = &.{} };
        const single = field(raw, "grid");
        const all: []const Value = if (single != null) &.{single.?} else grids.list;
        for (all) |grid| if (grid.record.at) |span| {
            try map.put(a, try g.label(grid, "name"), span);
        };
    };
    try m.visit(root, &.{}, .{});
    if (m.rules.items.len != 0) try constraints.solve(&m);
    if (m.buildings.items.len > 0 and coords.is(raw, "project")) if (field(raw, "levels")) |levels| if (levels.list.len > 0)
        return d.fail(raw, &.{}, "project: each building has its own storeys, from the levels used in it. Leave levels: out", .{});
    if (m.products.items.len == 0) {
        try d.out.fail(a, root, &.{}, "the model is empty. Supply at least one product", .{});
        return error.EmptyAssembly;
    }
    var i: usize = 0;
    while (i < m.products.items.len) : (i += 1) {
        const p = m.products.items[i];
        m.finish(p) catch |err| return d.explain(p.source, p.path, err);
    }
    for (m.cuts.items) |request| m.cut(request) catch |err| return d.explain(request.v, request.path, err);
    for (m.products.items) |p| if (eq(p.class, "IfcDoor") or eq(p.class, "IfcWindow")) {
        try m.registerJoinery(p);
    };
    try qto.measure(&m);
    m.schedule() catch |err| return d.explain(m.plan.?.v, m.plan.?.path, err);
    if (sources) |map| for (m.products.items) |p| {
        if (p.source.record.at) |span| try map.put(a, try diagnostic.displayName(a, p.path), span);
    };
    return m;
}
pub fn resolve(a: Alloc, root: Value) !Assembly {
    return resolveWith(a, root, null, null);
}
pub fn check(a: Alloc, root: Value) !void {
    _ = try resolve(a, root);
}
