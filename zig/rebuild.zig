//! Compare the exact typed entity stream produced by the writer. Keep one
//! bounded, immutable snapshot. A draft never edits the displayed model.
const std = @import("std");
const ifc = @import("slopifc");
const c = ifc.c;
const Alloc = std.mem.Allocator;
const Text = []const u8;
const Row = c.SlopIfcEditTypedCreate;
const Edit = c.SlopIfcAttributeEdit;
const limit = 32 << 20;
const gpa = @import("page.zig").gpa;

const Block = struct { first: u64, rows: []const Row, data: Text };
var previous: Snapshot = .{};

pub const Snapshot = struct {
    arena: std.heap.ArenaAllocator = .init(gpa),
    block_bytes: usize = 0,
    blocks: std.ArrayList(Block) = .empty,
    project: Text = "",
    identity: Text = "",
    file: Text = "",

    pub fn deinit(s: *Snapshot) void {
        for (s.blocks.items) |block| {
            gpa.free(block.data);
            gpa.free(block.rows);
        }
        s.arena.deinit();
        s.* = .{};
    }

    // Batch scratch is reused immediately. Copy both spans, including
    // dynamic class names, before returning it to the writer.
    pub fn record(s: *Snapshot, first: u64, rows: []const Row) !void {
        var size: usize = 0;
        for (rows) |row| size += @intCast(row.type_name.len + row.attributes.len);
        // Allocate full batches directly. Growing an arena for consecutive
        // large blocks can leave most of its reserved capacity unused.
        const total = s.block_bytes + size + @sizeOf(Row) * rows.len;
        if (total + s.arena.queryCapacity() > limit) return error.SnapshotLimit;
        const block = try gpa.dupe(Row, rows);
        errdefer gpa.free(block);
        const storage = try gpa.alloc(u8, size);
        errdefer gpa.free(storage);
        var space = storage;
        for (block) |*r| {
            inline for (.{ "type_name", "attributes" }) |field| {
                const span = &@field(r, field);
                const data = ifc.items(u8, span.*);
                @memcpy(space[0..data.len], data);
                span.* = ifc.span(@TypeOf(span.*), space[0..data.len]);
                space = space[data.len..];
            }
        }
        try s.blocks.append(s.arena.allocator(), .{ .first = first, .rows = block, .data = storage });
        s.block_bytes = total;
    }

    pub fn remember(s: *Snapshot, project: Text, identity: Text, file: Text) void {
        previous.deinit();
        if (s.blocks.items.len == 0 or s.block_bytes + file.len + project.len + identity.len > limit) return;
        const a = s.arena.allocator();
        s.project = a.dupe(u8, project) catch return;
        s.identity = a.dupe(u8, identity) catch return;
        s.file = a.dupe(u8, file) catch return;
        if (s.block_bytes + s.arena.queryCapacity() > limit) return;
        previous = s.*;
        s.* = .{};
    }

    // The bootstrap (including the zero point) depends only on the project
    // name and namespace. The remainder must agree row for row on types
    // and numeric IDs. A layout change uses the original create transaction.
    pub fn patch(s: *const Snapshot, a: Alloc, project: Text, identity: Text) !ifc.Model {
        if (previous.file.len == 0 or !std.mem.eql(u8, project, previous.project) or
            !std.mem.eql(u8, identity, previous.identity) or s.blocks.items.len != previous.blocks.items.len)
            return error.DifferentLayout;
        var edits: std.ArrayList(Edit) = .empty;
        for (s.blocks.items, previous.blocks.items) |now, old| {
            if (now.first != old.first or now.rows.len != old.rows.len) return error.DifferentLayout;
            for (now.rows, old.rows, 0..) |r, before, i| {
                if (!std.mem.eql(u8, ifc.items(u8, r.type_name), ifc.items(u8, before.type_name))) return error.DifferentLayout;
                var values = ifc.items(u8, r.attributes);
                var was = ifc.items(u8, before.attributes);
                if (std.mem.eql(u8, values, was)) continue;
                const count = try number(&values);
                if (count != try number(&was)) return error.DifferentLayout;
                for (0..count) |index| {
                    const value = try take(&values);
                    if (!std.mem.eql(u8, value, try take(&was))) {
                        try edits.append(a, ifc.request(Edit, .{
                            .entity_id = now.first + i,
                            .attribute_index = @as(u32, @intCast(index)),
                            .value_wire_version = 1,
                            .value = value,
                        }));
                    }
                }
                if (values.len != 0 or was.len != 0) return error.DifferentLayout;
            }
        }
        const model = try ifc.Model.openBytes(a, previous.file);
        errdefer model.close();
        if (edits.items.len > 0) {
            (try model.call("commit", .{ edits.items.ptr, edits.items.len, &ifc.request(c.SlopIfcEditOptions, .{}) })).release();
        }
        return model;
    }

    pub fn send(s: *const Snapshot, tx: ifc.Transaction) !void {
        var buffer: []u64 = &.{};
        for (s.blocks.items) |block| {
            if (buffer.len < block.rows.len) buffer = try tx.model.arena.alloc(u64, block.rows.len);
            const ids = buffer[0..block.rows.len];
            try tx.model.done("create_typed", .{ tx.token, block.rows.ptr, ids.len, ids.ptr });
            for (ids, 0..) |id, i| if (id != block.first + i) return error.UnexpectedEntityId;
        }
    }
};

