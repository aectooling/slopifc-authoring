//! SDK-independent material assignments for the fixed residential geometry.
//! Authoring data and the resolved schedule share the compilation arena.
const std = @import("std");
const values = @import("value.zig");
const material_api = @import("material.zig");
const layers = @import("layers.zig");
const Allocator = std.mem.Allocator;
const Text = []const u8;
const Value = values.Value;
const Field = values.Field;

// The room colour is a display aid rather than a physical material.
pub const MaterialRole = enum {
    brick_red,
    brick_buff,
    brick_grey,
    wool,
    aerated_block,
    dense_block,
    plaster,
    plasterboard,
    stud,
    concrete,
    screed,
    chipboard,
    joists,
    slate,
    clay,
    larch,
    lead,
    white_plastic,
    black_plastic,
    glass,
    oak,
    painted_timber,
    painted_steel,
    stainless,
    laminate,
    worktop,
    ceramic,
    fabric,
    linen,
    terracotta,
    turf,
    paving,
    asphalt,
    fencing,
    bark,
    maple,
    birch,
};

pub const ConstructionRole = enum {
    foundation,
    garage_foundation,
    exterior,
    garage_wall,
    stud,
    dormer,
    cheek,
    ground,
    garage,
    first,
    loft,
    roof,
    garage_roof,
    dormer_roof,

    pub fn thicknessMm(role: ConstructionRole) u16 {
        return switch (role) {
            .foundation, .exterior, .ground => 315,
            .garage_foundation, .garage_wall => 215,
            .stud, .cheek => 100,
            .dormer, .garage => 150,
            .first, .loft, .roof => 250,
            .garage_roof => 200,
            .dormer_roof => 120,
        };
    }
};

const Read = struct {
    a: Allocator,
    msg: *Text,

    fn bad(r: Read, comptime format: Text, args: anytype) error{InvalidDesign} {
        r.msg.* = std.fmt.allocPrint(r.a, format, args) catch "invalid residential material schedule";
        return error.InvalidDesign;
    }

    fn roles(r: Read, root: Value, name: Text, comptime Role: type) ![]const Field {
        var fields: ?[]const Field = null;
        for (root.record.fields) |arg| {
            if (!values.eq(arg.name, name)) continue;
            if (fields != null) return r.bad("duplicate detached argument '{s}'", .{name});
            if (arg.value != .map or arg.value.map.len == 0) return r.bad("detached.{s} expects a nonempty map of roles", .{name});
            fields = arg.value.map;
        }
        const entries = fields orelse return &.{};
        for (entries, 0..) |entry, i| {
            if (std.meta.stringToEnum(Role, entry.name) == null)
                return r.bad("unknown detached.{s} role '{s}'", .{ name, entry.name });
            if (values.get(entries[0..i], entry.name) != null)
                return r.bad("duplicate detached.{s} role '{s}'", .{ name, entry.name });
        }
        return entries;
    }

    fn invalid(r: Read, group: Text, role: Text, err: anyerror) error{InvalidDesign} {
        const reason: Text = switch (err) {
            error.ExpectedMaterial, error.InvalidMaterialSchema => "expected a material name, material(...) or a measured material record",
            error.ExpectedMaterialText => "material name and category must be nonblank text",
            error.ExpectedPositiveMaterialProperty => "material measurements must be positive finite scalars",
            error.ConflictingMaterialDefinition => "conflicting material definition, use identical properties for each material name",
            error.ConflictingLayerSetDefinition => "conflicting construction definition, use identical ordered layers for each construction name",
            error.ExpectedLayerSet, error.EmptyLayerSet => "expected layers(name, items) with a nonempty list of layers",
            error.InvalidLayerSetName => "construction name must be nonblank text",
            error.ExpectedLayer => "each entry must be a layer(material, thickness)",
            error.InvalidLayerThickness => "layer thickness must be a positive finite length",
            else => @errorName(err),
        };
        return r.bad("detached.{s}.{s} — {s}", .{ group, role, reason });
    }
};

pub const MaterialBinding = struct { role: Text, material: material_api.Material };
pub const StackBinding = struct { role: Text, stack: layers.Stack };

