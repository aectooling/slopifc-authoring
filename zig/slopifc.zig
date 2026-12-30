//! slopifc for Zig: a thin layer over its public C interface (slopifc_native.h, reachable here as `c`).
//! What a call returns lives in the arena that the model was made with.
const std = @import("std");
pub const c = @import("c");

pub const Schema = enum(u32) { IFC4 = 0, IFC2X3 = 1, IFC4X3_ADD2 = 2 };
pub const Ids = c.SlopIfcEditBootstrapIds;

/// One attribute of an entity: `.{ .text = "Wall" }`, `.{ .ref = id }`, `.omitted` ...
pub const Value = union(Tag) {
    pub const Tag = enum(u8) { omitted = 0, derived = 1, integer = 2, real = 4, boolean = 5, logical = 6, text = 7, binary = 8, enumeration = 9, ref = 10, typed = 11, list = 12 };
    omitted,
    derived,
    integer: i64,
    real: f64,
    boolean: bool,
    logical: enum(u8) { no, yes, unknown },
    text: []const u8,
    binary: struct { bits: u64, bytes: []const u8 },
    enumeration: []const u8,
    ref: u64,
    typed: struct { []const u8, *const Value },
    list: []const Value,

    /// The bytes that the C interface takes for one value.
    pub fn bytes(value: Value, arena: std.mem.Allocator) ![]const u8 {
        var out: std.Io.Writer.Allocating = .init(arena);
        try put(&out.writer, value);
        return out.written();
    }
};

/// A row for `createMany`: the type and all its attributes in the order of the schema.
pub const Row = struct { []const u8, []const Value };
pub const Property = struct { []const u8, Value };
/// An attribute by its name, and the bytes of its value.
pub const Field = struct { name: []const u8, value: []const u8 };

/// A struct of plain values as fields: `named(arena, .{ .Name = "Wall", .Tag = tag })`. What is null is left out.
pub fn named(arena: std.mem.Allocator, attributes: anytype) ![]const Field {
    var list: std.ArrayList(Field) = .empty;
    inline for (comptime std.meta.fieldNames(@TypeOf(attributes))) |name| {
        var out: std.Io.Writer.Allocating = .init(arena);
        try put(&out.writer, @field(attributes, name));
        if (out.written()[0] != @backingInt(Value.Tag.omitted)) try list.append(arena, .{ .name = name, .value = out.written() });
    }
    return list.items;
}

/// `typed("IFCLABEL", "REI 60")`, for attributes that can have several types.
pub fn typed(name: []const u8, value: anytype) struct { typed_name: []const u8, value: @TypeOf(value) } {
    return .{ .typed_name = name, .value = value };
}

/// Writes any plain value as slopifc takes it: null, true, 3 (integer), 2.5 (real), "text", .WORD (enumeration), .derived,
/// an id (every u64; 0 is left out), `typed(...)`, a `Value`, and lists of them as slices, arrays or tuples.
pub fn put(w: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .null => try mark(w, .omitted),
        .optional => if (value) |x| try put(w, x) else try mark(w, .omitted),
        .bool => {
            try mark(w, .boolean);
            try w.writeByte(@intFromBool(value));
        },
        .int, .comptime_int => if (T != u64) {
            try mark(w, .integer);
            try w.writeInt(i64, @intCast(value), .little);
        } else if (value == 0) try mark(w, .omitted) else {
            try mark(w, .ref);
            try w.writeInt(u64, value, .little);
        },
        .float, .comptime_float => {
            try mark(w, .real);
            try w.writeInt(u64, @bitCast(@as(f64, value)), .little);
        },
        .enum_literal => if (value == .derived) try mark(w, .derived) else if (value == .omitted) try mark(w, .omitted) else try string(w, .enumeration, @tagName(value)),
        .@"enum" => if (T == Value.Tag) try mark(w, value) else try string(w, .enumeration, @tagName(value)),
        .@"union" => switch (value) { // a Value
            .omitted, .derived => try mark(w, value),
            .logical => |x| {
                try mark(w, .logical);
                try w.writeByte(@backingInt(x));
            },
            .binary => |x| {
                try mark(w, .binary);
                try w.writeInt(u64, x.bits, .little);
                try w.writeAll(x.bytes);
            },
            .enumeration => |x| try string(w, .enumeration, x),
            .typed => |x| {
                try string(w, .typed, x[0]);
                try put(w, x[1].*);
            },
            inline else => |x| try put(w, x),
        },
        .@"struct" => if (@hasField(T, "typed_name")) {
            try string(w, .typed, value.typed_name);
            try put(w, value.value);
        } else {
            try mark(w, .list);
            try w.writeInt(u32, value.len, .little);
            inline for (value) |x| try put(w, x);
        },
        .vector => |v| try put(w, @as([v.len]v.child, value)),
        else => if (std.meta.Elem(T) == u8) try string(w, .text, if (@typeInfo(T) == .array) &value else value) else {
            try mark(w, .list);
            try w.writeInt(u32, @intCast(value.len), .little);
            for (value) |x| try put(w, x);
        },
    }
}

