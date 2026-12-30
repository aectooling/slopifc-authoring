//! Drawing a large edit. Always publish the complete IFC transaction first.
//! Only triangle generation is incremental. Reuse the previous drawing's local
//! meshes, never its product ids, source locations, rules or spatial analysis.
const std = @import("std");
const ifc = @import("slopifc");
const c = ifc.c;
const measure = @import("measure.zig");
const view = @import("preview.zig");
const eval = @import("eval.zig");
const Design = @import("design.zig").Design;
const Alloc = std.mem.Allocator;
const Span = c.SlopIfcSpan;
const Text = []const u8;
const Key = u128;
const none = std.math.maxInt(u32);
const budget = 32 << 20;

// Store index buffers relative to the beginning of their mesh so they
// survive a different chunk layout in the next engine call.
const Mesh = struct { vertices: []const u32, indices: []const u32 };
const Part = struct {
    member: usize,
    mesh: u32,
    rgba: ?[4]u32,
    matrix: [16]f32,
};
const Cache = struct {
    arena: std.heap.ArenaAllocator = .init(@import("page.zig").gpa),
    groups: std.AutoHashMapUnmanaged(Key, std.ArrayList(Part)) = .empty,
    fixed: std.AutoHashMapUnmanaged(Key, void) = .empty,
    meshes: std.AutoArrayHashMapUnmanaged(u64, Mesh) = .empty,

    fn add(self: *Cache, m: Mesh) !u32 {
        const a = self.arena.allocator();
        const h = std.hash.Wyhash.hash(std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(m.vertices)), std.mem.sliceAsBytes(m.indices));
        const slot = try self.meshes.getOrPut(a, h);
        if (!slot.found_existing) {
            slot.value_ptr.* = .{ .vertices = try a.dupe(u32, m.vertices), .indices = try a.dupe(u32, m.indices) };
        } else if (!std.mem.eql(u32, slot.value_ptr.vertices, m.vertices) or !std.mem.eql(u32, slot.value_ptr.indices, m.indices)) {
            return error.MeshCollision;
        }
        return @intCast(slot.index);
    }
};
var previous: Cache = .{};

fn meshAt(a: Alloc, d: *const c.SlopIfcRenderDescriptor, index: u32) !Mesh {
    const vc = ifc.items(Span, d.vertex_chunks)[ifc.items(u32, d.geometry_vertex_chunk_indices)[index]];
    const ic = ifc.items(Span, d.index_chunks)[ifc.items(u32, d.geometry_index_chunk_indices)[index]];
    const v: usize = ifc.items(u32, d.geometry_vertex_offsets)[index];
    const n: usize = ifc.items(u32, d.geometry_vertex_counts)[index];
    const start = ifc.items(u32, d.geometry_index_offsets)[index];
    const count = ifc.items(u32, d.geometry_index_counts)[index];
    const indices = try a.dupe(u32, ifc.items(u32, ic)[start..][0..count]);
    for (indices) |*i| {
        if (i.* < v or i.* - v >= n) return error.InvalidMesh;
        i.* -= @intCast(v);
    }
    return .{ .vertices = ifc.items(u32, vc)[v * 6 ..][0 .. n * 6], .indices = indices };
}

const Place = struct { key: Key, member: usize, z: ?f32 };
const Missing = std.AutoArrayHashMapUnmanaged(u64, Place);

// A wall is selected together with its openings, including unmeshed cuts.
// The SDK can follow any further dependencies in the complete file.
fn update(a: Alloc, next: *Cache, all: []measure.Group, design: Design, identity: Text, bytes: Text) !void {
    const keep = next.arena.allocator();
    var keys = measure.Keys{ .a = a, .identity = identity, .assembly = design.assembly };
    var missing: Missing = .empty;
    const remap = try a.alloc(u32, previous.meshes.count());
    @memset(remap, none);
    for (all) |*g| {
        var vertical = true;
        g.key = keys.group(g.*, true) catch |err| switch (err) {
            error.NotVertical => blk: {
                vertical = false;
                break :blk try keys.group(g.*, false);
            },
            else => return err,
        };
        if (vertical and previous.fixed.contains(g.key)) {
            try next.fixed.put(keep, g.key, {});
            g.key = try keys.group(g.*, false);
            vertical = false;
        }
        g.vertical = vertical;
        const slot = try next.groups.getOrPut(keep, g.key);
        if (slot.found_existing) continue;
        const parts = slot.value_ptr;
        parts.* = .empty;
        if (previous.groups.get(g.key)) |old| {
            try parts.appendSlice(keep, old.items);
            for (parts.items) |*p| {
                const index = &remap[p.mesh];
                if (index.* == none) index.* = try next.add(previous.meshes.values()[p.mesh]);
                p.mesh = index.*;
            }
        } else {
            for (g.products.items, 0..) |p, j| {
                try missing.put(a, p.id, .{ .key = g.key, .member = j, .z = if (vertical) @floatCast(p.pose.origin[2]) else null });
            }
        }
    }
    try draw(a, next, bytes, &missing);
    if (next.fixed.count() == 0) return;

    // Some representation items have a local offset of their own. Preserve
    // the representative's actual matrix, draw its siblings individually,
    // and use exact placement keys for these groups on subsequent edits.
    missing.clearRetainingCapacity();
    for (all) |*g| {
        if (!g.vertical or !next.fixed.contains(g.key)) continue;
        const representative = next.groups.fetchRemove(g.key);
        g.vertical = false;
        g.key = try keys.group(g.*, false);
        if (representative) |r| {
            try next.groups.put(keep, g.key, r.value);
        } else {
            try next.groups.put(keep, g.key, .empty);
            for (g.products.items, 0..) |p, j| try missing.put(a, p.id, .{ .key = g.key, .member = j, .z = null });
        }
    }
    try draw(a, next, bytes, &missing);
}

