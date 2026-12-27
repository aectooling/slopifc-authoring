//! Shared completion, signature help and reference data. Allocate entries in a
//! session arena. Source declarations borrow the embedded libraries via the AST.
const std = @import("std");
const parser = @import("parser.zig");
const values = @import("value.zig");
const Allocator = std.mem.Allocator;
const Text = []const u8;
const List = std.ArrayList(Entry);

pub const Entry = struct {
    module: Text = "",
    name: Text,
    kind: Text = "function",
    signature: Text,
    parameters: []const Text = &.{},
    parameter_help: []const Text = &.{},
    /// Leading arguments that cannot be supplied by name.
    positional_count: usize = 0,
    documentation: Text,
    // One-based source coordinates. Native declarations have no source span.
    line: usize = 0,
    column: usize = 0,
};

// Geometry constructors are lowered by the exporter. List their supported
// call shapes here, including which arguments must be named.
const primitives = [_]struct { Text, Text, Text }{
    .{ "if", "condition yes no", "Evaluate only the branch selected by a Boolean condition." },
    .{ "record", "fields:...", "Define a record type with named fields and type symbols." },
    .{ "count", "scalar", "Require a nonnegative whole number." },
    .{ "ceil_count", "scalar", "Round a nonnegative scalar up to a whole number." },
    .{ "floor_count", "scalar", "Round a nonnegative scalar down to a whole number." },
    .{ "round_to", "value step", "Round to a positive step with matching units. Ties go to the even multiple." },
    .{ "sin", "angle", "Sine of an angle, exact at multiples of 90deg." },
    .{ "cos", "angle", "Cosine of an angle, exact at multiples of 90deg." },
    .{ "tan", "angle", "Tangent of an angle. Odd multiples of 90deg are undefined." },
    .{ "atan2", "y x", "Angle from +X to (x, y). Use matching dimensions and at least one nonzero coordinate." },
    .{ "sqrt", "scalar", "Square root of a nonnegative scalar." },
    .{ "abs", "value", "Absolute value with the original units." },
    .{ "min", "a b", "Smaller of two numbers with matching dimensions." },
    .{ "max", "a b", "Larger of two numbers with matching dimensions." },
    .{ "mod", "a b", "Nonnegative remainder with the original units. Use matching dimensions and a nonzero divisor." },
    .{ "text", "value", "Format an integer or a length in millimetres as text." },
    .{ "repeat", "n fn", "Call a function for each index from zero to n minus one, keyed by its decimal text. Zero gives an empty map." },
    .{ "filter", "collection fn", "Keep list items or map entries whose values satisfy the predicate, preserving order and keys." },
    .{ "runs", "range fn every:?", "Group consecutive integers satisfying a predicate into inclusive (first, last) pairs keyed by text(first)." },
    .{ "map", "collection fn", "Transform each item of a list or each value of a map, preserving keys." },
    .{ "merge", "a b", "Join two maps. Duplicate keys are errors." },
    .{ "lookup", "map key", "Read a map by text key. A missing key is an error." },
    .{ "to_map", "list", "Build a map from a list of (text, value) pairs with unique keys." },
    .{ "assemble", "members", "Group a keyed map or named members. Empty groups vanish. The model must contain a product." },
    .{ "part", "code kind: role:? material: body:? bodies:? diameter:? length:?", "Define a reusable part. Pass a material name, a material(...) definition or a four-field material record. Supply a body, or named head and shank bodies with bolt dimensions." },
    .{ "place", "component position on:?", "Place a component at a 3D point or in a local frame, optionally relative to a named storey." },
    .{ "move", "body x y z?", "Translate a frame, body or occurrence by two or three lengths." },
    .{ "rect", "width depth", "Start a rectangular footprint." },
    .{ "walls", "footprint thickness from: to: material:?", "Raise perimeter walls between two levels. Use a thickness with optional material, or a layers(...) definition." },
    .{ "wall", "start end thickness height:? from:? to:? material:?", "Draw a straight wall with a height or top level and optional base level. Use a thickness with optional material, or a layers(...) definition." },
    .{ "host", "wall openings? south:? east:? north:? west:?", "Attach a marked opening map to a wall, or use named side maps on a shell." },
    .{ "at", "opening station", "Locate the opening's leading edge along the wall from its start." },
    .{ "window", "width height:? sill:? panes:? frame_width:? frame_depth:?", "Define a window including its frame. Set the sill above the wall base." },
    .{ "door", "width height:? frame_width:? frame_depth:?", "Define a door opening at the wall base." },
    .{ "floor", "shell thickness material:?", "Add a floor slab to a rectangular shell. Use a thickness with optional material, or a layers(...) definition." },
    .{ "roof", "shell kind pitch:", "Add a :hip roof with pitch strictly between 0deg and 90deg." },
    .{ "circle", "diameter", "Draw a circular section by diameter." },
    .{ "chs", "diameter wall:", "Define a circular hollow section by outside diameter and wall thickness." },
    .{ "rhs", "width height wall:", "Define a rectangular hollow section by outside dimensions and wall thickness." },
    .{ "tee", "width height web: flange:", "Define a T section with web and flange thicknesses." },
    .{ "regular_polygon", "sides across_flats:", "Size a regular polygon by its distance across flats." },
    .{ "hole", "centre diameter", "Define a circular void at a section point." },
    .{ "profile", "outline holes:?", "Make a member section from a ring, or a hex nut from a polygon and bore." },
    .{ "frame", "origin z: x:", "Project X perpendicular to Z to form a right-handed frame." },
    .{ "plane", "plane", "Use :xy, :yz, :zx or three ordered 3D points." },
    .{ "rotate", "frame axis: angle:", "Rotate axes about a parent direction at the frame origin." },
    .{ "orient", "body frame", "Transform a member solid in part coordinates." },
    .{ "rectangle", "width height", "Draw a centred rectangular section." },
    .{ "ring", "points", "Close a simple counterclockwise polygon of 2D points." },
    .{ "line", "start end", "Directed segment between two 3D points." },
    .{ "arc", "start through end", "Circular bend through three points in order." },
    .{ "path", "segments", "Join forward collinear lines, or wrap one circular arc." },
    .{ "sweep", "section path x:", "Sweep with fixed X. For bends use the plane normal." },
    .{ "extrude", "section length along:?", "Sweep a section along local positive Z. Only :local_z is supported." },
};

