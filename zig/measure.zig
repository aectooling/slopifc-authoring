//! Where the products of a program are, for the editor's dimension probes. A
//! probe builds the same program again with one length changed, so most of the
//! model is as it was. Products that depend on each other for their shape form
//! a group: an assembly with its parts, a wall with its openings and fills.
//! Only groups whose shape has not been seen before go through IFC and the
//! engine. The answer is a frame like that of preview.zig, with no more in it
//! than editors/web/measure.js reads.
const std = @import("std");
const ifc = @import("slopifc");
const c = ifc.c;
const eval = @import("eval.zig");
const view = @import("preview.zig");
const picks = @import("pick_references.zig");
const components = @import("components.zig");
const api = @import("assembly.zig");
const Product = api.Product;
const Material = @import("material.zig").Material;
const Text = []const u8;
const Alloc = std.mem.Allocator;
const gpa = @import("page.zig").gpa;
const Hash = std.crypto.auth.siphash.SipHash128(1, 3);
const Key = u128;

/// The same limit as in measure.js: a larger mesh counts as the box around it.
const few = 256;
/// Bytes that the groups may take between two probes.
const budget = 64 << 20;

const Part = struct { product: u32, count: u32, matrix: [16]f32 };
/// One group as it was measured. The texts are items of JSON lists.
const Shape = struct {
    products: Text,
    count: u32,
    references: Text,
    parts: []const Part,
    /// Positions and normals, as the engine gives them. measure.js skips the normals.
    vertices: []const f32,
    used: u32,

    /// All that it points at is in one allocation, as a model can have
    /// thousands of groups. The parts come first.
    fn size(s: Shape) usize {
        return std.mem.sliceAsBytes(s.parts).len + std.mem.sliceAsBytes(s.vertices).len + s.products.len + s.references.len;
    }
    fn keep(s: Shape) !Shape {
        const all = try gpa.alignedAlloc(u8, .of(Part), s.size());
        var own = s;
        var at: usize = 0;
        inline for (.{ "parts", "vertices", "products", "references" }) |name| {
            const from = std.mem.sliceAsBytes(@field(s, name));
            const to = all[at..][0..from.len];
            @memcpy(to, from);
            at += from.len;
            @field(own, name) = @alignCast(std.mem.bytesAsSlice(std.meta.Elem(@TypeOf(@field(s, name))), to));
        }
        return own;
    }
    fn free(s: Shape) void {
        const all: [*]align(@alignOf(Part)) const u8 = @ptrCast(s.parts.ptr);
        gpa.free(all[0..s.size()]);
    }
};
var known: std.AutoHashMapUnmanaged(Key, Shape) = .empty;
var run: u32 = 0;

pub const Group = struct { products: std.ArrayList(*Product) = .empty, key: Key = 0, vertical: bool = false };

/// All that decides a shape, by value. Materials only count for how they look,
/// which can divide a mesh.
fn feed(h: *Hash, v: anytype) void {
    const T = @TypeOf(v);
    if (T == Material) return feed(h, v.appearance);
    switch (@typeInfo(T)) {
        .float, .int => h.update(std.mem.asBytes(&v)),
        .bool => h.update(&.{@intFromBool(v)}),
        .@"enum" => feed(h, @as(u32, @backingInt(v))),
        .optional => {
            feed(h, v != null);
            if (v) |x| feed(h, x);
        },
        .array => for (v) |x| feed(h, x),
        .pointer => |p| {
            if (p.size != .slice) @compileError("not hashed: " ++ @typeName(T));
            feed(h, @as(u64, v.len));
            if (p.child == u8) h.update(v) else for (v) |x| feed(h, x);
        },
        .@"struct" => |s| if (comptime @hasField(T, "items") and @hasField(T, "capacity")) feed(h, @as([]const std.meta.Elem(@TypeOf(v.items)), v.items)) else {
            inline for (s.field_names) |name| feed(h, @field(v, name));
        },
        .@"union" => switch (v) {
            inline else => |x, tag| {
                feed(h, @as(u32, @backingInt(tag)));
                feed(h, x);
            },
        },
        else => @compileError("not hashed: " ++ @typeName(T)),
    }
}
fn begin() Hash {
    return .init(&@as([Hash.key_length]u8, @splat(0)));
}

