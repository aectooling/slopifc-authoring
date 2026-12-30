//! SDK-free validation for text keys, project records and material(...).
//! All fields borrow the evaluated program's immutable storage.
const std = @import("std");
const values = @import("value.zig");
const Value = values.Value;
const Field = values.Field;
const Text = []const u8;
const Alloc = std.mem.Allocator;

pub const Appearance = struct {
    red: f64,
    green: f64,
    blue: f64,
    opacity: f64 = 1,
};

fn channel(v: Value, name: Text) !f64 {
    const c = values.field(v, name) orelse return error.InvalidMaterialAppearance;
    if (c != .scalar or !std.math.isFinite(c.scalar) or c.scalar < 0 or c.scalar > 255 or c.scalar != @trunc(c.scalar))
        return error.InvalidMaterialAppearance;
    return c.scalar / 255;
}

pub fn parseAppearance(v: Value) !Appearance {
    if (v != .record or v.record.schema != null or !values.eq(v.record.name, "rgb"))
        return error.InvalidMaterialAppearance;
    const opacity = values.field(v, "opacity");
    const expected: usize = if (opacity == null) 3 else 4;
    if (v.record.fields.len != expected) return error.InvalidMaterialAppearance;
    if (opacity) |o| {
        if (o != .scalar or !std.math.isFinite(o.scalar) or o.scalar < 0 or o.scalar > 1)
            return error.InvalidMaterialAppearance;
    }
    return .{
        .red = try channel(v, "red"),
        .green = try channel(v, "green"),
        .blue = try channel(v, "blue"),
        .opacity = if (opacity) |o| o.scalar else 1,
    };
}

fn blank(s: Text) bool {
    return std.mem.trim(u8, s, " \r\n\t").len == 0;
}

fn nonemptyMap(v: Value) ![]const Field {
    if (v != .map or v.map.len == 0) return error.InvalidMaterialProperties;
    for (v.map, 0..) |f, i| {
        if (blank(f.name)) return error.InvalidMaterialProperties;
        if (values.get(v.map[0..i], f.name) != null) return error.DuplicateMaterialProperty;
    }
    return v.map;
}

fn propertySets(v: Value) ![]const Field {
    const sets = try nonemptyMap(v);
    for (sets) |set| {
        if (std.ascii.startsWithIgnoreCase(set.name, "Pset_") or std.ascii.eqlIgnoreCase(set.name, "Slopifc_Mechanical"))
            return error.ReservedMaterialPropertySet;
        for (try nonemptyMap(set.value)) |prop| {
            switch (prop.value) {
                .text => |s| if (blank(s)) return error.InvalidMaterialProperties,
                .scalar, .length, .area, .volume, .angle, .pressure, .density, .conductivity, .specific_heat => |n| if (!std.math.isFinite(n)) return error.InvalidMaterialProperties,
                .boolean => {},
                else => return error.InvalidMaterialProperties,
            }
        }
    }
    return sets;
}

/// Both lists have already been checked for unique keys and legal values.
fn sameFields(left: []const Field, right: []const Field) bool {
    if (left.len != right.len) return false;
    if (left.ptr == right.ptr) return true;
    for (left) |f| {
        const other = values.get(right, f.name) orelse return false;
        if (std.meta.activeTag(f.value) != std.meta.activeTag(other)) return false;
        switch (f.value) {
            .map => |props| if (!sameFields(props, other.map)) return false,
            .text => |s| if (!values.eq(s, other.text)) return false,
            inline .scalar, .angle, .length, .area, .volume, .pressure, .density, .conductivity, .specific_heat, .boolean => |n, tag| if (n != @field(other, @tagName(tag))) return false,
            else => return false,
        }
    }
    return true;
}

const positive_fields = .{ "density_kg_m3", "conductivity_w_mk", "specific_heat_j_kgk", "young_modulus_pa", "yield_strength_pa" };
const positive_labels = .{ "density", "conductivity", "specific heat", "Young's modulus", "yield strength" };

