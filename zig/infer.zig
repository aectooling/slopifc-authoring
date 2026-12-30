//! Structural inference over immutable syntax. Never execute a skipped branch.
const std = @import("std");
const Node = @import("parser.zig").Node;
const units = @import("units.zig");
const Index = @import("value.zig").Index;
const eq = @import("value.zig").eq;
const Text = []const u8;
const Alloc = std.mem.Allocator;
pub const Field = struct { name: Text, ty: Type };
/// What a value is to an architect, for colours. Coarser than a type, and known
/// where the type is not. A list or map is what its items are.
pub const Look = enum {
    unknown,
    quantity,
    shape,
    product,
    level,
    material,
    text,
    function,

    fn both(x: Look, y: Look) Look {
        return if (x == .unknown or x == y) y else if (y == .unknown) x else .unknown;
    }
};
/// Looks by the place of a name, one-based as in the syntax tree.
pub const Looks = struct {
    file: Text,
    found: std.AutoHashMapUnmanaged([2]usize, Look) = .empty,
    /// Functions tried with unknown arguments, for the ones nobody calls.
    tried: std.AutoHashMapUnmanaged(*const Node, void) = .empty,
};
pub const Type = struct {
    name: Text = "",
    fields: []const Field = &.{},
    index: ?*Index = null,
    function: ?*const Closure = null,
    schema: ?*const Node = null,
    constructor: bool = false,
    of: Look = .unknown,
    pub fn look(t: Type) Look {
        if (t.function != null or t.constructor) return .function;
        if (t.of != .unknown) return t.of;
        if (numeric(t.name)) return .quantity;
        if (vector(t.name) or one(t.name, "solid profile path points2 frame reference feature")) return .shape;
        if (one(t.name, "level grid survey_map control_mark")) return .level;
        if (one(t.name, "material layers")) return .material;
        if (one(t.name, "text symbol")) return .text;
        if (eq(t.name, "project")) return .product;
        return .unknown;
    }
    pub fn get(t: Type, key: Text) Type {
        if (Index.find(t.index, t.fields, key)) |i| return t.fields[i].ty;
        if (t.schema == null and eq(t.name, "reference") and @import("value.zig").referenceHelp(key) != null) return named("feature");
        if (vector(t.name) and (one(key, "x y") or (eq(key, "z") and one(t.name, "point3 vector3"))))
            return named(if (one(t.name, "point2 point3")) "length" else "scalar");
        if (eq(t.name, "frame")) {
            if (eq(key, "origin")) return named("point3");
            if (one(key, "x y z")) return named("vector3");
        }
        if (eq(t.name, "layers")) {
            if (eq(key, "thickness")) return named("length");
            if (eq(key, "name")) return named("text");
            if (eq(key, "items")) return named("list");
        }
        if (eq(t.name, "material")) if (units.measurement(key)) |m| return named(if (eq(key, m.name)) @tagName(m.dimension) else "scalar");
        return .{};
    }
};
fn named(s: Text) Type {
    return .{ .name = s };
}
const Scope = struct {
    fields: []const Field,
    index: ?*Index = null,
    parent: ?*const Scope = null,
    fn lookup(s: *const Scope, key: Text) Type {
        var cur: ?*const Scope = s;
        while (cur) |p| : (cur = p.parent) if (Index.find(p.index, p.fields, key)) |i| return p.fields[i].ty;
        return .{};
    }
};
const Closure = struct { node: *const Node, file: Text, scope: *const Scope };
pub const Issue = struct { file: Text, node: *const Node, message: Text };
fn numeric(s: Text) bool {
    return eq(s, "scalar") or std.meta.stringToEnum(units.Dimension, s) != null;
}
fn vector(s: Text) bool {
    return one(s, "point2 point3 vector2 vector3");
}
fn vectorType(size: usize, length: bool) Type {
    return named(if (length) (if (size == 2) "point2" else "point3") else if (size == 2) "vector2" else "vector3");
}
fn one(s: Text, opts: Text) bool {
    var it = std.mem.tokenizeScalar(u8, opts, ' ');
    while (it.next()) |x| if (eq(x, s)) return true;
    return false;
}
// Shared with cursor completion. Keep unknown slots open for overloads.
pub fn dimension(name: Text, key: Text, index: usize) ?units.Dimension {
    if (one(name, "material physical thermal mechanical")) {
        if (units.measurement(key)) |m| return m.dimension;
    }
    if (eq(name, "survey_map") and one(key, "grid_bearing true_north")) return .angle;
    if (eq(name, "survey_map") and one(key, "easting northing elevation tolerance")) return .length;
    if (eq(name, "grid") and eq(key, "extension")) return .length;
    if ((eq(name, "align") and eq(key, "offset")) or (eq(name, "constrain") and eq(key, "distance"))) return .length;
    if (eq(name, "part") and one(key, "nominal_diameter nominal_length")) return .length;
    if (one(name, "sin cos tan")) return .angle;
    if ((eq(name, "place") and eq(key, "turn")) or (eq(name, "revolve") and eq(key, "angle"))) return .angle;
    if (one(name, "extrude surface") and index == 1) return .length;
    if (one(name, "move offset") and index > 0) return .length;
    // The first argument of an opening is a width or a section.
    if (eq(name, "opening") and ((key.len == 0 and index == 1) or eq(key, "sill"))) return .length;
    if (eq(name, "box") and eq(key, "centred")) return null;
    if (one(name, "circle chs rectangle rect box")) return .length;
    if (eq(name, "layer") and (eq(key, "thickness") or index == 1 and key.len == 0)) return .length;
    if (eq(name, "level") and (eq(key, "elevation") or index == 1 and key.len == 0)) return .length;
    return null;
}
pub const Check = struct {
    a: Alloc,
    file: Text,
    issue: ?Issue = null,
    steps: usize = 100000,
    depth: usize = 0,
    looks: ?*Looks = null,
    fn note(c: *Check, line: usize, column: usize, look: Look) !void {
        const looks = c.looks orelse return;
        if (look == .unknown or !eq(c.file, looks.file)) return;
        const slot = try looks.found.getOrPutValue(c.a, .{ line, column }, look);
        // A name that is one thing here and another there has no colour.
        if (slot.value_ptr.* != look) slot.value_ptr.* = .unknown;
    }
    fn path(c: *Check, n: *const Node, s: *const Scope) !void {
        if (c.looks == null) return;
        var parts = std.mem.splitScalar(u8, n.value, '.');
        var value = s.lookup(parts.next().?);
        try c.note(n.line, n.column, value.look());
        for (n.member_columns) |column| {
            value = value.get(parts.next() orelse return);
            try c.note(n.line, column, value.look());
        }
    }
    fn made(name: Text) Look {
        if (one(name, "part aggregate assemble cut wall walls join slab space host opening at")) return .product;
        if (one(name, "rect ring clip slopes")) return .shape;
        if (eq(name, "rgb")) return .material;
        return .unknown;
    }
    fn fail(c: *Check, n: *const Node, comptime pattern: Text, args: anytype) !Type {
        if (c.issue == null) c.issue = .{ .node = n, .file = c.file, .message = try std.fmt.allocPrint(c.a, pattern, args) };
        return .{};
    }
    fn frame(c: *Check, fields: []const Field, parent: ?*const Scope) !*Scope {
        const f = try c.a.create(Scope);
        f.* = .{ .fields = fields, .parent = parent };
        return f;
    }
    pub fn module(c: *Check, tree: *const Node, imports: []const Field) !Type {
        return c.forms(tree, try c.frame(imports, null));
    }
    fn forms(c: *Check, n: *const Node, parent: *const Scope) anyerror!Type {
        const fields = try c.a.alloc(Field, n.children.len);
        const index = try Index.create(c.a, fields.len);
        var count: usize = 0;
        var s = parent;
        for (n.children) |child| {
            if (child.kind == .import) continue;
            if (child.kind != .bind) {
                const result = try c.expr(child, s);
                if (n.kind == .block) return result;
                break;
            }
            var t = try c.expr(child.children[0], s);
            if (t.constructor and t.name.len == 0) t.name = child.value;
            try c.note(child.line, child.column, t.look());
            fields[count] = .{ .name = child.value, .ty = t };
            if (index) |idx| idx.slots.putAssumeCapacity(child.value, count);
            count += 1;
            const frame_ptr = try c.frame(fields[0..count], parent);
            frame_ptr.index = index;
            s = frame_ptr;
        }
        return .{ .name = "module", .fields = fields[0..count], .index = index };
    }
    fn resolve(s: *const Scope, text: Text) Type {
        var parts = std.mem.splitScalar(u8, text, '.');
        var value = s.lookup(parts.next().?);
        while (parts.next()) |p| {
            if (eq(value.name, "module") and p.len > 0 and p[0] == '_') return .{};
            value = value.get(p);
        }
        return value;
    }
    fn apply(c: *Check, n: *const Node, fnc: *const Closure, args: []const Field) anyerror!Type {
        const node = fnc.node;
        const required = node.requiredParams();
        const bound = try c.a.alloc(Field, node.params.len);
        for (node.params, bound) |param, *f| f.name = param;
        const index = try Index.build(c.a, bound);
        var positional: usize = 0;
        for (args) |arg| {
            if (arg.name.len == 0) {
                if (positional >= required) return c.fail(n, "expected at most {d} positional arguments. Pass parameters with defaults by name.", .{required});
                positional += 1;
            } else {
                const slot = Index.find(index, bound, arg.name) orelse return c.fail(n, "unknown parameter '{s}'", .{arg.name});
                if (slot < positional) return c.fail(n, "parameter '{s}' was already supplied", .{arg.name});
            }
        }
        const kwargs = args[positional..];
        const kw_index = try Index.build(c.a, kwargs);
        const prev = c.file;
        defer c.file = prev;
        for (bound, 0..) |*f, i| {
            if (i < positional) {
                f.ty = args[i].ty;
            } else if (Index.find(kw_index, kwargs, f.name)) |slot| {
                f.ty = kwargs[slot].ty;
            } else if (i < required) {
                return c.fail(n, "missing parameter '{s}'", .{f.name});
            } else {
                c.file = fnc.file;
                const prefix = try c.frame(bound[0..i], fnc.scope);
                prefix.index = index;
                f.ty = try c.expr(node.children[1 + i - required], prefix);
            }
        }
        c.file = fnc.file;
        const scope = try c.frame(bound, fnc.scope);
        scope.index = index;
        return c.expr(node.children[0], scope);
    }

    fn call(c: *Check, n: *const Node, s: *const Scope, pipe: ?Type) anyerror!Type {
        if (n.kind != .call) return .{};
        try c.path(n, s);
        var t = try c.given(n, s, pipe);
        if (t.of == .unknown and t.name.len == 0 and resolve(s, n.value).name.len == 0) t.of = made(n.value);
        return t;
    }
    /// What map gives. Only for colours, since it would find new errors.
    fn mapped(c: *Check, n: *const Node, args: []const Field) !Type {
        const callback = args[args.len - 1].ty.function orelse return .{ .name = args[0].ty.name };
        const inputs = try c.a.alloc(Field, callback.node.requiredParams());
        const item = args[0].ty.look();
        for (inputs) |*f| f.* = .{ .name = "", .ty = .{ .of = if (inputs.len > 1 and item == .shape) .quantity else if (inputs.len > 1) .unknown else item } };
        return .{ .name = args[0].ty.name, .of = (try c.apply(n, callback, inputs)).look() };
    }
    fn given(c: *Check, n: *const Node, s: *const Scope, pipe: ?Type) anyerror!Type {
        const name = n.value;
        const callee = resolve(s, name);
        const args = try c.a.alloc(Field, n.children.len + @as(usize, @intFromBool(pipe != null)));
        if (pipe) |p| args[0] = .{ .name = "", .ty = p };
        for (n.children, args[args.len - n.children.len ..], args.len - n.children.len..) |arg, *f, index| {
            const x = arg.children[0];
            const t = if (eq(name, "record") and x.kind == .symbol) named(if (eq(x.value, "integer")) "scalar" else x.value) else try c.expr(x, s);
            f.* = .{ .name = arg.value, .ty = t };
            if (callee.name.len == 0 and t.name.len != 0) {
                if (dimension(name, arg.value, index)) |dim| {
                    const expected = @tagName(dim);
                    if (eq(name, "move") and !eq(expected, t.name)) {
                        if (index == 1 and one(t.name, "point2 point3")) continue;
                        return c.fail(x, "{s}", .{@import("value.zig").move_help});
                    }
                    const legacy = if (units.measurement(arg.value)) |m| eq(arg.value, m.legacy) and eq(t.name, "scalar") else false;
                    if (!legacy and !eq(expected, t.name)) return c.fail(x, "{s} expects {s}, got {s}", .{ if (arg.named) arg.value else name, expected, t.name });
                }
            }
            if (callee.constructor) {
                const expected = callee.get(arg.value).name;
                if ((numeric(expected) or one(expected, "text bool symbol level")) and t.name.len > 0 and !eq(t.name, expected))
                    return c.fail(x, "{s}.{s} expects {s}, got {s}", .{ callee.name, arg.value, expected, t.name });
            }
        }
        if (eq(name, "record") and callee.name.len == 0) return .{ .fields = args, .schema = n, .constructor = true };
        if (callee.constructor) return .{ .name = callee.name, .fields = callee.fields, .schema = callee.schema };
        if (callee.function) |fnc| return c.apply(n, fnc, args);
        if (eq(name, "layers")) return named("layers");
        if (eq(name, "scan")) return named("list");
        if (eq(name, "lerp") and args.len == 3) {
            const params = Type{ .fields = args };
            const a = if (args[0].name.len == 0) args[0].ty else params.get("a");
            const b = if (args[1].name.len == 0) args[1].ty else params.get("b");
            const t = if (args[2].name.len == 0) args[2].ty else params.get("t");
            if (t.name.len > 0 and !eq(t.name, "scalar")) return c.fail(n, "lerp expects a scalar fraction, got {s}", .{t.name});
            if (a.name.len == 0 or b.name.len == 0) return .{};
            if ((!numeric(a.name) and !vector(a.name)) or !eq(a.name, b.name)) return c.fail(n, "lerp expects matching numbers or points, got {s} and {s}", .{ a.name, b.name });
            return a;
        }
        if (one(name, "abs direction") and args.len == 1 and vector(args[0].ty.name)) {
            const v = args[0].ty.name;
            if (eq(name, "abs")) return named(if (one(v, "point2 point3")) "length" else "scalar");
            return vectorType(if (one(v, "point2 vector2")) 2 else 3, false);
        }
        if (one(name, "sin cos tan sqrt abs atan2 min max mod") and args.len > 0) {
            const first = args[0].ty;
            if (eq(name, "sqrt")) {
                if (first.name.len == 0) return .{};
                if (eq(first.name, "area")) return named("length");
                if (!eq(first.name, "scalar")) return c.fail(n, "sqrt expects a scalar or area, got {s}", .{first.name});
                return first;
            }
            const expected: Text = if (one(name, "sin cos tan")) "angle" else "";
            for (args, 0..) |arg, i| {
                const actual = arg.ty.name;
                if (actual.len == 0) continue;
                const at = if (pipe != null and i == 0) n else n.children[i - @as(usize, @intFromBool(pipe != null))].children[0];
                if (expected.len > 0 and !eq(expected, actual)) return c.fail(at, "{s} expects {s}, got {s}", .{ name, expected, actual });
                if (!numeric(actual)) return c.fail(at, "{s} expects numbers, got {s}", .{ name, actual });
                if (first.name.len != 0 and !eq(first.name, actual)) return c.fail(at, "{s} requires matching dimensions, got {s} and {s}", .{ name, first.name, actual });
            }
            if (eq(name, "atan2")) return named("angle");
            return if (expected.len > 0) named("scalar") else first;
        }
        if (one(name, "map filter runs repeat") and args.len > 0) {
            const key: Text = if (eq(name, "runs")) "range" else if (eq(name, "repeat")) "n" else "collection";
            const input = if (args[0].name.len == 0) args[0].ty else (Type{ .fields = args }).get(key);
            if (input.name.len != 0) {
                const valid = if (eq(name, "repeat")) eq(input.name, "scalar") else if (eq(name, "runs")) eq(input.name, "list") else one(input.name, "list map");
                if (!valid) return c.fail(n, "invalid {s} for {s}: got {s}", .{ key, name, input.name });
            }
            if (eq(name, "runs")) {
                const step = (Type{ .fields = args }).get("every");
                if (step.name.len != 0 and !eq(step.name, "scalar")) return c.fail(n, "runs every: expects a positive integer, got {s}", .{step.name});
            }
            if (!eq(name, "map")) {
                const callback = if (args.len >= 2 and args[1].name.len == 0) args[1].ty else (Type{ .fields = args }).get("fn");
                if (callback.name.len > 0 and !eq(callback.name, "function")) return c.fail(n, "{s} expects a function, got {s}", .{ name, callback.name });
                if (callback.function) |fnc| {
                    const filter = eq(name, "filter");
                    if (!filter and fnc.node.requiredParams() != 1) return c.fail(n, "{s} passes one integer to its callback", .{name});
                    const inputs = try c.a.alloc(Field, fnc.node.requiredParams());
                    for (inputs) |*f| f.* = .{ .name = "", .ty = if (filter) .{} else named("scalar") };
                    const got = try c.apply(n, fnc, inputs);
                    if (!eq(name, "repeat") and got.name.len > 0 and !eq(got.name, "bool"))
                        return c.fail(n, "{s} predicate must return a boolean, got {s}", .{ name, got.name });
                    if (eq(name, "repeat")) return .{ .name = "map", .of = got.look() };
                }
            }
            if (eq(name, "map") and c.looks != null) return c.mapped(n, args);
            return if (eq(name, "filter")) input else named(if (eq(name, "map")) input.name else "map");
        }
        if (eq(name, "merge") and args.len == 2) return .{ .name = "map", .of = args[0].ty.of.both(args[1].ty.of) };
        if (one(name, "merge to_map")) return named("map");
        if (eq(name, "lookup") and args.len > 0) return .{ .of = args[0].ty.of };
        if (eq(name, "frame")) return named("frame");
        if (one(name, "sweep extrude box panel loft surface revolve subtract")) return named("solid");
        if (one(name, "rectangle chs circle profile named_profile")) return named("profile");
        if (one(name, "line arc polyline curve path")) return named("path");
        if (eq(name, "ref")) return named("reference");
        if (one(name, "move offset place building feed system stages revision " ++ @import("value.zig").constraint_calls) and args.len > 0) return args[0].ty;
        if (eq(name, "properties")) return if (args.len > 0 and args[0].name.len == 0) args[0].ty else (Type{ .fields = args }).get("material");
        if (eq(name, "quantities")) return if (args.len > 0 and args[0].name.len == 0) args[0].ty else (Type{ .fields = args }).get("component");
        if (one(name, "material physical thermal mechanical appearance")) return named("material");
        if (one(name, "text material_name")) return named("text");
        if (one(name, "count floor_count ceil_count")) return named("scalar");
        if (eq(name, "round_to") and args.len > 0) return args[0].ty;
        if (one(name, "to_survey to_model")) return named("point3");
        if (std.mem.endsWith(u8, name, ".at") and eq(resolve(s, name[0 .. name.len - 3]).name, "grid")) return named(if (args.len == 3) "point3" else "point2");
        if (one(name, "grid level survey_map control_mark project")) return named(name);
        return .{};
    }
    fn expr(c: *Check, n: *const Node, s: *const Scope) anyerror!Type {
        if (c.steps == 0 or c.depth >= 128) return .{};
        c.steps -= 1;
        c.depth += 1;
        defer c.depth -= 1;
        const op = n.value;
        const kids = n.children;
        switch (n.kind) {
            .number => {
                const cut = std.mem.findNone(u8, op, "0123456789.") orelse return named("scalar");
                return named(@tagName((units.lookup(op[cut..]) orelse return .{}).dimension));
            },
            .string => return named("text"),
            .boolean => return named("bool"),
            .symbol => return named("symbol"),
            .name => {
                try c.path(n, s);
                return resolve(s, op);
            },
            .member => {
                const t = (try c.expr(kids[0], s)).get(op);
                try c.note(n.line, n.column, t.look());
                return t;
            },
            .index => {
                const list = try c.expr(kids[0], s);
                const index = try c.expr(kids[1], s);
                if (list.name.len > 0 and !one(list.name, "list points2")) return c.fail(n, "indexing expects a list, got {s}", .{list.name});
                if (index.name.len > 0 and !eq(index.name, "scalar")) return c.fail(n, "list index must be an integer, got {s}", .{index.name});
                return if (eq(list.name, "points2")) named("point2") else .{ .of = list.of };
            },
            .block => return c.forms(n, s),
            .lambda => {
                const fnc = try c.a.create(Closure);
                fnc.* = .{ .file = c.file, .scope = s, .node = n };
                if (c.looks) |looks| if (eq(c.file, looks.file) and !(try looks.tried.getOrPut(c.a, n)).found_existing) {
                    const inputs = try c.a.alloc(Field, n.requiredParams());
                    @memset(inputs, .{ .name = "", .ty = .{} });
                    _ = try c.apply(n, fnc, inputs);
                };
                return .{ .name = "function", .function = fnc };
            },
            .call => return c.call(n, s, null),
            .unary => {
                const t = try c.expr(kids[0], s);
                if (t.name.len > 0 and (if (eq(op, "not")) !eq(t.name, "bool") else !numeric(t.name) and !vector(t.name))) return c.fail(n, "Unexpected operand for {s}: {s}", .{ op, t.name });
                return t;
            },
            .conditional => {
                const condition = try c.expr(kids[0], s);
                if (condition.name.len != 0 and !eq(condition.name, "bool")) return c.fail(kids[0], "if expects bool, got {s}", .{condition.name});
                const yes = try c.expr(kids[1], s);
                const no = try c.expr(kids[2], s);
                if (yes.name.len == 0 or no.name.len == 0) return .{ .of = yes.look().both(no.look()) };
                if (!eq(yes.name, no.name) or yes.schema != no.schema) return c.fail(kids[2], "if branches must agree: expected {s}, got {s}", .{ yes.name, no.name });
                if (yes.function != null) return .{};
                var t = yes;
                t.of = yes.of.both(no.of);
                return t;
            },
            .binary => {
                const l = try c.expr(kids[0], s);
                if (eq(op, "|>")) {
                    var result = l;
                    for (kids[1..]) |stage| result = try c.call(stage, s, result);
                    return result;
                }
                const r = try c.expr(kids[1], s);
                const x = l.name;
                const y = r.name;
                // A sum looks like its parts, whichever of them is known.
                if (x.len == 0 or y.len == 0) return .{ .of = if (one(op, "+ - <>")) l.look().both(r.look()) else .unknown };
                if (one(op, "and or")) {
                    if (!eq(x, "bool") or !eq(y, "bool")) return c.fail(n, "{s} expects bool operands, got {s} and {s}", .{ op, x, y });
                    return named("bool");
                }
                if (eq(x, "level") and eq(y, "level") and eq(op, "-")) return named("length");
                if (eq(x, "level") and eq(y, "length") and one(op, "+ -")) return l;
                if (eq(op, "<>") and eq(x, y)) {
                    var t = l;
                    t.of = l.of.both(r.of);
                    return t;
                }
                if (vector(x) or vector(y)) {
                    if (eq(x, y) and one(op, "+ -")) return l;
                    if (vector(x) and eq(y, "scalar") and one(op, "* /")) return l;
                    if (vector(y) and eq(x, "scalar") and eq(op, "*")) return r;
                    if (one(x, "point2 point3") and eq(y, "length") and eq(op, "/")) return vectorType(if (eq(x, "point2")) 2 else 3, false);
                    if (eq(op, "*") and ((one(x, "vector2 vector3") and eq(y, "length")) or (one(y, "vector2 vector3") and eq(x, "length"))))
                        return vectorType(if (eq(x, "vector2") or eq(y, "vector2")) 2 else 3, true);
                }
                if (!numeric(x) or !numeric(y)) {
                    if (eq(x, y) and one(x, "bool text symbol") and one(op, "== !=")) return named("bool");
                    return c.fail(n, "Incompatible operands: {s} {s} {s}", .{ x, op, y });
                }
                if (eq(op, "*") and eq(x, "scalar")) return r;
                if (one(op, "* /") and eq(y, "scalar")) return l;
                if (eq(op, "/") and eq(x, y)) return named("scalar");
                if (one(op, "* /")) if (units.spatialResult(x, y, eq(op, "/"))) |dim| return named(@tagName(dim));
                if (eq(x, y) and one(op, "+ -")) return l;
                if (eq(x, y) and one(op, "== != < <= > >=")) return named("bool");
                if (eq(op, "..")) return .{ .name = "list", .of = .quantity };
                return c.fail(n, "Incompatible dimensions: {s} {s} {s}. Use matching units or a scalar scale factor.", .{ x, op, y });
            },
            .tuple => {
                var first: Text = "";
                var matching = true;
                var unknown = false;
                for (kids, 0..) |k, i| {
                    const t = try c.expr(k, s);
                    if (i == 0) first = t.name;
                    if (t.name.len == 0) unknown = true;
                    if (!eq(first, t.name)) matching = false;
                }
                if (kids.len == 2 or kids.len == 3) {
                    if (unknown) return .{};
                    if (matching and one(first, "length scalar")) return vectorType(kids.len, eq(first, "length"));
                }
                return named("tuple");
            },
            .map, .list => {
                var look: Look = .unknown;
                var mixed = false;
                for (kids) |k| {
                    const item = (try c.expr(if (k.kind == .arg) k.children[0] else k, s)).look();
                    if (item == .unknown) continue;
                    if (look != .unknown and item != look) mixed = true;
                    look = item;
                }
                return .{ .name = @tagName(n.kind), .of = if (mixed) .unknown else look };
            },
            else => return .{},
        }
    }
};