pub const Keys = struct {
    a: Alloc,
    identity: Text,
    assembly: api.Assembly,
    definitions: std.AutoHashMapUnmanaged(*api.Definition, Key) = .empty,
    profiles: std.StringHashMapUnmanaged(Key) = .empty,

    // IFC writes the first section of each stock name for all its users.
    // Resolution permits sub-tolerance differences between those sections.
    // In that case measuring only the changed groups could choose a different
    // first section. Fall back to the full preview before emitting any group.
    fn checkStock(k: *Keys, solid: @import("geometry.zig").Solid) !void {
        if (solid.section.stock) |name| {
            var h = begin();
            feed(&h, solid.section);
            const shape = h.finalInt();
            const entry = try k.profiles.getOrPut(k.a, name);
            if (entry.found_existing and entry.value_ptr.* != shape) return error.SharedProfile;
            entry.value_ptr.* = shape;
        }
        for (solid.cuts) |cut| try k.checkStock(cut);
    }

    fn definition(k: *Keys, def: *api.Definition) !Key {
        const slot = try k.definitions.getOrPut(k.a, def);
        if (!slot.found_existing) {
            if (k.assembly.profiles.count() != 0) {
                for (def.body) |solid| try k.checkStock(solid);
            }
            var h = begin();
            feed(&h, def.body);
            feed(&h, def.material);
            slot.value_ptr.* = h.finalInt();
        }
        return slot.value_ptr.*;
    }
    // A stack key describes local meshes. It permits only vertical
    // translations, including across drawings. Keep the exact height of
    // each cut relative to its host. The fills have their own placements.
    pub fn group(k: *Keys, g: Group, comptime stack: bool) !Key {
        var h = begin();
        feed(&h, stack);
        feed(&h, k.identity);
        for (g.products.items) |p| {
            feed(&h, p.class);
            const rise: ?f64 = if (p.level) |name| for (k.assembly.levels.items) |l| {
                if (l.building == p.building and std.mem.eql(u8, l.name, name)) break l.elevation;
            } else null else null;
            if (stack) {
                if (p.building != null or !std.meta.eql(p.pose.z, @import("frames.zig").Z) or p.pose.x[2] != 0) return error.NotVertical;
                const parent = p.parent orelse p.fill orelse if (p.opening) |o| o.host else null;
                const floor = if (parent) |q| q.pose.origin[2] else rise orelse 0;
                const z = p.pose.origin[2];
                if (floor + (z - floor) != z) return error.NotVertical;
                var local = p.pose;
                local.origin[2] = if (p.opening != null) z - floor else 0;
                feed(&h, local);
            } else {
                feed(&h, p.path);
                feed(&h, p.pose);
                feed(&h, if (p.building) |b| b.pose else null);
                feed(&h, rise);
            }
            for ([_]?*Product{ p.parent, p.fill, if (p.opening) |o| o.host else null }) |other|
                feed(&h, if (other) |o| @as(?u64, std.mem.findScalar(*Product, g.products.items, o) orelse return error.SplitGroup) else null);
            feed(&h, if (p.definition) |def| try k.definition(def) else null);
            feed(&h, p.host != null);
            if (p.host) |host| {
                inline for (.{ "section", "wall", "ring", "height" }) |name| feed(&h, @field(host, name));
                if (stack) {
                    if (host.from.panels.items.len != 0 or host.to.panels.items.len != 0) return error.NotVertical;
                } else {
                    feed(&h, host.from);
                    feed(&h, host.to);
                }
            }
            feed(&h, p.opening != null);
            if (p.opening) |o| inline for (.{ "width", "height", "depth", "ring", "section" }) |name| feed(&h, @field(o, name));
        }
        return h.finalInt();
    }
};

pub fn groups(a: Alloc, products: []const *Product) ![]Group {
    var of: std.AutoArrayHashMapUnmanaged(*Product, Group) = .empty;
    for (products) |p| {
        var root = p;
        while (root.parent orelse root.fill orelse if (root.opening) |o| o.host else null) |up| root = up;
        const slot = try of.getOrPut(a, root);
        if (!slot.found_existing) slot.value_ptr.* = .{};
        try slot.value_ptr.products.append(a, p);
    }
    return of.values();
}

