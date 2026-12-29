//! One bounded stdin request per worker. Send raw little-endian SDK arrays,
//! retaining the geometry handle until the last stdout write completes.
const std = @import("std");
const ifc = @import("slopifc");
const c = ifc.c;
const eval = @import("eval.zig");
const mesh = @import("mesh.zig");
const rooms = @import("rooms.zig");
const Text = []const u8;
const Alloc = std.mem.Allocator;
const Span = c.SlopIfcSpan;
const Product = struct { id: u64, guid: Text, name: Text, kind: Text, source: ?eval.Source, caller: ?eval.Source, exact: bool, width: ?f64 = null, height: ?f64 = null, built: ?usize = null, removed: ?usize = null, parent: ?usize = null };
const Stage = struct { name: Text, days: ?f64, start: ?Text, finish: ?Text };
pub fn buffers(a: Alloc, io: std.Io) ![]const eval.Overlay {
    var buf: [8192]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(io, &buf);
    const body = try input.interface.allocRemaining(a, .limited(16 << 20));
    const files = try decode(a, body);
    if (files.len > 128) return error.TooManyDocuments;
    for (files) |f| if (f.source.len > 1 << 20) return error.SourceTooLong;
    return files;
}

pub fn decode(a: Alloc, body: Text) ![]eval.Overlay {
    const files = try std.json.parseFromSliceLeaky([]const struct { path: Text, source: Text }, a, body, .{});
    const result = try a.alloc(eval.Overlay, files.len);
    for (result, files) |*overlay, f| overlay.* = .{ .path = f.path, .source = f.source };
    return result;
}
fn canonicalClass(raw: Text) Text {
    for (@import("kinds.zig").table) |k| if (std.ascii.eqlIgnoreCase(raw, k.class)) return k.class;
    for ([_]Text{ "IfcWall", "IfcSpace", "IfcGrid", "IfcOpeningElement", "IfcSite", "IfcBuilding", "IfcBuildingStorey" }) |class| if (std.ascii.eqlIgnoreCase(raw, class)) return class;
    return raw;
}
fn at(sp: Span, i: usize) u32 {
    return ifc.items(u32, sp)[i];
}