fn parameterHelp(func: Text, arg: Text) Text {
    if (values.eq(func, "runs") and values.eq(arg, "every")) return "Split before every multiple of this positive integer.";
    if (values.eq(func, "repeat") and values.eq(arg, "n")) return "Nonnegative whole number of calls.";
    if ((values.eq(func, "frame") and values.known(arg, "x z")) or (values.eq(func, "rotate") and values.eq(arg, "axis")) or (values.eq(func, "sweep") and values.eq(arg, "x"))) return "Direction as :x, :y, :z or a triple of scalars.";
    const group = values.eq(func, "physical") or values.eq(func, "thermal") or values.eq(func, "mechanical");
    if (values.eq(arg, "material") and (group or values.eq(func, "appearance") or values.eq(func, "properties")))
        return "Input material, supplied automatically when piped.";
    if (values.eq(func, "appearance") and values.eq(arg, "colour")) return "Surface colour and optional opacity from rgb(...).";
    if (values.eq(func, "properties")) {
        if (values.eq(arg, "name")) return "Project property set name. Pset_ names and Slopifc_Mechanical are reserved.";
        if (values.eq(arg, "fields")) return "Nonempty map of new text, Boolean or numeric properties with optional units.";
    }
    if (values.eq(func, "detached")) {
        if (values.eq(arg, "materials")) return "Map residential material roles to project material definitions.";
        if (values.eq(arg, "constructions")) return "Map wall, floor and roof roles to ordered layer sets. Keep each role's total thickness.";
    }
    if (values.eq(func, "material") or group) {
        const descriptions = .{
            .{ "name", "Nonblank material name. Reuse the same definition within an assembly." },
            .{ "category", "Nonblank text identifying the material category." },
            .{ "density", "Positive mass density in kg/m³. Write 7850kg/m3 or 7.85g/cm3." },
            .{ "conductivity", "Positive thermal conductivity in W/(m·K). Write 50W/mK." },
            .{ "specific_heat", "Positive specific heat capacity in J/(kg·K). Write 470J/kgK or 0.47kJ/kgK." },
            .{ "young_modulus", "Young's modulus in Pa, kPa, MPa or GPa. Write 210GPa." },
            .{ "yield_strength", "Yield strength in Pa, kPa, MPa or GPa. Write 355MPa." },
            .{ "density_kg_m3", "Positive mass density in kg/m³." },
            .{ "conductivity_w_mk", "Positive thermal conductivity in W/(m·K)." },
            .{ "specific_heat_j_kgk", "Positive specific heat capacity in J/(kg·K)." },
            .{ "young_modulus_pa", "Positive Young's modulus in pascals (Pa)." },
            .{ "poisson_ratio", "Dimensionless Poisson ratio greater than 0 and less than 0.5." },
            .{ "yield_strength_pa", "Positive yield strength in pascals (Pa)." },
            .{ "appearance", "Surface colour and opacity from rgb(...)." },
            .{ "properties", "Named maps of text, Boolean or numeric properties with optional units. Avoid reserved Pset_ names." },
        };
        inline for (descriptions) |pair| if (values.eq(arg, pair[0])) return pair[1];
    }
    if (values.eq(func, "rgb")) return if (values.eq(arg, "opacity")) "Opacity from 0 (transparent) to 1 (opaque)." else "Integer colour channel from 0 to 255.";
    if (values.eq(func, "layer") and values.eq(arg, "thickness")) return "Positive length of the layer.";
    if (values.eq(func, "layers") and values.eq(arg, "items")) return "Nonempty ordered list of layer(...) values.";
    if (values.eq(func, "wall") or values.eq(func, "walls") or values.eq(func, "floor")) {
        if (values.eq(arg, "thickness")) return "Positive length or a layers(...) definition.";
        if (values.eq(arg, "material")) return "Assign a single material only when thickness is a length.";
    }
    return "";
}