/// Writes the products of these groups to a file of their own and measures them.
fn build(a: Alloc, keys: *Keys, missing: []const Group, name: Text, identity: Text, sources: eval.Sources) !void {
    var part = keys.assembly;
    part.products = .empty;
    part.joins = .empty;
    part.joinery = .empty;
    part.links = .empty;
    part.systems = .empty;
    part.stages = &.{};
    part.revision = null;
    for (part.buildings.items) |b| {
        b.sets = &.{};
        b.quantities = &.{};
    }
    const Place = struct { group: usize, product: usize };
    var places: std.AutoHashMapUnmanaged(u64, Place) = .empty;
    const sample = try a.alloc(usize, missing.len);
    var stacks: std.AutoHashMapUnmanaged(Key, usize) = .empty;
    for (missing, 0..) |g, i| {
        sample[i] = i;
        if (missing.len > 1) {
            if (keys.group(g, true)) |key| {
                const slot = try stacks.getOrPut(a, key);
                if (slot.found_existing) {
                    sample[i] = slot.value_ptr.*;
                    continue;
                }
                slot.value_ptr.* = i;
            } else |err| if (err != error.NotVertical) return err;
        }
        for (g.products.items) |p| {
            p.sets = &.{};
            p.quantities = &.{};
            try part.products.append(a, p);
        }
    }
    const bytes = blk: {
        const model = try components.emit(a, part, name, identity);
        defer model.close();
        break :blk try model.bytes();
    };
    for (missing, 0..) |g, i| {
        if (sample[i] != i) continue;
        for (g.products.items, 0..) |p, j| try places.put(a, p.id, .{ .group = i, .product = j });
    }

    const scene = try view.Scene.open(bytes);
    defer scene.close();
    const d = scene.data;
    if (d.products_left_out > 0) return error.IncompleteScene;
    const entities = ifc.items(u64, d.entity_express_ids);
    const drawn = try a.alloc(std.ArrayList(u32), missing.len);
    @memset(drawn, .empty);
    const of = ifc.items(u32, d.instance_entity_indices);
    for (of, 0..) |entity, i| {
        const place = places.get(entities[entity]) orelse return error.UnexpectedEntityId;
        try drawn[place.group].append(a, @intCast(i));
    }
    for (missing, sample, 0..) |g, representative, row| {
        const instances = drawn[representative];
        var shape: Shape = .{ .products = "", .count = 0, .references = "", .parts = &.{}, .vertices = &.{}, .used = run };
        // Products in the order of the drawing, then what has no mesh.
        var index: std.AutoArrayHashMapUnmanaged(*const Product, void) = .empty;
        const parts = try a.alloc(Part, instances.items.len);
        var vertices: std.ArrayList(f32) = .empty;
        for (parts, instances.items) |*to, i| {
            const j = places.get(entities[of[i]]).?.product;
            const p = g.products.items[j];
            const slot = try index.getOrPut(a, p);
            to.* = .{ .product = @intCast(slot.index), .count = try outline(a, d, ifc.items(u32, d.instance_geometry_indices)[i], &vertices), .matrix = ifc.items(f32, d.instance_matrices)[i * 16 ..][0..16].* };
            if (representative != row) {
                // Rewrite the elevation from the original double, never
                // add a storey height to a rounded instance matrix.
                const from = missing[representative].products.items[j];
                if (to.matrix[14] != @as(f32, @floatCast(from.pose.origin[2]))) return error.NonlocalInstance;
                to.matrix[14] = @floatCast(p.pose.origin[2]);
            }
        }
        shape.parts = parts;
        shape.vertices = vertices.items;
        for (g.products.items) |p| {
            const kind = view.canonicalClass(p.class);
            for ([_]Text{ "IfcDoor", "IfcWindow", "IfcOpeningElement" }) |class| {
                if (std.mem.eql(u8, class, kind) and sources.products.contains(try p.name(a))) try index.put(a, p, {});
            }
        }
        var products: std.Io.Writer.Allocating = .init(a);
        var references: std.Io.Writer.Allocating = .init(a);
        for (index.keys()) |p| {
            const root = view.anchorOf(p);
            const anchor: ?Text = if (root) |r| try r.name(a) else null;
            if (shape.count > 0) try products.writer.writeByte(',');
            try std.json.Stringify.value(.{ .guid = @as(Text, &components.guid(identity, p.class, p.path)), .kind = view.canonicalClass(p.class), .anchor = anchor }, .{}, &products.writer);
            shape.count += 1;
        }
        // The cuts in the walls, also of an opening whose fill alone is drawn.
        for (g.products.items) |p| if (p.opening != null and view.anchorOf(p) == p) {
            var segments: picks.Segments = .empty;
            try picks.append(a, &segments, p, try p.name(a));
            for (segments.items) |s| {
                if (!std.mem.eql(u8, s.feature, "sill") and !std.mem.eql(u8, s.feature, "start_jamb")) continue;
                if (references.written().len > 0) try references.writer.writeByte(',');
                try std.json.Stringify.value(s, .{}, &references.writer);
            }
        };
        shape.products = products.written();
        shape.references = references.written();
        const kept = try shape.keep();
        errdefer kept.free();
        try known.putNoClobber(gpa, g.key, kept);
    }
}
/// The vertices of a mesh that measure.js would keep.
fn outline(a: Alloc, d: *const c.SlopIfcRenderDescriptor, mesh: u32, out: *std.ArrayList(f32)) !u32 {
    const chunk = ifc.items(c.SlopIfcSpan, d.vertex_chunks)[ifc.items(u32, d.geometry_vertex_chunk_indices)[mesh]];
    const first: usize = ifc.items(u32, d.geometry_vertex_offsets)[mesh];
    const count = ifc.items(u32, d.geometry_vertex_counts)[mesh];
    const all = ifc.items(f32, chunk)[first * 6 ..][0 .. @as(usize, count) * 6];
    if (count <= few) {
        try out.appendSlice(a, all);
        return count;
    }
    var ends: [2][3]f32 = .{ all[0..3].*, all[0..3].* };
    var i: usize = 6;
    while (i < all.len) : (i += 6) for (0..3) |k| {
        ends[0][k] = @min(ends[0][k], all[i + k]);
        ends[1][k] = @max(ends[1][k], all[i + k]);
    };
    for (0..8) |corner| {
        for (0..3) |k| try out.append(a, ends[(corner >> @intCast(k)) & 1][k]);
        try out.appendNTimes(a, 0, 3);
    }
    return 8;
}