pub const Material = struct {
    name: Text,
    category: ?Text = null,
    density_kg_m3: ?f64 = null,
    conductivity_w_mk: ?f64 = null,
    specific_heat_j_kgk: ?f64 = null,
    young_modulus_pa: ?f64 = null,
    poisson_ratio: ?f64 = null,
    yield_strength_pa: ?f64 = null,
    appearance: ?Appearance = null,
    properties: []const Field = &.{},

    pub fn parse(value: Value) !Material {
        if (value == .text) return .{ .name = try text(value) };
        // A library author can choose a local name or rename the record.
        if (value != .record) return error.ExpectedMaterial;
        const schema = value.record.schema orelse return parseBuiltin(value);
        if (schema.len != 4 or value.record.fields.len != 4) return error.InvalidMaterialSchema;
        return .{
            .name = try text(try field(value, schema, "name", "text")),
            .category = try text(try field(value, schema, "category", "text")),
            .density_kg_m3 = try positive(try field(value, schema, "density_kg_m3", "scalar")),
            .conductivity_w_mk = try positive(try field(value, schema, "conductivity_w_mk", "scalar")),
        };
    }

    fn parseBuiltin(v: Value) !Material {
        if (!values.eq(v.record.name, "material")) return error.ExpectedMaterial;
        var result = Material{ .name = try text(values.field(v, "name") orelse return error.InvalidMaterialSchema) };
        fields: for (v.record.fields, 0..) |f, i| {
            if (values.get(v.record.fields[0..i], f.name) != null) return error.InvalidMaterialSchema;
            if (values.eq(f.name, "name")) continue;
            inline for (positive_fields) |key| {
                if (values.eq(f.name, key)) {
                    @field(result, key) = try positive(f.value);
                    continue :fields;
                }
            }
            if (values.eq(f.name, "category")) {
                result.category = try text(f.value);
            } else if (values.eq(f.name, "poisson_ratio")) {
                // The IFC mechanical property requires a positive ratio.
                if (f.value != .scalar or !(f.value.scalar > 0 and f.value.scalar < 0.5)) return error.InvalidPoissonRatio;
                result.poisson_ratio = f.value.scalar;
            } else if (values.eq(f.name, "appearance")) {
                result.appearance = try parseAppearance(f.value);
            } else if (values.eq(f.name, "properties")) {
                result.properties = try propertySets(f.value);
            } else return error.InvalidMaterialSchema;
        }
        return result;
    }

    fn text(value: Value) !Text {
        if (value != .text or blank(value.text)) return error.ExpectedMaterialText;
        return value.text;
    }

    fn field(v: Value, schema: []const values.Field, key: Text, kind: Text) !Value {
        const t = values.get(schema, key) orelse return error.InvalidMaterialSchema;
        if (t != .symbol or !values.eq(t.symbol, kind)) return error.InvalidMaterialSchema;
        return values.field(v, key) orelse error.InvalidMaterialSchema;
    }

    fn positive(value: Value) !f64 {
        if (value != .scalar or !std.math.isFinite(value.scalar) or value.scalar <= 0) return error.ExpectedPositiveMaterialProperty;
        return value.scalar;
    }

    pub fn same(self: Material, other: Material) bool {
        return values.eq(self.name, other.name) and self.difference(other) == null;
    }

    /// The first thing two definitions of one name disagree about.
    fn difference(self: Material, other: Material) ?Text {
        if (!values.eq(self.category orelse "", other.category orelse "")) return "category";
        inline for (positive_fields, positive_labels) |key, label| if (@field(self, key) != @field(other, key)) return label;
        if (self.poisson_ratio != other.poisson_ratio) return "Poisson's ratio";
        if (!std.meta.eql(self.appearance, other.appearance)) return "appearance";
        return if (sameFields(self.properties, other.properties)) null else "set of properties";
    }
};