fn native(a: Allocator, module: Text, name: Text, required: Text, optional: Text, doc: Text) !Entry {
    var names: std.ArrayList(Text) = .empty;
    var out = std.Io.Writer.Allocating.init(a);
    const w = &out.writer;
    try w.print("{s}(", .{name});
    for ([_]Text{ required, optional }, 0..) |group, i| {
        var it = std.mem.tokenizeScalar(u8, group, ' ');
        while (it.next()) |arg| {
            if (names.items.len != 0) try w.writeAll(", ");
            try names.append(a, std.mem.trimEnd(u8, arg, ":?."));
            try w.writeAll(arg);
            if (i == 1) try w.writeAll(":?");
        }
    }
    try w.writeByte(')');
    const help = try a.alloc(Text, names.items.len);
    for (names.items, help) |arg, *hint| hint.* = parameterHelp(name, arg);
    return .{ .module = module, .name = name, .signature = out.written(), .parameters = names.items, .parameter_help = help, .documentation = doc };
}

fn summary(name: Text) Text {
    const descriptions = .{
        .{ "material", "Define a named material. Physical properties use SI units. Use rgb(...) for appearance and a map of named maps for custom property sets." },
        .{ "material_name", "Read the text name from a material reference or definition." },
        .{ "physical", "Add mass density to a material. The input stays unchanged." },
        .{ "thermal", "Add thermal conductivity, specific heat capacity or both. Supply at least one new field." },
        .{ "mechanical", "Add one or more mechanical properties to a material. Existing fields cannot be replaced." },
        .{ "appearance", "Set the surface colour and opacity with rgb(...). Physical properties stay unchanged." },
        .{ "properties", "Add a named property set or extend it with new keys. Duplicate keys are errors." },
        .{ "rgb", "Use integer red, green and blue channels from 0 to 255. Opacity runs from 0 (transparent) to 1 (opaque, the default)." },
        .{ "layer", "Pair a material with a positive layer thickness." },
        .{ "layers", "Build a named stack of ordered layers. Read the total length with .thickness." },
        .{ "insulated_wall", "Build a demonstration wall with facing brick, mineral wool, concrete and plasterboard. Pass the insulation thickness as a length." },
        .{ "grid", "Name orthogonal axes with maps of lengths. Use axes.at(column, row, level) to locate a point." },
        .{ "to_survey", "Convert model XYZ to survey easting, northing and height." },
        .{ "to_model", "Convert surveyed easting, northing and height to local XYZ." },
        .{ "control_mark", "Check a local XYZ against surveyed easting, northing and height." },
        .{ "survey_map", "Map a local anchor into survey metres. Specify grid_bearing clockwise from grid north to project +Y, or a second control mark." },
        .{ "project", "Attach grids, named storeys and one optional survey mapping to a complete model." },
        .{ "level", "Declare a named level at an elevation, or pass the elevation alone." },
        .{ "plot", "Describe site dimensions, street, planting and optional project metadata." },
        .{ "storey_plan", "Collect partitions, joins and openings at one level." },
        .{ "gable", "Specify a pitched roof with tile, dormer and chimney details." },
        .{ "garage", "Describe the garage extents, floor and roof pitch." },
        .{ "straight_stair", "Specify risers, going, start position and stairwell." },
        .{ "detached", "Combine site, storeys, roof, rooms and fittings into a detached house." },
        .{ "rectangular", "Build an RHS section from a RectTube specification." },
        .{ "circular", "Build a CHS section from a RoundTube specification." },
        .{ "flanged", "Build a T section from a Tee specification." },
        .{ "mullion", "Create an unplaced RHS mullion. Use one code per finished length." },
        .{ "unit", "Build a casement window at a given sill elevation." },
        .{ "at_centre", "Place a casement by its centre station measured from the wall start." },
        .{ "schedule", "Resolve Station rows against a window type map, preserving occurrence marks." },
        .{ "catalog", "Stock casements keyed by window code." },
        .{ "bolt", "Make an unthreaded bolt with a head and a shank along local positive Z." },
        .{ "washer", "Make a circular washer from its bore, outside diameter and thickness." },
        .{ "nut", "Make a hexagonal nut with a circular bore." },
        .{ "pair", "Assemble a bolt and washer as separate countable occurrences." },
    };
    inline for (descriptions) |pair| if (values.eq(name, pair[0])) return pair[1];
    return "";
}

