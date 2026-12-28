//! Native IFC4 authoring kit, adapted from the M01-house Zig model.
//! Geometry uses metres. All varying dimensions and schedules come from Design.
const spec_api = @import("design.zig");
const Design = spec_api.Design;
const timestamp = "2026-01-01T00:00:00Z";
const std = @import("std");
const slopifc = @import("slopifc");
const c = slopifc.c;
const Allocator = std.mem.Allocator;
const List = std.ArrayList;
const Value = slopifc.Value;
const typed = slopifc.typed;
const Text = []const u8;
const XY = [2]f64;
const XYZ = [3]f64;
const RGBA = [4]f64;
const MaterialSpec = @import("material.zig").Material;
const Stack = @import("layers.zig").Stack;
const Appearance = @import("material.zig").Appearance;
const pi: f64 = std.math.pi;

pub fn write(gpa: Allocator, arena: Allocator, design: Design, output: Text) !void {
    const model = try author(gpa, arena, design);
    defer model.close();
    try model.save(output);
}
pub fn author(gpa: Allocator, arena: Allocator, design: Design) !slopifc.Model {
    var estate: Estate = try .create(arena, gpa, &design);
    errdefer estate.model.close();
    defer estate.rows.list.deinit(gpa);
    defer estate.rows.scratch.deinit();
    try House.build(&estate);
    try estate.fences();
    try estate.writePropertySets(true);
    const gross = 2 * design.width * design.depth + design.garage_width * (design.garage_end - design.garage_start);
    try estate.addPropertySet("Pset_BuildingCommon", &.{estate.ids.building}, "h0/pset", &.{
        identifier("Reference", design.name),
        identifier("BuildingID", "PLOT-1"),
        flag("IsPermanentID", true),
        label("ConstructionMethod", "Masonry cavity walls, timber floors"),
        label("OccupancyType", "Dwelling house"),
        measure("GrossPlannedArea", "IFCAREAMEASURE", r6(gross)),
        .{ .name = "NumberOfStoreys", .type = "IFCINTEGER", .value = .{ .integer = 2 } },
        flag("IsLandmarked", false),
    });
    try estate.bulk();
    try estate.entities();
    try estate.writePropertySets(false);
    return estate.model;
}

// ---------------------------------------------------------------- values

const Property = struct { name: Text, type: Text, value: Value };

fn label(name: Text, value: Text) Property {
    return .{ .name = name, .type = "IFCLABEL", .value = .{ .text = value } };
}
fn identifier(name: Text, value: Text) Property {
    return .{ .name = name, .type = "IFCIDENTIFIER", .value = .{ .text = value } };
}
fn flag(name: Text, value: bool) Property {
    return .{ .name = name, .type = "IFCBOOLEAN", .value = .{ .boolean = value } };
}
fn number(name: Text, value: i64) Property {
    return .{ .name = name, .type = "IFCCOUNTMEASURE", .value = .{ .integer = value } };
}
fn measure(name: Text, kind: Text, value: f64) Property {
    return .{ .name = name, .type = kind, .value = .{ .real = value } };
}
fn size(name: Text, value: f64) Property {
    return measure(name, "IFCPOSITIVELENGTHMEASURE", value);
}
fn uValue(value: ?f64) ?Property {
    return measure("ThermalTransmittance", "IFCTHERMALTRANSMITTANCEMEASURE", value orelse return null);
}
fn word(name: Text) Value {
    return .{ .enumeration = name };
}

/// Six decimals, so the last bit of sin and cos cannot differ between languages.
fn r6(value: f64) f64 {
    return @floor(value * 1e6 + 0.5) / 1e6;
}
fn p6(p: XY) XY {
    return .{ r6(p[0]), r6(p[1]) };
}
fn float(i: usize) f64 {
    return @floatFromInt(i);
}

// ---------------------------------------------------------------- materials

const Material = enum {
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
    room, // only a colour

    fn look(m: Material) struct { name: Text, category: Text, rgba: RGBA } {
        return switch (m) {
            .brick_red => .{ .name = "Brick red", .category = "brick", .rgba = .{ 0.63, 0.29, 0.21, 1 } },
            .brick_buff => .{ .name = "Brick buff", .category = "brick", .rgba = .{ 0.82, 0.7, 0.5, 1 } },
            .brick_grey => .{ .name = "Brick grey", .category = "brick", .rgba = .{ 0.52, 0.51, 0.5, 1 } },
            .wool => .{ .name = "Mineral wool", .category = "insulation", .rgba = .{ 0.93, 0.85, 0.55, 1 } },
            .aerated_block => .{ .name = "Aerated block", .category = "block", .rgba = .{ 0.75, 0.75, 0.73, 1 } },
            .dense_block => .{ .name = "Dense block", .category = "block", .rgba = .{ 0.58, 0.58, 0.57, 1 } },
            .plaster => .{ .name = "Plaster", .category = "gypsum", .rgba = .{ 0.95, 0.94, 0.91, 1 } },
            .plasterboard => .{ .name = "Plasterboard", .category = "gypsum", .rgba = .{ 0.94, 0.93, 0.9, 1 } },
            .stud => .{ .name = "Timber stud and wool", .category = "wood", .rgba = .{ 0.86, 0.74, 0.54, 1 } },
            .concrete => .{ .name = "Concrete", .category = "concrete", .rgba = .{ 0.68, 0.68, 0.67, 1 } },
            .screed => .{ .name = "Screed", .category = "concrete", .rgba = .{ 0.8, 0.79, 0.76, 1 } },
            .chipboard => .{ .name = "Chipboard", .category = "wood", .rgba = .{ 0.8, 0.67, 0.47, 1 } },
            .joists => .{ .name = "Joists and wool", .category = "wood", .rgba = .{ 0.85, 0.75, 0.56, 1 } },
            .slate => .{ .name = "Slate tile", .category = "slate", .rgba = .{ 0.27, 0.3, 0.34, 1 } },
            .clay => .{ .name = "Clay tile", .category = "ceramic", .rgba = .{ 0.6, 0.27, 0.18, 1 } },
            .larch => .{ .name = "Larch boarding", .category = "wood", .rgba = .{ 0.55, 0.42, 0.3, 1 } },
            .lead => .{ .name = "Lead", .category = "metal", .rgba = .{ 0.42, 0.44, 0.47, 1 } },
            .white_plastic => .{ .name = "PVC-U white", .category = "plastic", .rgba = .{ 0.96, 0.96, 0.96, 1 } },
            .black_plastic => .{ .name = "PVC-U black", .category = "plastic", .rgba = .{ 0.12, 0.12, 0.13, 1 } },
            .glass => .{ .name = "Glass", .category = "glass", .rgba = .{ 0.6, 0.78, 0.86, 0.35 } },
            .oak => .{ .name = "Oak", .category = "wood", .rgba = .{ 0.7, 0.51, 0.32, 1 } },
            .painted_timber => .{ .name = "Painted timber", .category = "wood", .rgba = .{ 0.92, 0.91, 0.88, 1 } },
            .painted_steel => .{ .name = "Painted steel", .category = "steel", .rgba = .{ 0.24, 0.31, 0.35, 1 } },
            .stainless => .{ .name = "Stainless steel", .category = "steel", .rgba = .{ 0.77, 0.78, 0.79, 1 } },
            .laminate => .{ .name = "White laminate", .category = "wood", .rgba = .{ 0.9, 0.91, 0.9, 1 } },
            .worktop => .{ .name = "Oak worktop", .category = "wood", .rgba = .{ 0.61, 0.43, 0.26, 1 } },
            .ceramic => .{ .name = "Ceramic", .category = "ceramic", .rgba = .{ 0.98, 0.98, 0.97, 1 } },
            .fabric => .{ .name = "Wool fabric", .category = "textile", .rgba = .{ 0.38, 0.45, 0.48, 1 } },
            .linen => .{ .name = "Linen", .category = "textile", .rgba = .{ 0.88, 0.86, 0.82, 1 } },
            .terracotta => .{ .name = "Terracotta", .category = "ceramic", .rgba = .{ 0.72, 0.38, 0.24, 1 } },
            .turf => .{ .name = "Turf", .category = "soil", .rgba = .{ 0.42, 0.56, 0.29, 1 } },
            .paving => .{ .name = "Block paving", .category = "concrete", .rgba = .{ 0.62, 0.55, 0.49, 1 } },
            .asphalt => .{ .name = "Asphalt", .category = "asphalt", .rgba = .{ 0.24, 0.24, 0.25, 1 } },
            .fencing => .{ .name = "Softwood fencing", .category = "wood", .rgba = .{ 0.64, 0.5, 0.34, 1 } },
            .bark => .{ .name = "Bark", .category = "wood", .rgba = .{ 0.38, 0.29, 0.21, 1 } },
            .maple => .{ .name = "Maple foliage", .category = "vegetation", .rgba = .{ 0.3, 0.46, 0.2, 1 } },
            .birch => .{ .name = "Birch foliage", .category = "vegetation", .rgba = .{ 0.52, 0.63, 0.3, 1 } },
            .room => .{ .name = "Room", .category = "", .rgba = .{ 0.62, 0.76, 0.88, 0.2 } },
        };
    }
};

// ---------------------------------------------------------------- dimensions shared by every house (metres)

const wall_ext: f64 = 0.315;
const wall_garage: f64 = 0.215;
const wall_dormer: f64 = 0.15;
const floor_depth: f64 = 0.25;
const garage = struct {
    const eave: f64 = 2.35;
    const roof: f64 = 0.2;
    const overhang: f64 = 0.25;
};
const roofing = struct {
    const thickness: f64 = 0.25;
    const eaves: f64 = 0.5;
    const verge: f64 = 0.3;
};
const ground_z: f64 = -0.15; // finished ground outside

const Layer = struct { Material, f64 };
fn thicknessOf(layers: []const Layer) f64 {
    var sum: f64 = 0;
    for (layers) |layer| sum += layer[1];
    return r6(sum);
}

/// Occurrence types. Every kind becomes one IfcTypeObject when something uses it.
const WallKind = enum {
    foundation,
    @"garage-foundation",
    @"cavity-red",
    @"cavity-buff",
    @"cavity-grey",
    @"garage-red",
    @"garage-buff",
    @"garage-grey",
    stud,
    dormer,
    cheek,

    const Spec = struct { name: Text, layers: []const Layer, external: bool = true, bearing: bool = true, u: ?f64 = null, fire: Text };

    fn role(kind: WallKind) Text {
        return switch (kind) {
            .@"garage-foundation" => "garage_foundation",
            .@"cavity-red", .@"cavity-buff", .@"cavity-grey" => "exterior",
            .@"garage-red", .@"garage-buff", .@"garage-grey" => "garage_wall",
            else => @tagName(kind),
        };
    }

    fn spec(kind: WallKind) Spec {
        return switch (kind) {
            .foundation => .{ .name = "Foundation wall 315", .layers = &.{.{ .dense_block, 0.315 }}, .fire = "REI 60" },
            .@"garage-foundation" => .{ .name = "Foundation wall 215", .layers = &.{.{ .dense_block, 0.215 }}, .fire = "REI 60" },
            .@"cavity-red" => cavity("Cavity wall 315 brick red", .brick_red),
            .@"cavity-buff" => cavity("Cavity wall 315 brick buff", .brick_buff),
            .@"cavity-grey" => cavity("Cavity wall 315 brick grey", .brick_grey),
            .@"garage-red" => single("Garage wall 215 brick red", .brick_red),
            .@"garage-buff" => single("Garage wall 215 brick buff", .brick_buff),
            .@"garage-grey" => single("Garage wall 215 brick grey", .brick_grey),
            .stud => .{ .name = "Stud partition 100", .layers = &.{ .{ .plasterboard, 0.0125 }, .{ .stud, 0.075 }, .{ .plasterboard, 0.0125 } }, .external = false, .bearing = false, .fire = "EI 30" },
            .dormer => .{ .name = "Dormer wall 150", .layers = &.{ .{ .larch, 0.02 }, .{ .stud, 0.1175 }, .{ .plasterboard, 0.0125 } }, .bearing = false, .u = 0.28, .fire = "EI 30" },
            .cheek => .{ .name = "Dormer cheek 100", .layers = &.{ .{ .larch, 0.02 }, .{ .stud, 0.0675 }, .{ .plasterboard, 0.0125 } }, .bearing = false, .u = 0.3, .fire = "EI 30" },
        };
    }
    fn cavity(comptime name: Text, comptime brick: Material) Spec {
        return .{ .name = name, .layers = &.{ .{ brick, 0.1025 }, .{ .wool, 0.1 }, .{ .aerated_block, 0.1 }, .{ .plaster, 0.0125 } }, .u = 0.24, .fire = "REI 60" };
    }
    fn single(comptime name: Text, comptime brick: Material) Spec {
        return .{ .name = name, .layers = &.{ .{ brick, 0.1025 }, .{ .dense_block, 0.1125 } }, .u = 1.9, .fire = "REI 30" };
    }
};

const SlabKind = enum {
    ground,
    garage,
    first,
    loft,
    @"roof-slate",
    @"roof-clay",
    @"dormer-roof",

    fn role(kind: SlabKind) Text {
        return switch (kind) {
            .@"roof-slate", .@"roof-clay" => "roof",
            .@"dormer-roof" => "dormer_roof",
            else => @tagName(kind),
        };
    }

    fn spec(kind: SlabKind) struct { name: Text, kind: enum { BASESLAB, FLOOR, ROOF }, layers: []const Layer, external: bool = true, u: ?f64 = null } {
        return switch (kind) {
            .ground => .{ .name = "Ground floor 315", .kind = .BASESLAB, .layers = &.{ .{ .concrete, 0.15 }, .{ .wool, 0.1 }, .{ .screed, 0.065 } }, .u = 0.18 },
            .garage => .{ .name = "Garage slab 150", .kind = .BASESLAB, .layers = &.{.{ .concrete, 0.15 }} },
            .first => .{ .name = "Timber floor 250", .kind = .FLOOR, .layers = &.{ .{ .plasterboard, 0.0125 }, .{ .joists, 0.2155 }, .{ .chipboard, 0.022 } }, .external = false },
            .loft => .{ .name = "Loft floor 250", .kind = .FLOOR, .layers = &.{ .{ .plasterboard, 0.0125 }, .{ .joists, 0.2195 }, .{ .chipboard, 0.018 } }, .external = false },
            .@"roof-slate" => .{ .name = "Pitched roof 250 slate tile", .kind = .ROOF, .layers = &.{ .{ .plasterboard, 0.0125 }, .{ .joists, 0.1875 }, .{ .slate, 0.05 } }, .u = 0.15 },
            .@"roof-clay" => .{ .name = "Pitched roof 250 clay tile", .kind = .ROOF, .layers = &.{ .{ .plasterboard, 0.0125 }, .{ .joists, 0.1875 }, .{ .clay, 0.05 } }, .u = 0.15 },
            .@"dormer-roof" => .{ .name = "Dormer roof 120", .kind = .ROOF, .layers = &.{ .{ .joists, 0.117 }, .{ .lead, 0.003 } }, .u = 0.18 },
        };
    }
};

const WindowKind = enum {
    W18,
    W15,
    W12,
    WK,
    W09,
    W06,
    WG,
    WD,

    fn spec(kind: WindowKind) struct { w: f64, h: f64, lights: usize, u: f64 } {
        return switch (kind) {
            .W18 => .{ .w = 1.8, .h = 1.35, .lights = 3, .u = 1.3 },
            .W15 => .{ .w = 1.5, .h = 1.2, .lights = 2, .u = 1.3 },
            .W12 => .{ .w = 1.2, .h = 1.2, .lights = 2, .u = 1.3 },
            .WK => .{ .w = 1.2, .h = 1.05, .lights = 2, .u = 1.3 },
            .W09 => .{ .w = 0.9, .h = 1.2, .lights = 1, .u = 1.3 },
            .W06 => .{ .w = 0.6, .h = 0.9, .lights = 1, .u = 1.4 },
            .WG => .{ .w = 0.9, .h = 0.9, .lights = 1, .u = 1.4 },
            .WD => .{ .w = 1, .h = 1, .lights = 2, .u = 1.4 },
        };
    }
};
const frame_width: f64 = 0.06;
const frame_depth: f64 = 0.07;

const Hand = enum { LEFT, RIGHT };
const DoorKind = enum {
    internal,
    front,
    double,
    patio,
    fire,
    garage,

    const Spec = struct {
        name: Text,
        w: f64,
        h: f64,
        fw: f64,
        fd: f64,
        frame: Material,
        panel: Material,
        swing: enum { SINGLE_SWING, DOUBLE_DOOR_SINGLE_SWING, DOUBLE_DOOR_SLIDING, ROLLINGUP } = .SINGLE_SWING,
        external: bool = true,
        u: ?f64 = null,
        fire: ?Text = null,
        glazing: ?f64 = null,

        fn pair(s: Spec) bool {
            return s.swing == .DOUBLE_DOOR_SINGLE_SWING or s.swing == .DOUBLE_DOOR_SLIDING;
        }
    };

    fn spec(kind: DoorKind) Spec {
        return switch (kind) {
            .internal => .{ .name = "Internal door 800", .w = 0.8, .h = 2.05, .fw = 0.035, .fd = 0.1, .frame = .painted_timber, .panel = .oak, .external = false },
            .front => .{ .name = "Front door 1000", .w = 1, .h = 2.1, .fw = 0.06, .fd = 0.09, .frame = .white_plastic, .panel = .painted_steel, .u = 1.2 },
            .double => .{ .name = "Glazed double door 1500", .w = 1.5, .h = 2.05, .fw = 0.04, .fd = 0.1, .frame = .painted_timber, .panel = .glass, .swing = .DOUBLE_DOOR_SINGLE_SWING, .external = false, .glazing = 0.8 },
            .patio => .{ .name = "Sliding patio door 1800", .w = 1.8, .h = 2.1, .fw = 0.06, .fd = 0.1, .frame = .white_plastic, .panel = .glass, .swing = .DOUBLE_DOOR_SLIDING, .u = 1.4, .glazing = 0.85 },
            .fire => .{ .name = "Fire door 900", .w = 0.9, .h = 2.05, .fw = 0.04, .fd = 0.1, .frame = .painted_timber, .panel = .painted_timber, .u = 1.6, .fire = "EI 30" },
            .garage => .{ .name = "Up-and-over garage door 2300", .w = 2.3, .h = 2.1, .fw = 0.06, .fd = 0.08, .frame = .painted_steel, .panel = .painted_steel, .swing = .ROLLINGUP, .u = 3 },
        };
    }
};

// ---------------------------------------------------------------- solids, collected for one swept_solids call

