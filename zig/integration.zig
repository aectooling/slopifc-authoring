//! End-to-end checks use the installed native SDK with no scripting runtime.
const std = @import("std");
const ifc = @import("slopifc");
const eval = @import("eval.zig");
const components = @import("components.zig");
const io = std.testing.io;

test "two cut lengths share a named section but retain distinct finished types" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: eval.Diagnostic = .{};
    const entry = "examples/components/stock.slopifc";
    const root = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{});
    const draft = try components.author(a, root, "Stock", "Stock");
    defer draft.close();
    const model = try ifc.Model.openBytes(a, try draft.bytes());
    defer model.close();
    const beams = try model.ofType("IfcBeamType");
    try std.testing.expectEqual(2, beams.len);
    const items = try model.read(struct { SweptArea: u64, Depth: f64 }, try model.ofType("IfcExtrudedAreaSolid"));
    try std.testing.expectEqual(2, items.len);
    try std.testing.expectEqual(6, @min(items[0].Depth, items[1].Depth));
    try std.testing.expectEqual(7, @max(items[0].Depth, items[1].Depth));
    try std.testing.expectEqual(items[0].SweptArea, items[1].SweptArea);
    try std.testing.expectEqualStrings("WF500", try model.get(.text, items[0].SweptArea, "ProfileName"));
}

test "nominal bolt and bar dimensions reach both IFC occurrences and types" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: eval.Diagnostic = .{};
    const entry = "hardware.slopifc";
    const source =
        \\import "std:fittings" as fix
        \\assemble(
        \\  pin: fix.bolt(fix.M12x40, "Steel"),
        \\  bar: part(kind: :reinforcing_bar, nominal_diameter: 16mm, nominal_length: 3m, body: extrude(circle(16mm), 3m)),
        \\  tie: part(kind: :reinforcing_bar, nominal_diameter: 8mm,
        \\    body: sweep(circle(8mm), polyline([(0m,0m,0m), (1m,0m,0m), (1m,1m,0m)]))))
    ;
    const root = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = source }});
    const draft = try components.author(a, root, "Cage", "Cage");
    defer draft.close();
    const model = try ifc.Model.openBytes(a, try draft.bytes());
    defer model.close();
    inline for (.{ "", "Type" }) |tail| {
        const bolts = try model.read(struct { NominalDiameter: f64, NominalLength: f64 }, try model.ofType("IfcMechanicalFastener" ++ tail));
        try std.testing.expectEqual(1, bolts.len);
        try std.testing.expectApproxEqAbs(0.012, bolts[0].NominalDiameter, 1e-10);
        try std.testing.expectApproxEqAbs(0.04, bolts[0].NominalLength, 1e-10);
        const bars = try model.read(struct { NominalDiameter: f64, BarLength: ?f64 }, try model.ofType("IfcReinforcingBar" ++ tail));
        try std.testing.expectEqual(2, bars.len);
        const straight: usize = if (bars[0].BarLength != null) 0 else 1;
        try std.testing.expectApproxEqAbs(0.016, bars[straight].NominalDiameter, 1e-10);
        try std.testing.expectEqual(@as(?f64, 3), bars[straight].BarLength);
        try std.testing.expectApproxEqAbs(0.008, bars[1 - straight].NominalDiameter, 1e-10);
        try std.testing.expect(bars[1 - straight].BarLength == null);
    }
}