fn mark(w: *std.Io.Writer, tag: Value.Tag) !void {
    try w.writeByte(@backingInt(tag));
}

fn string(w: *std.Io.Writer, tag: Value.Tag, text: []const u8) !void {
    try mark(w, tag);
    try w.writeInt(u32, @intCast(text.len), .little);
    try w.writeAll(text);
}

/// A GlobalId from 16 bytes. The same bytes give the same id.
pub fn globalId(seed: [16]u8) [22]u8 {
    var id: [22]u8 = undefined;
    check(c.slopifc_native_edit_generate_global_id(&seed, seed.len, c.SLOPIFC_EDIT_RANDOM_BYTES, &id, null), null) catch unreachable; // any 16 bytes will do
    return id;
}

pub const Attribute = struct { name: []const u8, derived: bool };

/// The attributes of a type, in the order of the schema. None when the schema has no such type.
pub fn attributesOf(arena: std.mem.Allocator, schema: Schema, name: []const u8) ![]const Attribute {
    const result = try invoke("type_attributes", .{ @backingInt(schema), name.ptr, name.len });
    defer result.release();
    return try std.json.parseFromSliceLeaky(?[]const Attribute, arena, try result.bytes(), .{ .allocate = .alloc_always }) orelse &.{};
}

/// `attributesOf` for one schema, asked once for each type.
pub const Names = struct {
    schema: Schema,
    known: std.StringHashMapUnmanaged([]const Attribute) = .empty,

    pub fn of(names: *Names, arena: std.mem.Allocator, name: []const u8) ![]const Attribute {
        if (names.known.get(name)) |attributes| return attributes;
        const attributes = try attributesOf(arena, names.schema, name);
        try names.known.put(arena, try arena.dupe(u8, name), attributes);
        return attributes;
    }
};

