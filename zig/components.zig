//! Native lowering for reusable parts and casements. Validate all placements
//! before emitting a transaction, so check and build accept the same model.
const std = @import("std");
const ifc = @import("slopifc");
const values = @import("value.zig");
const Value = values.Value;
const model_api = @import("assembly.zig");
const Part = model_api.Part;
const Wall = model_api.Wall;
const Definition = model_api.Definition;
const child = model_api.child;
pub const check = model_api.check;
const shell = @import("shell.zig");
const materials_api = @import("material.zig");
const Alloc = std.mem.Allocator;
const Text = []const u8;
const Path = []const Text;
const XYZ = [3]f64;
const Id = u64;
const List = std.ArrayList;
const Tx = ifc.Transaction;
const Sha = std.crypto.hash.sha2.Sha256;

fn addHash(h: *Sha, s: Text) void {
    var n: [4]u8 = undefined;
    std.mem.writeInt(u32, &n, @intCast(s.len), .little);
    h.update(&n);
    h.update(s);
}
pub fn seed(ns: Text, slot: Text, path: Path) [16]u8 {
    var h = Sha.init(.{});
    addHash(&h, "slopifc-authoring/id/1");
    addHash(&h, ns);
    addHash(&h, slot);
    for (path) |segment| addHash(&h, segment);
    return h.finalResult()[0..16].*;
}
pub fn guid(ns: Text, slot: Text, path: Path) [22]u8 {
    return ifc.globalId(seed(ns, slot, path));
}
fn displayName(a: Alloc, path: Path) !Text {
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
const Storey = struct { level: values.Level, id: Id, base: Id, contained: List(Id) = .empty };
const Writer = struct {
    tx: Tx,
    a: Alloc,
    ns: Text,
    levels: []Storey,
    base: Id,
    context: Id,
    up: Id,
    origin: Id,
    transform: Id,
    axis_context: Id,
    materials: @import("material_ifc.zig").Writer,
    stacks: std.StringHashMapUnmanaged(Id) = .empty,

    fn storey(w: *Writer, key: ?Text) *Storey {
        if (key) |k| for (w.levels) |*s| {
            if (values.eq(s.level.name, k)) return s;
        };
        return &w.levels[0];
    }
    fn stackId(w: *Writer, stack: @import("layers.zig").Stack) !Id {
        const entry = try w.stacks.getOrPut(w.a, stack.name);
        if (entry.found_existing) return entry.value_ptr.*;
        const ids = try w.a.alloc(Id, stack.items.len);
        for (ids, stack.items) |*id, layer| {
            const material = try w.materials.materialOf(layer.material);
            id.* = try w.tx.create("IfcMaterialLayer", .{ material, layer.thickness, null, layer.material.name, null, null, null });
        }
        entry.value_ptr.* = try w.tx.create("IfcMaterialLayerSet", .{ ids, stack.name, null });
        return entry.value_ptr.*;
    }

    fn assign(w: *Writer, id: Id, path: Path, material: ?materials_api.Material, stack: ?@import("layers.zig").Stack, wall_width: ?f64) !void {
        const target = if (stack) |s| blk: {
            const set = try w.stackId(s);
            // A wall placement runs along its centreline. Slab placement is
            // on the underside. Both build in the positive local direction.
            break :blk if (wall_width) |width|
                try w.tx.create("IfcMaterialLayerSetUsage", .{ set, .AXIS2, .POSITIVE, -width / 2, null })
            else
                try w.tx.create("IfcMaterialLayerSetUsage", .{ set, .AXIS3, .POSITIVE, 0.0, null });
        } else if (material) |m| try w.materials.materialOf(m) else return;
        _ = try w.tx.create("IfcRelAssociatesMaterial", .{ guid(w.ns, "material", path), null, null, null, .{id}, target });
    }

    fn styled(w: *Writer, solid: Id, material: ?materials_api.Material) !Id {
        if (material) |m| if (m.appearance) |appearance| try w.materials.style(solid, appearance);
        return solid;
    }

    fn wallBody(w: *Writer, host: Wall) !Id {
        const stack = host.layers orelse {
            const solid = if (host.mitre) try w.extrude(try shell.mitre(w.tx, host.length, host.width), .{ 0, 0, 0 }, host.height) else try w.box(0, 0, host.length, host.width, host.height);
            return w.shape("SweptSolid", &.{try w.styled(solid, host.material)});
        };
        const solids = try w.a.alloc(Id, stack.items.len);
        var y = -host.width / 2;
        for (stack.items, solids) |layer, *solid| {
            const t = layer.thickness;
            const mid = y + t / 2;
            // At either mitre the boundary at offset y spans [y, length-y].
            // Adjacent sides meet at every interface, even for unequal skins.
            const profile = if (host.mitre) try shell.mitre(w.tx, host.length - 2 * mid, t) else try w.tx.create("IfcRectangleProfileDef", .{ .AREA, null, null, host.length, t });
            const x = if (host.mitre) mid else host.length / 2;
            solid.* = try w.styled(try w.extrude(profile, .{ x, mid, 0 }, host.height), layer.material);
            y += t;
        }
        const start = try w.tx.create("IfcCartesianPoint", .{.{ 0.0, 0.0 }});
        const end = try w.tx.create("IfcCartesianPoint", .{.{ host.length, 0.0 }});
        const line = try w.tx.create("IfcPolyline", .{.{ start, end }});
        const axis = try w.tx.create("IfcShapeRepresentation", .{ w.axis_context, "Axis", "Curve2D", .{line} });
        const body = try w.tx.create("IfcShapeRepresentation", .{ w.context, "Body", "SweptSolid", solids });
        return w.tx.create("IfcProductDefinitionShape", .{ null, null, .{ axis, body } });
    }

    fn slabBody(w: *Writer, block: shell.Shell, t: f64) !Id {
        const stack = block.floor_layers orelse {
            const solid = try w.box(0, 0, block.width, block.depth, t);
            return w.shape("SweptSolid", &.{try w.styled(solid, block.floor_material)});
        };
        const solids = try w.a.alloc(Id, stack.items.len);
        var z: f64 = 0;
        for (stack.items, solids) |layer, *solid| {
            solid.* = try w.styled(try w.box(0, z, block.width, block.depth, layer.thickness), layer.material);
            z += layer.thickness;
        }
        return w.shape("SweptSolid", solids);
    }
    fn axes(w: *Writer, p: XYZ, direction: ?XYZ) !Id {
        const loc = try w.tx.create("IfcCartesianPoint", .{p});
        const x = if (direction) |d| try w.tx.create("IfcDirection", .{d}) else @as(Id, 0);
        return w.tx.create("IfcAxis2Placement3D", .{ loc, if (x != 0) w.up else @as(Id, 0), x });
    }
    fn place(w: *Writer, parent: Id, p: XYZ, direction: ?XYZ) !Id {
        return w.tx.create("IfcLocalPlacement", .{ parent, try w.axes(p, direction) });
    }
    fn extrude(w: *Writer, profile: Id, p: XYZ, h: f64) !Id {
        return w.tx.create("IfcExtrudedAreaSolid", .{ profile, try w.axes(p, null), w.up, h });
    }
    fn box(w: *Writer, x: f64, z: f64, width: f64, depth: f64, h: f64) !Id {
        const profile = try w.tx.create("IfcRectangleProfileDef", .{ .AREA, null, null, width, depth });
        return w.extrude(profile, .{ x + width / 2, 0, z }, h);
    }
    fn shape(w: *Writer, kind: Text, items: []const Id) !Id {
        const rep = try w.tx.create("IfcShapeRepresentation", .{ w.context, "Body", kind, items });
        return w.tx.create("IfcProductDefinitionShape", .{ null, null, .{rep} });
    }
    fn deck(w: *Writer, block: shell.Shell) !void {
        const p = block.at;
        if (block.floor) |t| {
            const path = try child(w.a, block.path, "floor");
            const loc = try w.place(w.base, .{ p[0], p[1] + block.depth / 2, p[2] - t }, null);
            const slab = try w.slabBody(block, t);
            const id = try w.tx.create("IfcSlab", .{ guid(w.ns, "floor", path), null, try displayName(w.a, path), null, null, loc, slab, null, .FLOOR });
            try w.assign(id, path, block.floor_material, block.floor_layers, null);
            try w.levels[0].contained.append(w.a, id);
        }
        if (block.rise != null) {
            const path = try child(w.a, block.path, "roof");
            const loc = try w.place(w.base, .{ p[0], p[1], p[2] + block.height() }, null);
            const roof = try w.shape("Brep", &.{try block.hip(w.tx)});
            const id = try w.tx.create("IfcRoof", .{ guid(w.ns, "roof", path), null, try displayName(w.a, path), null, null, loc, roof, null, .HIP_ROOF });
            try w.levels[0].contained.append(w.a, id);
        }
    }
    fn wall(w: *Writer, host: Wall) !void {
        const store = w.storey(host.storey);
        var origin = host.at;
        if (!host.mitre) origin[2] -= store.level.elevation;
        const base = try w.place(store.base, origin, .{ host.dx, host.dy, 0 });
        const body = try w.wallBody(host);
        const id = try w.tx.create("IfcWall", .{ guid(w.ns, "wall", host.path), null, try displayName(w.a, host.path), null, null, base, body, null, .STANDARD });
        try w.assign(id, host.path, host.material, host.layers, host.width);
        try store.contained.append(w.a, id);
        for (host.lights) |light| {
            const name = try displayName(w.a, light.path);
            const loc = try w.place(base, .{ light.station, 0, light.sill }, null);
            const cutter = try w.shape("SweptSolid", &.{try w.box(0, 0, light.width, host.width, light.height)});
            const opening = try w.tx.create("IfcOpeningElement", .{ guid(w.ns, "opening", light.path), null, name, null, null, loc, cutter, null, .OPENING });
            _ = try w.tx.create("IfcRelVoidsElement", .{ guid(w.ns, "voids", light.path), null, null, null, id, opening });
            const pane_w = (light.width - light.bar * @as(f64, @floatFromInt(light.panes + 1))) / @as(f64, @floatFromInt(light.panes));
            const bottom = if (light.door) 0 else light.bar;
            const pane_h = light.height - light.bar - bottom;
            var solids: List(Id) = .empty;
            if (!light.door) try solids.append(w.a, try w.box(0, 0, light.width, light.depth, light.bar));
            try solids.append(w.a, try w.box(0, light.height - light.bar, light.width, light.depth, light.bar));
            for (0..light.panes + 1) |i| {
                const x = @as(f64, @floatFromInt(i)) * (pane_w + light.bar);
                try solids.append(w.a, try w.box(x, bottom, light.bar, light.depth, pane_h));
                if (i < light.panes) {
                    if (light.door) {
                        try solids.append(w.a, try w.box(x + light.bar, 0, pane_w, light.depth / 2, pane_h));
                        continue;
                    }
                    const glass = try w.box(x + light.bar, light.bar, pane_w, light.depth / 4, pane_h);
                    try solids.append(w.a, glass);
                    const color = try w.tx.create("IfcColourRgb", .{ null, 0.58, 0.81, 0.93 });
                    const shading = try w.tx.create("IfcSurfaceStyleShading", .{ color, 0.72 });
                    const style = try w.tx.create("IfcSurfaceStyle", .{ "Glazing", .BOTH, .{shading} });
                    _ = try w.tx.create("IfcStyledItem", .{ glass, .{style}, null });
                }
            }
            const partition: ifc.Value = switch (light.panes) {
                1 => .{ .enumeration = "SINGLE_PANEL" },
                2 => .{ .enumeration = "DOUBLE_PANEL_VERTICAL" },
                3 => .{ .enumeration = "TRIPLE_PANEL_VERTICAL" },
                else => .omitted,
            };
            const fill = if (light.door)
                try w.tx.create("IfcDoor", .{ guid(w.ns, "filling", light.path), null, name, null, null, try w.place(loc, .{ 0, 0, 0 }, null), try w.shape("SweptSolid", solids.items), null, light.height, light.width, .DOOR, .NOTDEFINED, null })
            else
                try w.tx.create("IfcWindow", .{ guid(w.ns, "filling", light.path), null, name, null, null, try w.place(loc, .{ 0, 0, 0 }, null), try w.shape("SweptSolid", solids.items), null, light.height, light.width, .WINDOW, partition, null });
            _ = try w.tx.create("IfcRelFillsElement", .{ guid(w.ns, "fills", light.path), null, null, null, opening, fill });
            try store.contained.append(w.a, fill);
        }
    }
    fn nut(w: *Writer, p: Part) !Id {
        var hex: [7]Id = undefined;
        for (0..6) |i| {
            const angle = std.math.pi / 3.0 * @as(f64, @floatFromInt(i));
            const radius = p.width / @sqrt(3.0);
            hex[i] = try w.tx.create("IfcCartesianPoint", .{.{ radius * @cos(angle), radius * @sin(angle) }});
        }
        hex[6] = hex[0];
        const outer = try w.tx.create("IfcPolyline", .{hex});
        const center = try w.tx.create("IfcCartesianPoint", .{.{ 0.0, 0.0 }});
        const axis = try w.tx.create("IfcAxis2Placement2D", .{ center, null });
        const bore = try w.tx.create("IfcCircle", .{ axis, p.depth / 2 });
        return w.tx.create("IfcArbitraryProfileDefWithVoids", .{ .AREA, null, outer, .{bore} });
    }
    fn axes3(w: *Writer, pose: @import("frames.zig").Frame) !Id {
        if (pose.upright()) return w.axes(pose.origin, null);
        const loc = try w.tx.create("IfcCartesianPoint", .{pose.origin});
        const z = try w.tx.create("IfcDirection", .{pose.z});
        const x = try w.tx.create("IfcDirection", .{pose.x});
        return w.tx.create("IfcAxis2Placement3D", .{ loc, z, x });
    }
    fn closed(w: *Writer, p: Part) !Id {
        const pts = try w.a.alloc(Id, p.outline.len + 1);
        for (p.outline, 0..) |pt, i| pts[i] = try w.tx.create("IfcCartesianPoint", .{pt});
        pts[p.outline.len] = pts[0];
        const loop = try w.tx.create("IfcPolyline", .{pts});
        return w.tx.create("IfcArbitraryClosedProfileDef", .{ .AREA, null, loop });
    }
    fn definition(w: *Writer, def: Definition) !void {
        const p = def.part;
        const profile = switch (p.role) {
            .mullion, .brace, .post, .rafter, .member => switch (p.section) {
                .rectangle => try w.tx.create("IfcRectangleProfileDef", .{ .AREA, null, null, p.width, p.depth }),
                .circle => try w.tx.create("IfcCircleProfileDef", .{ .AREA, null, null, p.width / 2 }),
                .polygon => try w.closed(p),
                .rhs => try w.tx.create("IfcRectangleHollowProfileDef", .{ .AREA, null, null, p.width, p.depth, p.extra, null, null }),
                .chs => try w.tx.create("IfcCircleHollowProfileDef", .{ .AREA, null, null, p.width / 2, p.extra }),
                .tee => try w.tx.create("IfcTShapeProfileDef", .{ .AREA, null, null, p.depth, p.width, p.extra, p.flange, null, null, null, null, null }),
            },
            .washer => try w.tx.create("IfcCircleHollowProfileDef", .{ .AREA, null, null, p.width / 2, p.depth }),
            .nut => try w.nut(p),
            .bolt => try w.tx.create("IfcCircleProfileDef", .{ .AREA, null, null, p.width / 2 }),
        };
        var solids: List(Id) = .empty;
        const placement = try w.axes3(p.pose);
        const solid = if (p.radius == 0) try w.tx.create("IfcExtrudedAreaSolid", .{ profile, placement, w.up, p.height }) else blk: {
            const centre = try w.tx.create("IfcCartesianPoint", .{XYZ{ 0, -p.radius, 0 }});
            const axis = try w.tx.create("IfcDirection", .{XYZ{ if (p.radius > 0) 1 else -1, 0, 0 }});
            const revolve = try w.tx.create("IfcAxis1Placement", .{ centre, axis });
            break :blk try w.tx.create("IfcRevolvedAreaSolid", .{ profile, placement, revolve, p.radians });
        };
        try solids.append(w.a, solid);
        if (p.role == .bolt) {
            const head = try w.tx.create("IfcCircleProfileDef", .{ .AREA, null, null, p.depth / 2 });
            try solids.append(w.a, try w.extrude(head, .{ 0, 0, -p.extra }, p.extra));
        }
        for (solids.items) |item| _ = try w.styled(item, p.material);
        const rep = try w.tx.create("IfcShapeRepresentation", .{ w.context, "Body", "SweptSolid", solids.items });
        const map = try w.tx.create("IfcRepresentationMap", .{ w.origin, rep });
        const path: Path = &.{ "definitions", p.code };
        const type_id = guid(w.ns, "part_type", path);
        const element_type: ?Text = if (p.role == .washer or p.role == .nut) @tagName(p.role) else null;
        const kind: ifc.Value = .{ .enumeration = if (p.role == .bolt) "BOLT" else "USERDEFINED" };
        const diameter: ?f64 = if (p.role == .bolt) p.width else null;
        const length: ?f64 = if (p.role == .bolt) p.height else null;
        const spec = if (p.member())
            try w.tx.create("IfcMemberType", .{ type_id, null, p.code, null, null, null, .{map}, null, null, ifc.Value{ .enumeration = switch (p.role) {
                .mullion => "MULLION",
                .brace => "BRACE",
                .rafter => "RAFTER",
                .post => "POST",
                else => "MEMBER",
            } } })
        else
            try w.tx.create("IfcMechanicalFastenerType", .{ type_id, null, p.code, null, null, null, .{map}, null, element_type, kind, diameter, length });
        try w.assign(spec, path, p.material, null, null);
        const members = try w.a.alloc(Id, def.instances.items.len);
        for (def.instances.items, members) |item, *entity| {
            const mapped = try w.tx.create("IfcMappedItem", .{ map, w.transform });
            const body = try w.shape("MappedRepresentation", &.{mapped});
            const store = w.storey(item.storey);
            var local = item.pose;
            local.origin[2] -= store.level.elevation;
            const place_id = try w.tx.create("IfcLocalPlacement", .{ store.base, try w.axes3(local) });
            const name = try displayName(w.a, item.path);
            entity.* = if (p.member())
                try w.tx.create("IfcMember", .{ guid(w.ns, "member", item.path), null, name, null, null, place_id, body, null, null })
            else
                try w.tx.create("IfcMechanicalFastener", .{ guid(w.ns, "fastener", item.path), null, name, null, element_type, place_id, body, null, diameter, length, kind });
            try store.contained.append(w.a, entity.*);
        }
        _ = try w.tx.create("IfcRelDefinesByType", .{ guid(w.ns, "assigned_type", path), null, null, null, members, spec });
    }
};

pub fn write(gpa: Alloc, arena: Alloc, root: Value, project: Text, identity: Text, output: Text) !void {
    _ = gpa;
    const model = try author(arena, root, project, identity);
    defer model.close();
    try model.save(output);
}
pub fn author(arena: Alloc, root: Value, project: Text, identity: Text) !ifc.Model {
    const assembly = try model_api.resolve(arena, root);
    const model = try ifc.Model.create(arena, .IFC4, "2026-01-01T00:00:00Z");
    errdefer model.close();
    const declared = assembly.levels.items;
    if (assembly.shells.items.len != 0) for (declared, 0..) |l, i| {
        if (values.eq(l.name, assembly.shells.items[0].lower.name)) {
            std.mem.swap(values.Level, &declared[0], &declared[i]);
            break;
        }
    };
    const ground = declared[0].name;
    const seeds = [7][16]u8{
        seed(identity, "project", &.{}),                 seed(identity, "site", &.{}),              seed(identity, "building", &.{}),
        seed(identity, "level", &.{ "levels", ground }), seed(identity, "aggregate_project", &.{}), seed(identity, "aggregate_site", &.{}),
        seed(identity, "aggregate_building", &.{}),
    };
    const ids = try model.bootstrap(.{ .project_name = project, .site = "Site", .building = project, .storey = ground, .flags = ifc.c.SLOPIFC_EDIT_CREATE_RANDOM_BYTES, .random_bytes = std.mem.asBytes(&seeds) });
    const base = try model.get(.ref, ids.storey, "ObjectPlacement");
    const tx = try model.begin();
    const zero = try tx.create("IfcCartesianPoint", .{.{ 0.0, 0.0, 0.0 }});
    var w = Writer{ .axis_context = ids.axis_context, .materials = .{ .a = arena, .tx = tx, .context = ids.model_context }, .a = arena, .tx = tx, .ns = identity, .levels = try arena.alloc(Storey, declared.len), .context = ids.body_context, .base = base, .origin = try tx.create("IfcAxis2Placement3D", .{ zero, null, null }), .up = try tx.create("IfcDirection", .{.{ 0.0, 0.0, 1.0 }}), .transform = try tx.create("IfcCartesianTransformationOperator3D", .{ null, null, zero, 1.0, null }) };
    const building = try model.get(.ref, ids.building, "ObjectPlacement");
    const storeys = try arena.alloc(Id, declared.len);
    w.levels[0] = .{ .id = ids.storey, .base = base, .level = declared[0] };
    storeys[0] = ids.storey;
    for (declared[1..], 1..) |l, i| {
        const placement = try w.place(building, .{ 0, 0, l.elevation }, null);
        storeys[i] = try tx.create("IfcBuildingStorey", .{ guid(identity, "level", &.{ "levels", l.name }), null, l.name, null, null, placement, null, null, .ELEMENT, l.elevation });
        w.levels[i] = .{ .id = storeys[i], .level = l, .base = placement };
    }
    if (declared.len > 1 or declared[0].elevation != 0) {
        try tx.set(base, 1, try w.axes(.{ 0, 0, declared[0].elevation }, null));
        try tx.set(ids.storey, 9, declared[0].elevation);
        const relation = try model.byGuid(&guid(identity, "aggregate_building", &.{}));
        try tx.set(relation, 5, storeys);
    }
    for (assembly.shells.items) |block| try w.deck(block);
    for (assembly.defs.items) |def| try w.definition(def);
    for (assembly.walls.items) |host| try w.wall(host);
    for (w.levels) |s| if (s.contained.items.len > 0) {
        _ = try tx.create("IfcRelContainedInSpatialStructure", .{ guid(identity, "containment", &.{ "levels", s.level.name }), null, null, null, s.contained.items, s.id });
    };
    try tx.publish();
    return model;
}

test "component IDs use framed path segments" {
    const id = guid("plot-1", "member", &.{ "objects", "left" });
    try std.testing.expectEqualStrings("1cnFbxxCasCeVHN4kG4lJo", &id);
    try std.testing.expect(!std.mem.eql(u8, &id, &guid("plot-1", "member", &.{"objects/left"})));
    try std.testing.expect(!std.mem.eql(u8, &id, &guid("plot-2", "member", &.{ "objects", "left" })));
    const opening = guid("plot-1", "opening", &.{ "objects", "front", "W01" });
    const window = guid("plot-1", "filling", &.{ "objects", "front", "W01" });
    try std.testing.expect(!std.mem.eql(u8, &opening, &window));
}