/// Drops the groups that were not asked for the longest until the rest fits.
fn trim() void {
    while (true) {
        var total: usize = 0;
        var oldest = run;
        var it = known.valueIterator();
        while (it.next()) |s| {
            total += s.size() + 256;
            oldest = @min(oldest, s.used);
        }
        if (total <= budget or oldest == run) return;
        // Removing while iterating is not allowed.
        var gone: [256]Key = undefined;
        var n: usize = 1;
        while (n > 0) {
            n = 0;
            var entries = known.iterator();
            while (entries.next()) |e| if (e.value_ptr.used == oldest and n < gone.len) {
                gone[n] = e.key_ptr.*;
                n += 1;
            };
            for (gone[0..n]) |key| known.fetchRemove(key).?.value.free();
        }
    }
}

// The page already has the displayed geometry. A new worker needs only
// the keys of its groups and which products to replace if a key changes.
// Keep one index per worker, independent of the evictable mesh cache.
const Original = struct { ids: []const [22]u8, seen: u32 = 0 };
var storage: std.heap.ArenaAllocator = .init(gpa);
var original: std.AutoHashMapUnmanaged(Key, Original) = .empty;

pub fn baseline(a: Alloc, identity: Text, assembly: api.Assembly) !void {
    original = .empty;
    _ = storage.reset(.free_all);
    const keep = storage.allocator();
    const all = try groups(a, assembly.products.items);
    var keys: Keys = .{ .a = a, .identity = identity, .assembly = assembly };
    var index: @TypeOf(original) = .empty;
    try index.ensureTotalCapacity(keep, @intCast(all.len));
    for (all) |g| {
        const key = try keys.group(g, false);
        const ids = try keep.alloc([22]u8, g.products.items.len);
        for (ids, g.products.items) |*id, p| id.* = components.guid(identity, p.class, p.path);
        if (index.contains(key)) return error.DuplicateGroup;
        index.putAssumeCapacity(key, .{ .ids = ids });
    }
    original = index;
}

