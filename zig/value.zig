//! Immutable, arena-owned values shared by evaluation and lowering.
const std = @import("std");
const units = @import("units.zig");
const Allocator = std.mem.Allocator;
const Text = []const u8;
/// Large immutable maps and lexical scopes keep their order in the slice.
/// A closure sees only the prefix that existed at its definition.
pub const Index = struct {
    slots: std.StringHashMapUnmanaged(usize) = .empty,

    pub fn create(a: Allocator, count: usize) !?*Index {
        if (count <= 16) return null;
        const index = try a.create(Index);
        index.* = .{};
        try index.slots.ensureTotalCapacity(a, @intCast(count));
        return index;
    }

    pub fn build(a: Allocator, fields: anytype) !?*Index {
        const idx = try create(a, fields.len) orelse return null;
        for (fields, 0..) |f, i| idx.slots.putAssumeCapacity(f.name, i);
        return idx;
    }

    pub fn find(index: ?*const Index, fields: anytype, key: Text) ?usize {
        if (index) |idx| {
            const i = idx.slots.get(key) orelse return null;
            return if (i < fields.len) i else null;
        }
        for (fields, 0..) |f, i| if (eq(f.name, key)) return i;
        return null;
    }
};
pub const Field = struct { name: Text, value: Value };
pub const Level = struct {
    name: Text,
    elevation: f64,
    base: ?f64 = null,
    pub fn jsonStringify(l: Level, w: *std.json.Stringify) std.json.Stringify.Error!void {
        if (l.base) |z| return w.write(.{ .name = l.name, .elevation = l.elevation, .base = z });
        return w.write(.{ .name = l.name, .elevation = l.elevation });
    }
};
pub const Span = struct { file: Text, line: usize, column: usize };
pub const Record = struct {
    name: Text,
    fields: []const Field,
    schema: ?[]const Field = null,
    at: ?Span = null,

    // Source coordinates belong to diagnostics and preview, never the plan.
    pub fn jsonStringify(r: Record, w: *std.json.Stringify) std.json.Stringify.Error!void {
        return w.write(.{ .name = r.name, .fields = r.fields, .schema = r.schema });
    }
};
pub const Schema = struct { name: Text, fields: []const Field };
pub const Value = union(enum) {
    text: Text,
    symbol: Text,
    boolean: bool,
    scalar: f64,
    length: f64,
    angle: f64,
    pressure: f64,
    density: f64,
    conductivity: f64,
    specific_heat: f64,
    level: Level,
    tuple: []const Value,
    list: []const Value,
    map: []const Field,
    module: []const Field,
    closure: *const anyopaque,
    builtin: Text,
    record: Record,
    schema: Schema,

    pub fn jsonStringify(self: Value, writer: *std.json.Stringify) std.json.Stringify.Error!void {
        try writer.beginObject();
        try writer.objectField(@tagName(self));
        switch (self) {
            .closure, .module, .schema, .builtin => return error.WriteFailed,
            inline else => |item| try writer.write(item),
        }
        try writer.endObject();
    }
};
pub fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}
pub fn get(fields: []const Field, key: Text) ?Value {
    for (fields) |f| if (eq(f.name, key)) return f.value;
    return null;
}
pub fn field(v: Value, key: Text) ?Value {
    if (v == .record and v.record.schema == null and eq(v.record.name, "layers") and eq(key, "thickness")) {
        const items = get(v.record.fields, "items") orelse return null;
        if (items != .list or items.list.len == 0) return null;
        var total: f64 = 0;
        for (items.list) |item| {
            const layer = @import("layers.zig").Layer.parse(item) catch return null;
            const next = total + layer.thickness;
            if (!std.math.isFinite(next) or next <= total) return null;
            total = next;
        }
        return .{ .length = total };
    }
    if (v == .record and v.record.schema == null and eq(v.record.name, "material")) {
        if (units.measurement(key)) |m| if (eq(key, m.name)) {
            const stored = get(v.record.fields, m.legacy) orelse return null;
            if (stored != .scalar) return null;
            return switch (m.dimension) {
                inline else => |tag| @unionInit(Value, @tagName(tag), stored.scalar),
            };
        };
    }
    return get(switch (v) {
        .record => v.record.fields,
        .map => v.map,
        .module => v.module,
        else => return null,
    }, key);
}
fn point(v: Value, n: usize) bool {
    if (v != .tuple or v.tuple.len != n) return false;
    for (v.tuple) |x| if (x != .length) return false;
    return true;
}
fn matches(v: Value, t: Text) bool {
    if (eq(t, "integer")) return v == .scalar and @trunc(v.scalar) == v.scalar;
    if (eq(t, "bool")) return v == .boolean;
    if (eq(t, "point2")) return point(v, 2);
    if (eq(t, "point3")) return point(v, 3);
    if (eq(t, "points2")) {
        if (v != .list) return false;
        for (v.list) |x| if (!point(x, 2)) return false;
        return true;
    }
    return eq(@tagName(v), t);
}
pub const numeric_helpers = "count ceil_count floor_count text round_to sin cos tan atan2 sqrt abs min max mod";
pub const collection_helpers = "map merge lookup to_map repeat filter runs";
pub fn known(t: Text, options: Text) bool {
    var it = std.mem.tokenizeScalar(u8, options, ' ');
    while (it.next()) |k| if (eq(t, k)) return true;
    return false;
}
const Signature = struct { name: Text, required: Text, optional: Text = "" };
pub const signatures = [_]Signature{
    .{ .name = "grid", .required = "name x y", .optional = "extension elevation frame" },
    .{ .name = "to_survey", .required = "survey point" },
    .{ .name = "to_model", .required = "survey point" },
    .{ .name = "survey_map", .required = "anchor easting northing elevation", .optional = "grid_bearing second crs vertical_datum true_north scale checks tolerance" },
    .{ .name = "control_mark", .required = "name point surveyed" },
    .{ .name = "project", .required = "model", .optional = "grid grids levels survey" },
    .{ .name = "level", .required = "name elevation" },
    .{ .name = "material", .required = "name", .optional = "category density conductivity specific_heat young_modulus poisson_ratio yield_strength appearance properties density_kg_m3 conductivity_w_mk specific_heat_j_kgk young_modulus_pa yield_strength_pa" },
    .{ .name = "physical", .required = "material", .optional = "density density_kg_m3" },
    .{ .name = "thermal", .required = "material", .optional = "conductivity specific_heat conductivity_w_mk specific_heat_j_kgk" },
    .{ .name = "mechanical", .required = "material", .optional = "young_modulus poisson_ratio yield_strength young_modulus_pa yield_strength_pa" },
    .{ .name = "appearance", .required = "material colour" },
    .{ .name = "properties", .required = "material name fields" },
    .{ .name = "material_name", .required = "material" },
    .{ .name = "rgb", .required = "red green blue", .optional = "opacity" },
    .{ .name = "layer", .required = "material thickness" },
    .{ .name = "layers", .required = "name items" },
    .{ .name = "residential.plot", .required = "street frontage depth setback trees", .optional = "identity location" },
    .{ .name = "residential.storey_plan", .required = "level partitions joins openings" },
    .{ .name = "residential.gable", .required = "pitch tile dormer chimney" },
    .{ .name = "residential.garage", .required = "width start finish floor pitch" },
    .{ .name = "residential.straight_stair", .required = "risers going start well" },
    .{ .name = "residential.detached", .required = "plot name size hall foundation ground first loft brick roof garage stair rooms furniture", .optional = "materials constructions" },
};