fn declaration(a: Allocator, module: Text, node: *const parser.Node) !Entry {
    const expr = node.children[0];
    var result = Entry{ .module = module, .name = node.value, .kind = "value", .line = node.line, .column = node.column, .signature = node.value, .documentation = summary(node.value) };
    if (expr.kind == .lambda) {
        result.kind = "function";
        result.parameters = expr.params;
        if (expr.requiredParams() < expr.params.len) {
            const help = try a.alloc(Text, expr.params.len);
            for (expr.param_labels, help, 0..) |label, *hint, i| {
                hint.* = if (i < expr.requiredParams()) "" else try std.fmt.allocPrint(a, "Optional, pass by name. Default is {s}.", .{std.mem.trim(u8, label[std.mem.findScalar(u8, label, ':').? + 1 ..], " \t\r\n")});
            }
            result.parameter_help = help;
        }
        result.signature = try std.fmt.allocPrint(a, "{s}({s})", .{ node.value, try std.mem.join(a, ", ", expr.param_labels) });
    } else if (expr.kind == .call and values.eq(expr.value, "record")) {
        const names = try a.alloc(Text, expr.children.len);
        var out = std.Io.Writer.Allocating.init(a);
        try out.writer.print("{s}(", .{node.value});
        for (expr.children, names, 0..) |arg, *name, i| {
            name.* = arg.value;
            if (i != 0) try out.writer.writeAll(", ");
            try out.writer.print("{s}: :{s}", .{ arg.value, arg.children[0].value });
        }
        try out.writer.writeByte(')');
        result.kind = "record";
        result.signature = out.written();
        result.parameters = names;
        result.documentation = try std.fmt.allocPrint(a, "Construct a {s} record using all named fields.", .{node.value});
    } else if (expr.kind == .call and values.eq(expr.value, "_stock") and expr.children.len == 3) {
        const args = expr.children;
        const panes = args[2].children[0].value;
        result.documentation = try std.fmt.allocPrint(a, "Casement, {s} × {s}, {s} pane{s}.", .{ args[0].children[0].value, args[1].children[0].value, panes, if (values.eq(panes, "1")) @as(Text, "") else "s" });
    } else if (expr.kind == .call and !std.mem.startsWith(u8, expr.value, "_")) {
        var out = std.Io.Writer.Allocating.init(a);
        if (values.eq(expr.value, "material") and expr.children.len > 0 and expr.children[0].children[0].kind == .string) {
            try out.writer.print("{s} (illustrative values)", .{expr.children[0].children[0].value});
        } else try out.writer.print("Stock {s}", .{expr.value});
        var first = true;
        for (expr.children) |arg| {
            if (arg.children[0].kind != .number) continue;
            try out.writer.print("{s}{s} {s}", .{ if (first) @as(Text, " with ") else ", ", arg.value, arg.children[0].value });
            first = false;
        }
        try out.writer.writeByte('.');
        result.documentation = out.written();
    }
    if (result.documentation.len == 0) result.documentation = try std.fmt.allocPrint(a, "Public {s} from {s}.", .{ result.kind, module });
    return result;
}