pub const Model = struct {
    handle: *c.SlopIfcEditModel,
    arena: std.mem.Allocator,

    pub fn create(arena: std.mem.Allocator, schema: Schema, timestamp: []const u8) !Model {
        var model: ?*c.SlopIfcEditModel = null;
        var err: ?*c.SlopIfcEditError = null;
        try check(c.slopifc_native_edit_create(@backingInt(schema), timestamp.ptr, timestamp.len, &request(c.SlopIfcEditOptions, .{}), &model, &err), err);
        return .{ .handle = model.?, .arena = arena };
    }

    pub fn open(arena: std.mem.Allocator, path: []const u8) !Model {
        var model: ?*c.SlopIfcEditModel = null;
        var err: ?*c.SlopIfcEditError = null;
        try check(c.slopifc_native_edit_open_path(path.ptr, path.len, &request(c.SlopIfcEditOptions, .{}), &model, &err), err);
        return .{ .handle = model.?, .arena = arena };
    }

    /// A file in memory.
    pub fn openBytes(arena: std.mem.Allocator, data: []const u8) !Model {
        var model: ?*c.SlopIfcEditModel = null;
        var err: ?*c.SlopIfcEditError = null;
        try check(c.slopifc_native_edit_open_bytes(data.ptr, data.len, &request(c.SlopIfcEditOptions, .{}), &model, &err), err);
        return .{ .handle = model.?, .arena = arena };
    }

    pub fn close(model: Model) void {
        c.slopifc_native_edit_close(model.handle);
        c.slopifc_native_edit_release(model.handle);
    }

    pub fn save(model: Model, path: []const u8) !void {
        var outcome: ?*c.SlopIfcEditPathOutcome = null;
        var err: ?*c.SlopIfcEditError = null;
        try check(c.slopifc_native_edit_save_publish_path(model.handle, path.ptr, path.len, &request(c.SlopIfcEditOptions, .{}), &outcome, &err), err);
        c.slopifc_native_edit_path_outcome_release(outcome);
    }

    /// The file as it would be saved.
    pub fn bytes(model: Model) ![]const u8 {
        var result: Result = .{ .handle = null };
        var saved: ?*c.SlopIfcEditSave = null;
        try model.done("save_buffered", .{ &request(c.SlopIfcEditOptions, .{}), &result.handle, &saved });
        defer result.release();
        defer c.slopifc_native_edit_release_save(saved);
        return model.arena.dupe(u8, try result.bytes());
    }

    pub const Header = struct { timestamp: []const u8, authors: []const []const u8, application: []const u8, organizations: []const []const u8 = &.{}, description: []const []const u8 = &.{}, preprocessor: []const u8 = "" };
    /// Who made the file, when and with what. What is left out stays as it is.
    pub fn stampHeader(model: Model, header: Header) !void {
        const authors = try spans(model.arena, header.authors);
        const organizations = try spans(model.arena, header.organizations);
        const description = try spans(model.arena, header.description);
        const stamp: c.SlopIfcEditHeaderStampExtended = .{
            .prefix = request(c.SlopIfcEditHeaderStamp, .{
                .abi_version = 2,
                .descriptor_size = @sizeOf(c.SlopIfcEditHeaderStampExtended),
                .timestamp = header.timestamp,
                .authors = authors.ptr,
                .author_count = authors.len,
                .originating_system = header.application,
            }),
            .fields = .{
                .flags = @as(u64, @intFromBool(description.len > 0)) | @as(u64, @intFromBool(organizations.len > 0)) << 1 | @as(u64, @intFromBool(header.preprocessor.len > 0)) << 2,
                .description = description.ptr,
                .description_count = description.len,
                .organizations = organizations.ptr,
                .organization_count = organizations.len,
                .preprocessor_version = span(c.SlopIfcEditBytes, header.preprocessor),
            },
        };
        (try model.call("stamp_header", .{ &stamp.prefix, &request(c.SlopIfcEditOptions, .{}) })).release();
    }

    /// Deletes what nothing refers to, of these types and their subtypes, and then what only that referred to.
    pub fn purge(model: Model, types: []const []const u8) !void {
        const names = try spans(model.arena, types);
        (try model.call("purge_unreferenced", .{ names.ptr, names.len, &request(c.SlopIfcEditHelperOptions, .{}) })).release();
    }

    /// Project, units, contexts and, on request, site, building and storey. Fields of SlopIfcEditBootstrap.
    pub fn bootstrap(model: Model, fields: anytype) !Ids {
        var project = request(c.SlopIfcEditBootstrap, fields);
        if (project.site.len > 0) project.flags |= c.SLOPIFC_EDIT_BOOTSTRAP_SPATIAL;
        const result = try model.call("bootstrap", .{ &project, &request(c.SlopIfcEditOptions, .{}) });
        defer result.release();
        return (try result.created()).bootstrap;
    }

    /// A building command by its name, with its inputs: walls, hosted doors and windows, slabs, roofs, spaces ...
    pub fn run(model: Model, command: []const u8, input: anytype) !Output {
        const json = try std.json.Stringify.valueAlloc(model.arena, .{ .command = command, .input = input }, .{});
        const result = try model.call("bim_execute", .{ json.ptr, json.len, &request(c.SlopIfcEditOptions, .{}) });
        defer result.release();
        return .{ .json = try std.json.parseFromSliceLeaky(std.json.Value, model.arena, try result.bytes(), .{ .allocate = .alloc_always }) };
    }

    /// A bulk call with columns: swept_solids, mapped_items, products_v2, storeys, triangle_meshes. Returns an id for each row.
    pub fn add(model: Model, comptime name: []const u8, columns: anytype) ![]const u64 {
        return (try model.bulk(name, columns)).ids;
    }

    /// `add`, with all that is known about what was made.
    pub fn bulk(model: Model, comptime name: []const u8, columns: anytype) !Made {
        return .from(model.arena, try model.call(name, .{ &columns, &request(c.SlopIfcEditOptions, .{}) }));
    }

    pub fn addPropertySet(model: Model, products: []const u64, name: []const u8, properties: []const Property, options: struct { quantities: bool = false, owner_history: u64 = 0, random_bytes: ?*const [32]u8 = null }) !void {
        const values = try model.arena.alloc(c.SlopIfcSingleValue, properties.len);
        for (values, properties) |*v, p| v.* = .{ .name = span(c.SlopIfcEditBytes, p[0]), .value_wire_version = 1, .value = span(c.SlopIfcEditBytes, try p[1].bytes(model.arena)) };
        const columns = request(c.SlopIfcAddPropertySet, .{
            .flags = @as(u32, if (options.quantities) c.SLOPIFC_EDIT_QUANTITY_SET else 0) | @as(u32, if (options.random_bytes != null) c.SLOPIFC_EDIT_RANDOM_BYTES else 0),
            .products = products.ptr,
            .product_count = products.len,
            .name = name,
            .properties = values.ptr,
            .property_count = values.len,
            .owner_history = .{ .kind = @as(u32, if (options.owner_history != 0) 1 else 0), .id = options.owner_history },
            .random_bytes = if (options.random_bytes) |r| r else "",
        });
        (try model.call("add_property_set", .{ &columns, &request(c.SlopIfcEditHelperOptions, .{}) })).release();
    }

    /// The ids of all entities of a type and its subtypes, in the order of the file.
    pub fn ofType(model: Model, name: []const u8) ![]const u64 {
        const result = try model.call("query_type", .{ name.ptr, name.len, 1 });
        defer result.release();
        const view = try result.read();
        return model.arena.dupe(u64, items(u64, .{ .ptr = view.integers, .len = view.count }));
    }

    /// The id of the entity with this GlobalId.
    pub fn byGuid(model: Model, guid: []const u8) !u64 {
        const result = try model.call("find_element_by_guid", .{ guid.ptr, guid.len });
        defer result.release();
        return (try result.read()).rows[0].id;
    }

    pub fn typeName(model: Model, id: u64) ![]const u8 {
        const result = try model.call("find_entity", .{id});
        defer result.release();
        return model.arena.dupe(u8, items(u8, (try result.read()).rows[0].type_name));
    }

    /// An attribute by its name, as the kind that it has: `try model.get(.text, wall, "Name")`.
    pub fn get(model: Model, comptime kind: enum { text, real, ref }, id: u64, name: []const u8) !@FieldType(Value, @tagName(kind)) {
        var index: u32 = 0;
        while (true) : (index += 1) {
            const attribute = try model.call("get_attribute_name", .{ id, index });
            defer attribute.release();
            if (std.mem.eql(u8, try attribute.bytes(), name)) break;
        }
        var value = std.mem.zeroes(c.SlopIfcValue);
        const text = try model.call("value", .{ id, &index, 1, &value });
        defer text.release();
        if (value.kind != @as(u8, switch (kind) {
            .real => 3,
            .text => 4,
            .ref => 6,
        })) return error.OtherKind;
        return switch (kind) {
            .real => value.real,
            .text => model.arena.dupe(u8, items(u8, .{ .ptr = value.text_ptr, .len = value.text_len })),
            .ref => value.ref_id,
        };
    }

    /// Attributes of many entities at once: a struct for each id, whose fields have the names of the attributes.
    ///     const styled = try model.read(struct { Item: u64, Styles: []const u64 }, ids);
    /// u64 is an id, f64 any number, i64 a whole one, []const u8 a text or an enumeration, and slices of these a list.
    /// What is not set, not there or of another kind is 0 or empty; with `?` what is not set or not there is null.
    pub fn read(model: Model, comptime T: type, ids: []const u64) ![]const T {
        const names = comptime std.meta.fieldNames(T);
        const rows = try model.arena.alloc(T, ids.len);
        if (ids.len == 0) return rows;
        var columns: [names.len]c.SlopIfcTableColumn = undefined;
        inline for (&columns, names) |*column, name| column.* = .{ .name = name.ptr, .name_length = name.len, .index = 0 };
        var table: ?*c.SlopIfcColumnTable = null;
        try model.done("column_table", .{ ids.ptr, ids.len, &columns, columns.len, null, &table });
        defer c.slopifc_column_table_close(table);
        const data = table.?.data;
        inline for (names, 0..) |name, k| {
            for (rows, data.values[k * ids.len ..][0..ids.len]) |*row, value| @field(row, name) = try model.plain(@FieldType(T, name), data, value);
        }
        return rows;
    }

    fn plain(model: Model, comptime T: type, data: c.SlopIfcTableData, value: c.SlopIfcTableValue) !T {
        const kind = value.kind;
        if (@typeInfo(T) == .optional) {
            const unset = kind == c.SLOPIFC_TABLE_OMITTED or kind == c.SLOPIFC_TABLE_MISSING;
            return if (unset) null else try model.plain(@typeInfo(T).optional.child, data, value);
        }
        switch (T) {
            u64 => return if (kind == c.SLOPIFC_TABLE_REFERENCE) value.payload else 0,
            i64 => return if (kind == c.SLOPIFC_TABLE_INTEGER) @bitCast(value.payload) else 0,
            f64 => return if (kind == c.SLOPIFC_TABLE_REAL) @bitCast(value.payload) else @floatFromInt(try model.plain(i64, data, value)),
            []const u8 => {
                const text = kind == c.SLOPIFC_TABLE_STRING or kind == c.SLOPIFC_TABLE_ENUMERATION;
                return if (text) try model.arena.dupe(u8, data.text[value.text.offset..][0..value.text.length]) else "";
            },
            else => {
                if (kind != c.SLOPIFC_TABLE_LIST) return &.{};
                const first: u32 = @truncate(value.payload);
                const list = try model.arena.alloc(std.meta.Elem(T), @intCast(value.payload >> 32));
                for (list, data.values[first..][0..list.len]) |*to, item| to.* = try model.plain(std.meta.Elem(T), data, item);
                return list;
            },
        }
    }

    /// Entities of any type are made inside a transaction.
    pub fn begin(model: Model) !Transaction {
        var token: u64 = 0;
        try model.done("begin_transaction", .{ &request(c.SlopIfcEditOptions, .{}), &token });
        return .{ .model = model, .token = token };
    }

    /// Any `slopifc_native_edit_<name>(model, args..., &result, &error)`.
    pub fn call(model: Model, comptime name: []const u8, args: anytype) !Result {
        return invoke(name, .{model.handle} ++ args);
    }

    /// Any `slopifc_native_edit_<name>(model, args..., &error)`.
    pub fn done(model: Model, comptime name: []const u8, args: anytype) !void {
        var err: ?*c.SlopIfcEditError = null;
        try check(@call(.auto, @field(c, "slopifc_native_edit_" ++ name), .{model.handle} ++ args ++ .{&err}), err);
    }
};