fn fail(a: Allocator, msg: *Text, comptime format: Text, args: anytype) error{InvalidArguments} {
    msg.* = std.fmt.allocPrint(a, format, args) catch "invalid arguments";
    return error.InvalidArguments;
}

fn emptyGroup(v: Value) bool {
    var item = v;
    while (item == .record and item.record.schema == null) {
        if (eq(item.record.name, "assemble")) return item.record.fields.len == 0;
        if (!eq(item.record.name, "place") and !eq(item.record.name, "move")) break;
        item = get(item.record.fields, "0") orelse break;
    }
    return false;
}

pub fn call(a: Allocator, fn_value: Value, args: []const Value, kwargs: []const Field, msg: *Text) !Value {
    if (fn_value == .schema) {
        const s = fn_value.schema;
        if (args.len != 0) return fail(a, msg, "{s} requires named fields", .{s.name});
        for (kwargs) |f| if (get(s.fields, f.name) == null) return fail(a, msg, "unknown field {s}.{s}", .{ s.name, f.name });
        for (s.fields) |f| {
            const v = get(kwargs, f.name) orelse return fail(a, msg, "missing field {s}.{s}", .{ s.name, f.name });
            if (!matches(v, f.value.symbol)) return fail(a, msg, "{s}.{s} expects {s}, got {s}", .{ s.name, f.name, f.value.symbol, @tagName(v) });
        }
        return .{ .record = .{ .name = s.name, .fields = try a.dupe(Field, kwargs), .schema = s.fields } };
    }
    if (fn_value != .builtin) return fail(a, msg, "expected callable value", .{});
    const name = fn_value.builtin;
    if (eq(name, "record")) {
        if (args.len != 0 or kwargs.len == 0 or kwargs.len > 128) return fail(a, msg, "record expects 1-128 named fields", .{});
        for (kwargs) |f| if (f.value != .symbol or !known(f.value.symbol, "length angle pressure density conductivity specific_heat scalar integer symbol text bool level point2 point3 points2")) return fail(a, msg, "invalid field type for {s}", .{f.name});
        return .{ .schema = .{ .name = "", .fields = try a.dupe(Field, kwargs) } };
    }
    if (eq(name, "level") and args.len == 1 and kwargs.len == 0 and args[0] == .length) return .{ .level = .{ .name = "", .elevation = args[0].length } };
    if (eq(name, "assemble")) {
        const members = if (args.len == 0) kwargs else if (args.len == 1 and args[0] == .map and kwargs.len == 0) args[0].map else return fail(a, msg, "assemble needs named members or a keyed map. Pipe a list of (text, value) pairs through to_map().", .{});
        var count: usize = 0;
        for (members) |m| count += @intFromBool(!emptyGroup(m.value));
        if (count == members.len and args.len == 1) return .{ .record = .{ .name = name, .fields = members } };
        const kept = try a.alloc(Field, count);
        var i: usize = 0;
        for (members) |m| {
            if (emptyGroup(m.value)) continue;
            kept[i] = m;
            i += 1;
        }
        return .{ .record = .{ .name = name, .fields = kept } };
    }
    const fields = try a.alloc(Field, args.len + kwargs.len);
    @memcpy(fields[args.len..], kwargs);
    for (signatures) |sig| {
        if (!eq(name, sig.name)) continue;
        var it = std.mem.tokenizeScalar(u8, sig.required, ' ');
        var i: usize = 0;
        while (it.next()) |key| : (i += 1) {
            const v = get(kwargs, key);
            if (i < args.len) {
                if (v != null) return fail(a, msg, "duplicate {s}.{s}", .{ name, key });
                fields[i] = .{ .name = key, .value = args[i] };
            } else if (v == null) return fail(a, msg, "missing {s}.{s}", .{ name, key });
        }
        if (i < args.len) return fail(a, msg, "too many arguments for {s}", .{name});
        for (kwargs) |kw| if (!known(kw.name, sig.required) and !known(kw.name, sig.optional)) return fail(a, msg, "unknown {s}.{s}", .{ name, kw.name });
        if (eq(name, "level")) {
            const key = get(fields, "name").?;
            const z = get(fields, "elevation").?;
            if (key != .text or std.mem.trim(u8, key.text, " \t\r\n").len == 0 or z != .length) return fail(a, msg, "level expects a name and length", .{});
            return .{ .level = .{ .name = key.text, .elevation = z.length } };
        }
        // Normalize both spellings before checking duplicate assignments, including
        // assignments made in an earlier stage. Never mutate caller-owned fields.
        if (known(name, "material physical thermal mechanical")) {
            for (fields, 0..) |*f, index| {
                const m = units.measurement(f.name) orelse continue;
                if (get(fields[0..index], m.legacy) != null) return fail(a, msg, "material field {s} already assigned", .{m.name});
                if (f.value == .scalar and eq(f.name, m.legacy)) continue;
                if (!eq(@tagName(f.value), @tagName(m.dimension)))
                    return fail(a, msg, "{s} expects {s} (e.g. {s}), got {s}", .{ f.name, @tagName(m.dimension), m.example, @tagName(f.value) });
                const si = switch (f.value) {
                    .pressure, .density, .conductivity, .specific_heat => |n| n,
                    else => return fail(a, msg, "invalid measurement {s}", .{f.name}),
                };
                f.* = .{ .name = m.legacy, .value = .{ .scalar = si } };
            }
        }
        const target = get(fields, "material");
        const product = eq(name, "properties") and (target.? == .map or (target.? == .record and target.?.record.schema == null and !eq(target.?.record.name, "material")));
        const result = if (!product and known(name, "physical thermal mechanical appearance properties"))
            try materialStage(a, name, fields, msg)
        else
            Value{ .record = .{ .name = name, .fields = fields } };
        if (known(name, "to_survey to_model")) return @import("coordinates.zig").convert(a, result, msg);
        try @import("coordinates.zig").validate(a, result, msg);
        const mat = @import("material.zig");
        if (eq(name, "material_name")) {
            const m = mat.Material.parse(get(fields, "material").?) catch return fail(a, msg, "material_name expects a valid material or nonempty name", .{});
            return .{ .text = m.name };
        }
        if (eq(name, "rgb")) {
            _ = mat.parseAppearance(result) catch return fail(a, msg, "rgb expects integer channels from 0 to 255 and opacity from 0 to 1", .{});
        }
        if (eq(result.record.name, "material")) {
            _ = mat.Material.parse(result) catch |err| {
                const reason: Text = switch (err) {
                    error.InvalidPoissonRatio => "poisson_ratio must be greater than 0 and less than 0.5",
                    error.InvalidMaterialAppearance => "appearance must be an rgb value",
                    error.ExpectedMaterialText => "name and category must be nonempty text",
                    error.ExpectedPositiveMaterialProperty => "density, conductivity, specific heat, modulus and strength must be positive",
                    error.ReservedMaterialPropertySet => "choose a project property set name outside Pset_ and Slopifc_Mechanical",
                    error.InvalidMaterialProperties => "properties expects named sets of text, boolean or numeric values with supported units",
                    error.DuplicateMaterialProperty => "use unique property set and property names",
                    else => "supply a valid material definition",
                };
                return fail(a, msg, "{s}: {s}", .{ name, reason });
            };
        }
        return result;
    }
    if (!known(name, "assemble part host place at move wall rect walls circle chs extrude frame line arc polyline sweep rectangle ring profile panel box aggregate join cut slab space opening")) return fail(a, msg, "unknown function {s}", .{name});
    if (eq(name, "rect") or (eq(name, "move") and args.len > 0 and @import("coordinates.zig").is(args[0], "rect"))) {
        const move = eq(name, "move");
        if (kwargs.len != 0 or args.len != @as(usize, if (move) 3 else 2)) return fail(a, msg, "use rect(width, depth) and move(plan, dx, dy)", .{});
        for (args[@intFromBool(move)..]) |n| if (n != .length) return fail(a, msg, "rect: expected lengths", .{});
        const rect = try a.alloc(Field, 4);
        if (move) {
            @memcpy(rect, args[0].record.fields);
            rect[0].value.length += args[1].length;
            rect[1].value.length += args[2].length;
        } else {
            if (args[0].length <= 0 or args[1].length <= 0) return fail(a, msg, "rect: use positive dimensions", .{});
            rect[0] = .{ .name = "x", .value = .{ .length = 0 } };
            rect[1] = .{ .name = "y", .value = .{ .length = 0 } };
            rect[2] = .{ .name = "width", .value = args[0] };
            rect[3] = .{ .name = "depth", .value = args[1] };
        }
        return .{ .record = .{ .name = "rect", .fields = rect } };
    }
    const keys = [_]Text{ "0", "1", "2", "3" };
    for (args, 0..) |v, i| fields[i] = .{ .name = if (i < keys.len) keys[i] else try std.fmt.allocPrint(a, "{d}", .{i}), .value = v };
    return .{ .record = .{ .name = name, .fields = fields } };
}

