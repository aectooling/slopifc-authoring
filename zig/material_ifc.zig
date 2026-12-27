//! IFC4 material library shared by the component and layer exporters.
//! All caches are local to one model transaction. The assembly validator has
//! already checked that a material name denotes one definition in this model.
const std = @import("std");
const ifc = @import("slopifc");
const materials = @import("material.zig");
const values = @import("value.zig");

const Id = u64;
const Text = []const u8;
const Unit = enum {
    none,
    metre,
    kilogram,
    watt,
    kelvin,
    joule,
    newton,
    pascal,
    radian,
    density,
    conductivity,
    heat_capacity,
    modulus,
};

pub const Writer = WriterFor(ifc.Transaction);

/// Both the component transaction and the residential batch expose create().
/// Passing the owning sink keeps batch IDs and shared unit references aligned.
pub fn WriterFor(comptime Sink: type) type {
    return struct {
        const Self = @This();
        a: std.mem.Allocator,
        tx: Sink,
        context: Id,
        ids: std.StringHashMapUnmanaged(Id) = .empty,
        styles: std.AutoHashMapUnmanaged([4]u64, Id) = .empty,
        units: [std.meta.fieldNames(Unit).len]Id = @splat(0),

        fn unit(w: *Self, comptime kind: Unit) !Id {
            // Transaction.put encodes a null entity reference as a zero Id.
            if (kind == .none) return 0;
            const slot = &w.units[@backingInt(kind)];
            if (slot.* != 0) return slot.*;
            slot.* = switch (kind) {
                .none => unreachable,
                .metre => try w.tx.create("IfcSIUnit", .{ .derived, .LENGTHUNIT, null, .METRE }),
                .kilogram => try w.tx.create("IfcSIUnit", .{ .derived, .MASSUNIT, .KILO, .GRAM }),
                .watt => try w.tx.create("IfcSIUnit", .{ .derived, .POWERUNIT, null, .WATT }),
                .kelvin => try w.tx.create("IfcSIUnit", .{ .derived, .THERMODYNAMICTEMPERATUREUNIT, null, .KELVIN }),
                .joule => try w.tx.create("IfcSIUnit", .{ .derived, .ENERGYUNIT, null, .JOULE }),
                .newton => try w.tx.create("IfcSIUnit", .{ .derived, .FORCEUNIT, null, .NEWTON }),
                .pascal => try w.tx.create("IfcSIUnit", .{ .derived, .PRESSUREUNIT, null, .PASCAL }),
                .radian => try w.tx.create("IfcSIUnit", .{ .derived, .PLANEANGLEUNIT, null, .RADIAN }),
                .density => try w.tx.create("IfcDerivedUnit", .{ .{
                    try w.exponent(.kilogram, 1), try w.exponent(.metre, -3),
                }, .MASSDENSITYUNIT, null }),
                // IFC4 has no THERMALCONDUCTIVITYUNIT enumerator.
                .conductivity => try w.tx.create("IfcDerivedUnit", .{ .{
                    try w.exponent(.watt, 1), try w.exponent(.metre, -1), try w.exponent(.kelvin, -1),
                }, .USERDEFINED, "Thermal conductivity" }),
                .heat_capacity => try w.tx.create("IfcDerivedUnit", .{ .{
                    try w.exponent(.joule, 1), try w.exponent(.kilogram, -1), try w.exponent(.kelvin, -1),
                }, .SPECIFICHEATCAPACITYUNIT, null }),
                .modulus => try w.tx.create("IfcDerivedUnit", .{ .{
                    try w.exponent(.newton, 1), try w.exponent(.metre, -2),
                }, .MODULUSOFELASTICITYUNIT, null }),
            };
            return slot.*;
        }

        fn exponent(w: *Self, comptime kind: Unit, power: i64) !Id {
            return w.tx.create("IfcDerivedUnitElement", .{ try w.unit(kind), power });
        }

        pub fn surface(w: *Self, look: materials.Appearance) !Id {
            const key = [4]u64{ @bitCast(look.red), @bitCast(look.green), @bitCast(look.blue), @bitCast(look.opacity) };
            const cached = try w.styles.getOrPut(w.a, key);
            if (cached.found_existing) return cached.value_ptr.*;
            const colour = try w.tx.create("IfcColourRgb", .{ null, look.red, look.green, look.blue });
            const rendering = try w.tx.create("IfcSurfaceStyleRendering", .{ colour, 1 - look.opacity, null, null, null, null, null, null, .NOTDEFINED });
            cached.value_ptr.* = try w.tx.create("IfcSurfaceStyle", .{ null, .BOTH, .{rendering} });
            return cached.value_ptr.*;
        }

        /// Attach a reusable surface style to a solid in a shape representation.
        pub fn style(w: *Self, item: Id, appearance: materials.Appearance) !void {
            _ = try w.tx.create("IfcStyledItem", .{ item, .{try w.surface(appearance)}, null });
        }

        /// Only create units and property sets for measurements actually supplied.
        fn measured(w: *Self, id: Id, set: Text, fields: anytype) !void {
            var props: [fields.len]Id = undefined;
            var count: usize = 0;
            inline for (fields) |field| {
                const name, const kind, const number, const dimension = field;
                if (number) |v| {
                    props[count] = try w.tx.create("IfcPropertySingleValue", .{ name, null, ifc.typed(kind, v), try w.unit(dimension) });
                    count += 1;
                }
            }
            if (count > 0) _ = try w.tx.create("IfcMaterialProperties", .{ set, null, props[0..count], id });
        }

        pub fn custom(w: *Self, field: values.Field) !Id {
            const v = field.value;
            return switch (v) {
                .text => w.tx.create("IfcPropertySingleValue", .{ field.name, null, ifc.typed("IFCTEXT", v.text), null }),
                .boolean => w.tx.create("IfcPropertySingleValue", .{ field.name, null, ifc.typed("IFCBOOLEAN", v.boolean), null }),
                .scalar => w.tx.create("IfcPropertySingleValue", .{ field.name, null, ifc.typed("IFCREAL", v.scalar), null }),
                .length => w.tx.create("IfcPropertySingleValue", .{ field.name, null, ifc.typed("IFCLENGTHMEASURE", v.length), try w.unit(.metre) }),
                .angle => w.tx.create("IfcPropertySingleValue", .{ field.name, null, ifc.typed("IFCPLANEANGLEMEASURE", v.angle * (std.math.pi / 180.0)), try w.unit(.radian) }),
                .pressure => w.tx.create("IfcPropertySingleValue", .{ field.name, null, ifc.typed("IFCPRESSUREMEASURE", v.pressure), try w.unit(.pascal) }),
                .density => w.tx.create("IfcPropertySingleValue", .{ field.name, null, ifc.typed("IFCMASSDENSITYMEASURE", v.density), try w.unit(.density) }),
                .conductivity => w.tx.create("IfcPropertySingleValue", .{ field.name, null, ifc.typed("IFCTHERMALCONDUCTIVITYMEASURE", v.conductivity), try w.unit(.conductivity) }),
                .specific_heat => w.tx.create("IfcPropertySingleValue", .{ field.name, null, ifc.typed("IFCSPECIFICHEATCAPACITYMEASURE", v.specific_heat), try w.unit(.heat_capacity) }),
                else => error.UnsupportedMaterialProperty,
            };
        }

        pub fn materialOf(w: *Self, m: materials.Material) !Id {
            const cached = try w.ids.getOrPut(w.a, m.name);
            if (cached.found_existing) return cached.value_ptr.*;
            const id = try w.tx.create("IfcMaterial", .{ m.name, null, m.category });
            cached.value_ptr.* = id;
            if (m.appearance) |look| {
                const item = try w.tx.create("IfcStyledItem", .{ null, .{try w.surface(look)}, null });
                const rep = try w.tx.create("IfcStyledRepresentation", .{ w.context, "Style", "Material", .{item} });
                _ = try w.tx.create("IfcMaterialDefinitionRepresentation", .{ null, null, .{rep}, id });
            }
            try w.measured(id, "Pset_MaterialCommon", .{
                .{ "MassDensity", "IFCMASSDENSITYMEASURE", m.density_kg_m3, Unit.density },
            });
            try w.measured(id, "Pset_MaterialThermal", .{
                .{ "ThermalConductivity", "IFCTHERMALCONDUCTIVITYMEASURE", m.conductivity_w_mk, Unit.conductivity },
                .{ "SpecificHeatCapacity", "IFCSPECIFICHEATCAPACITYMEASURE", m.specific_heat_j_kgk, Unit.heat_capacity },
            });
            try w.measured(id, "Pset_MaterialMechanical", .{
                .{ "YoungModulus", "IFCMODULUSOFELASTICITYMEASURE", m.young_modulus_pa, Unit.modulus },
                .{ "PoissonRatio", "IFCPOSITIVERATIOMEASURE", m.poisson_ratio, Unit.none },
            });
            // IFC4 defines YieldStress for steel. Other categories keep the same
            // physical measure in an application property set.
            const steel = std.ascii.eqlIgnoreCase(m.category orelse "", "steel");
            try w.measured(id, if (steel) "Pset_MaterialSteel" else "Slopifc_Mechanical", .{
                .{ "YieldStress", "IFCPRESSUREMEASURE", m.yield_strength_pa, Unit.pascal },
            });
            for (m.properties) |set| {
                const props = try w.a.alloc(Id, set.value.map.len);
                for (set.value.map, props) |field, *prop| prop.* = try w.custom(field);
                _ = try w.tx.create("IfcMaterialProperties", .{ set.name, null, props, id });
            }
            return id;
        }
    };
}