/// What a bulk call made: an id for each row, the map of mapped items, and the first id that is free after it.
pub const Made = struct {
    ids: []const u64,
    map: u64,
    next: u64,

    fn from(arena: std.mem.Allocator, result: Result) !Made {
        defer result.release();
        const view = try result.created();
        return .{ .ids = try arena.dupe(u64, items(u64, .{ .ptr = view.row_ids, .len = view.row_count })), .map = view.map_id, .next = view.first_id + view.record_count };
    }
};

/// Many rows for one call, which is much faster than a call for each. Their bytes go to an arena of their own, which `send` empties.
///     var rows: slopifc.Rows = .init(gpa);
///     try rows.add("IfcMaterial", .{ "Oak", null, null });
///     const ids = try rows.send(tx);
/// The ids of one `send` follow each other, so a row can refer to another of the same call when the first id is known.
pub const Rows = struct {
    scratch: std.heap.ArenaAllocator,
    list: std.ArrayList(c.SlopIfcEditTypedCreate) = .empty,

    pub fn init(gpa: std.mem.Allocator) Rows {
        return .{ .scratch = .init(gpa) };
    }

    pub fn add(rows: *Rows, name: []const u8, attributes: anytype) !void {
        try rows.addAt(0, name, attributes);
    }

    /// A row for a reserved id. Send such rows with `sendAt`.
    pub fn addAt(rows: *Rows, id: u64, name: []const u8, attributes: anytype) !void {
        const arena = rows.scratch.allocator();
        var out: std.Io.Writer.Allocating = .init(arena);
        try put(&out.writer, attributes);
        // A tuple of attributes is a list without its mark.
        try rows.list.append(rows.scratch.child_allocator, request(c.SlopIfcEditTypedCreate, .{ .id = id, .type_name = try arena.dupe(u8, name), .value_wire_version = 1, .attributes = out.written()[1..] }));
    }

    pub fn addNamed(rows: *Rows, names: *Names, name: []const u8, attributes: anytype) !void {
        const a = rows.scratch.allocator();
        const schema = try names.of(rows.scratch.child_allocator, name);
        const bytes = try encodeFields(a, schema, names.schema, name, try named(a, attributes));
        try rows.list.append(rows.scratch.child_allocator, request(c.SlopIfcEditTypedCreate, .{ .type_name = try a.dupe(u8, name), .value_wire_version = 1, .attributes = bytes }));
    }

    pub fn send(rows: *Rows, t: Transaction) ![]const u64 {
        const ids = try t.model.arena.alloc(u64, rows.list.items.len);
        try t.model.done("create_typed", .{ t.token, rows.list.items.ptr, ids.len, ids.ptr });
        rows.clear();
        return ids;
    }

    pub fn sendAt(rows: *Rows, t: Transaction) !void {
        try t.model.done("create_typed_at", .{ t.token, rows.list.items.ptr, rows.list.items.len });
        rows.clear();
    }

    pub fn clear(rows: *Rows) void {
        rows.list.clearRetainingCapacity();
        _ = rows.scratch.reset(.retain_capacity);
    }
};