const Frame = struct { at: XYZ = .{ 0, 0, 0 }, z: ?XYZ = null, x: ?XYZ = null };
const Solid = struct {
    material: ?Material,
    finish: ?Appearance = null,
    profile: union(enum) { rings: []const []const XY, rect: XY, circle: f64 },
    frame: Frame = .{},
    depth: f64, // or the angle, for a revolution
    revolve: ?struct { axis: XYZ, origin: XYZ } = null,
};
const Disk = struct { material: Material, path: [4]XYZ, bend: f64, radius: f64, inner: f64 };

fn box(material: ?Material, x: f64, y: f64, z: f64, dx: f64, dy: f64, dz: f64) Solid {
    return .{ .material = material, .profile = .{ .rect = .{ r6(dx), r6(dy) } }, .frame = .{ .at = .{ r6(x + dx / 2), r6(y + dy / 2), r6(z) } }, .depth = r6(dz) };
}
fn rounded(a: Allocator, rings: []const []const XY) ![]const []const XY {
    const all = try a.alloc([]const XY, rings.len);
    for (all, rings) |*to, ring| {
        const points = try a.alloc(XY, ring.len);
        for (points, ring) |*point, p| point.* = p6(p);
        to.* = points;
    }
    return all;
}
fn prismZ(a: Allocator, material: Material, rings: []const []const XY, z: f64, dz: f64) !Solid {
    return .{ .material = material, .profile = .{ .rings = try rounded(a, rings) }, .frame = .{ .at = .{ 0, 0, r6(z) } }, .depth = r6(dz) };
}
/// An outline in (y, z), extruded along +x.
fn prismX(a: Allocator, material: Material, yz: []const XY, x: f64, dx: f64) !Solid {
    return .{ .material = material, .profile = .{ .rings = try rounded(a, &.{yz}) }, .frame = .{ .at = .{ r6(x), 0, 0 }, .z = .{ 1, 0, 0 }, .x = .{ 0, 1, 0 } }, .depth = r6(dx) };
}
/// An outline in (x, z), extruded along -y from y + dy, which keeps z upright in a right-handed frame.
fn prismY(a: Allocator, material: Material, xz: []const XY, y: f64, dy: f64) !Solid {
    return .{ .material = material, .profile = .{ .rings = try rounded(a, &.{xz}) }, .frame = .{ .at = .{ 0, r6(y + dy), 0 }, .z = .{ 0, -1, 0 }, .x = .{ 1, 0, 0 } }, .depth = r6(dy) };
}
fn rectangle(x0: f64, y0: f64, x1: f64, y1: f64) [4]XY {
    return .{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } };
}

/// `n` points on an ellipse arc, `parts` of them to the whole way, rounded.
fn arc(comptime n: usize, centre: XY, radii: XY, from: f64, to: f64, parts: f64) [n]XY {
    var points: [n]XY = undefined;
    for (&points, 0..) |*p, i| {
        const angle = from + (to - from) * float(i) / parts;
        p.* = p6(.{ centre[0] + radii[0] * @cos(angle), centre[1] + radii[1] * @sin(angle) });
    }
    return points;
}
fn oval(comptime n: usize, centre: XY, radii: XY) [n]XY {
    return arc(n, centre, radii, 0, 2 * pi, n);
}
/// Half-round gutter section around (cx, cz), open at the top.
fn gutter(cx: f64, cz: f64) [26]XY {
    return arc(13, .{ cx, cz }, .{ 0.06, 0.06 }, pi, 2 * pi, 12) ++ arc(13, .{ cx, cz }, .{ 0.056, 0.056 }, 2 * pi, pi, 12);
}
fn area(ring: []const XY) f64 {
    var sum: f64 = 0;
    for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        sum = sum + p[0] * q[1] - q[0] * p[1];
    }
    return @abs(sum) / 2;
}
fn distance(p: XY, q: XY) f64 {
    const dx = q[0] - p[0];
    const dy = q[1] - p[1];
    return @sqrt(dx * dx + dy * dy);
}
fn perimeter(ring: []const XY) f64 {
    var sum: f64 = 0;
    for (ring, 0..) |p, i| sum += distance(p, ring[(i + 1) % ring.len]);
    return sum;
}

// ---------------------------------------------------------------- mapped types: furniture, sanitary ware, appliances, planting
// Local frame: the back is on y = 0, the depth goes to +y, x is centred.

const Fitting = enum {
    base,
    corner,
    sinkbase,
    wallunit,
    worktop,
    sink,
    oven,
    dishwasher,
    washer,
    fridge,
    table,
    chair,
    sofa,
    armchair,
    coffee,
    sideboard,
    bookcase,
    desk,
    double,
    single,
    bedside,
    wardrobe,
    bath,
    basin,
    wc,
    shower,
    maple,
    birch,
    lamp,

    const Class = enum { IfcFurniture, IfcSanitaryTerminal, IfcElectricAppliance, IfcGeographicElement, IfcLightFixture };
    const Spec = struct {
        class: Class = .IfcFurniture,
        kind: Text = "USERDEFINED",
        name: Text,
        material: Material,
        /// Reference; length, depth and height of furniture, or length, width and depth of sanitary ware.
        sizes: ?struct { Text, f64, f64, f64 } = null,
        built_in: bool = false,
        crown: ?struct { radius: f64, height: f64, base: f64 } = null,

        fn userDefined(s: Spec) bool {
            return std.mem.eql(u8, s.kind, "USERDEFINED");
        }
    };

    fn spec(kind: Fitting) Spec {
        return switch (kind) {
            .base => .{ .name = "Base unit 600", .material = .laminate, .sizes = .{ "BU600", 0.6, 0.6, 0.87 }, .built_in = true },
            .corner => .{ .name = "Blind corner unit 600", .material = .laminate, .sizes = .{ "CU600", 0.6, 0.6, 0.87 }, .built_in = true },
            .sinkbase => .{ .name = "Sink base unit 600", .material = .laminate, .sizes = .{ "SU600", 0.6, 0.6, 0.67 }, .built_in = true },
            .wallunit => .{ .name = "Wall unit 600", .material = .laminate, .sizes = .{ "WU600", 0.6, 0.35, 0.72 }, .built_in = true },
            .worktop => .{ .name = "Worktop, L-shaped", .material = .worktop, .sizes = .{ "WT-L", 3, 2.4, 0.04 }, .built_in = true },
            .sink => .{ .class = .IfcSanitaryTerminal, .kind = "SINK", .name = "Inset sink 500", .material = .stainless, .sizes = .{ "SK500", 0.5, 0.4, 0.2 } },
            .oven => .{ .class = .IfcElectricAppliance, .kind = "ELECTRICCOOKER", .name = "Built-under oven 600", .material = .stainless },
            .dishwasher => .{ .class = .IfcElectricAppliance, .kind = "DISHWASHER", .name = "Dishwasher 600", .material = .stainless },
            .washer => .{ .class = .IfcElectricAppliance, .kind = "WASHINGMACHINE", .name = "Washing machine 600", .material = .laminate },
            .fridge => .{ .class = .IfcElectricAppliance, .kind = "FRIDGE_FREEZER", .name = "Fridge-freezer 600", .material = .stainless },
            .table => .{ .kind = "TABLE", .name = "Dining table 1600", .material = .oak, .sizes = .{ "DT160", 1.6, 0.9, 0.75 } },
            .chair => .{ .kind = "CHAIR", .name = "Dining chair", .material = .oak, .sizes = .{ "DC45", 0.45, 0.45, 0.9 } },
            .sofa => .{ .kind = "SOFA", .name = "Sofa, three seats", .material = .fabric, .sizes = .{ "SF210", 2.1, 0.9, 0.8 } },
            .armchair => .{ .kind = "SOFA", .name = "Armchair", .material = .fabric, .sizes = .{ "AC90", 0.9, 0.85, 0.8 } },
            .coffee => .{ .kind = "TABLE", .name = "Coffee table", .material = .oak, .sizes = .{ "CT100", 1, 0.55, 0.4 } },
            .sideboard => .{ .name = "Sideboard 1400", .material = .oak, .sizes = .{ "SB140", 1.4, 0.4, 0.5 } },
            .bookcase => .{ .kind = "SHELF", .name = "Bookcase 1000", .material = .oak, .sizes = .{ "BC100", 1, 0.3, 1.8 } },
            .desk => .{ .kind = "DESK", .name = "Desk 1400", .material = .oak, .sizes = .{ "DK140", 1.4, 0.7, 0.74 } },
            .double => .{ .kind = "BED", .name = "Double bed 1500", .material = .oak, .sizes = .{ "BD150", 2, 1.5, 1 } },
            .single => .{ .kind = "BED", .name = "Single bed 900", .material = .oak, .sizes = .{ "BD090", 2, 0.9, 1 } },
            .bedside => .{ .name = "Bedside table", .material = .oak, .sizes = .{ "BS40", 0.4, 0.38, 0.5 } },
            .wardrobe => .{ .name = "Wardrobe 1000", .material = .laminate, .sizes = .{ "WR100", 1, 0.6, 2.1 } },
            .bath => .{ .class = .IfcSanitaryTerminal, .kind = "BATH", .name = "Bath 1700", .material = .ceramic, .sizes = .{ "BA170", 1.7, 0.7, 0.55 } },
            .basin => .{ .class = .IfcSanitaryTerminal, .kind = "WASHHANDBASIN", .name = "Pedestal basin 500", .material = .ceramic, .sizes = .{ "WB50", 0.5, 0.42, 0.85 } },
            .wc => .{ .class = .IfcSanitaryTerminal, .kind = "TOILETPAN", .name = "Close-coupled WC", .material = .ceramic, .sizes = .{ "WC68", 0.7, 0.38, 0.8 } },
            .shower => .{ .class = .IfcSanitaryTerminal, .kind = "SHOWER", .name = "Shower enclosure 900", .material = .ceramic, .sizes = .{ "SH90", 0.9, 0.9, 2 } },
            .maple => .{ .class = .IfcGeographicElement, .name = "Tree, maple", .material = .maple, .crown = .{ .radius = 1.2, .height = 2.6, .base = 1.5 } },
            .birch => .{ .class = .IfcGeographicElement, .name = "Tree, birch", .material = .birch, .crown = .{ .radius = 0.9, .height = 3.2, .base = 1.4 } },
            .lamp => .{ .class = .IfcLightFixture, .kind = "POINTSOURCE", .name = "Street lamp 5 m", .material = .painted_steel },
        };
    }

    fn solids(kind: Fitting, a: Allocator) ![]const Solid {
        return switch (kind) {
            .base => a.dupe(Solid, &cupboard(0.87, 0.6)),
            .corner => a.dupe(Solid, &.{box(.laminate, -0.3, 0, 0, 0.6, 0.6, 0.87)}),
            .sinkbase => a.dupe(Solid, &cupboard(0.67, 0.6)),
            .wallunit => a.dupe(Solid, &.{
                box(.laminate, -0.3, 0, 1.45, 0.6, 0.33, 0.72),
                box(.laminate, -0.297, 0.33, 1.453, 0.594, 0.02, 0.714),
                box(.stainless, -0.08, 0.35, 1.5, 0.16, 0.02, 0.012),
            }),
            // Origin in the corner of the kitchen; the runs go to -x and -y.
            .worktop => a.dupe(Solid, &.{try prismZ(a, .worktop, &.{
                &.{ .{ -3, 0 }, .{ -3, -0.62 }, .{ -0.62, -0.62 }, .{ -0.62, -2.4 }, .{ 0, -2.4 }, .{ 0, 0 } },
                &rectangle(-1.75, -0.51, -1.25, -0.11),
            }, 0.87, 0.04)}),
            .sink => a.dupe(Solid, &.{
                try prismZ(a, .stainless, &.{ &rectangle(-0.25, 0.11, 0.25, 0.51), &rectangle(-0.235, 0.125, 0.235, 0.495) }, 0.71, 0.2),
                box(.stainless, -0.25, 0.11, 0.695, 0.5, 0.4, 0.015),
                box(.stainless, -0.015, 0.04, 0.91, 0.03, 0.03, 0.25),
                box(.stainless, -0.015, 0.07, 1.13, 0.03, 0.17, 0.03),
            }),
            .oven => a.dupe(Solid, &appliance(0.87, .black_plastic)),
            .dishwasher => a.dupe(Solid, &appliance(0.87, .stainless)),
            .washer => a.dupe(Solid, &.{
                box(.laminate, -0.298, 0, 0, 0.596, 0.57, 0.85),
                .{ .material = .black_plastic, .profile = .{ .circle = 0.17 }, .frame = .{ .at = .{ 0, 0.57, 0.45 }, .z = .{ 0, 1, 0 }, .x = .{ 1, 0, 0 } }, .depth = 0.03 },
            }),
            .fridge => a.dupe(Solid, &.{
                box(.stainless, -0.298, 0, 0, 0.596, 0.6, 2),
                box(.stainless, -0.298, 0.605, 0.03, 0.596, 0.045, 0.75),
                box(.stainless, -0.298, 0.605, 0.79, 0.596, 0.045, 1.2),
            }),
            .table => a.dupe(Solid, &([_]Solid{box(.oak, -0.8, 0, 0.71, 1.6, 0.9, 0.04)} ++ legs(.oak, 1.56, 0.88, 0.71, 0.07))),
            .chair => a.dupe(Solid, &([_]Solid{box(.oak, -0.225, 0, 0.43, 0.45, 0.45, 0.03)} ++ legs(.oak, 0.45, 0.45, 0.43, 0.035) ++ [_]Solid{box(.oak, -0.225, 0, 0.46, 0.45, 0.03, 0.44)})),
            .sofa => a.dupe(Solid, &([_]Solid{
                box(.fabric, -1.05, 0, 0.1, 2.1, 0.22, 0.7),
                box(.fabric, -1.05, 0.22, 0.1, 0.18, 0.68, 0.5),
                box(.fabric, 0.87, 0.22, 0.1, 0.18, 0.68, 0.5),
                box(.fabric, -0.87, 0.22, 0.1, 0.58, 0.68, 0.33),
                box(.fabric, -0.29, 0.22, 0.1, 0.58, 0.68, 0.33),
                box(.fabric, 0.29, 0.22, 0.1, 0.58, 0.68, 0.33),
            } ++ legs(.oak, 2, 0.85, 0.1, 0.05))),
            .armchair => a.dupe(Solid, &([_]Solid{
                box(.fabric, -0.45, 0, 0.1, 0.9, 0.2, 0.7),
                box(.fabric, -0.45, 0.2, 0.1, 0.16, 0.65, 0.5),
                box(.fabric, 0.29, 0.2, 0.1, 0.16, 0.65, 0.5),
                box(.fabric, -0.29, 0.2, 0.1, 0.58, 0.65, 0.33),
            } ++ legs(.oak, 0.86, 0.82, 0.1, 0.05))),
            .coffee => a.dupe(Solid, &([_]Solid{box(.oak, -0.5, 0, 0.36, 1, 0.55, 0.04)} ++ legs(.oak, 0.96, 0.53, 0.36, 0.05))),
            .sideboard => a.dupe(Solid, &([_]Solid{box(.oak, -0.7, 0, 0.1, 1.4, 0.4, 0.4)} ++ legs(.oak, 1.36, 0.38, 0.1, 0.05))),
            .bookcase => a.dupe(Solid, &.{
                box(.oak, -0.5, 0, 0, 0.02, 0.3, 1.8),
                box(.oak, 0.48, 0, 0, 0.02, 0.3, 1.8),
                box(.oak, -0.48, 0, 0, 0.96, 0.01, 1.8),
                box(.oak, -0.48, 0.01, 0.05, 0.96, 0.29, 0.02),
                box(.oak, -0.48, 0.01, 0.4, 0.96, 0.29, 0.02),
                box(.oak, -0.48, 0.01, 0.75, 0.96, 0.29, 0.02),
                box(.oak, -0.48, 0.01, 1.1, 0.96, 0.29, 0.02),
                box(.oak, -0.48, 0.01, 1.45, 0.96, 0.29, 0.02),
                box(.oak, -0.48, 0.01, 1.78, 0.96, 0.29, 0.02),
            }),
            .desk => a.dupe(Solid, &([_]Solid{box(.oak, -0.7, 0, 0.71, 1.4, 0.7, 0.03)} ++ legs(.painted_steel, 1.36, 0.68, 0.71, 0.04))),
            .double => a.dupe(Solid, &(bed(1.5) ++ [_]Solid{ pillow(-0.68), pillow(0.06) })),
            .single => a.dupe(Solid, &(bed(0.9) ++ [_]Solid{pillow(-0.31)})),
            .bedside => a.dupe(Solid, &.{box(.oak, -0.2, 0, 0, 0.4, 0.38, 0.5)}),
            .wardrobe => a.dupe(Solid, &.{
                box(.laminate, -0.5, 0, 0, 1, 0.58, 2.1),
                box(.laminate, -0.497, 0.58, 0.05, 0.495, 0.02, 2.04),
                box(.laminate, 0.002, 0.58, 0.05, 0.495, 0.02, 2.04),
            }),
            .bath => a.dupe(Solid, &.{
                try prismZ(a, .ceramic, &.{ &rectangle(-0.85, 0, 0.85, 0.7), &oval(24, .{ 0, 0.35 }, .{ 0.77, 0.27 }) }, 0.1, 0.45),
                box(.ceramic, -0.85, 0, 0, 1.7, 0.7, 0.1),
            }),
            .basin => a.dupe(Solid, &.{
                try prismZ(a, .ceramic, &.{ &rectangle(-0.25, 0, 0.25, 0.42), &oval(20, .{ 0, 0.24 }, .{ 0.19, 0.13 }) }, 0.7, 0.15),
                box(.ceramic, -0.25, 0, 0.67, 0.5, 0.42, 0.03),
                box(.ceramic, -0.09, 0.05, 0, 0.18, 0.18, 0.67),
            }),
            .wc => a.dupe(Solid, &.{
                box(.ceramic, -0.19, 0, 0.4, 0.38, 0.17, 0.4),
                box(.ceramic, -0.1, 0, 0, 0.2, 0.2, 0.4),
                try prismZ(a, .ceramic, &.{&pan(0)}, 0, 0.25),
                try prismZ(a, .ceramic, &.{ &pan(0), &pan(0.045) }, 0.25, 0.15),
                try prismZ(a, .ceramic, &.{ &pan(0), &pan(0.05) }, 0.4, 0.02),
            }),
            .shower => a.dupe(Solid, &.{
                box(.ceramic, -0.45, 0, 0, 0.9, 0.9, 0.1),
                box(.glass, -0.45, 0.89, 0.1, 0.9, 0.01, 1.9),
                box(.glass, -0.45, 0.01, 0.1, 0.01, 0.88, 1.9),
                box(.stainless, -0.02, 0, 1, 0.04, 0.03, 1),
                box(.stainless, -0.1, 0.03, 1.96, 0.2, 0.25, 0.02),
            }),
            .maple => a.dupe(Solid, &.{.{ .material = .bark, .profile = .{ .circle = 0.09 }, .depth = 1.7 }}),
            .birch => a.dupe(Solid, &.{.{ .material = .bark, .profile = .{ .circle = 0.06 }, .depth = 1.7 }}),
            .lamp => a.dupe(Solid, &.{
                .{ .material = .painted_steel, .profile = .{ .circle = 0.05 }, .depth = 5 },
                box(.painted_steel, -0.03, 0, 5, 0.06, 1, 0.06),
                box(.glass, -0.09, 0.6, 4.94, 0.18, 0.4, 0.06),
            }),
        };
    }

    fn legs(material: Material, w: f64, d: f64, h: f64, s: f64) [4]Solid {
        return .{
            box(material, -w / 2, 0, 0, s, s, h),
            box(material, w / 2 - s, 0, 0, s, s, h),
            box(material, -w / 2, d - s, 0, s, s, h),
            box(material, w / 2 - s, d - s, 0, s, s, h),
        };
    }
    fn cupboard(h: f64, d: f64) [4]Solid {
        return .{
            box(.laminate, -0.3, 0, 0, 0.6, d - 0.07, 0.1),
            box(.laminate, -0.3, 0, 0.1, 0.6, d - 0.02, h - 0.1),
            box(.laminate, -0.297, d - 0.02, 0.103, 0.594, 0.02, h - 0.106),
            box(.stainless, -0.08, d, h - 0.08, 0.16, 0.02, 0.012),
        };
    }
    fn appliance(h: f64, front: Material) [3]Solid {
        return .{
            box(.laminate, -0.298, 0, 0, 0.596, 0.57, h),
            box(front, -0.29, 0.57, 0.12, 0.58, 0.025, h - 0.14),
            box(.stainless, -0.22, 0.595, h - 0.1, 0.44, 0.025, 0.02),
        };
    }
    fn bed(w: f64) [3]Solid {
        return .{
            box(.oak, -w / 2, 0, 0, w, 0.05, 1),
            box(.oak, -w / 2, 0.05, 0.1, w, 1.95, 0.2),
            box(.linen, -w / 2 + 0.02, 0.05, 0.3, w - 0.04, 1.93, 0.22),
        };
    }
    fn pillow(x: f64) Solid {
        return box(.linen, x, 0.1, 0.52, 0.62, 0.4, 0.12);
    }
    fn pan(inset: f64) [20]XY {
        return oval(20, .{ 0, 0.45 }, .{ 0.18 - inset, 0.25 - inset });
    }

    /// A lumpy closed crown: five rings of ten points between two poles.
    const Crown = struct {
        const rings = 5;
        const around = 10;
        points: [rings * around + 2]XYZ,
        faces: [2 * rings * around][3]u32,
    };
    fn crownMesh(kind: Fitting) Crown {
        const crown = kind.spec().crown.?;
        const rings = Crown.rings;
        const around = Crown.around;
        var mesh: Crown = undefined;
        mesh.points[0] = .{ 0, 0, crown.base };
        for (1..rings + 1) |i| for (0..around) |k| {
            const polar = pi * float(i) / (rings + 1);
            const turn = 2 * pi * float(k) / around;
            const r = crown.radius * @sin(polar) * (1 + 0.1 * @sin(3 * turn + 2 * float(i)));
            mesh.points[vertex(i, k)] = .{ r6(r * @cos(turn)), r6(r * @sin(turn)), r6(crown.base + crown.height * (1 - @cos(polar)) / 2) };
        };
        const last = mesh.points.len - 1;
        mesh.points[last] = .{ 0, 0, r6(crown.base + crown.height) };
        var faces: List([3]u32) = .initBuffer(&mesh.faces);
        for (0..around) |k| {
            faces.appendAssumeCapacity(.{ 0, vertex(1, k + 1), vertex(1, k) });
            faces.appendAssumeCapacity(.{ last, vertex(rings, k), vertex(rings, k + 1) });
            for (1..rings) |i| {
                faces.appendAssumeCapacity(.{ vertex(i, k), vertex(i, k + 1), vertex(i + 1, k + 1) });
                faces.appendAssumeCapacity(.{ vertex(i, k), vertex(i + 1, k + 1), vertex(i + 1, k) });
            }
        }
        return mesh;
    }
    fn vertex(i: usize, k: usize) u32 {
        return @intCast(1 + (i - 1) * Crown.around + k % Crown.around);
    }
};