pub const Schedule = struct {
    materials: []const MaterialBinding = &.{},
    constructions: []const StackBinding = &.{},

    pub fn material(self: *const Schedule, role: Text) ?material_api.Material {
        for (self.materials) |binding| if (values.eq(role, binding.role)) return binding.material;
        return null;
    }

    pub fn stack(self: *const Schedule, role: Text) ?layers.Stack {
        for (self.constructions) |binding| if (values.eq(role, binding.role)) return binding.stack;
        return null;
    }

    pub fn resolve(a: Allocator, root: Value, msg: *Text) !?Schedule {
        const r = Read{ .a = a, .msg = msg };
        if (root != .record or !values.eq(root.record.name, "residential.detached"))
            return r.bad("expected residential.detached", .{});
        const palette = try r.roles(root, "materials", MaterialRole);
        const stacks = try r.roles(root, "constructions", ConstructionRole);
        if (palette.len == 0 and stacks.len == 0) return null;

        // The palette and every layer in every stack share one name registry.
        var catalog: layers.Catalog = .{};
        const materials = try a.alloc(MaterialBinding, palette.len);
        for (palette, materials) |entry, *binding| {
            const m = material_api.Material.parse(entry.value) catch |err| return r.invalid("materials", entry.name, err);
            catalog.materials.register(a, m) catch |err| {
                if (err == error.OutOfMemory) return err;
                return r.invalid("materials", entry.name, err);
            };
            binding.* = .{ .role = entry.name, .material = m };
        }

        const constructions = try a.alloc(StackBinding, stacks.len);
        for (stacks, constructions) |entry, *binding| {
            const section = catalog.resolve(a, entry.value, null) catch |err| {
                if (err == error.OutOfMemory) return err;
                return r.invalid("constructions", entry.name, err);
            };
            const definition = section.layers orelse return r.invalid("constructions", entry.name, error.ExpectedLayerSet);
            const expected = std.meta.stringToEnum(ConstructionRole, entry.name).?.thicknessMm();
            // Preserve centre lines, opening depths and slab datums. Allow only
            // floating-point roundoff when adding individually converted lengths.
            const total_mm = 1000 * section.thickness;
            if (@abs(total_mm - @as(f64, @floatFromInt(expected))) > 1e-6)
                return r.bad("detached.constructions.{s} requires {d}mm total thickness, '{s}' has {d}mm", .{ entry.name, expected, definition.name, total_mm });
            binding.* = .{ .role = entry.name, .stack = definition };
        }
        return .{ .materials = materials, .constructions = constructions };
    }
};

fn house(fields: []const Field) Value {
    return .{ .record = .{ .name = "residential.detached", .fields = fields } };
}

fn call(a: Allocator, name: Text, args: []const Value, kwargs: []const Field) !Value {
    var message: Text = "";
    return values.call(a, .{ .builtin = name }, args, kwargs, &message);
}

fn oneLayer(a: Allocator, name: Text, m: Value, thickness: f64) !Value {
    const skin = try call(a, "layer", &.{ m, .{ .length = thickness } }, &.{});
    return call(a, "layers", &.{ .{ .text = name }, .{ .list = try a.dupe(Value, &.{skin}) } }, &.{});
}

fn invalid(a: Allocator, root: Value, fragment: Text) !void {
    var message: Text = "";
    try std.testing.expectError(error.InvalidDesign, Schedule.resolve(a, root, &message));
    try std.testing.expect(std.mem.indexOf(u8, message, fragment) != null);
}

test "optional schedules preserve project order and serialize typed values without exposing lookup tables" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: Text = "";
    try std.testing.expect(try Schedule.resolve(a, house(&.{}), &msg) == null);
    const brick = try call(a, "material", &.{.{ .text = "Clay" }}, &.{.{ .name = "density_kg_m3", .value = .{ .scalar = 1800 } }});
    const palette = Field{ .name = "materials", .value = .{ .map = &.{
        .{ .name = "brick_red", .value = brick },
        .{ .name = "brick_buff", .value = brick },
    } } };
    const skin = try call(a, "layer", &.{ brick, .{ .length = 0.1025 } }, &.{});
    const core = try call(a, "layer", &.{ .{ .text = "Core" }, .{ .length = 0.2125 } }, &.{});
    const outside = try call(a, "layers", &.{ .{ .text = "Facing" }, .{ .list = &.{ skin, core } } }, &.{});
    const stacks = Field{ .name = "constructions", .value = .{ .map = &.{.{ .name = "exterior", .value = outside }} } };
    const only_palette = (try Schedule.resolve(a, house(&.{palette}), &msg)).?;
    try std.testing.expect(only_palette.stack("exterior") == null);
    const only_stacks = (try Schedule.resolve(a, house(&.{stacks}), &msg)).?;
    try std.testing.expect(only_stacks.material("brick_red") == null);
    const schedule = (try Schedule.resolve(a, house(&.{ palette, stacks }), &msg)).?;
    try std.testing.expectEqualStrings("Clay", schedule.material("brick_red").?.name);
    try std.testing.expectEqualStrings("Core", schedule.stack("exterior").?.items[1].material.name);
    const body = try std.json.Stringify.valueAlloc(a, schedule, .{});
    const doc = try std.json.parseFromSliceLeaky(std.json.Value, a, body, .{});
    const bindings = doc.object.get("materials").?.array.items;
    try std.testing.expectEqualStrings("brick_buff", bindings[1].object.get("role").?.string);
    try std.testing.expectEqual(1800, bindings[0].object.get("material").?.object.get("density_kg_m3").?.integer);
    try std.testing.expectEqual(1, doc.object.get("constructions").?.array.items.len);
}