fn encodeFields(a: std.mem.Allocator, attributes: []const Attribute, schema: Schema, name: []const u8, given: []const Field) ![]const u8 {
    const values = try a.alloc([]const u8, attributes.len);
    for (values, attributes) |*value, attribute| value.* = if (attribute.derived) &.{@backingInt(Value.Tag.derived)} else &.{@backingInt(Value.Tag.omitted)};
    given: for (given) |field| {
        for (values, attributes) |*value, attribute| if (std.mem.eql(u8, attribute.name, field.name)) {
            value.* = field.value;
            continue :given;
        };
        std.debug.print("slopifc: {s} has no attribute {s} in {t}\n", .{ name, field.name, schema });
        return error.Slopifc;
    }
    var out: std.Io.Writer.Allocating = .init(a);
    try out.writer.writeInt(u32, @intCast(values.len), .little);
    for (values) |value| try out.writer.writeAll(value);
    return out.written();
}

pub const Transaction = struct {
    model: Model,
    token: u64,

    /// One entity with all its attributes as a tuple of plain values, see `put`.
    pub fn create(t: Transaction, name: []const u8, attributes: anytype) !u64 {
        var out: std.Io.Writer.Allocating = .init(t.model.arena);
        try put(&out.writer, attributes);
        const row = request(c.SlopIfcEditTypedCreate, .{ .type_name = name, .value_wire_version = 1, .attributes = out.written()[1..] });
        var id: u64 = 0;
        try t.model.done("create_typed", .{ t.token, &row, 1, &id });
        return id;
    }

    /// One entity with its attributes by name: `try tx.createNamed(&names, "IfcWall", .{ .GlobalId = guid, .Name = "Wall" })`.
    pub fn createNamed(t: Transaction, names: *Names, name: []const u8, attributes: anytype) !u64 {
        return t.createFields(names, 0, name, try named(t.model.arena, attributes));
    }

    /// `createNamed` with names that are only known when it runs. Of two fields with one name the last counts. `id` is a reserved one, or 0.
    pub fn createFields(t: Transaction, names: *Names, id: u64, name: []const u8, given: []const Field) !u64 {
        const attributes = try names.of(t.model.arena, name);
        const bytes = try encodeFields(t.model.arena, attributes, names.schema, name, given);
        const row = request(c.SlopIfcEditTypedCreate, .{ .id = id, .type_name = name, .value_wire_version = 1, .attributes = bytes });
        if (id != 0) {
            try t.model.done("create_typed_at", .{ t.token, &row, 1 });
            return id;
        }
        var new: u64 = 0;
        try t.model.done("create_typed", .{ t.token, &row, 1, &new });
        return new;
    }

    /// Changes one attribute, counted from 0.
    pub fn set(t: Transaction, id: u64, index: u32, value: anytype) !void {
        var out: std.Io.Writer.Allocating = .init(t.model.arena);
        try put(&out.writer, value);
        const edit = request(c.SlopIfcAttributeEdit, .{ .entity_id = id, .attribute_index = index, .value_wire_version = 1, .value = out.written() });
        try t.model.done("stage_attributes", .{ t.token, &edit, 1 });
    }

    /// `Model.bulk` as a part of this transaction.
    pub fn bulk(t: Transaction, comptime name: []const u8, columns: anytype) !Made {
        const options: c.SlopIfcEditBuilderOptions = .{
            .base = request(c.SlopIfcEditOptions, .{ .descriptor_size = @sizeOf(c.SlopIfcEditBuilderOptions), .flags = c.SLOPIFC_EDIT_STAGE_BUILDER }),
            .token = t.token,
        };
        return .from(t.model.arena, try t.model.call(name, .{ &columns, &options.base }));
    }

    /// One call for many rows is much faster than many calls.
    pub fn createMany(t: Transaction, rows: []const Row) ![]const u64 {
        const ids = try t.model.arena.alloc(u64, rows.len);
        const all = try t.encoded(rows, 0);
        try t.model.done("create_typed", .{ t.token, all.ptr, all.len, ids.ptr });
        return ids;
    }

    /// The first of `count` free ids, for entities that refer to each other.
    pub fn reserve(t: Transaction, count: u64) !u64 {
        var first: u64 = 0;
        try t.model.done("reserve_ids", .{ t.token, count, &first });
        return first;
    }

    /// Fills reserved ids: the rows get `first`, `first + 1` ...
    pub fn createAt(t: Transaction, first: u64, rows: []const Row) !void {
        const all = try t.encoded(rows, first);
        try t.model.done("create_typed_at", .{ t.token, all.ptr, all.len });
    }

    pub fn publish(t: Transaction) !void {
        (try t.model.call("publish_transaction", .{ t.token, &request(c.SlopIfcEditOptions, .{}) })).release();
    }

    fn encoded(t: Transaction, rows: []const Row, first: u64) ![]c.SlopIfcEditTypedCreate {
        const all = try t.model.arena.alloc(c.SlopIfcEditTypedCreate, rows.len);
        for (all, rows, 0..) |*to, row, i| {
            var out: std.Io.Writer.Allocating = .init(t.model.arena);
            try put(&out.writer, row[1]);
            to.* = request(c.SlopIfcEditTypedCreate, .{ .id = if (first == 0) 0 else first + i, .type_name = row[0], .value_wire_version = 1, .attributes = out.written()[1..] });
        }
        return all;
    }
};