test "stock shape and nominal sizes cannot conflict or silently disappear" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const entry = "invalid-stock.slopifc";
    const header =
        \\beam = (mark, w, span) -> part(mark, kind: :beam, body: rectangle(w, 500mm) |> named_profile("R500") |> extrude(span))
        \\pin = d -> part("P", kind: :fastener, nominal_diameter: d, body: extrude(circle(12mm), 40mm))
        \\
    ;
    const cases = [_][2][]const u8{
        .{ "assemble(a: beam(\"A\", 200mm, 6m), b: beam(\"B\", 250mm, 7m))", "already describes another section" },
        .{ "assemble(a: beam(\"A\", 200mm, 6m), b: beam(\"A\", 200mm, 7m))", "Drop the code" },
        .{ "assemble(a: pin(12mm), b: pin(14mm))", "nominal dimensions" },
        .{ "assemble(a: part(kind: :slab, nominal_length: 1m, body: box(1m, 1m, 1m)))", "only to :fastener" },
        .{ "assemble(a: pin(0mm))", "greater than" },
        .{ "assemble(a: part(kind: :beam, body: sweep(named_profile(circle(20mm), \"P\"), polyline([(0m,0m,0m), (1m,0m,0m), (1m,1m,0m)]))))", "straight sweep" },
    };
    for (cases) |case| {
        var diag: eval.Diagnostic = .{};
        const source = try std.mem.concat(a, u8, &.{ header, case[0] });
        const root = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = source }});
        try std.testing.expect(std.meta.isError(@import("assembly.zig").resolveWith(a, root, &diag, null)));
        errdefer std.debug.print("{s}: {s}\n", .{ case[0], diag.message });
        try std.testing.expect(std.mem.find(u8, diag.message, case[1]) != null);
    }
}

test "layered studio shares definitions while an insulation edit changes geometry and preserves identities" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const folder = try tmp.dir.realPathFileAlloc(io, ".", a);
    const entry = "examples/components/studio.slopifc";
    const source = "examples/components/materials.slopifc";
    const spec = try std.Io.Dir.cwd().readFileAlloc(io, source, a, .limited(1 << 20));
    var guids: std.ArrayList([]const u8) = .empty;
    for ([_]f64{ 0.09, 0.14 }, 0..) |insulation, pass| {
        const overlay = [_]eval.Overlay{.{ .path = source, .source = if (pass == 0) spec else try std.mem.replaceOwned(u8, a, spec, "90mm", "140mm") }};
        var diag: eval.Diagnostic = .{};
        const root = try eval.evaluateWithOverlays(a, io, entry, &diag, &overlay);
        const path = try std.fs.path.join(a, &.{ folder, if (pass == 0) "first.ifc" else "changed.ifc" });
        try components.write(a, root, "Studio", "studio", path);
        var model = try ifc.Model.open(a, path);
        defer model.close();
        const products = try model.ofType("IfcProduct");
        try std.testing.expectEqual(25, products.len);
        if (pass == 0) {
            for (products) |id| try guids.append(a, try model.get(.text, id, "GlobalId"));
        } else for (guids.items) |guid| {
            _ = try model.byGuid(guid);
        }
        try std.testing.expectEqual(8, (try model.ofType("IfcMaterial")).len);
        try std.testing.expectEqual(8, (try model.ofType("IfcMaterialDefinitionRepresentation")).len);
        try std.testing.expectEqual(2, (try model.ofType("IfcMaterialLayerSet")).len);
        try std.testing.expectEqual(3, (try model.ofType("IfcRelVoidsElement")).len);
        const usages = try model.read(struct { ForLayerSet: u64, OffsetFromReferenceLine: f64, LayerSetDirection: []const u8 }, try model.ofType("IfcMaterialLayerSetUsage"));
        try std.testing.expectEqual(5, usages.len);
        var wall_set: ?u64 = null;
        var walls: usize = 0;
        for (usages) |usage| {
            const wall = std.mem.eql(u8, "AXIS2", usage.LayerSetDirection);
            if (wall) {
                walls += 1;
                if (wall_set) |id| try std.testing.expectEqual(id, usage.ForLayerSet);
                wall_set = usage.ForLayerSet;
            } else try std.testing.expectEqualStrings("AXIS3", usage.LayerSetDirection);
            try std.testing.expectApproxEqAbs(if (wall) -(0.235 + insulation) / 2 else 0, usage.OffsetFromReferenceLine, 1e-10);
            const stack = (try model.read(struct { MaterialLayers: []const u64 }, &.{usage.ForLayerSet}))[0];
            const layers = try model.read(struct { LayerThickness: f64 }, stack.MaterialLayers);
            const expected: []const f64 = if (wall) &.{ 0.1, insulation, 0.12, 0.015 } else &.{ 0.18, 0.02 };
            try std.testing.expectEqual(expected.len, layers.len);
            for (expected, layers) |metres, layer| try std.testing.expectApproxEqAbs(metres, layer.LayerThickness, 1e-10);
        }
        try std.testing.expectEqual(4, walls);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20));
        for ([_][]const u8{ "IFCPOSITIVERATIOMEASURE(0.3", "IFCSPECIFICHEATCAPACITYMEASURE(470.", "'StudioFinish'", "IFCBOOLEAN(.T.)", "IFCPLANEANGLEMEASURE(1.04719", "IFCTEXT('Teal 04')", "IFCREAL(32.5" }) |fragment|
            try std.testing.expect(std.mem.find(u8, bytes, fragment) != null);
        // STEP writers may use either decimal or scientific notation.
        for ([_][]const u8{ "IFCPRESSUREMEASURE(", "IFCMODULUSOFELASTICITYMEASURE(" }, [_]f64{ 355e6, 210e9 }) |measure, expected| {
            const at = (std.mem.find(u8, bytes, measure) orelse return error.MissingMeasure) + measure.len;
            const end = std.mem.findScalarPos(u8, bytes, at, ')') orelse return error.InvalidMeasure;
            try std.testing.expectEqual(expected, try std.fmt.parseFloat(f64, bytes[at..end]));
        }
        const cuts = try model.read(struct { YDim: f64 }, try model.ofType("IfcRectangleProfileDef"));
        var through: usize = 0;
        for (cuts) |cut| {
            if (@abs(cut.YDim - (0.235 + insulation)) < 1e-10) through += 1;
        }
        try std.testing.expect(through >= 3);
    }
}