// Read only the boundaries of values written by slopifc.put. Pass each
// changed value to the engine unchanged, with its original tag and precision.
fn bytes(input: *Text, n: usize) !Text {
    if (n > input.len) return error.InvalidWire;
    defer input.* = input.*[n..];
    return input.*[0..n];
}
fn number(input: *Text) !u32 {
    return std.mem.readInt(u32, (try bytes(input, 4))[0..4], .little);
}
fn take(input: *Text) error{InvalidWire}!Text {
    const start = input.*;
    const tag = std.enums.fromInt(ifc.Value.Tag, (try bytes(input, 1))[0]) orelse return error.InvalidWire;
    switch (tag) {
        .omitted, .derived => {},
        .logical, .boolean => _ = try bytes(input, 1),
        .real, .integer, .ref => _ = try bytes(input, 8),
        .text, .enumeration, .typed => {
            _ = try bytes(input, try number(input));
            if (tag == .typed) _ = try take(input);
        },
        .list => for (0..try number(input)) |_| {
            _ = try take(input);
        },
        .binary => return error.InvalidWire,
    }
    return start[0 .. start.len - input.len];
}

test "an attribute transaction matches a fresh IFC, including a changed list, a material and an undo" {
    const eval = @import("eval.zig");
    const components = @import("components.zig");
    const design = @import("design.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const initial =
        \\oak = material("Oak", appearance: rgb(169, 131, 108))
        \\post = part(kind: :column, material: oak, body: box(200mm, 200mm, 3m))
        \\repeat(4, i -> post |> move(i * 2m, 0m))
    ;
    const color = try std.mem.replaceOwned(u8, a, initial, "169, 131, 108", "30, 80, 90");
    const moved = try std.mem.replaceOwned(u8, a, color, "i * 2m", "i * 2.35m");
    const taller = try std.mem.replaceOwned(u8, a, moved, "200mm, 3m", "200mm, 3.4m");
    const added = try std.mem.replaceOwned(u8, a, initial, "repeat(4", "repeat(7");
    defer previous.deinit();
    for ([_]Text{ initial, color, moved, taller, initial, added }, 0..) |source, i| {
        var diag: eval.Diagnostic = .{};
        const entry = "Posts.slopifc";
        const d = try design.Design.read(a, std.testing.io, entry, &.{.{ .path = entry, .source = source }}, null, &diag);
        var snapshot: Snapshot = .{};
        defer snapshot.deinit();
        const actual = blk: {
            const model = try components.emitWith(a, d.assembly, "Posts", "posts", &snapshot);
            defer model.close();
            break :blk try model.bytes();
        };
        const expected = try d.bytes(a, "Posts", "posts");
        try std.testing.expectEqualStrings(expected, actual);
        try std.testing.expectError(error.DifferentLayout, snapshot.patch(a, "Posts", "other"));
        if (i == 0 or source.ptr == added.ptr) {
            try std.testing.expectError(error.DifferentLayout, snapshot.patch(a, "Posts", "posts"));
        } else {
            // A fallback would also give a correct file. Exercise the patch itself.
            const patched = try snapshot.patch(a, "Posts", "posts");
            defer patched.close();
            try std.testing.expectEqualStrings(expected, try patched.bytes());
        }
        snapshot.remember("Posts", "posts", actual);
    }
}