test "residential roles reject unknown keys, invalid shapes, duplicate roles and wrong kit depths" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const role = Field{ .name = "wool", .value = .{ .text = "Wool" } };
    const palette = Field{ .name = "materials", .value = .{ .map = &.{role} } };
    try invalid(a, house(&.{ palette, palette }), "duplicate detached");
    try invalid(a, house(&.{.{ .name = "materials", .value = .{ .map = &.{ role, role } } }}), "duplicate");
    try invalid(a, house(&.{.{ .name = "materials", .value = .{ .map = &.{.{ .name = "room", .value = role.value }} } }}), "unknown");
    try invalid(a, house(&.{.{ .name = "materials", .value = .{ .map = &.{.{ .name = "wool", .value = .{ .scalar = 1 } }} } }}), "materials.wool");
    try invalid(a, house(&.{.{ .name = "materials", .value = .{ .map = &.{} } }}), "nonempty");
    try invalid(a, house(&.{.{ .name = "constructions", .value = .{ .list = &.{} } }}), "nonempty");
    try invalid(a, house(&.{.{ .name = "constructions", .value = .{ .map = &.{role} } }}), "unknown");
    try invalid(a, house(&.{.{ .name = "constructions", .value = .{ .map = &.{.{ .name = "roof", .value = .{ .length = 0.25 } }} } }}), "layers(");
    const bad = try oneLayer(a, "Bad", role.value, 0.21);
    try invalid(a, house(&.{.{ .name = "constructions", .value = .{ .map = &.{.{ .name = "exterior", .value = bad }} } }}), "315mm");
}

test "garage roof has its own 200mm build up independent of the main roof" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var message: Text = "";
    const garage = try oneLayer(a, "Shed", .{ .text = "Timber" }, 0.2);
    const main = try oneLayer(a, "Main", .{ .text = "Timber" }, 0.25);
    const entries = [_]Field{
        .{ .name = "garage_roof", .value = garage },
        .{ .name = "roof", .value = main },
    };
    const schedule = (try Schedule.resolve(a, house(&.{.{ .name = "constructions", .value = .{ .map = &entries } }}), &message)).?;
    try std.testing.expectEqualStrings("Shed", schedule.stack("garage_roof").?.name);
    try invalid(a, house(&.{.{ .name = "constructions", .value = .{ .map = &.{.{ .name = "garage_roof", .value = main }} } }}), "200mm");
}

test "palette and layer definitions share material names and construction identity" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = Value{ .text = "Same" };
    const measured = try call(a, "material", &.{plain}, &.{.{ .name = "density_kg_m3", .value = .{ .scalar = 900 } }});
    const first = try oneLayer(a, "Wood", plain, 0.25);
    const second = try oneLayer(a, "Wood", .{ .text = "Different" }, 0.25);
    const palette = Field{ .name = "materials", .value = .{ .map = &.{.{ .name = "oak", .value = measured }} } };
    const entry = Field{ .name = "first", .value = first };
    try invalid(a, house(&.{ palette, .{ .name = "constructions", .value = .{ .map = &.{entry} } } }), "conflicting material");
    try invalid(a, house(&.{.{ .name = "constructions", .value = .{ .map = &.{ entry, .{ .name = "loft", .value = second } } } }}), "conflicting construction");
    try invalid(a, house(&.{.{ .name = "materials", .value = .{ .map = &.{ .{ .name = "oak", .value = measured }, .{ .name = "joists", .value = plain } } } }}), "conflicting material");
}