// ---------------------------------------------------------------- what the houses leave for the end
// The BIM commands write walls, windows, doors, slabs, roofs and rooms at once. Everything else is collected here
// and written in a few bulk calls, because one call per part would be slow and types are shared by all houses.

/// Something that has an id already, or a part that gets one at the end.
const Product = union(enum) { id: u64, part: usize };
const Part = struct {
    class: Text,
    key: Text,
    name: Text,
    container: u64,
    solids: []const Solid = &.{},
    disk: ?Disk = null,
    whole: ?usize = null, // the part that this one is aggregated to, instead of being contained
    object_type: ?Text = null,
    tail: []const Value = &.{.omitted},
    frame: Frame = .{},
    items: []const u64 = &.{},
    id: u64 = 0,
};
const Instance = struct {
    type: Fitting,
    key: Text,
    container: u64,
    frame: Frame,
    scale: f64 = 1,
    mirrored: bool = false,
    items: [2]u64 = undefined, // trees have a stem and a crown
    id: u64 = 0,

    fn mapped(i: *const Instance) []const u64 {
        return i.items[0..if (i.type.spec().crown == null) 1 else 2];
    }
};
const Opening = struct {
    key: Text,
    name: Text,
    host: u64,
    at: XYZ,
    solid: Solid,
    hatch: ?struct { key: Text, name: Text, container: u64, tag: Text } = null,
};
const Quantity = struct {
    enum { length, area, volume },
    Text,
    f64,
};
const Quantities = struct { key: Text, name: Text, product: Product, values: []const Quantity };
const PropertySet = struct { name: Text, properties: []const Property, products: List(u64) = .empty, parts: List(usize) = .empty };
const Built = struct { key: Text, building: u64, zone: []const u64, pipes: []const usize };
const Groups = std.StringArrayHashMapUnmanaged(List(u64)); // "wall/stud" -> products of that type

/// addProducts knows these; the other classes are written as entities.
fn productKind(class: Text) ?u8 {
    const kinds: std.StaticStringMap(u8) = .initComptime(.{ .{ "IfcWall", 0 }, .{ "IfcSlab", 3 }, .{ "IfcSpace", 8 }, .{ "IfcFurniture", 5 } });
    return kinds.get(class);
}

// Route the component writer through the same numbered batch as the house.
const Batch = struct {
    estate: *Estate,
    pub fn create(b: Batch, class: Text, attributes: anytype) !u64 {
        return b.estate.make(class, attributes);
    }
};