test "one finish on a fastener and homogeneous wall shares one IFC material and colour" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const folder = try tmp.dir.realPathFileAlloc(io, ".", a);
    const entry = try std.fs.path.join(a, &.{ folder, "demo.slopifc" });
    const code =
        \\import "std:fittings" as fix
        \\alloy = material("Alloy", appearance: rgb(80, 150, 200, opacity: 0.75))
        \\plate = wall((0m, 0m), (1m, 0m), 12mm, from: level("G", 0m), to: level("H", 1m), material: alloy)
        \\assemble(plate: plate, pin: fix.bolt(fix.M12x40, alloy) |> place((0m, 1m, 0m)))
    ;
    var diag: eval.Diagnostic = .{};
    const root = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = code }});
    const path = try std.fs.path.join(a, &.{ folder, "sample.ifc" });
    try components.write(a, root, "demo", "demo", path);
    var model = try ifc.Model.open(a, path);
    defer model.close();
    try std.testing.expectEqual(1, (try model.ofType("IfcMaterial")).len);
    try std.testing.expectEqual(2, (try model.ofType("IfcRelAssociatesMaterial")).len);
    try std.testing.expectEqual(0, (try model.ofType("IfcMaterialProperties")).len);
    try std.testing.expectEqual(4, (try model.ofType("IfcStyledItem")).len);
    const styles = try model.ofType("IfcSurfaceStyleRendering");
    try std.testing.expectEqual(1, styles.len);
    try std.testing.expectApproxEqAbs(0.25, try model.get(.real, styles[0], "Transparency"), 1e-10);
}

