//! One bounded stdin request per worker. Send raw little-endian SDK arrays,
//! retaining the geometry handle until the last stdout write completes.
const std = @import("std");
const ifc = @import("slopifc");
const c = ifc.c;
const eval = @import("eval.zig");
const Text = []const u8;
const Alloc = std.mem.Allocator;
const Span = c.SlopIfcSpan;
const Product = struct { id: u64, guid: Text, name: Text, kind: Text, source: ?eval.Source, exact: bool, width: ?f64 = null, height: ?f64 = null };
pub fn buffers(a: Alloc, io: std.Io) ![]const eval.Overlay {
    var buf: [8192]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(io, &buf);
    const body = try input.interface.allocRemaining(a, .limited(16 << 20));
    const files = try std.json.parseFromSliceLeaky([]const struct { path: Text, source: Text }, a, body, .{});
    if (files.len > 128) return error.TooManyDocuments;
    const result = try a.alloc(eval.Overlay, files.len);
    for (result, files) |*overlay, f| {
        if (f.source.len > 1 << 20) return error.SourceTooLong;
        overlay.* = .{ .path = f.path, .source = f.source };
    }
    return result;
}
fn slice(comptime T: type, sp: Span) []const T {
    if (sp.len == 0) return &.{};
    const data: [*]const T = @ptrCast(@alignCast(sp.ptr.?));
    return data[0..sp.len];
}
fn at(sp: Span, i: usize) u32 {
    return slice(u32, sp)[i];
}

pub fn emit(a: Alloc, io: std.Io, bytes: Text, sources: eval.Sources, design: ?@import("design.zig").Design, project: @import("coordinates.zig").Data) !void {
    if (c.slopifc_geometry_abi_version() != 2) return error.GeometryABI;
    var file: ?*c.SlopIfcFile = null;
    if (c.slopifc_native_open_bytes(bytes.ptr, bytes.len, &file) != 0) return error.InvalidIfc;
    defer c.slopifc_native_close(file);
    var options = std.mem.zeroes(c.SlopIfcGeometryOptions);
    options.abi_version = 1;
    options.descriptor_size = @sizeOf(c.SlopIfcGeometryOptions);
    options.flags = c.SLOPIFC_SCOPE_BUILDING | c.SLOPIFC_SUBTRACT_OPENINGS | c.SLOPIFC_INCLUDE_NORMALS | c.SLOPIFC_CREASE_NORMALS;
    options.workers = 4;
    options.instancing = 1;
    var geometry: ?*c.SlopIfcGeometry = null;
    if (c.slopifc_native_geometry_prepare(file, &options, null, &geometry, null) != 0) return error.GeometryFailed;
    defer c.slopifc_geometry_close(geometry);
    const d = c.slopifc_geometry_descriptor(geometry);
    if (d == null or d.*.descriptor_size != 512 or d.*.vertex_stride != 6) return error.GeometryABI;
    if (d.*.products_left_out > 0 or d.*.instance_count == 0) return error.IncompleteScene;
    var model = try ifc.Model.openBytes(a, bytes);
    defer model.close();
    var marked: std.StringHashMapUnmanaged(Text) = .empty;
    if (design) |house| {
        inline for (.{ house.furniture, house.trees }) |list| for (list) |item| {
            const guid = try @import("house.zig").placementGuid(a, house.identity, item.mark);
            try marked.put(a, try a.dupe(u8, &guid), item.mark);
        };
    }
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    const products = try a.alloc(Product, d.*.entity_count);
    for (products, slice(u64, d.*.entity_express_ids)) |*p, id| {
        const guid = try model.get(.text, id, "GlobalId");
        if (guid.len != 22 or (try seen.getOrPut(a, guid)).found_existing) return error.InvalidIdentity;
        const name = model.get(.text, id, "Name") catch "";
        const kind = try model.typeName(id);
        const key = marked.get(guid) orelse if (std.mem.startsWith(u8, name, "objects/")) blk: {
            const leaf = std.fs.path.basenamePosix(name);
            const slash = try std.mem.replaceOwned(u8, a, leaf, "~1", "/");
            break :blk try std.mem.replaceOwned(u8, a, slash, "~0", "~");
        } else if (std.mem.startsWith(u8, name, "Window ") or std.mem.startsWith(u8, name, "Door "))
            name[std.mem.findScalar(u8, name, ' ').? + 1 ..]
        else
            name;
        const hit = sources.marks.get(key) orelse null;
        p.* = .{ .id = id, .guid = guid, .name = name, .kind = kind, .source = hit orelse sources.fallback, .exact = hit != null };
        if (std.ascii.eqlIgnoreCase(kind, "IfcDoor") or std.ascii.eqlIgnoreCase(kind, "IfcWindow")) {
            p.width = model.get(.real, id, "OverallWidth") catch null;
            p.height = model.get(.real, id, "OverallHeight") catch null;
        }
    }
    const meshes = try a.alloc([6]u32, d.*.geometry_count);
    for (meshes, 0..) |*m, i| m.* = .{ at(d.*.geometry_vertex_chunk_indices, i), at(d.*.geometry_vertex_offsets, i), at(d.*.geometry_vertex_counts, i), at(d.*.geometry_index_chunk_indices, i), at(d.*.geometry_index_offsets, i), at(d.*.geometry_index_counts, i) };
    var blocks: std.ArrayList(Span) = .empty;
    try blocks.appendSlice(a, slice(Span, d.*.vertex_chunks));
    try blocks.appendSlice(a, slice(Span, d.*.index_chunks));
    try blocks.appendSlice(a, &.{ d.*.instance_geometry_indices, d.*.instance_material_indices, d.*.instance_entity_indices, d.*.instance_matrices, d.*.material_rgba });
    const lengths = try a.alloc(u64, blocks.items.len);
    for (blocks.items, lengths) |sp, *len| len.* = sp.len;
    var coordinates = project;
    coordinates.levels = try @import("coordinate_ifc.zig").readLevels(a, model);
    const header = try std.json.Stringify.valueAlloc(a, .{ .version = 1, .coordinates = coordinates, .vertices = d.*.vertex_chunks.len, .indices = d.*.index_chunks.len, .lengths = lengths, .meshes = meshes, .products = products, .fallbacks = c.slopifc_geometry_opening_fallbacks(geometry) }, .{});
    const out = std.Io.File.stdout();
    const pad = (4 - header.len % 4) % 4;
    const len: u32 = @intCast(header.len + pad);
    try out.writeStreamingAll(io, std.mem.asBytes(&len));
    try out.writeStreamingAll(io, header);
    try out.writeStreamingAll(io, "   "[0..pad]);
    for (blocks.items) |sp| try out.writeStreamingAll(io, std.mem.sliceAsBytes(slice(u32, sp)));
}