const Estate = struct {
    params: *const Design,
    arena: Allocator,
    model: slopifc.Model,
    ids: slopifc.Ids,
    rows: slopifc.Rows,
    tx: slopifc.Transaction = undefined,
    next: u64 = 0, // the number of the next entity in this transaction

    parts: List(Part) = .empty,
    instances: List(Instance) = .empty,
    openings: List(Opening) = .empty,
    occurrences: Groups = .empty,
    layered: Groups = .empty, // the same for material layer sets
    property_sets: std.StringArrayHashMapUnmanaged(PropertySet) = .empty,
    quantities: List(Quantities) = .empty,
    dressings: List(struct { product: u64, solids: []const Solid, items: []const u64 = &.{} }) = .empty, // mullions and sills for windows and doors
    tags: List(struct { u64, Text }) = .empty,
    container_keys: std.AutoHashMapUnmanaged(u64, Text) = .empty, // seeds need a name that stays the same when the numbering changes
    houses: List(Built) = .empty,
    by_material: std.AutoArrayHashMapUnmanaged(Material, List(usize)) = .empty, // parts made of only that
    gutters: List(usize) = .empty,
    downpipes: List(usize) = .empty,
    placements: std.AutoHashMapUnmanaged(u64, u64) = .empty,

    solids: List(Solid) = .empty,
    solid_ids: []const u64 = &.{},
    opening_items: []const u64 = &.{},
    hatch_items: []const u64 = &.{},
    crowns: std.EnumArray(Fitting, u64) = .initFill(0),
    maps: std.EnumArray(Fitting, [2]u64) = .initFill(.{ 0, 0 }),
    styles: std.EnumArray(Material, u64) = .initFill(0),
    materials: std.EnumArray(Material, u64) = .initFill(0),
    catalog: @import("material_ifc.zig").WriterFor(Batch) = undefined,
    layer_sets: std.StringHashMapUnmanaged(u64) = .empty,

    fn create(arena: Allocator, gpa: Allocator, params: *const Design) !Estate {
        const model: slopifc.Model = try .create(arena, .IFC4, timestamp);
        errdefer model.close();
        var e: Estate = .{ .arena = arena, .params = params, .model = model, .ids = undefined, .rows = .init(gpa) };
        const samples = [_]c.SlopIfcEditBytes{slopifc.span(c.SlopIfcEditBytes, "slopifc samples")};
        const view = [_]c.SlopIfcEditBytes{slopifc.span(c.SlopIfcEditBytes, "ViewDefinition [DesignTransferView_V1.0]")};
        // The size and the version tell that `fields` stand behind the usual request.
        const request: c.SlopIfcEditBootstrapExtended = .{
            .prefix = slopifc.request(c.SlopIfcEditBootstrap, .{
                .descriptor_size = @sizeOf(c.SlopIfcEditBootstrapExtended),
                .flags = c.SLOPIFC_EDIT_BOOTSTRAP_SPATIAL | c.SLOPIFC_EDIT_BOOTSTRAP_HEADER_STAMP | c.SLOPIFC_EDIT_CREATE_RANDOM_BYTES,
                .project_name = params.project,
                .site = params.street,
                .building = try e.format("1 {s}", .{params.street}),
                .storey = "Ground floor",
                .header_stamp = slopifc.request(c.SlopIfcEditHeaderStamp, .{ .abi_version = 2, .timestamp = timestamp, .authors = &samples, .author_count = 1, .originating_system = "slopifc" }),
                .random_bytes = try e.seeds("bootstrap", 7),
            }),
            .fields = .{ .flags = 1, .description = &view, .description_count = 1 },
        };
        const result = try model.call("bootstrap", .{ &request.prefix, &slopifc.request(c.SlopIfcEditOptions, .{}) });
        defer result.release();
        e.ids = (try result.created()).bootstrap;
        try e.container_keys.put(e.arena, e.ids.site, "site");
        return e;
    }

    fn format(e: *const Estate, comptime pattern: Text, args: anytype) !Text {
        return std.fmt.allocPrint(e.arena, pattern, args);
    }

    fn seed(e: *const Estate, key: Text, suffix: ?usize) [16]u8 {
        return identitySeed(e.params.identity, key, suffix);
    }
    /// `n` GlobalIds for one command: key/0, key/1, ...
    fn seeds(e: *const Estate, key: Text, n: usize) ![]const u8 {
        const bytes = try e.arena.alloc([16]u8, n);
        for (bytes, 0..) |*b, i| b.* = e.seed(key, i);
        return @ptrCast(bytes);
    }
    /// The same as the building commands take it.
    fn seeds64(e: *const Estate, key: Text, n: usize) ![]const u8 {
        const encoder = std.base64.standard.Encoder;
        return encoder.encode(try e.arena.alloc(u8, encoder.calcSize(16 * n)), try e.seeds(key, n));
    }

    fn push(e: *Estate, map: anytype, key: anytype, value: anytype) !void {
        const entry = try map.getOrPutValue(e.arena, key, .empty);
        try entry.value_ptr.append(e.arena, value);
    }
    fn addPart(e: *Estate, part: Part) !usize {
        // The bulk writer consumes attributes after the caller's stack frame is gone.
        var owned = part;
        owned.tail = try e.arena.dupe(Value, part.tail);
        try e.parts.append(e.arena, owned);
        return e.parts.items.len - 1;
    }
    fn list(e: *const Estate, solids: []const Solid) ![]const Solid {
        return e.arena.dupe(Solid, solids);
    }
    /// One property set shared by every product that has the same values.
    fn properties(e: *Estate, group: Text, name: Text, product: Product, values: []const ?Property) !void {
        const entry = try e.property_sets.getOrPut(e.arena, try e.format("{s}/{s}", .{ name, group }));
        if (!entry.found_existing) {
            var given: List(Property) = .empty;
            for (values) |value| if (value) |v| try given.append(e.arena, v);
            entry.value_ptr.* = .{ .name = name, .properties = given.items };
        }
        switch (product) {
            .id => |id| try entry.value_ptr.products.append(e.arena, id),
            .part => |part| try entry.value_ptr.parts.append(e.arena, part),
        }
    }
    fn quantity(e: *Estate, key: Text, name: Text, product: Product, values: []const Quantity) !void {
        try e.quantities.append(e.arena, .{ .key = key, .name = name, .product = product, .values = try e.arena.dupe(Quantity, values) });
    }
    fn idOf(e: *const Estate, product: Product) u64 {
        return switch (product) {
            .id => |id| id,
            .part => |part| e.parts.items[part].id,
        };
    }
    fn idsOf(e: *const Estate, parts: []const usize) ![]const u64 {
        const ids = try e.arena.alloc(u64, parts.len);
        for (ids, parts) |*id, part| id.* = e.parts.items[part].id;
        return ids;
    }
    fn placementOf(e: *Estate, product: u64) !u64 {
        const entry = try e.placements.getOrPut(e.arena, product);
        if (!entry.found_existing) entry.value_ptr.* = try e.model.get(.ref, product, "ObjectPlacement");
        return entry.value_ptr.*;
    }

    fn addPropertySet(e: *Estate, name: Text, products: []const u64, key: Text, values: []const Property) !void {
        const all = try e.arena.alloc(slopifc.Property, values.len);
        for (all, values) |*to, *p| to.* = .{ p.name, .{ .typed = .{ p.type, &p.value } } };
        try e.model.addPropertySet(products, name, all, .{ .random_bytes = (try e.seeds(key, 2))[0..32] });
    }
    fn writePropertySets(e: *Estate, ready: bool) !void {
        for (e.property_sets.keys(), e.property_sets.values()) |key, set| {
            if ((set.parts.items.len == 0) != ready) continue;
            const products = try std.mem.concat(e.arena, u64, &.{ set.products.items, try e.idsOf(set.parts.items) });
            try e.addPropertySet(set.name, products, key, set.properties);
        }
    }

    fn west(e: *const Estate) f64 {
        const p = e.params;
        return r6((p.width + p.garage_width - p.frontage) / 2);
    }

    fn fences(e: *Estate) !void {
        const x = e.west();
        const end = r6(x + e.params.frontage);
        const rear = r6(e.params.plot_depth - e.params.setback);
        try e.fence("fence/1/side0", .{ x, 0 }, .{ x, r6(rear - 0.06) }, false);
        try e.fence("fence/1/rear0", .{ x, rear }, .{ end, rear }, true);
        try e.fence("fence/1/side1", .{ end, 0 }, .{ end, r6(rear - 0.06) }, false);
    }
    /// Posts, three rails and boarding, from one point to another.
    fn fence(e: *Estate, key: Text, a: XY, b: XY, last_post: bool) !void {
        const length = distance(a, b);
        const bays: usize = @intFromFloat(@ceil(length / 1.83));
        const pitch = length / float(bays);
        var solids: List(Solid) = .empty;
        for (0..bays) |i| {
            const x = pitch * float(i);
            try solids.append(e.arena, box(.fencing, x - 0.05, -0.05, 0, 0.1, 0.1, 1.85));
            try solids.append(e.arena, box(.fencing, x + 0.055, 0, 0.05, pitch - 0.11, 0.02, 1.7));
            for ([_]f64{ 0.25, 0.85, 1.45 }) |z| try solids.append(e.arena, box(.fencing, x + 0.055, -0.04, z, pitch - 0.11, 0.04, 0.09));
        }
        if (last_post) try solids.append(e.arena, box(.fencing, length - 0.05, -0.05, 0, 0.1, 0.1, 1.85));
        try e.push(&e.by_material, Material.fencing, try e.addPart(.{
            .class = "IfcRailing",
            .key = key,
            .name = "Boundary fence",
            .object_type = "Fence",
            .container = e.ids.site,
            .solids = solids.items,
            .tail = &.{ .omitted, .{ .enumeration = "USERDEFINED" } },
            .frame = .{ .at = .{ a[0], a[1], ground_z }, .z = .{ 0, 0, 1 }, .x = .{ r6((b[0] - a[0]) / length), r6((b[1] - a[1]) / length), 0 } },
        }));
    }

    // ---------------------------------------------------------------- bulk: solids, meshes, mapped items, products

    fn bulk(e: *Estate) !void {
        const a = e.arena;
        // Which types are used, with their occurrences
        var used: std.EnumArray(Fitting, List(*Instance)) = .initFill(.empty);
        for (e.instances.items) |*i| try used.getPtr(i.type).append(a, i);

        for (e.parts.items) |p| try e.solids.appendSlice(a, p.solids);
        for (e.dressings.items) |d| try e.solids.appendSlice(a, d.solids);
        for (e.openings.items) |o| try e.solids.append(a, o.solid);
        var hatches: usize = 0;
        for (e.openings.items) |o| if (o.hatch != null) {
            try e.solids.append(a, box(.painted_timber, -0.35, -0.45, 0.01, 0.7, 0.9, 0.03));
            hatches += 1;
        };
        var counts: std.EnumArray(Fitting, usize) = .initFill(0);
        for (std.enums.values(Fitting)) |kind| if (used.get(kind).items.len > 0) {
            const solids = try kind.solids(a);
            counts.set(kind, solids.len);
            try e.solids.appendSlice(a, solids);
        };
        e.solid_ids = try e.sweep(e.solids.items);
        var ids = e.solid_ids;
        for (e.parts.items) |*p| p.items = take(&ids, p.solids.len);
        for (e.dressings.items) |*d| d.items = take(&ids, d.solids.len);
        e.opening_items = take(&ids, e.openings.items.len);
        e.hatch_items = take(&ids, hatches);

        var points: List(XYZ) = .empty;
        var faces: List([3]u32) = .empty;
        var vertex_offsets: List(u64) = .empty;
        var triangle_offsets: List(u64) = .empty;
        const trees = [_]Fitting{ .maple, .birch };
        var planted: List(Fitting) = .empty;
        for (trees) |kind| if (used.get(kind).items.len > 0) {
            try planted.append(a, kind);
            const mesh = kind.crownMesh();
            try vertex_offsets.append(a, points.items.len);
            try triangle_offsets.append(a, faces.items.len);
            try points.appendSlice(a, &mesh.points);
            try faces.appendSlice(a, &mesh.faces);
        };
        if (planted.items.len > 0) {
            try vertex_offsets.append(a, points.items.len);
            try triangle_offsets.append(a, faces.items.len);
            const meshes = try e.model.add("triangle_meshes", slopifc.request(c.SlopIfcEditMeshColumns, .{
                .position_width = 8,
                .positions = @as(*const anyopaque, @ptrCast(points.items)),
                .vertex_count = points.items.len,
                .indices = faces.items,
                .vertex_offsets = vertex_offsets.items,
                .triangle_offsets = triangle_offsets.items,
                .closed = @as([]const u8, (&[_]u8{ 1, 1 })[0..planted.items.len]),
            }));
            for (planted.items, meshes) |kind, id| e.crowns.set(kind, id);
        }

        // Types: one representation map (two for trees), one mapped item per occurrence
        for (std.enums.values(Fitting)) |kind| {
            const mine = used.get(kind).items;
            if (mine.len == 0) continue;
            const crown = [_]u64{e.crowns.get(kind)};
            const stem = take(&ids, counts.get(kind));
            for ([_][]const u64{ stem, &crown }, 0..) |items, k| if (items[0] != 0) {
                const frames = try a.alloc(Frame, mine.len);
                const mirrored = try a.alloc(bool, mine.len);
                const scales = try a.alloc(f64, mine.len);
                for (mine, frames, mirrored, scales) |i, *frame, *flip, *scale| {
                    frame.* = .{ .x = if (i.mirrored) .{ -1, 0, 0 } else null }; // mirroring reverses y, so a half turn is added to mirror in x instead
                    flip.* = i.mirrored;
                    scale.* = i.scale;
                }
                const made = try e.model.bulk("mapped_items", slopifc.request(c.SlopIfcEditMappedItemColumns, .{
                    .body_context = e.ids.body_context,
                    .items = items,
                    .transforms = try e.columns(frames),
                    .mirrored = mirrored,
                    .scales = scales,
                }));
                e.maps.getPtr(kind)[k] = made.map;
                for (mine, made.ids) |i, id| i.items[k] = id;
            };
        }
        try e.placeProducts();
    }

    fn take(ids: *[]const u64, n: usize) []const u64 {
        defer ids.* = ids.*[n..];
        return ids.*[0..n];
    }

    const Columns = struct { positions: []const XYZ, axes: []const XYZ, ref_directions: []const XYZ };
    fn columns(e: *Estate, frames: []const Frame) !Columns {
        const positions = try e.arena.alloc(XYZ, frames.len);
        const zs = try e.arena.alloc(XYZ, frames.len);
        const xs = try e.arena.alloc(XYZ, frames.len);
        for (frames, positions, zs, xs) |f, *at, *z, *x| {
            at.* = f.at;
            z.* = f.z orelse .{ 0, 0, 1 };
            x.* = f.x orelse .{ 1, 0, 0 };
        }
        return .{ .positions = positions, .axes = zs, .ref_directions = xs };
    }

    fn sweep(e: *Estate, solids: []const Solid) ![]const u64 {
        const a = e.arena;
        const Row = struct { kind: u8, parameters: [4]f64, frame: Frame, sweep: u8, direction: XYZ, origin: XYZ, depth: f64 };
        var rows: std.MultiArrayList(Row) = .empty;
        var points: List(XY) = .empty;
        var ring_offsets: List(u64) = .empty;
        var profile_offsets: List(u64) = .empty;
        try ring_offsets.append(a, 0);
        try profile_offsets.append(a, 0);
        for (solids) |s| {
            if (s.profile == .rings) for (s.profile.rings) |ring| {
                try points.appendSlice(a, ring);
                try ring_offsets.append(a, points.items.len);
            };
            try profile_offsets.append(a, ring_offsets.items.len - 1);
            try rows.append(a, .{
                .kind = switch (s.profile) {
                    .rect => 0,
                    .circle => 1,
                    .rings => 3,
                },
                .parameters = switch (s.profile) {
                    .rect => |r| .{ r[0], r[1], 0, 0 },
                    .circle => |r| .{ r, 0, 0, 0 },
                    .rings => .{ 0, 0, 0, 0 },
                },
                .frame = s.frame,
                .sweep = @intFromBool(s.revolve != null),
                .direction = if (s.revolve) |r| r.axis else .{ 0, 0, 1 },
                .origin = if (s.revolve) |r| r.origin else .{ 0, 0, 0 },
                .depth = s.depth,
            });
        }
        const slice = rows.slice();
        return e.model.add("swept_solids", slopifc.request(c.SlopIfcEditSweptSolidColumns, .{
            .profile_kinds = slice.items(.kind),
            .profile_parameters = slice.items(.parameters),
            .placements = try e.columns(slice.items(.frame)),
            .sweep_kinds = slice.items(.sweep),
            .directions = slice.items(.direction),
            .axis_origins = slice.items(.origin),
            .depths_or_angles = slice.items(.depth),
            .ring_points = points.items,
            .ring_offsets = ring_offsets.items,
            .profile_ring_offsets = profile_offsets.items,
        }));
    }

    fn placeProducts(e: *Estate) !void {
        const a = e.arena;
        const Row = struct { kind: u8, frame: Frame, container: u64, id: *u64, seed: [16]u8 };
        var rows: std.MultiArrayList(Row) = .empty;
        var items: List(u64) = .empty;
        var item_offsets: List(u64) = .empty;
        var names: List(u8) = .empty;
        var name_offsets: List(u64) = .empty;
        for (e.parts.items) |*p| if (productKind(p.class)) |kind| {
            try rows.append(a, .{ .kind = kind, .frame = p.frame, .container = p.container, .id = &p.id, .seed = e.seed(p.key, null) });
            try item_offsets.append(a, items.items.len);
            try items.appendSlice(a, p.items);
            try name_offsets.append(a, names.items.len);
            try names.appendSlice(a, p.name);
        };
        for (e.instances.items) |*i| if (productKind(@tagName(i.type.spec().class))) |kind| {
            try rows.append(a, .{ .kind = kind, .frame = i.frame, .container = i.container, .id = &i.id, .seed = e.seed(i.key, null) });
            try item_offsets.append(a, items.items.len);
            try items.appendSlice(a, i.mapped());
            try name_offsets.append(a, names.items.len);
            try names.appendSlice(a, i.type.spec().name);
        };
        try item_offsets.append(a, items.items.len);
        try name_offsets.append(a, names.items.len);
        const slice = rows.slice();
        // One relationship for each container and kind: rooms are aggregated, the others contained.
        var relations: std.AutoHashMapUnmanaged(struct { u64, bool }, void) = .empty;
        for (slice.items(.container), slice.items(.kind)) |container, kind| try relations.put(a, .{ container, kind == 8 }, {});
        var entropy: List([16]u8) = .empty;
        try entropy.appendSlice(a, slice.items(.seed));
        for (0..relations.count()) |i| try entropy.append(a, e.seed("products/rel", i));
        const ids = try e.model.add("products", slopifc.request(c.SlopIfcEditProductColumns, .{
            .flags = c.SLOPIFC_EDIT_CREATE_RANDOM_BYTES,
            .body_context = e.ids.body_context,
            .kinds = slice.items(.kind),
            .placements = try e.columns(slice.items(.frame)),
            .containers = slice.items(.container),
            .items = items.items,
            .item_offsets = item_offsets.items,
            .names = names.items,
            .name_offsets = name_offsets.items,
            .random_bytes = @as(Text, @ptrCast(entropy.items)),
        }));
        for (slice.items(.id), ids) |to, id| to.* = id;
    }

    // ---------------------------------------------------------------- everything there is no command for, in one transaction

    fn begin(e: *Estate) !void {
        e.tx = try e.model.begin();
        e.next = 0;
    }
    fn publish(e: *Estate) !void {
        _ = try e.rows.send(e.tx);
        try e.tx.publish();
    }
    /// The first entity of a transaction tells the number; the others are counted on from it and go out in blocks.
    /// (Reserved ids would do the same, but those that are left over stay lost.)
    fn make(e: *Estate, class: Text, attributes: anytype) !u64 {
        if (e.next == 0) {
            e.next = try e.tx.create(class, attributes);
        } else {
            if (e.rows.list.items.len == 4096) _ = try e.rows.send(e.tx);
            try e.rows.add(class, attributes);
        }
        e.next += 1;
        return e.next - 1;
    }
    fn guid(e: *const Estate, key: Text) [22]u8 {
        return slopifc.globalId(e.seed(key, null));
    }
    fn named(e: *Estate, class: Text, key: Text, name: ?Text, attributes: anytype) !u64 {
        return e.make(class, .{ e.guid(key), null, name, null } ++ attributes);
    }
    fn relate(e: *Estate, class: Text, key: Text, attributes: anytype) !void {
        _ = try e.named(class, key, null, attributes);
    }
    fn axes(e: *Estate, frame: Frame) !u64 {
        const point = try e.make("IfcCartesianPoint", .{frame.at});
        return e.make("IfcAxis2Placement3D", .{
            point,
            if (frame.z) |z| try e.make("IfcDirection", .{z}) else null,
            if (frame.x) |x| try e.make("IfcDirection", .{x}) else null,
        });
    }

    fn binding(e: *const Estate, role: Material) ?MaterialSpec {
        const finishes = e.params.finishes orelse return null;
        if (finishes.material(@tagName(role))) |m| return m;
        // A partial schedule can define concrete in a slab stack and leave
        // footings on the preset. Reuse that definition for the same name.
        const name = role.look().name;
        for (finishes.materials) |entry| if (is(entry.material.name, name)) return entry.material;
        for (finishes.constructions) |entry| {
            for (entry.stack.items) |layer| if (is(layer.material.name, name)) return layer.material;
        }
        return null;
    }
    fn stack(e: *const Estate, role: Text) ?Stack {
        const finishes = e.params.finishes orelse return null;
        return finishes.stack(role);
    }
    fn face(e: *const Estate, role: Text, top: bool) ?Appearance {
        const items = (e.stack(role) orelse return null).items;
        return items[if (top) items.len - 1 else 0].material.appearance;
    }
    fn rgba(e: *const Estate, role: Material, finish: ?Appearance) RGBA {
        const color = finish orelse (e.binding(role) orelse return role.look().rgba).appearance orelse return role.look().rgba;
        return .{ color.red, color.green, color.blue, color.opacity };
    }
    fn styleOf(e: *Estate, material: Material) !u64 {
        if (e.binding(material)) |m| if (m.appearance) |color| return e.catalog.surface(color);
        const style = e.styles.getPtr(material);
        if (style.* == 0) {
            const look = material.look();
            const colour = try e.make("IfcColourRgb", .{ null, look.rgba[0], look.rgba[1], look.rgba[2] });
            const shading = try e.make("IfcSurfaceStyleRendering", .{ colour, r6(1 - look.rgba[3]), null, null, null, null, null, null, .NOTDEFINED });
            style.* = try e.make("IfcSurfaceStyle", .{ look.name, .BOTH, .{shading} });
        }
        return style.*;
    }
    fn materialOf(e: *Estate, material: Material) !u64 {
        if (e.binding(material)) |m| return e.catalog.materialOf(m);
        const id = e.materials.getPtr(material);
        if (id.* == 0) {
            const look = material.look();
            id.* = try e.make("IfcMaterial", .{ look.name, null, look.category });
            const item = try e.make("IfcStyledItem", .{ null, .{try e.styleOf(material)}, null });
            const representation = try e.make("IfcStyledRepresentation", .{ e.ids.model_context, "Style", "Material", .{item} });
            _ = try e.make("IfcMaterialDefinitionRepresentation", .{ null, null, .{representation}, id.* });
        }
        return id.*;
    }
    fn paint(e: *Estate, item: u64, material: Material) !void {
        _ = try e.make("IfcStyledItem", .{ item, .{try e.styleOf(material)}, null });
    }
    fn shape(e: *Estate, kind: Text, items: []const u64) !u64 {
        const representation = try e.make("IfcShapeRepresentation", .{ e.ids.body_context, "Body", kind, items });
        return e.make("IfcProductDefinitionShape", .{ null, null, .{representation} });
    }
    fn addProduct(e: *Estate, class: Text, key: Text, name: Text, object_type: ?Text, parent: u64, frame: Frame, body: u64, tail: []const Value) !u64 {
        const placement = try e.make("IfcLocalPlacement", .{ parent, try e.axes(frame) });
        const id = e.guid(key);
        const head = [_]Value{ .{ .text = &id }, .omitted, .{ .text = name }, .omitted, if (object_type) |t| .{ .text = t } else .omitted, .{ .ref = placement }, .{ .ref = body } };
        const made = try e.make(class, @as([]const Value, try std.mem.concat(e.arena, Value, &.{ &head, tail })));
        try e.placements.put(e.arena, made, placement);
        return made;
    }

    /// IfcIndexedPolyCurve through the corners of a path, with a true arc of radius `bend` at each one.
    fn filleted(e: *Estate, disk: Disk) !u64 {
        const V = @Vector(3, f64);
        const path = disk.path;
        var points: List(XYZ) = .empty;
        var segments: List(Value) = .empty;
        try points.append(e.arena, path[0]);
        for (path[1 .. path.len - 1], 1..) |corner, i| {
            const p: V = corner;
            const a = unit(p, path[i - 1]);
            const b = unit(p, path[i + 1]);
            const cosine = @reduce(.Add, a * b);
            const half_sine = @sqrt((1 - cosine) / 2);
            const half_cosine = @sqrt((1 + cosine) / 2);
            const tangent = disk.bend * half_cosine / half_sine;
            const to_arc = disk.bend / half_sine - disk.bend;
            const middle = (a + b) / @as(V, @splat(2 * half_cosine));
            const n: i64 = @intCast(points.items.len);
            for ([_]V{ a, middle, b }, [_]f64{ tangent, to_arc, tangent }) |d, t| {
                const q: XYZ = p + d * @as(V, @splat(t));
                try points.append(e.arena, .{ r6(q[0]), r6(q[1]), r6(q[2]) });
            }
            try segments.append(e.arena, try e.segment("IFCLINEINDEX", &.{ n, n + 1 }));
            try segments.append(e.arena, try e.segment("IFCARCINDEX", &.{ n + 1, n + 2, n + 3 }));
        }
        try points.append(e.arena, path[path.len - 1]);
        const n: i64 = @intCast(points.items.len);
        try segments.append(e.arena, try e.segment("IFCLINEINDEX", &.{ n - 1, n }));
        const all = try e.make("IfcCartesianPointList3D", .{points.items});
        return e.make("IfcIndexedPolyCurve", .{ all, segments.items, false });
    }
    fn segment(e: *Estate, class: Text, indices: []const i64) !Value {
        const values = try e.arena.alloc(Value, indices.len);
        for (values, indices) |*value, i| value.* = .{ .integer = i };
        const all = try e.arena.create(Value);
        all.* = .{ .list = values };
        return .{ .typed = .{ class, all } };
    }
    fn unit(a: @Vector(3, f64), b: @Vector(3, f64)) @Vector(3, f64) {
        const d = b - a;
        return d / @as(@Vector(3, f64), @splat(@sqrt(@reduce(.Add, d * d))));
    }

    fn entities(e: *Estate) !void {
        const a = e.arena;
        try e.begin();
        e.catalog = .{ .a = a, .tx = .{ .estate = e }, .context = e.ids.model_context };
        try e.changes();
        for (e.solids.items, e.solid_ids) |solid, id| {
            if (solid.finish) |color| try e.catalog.style(id, color) else if (solid.material) |m| try e.paint(id, m);
        }
        for ([_]Fitting{ .maple, .birch }) |kind| if (e.crowns.get(kind) != 0) try e.paint(e.crowns.get(kind), kind.spec().material);

        // Parts and mapped occurrences of the remaining classes
        var contained: std.AutoArrayHashMapUnmanaged(u64, List(u64)) = .empty;
        var wholes: std.AutoArrayHashMapUnmanaged(usize, List(u64)) = .empty;
        for (e.parts.items) |*part| if (productKind(part.class) == null) {
            const body = if (part.disk) |disk| body: {
                const solid = try e.make("IfcSweptDiskSolid", .{ try e.filleted(disk), disk.radius, disk.inner, null, null });
                try e.paint(solid, disk.material);
                break :body try e.shape("AdvancedSweptSolid", &.{solid});
            } else if (part.items.len > 0) try e.shape("SweptSolid", part.items) else 0;
            const parent = try e.placementOf(if (part.whole) |whole| e.parts.items[whole].id else part.container);
            part.id = try e.addProduct(part.class, part.key, part.name, part.object_type, parent, part.frame, body, part.tail);
            if (part.whole) |whole| try e.push(&wholes, whole, part.id) else try e.push(&contained, part.container, part.id);
        };
        for (e.instances.items) |*i| {
            const spec = i.type.spec();
            if (spec.class == .IfcFurniture) continue;
            const parent = try e.placementOf(i.container);
            const body = try e.shape("MappedRepresentation", i.mapped());
            i.id = try e.addProduct(@tagName(spec.class), i.key, spec.name, if (spec.userDefined()) spec.name else null, parent, i.frame, body, &.{ .omitted, .omitted });
            try e.push(&contained, i.container, i.id);
        }

        // Openings in slabs, and the loft hatch that fills one of them
        var hatches: usize = 0;
        for (e.openings.items, e.opening_items) |o, item| {
            const host = try e.placementOf(o.host);
            const placement = try e.make("IfcLocalPlacement", .{ host, try e.axes(.{ .at = o.at }) });
            const opening = try e.named("IfcOpeningElement", o.key, o.name, .{ null, placement, try e.shape("SweptSolid", &.{item}), null, .OPENING });
            try e.relate("IfcRelVoidsElement", try e.format("{s}/voids", .{o.key}), .{ o.host, opening });
            const hatch = o.hatch orelse continue;
            const body = try e.shape("SweptSolid", &.{e.hatch_items[hatches]});
            hatches += 1;
            const door = try e.addProduct("IfcDoor", hatch.key, hatch.name, null, placement, .{}, body, &.{ .{ .text = hatch.tag }, .{ .real = 0.9 }, .{ .real = 0.7 }, .omitted, .omitted, .omitted });
            try e.relate("IfcRelFillsElement", try e.format("{s}/fills", .{o.key}), .{ opening, door });
            try e.push(&contained, hatch.container, door);
            try e.push(&e.occurrences, "door/hatch", door);
        }
        for (contained.keys(), contained.values()) |container, all| try e.relate("IfcRelContainedInSpatialStructure", try e.format("contained/{s}", .{e.container_keys.get(container).?}), .{ all.items, container });
        for (wholes.keys(), wholes.values()) |whole, all| try e.relate("IfcRelAggregates", try e.format("{s}/parts", .{e.parts.items[whole].key}), .{ e.parts.items[whole].id, all.items });

        for (e.parts.items) |p| if (is(p.class, "IfcWall")) try e.push(&e.occurrences, "wall/cheek", p.id);
        for (e.parts.items) |p| if (is(p.class, "IfcSlab")) try e.push(&e.occurrences, "slab/dormer-roof", p.id);
        try e.types();

        // Groups: a heated zone and a rainwater system per house
        for (e.houses.items) |house| {
            const heated = try e.named("IfcZone", try e.format("{s}/zone", .{house.key}), "Heated rooms", .{ "Thermal zone", null });
            try e.relate("IfcRelAssignsToGroup", try e.format("{s}/zone/rel", .{house.key}), .{ house.zone, null, heated });
            const rainwater = try e.named("IfcDistributionSystem", try e.format("{s}/rainwater", .{house.key}), "Rainwater", .{ null, null, .RAINWATER });
            try e.relate("IfcRelAssignsToGroup", try e.format("{s}/rainwater/rel", .{house.key}), .{ try e.idsOf(house.pipes), null, rainwater });
            try e.relate("IfcRelServicesBuildings", try e.format("{s}/rainwater/serves", .{house.key}), .{ rainwater, .{house.building} });
        }

        // Uniclass elements and functions
        const uniclass = try e.make("IfcClassification", .{ "NBS", "2024", null, "Uniclass", null, "https://uniclass.thenbs.com", null });
        try e.classify(uniclass, "EF_20_05", "Substructure", try e.partsOf("IfcFooting"));
        try e.classify(uniclass, "EF_25_10", "Walls", try e.everything(&.{"wall/"}));
        try e.classify(uniclass, "EF_25_30", "Doors and windows", try e.everything(&.{ "window/", "door/" }));
        var roofs: List(u64) = .empty;
        try roofs.appendSlice(a, try e.everything(&.{ "slab/roof", "slab/dormer-roof" }));
        for (e.layered.values()) |all| try roofs.appendSlice(a, all.items);
        try e.classify(uniclass, "EF_30_10", "Roofs", roofs.items);
        try e.classify(uniclass, "EF_30_20", "Floors", try e.everything(&.{ "slab/first", "slab/ground", "slab/loft", "slab/garage" }));
        try e.classify(uniclass, "EF_35_10", "Stairs", try e.partsOf("IfcStair"));

        for (e.quantities.items) |q| {
            const items = try a.alloc(u64, q.values.len);
            for (items, q.values) |*item, value| item.* = try e.make(switch (value[0]) {
                .length => "IfcQuantityLength",
                .area => "IfcQuantityArea",
                .volume => "IfcQuantityVolume",
            }, .{ value[1], null, null, r6(value[2]), null });
            const set = try e.named("IfcElementQuantity", try e.format("{s}/qto", .{q.key}), q.name, .{ null, items });
            try e.relate("IfcRelDefinesByProperties", try e.format("{s}/qto/rel", .{q.key}), .{ .{e.idOf(q.product)}, set });
        }
        try e.publish();
    }

    /// Attributes of what the commands and the bulk calls made.
    fn changes(e: *Estate) !void {
        for (e.parts.items) |p| {
            if (is(p.class, "IfcSpace")) {
                try e.tx.set(p.id, 7, "Loft room");
                try e.tx.set(p.id, 10, 0.0); // ElevationWithFlooring
            }
            if (is(p.class, "IfcSlab")) try e.tx.set(p.id, 8, .ROOF);
        }
        for (e.instances.items) |i| {
            const spec = i.type.spec();
            if (spec.class == .IfcFurniture and spec.userDefined()) try e.tx.set(i.id, 4, spec.name);
        }
        for (e.tags.items) |tag| try e.tx.set(tag[0], 7, tag[1]);
        // Mullions and sills join the items that the commands for windows and doors made.
        for (e.dressings.items) |d| {
            const body = (try e.read((try e.read(d.product, &.{6})).ref_id, &.{ 2, 0 })).ref_id;
            const old = (try e.read(body, &.{3})).child_count;
            const items = try e.arena.alloc(u64, old + d.items.len);
            for (items[0..old], 0..) |*item, k| item.* = (try e.read(body, &.{ 3, @intCast(k) })).ref_id;
            @memcpy(items[old..], d.items);
            try e.tx.set(body, 3, items);
        }

        if (e.params.location) |position| {
            const lat = position.latitude;
            const lon = position.longitude;
            try e.tx.set(e.ids.site, 9, .{ lat[0], lat[1], lat[2] });
            try e.tx.set(e.ids.site, 10, .{ lon[0], lon[1], lon[2] });
            try e.tx.set(e.ids.site, 11, position.elevation);
        }
    }
    /// A number or an id at a place in an entity.
    fn read(e: *Estate, id: u64, path: []const u32) !c.SlopIfcValue {
        var value = std.mem.zeroes(c.SlopIfcValue);
        (try e.model.call("value", .{ id, path.ptr, path.len, &value })).release();
        return value;
    }

    fn is(class: Text, name: Text) bool {
        return std.mem.eql(u8, class, name);
    }
    fn partsOf(e: *Estate, class: Text) ![]const u64 {
        var ids: List(u64) = .empty;
        for (e.parts.items) |p| if (is(p.class, class)) try ids.append(e.arena, p.id);
        return ids.items;
    }
    fn everything(e: *Estate, prefixes: []const Text) ![]const u64 {
        var ids: List(u64) = .empty;
        for (prefixes) |prefix| for (e.occurrences.keys(), e.occurrences.values()) |key, all| {
            if (std.mem.startsWith(u8, key, prefix)) try ids.appendSlice(e.arena, all.items);
        };
        return ids.items;
    }
    fn classify(e: *Estate, system: u64, code: Text, name: Text, ids: []const u64) !void {
        const reference = try e.make("IfcClassificationReference", .{ null, code, name, system, null, null });
        try e.relate("IfcRelAssociatesClassification", try e.format("uniclass/{s}", .{code}), .{ ids, reference });
    }

    // ---------------------------------------------------------------- types, with their layer sets, constituents or representation maps

    fn typeObject(e: *Estate, class: Text, key: Text, name: Text, given: struct { sets: ?[]const u64 = null, maps: ?[]const u64 = null, element_type: ?Text = null }, tail: anytype, ids: []const u64) !u64 {
        const id = try e.named(class, try e.format("type/{s}", .{key}), name, .{ null, given.sets, given.maps, null, given.element_type } ++ tail);
        try e.relate("IfcRelDefinesByType", try e.format("type/{s}/rel", .{key}), .{ ids, id });
        return id;
    }
    fn assign(e: *Estate, comptime key: Text, name: Text, definition: u64, ids: []const u64) !void {
        try e.relate("IfcRelAssociatesMaterial", try e.format("material/" ++ key, .{name}), .{ ids, definition });
    }
    fn projectLayers(e: *Estate, stack_spec: Stack) !u64 {
        const entry = try e.layer_sets.getOrPut(e.arena, stack_spec.name);
        if (entry.found_existing) return entry.value_ptr.*;
        const ids = try e.arena.alloc(u64, stack_spec.items.len);
        for (ids, stack_spec.items) |*id, layer| {
            const m = try e.catalog.materialOf(layer.material);
            id.* = try e.make("IfcMaterialLayer", .{ m, layer.thickness, Value{ .logical = .no }, layer.material.name, null, null, null });
        }
        entry.value_ptr.* = try e.make("IfcMaterialLayerSet", .{ ids, stack_spec.name, null });
        return entry.value_ptr.*;
    }
    fn layerSet(e: *Estate, name: Text, layers: []const Layer) !u64 {
        const ids = try e.arena.alloc(u64, layers.len);
        for (ids, layers) |*id, layer| {
            const label_name = if (e.binding(layer[0])) |m| m.name else layer[0].look().name;
            id.* = try e.make("IfcMaterialLayer", .{ try e.materialOf(layer[0]), layer[1], Value{ .logical = .no }, label_name, null, null, null });
        }
        return e.make("IfcMaterialLayerSet", .{ ids, name, null });
    }
    fn constituents(e: *Estate, name: Text, entries: []const struct { Text, Material }) !u64 {
        const ids = try e.arena.alloc(u64, entries.len);
        for (ids, entries) |*id, entry| id.* = try e.make("IfcMaterialConstituent", .{ entry[0], null, try e.materialOf(entry[1]), null, null });
        return e.make("IfcMaterialConstituentSet", .{ name, null, ids });
    }
    fn typeProperties(e: *Estate, key: Text, name: Text, values: []const Property) !u64 {
        const ids = try e.arena.alloc(u64, values.len);
        for (ids, values) |*id, p| id.* = try e.make("IfcPropertySingleValue", .{ p.name, null, typed(p.type, p.value), null });
        return e.named("IfcPropertySet", try e.format("type/{s}/pset", .{key}), name, .{ids});
    }
    fn occurrencesOf(e: *Estate, comptime pattern: Text, args: anytype) !?[]const u64 {
        return if (e.occurrences.get(try e.format(pattern, args))) |all| all.items else null;
    }

    fn types(e: *Estate) !void {
        for (std.enums.values(WallKind)) |kind| {
            const key = @tagName(kind);
            const ids = try e.occurrencesOf("wall/{s}", .{key}) orelse continue;
            const spec = kind.spec();
            const construction = e.stack(kind.role());
            const set = if (construction) |c_spec| try e.projectLayers(c_spec) else try e.layerSet(spec.name, spec.layers);
            // Walls are drawn with the outside on the right, so the layers run from the outside to the inside.
            if (kind != .cheek) try e.assign("wall/{s}", key, try e.make("IfcMaterialLayerSetUsage", .{ set, .AXIS2, .POSITIVE, r6(-thicknessOf(spec.layers) / 2), null }), ids);
            const predefined = switch (kind) {
                .stud => "PARTITIONING",
                .cheek => "POLYGONAL",
                else => "SOLIDWALL",
            };
            try e.assign("walltype/{s}", key, set, &.{try e.typeObject("IfcWallType", try e.format("wall/{s}", .{key}), if (construction) |item| item.name else spec.name, .{}, .{word(predefined)}, ids)});
        }
        for (std.enums.values(SlabKind)) |kind| {
            const key = @tagName(kind);
            const ids = try e.occurrencesOf("slab/{s}", .{key}) orelse continue;
            const others: []const u64 = if (e.layered.get(try e.format("slab/{s}", .{key}))) |all| all.items else &.{};
            const spec = kind.spec();
            const construction = e.stack(kind.role());
            const set = if (construction) |c_spec| try e.projectLayers(c_spec) else try e.layerSet(spec.name, spec.layers);
            // Only slabs from create_slab have the bottom face on their own z = 0.
            if (others.len != 0 and e.stack("garage_roof") != null) {
                try e.assign("slab/{s}", key, set, ids);
                try e.assign("slab/{s}", "garage-roof", try e.projectLayers(e.stack("garage_roof").?), others);
            } else if (spec.kind == .ROOF)
                try e.assign("slab/{s}", key, set, try std.mem.concat(e.arena, u64, &.{ ids, others }))
            else
                try e.assign("slab/{s}", key, try e.make("IfcMaterialLayerSetUsage", .{ set, .AXIS3, .POSITIVE, 0.0, null }), ids);
            try e.assign("slabtype/{s}", key, set, &.{try e.typeObject("IfcSlabType", try e.format("slab/{s}", .{key}), if (construction) |item| item.name else spec.name, .{}, .{spec.kind}, ids)});
        }
        for (std.enums.values(WindowKind)) |kind| if (try e.occurrencesOf("window/{s}", .{@tagName(kind)})) |ids| try e.windowType(kind, ids);
        for (std.enums.values(DoorKind)) |kind| {
            if (kind.spec().swing != .SINGLE_SWING) {
                if (try e.occurrencesOf("door/{s}", .{@tagName(kind)})) |ids| try e.doorType(kind, null, ids);
            } else for ([_]Hand{ .LEFT, .RIGHT }) |hand| {
                if (try e.occurrencesOf("door/{s}/{s}", .{ @tagName(kind), @tagName(hand) })) |ids| try e.doorType(kind, hand, ids);
            }
        }
        const hatch = try e.typeObject("IfcDoorType", "door/hatch", "Loft hatch 700 x 900", .{}, .{ .TRAPDOOR, .NOTDEFINED, false, null }, (try e.occurrencesOf("door/hatch", .{})).?);
        try e.assign("{s}", "door/hatch", try e.materialOf(.painted_timber), &.{hatch});
        for (std.enums.values(Fitting)) |kind| try e.fittingType(kind);

        inline for (.{ .{ "gutter", "Half-round gutter 112", .GUTTER, 0.112, 0.12, "GUTTER" }, .{ "downpipe", "Downpipe 68", .RIGIDSEGMENT, 0.062, 0.068, "DOWNPIPE" } }) |row| {
            const kind, const name, const predefined, const inside, const outside, const reference = row;
            const ids = try e.idsOf(@field(e, kind ++ "s").items);
            const set = try e.typeProperties(kind, "Pset_PipeSegmentTypeCommon", &.{ identifier("Reference", reference), size("NominalDiameter", outside), size("InnerDiameter", inside), size("OuterDiameter", outside) });
            const plastic = try e.materialOf(.black_plastic);
            try e.assign("pipe/{s}", kind, plastic, &.{try e.typeObject("IfcPipeSegmentType", "pipe/" ++ kind, name, .{ .sets = &.{set} }, .{predefined}, ids)});
        }
        for (e.by_material.keys(), e.by_material.values()) |material, parts| try e.assign("plain/{s}", material.look().name, try e.materialOf(material), try e.idsOf(parts.items));
    }

    fn windowType(e: *Estate, kind: WindowKind, ids: []const u64) !void {
        const key = @tagName(kind);
        const spec = kind.spec();
        const n = spec.lights;
        const pitch = (spec.w - frame_width) / float(n);
        const mullion: ?f64 = if (n > 1) 0.06 else null;
        const first: ?f64 = if (n > 1) r6((frame_width / 2 + pitch) / spec.w) else null;
        const second: ?f64 = if (n > 2) r6((frame_width / 2 + 2 * pitch) / spec.w) else null;
        const sets = try e.arena.alloc(u64, 1 + n);
        sets[0] = try e.named("IfcWindowLiningProperties", try e.format("window/{s}/lining", .{key}), "Lining", .{ frame_depth, frame_width, null, mullion, null, null, first, second, null, null, null, null });
        for (sets[1..], 0..) |*set, i| {
            const operation = if (n == 3 and i == 1) "FIXEDCASEMENT" else if (i == 0) "SIDEHUNGLEFTHAND" else "SIDEHUNGRIGHTHAND";
            const position = if (n == 1) "MIDDLE" else if (i == 0) "LEFT" else if (i == n - 1) "RIGHT" else "MIDDLE";
            set.* = try e.named("IfcWindowPanelProperties", try e.format("window/{s}/panel{d}", .{ key, i }), try e.format("Panel {d}", .{i + 1}), .{ word(operation), word(position), frame_depth, frame_width, null });
        }
        const partitioning = [_]Text{ "SINGLE_PANEL", "DOUBLE_PANEL_VERTICAL", "TRIPLE_PANEL_VERTICAL" };
        const id = try e.typeObject("IfcWindowType", try e.format("window/{s}", .{key}), try e.format("Casement window {d} x {d}", .{ spec.w * 1000, spec.h * 1000 }), .{ .sets = sets }, .{ .WINDOW, word(partitioning[n - 1]), false, null }, ids);
        try e.assign("window/{s}", key, try e.constituents(try e.format("Window {s}", .{key}), &.{ .{ "Lining", .white_plastic }, .{ "Framing", .white_plastic }, .{ "Glazing", .glass } }), &.{id});
    }

    fn doorType(e: *Estate, kind: DoorKind, hand: ?Hand, ids: []const u64) !void {
        const spec = kind.spec();
        const key = try e.format("door/{s}{s}", .{ @tagName(kind), if (hand) |x| @tagName(x) else "" });
        const lining = try e.named("IfcDoorLiningProperties", try e.format("{s}/lining", .{key}), "Lining", .{ spec.fd, spec.fw, null, null, null, null, null, null, null, null, null, null, null });
        const operation = switch (kind) {
            .patio => "SLIDING",
            .garage => "ROLLINGUP",
            else => "SWINGING",
        };
        const positions: []const Text = if (spec.pair()) &.{ "LEFT", "RIGHT" } else &.{if (hand) |x| @tagName(x) else "MIDDLE"};
        var sets: List(u64) = .empty;
        try sets.append(e.arena, lining);
        for (positions, 0..) |position, i| try sets.append(e.arena, try e.named("IfcDoorPanelProperties", try e.format("{s}/panel{d}", .{ key, i }), try e.format("Panel {d}", .{i + 1}), .{
            spec.fd / 2,
            word(operation),
            @as(f64, if (spec.pair()) 0.5 else 1),
            word(position),
            null,
        }));
        const name = if (hand) |x| try e.format("{s}, {s} hung", .{ spec.name, if (x == .LEFT) "left" else "right" }) else spec.name;
        const swing = if (hand) |x| try e.format("SINGLE_SWING_{s}", .{@tagName(x)}) else @tagName(spec.swing);
        const id = try e.typeObject("IfcDoorType", key, name, .{ .sets = sets.items }, .{ .DOOR, word(swing), false, null }, ids);
        try e.assign("{s}", key, try e.constituents(spec.name, &.{ .{ "Lining", spec.frame }, .{ "Framing", spec.panel } }), &.{id});
    }

    fn fittingType(e: *Estate, kind: Fitting) !void {
        var ids: List(u64) = .empty;
        for (e.instances.items) |i| if (i.type == kind) try ids.append(e.arena, i.id);
        if (ids.items.len == 0) return;
        const spec = kind.spec();
        const key = @tagName(kind);
        const sets: ?[]const u64 = if (spec.sizes) |s| &.{if (spec.class == .IfcFurniture)
            try e.typeProperties(key, "Pset_FurnitureTypeCommon", &.{ identifier("Reference", s[0]), size("NominalLength", s[1]), size("NominalDepth", s[2]), size("NominalHeight", s[3]), flag("IsBuiltIn", spec.built_in) })
        else
            try e.typeProperties(key, "Pset_SanitaryTerminalTypeCommon", &.{ identifier("Reference", s[0]), size("NominalLength", s[1]), size("NominalWidth", s[2]), size("NominalDepth", s[3]) })} else null;
        const maps = e.maps.get(kind);
        const class = try e.format("{s}Type", .{@tagName(spec.class)});
        const id = if (spec.class == .IfcFurniture)
            try e.typeObject(class, key, spec.name, .{ .sets = sets, .maps = maps[0..1], .element_type = if (spec.userDefined()) spec.name else null }, .{ .NOTDEFINED, word(spec.kind) }, ids.items)
        else
            try e.typeObject(class, key, spec.name, .{ .sets = sets, .maps = maps[0..if (spec.crown == null) 1 else 2], .element_type = if (spec.userDefined()) spec.name else null }, .{word(spec.kind)}, ids.items);
        try e.assign("mapped/{s}", key, try e.materialOf(spec.material), &.{id});
    }
};

