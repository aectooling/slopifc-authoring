//! Resolve one thickness source for geometry, opening checks and IFC layer usage.
const std = @import("std");
const values = @import("value.zig");
const materials = @import("material.zig");
const Value = values.Value;
const Text = []const u8;
const Alloc = std.mem.Allocator;
const eps = @import("plan.zig").eps;

pub const Layer = struct {
    material: materials.Material,
    thickness: f64,

    pub fn parse(v: Value) !Layer {
        if (!builtin(v, "layer")) return error.ExpectedLayer;
        const t = values.field(v, "thickness") orelse return error.ExpectedLayer;
        if (t != .length or !std.math.isFinite(t.length) or t.length <= eps) return error.InvalidLayerThickness;
        const m = values.field(v, "material") orelse return error.ExpectedLayer;
        return .{ .material = try materials.Material.parse(m), .thickness = t.length };
    }
};

pub const Stack = struct {
    name: Text,
    items: []const Layer,
};

pub const Section = struct {
    thickness: f64,
    material: ?materials.Material = null,
    layers: ?Stack = null,
};

fn builtin(v: Value, name: Text) bool {
    return v == .record and v.record.schema == null and values.eq(v.record.name, name) and v.record.fields.len == 2;
}

/// Part definitions and homogeneous and layered hosts share this material
/// namespace, even if they come from different project modules.
pub const Catalog = struct {
    materials: materials.Catalog = .{},
    stacks: std.StringHashMapUnmanaged(Section) = .empty,

    pub fn resolve(self: *Catalog, a: Alloc, dimension: Value, material: ?Value) !Section {
        if (dimension == .length) {
            if (!std.math.isFinite(dimension.length) or dimension.length <= eps) return error.ExpectedPositiveLength;
            const m = if (material) |v| try materials.Material.parse(v) else null;
            if (m) |spec| try self.materials.register(a, spec);
            return .{ .thickness = dimension.length, .material = m };
        }
        if (!builtin(dimension, "layers")) return error.ExpectedLayerSet;
        if (material != null) return error.MaterialWithLayerSet;
        const name = values.field(dimension, "name") orelse return error.InvalidLayerSetName;
        if (name != .text or std.mem.trim(u8, name.text, " \r\n\t").len == 0) return error.InvalidLayerSetName;
        const items = values.field(dimension, "items") orelse return error.ExpectedLayerSet;
        if (items != .list) return error.ExpectedLayerSet;
        if (items.list.len == 0) return error.EmptyLayerSet;

        // Compare ordered items, not just the overall depth. A repeated
        // construction shares the first resolved slice in the assembly arena.
        if (self.stacks.get(name.text)) |existing| {
            const previous = existing.layers.?.items;
            if (previous.len != items.list.len) return error.ConflictingLayerSetDefinition;
            for (items.list, previous) |v, old| {
                const item = try Layer.parse(v);
                try self.materials.register(a, item.material);
                if (item.thickness != old.thickness or !values.eq(item.material.name, old.material.name)) return error.ConflictingLayerSetDefinition;
            }
            return existing;
        }
        const layers = try a.alloc(Layer, items.list.len);
        var total: f64 = 0;
        for (items.list, layers) |v, *item| {
            item.* = try Layer.parse(v);
            try self.materials.register(a, item.material);
            const next = total + item.thickness;
            if (!std.math.isFinite(next) or next <= total) return error.InvalidLayerThickness;
            total = next;
        }
        const result = Section{ .thickness = total, .layers = .{ .name = name.text, .items = layers } };
        try self.stacks.put(a, name.text, result);
        return result;
    }
};

fn pair(a: Alloc, name: Text, x: Value, y: Value) !Value {
    var message: Text = "";
    return values.call(a, .{ .builtin = name }, &.{ x, y }, &.{}, &message);
}

test "a named construction preserves order, sums lengths and shares a material registry" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var catalog: Catalog = .{};
    const name = Value{ .text = "Wall A" };
    const facing = try pair(a, "layer", .{ .text = "Brick" }, .{ .length = 0.1025 });
    const backing = try pair(a, "layer", .{ .text = "Insulation" }, .{ .length = 0.1 });
    const wall = try pair(a, "layers", name, .{ .list = &.{ facing, backing } });
    const original = try catalog.resolve(a, wall, null);
    try std.testing.expectApproxEqAbs(0.2025, original.thickness, 1e-12);
    try std.testing.expectEqualStrings("Brick", original.layers.?.items[0].material.name);
    try std.testing.expectEqualStrings("Insulation", original.layers.?.items[1].material.name);
    const repeated = try catalog.resolve(a, wall, null);
    try std.testing.expect(original.layers.?.items.ptr == repeated.layers.?.items.ptr);
    const reversed = try pair(a, "layers", name, .{ .list = &.{ backing, facing } });
    try std.testing.expectError(error.ConflictingLayerSetDefinition, catalog.resolve(a, reversed, null));
    const resized = try pair(a, "layer", .{ .text = "Brick" }, .{ .length = 0.09 });
    const revised = try pair(a, "layers", name, .{ .list = &.{ resized, backing } });
    try std.testing.expectError(error.ConflictingLayerSetDefinition, catalog.resolve(a, revised, null));
    try std.testing.expectError(error.MaterialWithLayerSet, catalog.resolve(a, wall, .{ .text = "Concrete" }));
    var message: Text = "";
    const brick = try values.call(a, .{ .builtin = "material" }, &.{.{ .text = "Brick" }}, &.{.{ .name = "density_kg_m3", .value = .{ .scalar = 1800 } }}, &message);
    try std.testing.expectError(error.ConflictingMaterialDefinition, catalog.resolve(a, .{ .length = 0.1 }, brick));
}

test "construction names, ordered lists and finite positive lengths are required" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var catalog: Catalog = .{};
    const name = Value{ .text = "Floor" };
    const empty = Value{ .list = &.{} };
    try std.testing.expectError(error.InvalidLayerSetName, catalog.resolve(a, try pair(a, "layers", .{ .text = "  " }, empty), null));
    try std.testing.expectError(error.EmptyLayerSet, catalog.resolve(a, try pair(a, "layers", name, empty), null));
    try std.testing.expectError(error.ExpectedLayerSet, catalog.resolve(a, try pair(a, "layers", name, .{ .map = &.{} }), null));
    try std.testing.expectError(error.ExpectedLayer, catalog.resolve(a, try pair(a, "layers", name, .{ .list = &.{name} }), null));
    for ([_]Value{ .{ .length = 0 }, .{ .length = -1 }, .{ .length = std.math.inf(f64) }, .{ .scalar = 8 }, .{ .angle = 2 } }) |bad| {
        const invalid = try pair(a, "layer", .{ .text = "Pine" }, bad);
        const floor = try pair(a, "layers", name, .{ .list = &.{invalid} });
        try std.testing.expectError(error.InvalidLayerThickness, catalog.resolve(a, floor, null));
    }
}