/// Append to a named set by copying only the maps on the modified path.
/// The original set stays valid when a library value is used in several pipes.
pub fn extendSet(a: Allocator, sets: []const Field, name: Value, fields: Value, msg: *Text) !Value {
    if (name != .text or fields != .map or fields.map.len == 0)
        return fail(a, msg, "properties expects a set name and a nonempty map", .{});
    for (sets, 0..) |set, i| {
        if (!eq(set.name, name.text)) continue;
        for (fields.map) |f| {
            if (get(set.value.map, f.name) != null)
                return fail(a, msg, "duplicate property {s}.{s}", .{ set.name, f.name });
        }
        const updated = try a.dupe(Field, sets);
        updated[i].value = .{ .map = try std.mem.concat(a, Field, &.{ set.value.map, fields.map }) };
        return .{ .map = updated };
    }
    const added = Field{ .name = name.text, .value = fields };
    return .{ .map = try std.mem.concat(a, Field, &.{ sets, &.{added} }) };
}

/// All stages lower to the constructor's ordinary fields. The caller validates
/// the result once with the same rules as a direct material(...) declaration.
fn materialStage(a: Allocator, stage: Text, args: []const Field, msg: *Text) !Value {
    const input = get(args, "material").?;
    const m = @import("material.zig").Material.parse(input) catch
        return fail(a, msg, "{s} expects a material as its first argument", .{stage});
    if (args.len == 1) return fail(a, msg, "{s} expects at least one named measurement", .{stage});
    const bare = [_]Field{.{ .name = "name", .value = .{ .text = m.name } }};
    const original: []const Field = if (input == .text) &bare else input.record.fields;
    const result = try a.alloc(Field, original.len + args.len - 1);
    @memcpy(result[0..original.len], original);
    var n = original.len;
    if (eq(stage, "properties")) {
        const sets = try extendSet(a, m.properties, get(args, "name").?, get(args, "fields").?, msg);
        for (result[0..n]) |*f| {
            if (eq(f.name, "properties")) {
                f.value = sets;
                break;
            }
        } else {
            result[n] = .{ .name = "properties", .value = sets };
            n += 1;
        }
    } else {
        for (args) |arg| {
            if (eq(arg.name, "material")) continue;
            const key = if (eq(stage, "appearance")) "appearance" else arg.name;
            if (get(result[0..n], key) != null)
                return fail(a, msg, "material field {s} already assigned", .{key});
            result[n] = .{ .name = key, .value = arg.value };
            n += 1;
        }
    }
    return .{ .record = .{ .name = "material", .fields = result[0..n] } };
}