pub fn emit(a: Alloc, out: *std.Io.Writer, name: Text, identity: Text, design: @import("design.zig").Design, sources: eval.Sources, delta: bool) !void {
    run += 1;
    const all = try groups(a, design.assembly.products.items);
    var keys: Keys = .{ .a = a, .identity = identity, .assembly = design.assembly };
    var missing: std.ArrayList(Group) = .empty;
    var changed: usize = 0;
    for (all) |*g| {
        g.key = try keys.group(g.*, false);
        if (delta) {
            if (original.getPtr(g.key)) |same| {
                same.seen = run;
                continue;
            }
        }
        all[changed] = g.*;
        changed += 1;
        if (known.getPtr(g.key)) |shape| shape.used = run else try missing.append(a, g.*);
    }
    if (missing.items.len > 0) try build(a, &keys, missing.items, name, identity, sources);

    var header: std.Io.Writer.Allocating = .init(a);
    const w = &header.writer;
    const shapes = try a.alloc(Shape, changed);
    var instances: usize = 0;
    var vertices: usize = 0;
    for (shapes, all[0..changed]) |*s, g| {
        s.* = known.get(g.key).?;
        instances += s.parts.len;
        vertices += s.vertices.len;
    }
    if (instances == 0 and changed == all.len) return error.IncompleteScene;
    try w.writeAll("{\"version\":1,");
    if (delta and original.count() != 0) {
        // A group can disappear altogether (for example, one less bay).
        // Remove its previous products before overlaying the trial geometry.
        try w.writeAll("\"removed\":[");
        var comma = false;
        var it = original.valueIterator();
        while (it.next()) |prev| {
            if (prev.seen == run) continue;
            for (prev.ids) |*id| {
                if (comma) try w.writeByte(',');
                comma = true;
                try std.json.Stringify.value(@as(Text, id), .{}, w);
            }
        }
        try w.writeAll("],");
    }
    try w.writeAll("\"references\":[");
    var some = false;
    for (shapes) |s| if (s.references.len > 0) {
        if (some) try w.writeByte(',');
        some = true;
        try w.writeAll(s.references);
    };
    try w.writeAll("],\"products\":[");
    some = false;
    for (shapes) |s| if (s.products.len > 0) {
        if (some) try w.writeByte(',');
        some = true;
        try w.writeAll(s.products);
    };
    try w.writeAll("],\"meshes\":[");
    const parts = try a.alloc(u32, instances);
    const entity = try a.alloc(u32, instances);
    const matrices = try a.alloc([16]f32, instances);
    var i: usize = 0;
    var first: usize = 0;
    var before: u32 = 0;
    for (shapes) |s| {
        for (s.parts) |p| {
            if (i > 0) try w.writeByte(',');
            try w.print("[0,{d},{d}]", .{ first, p.count });
            first += p.count;
            parts[i] = @intCast(i);
            entity[i] = before + p.product;
            matrices[i] = p.matrix;
            i += 1;
        }
        before += s.count;
    }
    const datums: @import("coordinates.zig").Data = design.datums orelse .{};
    try w.print("],\"vertices\":1,\"indices\":0,\"lengths\":[{d},{d},0,{d},{d}],\"coordinates\":", .{ vertices, instances, instances, instances * 16 });
    try std.json.Stringify.value(.{ .grids = datums.grids }, .{}, w);
    try w.writeByte('}');
    try view.head(out, header.written());
    for (shapes) |s| try out.writeAll(std.mem.sliceAsBytes(s.vertices));
    for ([_][]const u8{ std.mem.sliceAsBytes(parts), std.mem.sliceAsBytes(entity), std.mem.sliceAsBytes(matrices) }) |block| try out.writeAll(block);
    trim();
}