// ---------------------------------------------------------------- one house

const Wall = struct {
    id: u64,
    kind: WallKind,
    a: XY,
    u: XY,
    openings: f64 = 0,
    key: Text,
    top: Top,

    const Top = enum { plain, gable, eaves, shed_end, shed_low };
};
const Ring = [4]*Wall;

/// The house stands across the plot, x to the right when you look at it from the road, y away from the road.
const House = struct {
    e: *Estate,

    params: *const Design,
    key: Text = "h0",
    brick: Material,
    tile: Material,
    building: u64,
    ground: u64,
    foundation: u64 = 0,
    first: u64 = 0,
    loft: u64 = 0,
    // Plan: the depth, and x of the right side of the house, of the garage, and of the walls of the hall
    deep: f64,
    w: f64,
    whole: f64,
    x1: f64,
    // Roof: slope, underside of the ridge and of the gutter above the ground floor
    tan: f64,
    cos: f64,
    ridge: f64,
    eave: f64,

    shed_tan: f64,
    shed_pitch: f64,
    plate: f64,
    walls: List(*Wall) = .empty,
    zone: List(u64) = .empty,
    pipes: List(usize) = .empty,

    const half_ext = wall_ext / 2;

    fn build(e: *Estate) !void {
        const d = e.params;
        const pitch = d.pitch * pi / 180;
        const tan = @tan(pitch);
        const shed_pitch = d.garage_pitch * pi / 180;
        const plate = r6(d.loft - 0.1);
        var s: House = .{
            .e = e,
            .params = d,
            .brick = switch (std.meta.stringToEnum(enum { red, buff, grey }, d.brick) orelse return error.UnknownBrick) {
                .red => .brick_red,
                .buff => .brick_buff,
                .grey => .brick_grey,
            },
            .tile = switch (std.meta.stringToEnum(enum { slate, clay }, d.tile) orelse return error.UnknownTile) {
                .slate => .slate,
                .clay => .clay,
            },
            .building = e.ids.building,
            .ground = e.ids.storey,
            .deep = d.depth,
            .w = d.width,
            .whole = r6(d.width + d.garage_width),
            .x1 = d.hall,
            .tan = tan,
            .cos = @cos(pitch),
            .plate = plate,
            .shed_pitch = shed_pitch,
            .shed_tan = @tan(shed_pitch),
            .ridge = plate + d.depth / 2 * tan,
            .eave = r6(plate - roofing.eaves * tan),
        };
        s.foundation = try s.storey("Foundations", s.params.foundation, "Foundations");
        s.first = try s.storey("First floor", s.params.first, "First floor");
        s.loft = try s.storey("Loft", s.params.loft, "Loft");
        try e.container_keys.put(e.arena, s.ground, try s.k("ground"));

        const outside = try s.groundFloor();
        const shed = try s.garageWalls(outside);
        const upper = try s.firstFloor();
        try s.roofs(upper, shed);
        try s.slabs();
        for (s.walls.items) |wall| try s.wallData(wall);
        try s.rooms();
        try s.footings();
        try s.chimneyStack();
        try s.stair();
        try s.rainwater();
        try s.furniture();
        try s.plotSurfaces();
        try e.houses.append(e.arena, .{ .key = s.key, .building = s.building, .zone = s.zone.items, .pipes = s.pipes.items });
    }

    // ------------------------------ helpers

    fn k(s: *const House, name: Text) !Text {
        return s.e.format("{s}/{s}", .{ s.key, name });
    }
    fn storey(s: *House, name: Text, elevation: f64, key: Text) !u64 {
        const id = (try s.e.model.run("create_storey", .{ .building_id = s.building, .name = name, .elevation = elevation, .random_bytes = try s.e.seeds64(try s.k(key), 2) })).id("id");
        try s.e.container_keys.put(s.e.arena, id, try s.k(key));
        return id;
    }

    fn flat(s: *const House, ring: []const XY) ![]const XY {
        const all = try s.e.arena.alloc(XY, ring.len);
        for (all, ring) |*to, p| to.* = .{ r6(p[0]), r6(p[1]) };
        return all;
    }
    /// Upper face of the front slope, above the ground floor.
    fn top(s: *const House, y: f64) f64 {
        return s.plate + roofing.thickness / s.cos + y * s.tan;
    }
    /// A rectangle against the left wall, with the chimney taken out.
    fn aroundChimney(s: *const House, x: f64, y0: f64, y1: f64) ![]const XY {
        const cx = wall_ext + s.params.chimney[1];
        const cy = s.params.chimney[0] + s.params.chimney[2];
        return s.e.arena.dupe(XY, &.{ .{ wall_ext, y0 }, .{ x, y0 }, .{ x, y1 }, .{ wall_ext, y1 }, .{ wall_ext, cy }, .{ cx, cy }, .{ cx, s.params.chimney[0] }, .{ wall_ext, s.params.chimney[0] } });
    }

    // ------------------------------ walls. a and b are ends of the centre line; the outside is on the right from a to b.

    fn addWall(s: *House, storey_id: u64, id: Text, name: Text, kind: WallKind, a: XY, b: XY, base_z: f64, height: f64, shape: Wall.Top) !*Wall {
        const from: XY, const to: XY = .{ p6(a), p6(b) };
        const layers = kind.spec().layers;
        const key = try s.k(id);
        const made = try s.e.model.run("create_straight_wall", .{
            .storey_id = storey_id,
            .start = from,
            .end = to,
            .base_z = base_z,
            .thickness = thicknessOf(layers),
            .height = height,
            .name = name,
            .body_rgba = s.e.rgba(layers[0][0], s.e.face(kind.role(), false)),
            .random_bytes = try s.e.seeds64(key, 2),
        });
        const length = distance(from, to);
        const wall = try s.e.arena.create(Wall);
        wall.* = .{ .id = made.id("wall_id"), .kind = kind, .a = from, .u = .{ (to[0] - from[0]) / length, (to[1] - from[1]) / length }, .key = key, .top = shape };
        try s.walls.append(s.e.arena, wall);
        return wall;
    }
    fn partition(s: *House, storey_id: u64, id: Text, name: Text, a: XY, b: XY) !*Wall {
        return s.addWall(storey_id, id, name, .stud, a, b, 0, (s.params.first - floor_depth), .plain);
    }
    fn wallProperties(s: *House, product: Product, kind: WallKind) !void {
        const spec = kind.spec();
        const boarded = kind == .dormer or kind == .cheek;
        try s.e.properties(@tagName(kind), "Pset_WallCommon", product, &.{
            identifier("Reference", try std.ascii.allocUpperString(s.e.arena, @tagName(kind))),
            flag("IsExternal", spec.external),
            flag("LoadBearing", spec.bearing),
            flag("ExtendToStructure", !boarded),
            label("FireRating", spec.fire),
            label("AcousticRating", if (spec.external) "Rw 50 dB" else "Rw 40 dB"),
            flag("Combustible", kind == .stud or boarded),
            uValue(spec.u),
        });
    }

    fn join(s: *House, pairs: []const [2]*Wall) !void {
        for (pairs) |pair| {
            const key = try s.e.format("join/{s}/{s}", .{ pair[0].key, pair[1].key });
            _ = try s.e.model.run("join_walls", .{ .wall_a_id = pair[0].id, .wall_b_id = pair[1].id, .random_bytes = try s.e.seeds64(key, 1) });
        }
    }
    fn mitre(s: *House, ring: Ring) !void {
        for (ring, 0..) |wall, i| try s.join(&.{.{ wall, ring[(i + 1) % 4] }});
    }
    fn clip(s: *House, walls: []const *Wall, roof: u64) !void {
        for (walls) |wall| _ = try s.e.model.run("clip_wall_to_roof", .{ .wall_id = wall.id, .roof_id = roof });
    }
    /// Four mitred walls around the main house: front, right, back, left (before mirroring).
    fn shell(s: *House, storey_id: u64, id: Text, kind: WallKind, eaves: f64, gable: f64, pitched: bool) !Ring {
        const m = half_ext;
        const corners = [_]XY{ .{ m, m }, .{ r6(s.w - m), m }, .{ r6(s.w - m), r6(s.deep - m) }, .{ m, r6(s.deep - m) } };
        var ring: Ring = undefined;
        for (&ring, [_]Text{ "Front", "Right", "Back", "Left" }, [_]Text{ "front", "right", "back", "left" }, 0..) |*wall, name, lower, i| {
            const ends = i % 2 == 1;
            wall.* = try s.addWall(storey_id, try s.e.format("{s}-{s}", .{ id, lower }), try s.e.format("{s} wall", .{name}), kind, corners[i], corners[(i + 1) % 4], 0, if (ends) gable else eaves, if (!pitched) .plain else if (ends) .gable else .eaves);
        }
        return ring;
    }
    /// `along` is the centre of the opening, as x or y of the house.
    fn offsetOn(_: *const House, wall: *const Wall, along: f64, width: f64) f64 {
        const p: XY = if (@abs(wall.u[0]) > 0.5) .{ r6(along), wall.a[1] } else .{ wall.a[0], along };
        return r6((p[0] - wall.a[0]) * wall.u[0] + (p[1] - wall.a[1]) * wall.u[1] - width / 2);
    }

    fn window(s: *House, wall: *Wall, along: f64, kind: WindowKind, sill_height: f64, tag: Text) !void {
        const e = s.e;
        const spec = kind.spec();

        const key = try e.format("{s}/window{d}", .{ s.key, try std.fmt.parseInt(usize, tag[1..], 10) });
        const id = (try e.model.run("place_hosted_window", .{
            .wall_id = wall.id,
            .offset_along_wall = s.offsetOn(wall, along, spec.w),
            .sill_height = sill_height,
            .width = spec.w,
            .height = spec.h,
            .frame_width = frame_width,
            .frame_depth = frame_depth,
            .name = try e.format("Window {s}", .{tag}),
            .frame_rgba = e.rgba(.white_plastic, null),
            .glass_rgba = e.rgba(.glass, null),
            .random_bytes = try e.seeds64(key, 5),
        })).id("window_id");
        const lights = float(spec.lights);
        const pitch = (spec.w - frame_width) / lights;
        const reach = (if (wall.kind == .dormer) wall_dormer else wall_ext) / 2 + 0.04;
        const solids = try e.arena.alloc(Solid, spec.lights);
        for (solids[0 .. spec.lights - 1], 1..) |*mullion, i| mullion.* = box(.white_plastic, -spec.w / 2 + frame_width / 2 + pitch * float(i) - 0.03, -frame_depth / 2, frame_width, 0.06, frame_depth, spec.h - 2 * frame_width);
        solids[spec.lights - 1] = box(.concrete, -spec.w / 2, -reach, 0, spec.w, reach - frame_depth / 2, 0.05);
        try e.dressings.append(e.arena, .{ .product = id, .solids = solids });
        wall.openings += spec.w * spec.h;
        try e.tags.append(e.arena, .{ id, tag });
        try e.push(&e.occurrences, try e.format("window/{s}", .{@tagName(kind)}), id);
        const glass = (spec.w - 0.06 * (lights + 1)) * (spec.h - 0.12) / (spec.w * spec.h);
        try e.properties(@tagName(kind), "Pset_WindowCommon", .{ .id = id }, &.{
            identifier("Reference", @tagName(kind)),
            label("AcousticRating", "Rw 32 dB"),
            label("SecurityRating", "RC2"),
            flag("IsExternal", true),
            uValue(spec.u),
            measure("GlazingAreaFraction", "IFCPOSITIVERATIOMEASURE", @floor(glass * 1000 + 0.5) / 1000),
            flag("HasSillExternal", true),
            flag("HasSillInternal", false),
            flag("HasDrive", false),
            flag("SmokeStop", false),
            flag("FireExit", false),
        });
        try e.quantity(key, "Qto_WindowBaseQuantities", .{ .id = id }, &.{ .{ .length, "Width", spec.w }, .{ .length, "Height", spec.h }, .{ .length, "Perimeter", 2 * (spec.w + spec.h) }, .{ .area, "Area", spec.w * spec.h } });
    }

    fn door(s: *House, wall: *Wall, along: f64, kind: DoorKind, hand: Hand, tag: Text) !void {
        const e = s.e;
        const spec = kind.spec();

        const key = try e.format("{s}/door{d}", .{ s.key, try std.fmt.parseInt(usize, tag[1..], 10) });
        const id = (try e.model.run("place_hosted_door", .{
            .wall_id = wall.id,
            .offset_along_wall = s.offsetOn(wall, along, spec.w),
            .width = spec.w,
            .height = spec.h,
            .frame_width = spec.fw,
            .frame_depth = spec.fd,
            .name = try e.format("Door {s}", .{tag}),
            .frame_rgba = e.rgba(spec.frame, null),
            .panel_rgba = e.rgba(spec.panel, null),
            .random_bytes = try e.seeds64(key, 5),
        })).id("window_id"); // the result has the fields of a window
        // The command makes one leaf; a glazed pair needs its meeting stiles.
        if (spec.pair()) try e.dressings.append(e.arena, .{ .product = id, .solids = try e.list(&.{box(spec.frame, -0.05, -spec.fd / 2, 0, 0.1, spec.fd, spec.h - spec.fw)}) });
        wall.openings += spec.w * spec.h;
        try e.tags.append(e.arena, .{ id, tag });
        const name = @tagName(kind);
        const swing = if (spec.swing == .SINGLE_SWING) if (hand == .LEFT) "/LEFT" else "/RIGHT" else "";
        try e.push(&e.occurrences, try e.format("door/{s}{s}", .{ name, swing }), id);
        try e.properties(name, "Pset_DoorCommon", .{ .id = id }, &.{
            identifier("Reference", try std.ascii.allocUpperString(e.arena, name)),
            flag("IsExternal", spec.external),
            if (spec.fire) |fire| label("FireRating", fire) else null,
            uValue(spec.u),
            label("AcousticRating", if (spec.external) "Rw 32 dB" else "Rw 25 dB"),
            if (spec.external) label("SecurityRating", "RC2") else null,
            if (spec.glazing) |glazing| measure("GlazingAreaFraction", "IFCPOSITIVERATIOMEASURE", glazing) else null,
            flag("HandicapAccessible", spec.w >= 0.9),
            flag("FireExit", kind == .front),
            flag("HasDrive", false),
            flag("SelfClosing", kind == .fire),
            flag("SmokeStop", false),
        });
        try e.quantity(key, "Qto_DoorBaseQuantities", .{ .id = id }, &.{ .{ .length, "Width", spec.w }, .{ .length, "Height", spec.h }, .{ .length, "Perimeter", 2 * (spec.w + spec.h) }, .{ .area, "Area", spec.w * spec.h } });
    }

    // ------------------------------ the floors

    /// Foundations and ground floor
    fn applyFloor(s: *House, storey_id: u64, ring: Ring, floor: spec_api.Floor) !void {
        const a = s.e.arena;
        var walls: std.StringHashMapUnmanaged(*Wall) = .empty;
        for ([_]Text{ "front", "right", "back", "left" }, ring) |key, wall| try walls.put(a, key, wall);
        for (floor.partitions) |p| {
            if (walls.contains(p.mark)) return error.DuplicateWall;
            try walls.put(a, p.mark, try s.partition(storey_id, p.mark, p.title, p.start, p.finish));
        }
        for (floor.openings) |row| {
            const wall = walls.get(row.host) orelse return error.UnknownWall;
            if (row.mark.len < 2) return error.BadOpeningMark;
            if (std.mem.eql(u8, row.hand, "fixed")) {
                const kind = std.meta.stringToEnum(WindowKind, row.kind) orelse return error.UnknownWindow;
                try s.window(wall, row.centre, kind, row.sill, row.mark);
            } else {
                const kind = std.meta.stringToEnum(DoorKind, row.kind) orelse return error.UnknownDoor;
                const hand: Hand = if (std.mem.eql(u8, row.hand, "left")) .LEFT else if (std.mem.eql(u8, row.hand, "right")) .RIGHT else return error.BadHand;
                try s.door(wall, row.centre, kind, hand, row.mark);
            }
        }
        try s.mitre(ring);
        for (floor.joins) |pair| try s.join(&.{.{ walls.get(pair[0]) orelse return error.UnknownWall, walls.get(pair[1]) orelse return error.UnknownWall }});
    }
    fn groundFloor(s: *House) !Ring {
        const ground = s.ground;
        try s.mitre(try s.shell(s.foundation, "fw", .foundation, -s.params.foundation, -s.params.foundation, false));
        const outside = try s.shell(ground, "gw", switch (s.brick) {
            .brick_red => .@"cavity-red",
            .brick_buff => .@"cavity-buff",
            .brick_grey => .@"cavity-grey",
            else => unreachable,
        }, s.params.first, s.params.first, false);

        try s.applyFloor(ground, outside, s.params.lower);
        return outside;
    }
    /// Garage: three walls that butt against the house
    fn garageWalls(s: *House, outside: Ring) ![3]*Wall {
        const base = try s.three(s.foundation, "gf", .@"garage-foundation", 0, s.params.garage_floor - s.params.foundation, s.params.garage_floor - s.params.foundation, false);
        const shed = try s.three(s.ground, "ga", switch (s.brick) {
            .brick_red => .@"garage-red",
            .brick_buff => .@"garage-buff",
            .brick_grey => .@"garage-grey",
            else => unreachable,
        }, s.params.garage_floor, @max(3.5, garage.eave - s.params.garage_floor + s.params.garage_width * s.shed_tan + 0.01), @max(2.7, garage.eave - s.params.garage_floor + wall_garage * s.shed_tan + 0.01), true);
        try s.door(shed[0], s.w + (s.params.garage_width - wall_garage) / 2, .garage, .LEFT, "D10");
        for ([_][3]*Wall{ base, shed }, [_]*Wall{ s.walls.items[1], outside[1] }) |ring, host|
            try s.join(&.{ .{ ring[0], ring[1] }, .{ ring[1], ring[2] }, .{ ring[0], host }, .{ ring[2], host } });
        return shed;
    }
    fn three(s: *House, storey_id: u64, id: Text, kind: WallKind, base_z: f64, high: f64, low: f64, pitched: bool) ![3]*Wall {
        const g = wall_garage / 2;
        const inner = r6(s.w - half_ext);
        const outer = r6(s.whole - g);
        const ends = [_]XY{ .{ inner, r6(s.params.garage_start + g) }, .{ outer, r6(s.params.garage_start + g) }, .{ outer, r6(s.params.garage_end - g) }, .{ inner, r6(s.params.garage_end - g) } };
        var ring: [3]*Wall = undefined;
        for (&ring, [_]Text{ "front", "side", "back" }, 0..) |*wall, name, i|
            wall.* = try s.addWall(storey_id, try s.e.format("{s}-{s}", .{ id, name }), try s.e.format("Garage {s} wall", .{name}), kind, ends[i], ends[i + 1], base_z, if (i == 1) low else high, if (!pitched) .plain else if (i == 1) .shed_low else .shed_end);
        return ring;
    }

    fn firstFloor(s: *House) !Ring {
        const first = s.first;
        const outside = try s.shell(first, "uw", switch (s.brick) {
            .brick_red => .@"cavity-red",
            .brick_buff => .@"cavity-buff",
            .brick_grey => .@"cavity-grey",
            else => unreachable,
        }, s.params.first + 0.5, r6(s.ridge - s.params.first + 0.2), true);

        try s.applyFloor(first, outside, s.params.upper);
        return outside;
    }

    // ------------------------------ roofs. Walls are clipped before the roof gets its openings: a voided roof is no longer recognised.

    fn roofs(s: *House, outside: Ring, shed: ?[3]*Wall) !void {
        const e = s.e;
        const verge = roofing.verge;
        const thickness = roofing.thickness;
        const span = r6(s.deep + 2 * roofing.eaves);
        const start: XY = .{ r6(-verge), r6(s.deep / 2) };
        const made = try e.model.run("create_gable_roof", .{
            .storey_id = s.loft,
            .name = "Main roof",
            .ridge_start = start,
            .ridge_end = .{ r6(start[0] + s.w + 2 * verge), r6(s.deep / 2) },
            .span = span,
            .eave_z = r6(s.eave - s.params.loft),
            .thickness = thickness,
            .pitch_radians = s.params.pitch * pi / 180,
            .body_rgba = e.rgba(s.tile, e.face("roof", true)),
            .random_bytes = try e.seeds64(try s.k("roof"), 5),
        });
        const roof = made.id("wall_id"); // the result has the fields of a window: the others are its two slabs
        const slopes = [2]u64{ made.id("opening_id"), made.id("window_id") };
        try s.clip(&outside, roof);
        try e.properties("main", "Pset_RoofCommon", .{ .id = roof }, &.{ identifier("Reference", "RF01"), flag("IsExternal", true), uValue(0.15), label("FireRating", "REI 30") });
        const kind = if (s.tile == .slate) "slab/roof-slate" else "slab/roof-clay";
        if (shed) |walls| try s.garageRoof(&walls, kind);

        const cx = wall_ext;
        const cy = s.params.chimney[0];
        var cut: f64 = 0;
        cut = try s.throughRoof("chimney-opening", "Chimney opening", slopes[0], start[0], span, &rectangle(cx, cy, cx + s.params.chimney[1], cy + s.params.chimney[2]));
        if (s.params.dormer) cut += try s.dormer(slopes[0], start[0], span);

        const slope = (s.w + 2 * verge) * span / 2 / s.cos;
        for (slopes, 0..) |id, i| {
            try e.push(&e.occurrences, kind, id);
            try e.properties("roof", "Pset_SlabCommon", .{ .id = id }, &.{ identifier("Reference", "RF01"), flag("IsExternal", true), flag("LoadBearing", true), uValue(0.15), label("FireRating", "REI 30") });
            const net = if (i == 0) slope - cut / s.cos else slope;
            try e.quantity(try e.format("{s}/roof/slab{d}", .{ s.key, i }), "Qto_SlabBaseQuantities", .{ .id = id }, &.{ .{ .length, "Width", thickness }, .{ .area, "GrossArea", slope }, .{ .area, "NetArea", net }, .{ .volume, "GrossVolume", slope * thickness }, .{ .volume, "NetVolume", net * thickness } });
        }
        try e.quantity(try s.k("roof"), "Qto_RoofBaseQuantities", .{ .id = roof }, &.{ .{ .area, "GrossArea", 2 * slope }, .{ .area, "NetArea", 2 * slope - cut / s.cos }, .{ .area, "ProjectedArea", 2 * slope * s.cos } });
    }

    fn shedEave(s: *const House) f64 {
        return r6(garage.eave - garage.overhang * s.shed_tan);
    }
    fn garageRoof(s: *House, walls: []const *Wall, kind: Text) !void {
        const e = s.e;
        const out = garage.overhang;
        const outline = try s.flat(&rectangle(s.w, s.params.garage_start - out, s.whole + out, s.params.garage_end + out));
        const key = try s.k("garage-roof");
        const id = (try e.model.run("create_roof", .{
            .storey_id = s.ground,
            .name = "Garage roof",
            .outline = outline,
            .eave_z = s.shedEave(),
            .thickness = garage.roof,
            .pitch_radians = s.shed_pitch,
            .slope_direction = XY{ -1, 0 },
            .body_rgba = e.rgba(s.tile, e.face("garage_roof", true) orelse e.face("roof", true)),
            .random_bytes = try e.seeds64(key, 2),
        })).id("id");
        try s.clip(walls, id);
        try e.push(&e.layered, kind, id);
        try e.properties("garage", "Pset_RoofCommon", .{ .id = id }, &.{ identifier("Reference", "RF02"), flag("IsExternal", true), uValue(1.2), label("FireRating", "REI 30") });
        const plan = area(outline);
        const slope = plan / @cos(s.shed_pitch);
        try e.quantity(key, "Qto_RoofBaseQuantities", .{ .id = id }, &.{ .{ .area, "GrossArea", slope }, .{ .area, "NetArea", slope }, .{ .area, "ProjectedArea", plan } });
    }

    /// An opening through the front slope. The slab's local axes are (roof y, roof z, roof x).
    fn throughRoof(s: *House, id: Text, name: Text, host: u64, x0: f64, span: f64, plan: []const XY) !f64 {
        const ring = try s.e.arena.alloc(XY, plan.len);
        for (ring, plan) |*to, p| to.* = p6(.{ r6(p[0]) - x0, p[1] - s.deep / 2 });
        try s.e.openings.append(s.e.arena, .{ .key = try s.k(id), .name = name, .host = host, .at = .{ 0, 0, 0 }, .solid = .{
            .material = null,
            .profile = .{ .rings = try s.e.arena.dupe([]const XY, &.{ring}) },
            .frame = .{ .at = .{ 0, -0.1, 0 }, .z = .{ 0, 1, 0 }, .x = .{ 0, 0, 1 } },
            .depth = r6(span / 2 * s.tan + 1),
        } });
        return area(plan);
    }

    /// Dormer: a hosted window in a wall that stands on the loft floor; the cheeks stand on the main roof, outside its opening.
    fn dormer(s: *House, host: u64, roof_x: f64, span: f64) !f64 {
        const e = s.e;
        const a = e.arena;
        const xc = r6(s.x1 + 1.25);
        const front: f64 = 0.8;
        const half: f64 = 0.8;
        const behind = front + wall_dormer;
        const sill = r6(s.top(front) - s.params.loft + 0.1);
        const head = r6(sill + 1.2);
        const back = s.backAt(head);
        const centre = r6(front + wall_dormer / 2);
        const wall = try s.addWall(s.loft, "dormer", "Dormer front wall", .dormer, .{ r6(xc - half), centre }, .{ r6(xc + half), centre }, 0, head, .plain);
        try s.window(wall, xc, .WD, sill, "W13");
        const cut = try s.throughRoof("dormer-opening", "Dormer opening", host, roof_x, span, &.{
            .{ xc - half, front },
            .{ xc + half, front },
            .{ xc + half, behind },
            .{ xc + half - 0.1, behind },
            .{ xc + half - 0.1, back },
            .{ xc - half + 0.1, back },
            .{ xc - half + 0.1, behind },
            .{ xc - half, behind },
        });
        const cheek = [_]XY{ .{ behind, s.top(behind) - s.params.loft }, .{ back, head }, .{ behind, head } };
        for ([_]Text{ "cheek-left", "cheek-right" }, [_]f64{ xc - half, xc + half - 0.1 }) |name, x| {
            const key = try s.k(name);
            var cladding = try prismX(a, .larch, &cheek, r6(x), 0.1);
            cladding.finish = e.face("cheek", false);
            const part: Product = .{ .part = try e.addPart(.{ .class = "IfcWall", .key = key, .name = "Dormer cheek", .container = s.loft, .solids = try e.list(&.{cladding}) }) };
            try s.wallProperties(part, .cheek);
            try e.quantity(key, "Qto_WallBaseQuantities", part, &.{ .{ .length, "Width", 0.1 }, .{ .area, "NetSideArea", area(&cheek) }, .{ .volume, "NetVolume", area(&cheek) * 0.1 } });
        }
        const lid = [_]XY{ .{ front - 0.2, head }, .{ back, head }, .{ s.backAt(head + 0.12), head + 0.12 }, .{ front - 0.2, head + 0.12 } };
        const key = try s.k("dormer-roof");
        var covering = try prismX(a, .lead, &lid, r6(xc - 0.9), 1.8);
        covering.finish = e.face("dormer_roof", true);
        const part = try e.addPart(.{ .class = "IfcSlab", .key = key, .name = "Dormer roof", .container = s.loft, .solids = try e.list(&.{covering}) });
        try e.quantity(key, "Qto_SlabBaseQuantities", .{ .part = part }, &.{ .{ .length, "Width", 0.12 }, .{ .area, "GrossArea", 1.8 * (back - front + 0.2) }, .{ .volume, "GrossVolume", 1.8 * area(&lid) }, .{ .volume, "NetVolume", 1.8 * area(&lid) } });
        return cut;
    }
    /// Where the front slope is `z` above the loft floor.
    fn backAt(s: *const House, z: f64) f64 {
        return (z + s.params.loft - s.plate - roofing.thickness / s.cos) / s.tan;
    }

    // ------------------------------ slabs

    fn slab(s: *House, storey_id: u64, id: Text, name: Text, kind: SlabKind, outline: []const XY, top_z: f64, hole: ?[4]XY) !u64 {
        const e = s.e;
        const spec = kind.spec();
        const thickness = thicknessOf(spec.layers);
        const key = try s.k(id);
        const voids: []const []const XY = if (hole) |ring| &.{try s.flat(&ring)} else &.{};
        const made = (try e.model.run("create_slab", .{
            .storey_id = storey_id,
            .outline = try s.flat(outline),
            .voids = voids,
            .base_z = r6(top_z - thickness),
            .thickness = thickness,
            .predefined_type = spec.kind,
            .name = name,
            .body_rgba = e.rgba(spec.layers[spec.layers.len - 1][0], e.face(kind.role(), true)),
            .random_bytes = try e.seeds64(key, 2),
        })).id("id");
        try e.push(&e.occurrences, try e.format("slab/{s}", .{@tagName(kind)}), made);
        try e.properties(@tagName(kind), "Pset_SlabCommon", .{ .id = made }, &.{ identifier("Reference", try std.ascii.allocUpperString(e.arena, @tagName(kind))), flag("IsExternal", spec.external), flag("LoadBearing", true), uValue(spec.u), label("FireRating", "REI 30") });
        const gross = area(outline);
        const hatch: f64 = if (kind == .loft) 0.63 else 0; // an opening element
        const net = gross - (if (hole) |ring| area(&ring) else 0) - hatch;
        try e.quantity(key, "Qto_SlabBaseQuantities", .{ .id = made }, &.{ .{ .length, "Width", thickness }, .{ .length, "Perimeter", perimeter(outline) }, .{ .area, "GrossArea", gross }, .{ .area, "NetArea", net }, .{ .volume, "GrossVolume", gross * thickness }, .{ .volume, "NetVolume", net * thickness } });
        return made;
    }

    fn slabs(s: *House) !void {
        const e = s.e;
        const right = r6(s.w - wall_ext);
        const back = r6(s.deep - wall_ext);
        const floor = try s.aroundChimney(right, wall_ext, back);
        _ = try s.slab(s.ground, "ground-slab", "Ground floor slab", .ground, &rectangle(wall_ext, wall_ext, right, back), 0, null);
        _ = try s.slab(s.first, "first-slab", "First floor", .first, floor, 0, rectangle(s.params.well[0][0], s.params.well[0][1], s.params.well[1][0], s.params.well[1][1]));
        const loft = try s.slab(s.loft, "loft-slab", "Loft floor", .loft, floor, 0, null);
        _ = try s.slab(s.ground, "garage-slab", "Garage slab", .garage, &s.garageFloor(), s.params.garage_floor, null);
        // A slab from create_slab has its origin in the middle of its outline.
        try e.openings.append(e.arena, .{
            .key = try s.k("hatch-opening"),
            .name = "Loft hatch opening",
            .host = loft,
            .at = .{ r6(s.x1 + 1.65 - s.w / 2), r6(5.4 - s.deep / 2), 0 },
            .solid = box(null, -0.35, -0.45, -0.01, 0.7, 0.9, floor_depth + 0.02),
            .hatch = .{ .key = try s.k("hatch"), .name = "Loft hatch", .container = s.loft, .tag = "D16" },
        });
    }
    fn garageFloor(s: *const House) [4]XY {
        return rectangle(s.w, r6(s.params.garage_start + wall_garage), r6(s.whole - wall_garage), r6(s.params.garage_end - wall_garage));
    }

    /// Now that joins and clips are final.
    fn wallData(s: *House, wall: *const Wall) !void {
        const e = s.e;
        const json = try e.format("{{\"query\": \"recognize_wall\", \"input\": {d}}}", .{wall.id});
        const result = try e.model.call("bim_execute", .{ json.ptr, json.len, &slopifc.request(c.SlopIfcEditOptions, .{}) });
        defer result.release();
        const found = try std.json.parseFromSliceLeaky(struct { length: f64, thickness: f64, height: f64 }, e.arena, try result.bytes(), .{ .ignore_unknown_fields = true });
        const length = found.length;
        const t = found.thickness;
        try e.push(&e.occurrences, try e.format("wall/{s}", .{@tagName(wall.kind)}), wall.id);
        try s.wallProperties(.{ .id = wall.id }, wall.kind);
        // The side is measured on the centre line; `extra` is what mitred ends add or remove under a sloping top.
        const wedge = t * t * t / 12;
        const half = t / 2;
        const plate = s.plate - s.params.first;
        const low = garage.eave - s.params.garage_floor;
        // Garage: the end walls run from the house (high) to the middle of the side wall (low); one end is a butt joint.
        const side: f64, const extra: f64, const tallest: f64 = switch (wall.top) {
            .plain => .{ length * found.height, 0, found.height },
            .gable => .{ length * (plate + half * s.tan) + length * length / 4 * s.tan, -s.tan * wedge, s.ridge - s.params.first },
            .eaves => .{ length * (plate + half * s.tan), -2 * s.tan * wedge, plate + wall_ext * s.tan },
            .shed_end => .{ length * (low + half * s.shed_tan + length / 2 * s.shed_tan), -s.shed_tan * wedge / 2, low + s.params.garage_width * s.shed_tan },
            .shed_low => .{ length * (low + half * s.shed_tan), -2 * s.shed_tan * wedge, low + wall_garage * s.shed_tan },
        };
        try e.quantity(wall.key, "Qto_WallBaseQuantities", .{ .id = wall.id }, &.{
            .{ .length, "Length", length },
            .{ .length, "Width", t },
            .{ .length, "Height", tallest },
            .{ .area, "GrossFootprintArea", length * t },
            .{ .area, "GrossSideArea", side },
            .{ .area, "NetSideArea", side - wall.openings },
            .{ .volume, "GrossVolume", side * t + extra },
            .{ .volume, "NetVolume", (side - wall.openings) * t + extra },
        });
    }

    // ------------------------------ rooms

    fn space(s: *House, storey_id: u64, name: Text, long_name: Text, outline: []const XY, base_z: f64) !u64 {
        const key = try s.e.format("{s}/room-{s}", .{ s.key, name });
        const id = (try s.e.model.run("create_space", .{
            .storey_id = storey_id,
            .outline = try s.flat(outline),
            .base_z = base_z,
            .height = (s.params.first - floor_depth),
            .name = name,
            .long_name = long_name,
            .body_rgba = Material.room.look().rgba,
            .random_bytes = try s.e.seeds64(key, 2),
        })).id("id");
        try s.roomData(key, .{ .id = id }, name, area(outline), perimeter(outline), (s.params.first - floor_depth), area(outline) * (s.params.first - floor_depth));
        return id;
    }
    fn roomData(s: *House, key: Text, product: Product, name: Text, floor: f64, around: f64, height: f64, volume: f64) !void {
        try s.e.properties(key, "Pset_SpaceCommon", product, &.{
            identifier("Reference", name),
            flag("IsExternal", false),
            measure("GrossPlannedArea", "IFCAREAMEASURE", r6(floor)),
            measure("NetPlannedArea", "IFCAREAMEASURE", r6(floor)),
            flag("PubliclyAccessible", false),
            flag("HandicapAccessible", name[0] == 'G'),
        });
        try s.e.quantity(key, "Qto_SpaceBaseQuantities", product, &.{
            .{ .length, "Height", height },
            .{ .length, "GrossPerimeter", around },
            .{ .length, "NetPerimeter", around },
            .{ .area, "GrossFloorArea", floor },
            .{ .area, "NetFloorArea", floor },
            .{ .area, "NetCeilingArea", floor },
            .{ .volume, "GrossVolume", volume },
            .{ .volume, "NetVolume", volume },
        });
    }

    fn rooms(s: *House) !void {
        const e = s.e;
        const x0 = wall_ext;
        const xe = r6(s.w - wall_ext);
        const yb = r6(s.deep - wall_ext);

        for (s.params.rooms) |row| {
            const id = try s.space(if (row.first) s.first else s.ground, row.number, row.title, row.outline, row.base);
            if (row.heated) try s.zone.append(e.arena, id);
        }
        // The loft follows the roof, so its section is extruded along the ridge; two slices pass the chimney on either side.
        const Slice = struct { []const XY, f64, f64 };
        const slices: []const Slice = &.{
            .{ try s.section(x0, s.params.chimney[0]), x0, s.params.chimney[1] },
            .{ try s.section(s.params.chimney[0] + s.params.chimney[2], yb), x0, s.params.chimney[1] },
            .{ try s.section(x0, yb), r6(x0 + s.params.chimney[1]), r6(xe - x0 - s.params.chimney[1]) },
        };
        const solids = try e.arena.alloc(Solid, slices.len);
        var volume: f64 = 0;
        for (solids, slices) |*solid, slice| {
            const yz, const x, const dx = slice;
            solid.* = try prismX(e.arena, .room, yz, r6(x), dx);
            volume += area(yz) * dx;
        }
        const key = try s.k("room-L01");
        const part = try e.addPart(.{ .class = "IfcSpace", .key = key, .name = "L01", .container = s.loft, .solids = solids });
        const plan = try s.aroundChimney(xe, x0, yb);
        try s.roomData(key, .{ .part = part }, "L01", area(plan) - 0.63, perimeter(plan), r6(s.ridge - s.params.loft), volume);
    }
    /// The loft between two places, in (y, z).
    fn section(s: *const House, y0: f64, y1: f64) ![]const XY {
        const a = s.e.arena;
        const under = s.plate - s.params.loft;
        const front = under + y0 * s.tan;
        if (y1 <= s.deep / 2) return a.dupe(XY, &.{ .{ y0, 0 }, .{ y1, 0 }, .{ y1, under + y1 * s.tan }, .{ y0, front } });
        return a.dupe(XY, &.{ .{ y0, 0 }, .{ y1, 0 }, .{ y1, under + (s.deep - y1) * s.tan }, .{ s.deep / 2, s.ridge - s.params.loft }, .{ y0, front } });
    }

    // ------------------------------ footings: one strip under the house, one under the garage

    fn footings(s: *House) !void {
        try s.strip("footing", "Strip footing, house", &.{ try s.ringAt(-0.3), try s.ringAt(0.3) });

        const g = wall_garage / 2;
        const x0 = r6(s.w - half_ext + 0.3);
        const y0 = s.params.garage_start + g;
        const y1 = s.params.garage_end - g;
        const xe = s.whole - g;
        try s.strip("garage-footing", "Strip footing, garage", &.{try s.flat(&.{
            .{ x0, y0 - 0.3 },
            .{ xe + 0.3, y0 - 0.3 },
            .{ xe + 0.3, y1 + 0.3 },
            .{ x0, y1 + 0.3 },
            .{ x0, y1 - 0.3 },
            .{ xe - 0.3, y1 - 0.3 },
            .{ xe - 0.3, y0 + 0.3 },
            .{ x0, y0 + 0.3 },
        })});
    }
    fn ringAt(s: *const House, d: f64) ![]const XY {
        const m = half_ext;
        return s.flat(&rectangle(r6(m + d), r6(m + d), r6(s.w - m - d), r6(s.deep - m - d)));
    }
    fn strip(s: *House, id: Text, name: Text, rings: []const []const XY) !void {
        const e = s.e;
        const height: f64 = 0.225;
        const key = try s.k(id);
        const part = try e.addPart(.{ .class = "IfcFooting", .key = key, .name = name, .container = s.foundation, .solids = try e.list(&.{try prismZ(e.arena, .concrete, rings, -height, height)}), .tail = &.{ .omitted, .{ .enumeration = "STRIP_FOOTING" } } });
        const plan = area(rings[0]) - (if (rings.len > 1) area(rings[1]) else 0);
        try e.properties("strip", "Pset_FootingCommon", .{ .part = part }, &.{ identifier("Reference", "SF600x225"), flag("LoadBearing", true) });
        try e.quantity(key, "Qto_FootingBaseQuantities", .{ .part = part }, &.{ .{ .length, "Width", 0.6 }, .{ .length, "Height", height }, .{ .volume, "GrossVolume", plan * height }, .{ .volume, "NetVolume", plan * height } });
        try e.push(&e.by_material, Material.concrete, part);
    }

    fn chimneyStack(s: *House) !void {
        const e = s.e;
        const a = e.arena;
        const x = wall_ext;
        const y = s.params.chimney[0];
        const dx = s.params.chimney[1];
        const dy = s.params.chimney[2];
        const crest = r6(s.top(s.deep / 2) + 0.35);
        const cx = x + dx / 2;
        const cy = y + dy / 2;
        const flue = try s.flat(&rectangle(cx - 0.1125, cy - 0.1125, cx + 0.1125, cy + 0.1125));
        const key = try s.k("chimney");
        const part = try e.addPart(.{
            .class = "IfcChimney",
            .key = key,
            .name = "Chimney",
            .container = s.ground,
            .tail = &.{ .omitted, .{ .enumeration = "NOTDEFINED" } },
            .solids = try e.list(&.{
                try prismZ(a, s.brick, &.{ try s.flat(&rectangle(x, y, x + dx, y + dy)), flue }, 0, crest),
                try prismZ(a, .concrete, &.{ try s.flat(&rectangle(x - 0.06, y - 0.06, x + dx + 0.06, y + dy + 0.06)), flue }, crest, 0.08),
                // The pot is a rectangle turned around the flue: the axis lies in the profile plane, 0.135 m to the left of it.
                .{
                    .material = .terracotta,
                    .profile = .{ .rect = .{ 0.03, 0.35 } },
                    .frame = .{ .at = .{ r6(r6(cx) + 0.135), r6(cy), r6(crest + 0.08 + 0.175) }, .z = .{ 0, -1, 0 }, .x = .{ 1, 0, 0 } },
                    .depth = 2 * pi,
                    .revolve = .{ .axis = .{ 0, 1, 0 }, .origin = .{ -0.135, 0, 0 } },
                },
            }),
        });
        try e.properties("chimney", "Pset_ChimneyCommon", .{ .part = part }, &.{ identifier("Reference", "CH01"), number("NumberOfDrafts", 1), flag("IsExternal", false), flag("LoadBearing", false), label("FireRating", "REI 60") });
        try e.quantity(key, "Qto_ChimneyBaseQuantities", .{ .part = part }, &.{.{ .length, "Length", r6(crest + 0.43) }});
        try e.push(&e.by_material, s.brick, part);
    }

    /// Treads, risers and strings, with a balustrade
    fn stair(s: *House) !void {
        const e = s.e;
        const a = e.arena;

        const risers = s.params.risers;
        const treads = risers - 1;
        const rise = s.params.first / float(risers);
        const going = s.params.going;
        const y0 = s.params.stair_start;
        const start = s.params.well[0][0];
        const well_y1 = s.params.well[1][1];
        const end = y0 + float(treads) * going;
        const gradient = rise / going;
        const total = float(risers) * rise;
        const whole = try e.addPart(.{ .class = "IfcStair", .key = try s.k("stair"), .name = "Stair", .container = s.ground, .tail = &.{ .omitted, .{ .enumeration = "STRAIGHT_RUN_STAIR" } } });

        var flight: List(Solid) = .empty;
        const xs = r6(start + 0.03);
        for (0..treads) |i| try flight.append(a, box(.oak, xs, y0 + going * float(i) - 0.02, rise * float(i + 1) - 0.03, 0.84, going + 0.02, 0.03));
        for (0..risers) |i| try flight.append(a, box(.painted_timber, xs, y0 + going * float(i), rise * float(i), 0.84, 0.015, if (i == treads) rise else rise - 0.03));
        const string = [_]XY{
            .{ y0 - 0.02, 0 },
            .{ y0 + 0.08 / gradient, 0 },
            .{ end + 0.015, (float(treads) * going + 0.015) * gradient - 0.08 },
            .{ end + 0.015, total },
            .{ y0 + (total - 0.24) / gradient, total },
            .{ y0 - 0.02, 0.24 - 0.02 * gradient },
        };
        for ([_]f64{ 0, 0.87 }) |x| try flight.append(a, try prismX(a, .painted_timber, &string, r6(start + x), 0.03));
        const flight_part = try e.addPart(.{
            .class = "IfcStairFlight",
            .key = try s.k("flight"),
            .name = "Stair flight",
            .container = s.ground,
            .whole = whole,
            .tail = &.{ .omitted, .{ .integer = @intCast(risers) }, .{ .integer = @intCast(treads) }, .{ .real = rise }, .{ .real = going }, .{ .enumeration = "STRAIGHT" } },
            .solids = flight.items,
        });

        const xr = start + 0.885;
        const slope = @sqrt(1 + gradient * gradient);
        var rails: List(Solid) = .empty;
        try rails.append(a, box(.oak, r6(xr - 0.04), y0 - 0.12, 0, 0.08, 0.08, 1.15));
        try rails.append(a, .{
            .material = .oak,
            .profile = .{ .circle = 0.025 },
            .frame = .{ .at = .{ r6(xr), r6(y0 - 0.04), r6(s.railAt(y0 - 0.04)) }, .z = .{ 0, r6(1 / slope), r6(gradient / slope) }, .x = .{ 1, 0, 0 } },
            .depth = r6((end - 0.05 - y0 + 0.04) * slope),
        });
        for (0..2 * treads - 1) |i| {
            const y = y0 + going / 2 * float(i) + 0.06;
            const foot = 0.24 + (y - y0 + 0.0125) * gradient;
            try rails.append(a, box(.painted_timber, r6(xr - 0.0125), y - 0.0125, foot, 0.025, 0.025, s.railAt(y) - foot));
        }
        const rail_part = try e.addPart(.{ .class = "IfcRailing", .key = try s.k("stair-rail"), .name = "Stair balustrade", .container = s.ground, .whole = whole, .tail = &.{ .omitted, .{ .enumeration = "BALUSTRADE" } }, .solids = rails.items });

        // The guard round the stairwell, on the first floor
        const gx = start + 1;
        const gy = y0 - 0.07;
        var guard: List(Solid) = .empty;
        try guard.appendSlice(a, &.{
            box(.oak, r6(gx - 0.04), gy - 0.04, 0, 0.08, 0.08, 1.05),
            box(.oak, r6(gx - 0.04), well_y1 - 0.08, 0, 0.08, 0.08, 1.05),
            box(.oak, r6(start), gy - 0.03, 0.9, gx - 0.04 - start, 0.06, 0.05),
            box(.oak, r6(gx - 0.03), gy + 0.04, 0.9, 0.06, well_y1 - 0.08 - gy - 0.04, 0.05),
        });
        for (0..8) |i| try guard.append(a, s.post(start + 0.1 + 0.11 * float(i), gy));
        const posts: usize = @intFromFloat(@ceil((well_y1 - gy - 0.18) / 0.11));
        for (0..posts) |i| try guard.append(a, s.post(gx, gy + 0.14 + 0.11 * float(i)));
        const guard_part = try e.addPart(.{ .class = "IfcRailing", .key = try s.k("guard"), .name = "Landing guard", .container = s.first, .tail = &.{ .omitted, .{ .enumeration = "GUARDRAIL" } }, .solids = guard.items });

        try e.properties("stair", "Pset_StairCommon", .{ .part = whole }, &.{
            identifier("Reference", "ST01"),
            number("NumberOfRiser", @intCast(risers)),
            number("NumberOfTreads", @intCast(treads)),
            size("RiserHeight", rise),
            size("TreadLength", going),
            measure("NosingLength", "IFCLENGTHMEASURE", 0.02),
            size("RequiredHeadroom", 2),
            flag("IsExternal", false),
            flag("HandicapAccessible", false),
            flag("FireExit", false),
        });
        for ([_]usize{ rail_part, guard_part }) |part| {
            try e.properties("rail", "Pset_RailingCommon", .{ .part = part }, &.{ identifier("Reference", "BL900"), size("Height", 0.9), flag("IsExternal", false) });
            try e.push(&e.by_material, Material.oak, part);
        }
        try e.push(&e.by_material, Material.oak, flight_part);
    }

    fn railAt(s: *const House, y: f64) f64 {
        const rise = s.params.first / float(s.params.risers);
        return rise + (y - s.params.stair_start) * rise / s.params.going + 0.9;
    }
    fn post(_: *const House, x: f64, y: f64) Solid {
        return box(.painted_timber, r6(x - 0.0125), y - 0.0125, 0, 0.025, 0.025, 0.9);
    }

    // ------------------------------ rainwater goods

    fn pipe(s: *House, id: Text, name: Text, item: union(enum) { gutter: Solid, downpipe: Disk }) !void {
        const e = s.e;
        var part: Part = .{ .class = "IfcPipeSegment", .key = try s.k(id), .name = name, .container = s.ground, .tail = &.{ .omitted, .omitted } };
        switch (item) {
            .gutter => |solid| part.solids = try e.list(&.{solid}),
            .downpipe => |disk| part.disk = disk,
        }
        const index = try e.addPart(part);
        try s.pipes.append(e.arena, index);
        try (if (item == .gutter) &e.gutters else &e.downpipes).append(e.arena, index);
    }
    /// From the outlet at (x, y, z) down to the ground, set back towards the wall by a swan neck.
    fn downpipe(x: f64, y: f64, z: f64, dx: f64, dy: f64) Disk {
        var path = [_]XYZ{ .{ x, y, z }, .{ x, y, z - 0.15 }, .{ x + dx, y + dy, z - 0.15 - @abs(dx + dy) }, .{ x + dx, y + dy, ground_z + 0.02 } };
        for (&path) |*p| for (p) |*v| {
            v.* = r6(v.*);
        };
        return .{ .material = .black_plastic, .bend = 0.08, .radius = 0.034, .inner = 0.031, .path = path };
    }
    fn rainwater(s: *House) !void {
        const e = s.e;
        const a = e.arena;
        const verge = roofing.verge;
        const Run = struct { name: Text, y: f64, inward: f64, x: f64 };
        for ([_]Run{ .{ .name = "front", .y = -roofing.eaves - 0.06, .inward = 1, .x = 0.12 }, .{ .name = "back", .y = s.deep + roofing.eaves + 0.06, .inward = -1, .x = s.w - 0.12 } }) |run| {
            const cz = s.eave + 0.08;
            const length = s.w + 2 * verge;
            try s.pipe(try e.format("gutter-{s}", .{run.name}), try e.format("Gutter, {s}", .{run.name}), .{ .gutter = try prismX(a, .black_plastic, &gutter(run.y, cz), r6(-verge), length) });
            try s.pipe(try e.format("downpipe-{s}", .{run.name}), try e.format("Downpipe, {s}", .{run.name}), .{ .downpipe = downpipe(r6(run.x), run.y, cz - 0.06, 0, run.inward * 0.51) });
        }

        const sin = garage.roof * @sin(s.shed_pitch);
        const high = garage.roof * @cos(s.shed_pitch);
        const corner = s.whole + garage.overhang + sin;
        const cz = s.shedEave() + high - 0.02;
        const y0 = s.params.garage_start - garage.overhang;
        const length = s.params.garage_end - s.params.garage_start + 2 * garage.overhang;
        const xg = r6(corner + 0.06);
        try s.pipe("gutter-garage", "Gutter, garage", .{ .gutter = try prismY(a, .black_plastic, &gutter(xg, cz), y0, length) });
        try s.pipe("downpipe-garage", "Downpipe, garage", .{ .downpipe = downpipe(xg, s.params.garage_end - 0.12, cz - 0.06, s.whole - corner, 0) });
        // Lead over the open joint between the garage roof and the house
        const z = garage.eave + s.params.garage_width * s.shed_tan;
        const lead = try prismY(a, .lead, try s.flat(&.{ .{ s.w, z }, .{ s.w + sin, z + high }, .{ s.w, z + high + 0.12 } }), y0, length);
        try e.push(&e.by_material, Material.lead, try e.addPart(.{ .class = "IfcCovering", .key = try s.k("flashing"), .name = "Lead flashing", .container = s.ground, .tail = &.{ .omitted, .{ .enumeration = "ROOFING" } }, .solids = try e.list(&.{lead}) }));
    }

    // ------------------------------ furniture and fittings. (fx, fy) is where the front looks.

    fn furniture(s: *House) !void {
        for (s.params.furniture) |item| {
            const kind = std.meta.stringToEnum(Fitting, item.kind) orelse return error.UnknownFitting;
            const facing = std.meta.stringToEnum(enum { north, south, east, west }, item.facing) orelse return error.BadFacing;
            const x: XYZ = switch (facing) {
                .north => .{ 1, 0, 0 },
                .south => .{ -1, 0, 0 },
                .east => .{ 0, -1, 0 },
                .west => .{ 0, 1, 0 },
            };
            try s.e.instances.append(s.e.arena, .{
                .type = kind,
                .key = try s.k(item.mark),
                .container = if (item.first) s.first else s.ground,
                .frame = .{ .at = .{ item.position[0], item.position[1], 0 }, .x = x, .z = .{ 0, 0, 1 } },
            });
        }
    }
    fn surface(s: *House, class: Text, id: Text, name: Text, material: Material, outline: []const XY, thickness: f64, tail: []const Value) !void {
        const e = s.e;
        const solid = try prismZ(e.arena, material, &.{try s.flat(outline)}, ground_z - thickness, thickness);
        try e.push(&e.by_material, material, try e.addPart(.{ .class = class, .key = try s.k(id), .name = name, .container = e.ids.site, .frame = .{}, .object_type = name, .solids = try e.list(&.{solid}), .tail = tail }));
    }
    fn plotSurfaces(s: *House) !void {
        const a = s.e.arena;
        const w = s.w;
        const whole = s.whole;
        const deep = s.deep;

        const west = s.e.west();
        const east = r6(west + s.params.frontage);
        const front = -s.params.setback;
        const rear = r6(s.params.plot_depth + front);
        const path_x = r6(s.x1 + 0.8);
        const path_y = -1.2;
        const patio_x0 = r6(s.x1 + 0.2);
        const patio_x1 = r6(s.x1 + 3.2);
        const patio_y = r6(deep + 2.8);

        var garden: List(XY) = .empty;
        var drive: List(XY) = .empty;

        try garden.append(a, .{ west, front });
        try garden.appendSlice(a, &.{ .{ w, front }, .{ w, path_y }, .{ path_x, path_y }, .{ path_x, 0 }, .{ 0, 0 }, .{ 0, deep }, .{ patio_x0, deep }, .{ patio_x0, patio_y }, .{ patio_x1, patio_y }, .{ patio_x1, deep } });
        try garden.appendSlice(a, &.{ .{ w, deep }, .{ w, s.params.garage_end }, .{ whole, s.params.garage_end }, .{ whole, front } });

        try garden.appendSlice(a, &.{ .{ east, front }, .{ east, rear }, .{ west, rear } });
        try s.surface("IfcGeographicElement", "garden", "Garden", .turf, garden.items, 0.15, &.{ .omitted, .{ .enumeration = "TERRAIN" } });

        try drive.appendSlice(a, &.{ .{ w, front }, .{ whole, front }, .{ whole, s.params.garage_start }, .{ w, s.params.garage_start } });
        try s.surface("IfcCivilElement", "drive", "Driveway", .paving, drive.items, 0.2, &.{.omitted});
        try s.surface("IfcCivilElement", "path", "Front path", .paving, &rectangle(path_x, path_y, w, 0), 0.15, &.{.omitted});
        try s.surface("IfcCivilElement", "patio", "Patio", .paving, &rectangle(patio_x0, deep, patio_x1, patio_y), 0.15, &.{.omitted});

        for (s.params.trees) |tree| {
            const species = std.meta.stringToEnum(Fitting, tree.species) orelse return error.UnknownTree;
            if (species != .maple and species != .birch) return error.UnknownTree;
            try s.e.instances.append(s.e.arena, .{
                .type = species,
                .key = try s.k(tree.mark),
                .container = s.e.ids.site,
                .frame = .{ .at = .{ tree.position[0], tree.position[1], ground_z } },
                .scale = tree.scale,
            });
        }
    }
};

fn identitySeed(identity: Text, key: Text, suffix: ?usize) [16]u8 {
    var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
    hash.update(identity);
    hash.update("/");
    hash.update(key);
    if (suffix) |i| {
        var buffer: [32]u8 = undefined;
        hash.update(std.fmt.bufPrint(&buffer, "/{d}", .{i}) catch unreachable);
    }
    return hash.finalResult()[0..16].*;
}

/// Furniture and trees share the plot's occurrence key space.
pub fn placementGuid(a: Allocator, identity: Text, mark: Text) ![22]u8 {
    const path = try std.fmt.allocPrint(a, "h0/{s}", .{mark});
    return slopifc.globalId(identitySeed(identity, path, null));
}