fn draw(a: Alloc, next: *Cache, bytes: Text, missing: *const Missing) !void {
    const keep = next.arena.allocator();
    if (missing.count() == 0) return;
    const scene = try view.Scene.openOnly(bytes, missing.keys());
    defer scene.close();
    const d = scene.data;
    if (d.products_left_out != 0 or c.slopifc_geometry_opening_fallbacks(scene.geometry) != 0) return error.Incomplete;
    const entities = ifc.items(u64, d.entity_express_ids);
    const meshes = try a.alloc(u32, d.geometry_count);
    for (meshes, 0..) |*index, i| index.* = try next.add(try meshAt(a, d, @intCast(i)));
    const rgba = ifc.items(u32, d.material_rgba);
    for (ifc.items(u32, d.instance_entity_indices), 0..) |e, i| {
        const place = missing.get(entities[e]) orelse return error.UnknownProduct;
        const mat = ifc.items(u32, d.instance_material_indices)[i];
        const matrix = ifc.items(f32, d.instance_matrices)[i * 16 ..][0..16].*;
        if (place.z) |z| if (matrix[14] != z) try next.fixed.put(keep, place.key, {});
        try next.groups.getPtr(place.key).?.append(keep, .{
            .member = place.member,
            .mesh = meshes[ifc.items(u32, d.instance_geometry_indices)[i]],
            .rgba = if (mat < rgba.len / 4) rgba[mat * 4 ..][0..4].* else null,
            .matrix = matrix,
        });
    }
}

fn span(values: []const u32) Span {
    return .{ .ptr = values.ptr, .len = values.len };
}

fn frame(a: Alloc, next: *Cache, all: []const measure.Group) !view.Frame {
    var count: usize = 0;
    for (all) |g| count += next.groups.get(g.key).?.items.len;
    if (count == 0) return error.EmptyScene;
    const meshes = try a.alloc([6]u32, next.meshes.count());
    const blocks = try a.alloc(Span, meshes.len * 2 + 5);
    for (next.meshes.values(), meshes, 0..) |m, *desc, i| {
        blocks[i] = span(m.vertices);
        blocks[meshes.len + i] = span(m.indices);
        desc.* = .{ @intCast(i), 0, @intCast(m.vertices.len / 6), @intCast(i), 0, @intCast(m.indices.len) };
    }
    var ids: std.AutoArrayHashMapUnmanaged(u64, void) = .empty;
    var colors: std.AutoArrayHashMapUnmanaged([4]u32, void) = .empty;
    const shapes = try a.alloc(u32, count);
    const materials = try a.alloc(u32, count);
    const entities = try a.alloc(u32, count);
    const matrices = try a.alloc([16]f32, count);
    var i: usize = 0;
    for (all) |g| {
        const parts = next.groups.get(g.key).?.items;
        for (parts) |part| {
            const p = g.products.items[part.member];
            shapes[i] = part.mesh;
            materials[i] = if (part.rgba) |rgba| @intCast((try colors.getOrPut(a, rgba)).index) else none;
            entities[i] = @intCast((try ids.getOrPut(a, p.id)).index);
            matrices[i] = part.matrix;
            if (g.vertical) matrices[i][14] = @floatCast(p.pose.origin[2]);
            i += 1;
        }
    }
    blocks[meshes.len * 2 ..][0..5].* = .{
        span(shapes),                                                    span(materials),                                                      span(entities),
        span(std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(matrices))), span(std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(colors.keys()))),
    };
    return .{ .ids = ids.keys(), .instances = count, .meshes = meshes, .vertices = meshes.len, .indices = meshes.len, .blocks = blocks };
}

pub fn emit(a: Alloc, out: *std.Io.Writer, model: ifc.Model, bytes: Text, identity: Text, sources: eval.Sources, diag: *eval.Diagnostic, design: Design) !void {
    var next: Cache = .{};
    errdefer next.arena.deinit();
    const all = try measure.groups(a, design.assembly.products.items);
    try update(a, &next, all, design, identity, bytes);
    try view.emitFrame(a, out, try frame(a, &next, all), model, sources, diag, design);
    previous.arena.deinit();
    previous = next;
    if (previous.arena.queryCapacity() > budget) {
        previous.arena.deinit();
        previous = .{};
    }
}