/// Validate conflicts during check, before an IFC transaction is opened.
pub const Catalog = struct {
    by_name: std.StringHashMapUnmanaged(Material) = .empty,
    /// Set with error.ConflictingMaterialDefinition.
    conflict: struct { name: Text = "", difference: Text = "" } = .{},

    pub fn register(self: *Catalog, a: Alloc, spec: Material) !void {
        const entry = try self.by_name.getOrPut(a, spec.name);
        if (entry.found_existing) {
            if (entry.value_ptr.difference(spec)) |difference| {
                self.conflict = .{ .name = spec.name, .difference = difference };
                return error.ConflictingMaterialDefinition;
            }
        } else entry.value_ptr.* = spec;
    }
};

test "typed materials validate the named schema and positive scalar measurements" {
    const schema = [_]values.Field{
        .{ .name = "name", .value = .{ .symbol = "text" } },
        .{ .name = "category", .value = .{ .symbol = "text" } },
        .{ .name = "density_kg_m3", .value = .{ .symbol = "scalar" } },
        .{ .name = "conductivity_w_mk", .value = .{ .symbol = "scalar" } },
    };
    var fields = [_]values.Field{
        .{ .name = "category", .value = .{ .text = "Metal" } },
        .{ .name = "name", .value = .{ .text = "Demo" } },
        .{ .name = "density_kg_m3", .value = .{ .scalar = 7850 } },
        .{ .name = "conductivity_w_mk", .value = .{ .scalar = 50 } },
    };
    var v = Value{ .record = .{ .name = "Material", .fields = &fields, .schema = &schema } };
    const m = try Material.parse(v);
    try std.testing.expectEqualStrings("Demo", m.name);
    try std.testing.expectEqual(7850, m.density_kg_m3.?);
    try std.testing.expect(m.same(try Material.parse(.{ .record = .{ .name = "material", .fields = &fields } })));
    v.record.name = "ProjectMaterial";
    try std.testing.expect(m.same(try Material.parse(v)));
    try std.testing.expectEqual(50, m.conductivity_w_mk.?);
    fields[2].value = .{ .scalar = 0 };
    try std.testing.expectError(error.ExpectedPositiveMaterialProperty, Material.parse(v));
    fields[2].value = .{ .scalar = 7850 };
    fields[3].value = .{ .scalar = -1 };
    try std.testing.expectError(error.ExpectedPositiveMaterialProperty, Material.parse(v));
    fields[3].value = .{ .scalar = std.math.inf(f64) };
    try std.testing.expectError(error.ExpectedPositiveMaterialProperty, Material.parse(v));
    v.record.schema = schema[0..3];
    try std.testing.expectError(error.InvalidMaterialSchema, Material.parse(v));
    try std.testing.expectError(error.ExpectedMaterialText, Material.parse(.{ .text = "" }));
}

test "a material name has a single meaning across different type codes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var catalog = Catalog{};
    const m = Material{ .name = "Demo", .category = "Metal", .density_kg_m3 = 7850, .conductivity_w_mk = 50 };
    try catalog.register(a, m);
    try catalog.register(a, m);
    const plain = try Material.parse(.{ .text = "Legacy" });
    try catalog.register(a, plain);
    try catalog.register(a, plain);
    try std.testing.expectEqual(2, catalog.by_name.count());
    var conflict = m;
    conflict.category = "Other";
    try std.testing.expectError(error.ConflictingMaterialDefinition, catalog.register(a, conflict));
    conflict = m;
    conflict.density_kg_m3 = 7700;
    try std.testing.expectError(error.ConflictingMaterialDefinition, catalog.register(a, conflict));
    conflict = m;
    conflict.conductivity_w_mk = 60;
    try std.testing.expectError(error.ConflictingMaterialDefinition, catalog.register(a, conflict));
    try std.testing.expectError(error.ConflictingMaterialDefinition, catalog.register(a, .{ .name = m.name }));
}

