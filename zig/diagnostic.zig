//! One diagnostic format for native builds, preview and editor checks.
const std = @import("std");
const values = @import("value.zig");
const Value = values.Value;
const Alloc = std.mem.Allocator;
const Text = []const u8;
const Path = []const Text;
pub const Products = std.StringHashMapUnmanaged(values.Span);

pub fn displayName(a: Alloc, path: Path) !Text {
    var output = std.Io.Writer.Allocating.init(a);
    for (path, 0..) |key, i| {
        if (i > 0) try output.writer.writeByte('/');
        for (key) |ch| switch (ch) {
            '~' => try output.writer.writeAll("~0"),
            '/' => try output.writer.writeAll("~1"),
            else => try output.writer.writeByte(ch),
        };
    }
    return output.written();
}

pub fn keys(path: Path) Path {
    return if (path.len > 0 and values.eq(path[0], "objects")) path[1..] else path;
}

pub const Diagnostic = struct {
    file: Text = "",
    line: usize = 1,
    column: usize = 1,
    message: Text = "",

    pub fn fail(d: *Diagnostic, a: Alloc, v: Value, path: Path, comptime format: Text, args: anytype) !void {
        if (v == .record) if (v.record.at) |at| {
            d.file = at.file;
            d.line = at.line;
            d.column = at.column;
        };
        const message = try std.fmt.allocPrint(a, format, args);
        const parts = keys(path);
        d.message = if (parts.len == 0) message else try std.fmt.allocPrint(a, "{s}: {s}", .{ try displayName(a, parts), message });
    }
};

fn choice(v: Value, key: Text) Text {
    const x = values.field(v, key) orelse return "(missing)";
    return if (x == .symbol) x.symbol else @tagName(x);
}

// Narrow a failed validation to its constructor, even inside a library pipe.
pub fn explain(d: *Diagnostic, a: Alloc, v: Value, path: Path, err: anyerror) !void {
    const field = values.field;
    const eq = values.eq;
    var at = v;
    switch (err) {
        error.InvalidPartKind => return d.fail(a, v, path, "part kind :{s} is unsupported for this role. Use :member for members or :fastener for bolts, nuts and washers.", .{choice(v, "kind")}),
        error.UnknownPart => return d.fail(a, v, path, "role :{s} is unsupported on :{s}. Choose {s}.", .{ choice(v, "role"), choice(v, "kind"), if (eq(choice(v, "kind"), "fastener")) @as(Text, ":bolt, :nut or :washer") else ":member, :post, :rafter, :brace or :mullion" }),
        error.MissingComponentArgument, error.UnsupportedComponent => {
            if (v == .record and eq(v.record.name, "part")) {
                if (field(v, "0") == null) return d.fail(a, v, path, "part requires a text code before kind.", .{});
                if (field(v, "kind") == null) return d.fail(a, v, path, "part requires kind: :member or kind: :fastener.", .{});
                if (field(v, "material") == null) return d.fail(a, v, path, "part requires material: with a name or material definition.", .{});
                if (field(v, "body") == null and !eq(choice(v, "role"), "bolt")) return d.fail(a, v, path, "part requires one body. Only :bolt accepts bodies.", .{});
            }
        },
        error.InvalidHipRoof, error.UnsupportedRoof, error.InvalidFloor, error.InvalidShellLevels, error.ExpectedRectangle, error.DuplicateLevel, error.CollapsedWallInterior => {
            const name: Text = switch (err) {
                error.InvalidHipRoof, error.UnsupportedRoof => "roof",
                error.InvalidFloor => "floor",
                else => "walls",
            };
            while (at == .record and !eq(at.record.name, name)) at = field(at, "0") orelse break;
            if (err == error.InvalidHipRoof) return d.fail(a, at, path, "roof got :{s}. Use :hip with a pitch strictly between 0deg and 90deg.", .{choice(at, "1")});
        },
        error.InvalidProfile, error.InvalidProfileWinding, error.SelfIntersectingProfile, error.DegenerateProfile, error.CollapsedTube, error.InvalidTee, error.NonpositiveDimension, error.ExpectedPositiveLength => {
            if (field(v, "body")) |body| {
                if (@import("frames.zig").body(body, 0)) |solid| at = solid.profile else |_| {}
            }
            if (at == .record and eq(at.record.name, "profile")) at = field(at, "0") orelse at;
            if (at == .record and (err == error.NonpositiveDimension or err == error.ExpectedPositiveLength)) {
                for (at.record.fields) |f| {
                    if (f.value != .length or f.value.length > 0 or eq(f.name, "sill")) continue;
                    const key: Text = if (eq(f.name, "0")) "width" else if (eq(f.name, "1")) "depth" else f.name;
                    return d.fail(a, at, path, "{s} {s} is {d} mm. Supply a positive length.", .{ at.record.name, key, f.value.length * 1000 });
                }
            }
        },
        else => {},
    }
    return d.fail(a, at, path, "{s}", .{reason(err)});
}