/// Owned semantic comparison. Read the summary before consuming product and detail
/// pages. An empty product page alone does not mean two models are equivalent.
pub fn compare(from: Model, to: Model) !Comparison {
    const current = request(c.SlopIfcEditViewSelector, .{});
    var before: ?*c.SlopIfcEditView = null;
    var after: ?*c.SlopIfcEditView = null;
    try from.done("view_acquire_pair", .{ &current, to.handle, &current, &before, &after });
    defer c.slopifc_native_edit_view_release(before);
    defer c.slopifc_native_edit_view_release(after);
    const result = try invoke("compare_views", .{ before, after, null, null });
    errdefer result.release();
    var view = std.mem.zeroes(c.SlopIfcEditCompareView);
    try check(c.slopifc_native_edit_result_compare_view(result.handle, &view, @sizeOf(@TypeOf(view))), null);
    return .{ .result = result, .summary = items(u8, view.content_summary) };
}

pub const Comparison = struct {
    result: Result,
    summary: []const u8,

    pub fn release(self: Comparison) void {
        self.result.release();
    }

    pub const Pages = struct {
        report: Result,
        kind: u32,
        cursor: ?c.SlopIfcEditCompareCursor = null,
        done: bool = false,

        /// Each page owns its JSON buffer. Parsed strings borrow that buffer.
        pub fn next(self: *Pages) !?Result {
            if (self.done) return null;
            const query = request(c.SlopIfcEditComparePageRequest, .{ .kind = self.kind, .section = -1, .entry_kind = -1, .product = -1, .side = -1, .status = -1, .category = -1 });
            const start: ?*const c.SlopIfcEditCompareCursor = if (self.cursor) |*p| p else null;
            var end = std.mem.zeroes(c.SlopIfcEditCompareCursor);
            const page = try invoke("compare_page", .{ self.report.handle, &query, start, &end });
            self.done = std.mem.allEqual(u8, &end.bytes, 0);
            self.cursor = end;
            return page;
        }
    };

    pub fn pages(self: Comparison, kind: enum { entries, products }) Pages {
        return .{ .report = self.result, .kind = if (kind == .entries) c.SLOPIFC_EDIT_COMPARE_ENTRIES else c.SLOPIFC_EDIT_COMPARE_PRODUCTS };
    }
};