fn materialWith(key: Text, value: Value) !Material {
    return Material.parse(.{ .record = .{
        .name = "material",
        .fields = &.{
            .{ .name = "name", .value = .{ .text = "Spec" } },
            .{ .name = key, .value = value },
        },
    } });
}

test "optional measured fields preserve absence, reject invalid measurements and affect identity" {
    const base = try Material.parse(.{ .record = .{ .name = "material", .fields = &.{.{ .name = "name", .value = .{ .text = "Spec" } }} } });
    try std.testing.expect(base.same(try Material.parse(.{ .text = "Spec" })));
    inline for (positive_fields) |key| {
        const spec = try materialWith(key, .{ .scalar = 2.5 });
        try std.testing.expectEqual(2.5, @field(spec, key).?);
        try std.testing.expect(!base.same(spec));
        try std.testing.expect(!spec.same(try materialWith(key, .{ .scalar = 3 })));
        try std.testing.expectError(error.ExpectedPositiveMaterialProperty, materialWith(key, .{ .length = 1 }));
        for ([_]f64{ 0, -1, std.math.inf(f64), std.math.nan(f64) }) |n|
            try std.testing.expectError(error.ExpectedPositiveMaterialProperty, materialWith(key, .{ .scalar = n }));
    }
    const ratio = try materialWith("poisson_ratio", .{ .scalar = 0.3 });
    try std.testing.expectEqual(0.3, ratio.poisson_ratio.?);
    try std.testing.expect(!base.same(ratio));
    for ([_]f64{ 0, -0.2, 0.5, 1, std.math.nan(f64) }) |n|
        try std.testing.expectError(error.InvalidPoissonRatio, materialWith("poisson_ratio", .{ .scalar = n }));
    try std.testing.expectError(error.InvalidPoissonRatio, materialWith("poisson_ratio", .{ .angle = 0.25 }));
    try std.testing.expectError(error.InvalidMaterialSchema, materialWith("unknown", .{ .scalar = 1 }));
    try std.testing.expectError(error.InvalidMaterialSchema, materialWith("name", .{ .text = "Dup" }));
    try std.testing.expectError(error.ExpectedMaterialText, materialWith("category", .{ .text = " \t" }));
    try std.testing.expectError(error.ExpectedMaterial, Material.parse(.{ .record = .{ .name = "wall", .fields = &.{} } }));
}

test "rgb validates byte channels and maps them to normalized colour plus opacity" {
    var fields = [_]Field{
        .{ .name = "blue", .value = .{ .scalar = 255 } },
        .{ .name = "red", .value = .{ .scalar = 0 } },
        .{ .name = "green", .value = .{ .scalar = 128 } },
        .{ .name = "opacity", .value = .{ .scalar = 0 } },
    };
    var rgb: Value = .{ .record = .{ .name = "rgb", .fields = fields[0..3] } };
    const solid = try materialWith("appearance", rgb);
    try std.testing.expectEqualDeep(Appearance{ .red = 0, .green = 128.0 / 255.0, .blue = 1, .opacity = 1 }, solid.appearance.?);
    rgb.record.fields = &fields;
    try std.testing.expectEqual(0, (try parseAppearance(rgb)).opacity);
    try std.testing.expect(!solid.same(try materialWith("appearance", rgb)));
    fields[3].value = .{ .scalar = 1 };
    try std.testing.expect(solid.same(try materialWith("appearance", rgb)));
    for ([_]f64{ -0.1, 1.1, std.math.nan(f64) }) |n| {
        fields[3].value = .{ .scalar = n };
        try std.testing.expectError(error.InvalidMaterialAppearance, parseAppearance(rgb));
    }
    fields[3].value = .{ .scalar = 0.6 };
    for ([_]f64{ -1, 256, 0.5, std.math.inf(f64) }) |n| {
        fields[0].value = .{ .scalar = n };
        try std.testing.expectError(error.InvalidMaterialAppearance, parseAppearance(rgb));
    }
    fields[0].value = .{ .length = 10 };
    try std.testing.expectError(error.InvalidMaterialAppearance, parseAppearance(rgb));
    try std.testing.expectError(error.InvalidMaterialAppearance, parseAppearance(.{ .text = "grey" }));
}