fn reason(err: anyerror) Text {
    return switch (err) {
        error.ConflictingLevel => "Each level name must have one consistent elevation.",
        error.ExpectedNamedLevel => "Use a named level, e.g. level(\"Ground\", 0m).",
        error.ExpectedWallHeight, error.InvalidWallHeight => "Provide a positive height or a top level above the wall base.",
        error.ExpectedPositiveMaterialProperty => "Material density, conductivity, specific heat, Young's modulus and yield strength must be positive finite numbers in SI units.",
        error.ExpectedMaterialText => "Use nonblank text for material names and categories.",
        error.InvalidPoissonRatio => "Use a Poisson ratio greater than 0 and less than 0.5.",
        error.InvalidMaterialAppearance => "Use rgb(red, green, blue, opacity: ...) with integer channels from 0 to 255 and optional opacity from 0 to 1.",
        error.InvalidMaterialProperties => "Use nonempty named property sets containing text, Boolean or numeric values with supported units.",
        error.DuplicateMaterialProperty => "Use unique names for property sets and their properties.",
        error.ReservedMaterialPropertySet => "Choose a custom property set name without the reserved Pset_ prefix.",
        error.ConflictingMaterialDefinition => "A material name must have one consistent definition throughout the assembly.",
        error.InvalidMaterialSchema, error.ExpectedMaterial => "Supply a material name, a material(...) definition or a record with name, category, density_kg_m3 and conductivity_w_mk.",
        error.ExpectedLayerSet => "Supply a length or layers(name, [layer(material, thickness), ...]).",
        error.InvalidLayerSetName => "Use nonblank text for the layer set name.",
        error.EmptyLayerSet => "Supply at least one layer in layers(...).",
        error.ExpectedLayer => "Use layer(material, thickness) for each item in a layer set.",
        error.InvalidLayerThickness => "Each layer thickness and the total must be positive finite lengths.",
        error.ConflictingLayerSetDefinition => "Reuse the same ordered materials and thicknesses for a layer set name.",
        error.MaterialWithLayerSet => "Remove the material argument when using layers(...). Each layer already specifies its material.",
        error.FoldedSweep => "The section reaches the bend axis. Reduce its radial extent or increase the radius.",
        error.InvalidProfileWinding, error.SelfIntersectingProfile, error.DegenerateProfile => "Use a simple counterclockwise ring with distinct, non-collinear consecutive points.",
        error.UnsupportedHostOrientation => "Only parts and assemblies of parts support oriented placement.",
        error.LevelConstrainedMove => "Change the shell levels instead of translating a level-constrained shell vertically.",
        error.CollapsedTube => "The tube wall leaves no hollow section. Reduce the wall thickness.",
        error.OpeningOutsideWall => "An opening extends beyond its host wall.",
        error.ExpectedAssembly => "Wrap the model in assemble with named members or a keyed map.",
        error.EmptyAssembly => "The model is empty. Supply at least one product in assemble.",
        error.ProductLimit => "Product 1,000,001 exceeds the model limit of 1,000,000 products.",
        error.ComponentDepth => "Component nesting exceeds 64 levels. Flatten a group or combine placements.",
        error.LevelLimit => "More than 512 named levels. Reuse a level or reduce the number of storeys.",
        error.InvalidComponentPath => "Use nonempty keys and at most 64 nested groups.",
        error.UnsupportedComponent => "Expected a part, wall or keyed assembly. Check the component arguments.",
        error.MissingComponentArgument, error.MissingShellArgument => "A required argument is missing. Check the component signature.",
        error.ExpectedRectangle => "Use walls(rect(width, depth), thickness, from: base, to: top). Move the completed shell.",
        error.ExpectedWallShell => "Supply the result of walls, optionally with a floor or hosted openings.",
        error.InvalidShellLevels, error.DuplicateLevel => "Choose two distinct named levels with the top above the base.",
        error.InvalidHipRoof, error.UnsupportedRoof, error.HipRoofPrecision => "Only one :hip roof is supported. Use a pitch strictly between 0deg and 90deg.",
        error.InvalidFloor => "Use one floor with a thickness or layers. A floor cannot take holes.",
        error.CollapsedWallInterior => "Wall thickness must be less than both rectangle dimensions.",
        error.InvalidWallLength => "Use two distinct, finite endpoints for the wall.",
        error.InvalidSideSchedule, error.UnknownWallSide => "Use one keyed opening map per side, named south, east, north or west.",
        error.ExpectedWindowSchedule, error.ExpectedDoorOrWindow => "Supply a keyed map of windows or doors placed with at(station).",
        error.ExpectedPoint => "Expected a pair of lengths such as (0m, 1m).",
        error.ExpectedNumber => "Use a finite scalar without units.",
        error.ExpectedPositiveLength, error.NonpositiveDimension => "Use a positive finite length such as 100mm.",
        error.ExpectedText => "Use nonempty text in double quotes.",
        error.ExpectedSymbol => "Use a symbol such as :member.",
        error.InvalidProfile => "Use a ring of 3 to 512 points.",
        error.InvalidTee => "The web and flange must be thinner than the section width and depth respectively.",
        error.ExpectedBoltHeadAndShank, error.InvalidBolt => "Supply circular head and shank bodies matching the bolt diameter and length.",
        error.ExpectedHexNut, error.InvalidNutBore => "Use a hexagon with one centred bore smaller than its across-flats dimension.",
        else => @import("frames.zig").reason(err),
    };
}