pub fn emit(a: Alloc, out: *std.Io.Writer, bytes: Text, sources: eval.Sources, diag: *eval.Diagnostic, design: @import("design.zig").Design) !void {
    const project: @import("coordinates.zig").Data = design.datums orelse .{};
    const assembly = design.assembly;
    if (c.slopifc_geometry_abi_version() != 2) return error.GeometryABI;
    var file: ?*c.SlopIfcFile = null;
    if (c.slopifc_native_open_bytes(bytes.ptr, bytes.len, &file) != 0) return error.InvalidIfc;
    defer c.slopifc_native_close(file);
    var options = std.mem.zeroes(c.SlopIfcGeometryOptions);
    options.abi_version = 1;
    options.descriptor_size = @sizeOf(c.SlopIfcGeometryOptions);
    options.flags = c.SLOPIFC_SCOPE_BUILDING | c.SLOPIFC_SCOPE_ANALYTICAL | c.SLOPIFC_SUBTRACT_OPENINGS | c.SLOPIFC_INCLUDE_NORMALS | c.SLOPIFC_CREASE_NORMALS;
    options.workers = 4;
    options.instancing = 1;
    // Arcs, round sections and revolved solids take the segments the language states for curves.
    var curves = std.mem.zeroes(c.SlopIfcCurveQuality);
    curves.abi_version = 1;
    curves.descriptor_size = @sizeOf(c.SlopIfcCurveQuality);
    curves.chord_error_metres = mesh.chord;
    curves.max_angle_radians = mesh.turn;
    curves.max_segments = 4096;
    options.curve_quality = &curves;
    var geometry: ?*c.SlopIfcGeometry = null;
    if (c.slopifc_native_geometry_prepare(file, &options, null, &geometry, null) != 0) return error.GeometryFailed;
    defer c.slopifc_geometry_close(geometry);
    const d = c.slopifc_geometry_descriptor(geometry);
    if (d == null or d.*.descriptor_size != @sizeOf(c.SlopIfcRenderDescriptor) or d.*.vertex_stride != 6) return error.GeometryABI;
    var model = try ifc.Model.openBytes(a, bytes);
    defer model.close();
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    // Mesh entity indices address the prefix. Append unmeshed authored
    // products (parents and openings) without disturbing that order.
    var ids: std.ArrayList(u64) = .empty;
    var missing: std.ArrayList(Text) = .empty;
    try ids.appendSlice(a, ifc.items(u64, d.*.entity_express_ids));
    {
        var rendered: std.AutoHashMapUnmanaged(u64, void) = .empty;
        for (ids.items) |id| try rendered.put(a, id, {});
        for (try model.ofType("IfcProduct")) |id| {
            if (rendered.contains(id)) continue;
            const name = model.get(.text, id, "Name") catch continue;
            const span = sources.products.get(name) orelse continue;
            try ids.append(a, id);
            // The shape of an opening is subtracted from its host.
            if (d.*.products_left_out == 0) continue;
            const class = canonicalClass(try model.typeName(id));
            if (std.mem.eql(u8, class, "IfcOpeningElement")) continue;
            if ((model.get(.ref, id, "Representation") catch 0) == 0) continue;
            if (missing.items.len == 0) diag.locate(a, span);
            try missing.append(a, name);
        }
    }
    if (d.*.products_left_out > 0 or d.*.instance_count == 0) {
        const shown = missing.items[0..@min(5, missing.items.len)];
        diag.message = if (d.*.products_left_out == 0) "the model has nothing to draw" else try std.fmt.allocPrint(a, "the preview cannot draw {s}{s}. A build still writes the whole model. A shape with a hole can be lost far from the origin: move the model closer to it.", .{ if (shown.len == 0) "every product" else try std.mem.join(a, ", ", shown), if (missing.items.len > shown.len) " and others" else "" });
        return error.IncompleteScene;
    }
    const products = try a.alloc(Product, ids.items.len);
    var made: std.AutoHashMapUnmanaged(u64, *const @import("assembly.zig").Product) = .empty;
    for (assembly.products.items) |p| try made.put(a, p.id, p);
    var places: std.AutoHashMapUnmanaged(u64, usize) = .empty;
    for (ids.items, 0..) |id, i| try places.put(a, id, i);
    for (products, ids.items) |*p, id| {
        const guid = try model.get(.text, id, "GlobalId");
        if (guid.len != 22 or (try seen.getOrPut(a, guid)).found_existing) return error.InvalidIdentity;
        const name = model.get(.text, id, "Name") catch "";
        const raw = try model.typeName(id);
        const kind = canonicalClass(raw);
        const span_at = sources.products.get(name);
        const caller = if (span_at) |span| span.caller else null;
        const hit: ?eval.Source = if (span_at) |span|
            .{ .path = span.file, .line = span.line, .column = span.column }
        else
            null;
        p.* = .{ .id = id, .guid = guid, .name = name, .kind = kind, .source = hit orelse sources.fallback, .caller = if (caller) |site| .{ .path = site.file, .line = site.line, .column = site.column } else null, .exact = hit != null };
        if (std.ascii.eqlIgnoreCase(kind, "IfcDoor") or std.ascii.eqlIgnoreCase(kind, "IfcWindow")) {
            p.width = model.get(.real, id, "OverallWidth") catch null;
            p.height = model.get(.real, id, "OverallHeight") catch null;
        }
        if (made.get(id)) |own| {
            p.built = own.built;
            p.removed = own.removed;
            if (own.parent) |whole| p.parent = places.get(whole.id);
        }
    }
    const meshes = try a.alloc([6]u32, d.*.geometry_count);
    for (meshes, 0..) |*m, i| m.* = .{ at(d.*.geometry_vertex_chunk_indices, i), at(d.*.geometry_vertex_offsets, i), at(d.*.geometry_vertex_counts, i), at(d.*.geometry_index_chunk_indices, i), at(d.*.geometry_index_offsets, i), at(d.*.geometry_index_counts, i) };
    var blocks: std.ArrayList(Span) = .empty;
    try blocks.appendSlice(a, ifc.items(Span, d.*.vertex_chunks));
    try blocks.appendSlice(a, ifc.items(Span, d.*.index_chunks));
    try blocks.appendSlice(a, &.{ d.*.instance_geometry_indices, d.*.instance_material_indices, d.*.instance_entity_indices, d.*.instance_matrices, d.*.material_rgba });
    const lengths = try a.alloc(u64, blocks.items.len);
    for (blocks.items, lengths) |sp, *len| len.* = sp.len;
    const stages = try a.alloc(Stage, assembly.stages.len);
    for (stages, assembly.stages) |*to, s| to.* = .{ .name = s.name, .days = s.days, .start = s.start, .finish = s.finish };
    // What feeds what, as places in the products.
    var feeds: std.ArrayList([2]usize) = .empty;
    for (assembly.links.items) |link| {
        const from = places.get(link.from.id) orelse continue;
        const to = places.get(link.to.id) orelse continue;
        try feeds.append(a, .{ from, to });
    }
    // The SDK can reorder products. Labels and warnings use the same indices
    // as the meshes, so either end of an overlap can lead back to the source.
    const analysis = try rooms.analyze(a, assembly);
    const labels = try a.dupe(rooms.Room, analysis.rooms);
    for (labels) |*room| room.product = places.get(assembly.products.items[room.product].id) orelse return error.MissingRoom;
    const overlaps = try a.dupe(rooms.Overlap, analysis.overlaps);
    for (overlaps) |*pair| {
        pair.first = places.get(assembly.products.items[pair.first].id) orelse return error.MissingRoom;
        pair.second = places.get(assembly.products.items[pair.second].id) orelse return error.MissingRoom;
    }
    // Heights in the model. A level counts from its building's base.
    const Height = struct { name: Text, elevation: f64, building: ?usize = null };
    var heights: std.ArrayList(Height) = .empty;
    const buildings = try a.alloc(Text, assembly.buildings.items.len);
    for (assembly.buildings.items, buildings, 0..) |b, *name, i| {
        name.* = b.name;
        for (assembly.levels.items) |l| if (l.building == b) try heights.append(a, .{ .name = l.name, .elevation = b.pose.origin[2] + l.elevation, .building = i });
    }
    if (buildings.len == 0) for (try @import("coordinate_ifc.zig").readLevels(a, model)) |l| try heights.append(a, .{ .name = l.name, .elevation = l.elevation });
    const coordinates = .{ .grids = project.grids, .buildings = buildings, .levels = heights.items, .survey = project.survey };
    const header = try std.json.Stringify.valueAlloc(a, .{ .version = 1, .coordinates = coordinates, .vertices = d.*.vertex_chunks.len, .indices = d.*.index_chunks.len, .lengths = lengths, .meshes = meshes, .products = products, .stages = stages, .feeds = feeds.items, .rooms = labels, .overlaps = overlaps, .fallbacks = c.slopifc_geometry_opening_fallbacks(geometry) }, .{});
    const pad = (4 - header.len % 4) % 4;
    const len: u32 = @intCast(header.len + pad);
    try out.writeAll(std.mem.asBytes(&len));
    try out.writeAll(header);
    try out.writeAll("   "[0..pad]);
    for (blocks.items) |sp| try out.writeAll(std.mem.sliceAsBytes(ifc.items(u32, sp)));
}
