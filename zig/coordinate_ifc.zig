//! Survey alignment is a context operation, never a translation of products.
const std = @import("std");
const ifc = @import("slopifc");
const coords = @import("coordinates.zig");
const components = @import("components.zig");
const Level = @import("value.zig").Level;
const Alloc = std.mem.Allocator;
const Text = []const u8;
const Id = u64;

pub fn readLevels(a: Alloc, model: ifc.Model) ![]const Level {
    const ids = try model.ofType("IfcBuildingStorey");
    const result = try a.alloc(Level, ids.len);
    for (ids, result) |id, *item| item.* = .{ .name = try model.get(.text, id, "Name"), .elevation = try model.get(.real, id, "Elevation") };
    return result;
}
fn required(model: ifc.Model, name: Text) !Id {
    const ids = try model.ofType(name);
    for (ids) |id| if (std.ascii.eqlIgnoreCase(try model.typeName(id), name)) return id;
    return error.MissingEntity;
}
fn axes(a: Alloc, tx: ifc.Transaction, along_y: bool, lines: []const coords.Axis, cross: []const coords.Axis, ext: f64, curves: []Id) ![]Id {
    const ids = try a.alloc(Id, lines.len);
    const start = cross[0].offset - ext;
    const end = cross[cross.len - 1].offset + ext;
    for (lines, ids, curves) |line, *id, *curve| {
        const u = line.offset;
        const p = try tx.create("IfcCartesianPoint", .{if (along_y) [2]f64{ u, start } else [2]f64{ start, u }});
        const q = try tx.create("IfcCartesianPoint", .{if (along_y) [2]f64{ u, end } else [2]f64{ end, u }});
        curve.* = try tx.create("IfcPolyline", .{.{ p, q }});
        id.* = try tx.create("IfcGridAxis", .{ line.tag, curve.*, true });
    }
    return ids;
}
/// Grids stand on the site when the model names its buildings, else in the one building.
pub fn attach(a: Alloc, model: ifc.Model, ns: Text, d: coords.Data, named: bool) !void {
    const building = try required(model, if (named) "IfcSite" else "IfcBuilding");
    const existing = try readLevels(a, model);
    outer: for (d.levels) |l| {
        for (existing) |e| if (std.mem.eql(u8, e.name, l.name)) {
            if (@abs(e.elevation - l.elevation) > 1e-8) return error.ConflictingLevel;
            continue :outer;
        };
        const bytes = [2][16]u8{ components.seed(ns, "level", &.{ "levels", l.name }), components.seed(ns, "aggregate_level", &.{l.name}) };
        const enc = std.base64.standard.Encoder;
        const seeds = enc.encode(try a.alloc(u8, enc.calcSize(32)), std.mem.asBytes(&bytes));
        _ = try model.run("create_storey", .{ .building_id = building, .name = l.name, .elevation = l.elevation, .random_bytes = seeds });
    }
    if (d.grids.len == 0 and d.survey == null) return;
    const context = try required(model, "IfcGeometricRepresentationContext");
    const base = try model.get(.ref, building, "ObjectPlacement");
    const tx = try model.begin();
    if (d.survey) |s| {
        const metre = try tx.create("IfcSIUnit", .{ .derived, .LENGTHUNIT, null, .METRE });
        const crs = try tx.create("IfcProjectedCRS", .{ s.crs, null, null, s.vertical_datum, null, null, metre });
        _ = try tx.create("IfcMapConversion", .{ context, crs, s.origin[0], s.origin[1], s.origin[2], s.x_axis[0], s.x_axis[1], s.scale });
        if (s.true_north) |degrees| {
            const t = std.math.degreesToRadians(@mod(degrees, 360.0));
            try tx.set(context, 5, try tx.create("IfcDirection", .{.{ @sin(t), @cos(t) }}));
        }
    }
    if (d.grids.len != 0) {
        const items = try a.alloc(Id, d.grids.len);
        const plan = try tx.create("IfcGeometricRepresentationSubContext", .{ "FootPrint", "Model", .derived, .derived, .derived, .derived, context, null, .PLAN_VIEW, null });
        for (d.grids, items) |g, *item| {
            const origin = try tx.create("IfcCartesianPoint", .{.{ g.origin[0], g.origin[1], g.elevation }});
            const up = try tx.create("IfcDirection", .{.{ 0.0, 0.0, 1.0 }});
            const reference = try tx.create("IfcDirection", .{.{ g.x_axis[0], g.x_axis[1], 0.0 }});
            const placement = try tx.create("IfcLocalPlacement", .{ base, try tx.create("IfcAxis2Placement3D", .{ origin, up, reference }) });
            const curves = try a.alloc(Id, g.x.len + g.y.len);
            const u = try axes(a, tx, true, g.x, g.y, g.extension, curves[0..g.x.len]);
            const v = try axes(a, tx, false, g.y, g.x, g.extension, curves[g.x.len..]);
            const set = try tx.create("IfcGeometricCurveSet", .{curves});
            const rep = try tx.create("IfcShapeRepresentation", .{ plan, "FootPrint", "GeometricCurveSet", .{set} });
            const shape = try tx.create("IfcProductDefinitionShape", .{ null, null, .{rep} });
            item.* = try tx.create("IfcGrid", .{ components.guid(ns, "grid", &.{g.name}), null, g.name, null, null, placement, shape, u, v, null, .RECTANGULAR });
        }
        _ = try tx.create("IfcRelContainedInSpatialStructure", .{ components.guid(ns, "grid_containment", &.{}), null, null, null, items, building });
    }
    try tx.publish();
}
pub fn verify(model: ifc.Model, d: coords.Data) !void {
    const grids = try model.ofType("IfcGrid");
    if (grids.len != d.grids.len) return error.GridCountMismatch;
    var total: usize = 0;
    for (d.grids) |g| total += g.x.len + g.y.len;
    if ((try model.ofType("IfcGridAxis")).len != total) return error.AxisCountMismatch;
    const levels = try readLevels(model.arena, model);
    for (d.levels) |l| {
        for (levels) |other| {
            if (std.mem.eql(u8, l.name, other.name) and @abs(l.elevation - other.elevation) < 1e-8) break;
        } else return error.MissingStorey;
    }
    if (d.survey) |s| {
        const op = try required(model, "IfcMapConversion");
        const target = try model.get(.ref, op, "TargetCRS");
        if (!std.mem.eql(u8, try model.get(.text, target, "Name"), s.crs)) return error.InvalidSurveyCRS;
        var saved = s;
        saved.origin = .{ try model.get(.real, op, "Eastings"), try model.get(.real, op, "Northings"), try model.get(.real, op, "OrthogonalHeight") };
        saved.x_axis = .{ try model.get(.real, op, "XAxisAbscissa"), try model.get(.real, op, "XAxisOrdinate") };
        saved.scale = try model.get(.real, op, "Scale");
        for (saved.map(s.anchor), s.surveyed) |p, t| if (@abs(p - t) > s.tolerance) return error.SurveyMismatch;
        for (s.checks) |m| for (saved.map(m.point), m.surveyed) |p, t| if (@abs(p - t) > s.tolerance) return error.SurveyMismatch;
    }
}