test "typed constructors reject missing dimensions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var msg: Text = "";
    const spec = Value{ .schema = .{ .name = "Size", .fields = &.{.{ .name = "width", .value = .{ .symbol = "length" } }} } };
    try std.testing.expectError(error.InvalidArguments, call(arena.allocator(), spec, &.{}, &.{.{ .name = "width", .value = .{ .scalar = 1 } }}, &msg));
    try std.testing.expect(std.mem.indexOf(u8, msg, "Size.width") != null);
}

test "material stages preserve constructor fields, custom sets and source values" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: Text = "";
    const name = Value{ .text = "Studio steel" };
    const colour = try call(a, .{ .builtin = "rgb" }, &.{ .{ .scalar = 34 }, .{ .scalar = 66 }, .{ .scalar = 76 } }, &.{}, &msg);
    const finish = [_]Field{
        .{ .name = "PowderCoated", .value = .{ .boolean = true } },
        .{ .name = "FilmThickness", .value = .{ .length = 0.00008 } },
        .{ .name = "ColourCode", .value = .{ .text = "Teal 04" } },
    };
    const sets = [_]Field{
        .{ .name = "StudioFinish", .value = .{ .map = &finish } },
        .{ .name = "Source", .value = .{ .map = &.{.{ .name = "Revision", .value = .{ .scalar = 2 } }} } },
    };
    const attrs = [_]Field{
        .{ .name = "category", .value = .{ .text = "Steel" } },
        .{ .name = "density_kg_m3", .value = .{ .scalar = 7850 } },
        .{ .name = "conductivity_w_mk", .value = .{ .scalar = 50 } },
        .{ .name = "specific_heat_j_kgk", .value = .{ .scalar = 470 } },
        .{ .name = "young_modulus_pa", .value = .{ .scalar = 210e9 } },
        .{ .name = "poisson_ratio", .value = .{ .scalar = 0.3 } },
        .{ .name = "yield_strength_pa", .value = .{ .scalar = 355e6 } },
        .{ .name = "appearance", .value = colour },
        .{ .name = "properties", .value = .{ .map = &sets } },
    };
    const direct = try call(a, .{ .builtin = "material" }, &.{name}, &attrs, &msg);
    const base = try call(a, .{ .builtin = "material" }, &.{name}, attrs[0..1], &msg);
    var pipe = try call(a, .{ .builtin = "physical" }, &.{base}, attrs[1..2], &msg);
    pipe = try call(a, .{ .builtin = "thermal" }, &.{pipe}, attrs[2..4], &msg);
    pipe = try call(a, .{ .builtin = "mechanical" }, &.{pipe}, attrs[4..7], &msg);
    pipe = try call(a, .{ .builtin = "appearance" }, &.{ pipe, colour }, &.{}, &msg);
    const partial = try call(a, .{ .builtin = "properties" }, &.{ pipe, .{ .text = sets[0].name }, .{ .map = finish[0..1] } }, &.{}, &msg);
    pipe = try call(a, .{ .builtin = "properties" }, &.{ partial, .{ .text = sets[1].name }, sets[1].value }, &.{}, &msg);
    pipe = try call(a, .{ .builtin = "properties" }, &.{}, &.{
        .{ .name = "fields", .value = .{ .map = finish[1..] } },
        .{ .name = "material", .value = pipe },
        .{ .name = "name", .value = .{ .text = sets[0].name } },
    }, &msg);
    try std.testing.expect(field(base, "density_kg_m3") == null);
    const old = field(partial, "properties").?.map;
    try std.testing.expectEqual(1, old.len);
    try std.testing.expectEqual(1, old[0].value.map.len);
    try std.testing.expectEqualStrings(try std.json.Stringify.valueAlloc(a, direct, .{}), try std.json.Stringify.valueAlloc(a, pipe, .{}));
}

