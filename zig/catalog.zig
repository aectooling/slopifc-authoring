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
const primitives = [_]values.Primitive{
    .{ "if", "condition yes no", "Evaluate only the branch selected by a Boolean condition." },
    .{ "record", "fields:...", "Define a record type with named fields and type symbols." },
    .{ "count", "scalar", "Require a nonnegative whole number, or return the size of a list." },
    .{ "ceil_count", "scalar", "Round a nonnegative scalar up to a whole number." },
    .{ "floor_count", "scalar", "Round a nonnegative scalar down to a whole number." },
    .{ "round_to", "value step", "Round to a positive step with matching units. Ties go to the even multiple." },
    .{ "sin", "angle", "Sine of an angle, exact at multiples of 90deg." },
    .{ "cos", "angle", "Cosine of an angle, exact at multiples of 90deg." },
    .{ "tan", "angle", "Tangent of an angle. Odd multiples of 90deg are undefined." },
    .{ "atan2", "y x", "Angle from +X to (x, y). Use matching dimensions and at least one nonzero coordinate." },
    .{ "sqrt", "scalar", "Square root of a nonnegative scalar or area. The square root of an area is a length." },
    .{ "abs", "value", "Absolute value or Euclidean vector length with the original units." },
    .{ "direction", "value", "Unit vector along a nonzero pair or triple, returned as scalars." },
    .{ "lerp", "a b t", "Interpolate matching numbers or points at scalar fraction t. Use 0.5 for the midpoint." },
    .{ "scan", "list initial fn", "Return the initial value followed by each running result of fn(previous, item)." },
    .{ "min", "a b", "Smaller of two numbers with matching dimensions." },
    .{ "max", "a b", "Larger of two numbers with matching dimensions." },
    .{ "mod", "a b", "Nonnegative remainder with the original units. Use matching dimensions and a nonzero divisor." },
    .{ "text", "value", "Format an integer, a length in mm, an area in m2 or a volume in m3 as text." },
    .{ "repeat", "n fn", "Call a function for each index from zero to n minus one, keyed by its decimal text. Zero gives an empty map." },
    .{ "filter", "collection fn", "Keep list items or map entries whose values satisfy the predicate, preserving order and keys." },
    .{ "runs", "range fn every:?", "Group consecutive integers satisfying a predicate into inclusive (first, last) pairs keyed by text(first)." },
    .{ "map", "collection fn", "Transform each item of a list or each value of a map, preserving keys." },
    .{ "merge", "a b", "Join two maps. Duplicate keys are errors." },
    .{ "lookup", "map key", "Read a map by text key. A missing key is an error." },
    .{ "to_map", "list", "Build a map from a list of (text, value) pairs with unique keys." },
    .{ "assemble", "members", "Group a keyed map or named members. Empty groups vanish. The model must contain a product." },
} ++ values.geometry_calls;

