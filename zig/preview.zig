//! One bounded stdin request per worker. Send raw little-endian SDK arrays,
//! retaining the geometry handle until the last stdout write completes.
const std = @import("std");
const ifc = @import("slopifc");
const c = ifc.c;
const eval = @import("eval.zig");
const mesh = @import("mesh.zig");
const rooms = @import("rooms.zig");
const picks = @import("pick_references.zig");
const Text = []const u8;
const Alloc = std.mem.Allocator;
const Span = c.SlopIfcSpan;
const Assembled = @import("assembly.zig").Product;
const Product = struct { id: u64, guid: Text, name: Text, kind: Text, source: ?eval.Source, caller: ?eval.Source, exact: bool, anchor: ?Text = null, dimensions: ?[]const Text = null, free: ?[]const [3]f64 = null, width: ?f64 = null, height: ?f64 = null, built: ?usize = null, removed: ?usize = null, parent: ?usize = null };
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
pub fn canonicalClass(raw: Text) Text {
    for (@import("kinds.zig").table) |k| if (std.ascii.eqlIgnoreCase(raw, k.class)) return k.class;
    for ([_]Text{ "IfcWall", "IfcSpace", "IfcGrid", "IfcOpeningElement", "IfcSite", "IfcBuilding", "IfcBuildingStorey" }) |class| if (std.ascii.eqlIgnoreCase(raw, class)) return class;
    return raw;
}
fn at(sp: Span, i: usize) u32 {
    return ifc.items(u32, sp)[i];
}

/// What the engine draws of a file.
pub const Scene = struct {
    file: ?*c.SlopIfcFile,
    geometry: ?*c.SlopIfcGeometry,
    data: *const c.SlopIfcRenderDescriptor,

    pub fn open(bytes: Text) !Scene {
        return openOnly(bytes, null);
    }
    pub fn openOnly(bytes: Text, selected: ?[]const u64) !Scene {
        if (c.slopifc_geometry_abi_version() != 2) return error.GeometryABI;
        var file: ?*c.SlopIfcFile = null;
        if (c.slopifc_native_open_bytes(bytes.ptr, bytes.len, &file) != 0) return error.InvalidIfc;
        errdefer c.slopifc_native_close(file);
        var options = std.mem.zeroes(c.SlopIfcGeometryOptions);
        options.abi_version = 1;
        options.descriptor_size = @sizeOf(c.SlopIfcGeometryOptions);
        options.flags = c.SLOPIFC_SCOPE_BUILDING | c.SLOPIFC_SCOPE_ANALYTICAL | c.SLOPIFC_SUBTRACT_OPENINGS | c.SLOPIFC_INCLUDE_NORMALS | c.SLOPIFC_CREASE_NORMALS;
        options.workers = 4;
        options.instancing = 1;
        if (selected) |ids| {
            options.selected = 1;
            options.express_ids = ids.ptr;
            options.express_id_count = ids.len;
        }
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
        errdefer c.slopifc_geometry_close(geometry);
        const d = c.slopifc_geometry_descriptor(geometry);
        if (d == null or d.*.descriptor_size != @sizeOf(c.SlopIfcRenderDescriptor) or d.*.vertex_stride != 6) return error.GeometryABI;
        return .{ .file = file, .geometry = geometry, .data = d };
    }
    pub fn close(s: Scene) void {
        c.slopifc_geometry_close(s.geometry);
        c.slopifc_native_close(s.file);
    }
};
/// The element that a pick on a product stands for, if a rule can name it.
pub fn anchorOf(own: *const Assembled) ?*const Assembled {
    var root = own;
    if (own.host == null or own.host.?.wall == null) {
        while (root.parent) |parent| root = parent;
    }
    if (root.fill) |opening| root = opening;
    return if (root.path.len != 0 and (root.opening == null or root.opening.?.ring.len == 0)) root else null;
}
/// The length of the header, and the header up to a multiple of four.
pub fn head(out: *std.Io.Writer, header: Text) !void {
    const pad = (4 - header.len % 4) % 4;
    const len: u32 = @intCast(header.len + pad);
    try out.writeAll(std.mem.asBytes(&len));
    try out.writeAll(header);
    try out.writeAll("   "[0..pad]);
}

pub fn emit(a: Alloc, out: *std.Io.Writer, bytes: Text, sources: eval.Sources, diag: *eval.Diagnostic, design: @import("design.zig").Design) !void {
    const scene = try Scene.open(bytes);
    defer scene.close();
    const model = try ifc.Model.openBytes(a, bytes);
    defer model.close();
    try emitScene(a, out, scene, model, sources, diag, design);
}

