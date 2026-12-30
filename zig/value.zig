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
pub const Field = struct {
    name: Text,
    value: Value,
    key_at: ?*const Span = null,

    pub fn jsonStringify(f: Field, w: *std.json.Stringify) std.json.Stringify.Error!void {
        return w.write(.{ .name = f.name, .value = f.value });
    }
};
pub const Level = struct {
    name: Text,
    elevation: f64,
    base: ?f64 = null,
    pub fn jsonStringify(l: Level, w: *std.json.Stringify) std.json.Stringify.Error!void {
        if (l.base) |z| return w.write(.{ .name = l.name, .elevation = l.elevation, .base = z });
        return w.write(.{ .name = l.name, .elevation = l.elevation });
    }
};
pub const Span = struct {
    file: Text,
    line: usize,
    column: usize,
    caller: ?*const Span = null,

    pub fn primary(self: Span) Span {
        return if (self.caller) |c| c.* else self;
    }
};
// A declaration may be read once to place many copies of one opening.
// A shared helper argument still points to its declaration for navigation,
// but has no exclusive use that the editor can safely rewrite.
pub const Binding = struct { declaration: Span, use: ?Span };

pub const Record = struct {
    name: Text,
    fields: []const Field,
    positional: usize = 0,
    schema: ?[]const Field = null,
    at: ?Span = null,
    // Direct binding supplied to at(centre), for the editor's solved value.
    centre_binding: ?*const Binding = null,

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
    area: f64,
    volume: f64,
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
        // A flat pipeline may produce a deep plan. Start a fresh JSON writer
        // before the standard writer's 256-container stack fills up.
        if (writer.indent_level >= 240) {
            try writer.beginWriteRaw();
            try std.json.Stringify.value(self, .{}, writer.writer);
            return writer.endWriteRaw();
        }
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
pub const numeric_helpers = "count ceil_count floor_count text round_to sin cos tan atan2 sqrt abs direction lerp min max mod";
pub const collection_helpers = "map merge lookup to_map repeat filter runs scan";
pub const constraint_calls = "lock clearance constrain align coincident equal parallel perpendicular fix";

// Resolving a path or a feature needs the particular assembly. Until then
// a reference is an ordinary immutable value, including in library functions.
pub const reference_features = [_]struct { names: Text, help: Text }{
    .{ .names = "min_x centre_x max_x min_y centre_y max_y min_z centre_z max_z", .help = "Low, centre or high plane of the element's bounds along a model axis." },
    .{ .names = "left right", .help = "The low or high X side. For an opening follow the wall from start to end." },
    .{ .names = "front back", .help = "The low or high Y side in the model." },
    .{ .names = "bottom base top", .help = "Lower or upper face along the model Z axis." },
    .{ .names = "centre", .help = "The centre point of the element." },
    .{ .names = "axis", .help = "The element's direction in plan, for instance the line of a wall." },
    .{ .names = "start end", .help = "The first or last point of the authored wall line." },
    .{ .names = "interior exterior", .help = "The inside or outside face of the wall, following its direction." },
    .{ .names = "left_jamb start_jamb", .help = "The jamb nearer the start of the opening's wall." },
    .{ .names = "right_jamb end_jamb", .help = "The jamb nearer the end of the opening's wall." },
    .{ .names = "sill head", .help = "The bottom or top of the opening." },
    .{ .names = "start_sill end_sill start_head end_head", .help = "Corner of the opening at its sill or head, along the authored wall direction." },
    .{ .names = "width depth height", .help = "A dimension for equal or fix." },
};
pub fn referenceHelp(key: Text) ?Text {
    for (reference_features) |group| if (known(key, group.names)) return group.help;
    return null;
}
pub fn known(t: Text, options: Text) bool {
    var it = std.mem.tokenizeScalar(u8, options, ' ');
    while (it.next()) |k| if (eq(t, k)) return true;
    return false;
}
// The editor and evaluator use the same call shapes. A trailing "?" marks
// an optional argument, a colon a named one, and "..." an open set of keys.
pub const Primitive = struct { Text, Text, Text };
pub const geometry_calls = [_]Primitive{
    .{ "part", "code? kind: role:? material:? body: nominal_diameter:? nominal_length:?", "Make a typed product from one solid or a list. Fasteners and reinforcing bars can declare their nominal diameter and length." },
    .{ "aggregate", "group kind role:? code:?", "Create one parent product for the group. For doors and windows, code: names a shared catalogue type." },
    .{ "cut", "component holes", "Cut keyed rings vertically through overlapping products." },
    .{ "place", "component where? from:? turn:? about:? on:?", "Place a component, solid or frame at a point or frame, optionally on a level. With from:, that point or plane of it lands there. Turn about a direction (default +Z) before translating." },
    .{ "move", "body dx dy? dz?", "Translate a plan, section, solid, component or frame by dx, dy and dz, or by one pair or triple of lengths." },
    .{ "rect", "width depth", "A footprint with fields x, y, width and depth." },
    .{ "walls", "footprint thickness from: to: material:? line:?", "Make one joined wall for each edge of a rect or ring, counterclockwise. line: is the part of the wall on the outline: :outside, :middle (default), :inside or a distance from the outside." },
    .{ "wall", "start end thickness from: to: material:? line:?", "Draw a wall through two points between levels or roofs. Layers run right to left and the right side is the outside. line: is the part of the wall on the points: :outside, :middle (default), :inside or a distance from the outside." },
    .{ "join", "group", "Join wall ends at corners and T junctions." },
    .{ "ref", "path", "Name a product or opening relative to the group. Select a feature as in ref(\"front/door\").right_jamb." },
    .{ "constrain", "group first second distance:?", "Keep the second reference a signed distance from the first. The default distance is zero. Use fix to hold either element in place." },
    .{ "align", "group first second offset:?", "Align two references, optionally moving the second relative to the first by a signed offset." },
    .{ "coincident", "group first second", "Bring two reference points together." },
    .{ "equal", "group first second", "Keep two supported dimensions equal, for example two widths." },
    .{ "parallel", "group first second", "Keep two axes parallel in plan." },
    .{ "perpendicular", "group first second", "Keep two axes at right angles in plan." },
    .{ "fix", "group element", "Hold an element or a selected feature at its authored value while solving constraints." },
    .{ "lock", "group follower face reference target offset:?", "Keep one element aligned to another. Use :min_x, :centre_x or :max_x (also y and z). A signed offset shifts the follower along that model axis." },
    .{ "clearance", "group first second axis: min:", "Require a minimum gap from the high side of the first element to the low side of the second along :x, :y or :z. Neither element moves." },
    .{ "slab", "plan thickness top: material:?", "Build a slab below the top level, with layers bottom to top." },
    .{ "space", "plan name from: to: allow_overlap:?", "Bound a room by a plan and two levels or roofs. Set allow_overlap: true to omit this space from room overlap warnings." },
    .{ "host", "wall openings? walls:...", "Attach a map of openings to a wall, a list of maps to a group in the order of its walls, or maps by wall key." },
    .{ "at", "opening station", "Locate the opening centre along the wall from its start." },
    .{ "opening", "width height? sill:? fill:?", "Define an opening by width and height, or by one section drawn with X along the wall and Y up, and an optional single product to fill it." },
    .{ "circle", "diameter", "Draw a circular section by diameter." },
    .{ "chs", "diameter wall:", "Define a circular hollow section by diameter and wall thickness." },
    .{ "profile", "outline holes:?", "Draw a section with a ring and optional ring or circle holes, each moved to its place." },
    .{ "named_profile", "section name", "Name a stock section shared by extrusions and straight sweeps of different lengths. Each name identifies one section." },
    .{ "frame", "origin z: x:", "Project X perpendicular to Z to form a right-handed frame. Read its origin and its unit directions x, y and z." },
    .{ "rectangle", "width depth", "Draw a centred rectangular section." },
    .{ "ring", "points", "Close a simple polygon of 2D points." },
    .{ "offset", "outline by", "Move every edge of a rect or ring out by a distance, or in by a negative one. A rect stays a rect." },
    .{ "clip", "piece outline holes:?", "Keep what lies inside an outline and outside its holes. A rect or ring gives a list of sections, a pair of points a list of pairs." },
    .{ "slopes", "outline pitch overhang:?", "Raise a plane from every edge of a rect or ring and cut each where it meets the others. Give one pitch or a list with one for each edge, 90deg for a gable. Returns a key, the pitch and the 3D points of each face." },
    .{ "line", "start end", "Directed segment between two 3D points." },
    .{ "arc", "start through end", "Circular bend through three points in order." },
    .{ "polyline", "points", "Connect 3D points with straight segments and mitred corners. Repeat the first point to close the loop." },
    .{ "curve", "points", "Pass smoothly through 3D points. Repeat the first point to close the loop." },
    .{ "sweep", "section path x:?", "Sweep any section along a line, arc, polyline or curve. Round sections need no X direction. Use the plane normal on an arc." },
    .{ "revolve", "section angle:?", "Turn a section about its own Y axis, which becomes the solid's Z. A full turn unless an angle is given." },
    .{ "loft", "sections", "Join rings of 3D points with equal counts, point to point. The first and last are flat ends, or one point." },
    .{ "surface", "rows thickness", "Grow a grid of 3D points into a skin. Rows from south to north, each from west to east, grow upward." },
    .{ "subtract", "solid cuts", "Take one solid or a list of solids out of a solid." },
    .{ "extrude", "section length", "Extrude a section along positive Z." },
    .{ "panel", "points thickness edges:?", "Grow a flat face by its normal thickness, with :square or :plumb edges." },
    .{ "box", "width depth height centred:?", "Fill positive X, Y and Z. Use centred: true to centre the base on the origin." },
    .{ "building", "component name", "Make the component a building on the site, with a storey for each level used in it. Its levels count from where it stands." },
    .{ "feed", "group from to... back:?", "Connect products by their paths in the group, in the direction of flow. One side of each step is one product. `*` stands for any key. With back: true the flow runs from the last to the first." },
    .{ "system", "component name role:?", "Put every duct, pipe, cable, fitting, terminal and piece of equipment of the component in a named system." },
    .{ "stage", "name built:? removed:? days:? start:? finish:?", "One step of the works: the paths it builds and removes, its working days and its dates as text such as \"2027-03-01\"." },
    .{ "stages", "model steps", "State the works as a list of stages in order. Paths are read from the model." },
    .{ "revision", "model label reason:? date:?", "Name the issue this file is, with the reason and the date as text such as \"2027-03-01\"." },
};
pub const move_help = "move: give a pair or triple of lengths, or dx, dy and dz";
pub fn geometryCall(name: Text) ?Text {
    for (geometry_calls) |entry| if (eq(name, entry[0])) return entry[1];
    return null;
}
fn checkGeometry(a: Allocator, msg: *Text, name: Text, n: usize, kwargs: []const Field) !void {
    const shape = geometryCall(name) orelse return fail(a, msg, "unknown function {s}", .{name});
    var it = std.mem.tokenizeScalar(u8, shape, ' ');
    var pos: usize = 0;
    var named: usize = 0;
    var open = false;
    while (it.next()) |token| {
        if (std.mem.endsWith(u8, token, "...")) {
            // A positional slot that repeats takes at least one value.
            open = std.mem.findScalar(u8, token, ':') == null;
            if (open and n <= pos) return fail(a, msg, "{s}: missing {s}", .{ name, token[0 .. token.len - 3] });
            break;
        }
        const optional = token[token.len - 1] == '?';
        const slot = token[0 .. token.len - @intFromBool(optional)];
        if (slot[slot.len - 1] == ':') {
            const key = slot[0 .. slot.len - 1];
            if (get(kwargs, key) != null) named += 1 else if (!optional) return fail(a, msg, "{s}: missing {s}:", .{ name, key });
        } else {
            if (n <= pos and !optional) return fail(a, msg, "{s}: missing {s}", .{ name, slot });
            if (optional and get(kwargs, slot) != null and (eq(slot, "code") or eq(slot, "where"))) {
                if (n > pos) return fail(a, msg, "{s}: duplicate {s}", .{ name, slot });
                named += 1;
            }
            pos += 1;
        }
    }
    if (n > pos and !open) return fail(a, msg, "{s}: got {d} positional arguments, expected at most {d}", .{ name, n, pos });
    if (named != kwargs.len and !eq(name, "host")) {
        for (kwargs) |kw| {
            var tokens = std.mem.tokenizeScalar(u8, shape, ' ');
            while (tokens.next()) |token| {
                if (eq(kw.name, std.mem.trimEnd(u8, token, ":?")) and std.mem.findScalar(u8, token, ':') != null) break;
            } else return fail(a, msg, "{s}: unknown argument {s}. Use {s}({s})", .{ name, kw.name, name, shape });
        }
    }
}
/// A calendar date written as text, "2027-03-01".
pub fn date(v: Value) bool {
    if (v != .text or v.text.len != 10 or v.text[4] != '-' or v.text[7] != '-') return false;
    const year = std.fmt.parseInt(u16, v.text[0..4], 10) catch return false;
    const month = std.fmt.parseInt(u8, v.text[5..7], 10) catch return false;
    const day = std.fmt.parseInt(u8, v.text[8..10], 10) catch return false;
    if (month < 1 or month > 12 or day < 1) return false;
    const leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0);
    const days = [_]u8{ 31, if (leap) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    return day <= days[month - 1];
}
fn nonblank(v: Value) bool {
    return v == .text and std.mem.trim(u8, v.text, " \t\r\n").len != 0;
}
/// What a stage, a revision or a connection says is checked where it is written.
fn checkInformation(a: Allocator, msg: *Text, name: Text, args: []const Value, kwargs: []const Field) !void {
    if (eq(name, "feed")) {
        if (args.len < 3) return fail(a, msg, "feed: name at least two products, the source first", .{});
        for (args[1..]) |path| if (!nonblank(path)) return fail(a, msg, "feed: a path is text such as \"main\" or \"taps/*/neck\"", .{});
    }
    if (known(name, "system stage") and !nonblank(args[if (eq(name, "system")) 1 else 0])) return fail(a, msg, "{s}: the name is nonempty text", .{name});
    if (eq(name, "building") and !nonblank(args[1])) return fail(a, msg, "building: the name is nonempty text such as \"Office\"", .{});
    if (eq(name, "revision") and !nonblank(args[1])) return fail(a, msg, "revision: the label is nonempty text such as \"B\"", .{});
    if (eq(name, "stages")) {
        if (args[1] != .list or args[1].list.len == 0) return fail(a, msg, "stages: supply a list of stage(...) values", .{});
        for (args[1].list) |step| if (step != .record or step.record.schema != null or !eq(step.record.name, "stage")) return fail(a, msg, "stages: supply a list of stage(...) values", .{});
    }
    for (kwargs) |kw| {
        if (known(kw.name, "built removed")) {
            const paths: []const Value = if (kw.value == .list) kw.value.list else &.{kw.value};
            for (paths) |path| if (!nonblank(path)) return fail(a, msg, "stage: {s}: takes a path or a list of paths, such as \"floors/*/walls\"", .{kw.name});
        } else if (eq(kw.name, "days")) {
            if (kw.value != .scalar or kw.value.scalar < 1 or @trunc(kw.value.scalar) != kw.value.scalar or kw.value.scalar > 100000) return fail(a, msg, "stage: days: is a whole number of days, at least 1", .{});
        } else if (known(kw.name, "start finish date")) {
            if (!date(kw.value)) return fail(a, msg, "{s}: {s}: is a date as text, such as \"2027-03-01\"", .{ name, kw.name });
        } else if (eq(kw.name, "reason")) {
            if (!nonblank(kw.value)) return fail(a, msg, "revision: reason: is nonempty text", .{});
        } else if (eq(kw.name, "role") and kw.value != .symbol) {
            return fail(a, msg, "system: role: is a symbol such as :heating", .{});
        } else if (eq(kw.name, "back") and kw.value != .boolean) return fail(a, msg, "feed: back: expects true or false", .{});
    }
    if (eq(name, "stage")) if (get(kwargs, "start")) |start| if (get(kwargs, "finish")) |finish| {
        if (std.mem.order(u8, finish.text, start.text) == .lt) return fail(a, msg, "stage \"{s}\": finish {s} is before start {s}", .{ args[0].text, finish.text, start.text });
    };
}
const Signature = struct { name: Text, required: Text, optional: Text = "" };
pub const signatures = [_]Signature{
    .{ .name = "fail", .required = "message" },
    .{ .name = "grid", .required = "name x y", .optional = "extension elevation frame" },
    .{ .name = "to_survey", .required = "survey point" },
    .{ .name = "to_model", .required = "survey point" },
    .{ .name = "survey_map", .required = "anchor easting northing elevation", .optional = "grid_bearing second crs vertical_datum true_north scale checks tolerance" },
    .{ .name = "control_mark", .required = "name point surveyed" },
    .{ .name = "project", .required = "model", .optional = "grid grids levels survey identity" },
    .{ .name = "level", .required = "name elevation" },
    .{ .name = "material", .required = "name", .optional = "category density conductivity specific_heat young_modulus poisson_ratio yield_strength appearance properties density_kg_m3 conductivity_w_mk specific_heat_j_kgk young_modulus_pa yield_strength_pa" },
    .{ .name = "physical", .required = "material", .optional = "density density_kg_m3" },
    .{ .name = "thermal", .required = "material", .optional = "conductivity specific_heat conductivity_w_mk specific_heat_j_kgk" },
    .{ .name = "mechanical", .required = "material", .optional = "young_modulus poisson_ratio yield_strength young_modulus_pa yield_strength_pa" },
    .{ .name = "appearance", .required = "material colour" },
    .{ .name = "properties", .required = "material name fields" },
    .{ .name = "quantities", .required = "component name fields" },
    .{ .name = "material_name", .required = "material" },
    .{ .name = "rgb", .required = "red green blue", .optional = "opacity" },
    .{ .name = "layer", .required = "material thickness" },
    .{ .name = "layers", .required = "name items" },
};

fn fail(a: Allocator, msg: *Text, comptime format: Text, args: anytype) error{InvalidArguments} {
    msg.* = std.fmt.allocPrint(a, format, args) catch "invalid arguments";
    return error.InvalidArguments;
}

pub fn emptyGroup(v: Value) bool {
    var item = v;
    while (item == .record and item.record.schema == null) {
        if (eq(item.record.name, "assemble")) return item.record.fields.len == 0;
        if (!known(item.record.name, "place move aggregate join properties quantities building feed system stages revision")) break;
        const key = if (eq(item.record.name, "properties")) "material" else if (eq(item.record.name, "quantities")) "component" else "0";
        item = get(item.record.fields, key) orelse break;
    }
    if (item != .map) return false;
    for (item.map) |entry| if (!emptyGroup(entry.value)) return false;
    return true;
}

pub fn call(a: Allocator, fn_value: Value, args: []const Value, kwargs: []const Field, msg: *Text) !Value {
    if (fn_value == .schema) {
        const s = fn_value.schema;
        if (args.len != 0) return fail(a, msg, "{s} requires named fields", .{s.name});
        for (kwargs) |f| if (get(s.fields, f.name) == null) return fail(a, msg, "unknown field {s}.{s}", .{ s.name, f.name });
        for (s.fields) |f| {
            const v = get(kwargs, f.name) orelse return fail(a, msg, "missing field {s}.{s}", .{ s.name, f.name });
            if (!matches(v, f.value.symbol)) {
                if (eq(f.value.symbol, "points2")) return fail(a, msg, "{s}.{s} expects a list of plan points (x, y)", .{ s.name, f.name });
                return fail(a, msg, "{s}.{s} expects {s}, got {s}", .{ s.name, f.name, f.value.symbol, @tagName(v) });
            }
        }
        return .{ .record = .{ .name = s.name, .fields = try a.dupe(Field, kwargs), .schema = s.fields } };
    }
    if (fn_value != .builtin) return fail(a, msg, "expected callable value", .{});
    const name = fn_value.builtin;
    if (eq(name, "record")) {
        if (args.len != 0 or kwargs.len == 0 or kwargs.len > 128) return fail(a, msg, "record expects 1-128 named fields", .{});
        for (kwargs) |f| if (f.value != .symbol or !known(f.value.symbol, "length area volume angle pressure density conductivity specific_heat scalar integer symbol text bool level point2 point3 points2")) return fail(a, msg, "invalid field type for {s}", .{f.name});
        return .{ .schema = .{ .name = "", .fields = try a.dupe(Field, kwargs) } };
    }
    if (eq(name, "level") and args.len == 1 and kwargs.len == 0 and args[0] == .length) return .{ .level = .{ .name = "", .elevation = args[0].length } };
    if (eq(name, "assemble")) {
        const members = if (args.len == 0) kwargs else if (args.len == 1 and args[0] == .map and kwargs.len == 0) args[0].map else return fail(a, msg, "assemble needs named members or a keyed map. Pipe a list of (text, value) pairs through to_map().", .{});
        const kept = try a.alloc(Field, members.len);
        var count: usize = 0;
        for (members) |m| {
            if (emptyGroup(m.value)) continue;
            kept[count] = m;
            count += 1;
        }
        return .{ .record = .{ .name = name, .fields = kept[0..count] } };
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
        if (eq(name, "fail")) {
            const message = get(fields, "message").?;
            if (message != .text or std.mem.trim(u8, message.text, " \t\r\n").len == 0)
                return fail(a, msg, "fail expects a nonempty text message", .{});
            return fail(a, msg, "{s}", .{message.text});
        }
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
    try checkGeometry(a, msg, name, args.len, kwargs);
    if (eq(name, "ref") and (args[0] != .text or std.mem.trim(u8, args[0].text, " \r\n\t").len == 0))
        return fail(a, msg, "ref: give a nonempty element path as text, for example ref(\"front/door\")", .{});
    if (eq(name, "place") and get(kwargs, "about") != null and get(kwargs, "turn") == null)
        return fail(a, msg, "place: about: needs turn: with an angle", .{});
    if (known(name, "building feed system stage stages revision")) try checkInformation(a, msg, name, args, kwargs);
    if (eq(name, "move")) {
        const one = args.len == 2 and args[1] == .tuple;
        const by = if (one) args[1].tuple else args[1..];
        if (!point(.{ .tuple = by }, 2) and !point(.{ .tuple = by }, 3)) return fail(a, msg, move_help, .{});
        if (one) return call(a, fn_value, try std.mem.concat(a, Value, &.{ args[0..1], by }), kwargs, msg);
    }
    const plane = known(name, "move place") and @import("coordinates.zig").is(args[0], "frame");
    if (plane and get(kwargs, "on") != null) return fail(a, msg, "place: a frame belongs to no storey and takes no on:. Place the component on the level", .{});
    if (eq(name, "box")) if (get(kwargs, "centred")) |v| {
        if (v != .boolean) return fail(a, msg, "box: centred: expects true or false", .{});
    };
    if (eq(name, "space")) if (get(kwargs, "allow_overlap")) |v| {
        if (v != .boolean) return fail(a, msg, "space: allow_overlap: expects true or false", .{});
    };
    if (eq(name, "rect") or (eq(name, "move") and args.len > 0 and @import("coordinates.zig").is(args[0], "rect"))) {
        const move = eq(name, "move");
        if (move and args.len != 3) return fail(a, msg, "move: a plan, ring or section moves in its own plane. Give dx and dy, or a pair of lengths", .{});
        if (!move and args.len != 2) return fail(a, msg, "use rect(width, depth)", .{});
        for (args[@intFromBool(move)..]) |n| if (n != .length) return fail(a, msg, "rect: expected lengths", .{});
        const rect = try a.alloc(Field, 4);
        if (move) {
            @memcpy(rect, args[0].record.fields);
            rect[0].value.length += args[1].length;
            rect[1].value.length += args[2].length;
        } else {
            for (args, 0..) |dim, i| if (dim.length <= 0)
                return fail(a, msg, "rect: {s} is {d} mm. It must be greater than zero. The other dimension is {d} mm.", .{ if (i == 0) @as(Text, "width") else "depth", @import("geometry.zig").mm(dim.length), @import("geometry.zig").mm(args[1 - i].length) });
            rect[0] = .{ .name = "x", .value = .{ .length = 0 } };
            rect[1] = .{ .name = "y", .value = .{ .length = 0 } };
            rect[2] = .{ .name = "width", .value = args[0] };
            rect[3] = .{ .name = "depth", .value = args[1] };
        }
        return .{ .record = .{ .name = "rect", .fields = rect } };
    }
    if (eq(name, "clip")) return clip(a, args[0], args[1], get(kwargs, "holes"), msg);
    if (eq(name, "offset")) return offset(a, args[0], args[1], msg);
    if (eq(name, "slopes")) return slopes(a, args[0], args[1], get(kwargs, "overhang"), msg);
    const keys = [_]Text{ "0", "1", "2", "3" };
    for (args, 0..) |v, i| fields[i] = .{ .name = if (i < keys.len) keys[i] else try std.fmt.allocPrint(a, "{d}", .{i}), .value = v };
    const result = Value{ .record = .{ .name = name, .fields = fields, .positional = args.len } };
    const frames = @import("frames.zig");
    return if (plane) frames.moved(a, result) catch |err| fail(a, msg, "{s}: {s}", .{ name, frames.reason(err) }) else result;
}

fn offset(a: Allocator, outline: Value, by: Value, msg: *Text) !Value {
    const is = @import("coordinates.zig").is;
    const g = @import("geometry.zig");
    const plan = @import("plan.zig");
    if (by != .length) return fail(a, msg, "offset: the distance is a length such as 150mm, or -150mm to move in", .{});
    const ring = try corners(a, "offset", outline, msg);
    const d = by.length;
    const moved = try plan.offset(a, ring, d) orelse {
        const most = @floor(@abs(try plan.furthest(a, ring, d)) * 1000 + 1e-6);
        return fail(a, msg, "offset: moved {s} by {d} mm this outline closes up or meets itself. It can move {d} mm at most", .{ if (d < 0) "in" else "out", g.mm(@abs(d)), most });
    };
    if (is(outline, "rect")) {
        const rect = try a.dupe(Field, outline.record.fields);
        for (rect, [_]f64{ -d, -d, 2 * d, 2 * d }) |*side, more| side.value.length += more;
        return .{ .record = .{ .name = "rect", .fields = rect } };
    }
    return ringOf(a, moved);
}
/// The counterclockwise corners of a rect or ring, moved or not.
pub fn corners(a: Allocator, name: Text, outline: Value, msg: *Text) ![]const [2]f64 {
    if (!isOutline(outline)) return fail(a, msg, "{s}: give a rect or a ring", .{name});
    return @import("geometry.zig").outline(a, outline) catch |err| switch (err) {
        error.OutOfMemory => err,
        error.ExpectedPlanShift => fail(a, msg, "{s}: an outline moves in its own plane. Give move dx and dy", .{name}),
        else => fail(a, msg, "{s}: use a simple ring of at least three distinct 2D points, without repeating the first", .{name}),
    };
}
pub fn isOutline(v: Value) bool {
    const is = @import("coordinates.zig").is;
    var base = v;
    while (is(base, "move")) base = base.record.fields[0].value;
    return is(base, "rect") or is(base, "ring");
}
/// The key of an edge: a side of a rect, or its place in a ring.
pub fn sideKey(a: Allocator, outline: Value, i: usize) !Text {
    if (@import("coordinates.zig").is(outline, "rect")) return ([_]Text{ "south", "east", "north", "west" })[i];
    return std.fmt.allocPrint(a, "{d}", .{i});
}
fn pair(a: Allocator, p: [2]f64) !Value {
    return .{ .tuple = try a.dupe(Value, &.{ .{ .length = p[0] }, .{ .length = p[1] } }) };
}
pub fn pairs(a: Allocator, ring: []const [2]f64) !Value {
    const points = try a.alloc(Value, ring.len);
    for (points, ring) |*p, q| p.* = try pair(a, q);
    return .{ .list = points };
}
fn ringOf(a: Allocator, ring: []const [2]f64) !Value {
    return .{ .record = .{ .name = "ring", .fields = try a.dupe(Field, &.{.{ .name = "0", .value = try pairs(a, ring) }}) } };
}
fn clip(a: Allocator, piece: Value, outline: Value, holes: ?Value, msg: *Text) !Value {
    const c = @import("clip.zig");
    const ring = try corners(a, "clip", outline, msg);
    const raw = holes orelse Value{ .list = &.{} };
    if (raw != .list) return fail(a, msg, "clip: holes: takes a list of rects or rings", .{});
    const cuts = try a.alloc([]const [2]f64, raw.list.len);
    for (cuts, raw.list) |*cut, h| cut.* = try corners(a, "clip: holes:", h, msg);
    if (piece == .tuple and piece.tuple.len == 2 and point(piece.tuple[0], 2) and point(piece.tuple[1], 2)) {
        const ends = piece.tuple;
        const from = [2]f64{ ends[0].tuple[0].length, ends[0].tuple[1].length };
        const to = [2]f64{ ends[1].tuple[0].length, ends[1].tuple[1].length };
        if (@abs(from[0] - to[0]) + @abs(from[1] - to[1]) <= 0.00001) return fail(a, msg, "clip: a line needs two distinct points", .{});
        const lines = try c.segment(a, from, to, ring, cuts);
        const out = try a.alloc(Value, lines.len);
        for (out, lines) |*o, l| o.* = .{ .tuple = try a.dupe(Value, &.{ try pair(a, l[0]), try pair(a, l[1]) }) };
        return .{ .list = out };
    }
    if (!isOutline(piece)) return fail(a, msg, "clip: give a rect, a ring or a pair of 2D points", .{});
    const pieces = c.cell(a, try corners(a, "clip", piece, msg), ring, cuts) catch |err| return switch (err) {
        error.OutOfMemory => err,
        else => fail(a, msg, "clip: this cell meets the outline in a shape too fine to draw. Move the grid a little", .{}),
    };
    const out = try a.alloc(Value, pieces.len);
    for (out, pieces) |*o, p| {
        const inner = try a.alloc(Value, p.holes.len);
        for (inner, p.holes) |*h, r| h.* = try ringOf(a, r);
        o.* = .{ .record = .{ .name = "profile", .fields = try a.dupe(Field, &.{ .{ .name = "0", .value = try ringOf(a, p.outer) }, .{ .name = "holes", .value = .{ .list = inner } } }) } };
    }
    return .{ .list = out };
}

fn slopes(a: Allocator, outline: Value, pitch: Value, overhang: ?Value, msg: *Text) !Value {
    const s = @import("slopes.zig");
    const ring = try corners(a, "slopes", outline, msg);
    const edges = try a.alloc(s.Edge, ring.len);
    const out = overhang orelse Value{ .length = 0 };
    for ([_]Value{ pitch, out }, [_]Text{ "pitch", "overhang" }) |v, what| if (v == .list and v.list.len != ring.len)
        return fail(a, msg, "slopes: the list has {d} {s} values and the outline {d} edges. Give one for each edge, in the order of the corners", .{ v.list.len, what, ring.len });
    for (edges, 0..) |*edge, i| {
        const p = if (pitch == .list) pitch.list[i] else pitch;
        const o = if (out == .list) out.list[i] else out;
        if (p != .angle or p.angle < 0.5 or p.angle > 90)
            return fail(a, msg, "slopes: a pitch is an angle from 0.5deg to 90deg. 90deg is a gable", .{});
        if (o != .length or o.length < 0) return fail(a, msg, "slopes: overhang: is a length, at least 0, or a list with one for each edge", .{});
        edge.* = .{ .run = if (p.angle > 90 - 1e-6) 0 else 1 / @tan(std.math.degreesToRadians(p.angle)), .out = o.length };
    }
    const faces = s.faces(a, ring, edges) catch |err| return switch (err) {
        error.OutOfMemory => err,
        error.NoSlope => fail(a, msg, "slopes: every edge is a gable. Give at least one a pitch below 90deg", .{}),
        error.Overhang => fail(a, msg, "slopes: with this overhang the eaves meet each other. Make it smaller", .{}),
        error.InLine => fail(a, msg, "slopes: two neighbouring edges lie in one line. Give them the same pitch and overhang", .{}),
        error.Open => fail(a, msg, "slopes: part of the outline is left between gables. Give one of its edges a slope", .{}),
        else => fail(a, msg, "slopes: two edges meet at an angle too fine to draw. Move a corner a little", .{}),
    };
    const result = try a.alloc(Value, faces.len);
    for (result, faces, 0..) |*r, face, i| {
        // Keys as walls gives them. A second piece over one edge has -2.
        var again: usize = 1;
        for (faces[0..i]) |f| again += @intFromBool(f.edge == face.edge);
        const key = try sideKey(a, outline, face.edge);
        const points = try a.alloc(Value, face.points.len);
        for (points, face.points) |*q, p| q.* = .{ .tuple = try a.dupe(Value, &.{ .{ .length = p[0] }, .{ .length = p[1] }, .{ .length = p[2] } }) };
        r.* = .{ .tuple = try a.dupe(Value, &.{
            .{ .text = if (again == 1) key else try std.fmt.allocPrint(a, "{s}-{d}", .{ key, again }) },
            if (pitch == .list) pitch.list[face.edge] else pitch,
            .{ .list = points },
        }) };
    }
    return .{ .list = result };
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