fn parameterHelp(func: Text, arg: Text) Text {
    if (values.eq(func, "ref") and values.eq(arg, "path")) return "A nonempty path such as \"front/door\" relative to the group receiving the rule.";
    if (values.eq(func, "constrain") and values.eq(arg, "distance")) return "Signed length from the first feature to the second, for example 300mm.";
    if (values.eq(func, "align") and values.eq(arg, "offset")) return "Signed length between references. The default is zero.";
    if (values.eq(func, "fix") and values.eq(arg, "element")) return "An entire reference or a feature on it.";
    if (values.eq(func, "project") and values.eq(arg, "identity")) return "Stable text key for this model. Reuse the last export's manifest identity to keep existing IDs.";
    if (values.eq(func, "place") and values.eq(arg, "about")) return "Right-hand axis for turn: as :x, :y, :z (default) or a nonzero triple of scalars.";
    if (values.eq(func, "place") and values.eq(arg, "from")) return "Point or frame in the object's own axes that lands on where.";
    if (values.eq(func, "move") and values.eq(arg, "dx")) return "Length along X, or the whole shift as a pair or triple of lengths.";
    if (values.eq(func, "box") and values.eq(arg, "centred")) return "True centres the base in XY and keeps its bottom at Z = 0.";
    if (values.eq(func, "runs") and values.eq(arg, "every")) return "Split before every multiple of this positive integer.";
    if (values.eq(func, "repeat") and values.eq(arg, "n")) return "Nonnegative whole number of calls.";
    if ((values.eq(func, "frame") and values.known(arg, "x z")) or (values.eq(func, "sweep") and values.eq(arg, "x"))) return "Direction as :x, :y, :z or a triple of scalars.";
    const group = values.eq(func, "physical") or values.eq(func, "thermal") or values.eq(func, "mechanical");
    if (values.eq(arg, "material") and (group or values.eq(func, "appearance") or values.eq(func, "properties")))
        return "Input material, supplied automatically when piped.";
    if (values.eq(func, "appearance") and values.eq(arg, "colour")) return "Surface colour and optional opacity from rgb(...).";
    if (values.eq(func, "properties")) {
        if (values.eq(arg, "name")) return "Property set name. Material sets reserve Pset_ names and Slopifc_Mechanical.";
        if (values.eq(arg, "fields")) return "Nonempty map of new text, Boolean or numeric properties with optional units.";
    }
    if (values.eq(func, "quantities")) {
        if (values.eq(arg, "component")) return "One product, aggregate or building. Apply per-item amounts to each member individually.";
        if (values.eq(arg, "name")) return "Quantity set name such as Qto_ColumnBaseQuantities.";
        if (values.eq(arg, "fields")) return "Map of lengths, areas, volumes or whole counts. Declared values take precedence over measured values.";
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

fn native(a: Allocator, name: Text, required: Text, optional: Text, doc: Text) !Entry {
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
    return .{ .name = name, .signature = out.written(), .parameters = names.items, .parameter_help = help, .documentation = doc };
}

fn summary(name: Text) Text {
    const descriptions = .{
        .{ "fail", "Stop evaluation with a nonempty text message. Use in an if branch to explain an invalid combination of parameters." },
        .{ "material", "Define a named material. Physical properties use SI units. Use rgb(...) for appearance and a map of named maps for custom property sets." },
        .{ "material_name", "Read the text name from a material reference or definition." },
        .{ "physical", "Add mass density to a material. The input stays unchanged." },
        .{ "thermal", "Add thermal conductivity, specific heat capacity or both. Supply at least one new field." },
        .{ "mechanical", "Add one or more mechanical properties to a material. Existing fields cannot be replaced." },
        .{ "appearance", "Set the surface colour and opacity with rgb(...). Physical properties stay unchanged." },
        .{ "properties", "Add a named property set or extend it with new keys. Duplicate keys are errors." },
        .{ "quantities", "Declare an IFC quantity set. Use lengths, areas, volumes or whole counts." },
        .{ "rgb", "Use integer red, green and blue channels from 0 to 255. Opacity runs from 0 (transparent) to 1 (opaque, the default)." },
        .{ "layer", "Pair a material with a positive layer thickness." },
        .{ "layers", "Build a named stack of ordered layers. Read the total length with .thickness." },
        .{ "insulated_wall", "Build a demonstration wall with facing brick, mineral wool, concrete and plasterboard. Pass the insulation thickness as a length." },
        .{ "grid", "Name orthogonal axes with maps of lengths. Use axes.at(column, row, level) to locate a point." },
        .{ "to_survey", "Convert model XYZ to survey easting, northing and height." },
        .{ "to_model", "Convert surveyed easting, northing and height to local XYZ." },
        .{ "control_mark", "Check a local XYZ against surveyed easting, northing and height." },
        .{ "survey_map", "Map a local anchor into survey metres. Specify grid_bearing clockwise from grid north to project +Y, or a second control mark." },
        .{ "project", "Attach grids, storeys and a survey mapping. Set identity to a stable model key to preserve IFC IDs across file renames." },
        .{ "level", "Declare a named level at an elevation, or pass the elevation alone." },
        .{ "screen", "Framed grid in XZ with equal clear openings. Set pane: 0mm for bars alone." },
        .{ "curtain", "Glazed wall along a line of plan points, with one mitred mullion at each corner. pane(width, height, side, bay, row) fills a cell." },
        .{ "bow", "Points on the arc through three plan points, at most spacing apart." },
        .{ "gable", "Build a gable roof with a ridge along X and plumb panel edges." },
        .{ "over", "Roof any rect or ring. Give one pitch or a list with one for each edge, 90deg for a gable, and the same for the overhang." },
        .{ "hip", "Build a roof with a slope from every side." },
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
    if (values.eq(module, "std:solids")) {
        const descriptions = .{
            .{ "rectangle_at", "Four XYZ points of a rectangle around the Z axis at height z, for loft." },
            .{ "circle_at", "XYZ points of a circle around the Z axis at height z, for loft." },
            .{ "taper", "Loft from one rectangle on the ground to another at height h." },
            .{ "cone", "Loft from one circle on the ground to another at height h. A top of 0m ends in a tip." },
            .{ "arch", "Outline of an opening with a round or flattened head, standing on Y = 0 from X = 0 to width." },
            .{ "band", "Outline of a line of XY points made thick toward its left, for profile and revolve." },
            .{ "dome", "Hemispherical shell on Z = 0 with outside diameter d." },
            .{ "sphere", "Ball around the origin." },
            .{ "mirror", "Mirror XYZ points in the YZ plane." },
        };
        inline for (descriptions) |pair| if (values.eq(node.value, pair[0])) {
            result.documentation = pair[1];
        };
    }
    if (values.eq(module, "std:runs")) {
        const descriptions = .{
            .{ "pipe", "Round pipe along a line of plan or 3D points: legs, bends and tees as separate products, joined in the direction of flow." },
            .{ "round_duct", "Round duct along a line of plan or 3D points, with legs, bends and tees like pipe." },
            .{ "duct", "Rectangular duct along a line of plan or 3D points. The width lies level, or along across: when it starts with a riser." },
            .{ "tee", "Branch for tees: at a distance along the line. It leaves toward a direction and ends reach from the centre of the run." },
            .{ "falling", "The points of a line lowered by fall for every metre of plan before them." },
            .{ "point", "The 3D point at a distance along a line of 3D points." },
            .{ "connect", "Feed the first path of each (from, to) pair into the second." },
        };
        inline for (descriptions) |pair| if (values.eq(node.value, pair[0])) {
            result.documentation = pair[1];
        };
    }
    if (values.eq(module, "std:fill")) {
        const descriptions = .{
            .{ "tiles", "Cover an outline with cells and cut them at its edges and holes. piece(section, column, row) makes each one." },
            .{ "lines", "Parallel lines inside an outline, every apart. piece(a, b) makes each stretch between two XYZ points." },
            .{ "joists", "Parallel lines with a frame around each hole: a full joist on both sides and a trimmer at both ends." },
        };
        inline for (descriptions) |pair| if (values.eq(node.value, pair[0])) {
            result.documentation = pair[1];
        };
    }
    if (values.eq(module, "std:layout")) {
        const descriptions = .{
            .{ "row", "Include both endpoints by maximum spacing, or set n for an exact count. One piece goes at the first point." },
            .{ "grid", "Place a rectangular array from the origin with column and row steps dx and dy." },
            .{ "polar", "XYZ point at radius and angle from +X, with height z." },
            .{ "around", "Turn copies about +Z, with local +X pointing out from the circle." },
            .{ "along", "Call fn(point, direction) at exact spacing along a list of points. Use the outgoing tangent at bends." },
            .{ "posts", "Place posts around a rectangle from the origin at most spacing apart, sharing corners." },
            .{ "catalogue", "Display a list of (text key, sample) pairs on copies of a plinth in row order." },
            .{ "member", "Sweep a section between two XYZ points. For non-round sections, set x: or use upright to avoid changes in roll." },
            .{ "upright", "Keep section X level and section Y facing upward along a span. Give x: for a vertical member or a custom orientation." },
        };
        inline for (descriptions) |pair| if (values.eq(node.value, pair[0])) {
            result.documentation = pair[1];
        };
    }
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
        var e = try native(a, p[0], p[1], "", p[2]);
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
        try result.append(a, try native(a, sig.name, sig.required, sig.optional, summary(sig.name)));
    }
    inline for (@import("library.zig").modules) |module| {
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
    try w.writeAll("\n## IFC4 product classes\n\nUse the symbols in the first column for \x60kind\x60. Roles ignore case and underscores. Door and window roles describe operation and partitioning. Civil elements store the role as ObjectType.\n\n| Kind | Class | Use | Roles |\n|---|---|---|---|\n");
    for (@import("kinds.zig").table) |k| {
        try w.print("| \x60:{s}\x60 | {s} | {s} | {s} |\n", .{ k.name, k.class, @tagName(k.form), k.roles });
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
        } else if (values.eq(e.name, "walls")) {
            try std.testing.expectEqualStrings("from", e.parameters[2]);
            try std.testing.expectEqual(@as(usize, 2), e.positional_count);
            found += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 4), found);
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
