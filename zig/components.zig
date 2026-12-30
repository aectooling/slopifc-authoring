//! Native lowering for reusable parts and casements. Validate all placements
//! before emitting a transaction, so check and build accept the same model.
const std = @import("std");
const ifc = @import("slopifc");
const values = @import("value.zig");
const Value = values.Value;
const model_api = @import("assembly.zig");
const Product = model_api.Product;
const f = @import("frames.zig");
const Frame = f.Frame;
const g = @import("geometry.zig");
const plan = @import("plan.zig");
const eq = values.eq;
const kinds = @import("kinds.zig");
const Definition = model_api.Definition;
const Snapshot = @import("rebuild.zig").Snapshot;
pub const check = model_api.check;

const materials_api = @import("material.zig");
const Alloc = std.mem.Allocator;
const Text = []const u8;
const Path = []const Text;
const XYZ = [3]f64;
const Id = u64;
const List = std.ArrayList;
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
const displayName = @import("diagnostic.zig").displayName;
/// What holds products: a storey, a building or the site, with its place in the model.
const Holder = struct { storeys: []const usize = &.{}, level: Text = "", pose: Frame = .{}, gid: [22]u8, id: Id, base: Id, contained: List(Id) = .empty, spaces: List(Id) = .empty };

// All component and material entities share one sequence. Check the predicted
// references at every block boundary before publishing the transaction.
pub const Batch = struct {
    tx: ifc.Transaction,
    rows: ifc.Rows,
    next: Id,
    snapshot: ?*Snapshot = null,

    fn flush(b: *Batch) !void {
        if (b.rows.list.items.len == 0) return;
        if (b.snapshot) |snapshot| {
            if (snapshot.record(b.next, b.rows.list.items)) {
                b.next += b.rows.list.items.len;
                b.rows.clear();
                return;
            } else |_| {
                // The snapshot is optional. Flush already encoded blocks in
                // order, then stream the rest of this build normally.
                try snapshot.send(b.tx);
                snapshot.deinit();
                b.snapshot = null;
            }
        }
        const ids = try b.rows.send(b.tx);
        for (ids, 0..) |id, i| if (id != b.next + i) return error.UnexpectedEntityId;
        b.next += ids.len;
    }
    fn last(b: *Batch) !Id {
        const id = b.next + b.rows.list.items.len - 1;
        if (b.rows.list.items.len == 4096) try b.flush();
        return id;
    }
    pub fn create(b: *Batch, class: Text, attributes: anytype) !Id {
        try b.rows.add(class, attributes);
        return b.last();
    }
    fn createNamed(b: *Batch, names: *ifc.Names, class: Text, attributes: anytype) !Id {
        try b.rows.addNamed(names, class, attributes);
        return b.last();
    }
};