test "custom material measurements have explicit units and typed IFC values" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    const entry = try std.fs.path.join(a, &.{ dir, "custom.slopifc" });
    const source =
        \\m = material("Alloy")
        \\  |> properties("Trial", {Stress: 2MPa, Density: 7.85g/cm3, K: 50W/mK, C: 0.47kJ/kgK, Sheet: 500000mm2})
        \\assemble(panel: wall((0m, 0m), (1m, 0m), 12mm, from: level("G", 0m), to: level("H", 1m), material: m))
        \\  |> properties("Dimensions", {Gross: 1m * 1m * 12mm})
    ;
    var diag: eval.Diagnostic = .{};
    const root = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = source }});
    const file = try std.fs.path.join(a, &.{ dir, "custom.ifc" });
    try components.write(a, root, "Custom", "custom", file);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, file, a, .limited(1 << 20));
    for ([_][]const u8{ "IFCPRESSUREMEASURE(", "IFCMASSDENSITYMEASURE(", "IFCTHERMALCONDUCTIVITYMEASURE(", "IFCSPECIFICHEATCAPACITYMEASURE(", "IFCAREAMEASURE(", "IFCVOLUMEMEASURE(" }, [_]f64{ 2e6, 7850, 50, 470, 0.5, 0.012 }) |measure, expected| {
        const start = (std.mem.find(u8, bytes, measure) orelse return error.MissingMeasure) + measure.len;
        const end = std.mem.findScalarPos(u8, bytes, start, ')') orelse return error.InvalidMeasure;
        try std.testing.expectEqual(expected, try std.fmt.parseFloat(f64, bytes[start..end]));
        try std.testing.expect(std.mem.startsWith(u8, bytes[end..], "),#"));
    }
}

test "the material pipeline reopens a property set and exports the same IFC as the constructor" {
    const constructor =
        \\steel = material("Studio steel", category: "Steel",
        \\  density_kg_m3: 7850, conductivity_w_mk: 50, specific_heat_j_kgk: 470,
        \\  young_modulus_pa: 210000000000, poisson_ratio: 0.3, yield_strength_pa: 355000000,
        \\  appearance: rgb(34, 66, 76),
        \\  properties: {StudioFinish: {PowderCoated: true, FilmThickness: 0.08mm, ColourCode: "Teal 04"}})
    ;
    const pipeline =
        \\base = material("Studio steel", category: "Steel")
        \\  |> physical(density: 7.85g/cm3)
        \\  |> thermal(conductivity: 50W/mK, specific_heat: 0.47kJ/kgK)
        \\  |> mechanical(young_modulus: 210GPa, poisson_ratio: 0.3, yield_strength: 355MPa)
        \\  |> appearance(rgb(34, 66, 76))
        \\  |> properties("StudioFinish", {PowderCoated: true})
        \\steel = base |> properties("StudioFinish", {FilmThickness: 0.08mm, ColourCode: "Teal 04"})
    ;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    const entry = try std.fs.path.join(a, &.{ dir, "entry.slopifc" });
    var expected: ?[]const u8 = null;
    for ([_][]const u8{ constructor, pipeline }) |source| {
        const body = try std.mem.concat(a, u8, &.{ "import \"std:profiles\" as profiles\n", source, "\npost = profiles.mullion(\"P\", profiles.R80, 3m, steel)\nassemble(west: post |> place((0m, 0m, 0m)))\n" });
        var diag: eval.Diagnostic = .{};
        const root = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = body }});
        const file = try std.fs.path.join(a, &.{ dir, if (expected == null) "original.ifc" else "pipe.ifc" });
        try components.write(a, root, "Finish", "example", file);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, file, a, .limited(1 << 20));
        if (expected) |prev| try std.testing.expectEqualStrings(prev, bytes);
        expected = bytes;
    }
}

test "library assemblies produce countable native IFC products" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    for ([_]struct { []const u8, []const u8, usize }{
        .{ "windows", "IfcWindow", 2 }, .{ "bolts", "IfcMechanicalFastener", 6 },
    }) |fixture| {
        const name, const kind, const count = fixture;
        var diag: eval.Diagnostic = .{};
        const entry = try std.fmt.allocPrint(a, "examples/components/{s}.slopifc", .{name});
        const root = try eval.evaluate(a, io, entry, &diag);
        try components.check(a, root);
        const path = try std.fs.path.join(a, &.{ dir, "assembly.ifc" });
        try components.write(a, root, name, "test", path);
        var model = try ifc.Model.open(a, path);
        defer model.close();
        try std.testing.expectEqual(count, (try model.ofType(kind)).len);
    }
}