test "custom property sets have unordered keys and strongly distinguished property values" {
    const a = Field{ .name = "Grade", .value = .{ .text = "A" } };
    const b = Field{ .name = "Tested", .value = .{ .boolean = false } };
    const c = Field{ .name = "Rate", .value = .{ .scalar = 1 } };
    const d = Field{ .name = "Depth", .value = .{ .length = 0.1 } };
    const e = Field{ .name = "Rotation", .value = .{ .angle = 30 } };
    const stock = Field{ .name = "Stock", .value = .{ .map = &.{ a, b } } };
    const dims = Field{ .name = "Dims", .value = .{ .map = &.{ c, d, e } } };
    const original = try materialWith("properties", .{ .map = &.{ stock, dims } });
    var props = [_]Field{ e, d, c };
    const changed = Field{ .name = "Dims", .value = .{ .map = &props } };
    const reordered = try materialWith("properties", .{ .map = &.{ changed, stock } });
    try std.testing.expect(original.same(reordered));
    props[1].value = .{ .scalar = 0.1 };
    try std.testing.expect(!original.same(reordered));
    props[1].value = .{ .length = 0.2 };
    try std.testing.expect(!original.same(reordered));
    var registry = Catalog{};
    defer registry.by_name.deinit(std.testing.allocator);
    try registry.register(std.testing.allocator, original);
    try std.testing.expectError(error.ConflictingMaterialDefinition, registry.register(std.testing.allocator, reordered));
}

test "custom properties reject empty names, duplicate sets or properties, reserved names and unsupported kinds" {
    const item = Field{ .name = "Valid", .value = .{ .text = "A" } };
    const set = Field{ .name = "Stock", .value = .{ .map = &.{item} } };
    try std.testing.expectError(error.DuplicateMaterialProperty, propertySets(.{ .map = &.{ set, set } }));
    var duplicate = set;
    duplicate.value.map = &.{ item, item };
    try std.testing.expectError(error.DuplicateMaterialProperty, propertySets(.{ .map = &.{duplicate} }));
    try std.testing.expectError(error.InvalidMaterialProperties, propertySets(.{ .map = &.{} }));
    try std.testing.expectError(error.InvalidMaterialProperties, propertySets(.{ .text = "oops" }));
    for ([_]Text{ "Pset_MaterialCommon", "pset_ABC", "Slopifc_Mechanical" }) |name| {
        try std.testing.expectError(error.ReservedMaterialPropertySet, propertySets(.{ .map = &.{.{ .name = name, .value = set.value }} }));
    }
    var bad_set = set;
    bad_set.name = "\t";
    try std.testing.expectError(error.InvalidMaterialProperties, propertySets(.{ .map = &.{bad_set} }));
    bad_set.name = "Stock";
    bad_set.value = .{ .map = &.{} };
    try std.testing.expectError(error.InvalidMaterialProperties, propertySets(.{ .map = &.{bad_set} }));
    var prop = [_]Field{item};
    bad_set.value = .{ .map = &prop };
    prop[0].name = "";
    try std.testing.expectError(error.InvalidMaterialProperties, propertySets(.{ .map = &.{bad_set} }));
    prop[0].name = "Valid";
    for ([_]Value{ .{ .symbol = "test" }, .{ .list = &.{} }, .{ .text = "  " }, .{ .map = &.{item} }, .{ .length = std.math.inf(f64) }, .{ .angle = std.math.nan(f64) } }) |bad| {
        prop[0].value = bad;
        try std.testing.expectError(error.InvalidMaterialProperties, propertySets(.{ .map = &.{bad_set} }));
    }
}