/// A complete set of draw buffers. The worker may have assembled them from
/// several engine calls. Entity indices always address this build's IFC ids.
pub const Frame = struct {
    ids: []const u64,
    instances: usize,
    missing: u64 = 0,
    fallbacks: u64 = 0,
    meshes: []const [6]u32,
    vertices: usize,
    indices: usize,
    blocks: []const Span,
};

pub fn emitScene(a: Alloc, out: *std.Io.Writer, scene: Scene, model: ifc.Model, sources: eval.Sources, diag: *eval.Diagnostic, design: @import("design.zig").Design) !void {
    const d = scene.data;
    const meshes = try a.alloc([6]u32, d.geometry_count);
    for (meshes, 0..) |*m, i| m.* = .{ at(d.geometry_vertex_chunk_indices, i), at(d.geometry_vertex_offsets, i), at(d.geometry_vertex_counts, i), at(d.geometry_index_chunk_indices, i), at(d.geometry_index_offsets, i), at(d.geometry_index_counts, i) };
    var blocks: std.ArrayList(Span) = .empty;
    try blocks.appendSlice(a, ifc.items(Span, d.vertex_chunks));
    try blocks.appendSlice(a, ifc.items(Span, d.index_chunks));
    try blocks.appendSlice(a, &.{ d.instance_geometry_indices, d.instance_material_indices, d.instance_entity_indices, d.instance_matrices, d.material_rgba });
    try emitFrame(a, out, .{
        .ids = ifc.items(u64, d.entity_express_ids),
        .instances = d.instance_count,
        .missing = d.products_left_out,
        .fallbacks = c.slopifc_geometry_opening_fallbacks(scene.geometry),
        .meshes = meshes,
        .vertices = @intCast(d.vertex_chunks.len),
        .indices = @intCast(d.index_chunks.len),
        .blocks = blocks.items,
    }, model, sources, diag, design);
}

fn sourceLocation(site: @import("value.zig").Span) eval.Source {
    return .{ .path = std.mem.cutPrefix(u8, site.file, "/project/") orelse site.file, .line = site.line, .column = site.column };
}