const Writer = struct {
    tx: *Batch,
    a: Alloc,
    ns: Text,
    holders: List(Holder) = .empty,
    /// The holder of each building. Null is what stands in none.
    bases: std.AutoHashMapUnmanaged(?*model_api.Building, usize) = .empty,
    names: ifc.Names = .{ .schema = .IFC4 },
    emitted: std.AutoHashMapUnmanaged(*Product, Entity) = .empty,
    types: std.AutoArrayHashMapUnmanaged(*Definition, Type) = .empty,
    profiles: std.StringHashMapUnmanaged(Id) = .empty,

    context: Id,
    up: Id,
    origin: Id,
    transform: Id,
    axis_context: Id,
    materials: @import("material_ifc.zig").Writer,
    stacks: std.StringHashMapUnmanaged(Id) = .empty,
    project: Id = 0,
    title: Text = "",
    /// With stages every product says whether it is new, existing, temporary or to be demolished.
    staged: bool = false,
    statuses: Id = 0,

    const Entity = struct { id: Id, loc: Id, gid: [22]u8 };
    const Type = struct { gid: [22]u8, id: Id, map: Id, members: List(Id) = .empty };
    fn holder(w: *Writer, p: *const Product) *Holder {
        const own = &w.holders.items[w.bases.get(p.building).?];
        if (p.level) |key| for (own.storeys) |i| if (eq(w.holders.items[i].level, key)) return &w.holders.items[i];
        return own;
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

    // Relationships are keyed by their role and the GlobalId of their owner.
    // No segment of a user path has a reserved meaning.
    fn assign(w: *Writer, id: Id, owner: [22]u8, material: ?materials_api.Material, stack: ?@import("layers.zig").Stack, right: ?f64) !void {
        const target = if (stack) |s| blk: {
            const set = try w.stackId(s);
            // A wall placement runs along its drawn line. Slab placement is
            // on the underside. Both build in the positive local direction.
            break :blk if (right) |y|
                try w.tx.create("IfcMaterialLayerSetUsage", .{ set, .AXIS2, .POSITIVE, y, null })
            else
                try w.tx.create("IfcMaterialLayerSetUsage", .{ set, .AXIS3, .POSITIVE, 0.0, null });
        } else if (material) |m| try w.materials.materialOf(m) else return;
        _ = try w.tx.create("IfcRelAssociatesMaterial", .{ guid(w.ns, "material", &.{&owner}), null, null, null, .{id}, target });
    }

    fn styled(w: *Writer, solid: Id, material: ?materials_api.Material) !Id {
        if (material) |m| if (m.appearance) |appearance| try w.materials.style(solid, appearance);
        return solid;
    }

    fn axes(w: *Writer, pose: Frame) !Id {
        if (std.meta.eql(pose, Frame{})) return w.origin;
        const loc = try w.tx.create("IfcCartesianPoint", .{pose.origin});
        const z = try w.tx.create("IfcDirection", .{pose.z});
        const x = try w.tx.create("IfcDirection", .{pose.x});
        return w.tx.create("IfcAxis2Placement3D", .{ loc, z, x });
    }
    fn place(w: *Writer, parent: Id, pose: Frame) !Id {
        return w.tx.create("IfcLocalPlacement", .{ parent, try w.axes(pose) });
    }
    fn curve(w: *Writer, ring: plan.Ring, close: bool) !Id {
        const ids = try w.a.alloc(Id, ring.len + @as(usize, @intFromBool(close)));
        for (ring, 0..) |p, i| ids[i] = try w.tx.create("IfcCartesianPoint", .{p});
        if (close) ids[ring.len] = ids[0];
        return w.tx.create("IfcPolyline", .{ids});
    }
    fn profile(w: *Writer, s: g.Section) !Id {
        // Resolution has already checked that a stock name has one section,
        // even when several finished lengths use it.
        const name = s.stock orelse return w.writeProfile(s);
        const entry = try w.profiles.getOrPut(w.a, name);
        if (!entry.found_existing) entry.value_ptr.* = try w.writeProfile(s);
        return entry.value_ptr.*;
    }
    fn writeProfile(w: *Writer, s: g.Section) !Id {
        switch (s.kind) {
            .rectangle => return w.tx.create("IfcRectangleProfileDef", .{ .AREA, s.stock, try w.sectionAt(s.at), s.width, s.depth }),
            .circle => return w.tx.create("IfcCircleProfileDef", .{ .AREA, s.stock, try w.sectionAt(s.at), s.width / 2 }),
            .chs => return w.tx.create("IfcCircleHollowProfileDef", .{ .AREA, s.stock, try w.sectionAt(s.at), s.width / 2, s.wall }),
            .profile => {},
        }
        const outer = try w.curve(s.outer, true);
        if (s.holes.len == 0) return w.tx.create("IfcArbitraryClosedProfileDef", .{ .AREA, s.stock, outer });
        const holes = try w.a.alloc(Id, s.holes.len);
        for (holes, s.holes) |*id, h| id.* = switch (h) {
            .ring => |r| try w.curve(r, true),
            .circle => |c| blk: {
                const origin = try w.tx.create("IfcCartesianPoint", .{c.at});
                const axis = try w.tx.create("IfcAxis2Placement2D", .{ origin, null });
                break :blk try w.tx.create("IfcCircle", .{ axis, c.radius });
            },
        };
        return w.tx.create("IfcArbitraryProfileDefWithVoids", .{ .AREA, s.stock, outer, holes });
    }
    /// Where a section that is not on the origin has its centre.
    fn sectionAt(w: *Writer, at: plan.Point) !?Id {
        if (at[0] == 0 and at[1] == 0) return null;
        return try w.tx.create("IfcAxis2Placement2D", .{ try w.tx.create("IfcCartesianPoint", .{at}), null });
    }
    /// Faces as they stand in the part: a face set has no placement of its own.
    fn faces(w: *Writer, m: g.Mesh, pose: Frame) !Id {
        const pts = try w.a.alloc(XYZ, m.points.len);
        for (pts, m.points) |*p, q| p.* = pose.pointAt(q);
        const points = try w.tx.create("IfcCartesianPointList3D", .{pts});
        var triangles = true;
        for (m.faces) |face| triangles = triangles and face.len == 1 and face[0].len == 3;
        if (triangles) {
            const index = try w.a.alloc([3]i64, m.faces.len);
            for (index, m.faces) |*t, face| for (t, face[0]) |*i, id| {
                i.* = id + 1;
            };
            return w.tx.create("IfcTriangulatedFaceSet", .{ points, null, true, index, null });
        }
        const ids = try w.a.alloc(Id, m.faces.len);
        for (ids, m.faces) |*id, face| {
            const loops = try w.a.alloc([]i64, face.len);
            for (loops, face) |*loop, from| {
                loop.* = try w.a.alloc(i64, from.len);
                for (loop.*, from) |*i, n| i.* = n + 1;
            }
            id.* = if (face.len == 1) try w.tx.create("IfcIndexedPolygonalFace", .{loops[0]}) else try w.tx.create("IfcIndexedPolygonalFaceWithVoids", .{ loops[0], loops[1..] });
        }
        return w.tx.create("IfcPolygonalFaceSet", .{ points, true, ids, null });
    }
    fn bodyItem(w: *Writer, s: g.Solid) anyerror!Id {
        var id = try w.whole(s);
        for (s.cuts) |cut| {
            var tool = cut;
            tool.pose = s.pose.compose(cut.pose);
            id = try w.tx.create("IfcBooleanResult", .{ .DIFFERENCE, id, try w.bodyItem(tool) });
        }
        return id;
    }
    fn whole(w: *Writer, s: g.Solid) !Id {
        if (s.mesh) |m| return w.faces(m, s.pose);
        if (s.turn != 0) {
            // The section's Y is the axis, which is the solid's Z.
            const placement = try w.axes(s.pose.compose(.{ .z = .{ 0, -1, 0 } }));
            const axis = try w.tx.create("IfcAxis1Placement", .{ try w.tx.create("IfcCartesianPoint", .{XYZ{ 0, 0, 0 }}), try w.tx.create("IfcDirection", .{XYZ{ 0, 1, 0 }}) });
            return w.tx.create("IfcRevolvedAreaSolid", .{ try w.profile(s.section), placement, axis, s.turn });
        }
        if (s.section.round() and (s.line.len > 0 or (s.radius != 0 and s.section.at[0] == 0 and s.section.at[1] == 0))) {
            const radius = s.section.width / 2;
            const inner: ?f64 = if (s.section.wall > 0) radius - s.section.wall else null;
            if (s.line.len > 0) {
                const points = try w.a.alloc(Id, s.line.len);
                for (s.line, points) |p, *id| id.* = try w.tx.create("IfcCartesianPoint", .{s.pose.pointAt(p)});
                const line = try w.tx.create("IfcPolyline", .{points});
                return w.tx.create("IfcSweptDiskSolidPolygonal", .{ line, radius, inner, null, null, null });
            }
            var pts: [3]XYZ = undefined;
            for (&pts, [_]f64{ 0, s.radians / 2, s.radians }) |*p, t| p.* = s.pose.pointAt(.{ 0, s.radius * (@cos(t) - 1), @abs(s.radius) * @sin(t) });
            const points = try w.tx.create("IfcCartesianPointList3D", .{pts});
            const arc = try w.tx.create("IfcIndexedPolyCurve", .{ points, .{ifc.typed("IFCARCINDEX", .{ 1, 2, 3 })}, false });
            return w.tx.create("IfcSweptDiskSolid", .{ arc, radius, inner, null, null });
        }
        const section = try w.profile(s.section);
        const placement = try w.axes(s.pose);
        if (s.radius != 0) {
            const centre = try w.tx.create("IfcCartesianPoint", .{XYZ{ 0, -s.radius, 0 }});
            const axis = try w.tx.create("IfcDirection", .{XYZ{ if (s.radius > 0) 1 else -1, 0, 0 }});
            const revolve = try w.tx.create("IfcAxis1Placement", .{ centre, axis });
            return w.tx.create("IfcRevolvedAreaSolid", .{ section, placement, revolve, s.radians });
        }
        const dir = if (std.meta.eql(s.direction, f.Z)) w.up else try w.tx.create("IfcDirection", .{s.direction});
        return w.tx.create("IfcExtrudedAreaSolid", .{ section, placement, dir, s.depth });
    }
    fn shape(w: *Writer, kind: Text, items: []const Id, axis: ?f64) !Id {
        const body = try w.tx.create("IfcShapeRepresentation", .{ w.context, "Body", kind, items });
        if (axis) |length| {
            const line = try w.curve(&.{ .{ 0, 0 }, .{ length, 0 } }, false);
            const rep = try w.tx.create("IfcShapeRepresentation", .{ w.axis_context, "Axis", "Curve2D", .{line} });
            return w.tx.create("IfcProductDefinitionShape", .{ null, null, .{ rep, body } });
        }
        return w.tx.create("IfcProductDefinitionShape", .{ null, null, .{body} });
    }
    fn mapped(w: *Writer, def: *Definition) !Id {
        const entry = try w.types.getOrPut(w.a, def);
        if (!entry.found_existing) {
            const items = try w.a.alloc(Id, def.body.len);
            var cut = false;
            var faced = false;
            var swept = false;
            var disk = false;
            for (def.body) |s| {
                if (s.cuts.len > 0) cut = true else if (s.mesh != null) faced = true else swept = true;
                disk = disk or s.line.len > 0 or (s.radius != 0 and s.section.round());
            }
            // Only the two broad types admit a mix, and they take a difference as an IfcCsgSolid.
            const mixed = @as(u8, @intFromBool(cut)) + @intFromBool(faced) + @intFromBool(swept) > 1;
            const kind: Text = if (mixed) (if (faced) "SurfaceOrSolidModel" else "SolidModel") else if (cut) "CSG" else if (faced) "Tessellation" else if (disk) "AdvancedSweptSolid" else "SweptSolid";
            for (def.body, items) |s, *id| {
                const item = try w.bodyItem(s);
                id.* = try w.styled(if (mixed and s.cuts.len > 0) try w.tx.create("IfcCsgSolid", .{item}) else item, def.material);
            }
            const rep = try w.tx.create("IfcShapeRepresentation", .{ w.context, "Body", kind, items });
            const map = try w.tx.create("IfcRepresentationMap", .{ w.origin, rep });
            const class = try std.mem.concat(w.a, u8, &.{ def.class, "Type" });
            const gid = guid(w.ns, class, &.{ "definitions", def.key });
            const id = try w.tx.createNamed(&w.names, class, .{
                .GlobalId = gid,
                .Name = def.code orelse def.class,
                .RepresentationMaps = .{map},
                .ElementType = def.role.custom,
                .PredefinedType = if (eq(def.class, "IfcCivilElement")) ifc.Value.omitted else ifc.Value{ .enumeration = def.role.predefined },
                .AssemblyPlace = if (eq(def.class, "IfcFurniture")) ifc.Value{ .enumeration = "NOTDEFINED" } else ifc.Value.omitted,
                .NominalDiameter = def.nominal_diameter,
                .NominalLength = if (eq(def.class, "IfcMechanicalFastener")) def.nominal_length else null,
                .BarLength = if (eq(def.class, "IfcReinforcingBar")) def.nominal_length else null,
            });
            try w.assign(id, gid, def.material, null, null);
            entry.value_ptr.* = .{ .gid = gid, .id = id, .map = map };
        }
        const item = try w.tx.create("IfcMappedItem", .{ entry.value_ptr.map, w.transform });
        return w.shape("MappedRepresentation", &.{item}, null);
    }
    fn hostShape(w: *Writer, h: *model_api.Host, z: f64) !Id {
        const stack = h.section.layers;
        const items = try w.a.alloc(Id, if (stack) |st| st.items.len else 1);
        var y: f64 = if (h.wall) |wall| wall.right else 0;
        var offset: f64 = 0;
        var clips: List(Id) = .empty;
        for ([_]@import("roof.zig").Limit{ h.from, h.to }) |limit| for (limit.panels.items) |panel| {
            if (!try plan.overlaps(w.a, h.ring, panel.ring)) continue;
            const pose = try Frame.basis(f.sub(panel.origin, .{ 0, 0, z }), panel.normal, f.X);
            const plane = try w.tx.create("IfcPlane", .{try w.axes(pose)});
            const boundary = try w.curve(panel.ring, true);
            try clips.append(w.a, try w.tx.create("IfcPolygonalBoundedHalfSpace", .{ plane, panel.base, w.origin, boundary }));
        };
        for (items, 0..) |*item, i| {
            const t = if (stack) |st| st.items[i].thickness else h.section.thickness;
            const mat = if (stack) |st| st.items[i].material else h.section.material;
            const ring = if (h.wall) |wall| try wall.outline(w.a, y, t) else h.ring;
            const height = if (h.wall == null and stack != null) t else h.height;
            var id = try w.bodyItem(.{ .section = .{ .kind = .profile, .outer = ring }, .pose = .{ .origin = .{ 0, 0, offset } }, .depth = height });
            for (clips.items) |clip| id = try w.tx.create("IfcBooleanClippingResult", .{ .DIFFERENCE, id, clip });
            item.* = try w.styled(id, mat);
            y += t;
            if (h.wall == null) offset += t;
        }
        return w.shape(if (clips.items.len > 0) "Clipping" else "SweptSolid", items, if (h.wall) |wall| wall.length else null);
    }
    fn openingShape(w: *Writer, o: model_api.Opening) !Id {
        // A shaped opening is drawn in the wall's elevation and runs through its thickness.
        const s = if (o.section) |section| g.Solid{ .section = section, .pose = .{ .origin = .{ 0, o.depth / 2, 0 }, .z = .{ 0, -1, 0 } }, .depth = o.depth } else g.Solid{ .section = if (o.ring.len > 0) .{ .kind = .profile, .outer = o.ring } else .{ .kind = .rectangle, .width = o.width, .depth = o.depth }, .pose = .{ .origin = .{ o.width / 2, 0, 0 } }, .depth = o.height };
        return w.shape("SweptSolid", &.{try w.bodyItem(s)}, null);
    }
    fn product(w: *Writer, p: *Product) !void {
        const store = w.holder(p);
        const parent = p.parent orelse p.fill orelse if (p.opening) |o| o.host else null;
        const relative = if (parent) |q| q.pose else store.pose;
        const loc = try w.place(if (parent) |q| w.emitted.get(q).?.loc else store.base, relative.inverse().compose(p.pose));
        const shape_id = if (p.definition) |def| try w.mapped(def) else if (p.host) |h| try w.hostShape(h, p.pose.origin[2]) else if (p.opening) |o| try w.openingShape(o) else @as(Id, 0);
        const gid = guid(w.ns, p.class, p.path);
        const name = try displayName(w.a, p.path);
        const door = eq(p.class, "IfcDoor");
        const window = eq(p.class, "IfcWindow");
        const space = eq(p.class, "IfcSpace");
        const role = ifc.Value{ .enumeration = p.role.predefined };
        const predefined = ifc.Value{ .enumeration = if (door) "DOOR" else if (window) "WINDOW" else if (p.opening != null) "OPENING" else if (eq(p.class, "IfcWall")) "STANDARD" else if (p.host != null and !space) "FLOOR" else p.role.predefined };
        const fill = if (p.fill) |op| op.opening else null;
        const id = try w.tx.createNamed(&w.names, p.class, .{
            .GlobalId = gid,
            .Name = name,
            .Tag = if (p.joinery != null and p.mark().len != 0) p.mark() else @as(?Text, null),
            .ObjectType = p.role.custom,
            .ObjectPlacement = loc,
            .Representation = shape_id,
            .PredefinedType = if (eq(p.class, "IfcCivilElement")) .omitted else predefined,
            .OperationType = if (door) role else .omitted,
            .PartitioningType = if (window) role else .omitted,
            .UserDefinedOperationType = if (door) p.role.custom else null,
            .UserDefinedPartitioningType = if (window) p.role.custom else null,
            .OverallWidth = if ((door or window) and fill != null) fill.?.width else @as(?f64, null),
            .OverallHeight = if ((door or window) and fill != null) fill.?.height else @as(?f64, null),
            .NominalDiameter = if (p.definition) |def| def.nominal_diameter else null,
            .NominalLength = if (p.definition != null and eq(p.class, "IfcMechanicalFastener")) p.definition.?.nominal_length else null,
            .BarLength = if (p.definition != null and eq(p.class, "IfcReinforcingBar")) p.definition.?.nominal_length else null,
            .LongName = if (space) try g.label(p.source, "1") else @as(?Text, null),
            .CompositionType = if (space) ifc.Value{ .enumeration = "ELEMENT" } else ifc.Value.omitted,
        });
        try w.emitted.put(w.a, p, .{ .id = id, .loc = loc, .gid = gid });
        p.id = id;
        if (p.definition) |def| try w.types.getPtr(def).?.members.append(w.a, id);
        if (p.host) |h| try w.assign(id, gid, h.section.material, h.section.layers, if (h.wall) |wall| wall.right else null);
        if (p.opening) |o| {
            _ = try w.tx.create("IfcRelVoidsElement", .{ guid(w.ns, "voids", &.{&gid}), null, null, null, w.emitted.get(o.host).?.id, id });
        } else if (p.parent == null) {
            if (space) try store.spaces.append(w.a, id) else try store.contained.append(w.a, id);
        }
        if (p.fill) |o| _ = try w.tx.create("IfcRelFillsElement", .{ guid(w.ns, "fills", &.{&gid}), null, null, null, w.emitted.get(o).?.id, id });
        try w.quantitySets(gid, id, p.quantities);
        const status = if (w.staged and p.opening == null) try kinds.statusSet(w.a, p.class) else null;
        var stated = false;
        for (p.sets) |set| {
            const own = status != null and eq(status.?, set.name);
            stated = stated or own;
            const path: Path = &.{ &gid, set.name };
            const props = try w.a.alloc(Id, set.value.map.len + @intFromBool(own));
            for (props[0..set.value.map.len], set.value.map) |*prop, field| prop.* = try w.materials.custom(field);
            if (own) props[set.value.map.len] = try w.statusOf(p);
            const pset = try w.tx.create("IfcPropertySet", .{ guid(w.ns, "properties", path), null, set.name, null, props });
            _ = try w.tx.create("IfcRelDefinesByProperties", .{ guid(w.ns, "defines", path), null, null, null, .{id}, pset });
        }
        if (status) |set| if (!stated) {
            const path: Path = &.{ &gid, set };
            const pset = try w.tx.create("IfcPropertySet", .{ guid(w.ns, "properties", path), null, set, null, .{try w.statusOf(p)} });
            _ = try w.tx.create("IfcRelDefinesByProperties", .{ guid(w.ns, "defines", path), null, null, null, .{id}, pset });
        };
    }
    fn quantitySets(w: *Writer, owner: [22]u8, id: Id, rows: []const @import("quantities.zig").Row) !void {
        var at: usize = 0;
        while (at < rows.len) {
            const start = at;
            const name = rows[start].set;
            while (at < rows.len and eq(rows[at].set, name)) at += 1;
            const fields = try w.a.alloc(Id, at - start);
            for (fields, rows[start..at]) |*item, row| {
                item.* = try w.tx.create(row.class(), .{ row.name, @tagName(row.basis), null, row.value, null });
            }
            const path: Path = &.{ &owner, name };
            const method: ?Text = if (std.mem.startsWith(u8, name, "Qto_") and std.mem.endsWith(u8, name, "BaseQuantities")) "BaseQuantities" else null;
            const set = try w.tx.create("IfcElementQuantity", .{ guid(w.ns, "quantities", path), null, name, null, method, fields });
            _ = try w.tx.create("IfcRelDefinesByProperties", .{ guid(w.ns, "defines quantities", path), null, null, null, .{id}, set });
        }
    }
    fn statusOf(w: *Writer, p: *const Product) !Id {
        const words = [_]Text{ "NEW", "EXISTING", "DEMOLISH", "TEMPORARY", "OTHER", "NOTKNOWN", "UNSET" };
        if (w.statuses == 0) {
            var labels: [words.len]@TypeOf(ifc.typed("IFCLABEL", @as(Text, ""))) = undefined;
            for (&labels, words) |*label, word| label.* = ifc.typed("IFCLABEL", word);
            w.statuses = try w.tx.create("IfcPropertyEnumeration", .{ "PEnum_ElementStatus", labels, null });
        }
        const word = @tagName(p.stageStatus());
        return w.tx.create("IfcPropertyEnumeratedValue", .{ "Status", null, .{ifc.typed("IFCLABEL", word)}, w.statuses });
    }
    /// Ports, systems, stages and the revision follow everything else, so a model without them is written as before.
    fn information(w: *Writer, m: model_api.Assembly) !void {
        var ports: std.AutoArrayHashMapUnmanaged(*Product, List(Id)) = .empty;
        for (m.links.items) |l| {
            const ends = [_]*Product{ l.from, l.to };
            var ids: [2]Id = undefined;
            const kind = ifc.Value{ .enumeration = switch (l.medium) {
                .any => "NOTDEFINED",
                .duct => "DUCT",
                .pipe => "PIPE",
                .cable => "CABLE",
                .carrier => "CABLECARRIER",
            } };
            const a = w.emitted.get(l.from).?;
            const b = w.emitted.get(l.to).?;
            for (ends, &ids, 0..) |p, *id, i| {
                const other = try ends[1 - i].name(w.a);
                id.* = try w.tx.createNamed(&w.names, "IfcDistributionPort", .{
                    .GlobalId = guid(w.ns, "port", &.{ &a.gid, &b.gid, if (i == 0) "out" else "in" }),
                    .Name = try std.fmt.allocPrint(w.a, "{s} {s}", .{ if (i == 0) "to" else "from", other }),
                    .FlowDirection = ifc.Value{ .enumeration = if (i == 0) "SOURCE" else "SINK" },
                    .PredefinedType = kind,
                });
                const slot = try ports.getOrPut(w.a, p);
                if (!slot.found_existing) slot.value_ptr.* = .empty;
                try slot.value_ptr.append(w.a, id.*);
            }
            _ = try w.tx.create("IfcRelConnectsPorts", .{ guid(w.ns, "feed", &.{ &a.gid, &b.gid }), null, null, null, ids[0], ids[1], null });
        }
        for (ports.keys(), ports.values()) |p, list| {
            const owner = w.emitted.get(p).?;
            _ = try w.tx.create("IfcRelNests", .{ guid(w.ns, "ports", &.{&owner.gid}), null, null, null, owner.id, list.items });
        }
        for (m.systems.values()) |s| {
            const id = try w.tx.createNamed(&w.names, "IfcDistributionSystem", .{ .GlobalId = guid(w.ns, "system", &.{s.name}), .Name = s.name, .ObjectType = s.role.custom, .PredefinedType = ifc.Value{ .enumeration = s.role.predefined } });
            const members = try w.a.alloc(Id, s.members.count());
            for (members, s.members.keys()) |*member, p| member.* = w.emitted.get(p).?.id;
            _ = try w.tx.create("IfcRelAssignsToGroup", .{ guid(w.ns, "system members", &.{s.name}), null, null, null, members, null, id });
        }
        if (m.stages.len > 0) {
            var begin: Text = created[0..10];
            for (m.stages) |s| if (s.start) |day| {
                begin = day;
                break;
            };
            const schedule = try w.tx.createNamed(&w.names, "IfcWorkSchedule", .{ .GlobalId = guid(w.ns, "stages", &.{}), .Name = "Stages", .CreationDate = @as(Text, created[0..19]), .StartTime = try moment(w.a, begin), .PredefinedType = .PLANNED });
            _ = try w.tx.create("IfcRelDeclares", .{ guid(w.ns, "declares stages", &.{}), null, null, null, w.project, .{schedule} });
            const tasks = try w.a.alloc(Id, m.stages.len);
            for (m.stages, tasks, 0..) |s, *task, i| {
                const timed = s.days != null or s.start != null or s.finish != null;
                const time: ?Id = if (timed) try w.tx.createNamed(&w.names, "IfcTaskTime", .{
                    .ScheduleDuration = if (s.days) |days| try std.fmt.allocPrint(w.a, "P{d}D", .{days}) else @as(?Text, null),
                    .ScheduleStart = if (s.start) |day| try moment(w.a, day) else @as(?Text, null),
                    .ScheduleFinish = if (s.finish) |day| try moment(w.a, day) else @as(?Text, null),
                }) else null;
                const builds = s.built.items.len > 0;
                const removes = s.removed.items.len > 0;
                task.* = try w.tx.createNamed(&w.names, "IfcTask", .{
                    .GlobalId = guid(w.ns, "stage", &.{s.name}),
                    .Name = s.name,
                    .Identification = try std.fmt.allocPrint(w.a, "{d}", .{i + 1}),
                    .IsMilestone = !builds and !removes and s.days == null,
                    .TaskTime = time,
                    .PredefinedType = ifc.Value{ .enumeration = if (builds and removes) "RENOVATION" else if (builds) "CONSTRUCTION" else if (removes) "DEMOLITION" else "NOTDEFINED" },
                });
                for (s.built.items) |p| {
                    const made = w.emitted.get(p).?;
                    _ = try w.tx.create("IfcRelAssignsToProduct", .{ guid(w.ns, "built", &.{&made.gid}), null, null, null, .{task.*}, null, made.id });
                }
                if (removes) {
                    const gone = try w.a.alloc(Id, s.removed.items.len);
                    for (gone, s.removed.items) |*id, p| id.* = w.emitted.get(p).?.id;
                    _ = try w.tx.create("IfcRelAssignsToProcess", .{ guid(w.ns, "removed", &.{s.name}), null, null, null, gone, null, task.*, null });
                }
                if (i > 0) _ = try w.tx.create("IfcRelSequence", .{ guid(w.ns, "then", &.{ m.stages[i - 1].name, s.name }), null, null, null, tasks[i - 1], task.*, null, .FINISH_START, null });
            }
            _ = try w.tx.create("IfcRelAssignsToControl", .{ guid(w.ns, "staged", &.{}), null, null, null, tasks, null, schedule });
        }
        if (m.revision) |r| {
            const name = w.title;
            const doc = try w.tx.createNamed(&w.names, "IfcDocumentInformation", .{ .Identification = name, .Name = name, .Description = r.reason, .Revision = r.label, .LastRevisionTime = if (r.date) |day| try moment(w.a, day) else @as(?Text, null) });
            _ = try w.tx.create("IfcRelAssociatesDocument", .{ guid(w.ns, "revision", &.{}), null, null, null, .{w.project}, doc });
        }
    }
    const created = "2026-01-01T00:00:00Z";
    fn moment(a: Alloc, day: Text) !Text {
        return std.fmt.allocPrint(a, "{s}T00:00:00", .{day});
    }
    fn aggregate(w: *Writer, owner: [22]u8, id: Id, children: []const Id) !void {
        if (children.len > 0) _ = try w.tx.create("IfcRelAggregates", .{ guid(w.ns, "aggregate", &.{&owner}), null, null, null, id, children });
    }
    fn end(index: ?usize) ifc.Value {
        return .{ .enumeration = if (index) |i| if (i == 0) "ATSTART" else "ATEND" else "ATPATH" };
    }
    fn writeModel(w: *Writer, m: model_api.Assembly) !void {
        for (m.products.items) |p| try w.product(p);
        for (m.products.items) |p| {
            if (p.children.items.len == 0) continue;
            const children = try w.a.alloc(Id, p.children.items.len);
            for (children, p.children.items) |*id, q| id.* = w.emitted.get(q).?.id;
            const parent = w.emitted.get(p).?;
            try w.aggregate(parent.gid, parent.id, children);
        }
        for (m.joins.items) |j| {
            const a = w.emitted.get(j.a).?;
            const b = w.emitted.get(j.b).?;
            _ = try w.tx.create("IfcRelConnectsPathElements", .{ guid(w.ns, "join", &.{ &a.gid, &b.gid }), null, null, null, null, a.id, b.id, .{}, .{}, end(j.second), end(j.first) });
        }
        for (w.types.values()) |t| {
            _ = try w.tx.create("IfcRelDefinesByType", .{ guid(w.ns, "assigned_type", &.{&t.gid}), null, null, null, t.members.items, t.id });
        }
        // The parent carries the catalogue type. Geometry stays on its
        // individually typed leaf, frame and pane occurrences.
        for (m.joinery.values()) |t| {
            const sample = t.members.items[0];
            const door = eq(sample.class, "IfcDoor");
            const class: Text = if (door) "IfcDoorType" else "IfcWindowType";
            const gid = guid(w.ns, class, &.{ "joinery", t.code });
            const role = ifc.Value{ .enumeration = sample.role.predefined };
            const id = try w.tx.createNamed(&w.names, class, .{
                .GlobalId = gid,
                .Name = t.code,
                .PredefinedType = ifc.Value{ .enumeration = if (door) "DOOR" else "WINDOW" },
                .OperationType = if (door) role else .omitted,
                .PartitioningType = if (door) .omitted else role,
                .UserDefinedOperationType = if (door) sample.role.custom else null,
                .UserDefinedPartitioningType = if (door) null else sample.role.custom,
            });
            const members = try w.a.alloc(Id, t.members.items.len);
            for (members, t.members.items) |*member, product_item| member.* = product_item.id;
            _ = try w.tx.create("IfcRelDefinesByType", .{ guid(w.ns, "assigned_type", &.{&gid}), null, null, null, members, id });
        }
        for (w.holders.items) |s| {
            if (s.contained.items.len > 0) _ = try w.tx.create("IfcRelContainedInSpatialStructure", .{ guid(w.ns, "containment", &.{&s.gid}), null, null, null, s.contained.items, s.id });
            if (s.spaces.items.len > 0) _ = try w.tx.create("IfcRelAggregates", .{ guid(w.ns, "spaces", &.{&s.gid}), null, null, null, s.id, s.spaces.items });
        }
        try w.information(m);
    }
};
pub fn write(arena: Alloc, root: Value, project: Text, identity: Text, output: Text) !void {
    const model = try author(arena, root, project, identity);
    defer model.close();
    try model.save(output);
}
pub fn author(a: Alloc, root: Value, project: Text, identity: Text) !ifc.Model {
    return emit(a, try model_api.resolve(a, root), project, identity);
}
pub fn emit(a: Alloc, m: model_api.Assembly, project: Text, identity: Text) !ifc.Model {
    return emitWith(a, m, project, identity, null);
}
pub fn emitWith(a: Alloc, m: model_api.Assembly, project: Text, identity: Text, snapshot: ?*Snapshot) !ifc.Model {
    const model = try ifc.Model.create(a, .IFC4, Writer.created);
    errdefer model.close();
    const bytes = seed(identity, "project", &.{});
    const ids = try model.bootstrap(.{ .project_name = project, .flags = ifc.c.SLOPIFC_EDIT_CREATE_RANDOM_BYTES, .random_bytes = &bytes });
    const transaction = try model.begin();
    const zero = try transaction.create("IfcCartesianPoint", .{.{ 0.0, 0.0, 0.0 }});
    var batch = Batch{ .tx = transaction, .rows = .init(a), .next = zero + 1, .snapshot = snapshot };
    const tx = &batch;
    var w = Writer{ .axis_context = ids.axis_context, .materials = .{ .a = a, .tx = tx, .context = ids.model_context }, .a = a, .tx = tx, .ns = identity, .context = ids.body_context, .origin = try tx.create("IfcAxis2Placement3D", .{ zero, null, null }), .up = try tx.create("IfcDirection", .{.{ 0.0, 0.0, 1.0 }}), .transform = try tx.create("IfcCartesianTransformationOperator3D", .{ null, null, zero, 1.0, null }) };
    try w.emitted.ensureTotalCapacity(a, @intCast(m.products.items.len));
    w.project = ids.project;
    w.title = project;
    w.staged = m.stages.len > 0;
    const site_loc = try w.place(0, .{});
    const site_gid = guid(identity, "site", &.{});
    const site = try tx.createNamed(&w.names, "IfcSite", .{ .GlobalId = site_gid, .Name = "Site", .ObjectPlacement = site_loc, .CompositionType = .ELEMENT });
    // Without a building of its own, the model is one.
    var whole = model_api.Building{ .name = project, .path = &.{}, .pose = .{} };
    const declared = m.buildings.items.len > 0;
    const buildings: []const *model_api.Building = if (declared) m.buildings.items else &.{&whole};
    try w.bases.put(a, null, 0);
    if (declared) try w.holders.append(a, .{ .gid = site_gid, .id = site, .base = site_loc });
    const first = w.holders.items.len;
    const standing = try a.alloc(Id, buildings.len);
    for (buildings, standing) |b, *id| {
        const loc = try w.place(site_loc, b.pose);
        const gid = guid(identity, "building", b.path);
        id.* = try tx.createNamed(&w.names, "IfcBuilding", .{ .GlobalId = gid, .Name = b.name, .ObjectPlacement = loc, .CompositionType = .ELEMENT });
        if (declared) try w.bases.put(a, b, w.holders.items.len);
        try w.holders.append(a, .{ .pose = b.pose, .gid = gid, .id = id.*, .base = loc });
    }
    try w.aggregate(ifc.globalId(bytes), ids.project, &.{site});
    try w.aggregate(site_gid, site, standing);
    for (buildings, first..) |b, i| {
        const own = w.holders.items[i];
        var storeys: List(Id) = .empty;
        var places: List(usize) = .empty;
        for (m.levels.items) |l| {
            if (l.building != if (declared) b else null) continue;
            const rise = Frame{ .origin = .{ 0, 0, l.elevation } };
            const loc = try w.place(own.base, rise);
            const gid = guid(identity, "level", try std.mem.concat(a, Text, &.{ b.path, &.{ "levels", l.name } }));
            const id = try tx.create("IfcBuildingStorey", .{ gid, null, l.name, null, null, loc, null, null, .ELEMENT, l.elevation });
            try storeys.append(a, id);
            try places.append(a, w.holders.items.len);
            try w.holders.append(a, .{ .level = l.name, .pose = b.pose.compose(rise), .gid = gid, .id = id, .base = loc });
        }
        w.holders.items[i].storeys = places.items;
        try w.aggregate(own.gid, own.id, storeys.items);
        try w.quantitySets(own.gid, own.id, b.quantities);
        for (b.sets) |set| {
            const path: Path = &.{ &own.gid, set.name };
            const props = try a.alloc(Id, set.value.map.len);
            for (props, set.value.map) |*prop, field| prop.* = try w.materials.custom(field);
            const pset = try tx.create("IfcPropertySet", .{ guid(identity, "properties", path), null, set.name, null, props });
            _ = try tx.create("IfcRelDefinesByProperties", .{ guid(identity, "defines", path), null, null, null, .{own.id}, pset });
        }
    }
    try w.writeModel(m);
    try tx.flush();
    if (tx.snapshot) |s| {
        if (s.patch(a, project, identity)) |updated| {
            model.close();
            return updated;
        } else |_| {}
        try s.send(transaction);
    }
    try transaction.publish();
    return model;
}

test {
    _ = @import("quantity_test.zig");
}

test "connections, stages and a revision are written and wrong references are named" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const eval = @import("eval.zig");
    const entry = "works.slopifc";
    const good =
        \\pipe = (a, b) -> part(kind: :pipe_segment, body: sweep(circle(100mm), line(a, b)))
        \\head = part(kind: :fire_suppression_terminal, role: :sprinkler, body: extrude(circle(40mm), 100mm))
        \\duct = part(kind: :duct_segment, body: box(1m, 300mm, 300mm)) |> move(0m, 3m)
        \\ground = level("Ground", 0m)
        \\assemble(
        \\  pump: part(kind: :pump, body: box(1m, 1m, 1m, centred: true)) |> move(-500mm, 0m, -500mm),
        \\  main: pipe((0m, 0m, 0m), (6m, 0m, 0m)),
        \\  heads: repeat(3, i -> head |> move(1m + i * 2m, 0m, 50mm)),
        \\  duct: duct, far: pipe((9m, 0m, 0m), (10m, 0m, 0m)),
        \\  hut: walls(rect(4m, 3m), 200mm, from: ground, to: ground + 2.4m)
        \\    |> host(south: {door: opening(900mm, 2.1m, fill: part(kind: :plate, body: box(900mm, 40mm, 2.1m)) |> aggregate(:door)) |> at(2m)}) |> move(0m, 5m),
        \\  old: part(kind: :building_element_proxy, body: box(1m, 1m, 1m)) |> move(8m, 0m),
        \\  crane: part(kind: :transport_element, body: box(1m, 1m, 6m)) |> move(8m, 5m))
    ;
    const tail =
        \\
        \\  |> feed("pump", "main", "heads/*") |> system("Sprinklers", role: :fireprotection)
        \\  |> stages([stage("Enabling", built: "crane", removed: "old", days: 5, start: "2027-03-01"),
        \\    stage("Shell", built: "hut"), stage("Services", built: ["pump", "main", "heads"]),
        \\    stage("Handover", removed: "crane", finish: "2027-05-01")])
        \\  |> revision("B", reason: "Sprinklers added", date: "2027-02-10")
    ;
    var diag: eval.Diagnostic = .{};
    const raw = try eval.evaluateWithOverlays(a, std.testing.io, entry, &diag, &.{.{ .path = entry, .source = good ++ tail }});
    const model = try author(a, raw, "Works", "Works");
    defer model.close();
    const saved = try ifc.Model.openBytes(a, try model.bytes());
    defer saved.close();
    inline for (.{ .{ "IfcRelConnectsPorts", 4 }, .{ "IfcDistributionPort", 8 }, .{ "IfcRelNests", 5 }, .{ "IfcDistributionSystem", 1 }, .{ "IfcTask", 4 }, .{ "IfcRelSequence", 3 }, .{ "IfcWorkSchedule", 1 }, .{ "IfcRelAssignsToProcess", 2 }, .{ "IfcDocumentInformation", 1 } }) |row|
        try std.testing.expectEqual(row[1], (try saved.ofType(row[0])).len);
    // Four walls, the door and its leaf, the crane and the five services are built. The opening is not.
    try std.testing.expectEqual(4 + 2 + 1 + 5, (try saved.ofType("IfcRelAssignsToProduct")).len);
    // Every product but the opening states its status: twelve built, the old block and the duct and far pipe that were there before.
    try std.testing.expectEqual(4 + 2 + 1 + 5 + 3, (try saved.ofType("IfcPropertyEnumeratedValue")).len);
    const plain = try author(a, try eval.evaluateWithOverlays(a, std.testing.io, entry, &diag, &.{.{ .path = entry, .source = good }}), "Works", "Works");
    defer plain.close();
    inline for (.{ "IfcDistributionPort", "IfcTask", "IfcPropertyEnumeratedValue", "IfcDocumentInformation", "IfcDistributionSystem" }) |class|
        try std.testing.expectEqual(0, (try plain.ofType(class)).len);
    const cases = [_][2]Text{
        .{ "|> feed(\"pump\", \"mains\")", "feed: nothing is called mains" },
        .{ "|> feed(\"main\", \"heads/3\")", "feed: nothing is called heads/3" },
        .{ "|> feed(\"main\", \"heads\")", "feed: heads is a group of 3 products. Name one, such as heads/0" },
        .{ "|> feed(\"main\", \"hut/south\")", "feed: hut/south is an IfcWall. Only ducts, pipes, cables, their fittings, terminals and equipment connect." },
        .{ "|> feed(\"main\", \"duct\")", "feed: main is a pipe and duct is a duct" },
        .{ "|> feed(\"main\", \"far\")", "feed: main stops 3000 mm short of far" },
        .{ "|> feed(\"heads/*\", \"heads/*\")", "feed: heads/* names 3 products and heads/* names 3. One side of a connection is one product." },
        .{ "|> feed(\"pump\", \"main\") |> feed(\"pump\", \"main\")", "feed: pump already feeds main" },
        .{ "|> feed(\"pump\", \"main\") |> feed(\"main\", \"pump\", back: true)", "feed: pump already feeds main" },
        .{ "|> system(\"Air\", role: :heating) |> system(\"Air\", role: :exhaust)", "system \"Air\" has two roles, HEATING and EXHAUST. Give it one" },
        .{ "|> stages([stage(\"A\", built: \"hutt\")])", "stages: \"A\" builds hutt, which names nothing" },
        .{ "|> stages([stage(\"A\", built: \"hut\"), stage(\"B\", built: \"hut/south\")])", "stages: \"B\" builds hut/south, which \"A\" already builds" },
        .{ "|> stages([stage(\"A\", removed: \"crane\"), stage(\"B\", built: \"crane\")])", "stages: \"A\" removes crane, which \"B\" builds later" },
        .{ "|> stages([stage(\"A\"), stage(\"A\")])", "stages: two stages are called \"A\"" },
        .{ "|> stages([stage(\"A\", start: \"2027-03-01\", finish: \"2027-02-01\")])", "stage \"A\": finish 2027-02-01 is before start 2027-03-01" },
        .{ "|> stages([stage(\"A\", start: \"2027-02-30\")])", "stage: start: is a date as text, such as \"2027-03-01\"" },
        .{ "|> stages([stage(\"A\", days: 1.5)])", "stage: days: is a whole number of days, at least 1" },
        .{ "|> stages([stage(\"A\")]) |> stages([stage(\"B\")])", "stages: a model has one list of stages. Join the lists with <>" },
        .{ "|> revision(\"A\") |> revision(\"B\")", "revision: a file is one issue. Name it once" },
        .{ "|> properties(\"Pset_PumpTypeCommon\", {Status: \"NEW\"}) |> stages([stage(\"A\", built: \"pump\")])", "pump: properties: Pset_PumpTypeCommon.Status comes from the stages. Leave it out" },
    };
    for (cases) |case| {
        var d: eval.Diagnostic = .{};
        const source = try std.mem.concat(a, u8, &.{ good, "\n  ", case[0] });
        if (eval.evaluateWithOverlays(a, std.testing.io, entry, &d, &.{.{ .path = entry, .source = source }})) |value| {
            try std.testing.expect(std.meta.isError(model_api.resolveWith(a, value, &d, null)));
        } else |_| {}
        std.testing.expectEqualStrings(case[1], d.message) catch |err| {
            std.debug.print("{s}\n", .{case[0]});
            return err;
        };
    }
}