test "two member types share one measured material record" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const code =
        \\import "std:profiles" as sections
        \\Material = record(name: :text, category: :text, density_kg_m3: :scalar, conductivity_w_mk: :scalar)
        \\steel = Material(name: "Demo steel", category: "Metal", density_kg_m3: 7850, conductivity_w_mk: 50)
        \\edge = sections.mullion("edge", sections.R100, 3m, steel)
        \\assemble(left: edge, right: edge |> move(3m, 0m),
        \\  middle: sections.mullion("post", sections.R80, 3m, steel) |> move(1.5m, 0m),
        \\  sample: sections.mullion("sample", sections.R80, 1m, "Unspecified alloy") |> move(4m, 0m))
    ;
    const entry = "measured.slopifc";
    var diag: eval.Diagnostic = .{};
    const root = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{ .path = entry, .source = code }});
    const authored = try components.author(a, root, "Test", "Test");
    defer authored.close();
    const bytes = try authored.bytes();
    const model = try ifc.Model.openBytes(a, bytes);
    defer model.close();
    try std.testing.expectEqual(4, (try model.ofType("IfcMember")).len);
    try std.testing.expectEqual(2, (try model.ofType("IfcMaterial")).len);
    try std.testing.expectEqual(2, (try model.ofType("IfcDerivedUnit")).len);
    const sets = try model.ofType("IfcMaterialProperties");
    try std.testing.expectEqual(2, sets.len);
    const steel = try model.get(.ref, sets[0], "Material");
    try std.testing.expectEqualStrings("Demo steel", try model.get(.text, steel, "Name"));
    try std.testing.expectEqual(steel, try model.get(.ref, sets[1], "Material"));
    var uses: usize = 0;
    for (try model.ofType("IfcRelAssociatesMaterial")) |rel| {
        if (try model.get(.ref, rel, "RelatingMaterial") == steel) uses += 1;
    }
    try std.testing.expectEqual(2, uses);
    try std.testing.expect(std.mem.find(u8, bytes, "IFCMASSDENSITYMEASURE(7850.") != null);
    try std.testing.expect(std.mem.find(u8, bytes, "IFCTHERMALCONDUCTIVITYMEASURE(50.") != null);
}

test "IFC reopens with oriented local placements and analytical sweeping solids" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: eval.Diagnostic = .{};
    for ([_]bool{ false, true }) |bend| {
        const root = try eval.evaluate(a, io, if (bend) "examples/components/bend.slopifc" else "examples/components/brace.slopifc", &diag);
        const model = try components.author(a, root, "Test", "Test");
        defer model.close();
        var reopened = try ifc.Model.openBytes(a, try model.bytes());
        defer reopened.close();
        if (bend) {
            const id = (try reopened.ofType("IfcRevolvedAreaSolid"))[0];
            try std.testing.expectApproxEqAbs(std.math.pi / 2.0, try reopened.get(.real, id, "Angle"), 1e-9);
            const axis = try reopened.get(.ref, id, "Axis");
            const pivot = try reopened.get(.ref, axis, "Location");
            const coordinates = (try reopened.read(struct { Coordinates: []const f64 }, &.{pivot}))[0].Coordinates;
            try std.testing.expectApproxEqAbs(-1, coordinates[1], 1e-9);
        } else {
            try std.testing.expectEqual(3, (try reopened.ofType("IfcMappedItem")).len);
            try std.testing.expectEqual(2, (try reopened.ofType("IfcRepresentationMap")).len);
            const solid = (try reopened.ofType("IfcExtrudedAreaSolid"))[0];
            try std.testing.expectEqual(5, try reopened.get(.real, solid, "Depth"));
            const occurrence = (try reopened.ofType("IfcMember"))[0];
            const position = try reopened.get(.ref, try reopened.get(.ref, occurrence, "ObjectPlacement"), "RelativePlacement");
            const dir = try reopened.get(.ref, position, "Axis");
            const ref = try reopened.get(.ref, position, "RefDirection");
            const rows = try reopened.read(struct { DirectionRatios: []const f64 }, &.{ dir, ref });
            try std.testing.expectApproxEqAbs(0.6, rows[0].DirectionRatios[0], 1e-9);
            try std.testing.expectApproxEqAbs(0.8, rows[0].DirectionRatios[2], 1e-9);
            try std.testing.expectApproxEqAbs(1, rows[1].DirectionRatios[1], 1e-9);
        }
    }
}