pub fn entries(a: Allocator) ![]const Entry {
    var result: List = .empty;
    for (primitives) |p| {
        var e = try native(a, "", p[0], p[1], "", p[2]);
        // Numeric and collection helpers accept names via Engine.bind. Geometry
        // lowering uses positional indices until the first named argument.
        const accepts_names = values.known(e.name, values.numeric_helpers) or values.known(e.name, values.collection_helpers);
        if (!accepts_names) {
            var it = std.mem.tokenizeScalar(u8, p[1], ' ');
            while (it.next()) |arg| {
                if (std.mem.indexOfScalar(u8, arg, ':') != null) break;
                e.positional_count += 1;
            }
            if (values.eq(e.name, "record")) e.positional_count = e.parameters.len;
        }
        try result.append(a, e);
    }
    for (values.signatures) |sig| {
        const dot = std.mem.indexOfScalar(u8, sig.name, '.');
        const module = if (dot) |i| try std.fmt.allocPrint(a, "std:{s}", .{sig.name[0..i]}) else "";
        const name = if (dot) |i| sig.name[i + 1 ..] else sig.name;
        try result.append(a, try native(a, module, name, sig.required, sig.optional, summary(name)));
    }
    inline for (.{ "std:schedules", "std:profiles", "std:fittings", "std:windows", "std:materials", "std:roofs", "std:stairs" }) |module| {
        var diag = parser.Diagnostic{};
        const tree = try parser.parse(a, @embedFile(module), true, &diag);
        for (tree.children) |node| {
            if (node.kind != .bind or std.mem.startsWith(u8, node.value, "_")) continue;
            try result.append(a, try declaration(a, module, node));
        }
    }
    return result.items;
}

pub fn markdown(a: Allocator) !Text {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var out = std.Io.Writer.Allocating.init(a);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("# .slopifc API reference\n\nGenerated from the Zig catalog and bundled libraries. Edit their sources to update this reference.\n\nA trailing \x60:\x60 marks a named argument, \x60?\x60 means optional and \x60...\x60 allows more fields. Record fields show their type symbols. A pipeline supplies the first argument.\n\nImport a module with \x60import \"std:windows\" as win\x60, then use its alias, for example \x60win.unit(win.W18, 900mm)\x60.\n");
    var previous: ?Text = null;
    for (try entries(arena.allocator())) |e| {
        if (previous == null or !values.eq(previous.?, e.module)) {
            try w.print("\n## {s}\n\n", .{if (e.module.len == 0) "Built-ins" else e.module});
            previous = e.module;
        }
        try w.print("- \x60{s}\x60 — {s}\n", .{ e.signature, e.documentation });
        if (e.parameter_help.len > 0) {
            for (e.parameters, e.parameter_help) |param, hint| {
                if (hint.len != 0) try w.print("  - \x60{s}\x60 — {s}\n", .{ param, hint });
            }
        }
    }
    return out.toOwnedSlice();
}

test "editor entries use public source signatures and native names" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const all = try entries(arena.allocator());
    const doc = try markdown(std.testing.allocator);
    defer std.testing.allocator.free(doc);
    var found: usize = 0;
    for (all, 0..) |e, i| {
        try std.testing.expect(e.documentation.len > 0 and e.name[0] != '_');
        try std.testing.expect(std.mem.indexOf(u8, doc, e.signature) != null);
        for (all[0..i]) |p| try std.testing.expect(!values.eq(e.module, p.module) or !values.eq(e.name, p.name));
        if (values.eq(e.name, "Station")) {
            try std.testing.expectEqualStrings("std:windows", e.module);
            try std.testing.expectEqualStrings("Station(code: :text, centre: :length, sill: :length)", e.signature);
            try std.testing.expectEqualStrings("centre", e.parameters[1]);
            try std.testing.expect(e.line > 0 and e.column == 1);
            found += 1;
        } else if (values.eq(e.name, "W18")) {
            try std.testing.expectEqualStrings("Casement, 1800mm × 1350mm, 3 panes.", e.documentation);
            found += 1;
        } else if (values.eq(e.name, "mullion")) {
            try std.testing.expectEqualStrings("mullion(code, spec, span, material)", e.signature);
            found += 1;
        } else if (values.eq(e.name, "plot")) {
            try std.testing.expectEqualStrings("std:residential", e.module);
            try std.testing.expectEqualStrings("location", e.parameters[6]);
            found += 1;
        } else if (values.eq(e.name, "walls")) {
            try std.testing.expectEqualStrings("from", e.parameters[2]);
            try std.testing.expectEqual(@as(usize, 2), e.positional_count);
            found += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 5), found);
    try std.testing.expect(std.mem.indexOf(u8, doc, "_stock") == null);
}

test "library signatures include defaults without splitting nested calls" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: parser.Diagnostic = .{};
    const tree = try parser.parse(a, "make = (x, width: max(x, 50mm)) -> width", true, &diag);
    const entry = try declaration(a, "lib", tree.children[0]);
    try std.testing.expectEqualStrings("make(x, width: max(x, 50mm))", entry.signature);
    try std.testing.expectEqualStrings("width", entry.parameters[1]);
    try std.testing.expect(std.mem.find(u8, entry.parameter_help[1], "by name") != null);
}