test "named products still reference their own placements across IFC batch boundaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const eval = @import("eval.zig");
    var diag: eval.Diagnostic = .{};
    const entry = "array.slopifc";
    const raw = try eval.evaluateWithOverlays(a, std.testing.io, entry, &diag, &.{.{ .path = entry, .source =
        \\p = part(kind: :member, material: "Wood", body: box(1m, 60mm, 60mm))
        \\assemble(repeat(1000, i -> p |> move(i * 1m, 0m)))
    }});
    const model = try author(a, raw, "Array", "Array");
    defer model.close();
    const saved = try ifc.Model.openBytes(a, try model.bytes());
    defer saved.close();
    const members = try saved.ofType("IfcMember");
    try std.testing.expectEqual(1000, members.len);
    try std.testing.expectEqual(1, (try saved.ofType("IfcRepresentationMap")).len);
    const items = try saved.read(struct { Name: Text, ObjectPlacement: Id }, members);
    for (items, 0..) |item, i| {
        try std.testing.expectEqual(i, try std.fmt.parseInt(usize, item.Name, 10));
        const axes = try saved.get(.ref, item.ObjectPlacement, "RelativePlacement");
        const point = try saved.get(.ref, axes, "Location");
        const data = try saved.read(struct { Coordinates: []const f64 }, &.{point});
        try std.testing.expectEqual(@as(f64, @floatFromInt(i)) + 0.5, data[0].Coordinates[0]);
    }
}