test "IFC4 grid and survey survive serialization with separate storey containment" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const coords = @import("coordinates.zig");
    const exchange = @import("coordinate_ifc.zig");
    var diag: eval.Diagnostic = .{};
    const root = try eval.evaluate(a, io, "examples/components/survey.slopifc", &diag);
    const data = try coords.parse(a, root, &diag.message);
    const authored = try components.author(a, root, "Example", "Example");
    defer authored.close();
    try exchange.attach(a, authored, "Example", data, false);
    const model = try ifc.Model.openBytes(a, try authored.bytes());
    defer model.close();
    try exchange.verify(model, data);
    const grids = try model.ofType("IfcGrid");
    const grid = (try model.read(struct { UAxes: []const u64, VAxes: []const u64 }, grids))[0];
    try std.testing.expectEqual(3, grid.UAxes.len);
    try std.testing.expectEqual(2, grid.VAxes.len);
    try std.testing.expectEqualStrings("C", try model.get(.text, grid.UAxes[2], "AxisTag"));
    const curve = try model.get(.ref, grid.UAxes[2], "AxisCurve");
    const line = (try model.read(struct { Points: []const u64 }, &.{curve}))[0];
    const ends = try model.read(struct { Coordinates: []const f64 }, line.Points);
    try std.testing.expectEqualSlices(f64, &.{ 8, -0.75 }, ends[0].Coordinates);
    try std.testing.expectEqualSlices(f64, &.{ 8, 4.75 }, ends[1].Coordinates);
    const relations = try model.read(struct { RelatingStructure: u64, RelatedElements: []const u64 }, try model.ofType("IfcRelContainedInSpatialStructure"));
    try std.testing.expectEqual(3, relations.len);
    for (relations) |r| {
        const name = try model.get(.text, r.RelatingStructure, "Name");
        const count: usize = if (std.mem.eql(u8, name, "Head")) 5 else if (std.mem.eql(u8, name, "Ground")) 6 else 1;
        try std.testing.expectEqual(count, r.RelatedElements.len);
    }
}

test "source positions and repetition syntax leave IFC bytes and identities unchanged" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: eval.Diagnostic = .{};
    const part = "p = part(\"A\", kind: :member, material: \"Steel\", body: extrude(circle(50mm), 1m))\n";
    const entry = "identity.slopifc";
    const before = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{
        .path = entry,
        .source = part ++ "assemble(0..19 |> map(i -> (text(i), place(p, (i * 1m, 0m, 0m)))) |> to_map())",
    }});
    const after = try eval.evaluateWithOverlays(a, io, entry, &diag, &.{.{
        .path = entry,
        .source = "\n# moved\n" ++ part ++ "\nassemble(repeat(20, i -> place(p, (i * 1m, 0m, 0m))))",
    }});
    const left = try components.author(a, before, "Example", "Example");
    defer left.close();
    const right = try components.author(a, after, "Example", "Example");
    defer right.close();
    try std.testing.expectEqualSlices(u8, try left.bytes(), try right.bytes());
}