/// Parse only the requested georeferencing fields. The reader owns the parsed
/// IFC and releases it before returning. Avoid serializing a large model twice.
pub fn georeferencing(model: Model, comptime T: type) !T {
    var result: Result = .{ .handle = null };
    var saved: ?*c.SlopIfcEditSave = null;
    try model.done("save_buffered", .{ &request(c.SlopIfcEditOptions, .{}), &result.handle, &saved });
    defer result.release();
    defer c.slopifc_native_edit_release_save(saved);
    const data = try result.bytes();
    var file: ?*c.SlopIfcFile = null;
    try checkRead(c.slopifc_native_open_bytes(data.ptr, data.len, &file));
    defer c.slopifc_native_close(file);
    var geo: ?*c.SlopIfcGeoreferencing = null;
    try checkRead(c.slopifc_native_georeferencing(file, &geo));
    defer c.slopifc_native_georeferencing_close(geo);
    var json: c.SlopIfcText = undefined;
    try checkRead(c.slopifc_native_georeferencing_json(geo, &json));
    return std.json.parseFromSliceLeaky(T, model.arena, items(u8, json), .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
}

/// Every part of a file as triangles, in metres.
pub fn triangles(arena: std.mem.Allocator, path: []const u8) ![]const [3][3]f64 {
    var file: ?*c.SlopIfcFile = null;
    try checkRead(c.slopifc_native_open_path(path.ptr, path.len, &file));
    defer c.slopifc_native_close(file);
    const curves = request(c.SlopIfcCurveQuality, .{ .chord_error_metres = 0.0005, .max_angle_radians = 0.35, .max_segments = 4096 });
    const options = request(c.SlopIfcGeometryOptions, .{ .flags = c.SLOPIFC_SCOPE_BUILDING | c.SLOPIFC_SUBTRACT_OPENINGS, .curve_quality = &curves });
    var geometry: ?*c.SlopIfcGeometry = null;
    try checkRead(c.slopifc_native_geometry_prepare(file, &options, null, &geometry, null));
    defer c.slopifc_geometry_close(geometry);

    const g = c.slopifc_geometry_descriptor(geometry).*;
    var corners: std.ArrayList([3]f64) = .empty;
    for (items(u32, g.instance_geometry_indices), 0..) |shape, i| {
        // One shape can stand in many places: a matrix of 16 numbers for each.
        const m = items(f32, g.instance_matrices)[16 * i ..][0..16];
        const vertices = items(f32, items(c.SlopIfcSpan, g.vertex_chunks)[items(u32, g.geometry_vertex_chunk_indices)[shape]]);
        const indices = items(u32, items(c.SlopIfcSpan, g.index_chunks)[items(u32, g.geometry_index_chunk_indices)[shape]]);
        for (indices[items(u32, g.geometry_index_offsets)[shape]..][0..items(u32, g.geometry_index_counts)[shape]]) |at| {
            const v: @Vector(3, f64) = vertices[at * g.vertex_stride ..][0..3].*;
            var corner: [3]f64 = undefined;
            for (&corner, 0..) |*x, k| x.* = m[k] * v[0] + m[k + 4] * v[1] + m[k + 8] * v[2] + m[k + 12];
            try corners.append(arena, corner);
        }
    }
    return @ptrCast(corners.items);
}

/// What a span of the C interface points to. An empty one has no pointer.
pub fn items(comptime T: type, s: anytype) []const T {
    return if (s.len == 0) &.{} else @as([*]const T, @ptrCast(@alignCast(s.ptr)))[0..@intCast(s.len)];
}

/// What a building command answers.
pub const Output = struct {
    json: std.json.Value,

    pub fn id(output: Output, name: []const u8) u64 {
        const found = output.json.object.get(name) orelse std.debug.panic("the answer has no {s}, only {any}", .{ name, output.json.object.keys() });
        return @intCast(found.integer);
    }
};

/// A result of the C interface. Release it; its bytes and rows end with it.
pub const Result = struct {
    handle: ?*c.SlopIfcEditResult,

    pub fn release(result: Result) void {
        c.slopifc_native_edit_result_release(result.handle);
    }

    pub fn bytes(result: Result) ![]const u8 {
        var view = std.mem.zeroes(c.SlopIfcEditResultView);
        try check(c.slopifc_native_edit_result_view(result.handle, &view, @sizeOf(@TypeOf(view))), null);
        return items(u8, view.bytes);
    }

    pub fn read(result: Result) !c.SlopIfcEditReadView {
        var view = std.mem.zeroes(c.SlopIfcEditReadView);
        try check(c.slopifc_native_edit_result_read_view(result.handle, &view, @sizeOf(@TypeOf(view))), null);
        return view;
    }

    pub fn created(result: Result) !c.SlopIfcEditCreatedView {
        var view = std.mem.zeroes(c.SlopIfcEditCreatedView);
        try check(c.slopifc_native_edit_result_created_view(result.handle, &view, @sizeOf(@TypeOf(view))), null);
        return view;
    }
};

/// Any `slopifc_native_edit_<name>(args..., &result, &error)`.
pub fn invoke(comptime name: []const u8, args: anytype) !Result {
    var out: ?*c.SlopIfcEditResult = null;
    var err: ?*c.SlopIfcEditError = null;
    try check(@call(.auto, @field(c, "slopifc_native_edit_" ++ name), args ++ .{ &out, &err }), err);
    return .{ .handle = out };
}

/// A request struct of the C interface with version and size filled in. Slices become its spans:
/// `[]const [3]f64` for points and directions, enums and bools of one byte for kinds and flags, text for bytes.
pub fn request(comptime T: type, fields: anytype) T {
    var to = std.mem.zeroes(T);
    @field(to, std.meta.fieldNames(T)[0]) = 1; // abi_version, or version
    to.descriptor_size = @sizeOf(T);
    set(&to, fields);
    return to;
}

fn set(to: anytype, fields: anytype) void {
    inline for (comptime std.meta.fieldNames(@TypeOf(fields))) |name| {
        const value = @field(fields, name);
        const To = @TypeOf(@field(to, name));
        if (@typeInfo(To) != .@"struct" or @TypeOf(value) == To) {
            @field(to, name) = value;
        } else if (@hasField(To, "ptr")) {
            @field(to, name) = span(To, value);
        } else set(&@field(to, name), value);
    }
}

pub fn span(comptime T: type, slice: anytype) T {
    return if (@hasField(T, "len")) .{ .ptr = @ptrCast(slice), .len = slice.len } else .{ .ptr = @ptrCast(slice), .count = slice.len };
}

fn spans(arena: std.mem.Allocator, texts: []const []const u8) ![]const c.SlopIfcEditBytes {
    const all = try arena.alloc(c.SlopIfcEditBytes, texts.len);
    for (all, texts) |*to, text| to.* = span(c.SlopIfcEditBytes, text);
    return all;
}

/// Prints what went wrong and returns an error.
pub fn check(status: anytype, err: ?*c.SlopIfcEditError) error{Slopifc}!void {
    if (status == 0) return;
    defer c.slopifc_native_edit_error_release(err);
    var view = std.mem.zeroes(c.SlopIfcEditErrorView);
    _ = c.slopifc_native_edit_error_view(err, &view, @sizeOf(@TypeOf(view)));
    std.debug.print("slopifc: {s} (code {d}) at row {d}, entity #{d}, column {s}\n", .{ part(view.reason), status, view.request_index, view.entity_id, part(view.column) });
    return error.Slopifc;
}

/// `check` for the functions that only read files: `slopifc_native_open_path`, `slopifc_native_geometry_prepare` ...
pub fn checkRead(status: u32) error{Slopifc}!void {
    if (status == 0) return;
    std.debug.print("slopifc: {s} (code {d})\n", .{ c.slopifc_native_last_error(), status });
    return error.Slopifc;
}

fn part(b: c.SlopIfcEditBytes) []const u8 {
    return if (b.len == 0) "-" else b.ptr[0..@intCast(b.len)];
}