test "material stages reject empty, duplicate, misnamed and invalid updates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var msg: Text = "";
    const item = Value{ .text = "Clay" };
    const density = Field{ .name = "density_kg_m3", .value = .{ .scalar = 1800 } };
    const base = try call(a, .{ .builtin = "physical" }, &.{item}, &.{density}, &msg);
    try std.testing.expectError(error.InvalidArguments, call(a, .{ .builtin = "physical" }, &.{base}, &.{density}, &msg));
    try std.testing.expect(std.mem.find(u8, msg, "already assigned") != null);
    try std.testing.expectError(error.InvalidArguments, call(a, .{ .builtin = "thermal" }, &.{base}, &.{}, &msg));
    try std.testing.expectError(error.InvalidArguments, call(a, .{ .builtin = "thermal" }, &.{base}, &.{density}, &msg));
    try std.testing.expectError(error.InvalidArguments, call(a, .{ .builtin = "appearance" }, &.{ base, item }, &.{}, &msg));
    try std.testing.expectError(error.InvalidArguments, call(a, .{ .builtin = "mechanical" }, &.{base}, &.{.{ .name = "poisson_ratio", .value = .{ .scalar = 0.8 } }}, &msg));
    const set = Value{ .text = "Source" };
    const props = Value{ .map = &.{.{ .name = "Revision", .value = .{ .scalar = 2 } }} };
    const completed = try call(a, .{ .builtin = "properties" }, &.{ base, set, props }, &.{}, &msg);
    try std.testing.expectError(error.InvalidArguments, call(a, .{ .builtin = "properties" }, &.{ completed, set, props }, &.{}, &msg));
    try std.testing.expect(std.mem.find(u8, msg, "Source.Revision") != null);
    try std.testing.expectError(error.InvalidArguments, call(a, .{ .builtin = "properties" }, &.{ completed, set, .{ .map = &.{} } }, &.{}, &msg));
    try std.testing.expectError(error.InvalidArguments, call(a, .{ .builtin = "properties" }, &.{ base, .{ .text = "Pset_Common" }, props }, &.{}, &msg));
    try std.testing.expectError(error.InvalidArguments, call(a, .{ .builtin = "properties" }, &.{ .{ .scalar = 0 }, set, props }, &.{}, &msg));
}