/// The model is borrowed and has a published transaction. All non-geometric
/// data (including source locations and constraints) comes from this edit.
pub fn emitFrame(a: Alloc, out: *std.Io.Writer, frame: Frame, borrowed: ifc.Model, sources: eval.Sources, diag: *eval.Diagnostic, design: @import("design.zig").Design) !void {
    const project: @import("coordinates.zig").Data = design.datums orelse .{};
    const assembly = design.assembly;
    // What is read here lives as long as the answer, however old the model is.
    var model = borrowed;
    model.arena = a;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    // Mesh entity indices address the prefix. Append unmeshed authored
    // products (parents and openings) without disturbing that order.
    var ids: std.ArrayList(u64) = .empty;
    var missing: std.ArrayList(Text) = .empty;
    try ids.appendSlice(a, frame.ids);
    // One table for all products. Finding attributes one by one is slow.
    const Row = struct { GlobalId: Text, Name: ?Text };
    var rows: std.ArrayList(Row) = .empty;
    try rows.appendSlice(a, try model.read(Row, ids.items));
    var places: std.AutoHashMapUnmanaged(u64, usize) = .empty;
    for (ids.items, 0..) |id, i| try places.put(a, id, i);
    {
        var others: std.ArrayList(u64) = .empty;
        for (try model.ofType("IfcProduct")) |id| if (!places.contains(id)) try others.append(a, id);
        // The order of the file, also for a model that was never saved.
        std.mem.sort(u64, others.items, {}, std.sort.asc(u64));
        for (others.items, try model.read(Row, others.items)) |id, row| {
            const name = row.Name orelse continue;
            const span = sources.products.get(name) orelse continue;
            try places.put(a, id, ids.items.len);
            try ids.append(a, id);
            try rows.append(a, row);
            // The shape of an opening is subtracted from its host.
            if (frame.missing == 0) continue;
            const class = canonicalClass(try model.typeName(id));
            if (std.mem.eql(u8, class, "IfcOpeningElement")) continue;
            if ((model.get(.ref, id, "Representation") catch 0) == 0) continue;
            if (missing.items.len == 0) diag.locate(a, span);
            try missing.append(a, name);
        }
    }
    if (frame.missing > 0 or frame.instances == 0) {
        const shown = missing.items[0..@min(5, missing.items.len)];
        diag.message = if (frame.missing == 0) "the model has nothing to draw" else try std.fmt.allocPrint(a, "the preview cannot draw {s}{s}. A build still writes the whole model. A shape with a hole can be lost far from the origin: move the model closer to it.", .{ if (shown.len == 0) "every product" else try std.mem.join(a, ", ", shown), if (missing.items.len > shown.len) " and others" else "" });
        return error.IncompleteScene;
    }
    var references: picks.Segments = .empty;
    var solved = assembly;
    const freedom = try @import("constraints.zig").freedom(&solved);
    const products = try a.alloc(Product, ids.items.len);
    var made: std.AutoHashMapUnmanaged(u64, *const Assembled) = .empty;
    for (assembly.products.items) |p| try made.put(a, p.id, p);
    // Doors and windows, by their place in the products.
    var sized: std.ArrayList(usize) = .empty;
    // The parts of a whole follow each other and share its name.
    var whole_name: struct { of: ?*const Assembled = null, text: Text = "" } = .{};
    for (products, ids.items, rows.items, 0..) |*p, id, row, i| {
        const guid = row.GlobalId;
        if (guid.len != 22 or (try seen.getOrPut(a, guid)).found_existing) return error.InvalidIdentity;
        const name = row.Name orelse "";
        const made_as = made.get(id);
        // The assembly spells its classes as the table of kinds does.
        const kind = if (made_as) |own| own.class else canonicalClass(try model.typeName(id));
        const span_at = sources.products.get(name);
        const caller = if (span_at) |span| span.caller else null;
        const hit: ?eval.Source = if (span_at) |span|
            .{ .path = span.file, .line = span.line, .column = span.column }
        else
            null;
        p.* = .{ .id = id, .guid = guid, .name = name, .kind = kind, .source = hit orelse sources.fallback, .caller = if (caller) |site| .{ .path = site.file, .line = site.line, .column = site.column } else null, .exact = hit != null };
        if (std.mem.eql(u8, kind, "IfcDoor") or std.mem.eql(u8, kind, "IfcWindow")) try sized.append(a, i);
        if (made_as) |own| {
            if (anchorOf(own)) |root| {
                if (root != own and whole_name.of != root) whole_name = .{ .of = root, .text = try root.name(a) };
                p.anchor = if (root == own) name else whole_name.text;
                if (root == own) {
                    try picks.append(a, &references, root, name);
                    p.dimensions = picks.dimensions(own);
                    p.free = freedom.get(name);
                }
            }
            p.built = own.built;
            p.removed = own.removed;
            if (own.parent) |whole| p.parent = places.get(whole.id);
        }
    }
    {
        const doors = try a.alloc(u64, sized.items.len);
        for (doors, sized.items) |*id, i| id.* = ids.items[i];
        for (sized.items, try model.read(struct { OverallWidth: ?f64, OverallHeight: ?f64 }, doors)) |i, size| {
            products[i].width = size.OverallWidth;
            products[i].height = size.OverallHeight;
        }
    }
    const lengths = try a.alloc(u64, frame.blocks.len);
    for (frame.blocks, lengths) |sp, *len| len.* = sp.len;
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
    const Rule = struct { kind: Text, first_feature: ?Text, second_feature: ?Text, first: Text, second: Text, axis: Text, side: Text, target: Text, minimum: bool, distance: f64, file: Text, line: usize, centre_of: ?Text = null, centre_binding: ?eval.Source = null, centre_use: ?eval.Source = null, distance_source: ?eval.Source = null };
    const rules = try a.alloc(Rule, assembly.rules.items.len);
    for (rules, assembly.rules.items) |*r, rule| {
        const site = if (rule.source.record.at) |span| span.primary() else return error.InvalidConstraint;
        r.* = .{ .kind = @tagName(rule.kind), .first_feature = rule.first_feature, .second_feature = rule.second_feature, .first = rule.first, .second = rule.second, .axis = "xyz"[rule.axis..][0..1], .side = @tagName(rule.side), .target = @tagName(rule.target), .distance = rule.distance, .minimum = rule.minimum, .file = std.mem.cutPrefix(u8, site.file, "/project/") orelse site.file, .line = site.line };
        r.centre_of = rule.centre_of;
        for (rule.source.record.fields) |input| {
            if (!@import("value.zig").known(input.name, "distance offset")) continue;
            const origin = input.key_at orelse continue;
            if (std.mem.startsWith(u8, origin.file, "std:")) continue;
            r.distance_source = sourceLocation(origin.*);
        }
        if (rule.centre_binding) |param| {
            r.centre_binding = sourceLocation(param.declaration);
            if (param.use) |use| r.centre_use = sourceLocation(use);
        }
    }
    const header = try std.json.Stringify.valueAlloc(a, .{ .version = 1, .references = references.items, .constraints = rules, .coordinates = coordinates, .vertices = frame.vertices, .indices = frame.indices, .lengths = lengths, .meshes = frame.meshes, .products = products, .stages = stages, .feeds = feeds.items, .rooms = labels, .overlaps = overlaps, .fallbacks = frame.fallbacks }, .{});
    try head(out, header);
    for (frame.blocks) |sp| try out.writeAll(std.mem.sliceAsBytes(ifc.items(u32, sp)));
}
