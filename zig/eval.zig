//! Bounded interpreter. Each invocation owns its module cache and all values.
//! Argument values, captures and source locations have the caller's arena lifetime.
const std = @import("std");
const infer = @import("infer.zig");
const parser = @import("parser.zig");
const values = @import("value.zig");
const units = @import("units.zig");
const Value = values.Value;
const Index = values.Index;
const max_work = 50_000_000;
const max_memory = 1 << 30;

/// Count actual arena allocations, including parser, inference and callback
/// captures. Memory lives until the caller releases its arena.
const Memory = struct {
    arena: Allocator,
    left: usize = max_memory,
    exhausted: bool = false,

    fn allocator(m: *Memory) Allocator {
        return .{ .ptr = m, .vtable = &.{ .alloc = alloc, .resize = Allocator.noResize, .remap = Allocator.noRemap, .free = Allocator.noFree } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const m: *Memory = @ptrCast(@alignCast(ctx));
        if (len > m.left) {
            m.exhausted = true;
            return null;
        }
        m.left -= len;
        return m.arena.rawAlloc(len, alignment, ra);
    }
};
const Field = values.Field;
const Node = parser.Node;
const Text = []const u8;
const Allocator = std.mem.Allocator;
const path = std.Io.Dir.path;

pub const Source = struct { path: Text, line: usize, column: usize };
pub const Sources = struct {
    products: @import("diagnostic.zig").Products = .empty,
    fallback: ?Source = null,
};
pub const Diagnostic = @import("diagnostic.zig").Diagnostic;

/// An editor buffer. Like the entry path, relative paths are resolved from cwd.
pub const Overlay = struct { path: Text, source: Text, tree: ?*const Node = null, library: bool = false, inferred: ?infer.Type = null, issue: ?infer.Issue = null };
const Buffers = std.StringHashMapUnmanaged(Text);

/// Unsaved documents can have no directory entry yet. Resolve their parent
/// through the filesystem so that symlinked folders still obey the project root.
fn unsavedPath(a: Allocator, io: std.Io, name: Text) !Text {
    const leaf = path.basename(name);
    if (leaf.len == 0 or eq(leaf, ".") or eq(leaf, "..")) return error.InvalidPath;
    const parent = try std.Io.Dir.cwd().realPathFileAlloc(io, path.dirname(name) orelse ".", a);
    return path.join(a, &.{ parent, leaf });
}

fn resolveFile(a: Allocator, io: std.Io, name: Text, buffers: *const Buffers) !Text {
    return std.Io.Dir.cwd().realPathFileAlloc(io, name, a) catch |err| {
        if (err != error.FileNotFound or buffers.count() == 0) return err;
        const key = try unsavedPath(a, io, name);
        if (!buffers.contains(key)) return err;
        return key;
    };
}

fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

fn near(a: Text, b: Text) bool {
    if (a.len < 2 or b.len < 2) return false;
    if (a.len > b.len) return near(b, a);
    if (b.len - a.len > 1) return false;
    var i: usize = 0;
    while (i < a.len and a[i] == b[i]) i += 1;
    if (a.len != b.len) return eq(a[i..], b[i + 1 ..]);
    return i < a.len and (eq(a[i + 1 ..], b[i + 1 ..]) or (i + 1 < a.len and a[i] == b[i + 1] and a[i + 1] == b[i] and eq(a[i + 2 ..], b[i + 2 ..])));
}

fn inside(root: Text, child: Text) bool {
    return child.len > root.len and std.mem.startsWith(u8, child, root) and
        (path.isSep(root[root.len - 1]) or path.isSep(child[root.len]));
}

pub fn bundled(name: Text) ?Text {
    inline for (@import("library.zig").modules) |module| {
        if (eq(module, name)) return @embedFile(module);
    }
    return null;
}

// One frame per block or call. Capturing a prefix keeps subsequent bindings
// invisible, so functions can be shared without mutable environments.
const Scope = struct {
    const Call = struct { scope: *const Scope, node: *const Node, file: Text, piped: ?*const Node };
    call_site: ?*const Call = null,
    parent: ?*const Scope = null,
    fields: []const Field = &.{},
    index: ?*Index = null,
    /// The block whose lines, or the function whose parameters, are the fields.
    node: *const Node,

    // A single call such as bay(c) can also use its parameter to size a part.
    // Check the body and defaults, including captures by nested functions.
    fn alsoReads(node: *const Node, read: *const Node) bool {
        if (node == read) return false;
        if (node.kind == .name) return eq(node.value, read.value);
        for (node.children) |child| {
            if (child.kind == .lambda) {
                // A nested parameter can hide the outer name in its body.
                for (child.children[1..]) |default| if (alsoReads(default, read)) return true;
                for (child.params) |param| {
                    if (eq(param, read.value)) break;
                } else if (alsoReads(child.children[0], read)) return true;
            } else if (alsoReads(child, read)) return true;
        }
        return false;
    }

    // Follow a bare name through forwarded function arguments. An expression
    // such as at(offset + x) is not the value of either input by itself.
    fn binding(scope: *const Scope, name: *const Node, file: Text) ?values.Binding {
        var read = name;
        var exclusive = true;
        var filename = file;
        var current: ?*const Scope = scope;
        while (current) |frame| {
            const key = read.value;
            const use: ?values.Span = if (exclusive) .{ .file = filename, .line = read.line, .column = read.column } else null;
            if (std.mem.findScalar(u8, key, '.')) |dot| {
                const module = frame.get(key[0..dot]) orelse return null;
                if (module != .module) return null;
                for (module.module) |field| {
                    if (eq(field.name, key[dot + 1 ..])) return .{ .declaration = (field.key_at orelse return null).*, .use = use };
                }
                return null;
            }
            const i = Index.find(frame.index, frame.fields, key) orelse {
                current = frame.parent;
                continue;
            };
            if (frame.node.kind != .lambda) {
                const decl = frame.node.children[i];
                if (decl.kind != .bind) return null;
                return .{ .declaration = .{ .file = filename, .line = decl.line, .column = decl.column }, .use = use };
            }
            const call = frame.call_site orelse return null;
            if (exclusive and alsoReads(frame.node, read)) exclusive = false;
            if (i == 0) if (call.piped) |input| {
                if (input.kind != .name) return null;
                read = input;
                filename = call.file;
                current = call.scope;
                continue;
            };
            var index: usize = @intFromBool(call.piped != null);
            for (call.node.children) |arg| {
                const matches = if (arg.named) eq(arg.value, key) else index == i;
                if (!arg.named) index += 1;
                if (!matches) continue;
                const input = arg.children[0];
                if (input.kind != .name) return null;
                read = input;
                filename = call.file;
                current = call.scope;
                break;
            } else return null;
        }
        return null;
    }

    /// The line that gave `key` its value.
    fn line(scope: *const Scope, key: Text) ?usize {
        var current: ?*const Scope = scope;
        while (current) |frame| : (current = frame.parent) {
            const i = Index.find(frame.index, frame.fields, key) orelse continue;
            return if (frame.node.kind == .lambda) frame.node.line else frame.node.children[i].line;
        }
        return null;
    }
    fn get(scope: *const Scope, key: Text) ?Value {
        var current: ?*const Scope = scope;
        while (current) |frame| : (current = frame.parent) {
            if (Index.find(frame.index, frame.fields, key)) |i| return frame.fields[i].value;
        }
        return null;
    }
};

const Closure = struct {
    file: Text,
    node: *const Node,
    scope: *const Scope,
};

const Engine = struct {
    a: Allocator,
    io: std.Io,
    root: Text,
    file: Text,
    diag: *Diagnostic,
    buffers: Buffers = .empty,
    overrides: @import("options.zig").Overrides = .{},
    sources: ?*Sources = null,
    trees: std.StringHashMapUnmanaged(Overlay) = .empty,
    types: std.StringHashMapUnmanaged(infer.Type) = .empty,
    imports: std.AutoHashMapUnmanaged(*const Node, infer.Type) = .empty,
    modules: std.StringHashMapUnmanaged(?Value) = .empty,
    work: usize = max_work,
    indexes: std.AutoHashMapUnmanaged([*]const Field, *Index) = .empty,
    depth: usize = 0,
    calls: usize = 0,
    caller: ?*const values.Span = null,

    fn span(self: *Engine, n: *const Node) values.Span {
        return .{ .file = self.file, .line = n.line, .column = n.column, .caller = if (std.mem.startsWith(u8, self.file, "std:")) self.caller else null };
    }

    fn fail(self: *Engine, n: *const Node, message: Text) error{EvaluationFailed} {
        self.diag.message = message;
        self.diag.locate(self.a, self.span(n));
        return error.EvaluationFailed;
    }

    fn charge(self: *Engine, n: *const Node, size: usize) !void {
        if (size > self.work) return self.fail(n, "evaluation exceeds 50,000,000 units of work");
        self.work -= size;
    }

    fn lookup(self: *Engine, fields: []const Field, key: Text) !?Value {
        if (fields.len <= 16) return values.get(fields, key);
        const entry = try self.indexes.getOrPut(self.a, fields.ptr);
        if (!entry.found_existing) {
            entry.value_ptr.* = (try Index.build(self.a, fields)).?;
        }
        return fields[entry.value_ptr.*.slots.get(key) orelse return null].value;
    }

    fn run(self: *Engine, source: ?Text) !Value {
        var memory = Memory{ .arena = self.a };
        self.a = memory.allocator();
        defer self.a = memory.arena;
        return self.load(self.file, source, false) catch |err| {
            if (!memory.exhausted) return err;
            self.diag.message = "evaluation exceeds the 1 GiB memory limit";
            return error.EvaluationFailed;
        };
    }

    fn load(self: *Engine, key: Text, source: ?Text, library: bool) anyerror!Value {
        if (self.modules.count() >= 64) return error.ModuleLimit;
        try self.modules.put(self.a, key, null);
        const previous = self.file;
        self.file = key;
        defer self.file = previous;
        const original = source orelse if (self.buffers.get(key)) |buffer| blk: {
            if (buffer.len > 1 << 20) {
                self.diag.* = .{ .file = key, .message = "source exceeds 1 MiB" };
                return error.StreamTooLong;
            }
            break :blk buffer;
        } else std.Io.Dir.cwd().readFileAlloc(self.io, key, self.a, .limited((1 << 20) + 1)) catch |err| {
            self.diag.* = .{ .file = key, .message = if (err == error.StreamTooLong) "source exceeds 1 MiB" else "cannot read source" };
            return err;
        };
        const bytes = try self.overrides.apply(self.a, self.root, key, original, library, self.diag);
        var problem: parser.Diagnostic = .{};
        const cached = if (bytes.ptr == original.ptr) self.trees.get(key) else null;
        const tree = (if (cached != null and cached.?.library == library) cached.?.tree else null) orelse parser.parse(self.a, bytes, library, &problem) catch |err| {
            self.diag.* = .{ .file = key, .line = problem.line, .column = problem.column, .message = problem.message };
            return err;
        };
        if (self.sources) |map| if (!library) {
            const last = tree.children[tree.children.len - 1];
            map.fallback = .{ .path = key, .line = last.line, .column = last.column };
        };
        const result = try self.forms(tree, null, library);
        var check = infer.Check{ .a = self.a, .file = key };
        if (cached != null and cached.?.tree == tree and cached.?.inferred != null) {
            // The editor has already checked this exact tree and all its imports.
            try self.types.put(self.a, key, cached.?.inferred.?);
            check.issue = cached.?.issue;
        } else {
            var imports: std.ArrayList(infer.Field) = .empty;
            for (tree.children) |child| {
                if (child.kind != .import) break;
                try imports.append(self.a, .{ .name = child.alias, .ty = self.imports.get(child) orelse .{} });
            }
            try self.types.put(self.a, key, try check.module(tree, imports.items));
        }
        if (check.issue) |issue| {
            self.diag.* = .{ .file = issue.file, .line = issue.node.line, .column = issue.node.column, .message = issue.message };
            return error.EvaluationFailed;
        }
        self.modules.getPtr(key).?.* = result;
        return result;
    }

    fn importModule(self: *Engine, n: *const Node) !Value {
        const name = n.value;
        const source = bundled(name);
        var key = name;
        if (source == null) {
            if (std.mem.startsWith(u8, name, "std:")) return self.fail(n, try std.fmt.allocPrint(self.a, "{s} is unavailable. Choose " ++ @import("library.zig").names ++ ".", .{name}));
            if (std.mem.startsWith(u8, self.file, "std:") or !std.mem.endsWith(u8, name, ".slopifc") or
                path.isAbsoluteWindows(name) or path.isAbsolute(name) or std.mem.findScalar(u8, name, ':') != null or
                std.mem.findScalar(u8, name, 0) != null)
                return self.fail(n, "expected a relative .slopifc import");
            const parent = path.dirname(self.file) orelse return self.fail(n, "module has no parent directory");
            const joined = try path.join(self.a, &.{ parent, name });
            key = resolveFile(self.a, self.io, joined, &self.buffers) catch
                return self.fail(n, try std.fmt.allocPrint(self.a, "cannot resolve import '{s}'", .{name}));
            if (!inside(self.root, key)) return self.fail(n, "import leaves project");
        }
        const imported = if (self.modules.getPtr(key)) |saved| saved.* orelse return self.fail(n, "cyclic import") else blk: {
            if (self.modules.count() >= 64) return self.fail(n, "module budget exceeded");
            break :blk try self.load(key, source, true);
        };
        try self.imports.put(self.a, n, self.types.get(key) orelse .{});
        return imported;
    }

    fn frame(self: *Engine, node: *const Node, parent: ?*const Scope, fields: []const Field, index: ?*Index) !*Scope {
        const scope = try self.a.create(Scope);
        scope.* = .{ .node = node, .parent = parent, .fields = fields, .index = index };
        return scope;
    }

    fn forms(self: *Engine, n: *const Node, parent: ?*const Scope, library: bool) anyerror!Value {
        try self.charge(n, n.children.len);
        const bindings = try self.a.alloc(Field, n.children.len);
        const index = try Index.create(self.a, bindings.len);
        var scope = try self.frame(n, parent, &.{}, index);
        for (n.children, 0..) |child, i| {
            if (child.kind != .bind and child.kind != .import) return self.expr(child, scope);
            const name = if (child.kind == .bind) child.value else child.alias;
            if (scope.get(name) != null) return self.fail(child, try std.fmt.allocPrint(self.a, "duplicate binding '{s}'", .{name}));
            var value = if (child.kind == .import) try self.importModule(child) else try self.expr(child.children[0], scope);
            if (value == .schema and value.schema.name.len == 0) value.schema.name = name;
            bindings[i] = .{ .name = name, .value = value };
            if (library and self.sources != null and value == .length and !std.mem.startsWith(u8, self.file, "std:"))
                bindings[i].key_at = try self.keySpan(child);
            if (index) |idx| idx.slots.putAssumeCapacity(name, i);
            scope = try self.frame(n, parent, bindings[0 .. i + 1], index);
        }
        if (!library) return self.fail(n, "expected a result");
        var exports: std.ArrayList(Field) = .empty;
        for (bindings) |b| {
            if (b.value != .module and !std.mem.startsWith(u8, b.name, "_")) try exports.append(self.a, b);
        }
        return .{ .module = exports.items };
    }

    fn resolve(self: *Engine, n: *const Node, scope: *const Scope) !Value {
        var names = std.mem.splitScalar(u8, n.value, '.');
        const first = names.next().?;
        var obj = scope.get(first) orelse {
            if (n.kind == .call and first.len == n.value.len) return .{ .builtin = first };
            return self.fail(n, try std.fmt.allocPrint(self.a, "unknown name '{s}'", .{n.value}));
        };
        var segment: usize = 0;
        while (names.next()) |member_name| : (segment += 1) {
            obj = try self.member(n, obj, member_name, n.member_columns[segment], n.kind == .call and names.peek() == null);
        }
        return obj;
    }

    fn member(self: *Engine, n: *const Node, obj: Value, key: Text, column: usize, callable: bool) !Value {
        if (obj == .tuple) {
            const coords = try self.vector(n, obj);
            if (eq(key, "x")) return coords[0];
            if (eq(key, "y")) return coords[1];
            if (eq(key, "z") and coords.len == 3) return coords[2];
            return self.fail(n, try std.fmt.allocPrint(self.a, "{d}D vector has no coordinate '{s}'", .{ coords.len, key }));
        }
        if (obj != .module and obj != .record) return self.fail(n, "expected a module or record");
        if (@import("coordinates.zig").is(obj, "ref")) {
            var spot = n.*;
            spot.column = column;
            if (values.field(obj, "feature")) |selected|
                return self.fail(&spot, try std.fmt.allocPrint(self.a, "Already selected .{s}. Choose .{s} on the original reference instead.", .{ selected.symbol, key }));
            if (values.referenceHelp(key) == null) {
                for (values.reference_features) |group| {
                    var names = std.mem.tokenizeScalar(u8, group.names, ' ');
                    while (names.next()) |name| if (near(name, key))
                        return self.fail(&spot, try std.fmt.allocPrint(self.a, "Unknown reference feature '.{s}'. Did you mean '.{s}'?", .{ key, name }));
                }
                return self.fail(&spot, try std.fmt.allocPrint(self.a, "Unknown reference feature '.{s}'. Select a feature such as .centre_x, .axis or .left_jamb.", .{key}));
            }
            const fields = try self.a.dupe(Field, &.{ obj.record.fields[0], .{ .name = "feature", .value = .{ .symbol = key } } });
            return .{ .record = .{ .name = "ref", .fields = fields, .positional = 1, .at = self.span(&spot) } };
        }
        if (@import("coordinates.zig").is(obj, "frame") and values.known(key, "origin x y z")) return @import("frames.zig").member(self.a, obj, key);
        if (eq(key, "points") and values.isOutline(obj)) {
            var msg: Text = "";
            const ring = values.corners(self.a, "points", obj, &msg) catch |err| return if (msg.len == 0) err else self.fail(n, msg);
            try self.charge(n, ring.len);
            return values.pairs(self.a, ring);
        }
        if (callable and eq(key, "at") and @import("coordinates.zig").is(obj, "grid")) return .{ .record = .{ .name = "grid.at", .fields = obj.record.fields } };
        if (obj == .record and obj.record.schema == null and eq(obj.record.name, "layers") and eq(key, "thickness")) {
            if (values.field(obj, "items")) |items| if (items == .list) try self.charge(n, items.list.len);
            return values.field(obj, key) orelse return self.fail(n, "layers.thickness requires a nonempty list of layers with positive finite thicknesses");
        }
        return (if (obj == .module) try self.lookup(obj.module, key) else values.field(obj, key)) orelse {
            const fields = if (obj == .module) obj.module else obj.record.fields;
            var suggestion: ?Text = null;
            for (fields) |f| {
                if (!near(f.name, key)) continue;
                if (suggestion != null) {
                    suggestion = null;
                    break;
                }
                suggestion = f.name;
            }
            var spot = n.*;
            spot.column = column;

            return self.fail(&spot, if (suggestion) |hint| try std.fmt.allocPrint(self.a, "unknown member '{s}'. Did you mean '{s}'?", .{ key, hint }) else try std.fmt.allocPrint(self.a, "unknown member '{s}'", .{n.value}));
        };
    }

    fn expr(self: *Engine, n: *const Node, scope: *const Scope) anyerror!Value {
        if (self.depth >= 160) return self.fail(n, "expression nesting exceeds 160 levels");
        try self.charge(n, 1);
        self.depth += 1;
        defer self.depth -= 1;
        const result = self.evalNode(n, scope) catch |err| {
            if (err == error.OutOfMemory and self.diag.message.len == 0) self.diag.* = .{ .file = self.file, .line = n.line, .column = n.column, .message = "out of memory" };
            return err;
        };
        if (n.kind == .list or n.kind == .map or (n.kind == .binary and eq(n.value, "<>"))) return self.checked(n, result);
        return result;
    }

    fn checked(self: *Engine, n: *const Node, result: Value) !Value {
        const count = switch (result) {
            .list => result.list.len,
            .map => result.map.len,
            else => 0,
        };
        if (count > 1) {
            const first = if (result == .list) result.list[0] else result.map[0].value;
            const schema = if (first == .record) first.record.schema else null;
            for (1..count) |i| {
                const item = if (result == .list) result.list[i] else result.map[i].value;
                const other = if (item == .record) item.record.schema else null;
                if ((schema == null) != (other == null) or (schema != null and schema.?.ptr != other.?.ptr)) {
                    const expected = if (schema != null) first.record.name else @tagName(first);
                    const actual = if (other != null) item.record.name else @tagName(item);
                    const key = if (result == .list) try std.fmt.allocPrint(self.a, "{d}", .{i}) else result.map[i].name;
                    return self.fail(n, try std.fmt.allocPrint(self.a, "incompatible record declaration at '{s}': expected {s}, got {s}", .{ key, expected, actual }));
                }
            }
        }
        return result;
    }

    fn keySpan(self: *Engine, n: *const Node) !*const values.Span {
        const at = try self.a.create(values.Span);
        at.* = self.span(n);
        return at;
    }

    fn evalNode(self: *Engine, n: *const Node, scope: *const Scope) anyerror!Value {
        const text = n.value;
        const children = n.children;
        switch (n.kind) {
            .string => return .{ .text = text },
            .symbol => return .{ .symbol = text },
            .boolean => return .{ .boolean = eq(text, "true") },
            .number => {
                const end = std.mem.findNone(u8, text, "0123456789.") orelse text.len;
                const num = std.fmt.parseFloat(f64, text[0..end]) catch return self.fail(n, "invalid number");
                if (!std.math.isFinite(num)) return self.fail(n, "number outside supported range");
                const unit = text[end..];
                if (unit.len == 0) return .{ .scalar = num };
                const spec = units.lookup(unit) orelse return self.fail(n, "Unknown unit");
                const scaled = spec.convert(num);
                if (!std.math.isFinite(scaled)) return self.fail(n, "unit conversion overflow");
                return quantity(spec.dimension, scaled);
            },
            .name => return self.resolve(n, scope),
            .member => return self.member(n, try self.expr(children[0], scope), text, n.column, false),
            .index => {
                const list = try self.expr(children[0], scope);
                if (list == .tuple) return self.fail(n, "indexing expects a list. Read a pair or point with .x and .y, or .z in 3D.");
                if (list != .list) return self.fail(n, "indexing expects a list. Use lookup(map, key) for a map.");
                const index = try self.expr(children[1], scope);
                if (index != .scalar) return self.fail(n, try std.fmt.allocPrint(self.a, "expected integer index, got {s} for list of length {d}", .{ @tagName(index), list.list.len }));
                if (!integer(index) or index.scalar < 0 or index.scalar >= @as(f64, @floatFromInt(list.list.len)))
                    return self.fail(n, try std.fmt.allocPrint(self.a, "invalid index {d} for list of length {d}. Use whole numbers starting at 0.", .{ index.scalar, list.list.len }));
                return list.list[@intFromFloat(index.scalar)];
            },
            .block => return self.forms(n, scope, false),
            .lambda => {
                const closure = try self.a.create(Closure);
                closure.* = .{ .file = self.file, .node = n, .scope = scope };
                return .{ .closure = closure };
            },
            .conditional => {
                const condition = try self.expr(children[0], scope);
                if (condition != .boolean) return self.fail(n, "expected a boolean condition");
                return self.expr(children[if (condition.boolean) 1 else 2], scope);
            },
            .list, .tuple => {
                try self.charge(n, children.len);
                const items = try self.a.alloc(Value, children.len);
                for (children, items) |child, *item| item.* = try self.expr(child, scope);
                return if (n.kind == .list) .{ .list = items } else .{ .tuple = items };
            },
            .map => {
                try self.charge(n, children.len);
                const fields = try self.a.alloc(Field, children.len);
                for (children, fields) |child, *item| {
                    item.* = .{ .name = child.value, .value = try self.expr(child.children[0], scope), .key_at = try self.keySpan(child) };
                }
                return .{ .map = fields };
            },
            .call => return self.call(n, scope, null),
            .unary => {
                const v = try self.expr(children[0], scope);
                if (eq(text, "not") and v == .boolean) return .{ .boolean = !v.boolean };
                if (eq(text, "-")) return self.arithmetic(n, .{ .scalar = -1 }, v, "*");
                return self.fail(n, "invalid unary operand");
            },
            .binary => {
                const lhs = try self.expr(children[0], scope);
                if (eq(text, "|>")) {
                    var result = lhs;
                    for (children[1..], 0..) |stage, i| result = self.call(stage, scope, .{ .value = result, .input = children[i] }) catch |err| {
                        if (i != 0 or err != error.EvaluationFailed or children[0].kind != .binary or !eq(children[0].value, "<>")) return err;
                        return self.fail(n, try std.fmt.allocPrint(self.a, "{s}. The pipe applies to the whole concatenation. To pipe only the right side, write a <> (b |> {s}(...)).", .{ self.diag.message, stage.value }));
                    };
                    return result;
                }
                if (eq(text, "and") or eq(text, "or")) {
                    if (lhs != .boolean) return self.fail(n, "expected boolean operands");
                    if (lhs.boolean == eq(text, "or")) return lhs;
                    const rhs = try self.expr(children[1], scope);
                    if (rhs != .boolean) return self.fail(n, "expected boolean operands");
                    return rhs;
                }
                return self.arithmetic(n, lhs, try self.expr(children[1], scope), text);
            },
            else => return self.fail(n, "invalid expression"),
        }
    }

    fn vector(self: *Engine, n: *const Node, v: Value) ![]const Value {
        if (v == .tuple and (v.tuple.len == 2 or v.tuple.len == 3)) {
            const first = v.tuple[0];
            if (first == .scalar or first == .length) {
                for (v.tuple[1..]) |item| if (std.meta.activeTag(first) != std.meta.activeTag(item)) return self.fail(n, "vector coordinates must have matching units");
                return v.tuple;
            }
        }
        return self.fail(n, "expected two or three lengths or scalars");
    }

    fn arithmetic(self: *Engine, n: *const Node, x: Value, y: Value, op: Text) !Value {
        if (eq(op, "<>")) {
            if (x == .text and y == .text) {
                const size = x.text.len + y.text.len;
                try self.charge(n, size);
                return .{ .text = try std.mem.concat(self.a, u8, &.{ x.text, y.text }) };
            }
            if (x == .list and y == .list) {
                try self.charge(n, x.list.len + y.list.len);
                return .{ .list = try std.mem.concat(self.a, Value, &.{ x.list, y.list }) };
            }
            return self.fail(n, "concatenation requires two lists or two strings");
        }
        if (eq(op, "..")) {
            if (!integer(x) or !integer(y)) return self.fail(n, "range endpoints must be integers between -9007199254740991 and 9007199254740991");
            if (x.scalar == 1 and y.scalar == 0) return .{ .list = &.{} };
            if (y.scalar < x.scalar) return self.fail(n, "use ascending integers up to 9007199254740991, or 1..0 for an empty range");
            const count: usize = @intFromFloat(y.scalar - x.scalar + 1);
            try self.charge(n, count);
            const result = try self.a.alloc(Value, count);
            for (result, 0..) |*item, i| item.* = .{ .scalar = x.scalar + @as(f64, @floatFromInt(i)) };
            return .{ .list = result };
        }
        if (eq(op, "==") or eq(op, "!=")) {
            const same: ?bool = switch (x) {
                .text => if (y == .text) eq(x.text, y.text) else null,
                .boolean => if (y == .boolean) x.boolean == y.boolean else null,
                .symbol => if (y == .symbol) eq(x.symbol, y.symbol) else null,
                else => null,
            };
            if (same) |result| return .{ .boolean = result == eq(op, "==") };
        }
        if (values.known(op, "== != < <= > >=") and (number(x) == null or number(y) == null))
            return self.fail(n, try std.fmt.allocPrint(self.a, "{s} cannot compare {s} with {s}. {s}", .{ op, title(x), title(y), if (x == .tuple and y == .tuple) @as(Text, "Compare coordinates, such as a.x and b.x.") else if (eq(title(x), "material") and eq(title(y), "material")) "Compare material_name(a) and material_name(b)." else "It takes two numbers of one dimension, and == and != also two texts, symbols or booleans." }));
        if (x == .level and y == .level and eq(op, "-")) return .{ .length = x.level.elevation - y.level.elevation };
        if (x == .level and y == .length and (eq(op, "+") or eq(op, "-"))) {
            var result = x;
            result.level.base = x.level.base orelse x.level.elevation;
            result.level.elevation += if (eq(op, "+")) y.length else -y.length;
            return result;
        }
        if (x == .tuple or y == .tuple) {
            const xs = if (x == .tuple) try self.vector(n, x) else null;
            const ys = if (y == .tuple) try self.vector(n, y) else null;
            if (xs != null and ys != null) {
                if (xs.?.len != ys.?.len) return self.fail(n, "cannot mix 2D and 3D points");
                if (!values.known(op, "+ -")) return self.fail(n, "two vectors can only be added or subtracted");
            } else {
                const k = if (xs == null) x else y;
                if ((k != .scalar and k != .length) or !(eq(op, "*") or (xs != null and eq(op, "/"))) or
                    (k == .length and eq(op, "*") and (xs orelse ys.?)[0] == .length))
                    return self.fail(n, "scale a vector by a scalar, or convert between lengths and scalars with a length");
            }
            const items = try self.a.alloc(Value, (xs orelse ys.?).len);
            for (items, 0..) |*item, i| item.* = try self.arithmetic(n, if (xs) |a| a[i] else x, if (ys) |b| b[i] else y, op);
            return .{ .tuple = items };
        }
        const a = number(x) orelse return self.fail(n, "expected numeric operands");
        const b = number(y) orelse return self.fail(n, "expected numeric operands");
        const like = std.meta.activeTag(x) == std.meta.activeTag(y);
        var dim = x;
        var num: f64 = undefined;
        if (eq(op, "*") or eq(op, "/")) {
            const divide = eq(op, "/");
            if (divide and b == 0) return self.fail(n, "division by zero");
            if (!divide and x == .scalar) {
                dim = y;
            } else if (divide and like) {
                dim = .{ .scalar = 0 };
            } else if (y != .scalar) {
                const result = units.spatialResult(@tagName(x), @tagName(y), divide) orelse
                    return self.fail(n, try std.fmt.allocPrint(self.a, "incompatible dimensions: {s} {s} {s}", .{ @tagName(x), op, @tagName(y) }));
                dim = quantity(result, 0);
            }
            num = if (divide) a / b else a * b;
        } else {
            if (!like) return self.fail(n, try std.fmt.allocPrint(self.a, "incompatible dimensions: {s} {s} {s}. Use matching dimensions.", .{ @tagName(x), op, @tagName(y) }));
            if (eq(op, "==")) return .{ .boolean = a == b };
            if (eq(op, "!=")) return .{ .boolean = a != b };
            if (eq(op, "<")) return .{ .boolean = a < b };
            if (eq(op, ">")) return .{ .boolean = a > b };
            if (eq(op, "<=")) return .{ .boolean = a <= b };
            if (eq(op, ">=")) return .{ .boolean = a >= b };
            if (eq(op, "+")) num = a + b else if (eq(op, "-")) num = a - b else return self.fail(n, "invalid operator");
        }
        if (!std.math.isFinite(num)) return self.fail(n, "arithmetic overflow");
        return measured(dim, num);
    }

    fn quantity(dimension: units.Dimension, num: f64) Value {
        return switch (dimension) {
            inline else => |tag| @unionInit(Value, @tagName(tag), num),
        };
    }

    fn measured(dim: Value, num: f64) Value {
        return switch (dim) {
            inline .length, .area, .volume, .angle, .scalar, .pressure, .density, .conductivity, .specific_heat => |_, tag| @unionInit(Value, @tagName(tag), num),
            else => unreachable,
        };
    }

    fn title(v: Value) Text {
        return if (v == .record) v.record.name else @tagName(v);
    }

    fn number(v: Value) ?f64 {
        return switch (v) {
            .length, .area, .volume, .angle, .scalar, .pressure, .density, .conductivity, .specific_heat => |num| num,
            else => null,
        };
    }

    const Pipe = struct { value: Value, input: *const Node };
    fn call(self: *Engine, n: *const Node, scope: *const Scope, piped: ?Pipe) anyerror!Value {
        if (n.kind != .call) return self.fail(n, "expected a call after |>");
        const target = try self.resolve(n, scope);
        if (target != .closure and target != .builtin and target != .schema and !@import("coordinates.zig").is(target, "grid.at")) {
            const place = if (scope.line(n.value)) |line| try std.fmt.allocPrint(self.a, "'{s}' was given another meaning on line {d}: it", .{ n.value, line }) else try std.fmt.allocPrint(self.a, "'{s}'", .{n.value});
            return self.fail(n, try std.fmt.allocPrint(self.a, "{s} is a value of type {s}, not a function", .{ place, title(target) }));
        }
        const size = n.children.len + @as(usize, @intFromBool(piped != null));
        try self.charge(n, size);
        var named: usize = 0;
        for (n.children) |arg| named += @intFromBool(arg.named);
        const args = try self.a.alloc(Value, size - named);
        const kwargs = try self.a.alloc(Field, named);
        var i: usize = 0;
        var j: usize = 0;
        if (piped) |v| {
            args[i] = v.value;
            i += 1;
        }
        for (n.children) |arg| {
            const v = try self.expr(arg.children[0], scope);
            if (arg.named) {
                kwargs[j] = .{ .name = arg.value, .value = v, .key_at = if (eq(n.value, "assemble")) try self.keySpan(arg) else null };
                // A constraint's distance can be several lines from the call.
                // Keep its literal (including its unit) or the named declaration
                // for navigation. Do not pick one operand of an expression.
                if (self.sources != null and target == .builtin and values.known(target.builtin, "constrain align lock") and values.known(arg.value, "distance offset")) {
                    const input = arg.children[0];
                    const magnitude = if (input.kind == .unary and eq(input.value, "-")) input.children[0] else input;
                    if (magnitude.kind == .number) {
                        kwargs[j].key_at = try self.keySpan(magnitude);
                    } else if (magnitude.kind == .name) {
                        if (scope.binding(magnitude, self.file)) |origin| {
                            const at = try self.a.create(values.Span);
                            at.* = origin.declaration;
                            kwargs[j].key_at = at;
                        }
                    }
                }
                j += 1;
            } else {
                args[i] = v;
                i += 1;
            }
        }
        // A constraint appended in the editor belongs to the project model.
        // Keep the outer identity, levels, grid and survey intact.
        if (target == .builtin and values.known(target.builtin, values.constraint_calls) and i > 0 and @import("coordinates.zig").is(args[0], "project")) {
            var project = args[0];
            const fields = try self.a.dupe(Field, project.record.fields);
            for (fields) |*f| if (eq(f.name, "model")) {
                args[0] = f.value;
                f.value = try self.invoke(n, target, args[0..i], kwargs[0..j]);
                project.record.fields = fields;
                return project;
            };
        }
        const site: ?Scope.Call = if (self.sources != null and target == .closure)
            .{ .scope = scope, .node = n, .file = self.file, .piped = if (piped) |p| p.input else null }
        else
            null;
        var result = try self.invokeFrom(n, target, args[0..i], kwargs[0..j], site);
        if (self.sources != null and target == .builtin and eq(target.builtin, "at") and result == .record and i == 2) {
            const centre = n.children[if (piped != null) @as(usize, 0) else 1].children[0];
            if (centre.kind == .name) {
                if (scope.binding(centre, self.file)) |origin| {
                    const at = try self.a.create(values.Binding);
                    at.* = origin;
                    result.record.centre_binding = at;
                }
            }
        }
        if (target == .builtin and (eq(target.builtin, "grid") or eq(target.builtin, "project"))) try self.inOrder(n, result.record);
        return result;
    }

    /// Grid lines and levels read best in the order in which they stand.
    fn inOrder(self: *Engine, n: *const Node, record: values.Record) !void {
        // A piped argument comes before the arguments written in the call.
        const first = record.fields.len - n.children.len;
        for (record.fields[first..], n.children) |kw, arg| {
            const levels = eq(kw.name, "levels");
            if (!levels and !values.known(kw.name, "x y")) continue;
            const count = if (levels) kw.value.list.len else kw.value.map.len;
            var up: ?bool = null;
            var last: Field = undefined;
            for (0..count) |i| {
                const item: Field = if (levels) .{ .name = kw.value.list[i].level.name, .value = .{ .length = kw.value.list[i].level.elevation } } else kw.value.map[i];
                defer last = item;
                if (i == 0 or item.value.length == last.value.length) continue;
                const rises = item.value.length > last.value.length;
                if (up == null) up = rises;
                if (rises == up) continue;
                const list = arg.children[0];
                const at = if (list.children.len == count and (list.kind == .map or list.kind == .list)) list.children[i] else arg;
                try self.diag.warnings.append(self.a, .{ .file = self.file, .line = at.line, .column = at.column, .message = try std.fmt.allocPrint(
                    self.a,
                    "'{s}' ({d}m) comes after '{s}' ({d}m). List {s} in one direction.",
                    .{ item.name, rounded(item.value.length), last.name, rounded(last.value.length), if (levels) "levels" else "grid lines" },
                ) });
                break;
            }
        }
    }
    fn rounded(metres: f64) f64 {
        return @round(metres * 1e4) / 1e4;
    }

    fn bind(self: *Engine, n: *const Node, params: []const Text, args: []const Value, kwargs: []const Field) ![]const Field {
        if (params.len != args.len + kwargs.len) return self.fail(n, "incorrect argument count");
        try self.charge(n, params.len);
        const result = try self.a.alloc(Field, params.len);
        for (params, result, 0..) |name, *param, i| {
            const v = if (i < args.len) args[i] else try self.lookup(kwargs, name) orelse
                return self.fail(n, try std.fmt.allocPrint(self.a, "missing parameter '{s}'", .{name}));
            param.* = .{ .name = name, .value = v };
        }
        return result;
    }

    fn bindClosure(self: *Engine, n: *const Node, fnc: *const Closure, args: []const Value, kwargs: []const Field) !*Scope {
        const node = fnc.node;
        const required = node.requiredParams();
        if (required == node.params.len) {
            const fields = try self.bind(n, node.params, args, kwargs);
            return self.frame(node, fnc.scope, fields, try Index.build(self.a, fields));
        }
        if (args.len > required) return self.fail(n, try std.fmt.allocPrint(self.a, "parameter '{s}' has a default. Pass it by name as {s}: ...", .{ node.params[required], node.params[required] }));
        try self.charge(n, node.params.len);
        const fields = try self.a.alloc(Field, node.params.len);
        for (fields, node.params) |*f, name| f.name = name;
        const index = try Index.build(self.a, fields);
        for (kwargs) |kw| {
            const i = Index.find(index, fields, kw.name) orelse return self.fail(n, try std.fmt.allocPrint(self.a, "unknown parameter '{s}'", .{kw.name}));
            if (i < args.len) return self.fail(n, try std.fmt.allocPrint(self.a, "parameter '{s}' was already supplied", .{kw.name}));
        }
        for (fields, 0..) |*f, i| {
            if (i < args.len) {
                f.value = args[i];
            } else if (try self.lookup(kwargs, f.name)) |supplied| {
                f.value = supplied;
            } else if (i < required) {
                return self.fail(n, try std.fmt.allocPrint(self.a, "missing parameter '{s}'", .{f.name}));
            } else {
                const previous = self.file;
                self.file = fnc.file;
                defer self.file = previous;
                const prefix = try self.frame(node, fnc.scope, fields[0..i], index);
                f.value = try self.expr(node.children[1 + i - required], prefix);
            }
        }
        return self.frame(node, fnc.scope, fields, index);
    }

    fn invoke(self: *Engine, n: *const Node, target: Value, args: []const Value, kwargs: []const Field) anyerror!Value {
        return self.invokeFrom(n, target, args, kwargs, null);
    }

    fn invokeFrom(self: *Engine, n: *const Node, target: Value, args: []const Value, kwargs: []const Field, site: ?Scope.Call) anyerror!Value {
        if (self.calls >= 64) return self.fail(n, "too many nested calls");
        self.calls += 1;
        defer self.calls -= 1;
        if (target == .closure) {
            const fnc: *const Closure = @ptrCast(@alignCast(target.closure));
            // Keep the user's call through nested library calls, including callbacks.
            const caller = self.caller;
            defer self.caller = caller;
            if (!std.mem.startsWith(u8, fnc.file, "std:")) {
                self.caller = null;
            } else if (!std.mem.startsWith(u8, self.file, "std:")) {
                const caller_span = try self.a.create(values.Span);
                caller_span.* = self.span(n);
                self.caller = caller_span;
            }
            const scope = try self.bindClosure(n, fnc, args, kwargs);
            if (site) |origin| {
                const saved = try self.a.create(Scope.Call);
                saved.* = origin;
                scope.call_site = saved;
            }
            const previous = self.file;
            self.file = fnc.file;
            defer self.file = previous;
            return self.expr(fnc.node.children[0], scope) catch |err| {
                if (self.diag.caller == null and !std.mem.startsWith(u8, previous, "std:") and
                    (!eq(self.diag.file, previous) or self.diag.line != n.line))
                    self.diag.caller = .{ .file = previous, .line = n.line, .column = n.column };
                return err;
            };
        }
        if (target == .builtin) {
            const name = target.builtin;
            if (values.known(name, values.collection_helpers)) {
                const result = try self.collection(n, name, args, kwargs);
                return if (eq(name, "lookup")) result else self.checked(n, result);
            }
            if (values.known(name, values.numeric_helpers)) return self.numeric(n, name, args, kwargs);
            if (eq(name, "assemble") and args.len == 1 and args[0] == .map) try self.charge(n, args[0].map.len);
        }
        var msg: Text = "";
        if (@import("coordinates.zig").is(target, "grid.at")) return @import("coordinates.zig").at(self.a, target, args, kwargs, &msg) catch |err| {
            if (msg.len == 0) return err;
            return self.fail(n, msg);
        };
        if (target == .builtin and eq(target.builtin, "clip")) try self.charge(n, 200);
        if (target == .builtin and eq(target.builtin, "slopes")) try self.charge(n, 1000);
        var result = values.call(self.a, target, args, kwargs, &msg) catch |err| {
            if (msg.len == 0) return err;
            if (target == .builtin and eq(target.builtin, "level") and n.children.len > 0) {
                for (n.children, 0..) |arg, i| if (eq(arg.value, "elevation") or (!arg.named and (i == 1 or args.len == 1))) return self.fail(arg.children[0], msg);
            }
            for (n.children) |arg| {
                if (!arg.named) continue;
                if (target == .schema and std.mem.startsWith(u8, msg, try std.fmt.allocPrint(self.a, "{s}.{s} expects ", .{ target.schema.name, arg.value }))) return self.fail(arg.children[0], msg);
                if (units.measurement(arg.value) == null) continue;
                if (std.mem.startsWith(u8, msg, arg.value) and std.mem.startsWith(u8, msg[arg.value.len..], " expects "))
                    return self.fail(arg.children[0], msg);
            }
            return self.fail(n, msg);
        };
        if (result == .record) result.record.at = self.span(n);
        if (target == .builtin) {
            const name = target.builtin;
            const frames = @import("frames.zig");
            if (eq(name, "frame")) {
                _ = frames.parse(result) catch |err| return self.fail(n, frames.reason(err));
            }
        }
        // Report a bad thickness at the layer declaration, before the
        // assembly loses the source position of an imported construction.
        if (target == .builtin and eq(target.builtin, "layer")) {
            _ = @import("layers.zig").Layer.parse(result) catch |err| {
                if (err == error.InvalidLayerThickness) {
                    const t = values.field(result, "thickness").?;
                    const material = values.field(result, "material").?;
                    const label = if (material == .text) material.text else "This layer";
                    const actual = if (t == .length) try std.fmt.allocPrint(self.a, "{d} mm", .{@import("geometry.zig").mm(t.length)}) else @tagName(t);
                    return self.fail(n, try std.fmt.allocPrint(self.a, "{s} has a thickness of {s}. Layer thickness must be a positive finite length greater than 0.01 mm.", .{ label, actual }));
                }
                return self.fail(n, "layer expects a valid material name or definition");
            };
        }
        return result;
    }

    fn numeric(self: *Engine, n: *const Node, name: Text, args: []const Value, kwargs: []const Field) !Value {
        if (values.known(name, "sin cos tan")) {
            const arg = (try self.bind(n, &.{"angle"}, args, kwargs))[0].value;
            if (arg != .angle) return self.fail(n, try std.fmt.allocPrint(self.a, "{s} expects an angle such as 30deg, got {s}", .{ name, @tagName(arg) }));
            const degrees = @rem(arg.angle, 360);
            if (@rem(degrees, 90) == 0) {
                const quadrant: usize = @intFromFloat(@mod(degrees, 360) / 90);
                const sine = [_]f64{ 0, 1, 0, -1 };
                if (eq(name, "sin")) return .{ .scalar = sine[quadrant] };
                if (eq(name, "cos")) return .{ .scalar = sine[(quadrant + 1) % 4] };
                if (quadrant % 2 != 0) return self.fail(n, try std.fmt.allocPrint(self.a, "tan is undefined at {d}deg. Choose an angle other than an odd multiple of 90deg.", .{arg.angle}));
                return .{ .scalar = 0 };
            }
            const rad = std.math.degreesToRadians(degrees);
            return .{ .scalar = if (eq(name, "sin")) @sin(rad) else if (eq(name, "cos")) @cos(rad) else @tan(rad) };
        }
        if (eq(name, "sqrt")) {
            const v = (try self.bind(n, &.{"scalar"}, args, kwargs))[0].value;
            if (v == .area) {
                if (v.area < 0) return self.fail(n, "sqrt expects a nonnegative area");
                return .{ .length = @sqrt(v.area) };
            }
            if (v != .scalar) return self.fail(n, "sqrt expects a scalar or area");
            if (v.scalar < 0) return self.fail(n, try std.fmt.allocPrint(self.a, "sqrt expects a nonnegative scalar, got {d}", .{v.scalar}));
            return .{ .scalar = @sqrt(v.scalar) };
        }
        if (eq(name, "lerp")) {
            const p = try self.bind(n, &.{ "a", "b", "t" }, args, kwargs);
            const a = p[0].value;
            const b = p[1].value;
            const t = p[2].value;
            if (t != .scalar or (a != .tuple and number(a) == null) or std.meta.activeTag(a) != std.meta.activeTag(b))
                return self.fail(n, "lerp expects matching numbers or points and a scalar fraction");
            const delta = try self.arithmetic(n, b, a, "-");
            return self.arithmetic(n, a, try self.arithmetic(n, delta, t, "*"), "+");
        }
        if (values.known(name, "abs direction")) {
            const v = (try self.bind(n, &.{"value"}, args, kwargs))[0].value;
            if (v != .tuple and eq(name, "abs")) return measured(v, @abs(number(v) orelse return self.fail(n, "abs expects a number or vector")));
            const items = try self.vector(n, v);
            var length: f64 = 0;
            for (items) |item| length = std.math.hypot(length, number(item).?);
            if (!std.math.isFinite(length)) return self.fail(n, "vector length overflow");
            const magnitude = measured(items[0], length);
            if (eq(name, "abs")) return magnitude;
            if (length == 0) return self.fail(n, "the zero vector has no direction");
            return self.arithmetic(n, v, magnitude, "/");
        }
        if (values.known(name, "atan2 min max mod")) {
            const angle = eq(name, "atan2");
            const p = try self.bind(n, if (angle) &.{ "y", "x" } else &.{ "a", "b" }, args, kwargs);
            const x = p[0].value;
            const y = p[1].value;
            if (number(x) == null or std.meta.activeTag(x) != std.meta.activeTag(y))
                return self.fail(n, try std.fmt.allocPrint(self.a, "{s} expects two numbers of one dimension, got {s} and {s}", .{ name, @tagName(x), @tagName(y) }));
            const a = number(x).?;
            const b = number(y).?;
            if (angle) {
                if (a == 0 and b == 0) return self.fail(n, "atan2(0, 0) has no direction. Supply at least one nonzero coordinate.");
                return .{ .angle = std.math.radiansToDegrees(std.math.atan2(a, b)) };
            }
            if (eq(name, "min")) return if (a < b) x else y;
            if (eq(name, "max")) return if (a > b) x else y;
            if (b == 0) return self.fail(n, "mod requires a nonzero divisor");
            return measured(x, @mod(a, @abs(b)));
        }
        if (eq(name, "text")) {
            const v = (try self.bind(n, &.{"value"}, args, kwargs))[0].value;
            const result = if (v == .length and std.math.isFinite(v.length * 1000))
                try std.fmt.allocPrint(self.a, "{d}mm", .{v.length * 1000})
            else if (v == .area)
                try std.fmt.allocPrint(self.a, "{d}m2", .{v.area})
            else if (v == .volume)
                try std.fmt.allocPrint(self.a, "{d}m3", .{v.volume})
            else if (v == .scalar and @trunc(v.scalar) == v.scalar)
                try std.fmt.allocPrint(self.a, "{d}", .{v.scalar})
            else
                return self.fail(n, "text expects an integer, length, area or volume");
            return .{ .text = result };
        }
        if (eq(name, "round_to")) {
            const p = try self.bind(n, &.{ "value", "step" }, args, kwargs);
            const v = p[0].value;
            const step = p[1].value;
            if (std.meta.activeTag(v) != std.meta.activeTag(step)) return self.fail(n, "rounding step must have the same units as value");
            const delta = number(step) orelse return self.fail(n, "round_to requires numeric arguments");
            if (delta <= 0) return self.fail(n, "rounding step must be positive");
            const x = number(v).? / delta;
            if (!std.math.isFinite(x)) return self.fail(n, "rounding overflow");
            // Half steps go to the nearest even index, including below zero.
            const lo = @floor(x);
            const nearest = if (x - lo == 0.5) lo + @mod(lo, 2) else @round(x);
            return self.arithmetic(n, .{ .scalar = nearest }, step, "*");
        }
        const x = (try self.bind(n, &.{"scalar"}, args, kwargs))[0].value;
        if (x == .list and eq(name, "count")) return .{ .scalar = @floatFromInt(x.list.len) };
        if (x != .scalar or x.scalar < 0) return self.fail(n, try std.fmt.allocPrint(self.a, "{s} expects a {s}nonnegative scalar, got {s}", .{ name, if (eq(name, "count")) @as(Text, "list or a ") else "", if (x == .scalar) try std.fmt.allocPrint(self.a, "{d}", .{x.scalar}) else title(x) }));
        if (eq(name, "count") and @trunc(x.scalar) != x.scalar) return self.fail(n, "count expects a whole number");
        return .{ .scalar = if (eq(name, "ceil_count")) @ceil(x.scalar) else @floor(x.scalar) };
    }

    fn apply(self: *Engine, n: *const Node, callback: Value, item: Value) !Value {
        if (callback == .closure) {
            const function: *const Closure = @ptrCast(@alignCast(callback.closure));
            const required = function.node.requiredParams();
            if (required > 1 and item == .tuple) {
                // (x, y, z: 0m) -> takes a pair or a triple.
                const params = function.node.params;
                if (item.tuple.len <= required or item.tuple.len > params.len) return self.invoke(n, callback, item.tuple, &.{});
                const rest = try self.a.alloc(Field, item.tuple.len - required);
                for (rest, required..) |*f, i| f.* = .{ .name = params[i], .value = item.tuple[i] };
                return self.invoke(n, callback, item.tuple[0..required], rest);
            }
        }
        return self.invoke(n, callback, &.{item}, &.{});
    }

    fn collection(self: *Engine, n: *const Node, name: Text, args: []const Value, kwargs: []const Field) !Value {
        if (eq(name, "scan")) {
            const p = try self.bind(n, &.{ "list", "initial", "fn" }, args, kwargs);
            if (p[0].value != .list or p[2].value != .closure) return self.fail(n, "scan expects a list, an initial value and a function of two arguments");
            const items = p[0].value.list;
            try self.charge(n, items.len);
            const out = try self.a.alloc(Value, items.len + 1);
            out[0] = p[1].value;
            for (items, 0..) |item, i| out[i + 1] = try self.invoke(n, p[2].value, &.{ out[i], item }, &.{});
            return .{ .list = out };
        }
        if (eq(name, "merge")) {
            const p = try self.bind(n, &.{ "a", "b" }, args, kwargs);
            const lhs = p[0].value;
            const rhs = p[1].value;
            if (lhs != .map or rhs != .map) return self.fail(n, "merge expects two maps");
            try self.charge(n, lhs.map.len + rhs.map.len);
            for (rhs.map) |f| if (try self.lookup(lhs.map, f.name) != null) return self.fail(n, try std.fmt.allocPrint(self.a, "duplicate key '{s}'", .{f.name}));
            return .{ .map = try std.mem.concat(self.a, Field, &.{ lhs.map, rhs.map }) };
        }
        if (eq(name, "lookup")) {
            const p = try self.bind(n, &.{ "map", "key" }, args, kwargs);
            const m = p[0].value;
            const k = p[1].value;
            if (m != .map or k != .text) return self.fail(n, "lookup expects a map and text key");
            return try self.lookup(m.map, k.text) orelse self.fail(n, try std.fmt.allocPrint(self.a, "unknown key '{s}'", .{k.text}));
        }
        if (eq(name, "to_map")) {
            const items = (try self.bind(n, &.{"list"}, args, kwargs))[0].value;
            if (items != .list) return self.fail(n, "to_map expects a list");
            try self.charge(n, items.list.len);
            const result = try self.a.alloc(Field, items.list.len);
            const at = try self.keySpan(n);
            const index = try Index.create(self.a, result.len);
            for (items.list, result, 0..) |item, *f, i| {
                if (item != .tuple or item.tuple.len != 2 or item.tuple[0] != .text) return self.fail(n, "expected a (text, value) pair");
                const key = item.tuple[0].text;
                if (Index.find(index, result[0..i], key) != null) return self.fail(n, try std.fmt.allocPrint(self.a, "duplicate key '{s}'", .{key}));
                if (index) |idx| idx.slots.putAssumeCapacity(key, i);
                f.* = .{ .name = key, .value = item.tuple[1], .key_at = at };
            }
            if (index) |idx| try self.indexes.put(self.a, result.ptr, idx);
            return .{ .map = result };
        }
        const repeat = eq(name, "repeat");
        const runs = eq(name, "runs");
        const filter = eq(name, "filter");
        const params: []const Text = if (repeat) &.{ "n", "fn" } else if (runs)
            (if (values.get(kwargs, "every") != null) &.{ "range", "fn", "every" } else &.{ "range", "fn" })
        else
            &.{ "collection", "fn" };
        const p = try self.bind(n, params, args, kwargs);
        const objects = p[0].value;
        const callback = p[1].value;
        if (callback != .closure and callback != .builtin) return self.fail(n, try std.fmt.allocPrint(self.a, "{s} expects a function", .{name}));
        if (repeat) {
            if (!integer(objects) or objects.scalar < 0) return self.fail(n, "repeat expects a nonnegative whole number");
            const count: usize = @intFromFloat(objects.scalar);
            try self.charge(n, count);
            const result = try self.a.alloc(Field, count);
            for (result, 0..) |*f, i| {
                const key = try std.fmt.allocPrint(self.a, "{d}", .{i});
                f.* = .{ .name = key, .value = try self.keyed(n, name, callback, .{ .scalar = @floatFromInt(i) }, key) };
            }
            return .{ .map = result };
        }
        if (runs) return self.stretches(n, objects, callback, if (p.len == 3) p[2].value else null);
        if (objects == .list) {
            try self.charge(n, objects.list.len);
            const result = try self.a.alloc(Value, objects.list.len);
            var count: usize = 0;
            for (objects.list) |item| {
                const value = try self.apply(n, callback, item);
                if (filter and !try self.predicate(n, value)) continue;
                result[count] = if (filter) item else value;
                count += 1;
            }
            return .{ .list = result[0..count] };
        }
        if (objects != .map) return self.fail(n, try std.fmt.allocPrint(self.a, "{s} expects a list or map", .{name}));
        try self.charge(n, objects.map.len);
        const result = try self.a.dupe(Field, objects.map);
        if (!filter) std.mem.sort(Field, result, {}, struct {
            fn less(_: void, a: Field, b: Field) bool {
                return std.mem.lessThan(u8, a.name, b.name);
            }
        }.less);
        var count: usize = 0;
        for (result) |f| {
            const value = try self.keyed(n, name, callback, f.value, f.name);
            if (filter and !try self.predicate(n, value)) continue;
            result[count] = if (filter) f else .{ .name = f.name, .value = value, .key_at = f.key_at };
            count += 1;
        }
        return .{ .map = result[0..count] };
    }

    fn keyed(self: *Engine, n: *const Node, name: Text, callback: Value, item: Value, key: Text) !Value {
        return self.apply(n, callback, item) catch |err| {
            self.diag.message = try std.fmt.allocPrint(self.a, "{s} key '{s}': {s}", .{ name, key, self.diag.message });
            return err;
        };
    }

    fn integer(v: Value) bool {
        return v == .scalar and @abs(v.scalar) <= 9007199254740991 and @trunc(v.scalar) == v.scalar;
    }

    fn predicate(self: *Engine, n: *const Node, v: Value) !bool {
        if (v != .boolean) return self.fail(n, try std.fmt.allocPrint(self.a, "{s} predicate must return a boolean, got {s}", .{ n.value, @tagName(v) }));
        return v.boolean;
    }

    fn stretches(self: *Engine, n: *const Node, range: Value, callback: Value, every: ?Value) !Value {
        if (range != .list) return self.fail(n, "runs expects a range of consecutive integers");
        if (every) |v| if (!integer(v) or v.scalar <= 0) return self.fail(n, "runs every: expects a positive integer");
        try self.charge(n, range.list.len);
        var result: std.ArrayList(Field) = .empty;
        var current: ?[]Value = null;
        for (range.list, 0..) |item, i| {
            if (!integer(item) or (i != 0 and item.scalar != range.list[i - 1].scalar + 1))
                return self.fail(n, "runs expects consecutive ascending integers");
            const keep = try self.predicate(n, try self.apply(n, callback, item));
            if (!keep) {
                current = null;
                continue;
            }
            if (current == null or (every != null and @rem(item.scalar, every.?.scalar) == 0)) {
                const pair = try self.a.dupe(Value, &.{ item, item });
                try result.append(self.a, .{ .name = try std.fmt.allocPrint(self.a, "{d}", .{item.scalar}), .value = .{ .tuple = pair } });
                current = pair;
            } else current.?[1] = item;
        }
        return .{ .map = result.items };
    }
};

pub fn evaluate(arena: Allocator, io: std.Io, entry: Text, diagnostic: *Diagnostic) !Value {
    return evaluateWithOverlays(arena, io, entry, diagnostic, &.{});
}

/// Evaluate a snapshot of the editor's open documents. Unrelated or deleted
/// buffers are ignored, and the last version of a canonical path wins.
pub fn evaluateWithOverlays(arena: Allocator, io: std.Io, entry: Text, diagnostic: *Diagnostic, overlays: []const Overlay) !Value {
    return evaluateMapped(arena, io, entry, diagnostic, overlays, null);
}
pub fn evaluateMapped(arena: Allocator, io: std.Io, entry: Text, diagnostic: *Diagnostic, overlays: []const Overlay, sources: ?*Sources) !Value {
    return evaluateOption(arena, io, entry, diagnostic, overlays, sources, null);
}
pub fn evaluateOption(arena: Allocator, io: std.Io, entry: Text, diagnostic: *Diagnostic, overlays: []const Overlay, sources: ?*Sources, option: ?@import("options.zig").Option) !Value {
    diagnostic.* = .{ .file = entry };
    var buffers: Buffers = .empty;
    var trees: std.StringHashMapUnmanaged(Overlay) = .empty;
    for (overlays) |overlay| {
        if (overlay.path.len == 0 or std.mem.findScalar(u8, overlay.path, 0) != null or
            std.mem.startsWith(u8, overlay.path, "std:")) continue;
        const resolved = std.Io.Dir.cwd().realPathFileAlloc(io, overlay.path, arena) catch |err| switch (err) {
            error.FileNotFound => unsavedPath(arena, io, overlay.path) catch |e| switch (e) {
                error.OutOfMemory => return e,
                else => continue,
            },
            error.OutOfMemory => return err,
            else => continue,
        };
        try buffers.put(arena, resolved, overlay.source);
        if (overlay.tree != null and option == null) try trees.put(arena, resolved, overlay);
    }
    const key = resolveFile(arena, io, entry, &buffers) catch |err| {
        diagnostic.message = "cannot resolve entry file";
        return err;
    };
    var engine: Engine = .{ .a = arena, .io = io, .root = path.dirname(key) orelse return error.InvalidPath, .file = key, .diag = diagnostic, .buffers = buffers, .trees = trees, .sources = sources };
    if (option) |o| engine.overrides = try @import("options.zig").Overrides.init(arena, o, diagnostic);
    const result = try engine.run(null);
    try engine.overrides.finish(arena, diagnostic);
    return result;
}

fn runTest(arena: Allocator, source: Text, diag: *Diagnostic) !Value {
    var engine: Engine = .{ .a = arena, .io = std.testing.io, .root = ".", .file = "test.slopifc", .diag = diag };
    return engine.run(source);
}

test "fail reports a selected branch's message verbatim" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: Diagnostic = .{};
    const valid = try runTest(a, "if(true, 1m, fail(\"unused\"))", &diag);
    try std.testing.expectEqual(1, valid.length);
    try std.testing.expectError(error.EvaluationFailed, runTest(a, "if(false, 1m, fail(\"too long: \" <> text(3m)))", &diag));
    try std.testing.expectEqualStrings("too long: 3000mm", diag.message);
    for ([_]Text{ "fail(1m)", "fail(\"  \")" }) |src| {
        try std.testing.expectError(error.EvaluationFailed, runTest(a, src, &diag));
        try std.testing.expectEqualStrings("fail expects a nonempty text message", diag.message);
    }
}

test "imported record access through a pipe and closure" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const result = try runTest(arena.allocator(),
        \\import "std:windows" as stock
        \\rows = {W01: stock.W18, W02: stock.W12}
        \\station = offset -> spec -> spec.width / 2 + offset
        \\rows |> map(station(100mm)) |> lookup("W01")
    , &diag);
    try std.testing.expectApproxEqAbs(@as(f64, 1), result.length, 1e-12);
}

test "duplicate merge keys are never overwritten" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), "merge({one: 1}, {one: 2})", &diag));
    try std.testing.expectEqualStrings("duplicate key 'one'", diag.message);
}

test "private members and unsupported standard modules fail" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), "import \"std:windows\" as kit\nkit._stock", &diag));
    try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), "import \"std:missing\" as kit\nkit", &diag));
}

test "evaluate component examples with embedded libraries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    for ([_]Text{ "examples/components/windows.slopifc", "examples/components/studio.slopifc", "examples/components/bolts.slopifc" }) |entry| {
        const result = evaluate(arena.allocator(), std.testing.io, entry, &diag) catch |err| {
            std.debug.print("{s}:{d}:{d}: {s}\n", .{ diag.file, diag.line, diag.column, diag.message });
            return err;
        };
        try std.testing.expectEqualStrings("assemble", result.record.name);
    }
}

test "projects forbid sibling folders, cycles and leaky lexical captures" {
    const io = std.testing.io;
    var temp = std.testing.tmpDir(.{});
    defer temp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try temp.dir.createDirPath(io, "site");
    try temp.dir.createDirPath(io, "site-old");
    try temp.dir.writeFile(io, .{ .sub_path = "site-old/grid.slopifc", .data = "width = 1m" });
    const entry = "site/main.slopifc";
    try temp.dir.writeFile(io, .{ .sub_path = entry, .data = "import \"../site-old/grid.slopifc\" as d\nd.width" });
    const absolute = try temp.dir.realPathFileAlloc(io, entry, a);
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.EvaluationFailed, evaluate(a, io, absolute, &diag));
    try std.testing.expectEqualStrings("import leaves project", diag.message);
    try temp.dir.writeFile(io, .{ .sub_path = entry, .data = "import \"./grid.slopifc\" as d\nd.width" });
    try temp.dir.writeFile(io, .{ .sub_path = "site/grid.slopifc", .data = "import \"main.slopifc\" as m\nwidth = 1m" });
    try std.testing.expectError(error.EvaluationFailed, evaluate(a, io, absolute, &diag));
    try std.testing.expectEqualStrings("cyclic import", diag.message);
    try std.testing.expect(std.mem.endsWith(u8, diag.file, "grid.slopifc"));
    try std.testing.expectError(error.EvaluationFailed, runTest(a, "f = x -> x + later\nlater = 2\nf(1)", &diag));
    try std.testing.expectEqualStrings("unknown name 'later'", diag.message);
}

test "schedule diagnostic identifies the row within its library" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(),
        \\import "std:windows" as w
        \\w.schedule({W02: w.Station(code: "bogus", centre: 1m, sill: 1m)}, w.catalog)
    , &diag));
    try std.testing.expectEqualStrings("test.slopifc", diag.file);
    try std.testing.expectEqual(2, diag.line);
    try std.testing.expect(std.mem.startsWith(u8, diag.message, "map key 'W02': unknown key 'bogus' (in std:windows:"));
}

test "area and volume retain their units in records, arithmetic and collections" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const v = try runTest(arena.allocator(),
        \\Takeoff = record(face: :area, gross: :volume)
        \\face = 6000mm * 3m
        \\wall = Takeoff(face: face, gross: face * 300mm)
        \\net = wall.gross - 300mm * (1m * 2m)
        \\(wall.face, wall.gross, net, net / 0.3m, net / 16m2, face / 6m,
        \\  1000000mm2 == 1m2, 1000000000mm3 == 1m3, 2m3 / 0.5m3, sqrt(9m2),
        \\  text(1m2 + 1m2), text(2000000000mm3), [4m2] |> map(a -> 2m * a))
    , &diag);
    const xs = v.tuple;
    try std.testing.expectEqual(18, xs[0].area);
    try std.testing.expectApproxEqAbs(5.4, xs[1].volume, 1e-12);
    try std.testing.expectApproxEqAbs(4.8, xs[2].volume, 1e-12);
    try std.testing.expectApproxEqAbs(16, xs[3].area, 1e-12);
    try std.testing.expectApproxEqAbs(0.3, xs[4].length, 1e-12);
    try std.testing.expectEqual(3, xs[5].length);
    try std.testing.expect(xs[6].boolean and xs[7].boolean);
    try std.testing.expectEqual(4, xs[8].scalar);
    try std.testing.expectEqual(3, xs[9].length);
    try std.testing.expectEqualStrings("2m2", xs[10].text);
    try std.testing.expectEqualStrings("2m3", xs[11].text);
    try std.testing.expectEqual(8, xs[12].list[0].volume);
}

test "area and volume reject mismatches during inference and evaluation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    for ([_]Text{
        "1m3 + 1m2",
        "1m3 * 1m",
        "1m2 * 1m2",
        "1m2 / 1m3",
        "1m3 / 0m",
        "sqrt(-1m2)",
        "sqrt(1m3)",
        "if(true, 1m2, 1m * 1m2)",
        "Takeoff = record(face: :area)\nTakeoff(face: 1m3)",
        "[1m3] |> map(v -> v * 1m)",
        "[(1m, 2m)] |> map(v -> v * 1m)",
    }) |source| try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), source, &diag));
}

test "typed measurements survive arithmetic, records, field access and SI aliases" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const a = arena.allocator();
    const result = try runTest(a,
        \\Grade = record(e: :pressure, rho: :density, k: :conductivity, c: :specific_heat)
        \\g = Grade(e: 200GPa + 10000MPa, rho: 7.85g/cm3, k: 50W/mK, c: 0.47kJ/kgK)
        \\m = material("Steel", young_modulus: g.e, density: g.rho, yield_strength_pa: 355MPa)
        \\  |> thermal(conductivity: g.k, specific_heat: g.c)
        \\(m.young_modulus / 1GPa, m.density_kg_m3, m.yield_strength_pa, m.conductivity / 2, m.specific_heat, 1000Pa == 1kPa)
    , &diag);
    try std.testing.expectEqual(210, result.tuple[0].scalar);
    try std.testing.expectEqual(7850, result.tuple[1].scalar);
    try std.testing.expectEqual(355e6, result.tuple[2].scalar);
    try std.testing.expectEqual(25, result.tuple[3].conductivity);
    try std.testing.expectEqual(470, result.tuple[4].specific_heat);
    try std.testing.expect(result.tuple[5].boolean);
}

test "unit mismatches and duplicate assignments cannot be hidden by SI aliases" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    for ([_]Text{
        "material(\"X\", density: 5MPa)",
        "material(\"X\", young_modulus: 210)",
        "material(\"X\", young_modulus_pa: 210mm)",
        "material(\"X\", conductivity: 0W/mK)",
        "material(\"X\", density: 1kg/m3, density_kg_m3: 1)",
        "material(\"X\", yield_strength_pa: 10) |> mechanical(yield_strength: 10Pa)",
        "material(\"X\", poisson_ratio: 0.3Pa)",
        "1GPa + 1kg/m3",
    }) |source| try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), source, &diag));
}

test "generate stable keys from integer marks and preserve dimensions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const result = try runTest(arena.allocator(),
        \\n = ceil_count(2.9m / 1m)
        \\rows = 1..n |> map(i -> ("chair" <> text(i), i * 500mm)) |> to_map()
        \\(lookup(rows,"chair2"), text(round_to(1250mm, 500mm)), floor_count(3.1), count(3))
    , &diag);
    try std.testing.expectEqual(@as(f64, 1), result.tuple[0].length);
    try std.testing.expectEqualStrings("1000mm", result.tuple[1].text);
    try std.testing.expectEqual(@as(f64, 3), result.tuple[2].scalar);
    try std.testing.expectEqual(@as(f64, 3), result.tuple[3].scalar);
}

test "distinct row schemas cannot be smuggled into a schedule through merge" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(),
        \\A = record(width: :length)
        \\B = record(width: :length)
        \\merge({w1: A(width: 1m)}, {w2: B(width: 1m)})
    , &diag));
    try std.testing.expectEqualStrings("incompatible record declaration at 'w2': expected A, got B", diag.message);
}

test "editor overlays override entry and canonical imports without changing disk" {
    const io = std.testing.io;
    var temp = std.testing.tmpDir(.{});
    defer temp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try temp.dir.createDirPath(io, "lib");
    try temp.dir.writeFile(io, .{ .sub_path = "main.slopifc", .data = "import \"./lib/grid.slopifc\" as d\nd.width" });
    try temp.dir.writeFile(io, .{ .sub_path = "lib/grid.slopifc", .data = "width = 1m" });
    const main = try temp.dir.realPathFileAlloc(io, "main.slopifc", a);
    const grid = try temp.dir.realPathFileAlloc(io, "lib/grid.slopifc", a);
    const alias = try path.join(a, &.{ path.dirname(main).?, "lib", ".", "grid.slopifc" });
    var diag: Diagnostic = .{};
    const result = try evaluateWithOverlays(a, io, main, &diag, &.{
        .{ .path = main, .source = "import \"lib/grid.slopifc\" as d\nd.width * 2" },
        .{ .path = grid, .source = "width = 2m" },
        .{ .path = alias, .source = "width = 3m" },
    });
    try std.testing.expectEqual(@as(f64, 6), result.length);
    try std.testing.expectEqual(@as(f64, 1), (try evaluate(a, io, main, &diag)).length);
    try std.testing.expectError(error.Syntax, evaluateWithOverlays(a, io, main, &diag, &.{
        .{ .path = grid, .source = "# edit\nwidth = @" },
    }));
    try std.testing.expectEqualStrings(grid, diag.file);
    try std.testing.expectEqual(@as(usize, 2), diag.line);
}

test "unsaved entry and unsaved imports respect the canonical project root" {
    const io = std.testing.io;
    var temp = std.testing.tmpDir(.{});
    defer temp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try temp.dir.createDirPath(io, "site/lib");
    const root = try temp.dir.realPathFileAlloc(io, "site", a);
    const entry = try path.join(a, &.{ root, "main.slopifc" });
    const grid = try path.join(a, &.{ root, "lib", "grid.slopifc" });
    const other = try path.join(a, &.{ root, "..", "other.slopifc" });
    var diag: Diagnostic = .{};
    const v = try evaluateWithOverlays(a, io, entry, &diag, &.{
        .{ .path = entry, .source = "import \"lib/grid.slopifc\" as grid\ngrid.depth" },
        .{ .path = grid, .source = "depth = 9m" },
    });
    try std.testing.expectEqual(@as(f64, 9), v.length);
    try std.testing.expectError(error.EvaluationFailed, evaluateWithOverlays(a, io, entry, &diag, &.{
        .{ .path = entry, .source = "import \"../other.slopifc\" as other\nother.width" },
        .{ .path = other, .source = "width = 12m" },
    }));
    try std.testing.expectEqualStrings("import leaves project", diag.message);
}

test "skipped branches are checked at call sites without evaluating their domains" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: Diagnostic = .{};
    const ok = try runTest(a, "if(true, 1m, 1m / 0)", &diag);
    try std.testing.expectEqual(1, ok.length);
    const skipped = try runTest(a, "false and (1 / 0 > 1)", &diag);
    try std.testing.expect(!skipped.boolean);
    for ([_]Text{
        "if(true, 1m, 1deg)",
        "f = x -> if(true, x, x + 1kg/m3)\n3GPa |> f()",
        "R = record(k: :conductivity)\nif(true, R(k: 2W/mK), R(k: 7J/kgK))",
        "if(true, material(\"A\"), material(\"B\", density: 5MPa))",
        "false and (20W/mK > 2J/kgK)",
        "if(false, rectangle(20mm, 3deg), circle(50mm))",
    }) |input| try std.testing.expectError(error.EvaluationFailed, runTest(a, input, &diag));
    try std.testing.expectEqual(1, diag.line);
    try std.testing.expectEqual(27, diag.column);
}

test "frames reject zero and parallel directions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: Diagnostic = .{};
    for ([_]struct { Text, Text }{
        .{ "frame((0m, 0m, 0m), z: (0,0,0), x: :x)", "E_FRAME" },
        .{ "frame((0m, 0m, 0m), z: :z, x: (0,0,2))", "E_FRAME" },
    }) |case| {
        try std.testing.expectError(error.EvaluationFailed, runTest(a, case[0], &diag));
        try std.testing.expect(std.mem.startsWith(u8, diag.message, case[1]));
    }
}
test "curtain walls need plan points" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(),
        \\import "std:windows" as win
        \\win.curtain([(0m,0m,0m),(3m,0m,4m)], 3m)
    , &diag));
    try std.testing.expect(std.mem.find(u8, diag.message, "plan points") != null);
}

test "short curtain sides and bad bow spacing name the problem" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    for ([_][2]Text{
        .{ "import \"std:windows\" as win\nwin.curtain([(0m,0m),(0.001mm,0m)], 3m)", "leave no room for glass" },
        .{ "import \"std:layout\" as l\nl.bow((-2m,0m),(0m,2m),(2m,0m),spacing:0m)", "bow needs positive spacing" },
        .{ "import \"std:layout\" as l\nl.bow((-2m,0m),(0m,2m),(2m,0m),spacing:-1m)", "bow needs positive spacing" },
    }) |case| {
        try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), case[0], &diag));
        try std.testing.expect(std.mem.find(u8, diag.message, case[1]) != null);
    }
}

test "grid warnings include positional axes and equal levels do not set or change direction" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    _ = try runTest(arena.allocator(),
        \\axes = grid("G", {A:0m,B:2m,C:1m}, {D:2m,E:0m,F:1m})
        \\project({}, grid:axes, levels:[level("A",0m),level("B",0m),level("C",1m),level("D",1m)])
    , &diag);
    try std.testing.expectEqual(2, diag.warnings.items.len);
    try std.testing.expectEqual(1, diag.warnings.items[0].line);
    try std.testing.expectEqual(1, diag.warnings.items[1].line);
}

test "rotated grid intersections remain local and support level offsets" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const p = try runTest(arena.allocator(),
        \\wing = frame((10m, 20m, 0m), z: (0,0,1), x: (0,1,0))
        \\axes = grid("W", x: {A: 0m, B: 3m}, y: {r: 2m, s: 4m}, frame: wing)
        \\axes.at("B", "r", level("L1", 4m) - 50mm)
    , &diag);
    for (p.tuple, [3]f64{ 8, 23, 3.95 }) |n, x| try std.testing.expectApproxEqAbs(x, n.length, 1e-10);
}

test "nonzero anchor, clockwise bearing and uniform scale round trip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const result = try runTest(arena.allocator(),
        \\s = survey_map((10m, 20m, 3m), 100m, 200m, 9m, grid_bearing: 90deg, scale: 2)
        \\external = to_survey(s, (12m, 24m, 5m))
        \\(external, to_model(s, external))
    , &diag);
    for (result.tuple[0].tuple, [3]f64{ 108, 196, 13 }) |n, x| try std.testing.expectApproxEqAbs(x, n.length, 1e-10);
    for (result.tuple[1].tuple, [3]f64{ 12, 24, 5 }) |n, x| try std.testing.expectApproxEqAbs(x, n.length, 1e-10);
}

test "two point registration derives heading without fitting scale or tilt" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const src =
        \\p = control_mark("P", (0m, 5m, 2m), (103m, 204m, 12m))
        \\s = survey_map((0m,0m,0m), 100m,200m,10m, second: p)
        \\to_survey(s, (5m,0m,0m))
    ;
    const a = arena.allocator();
    const result = try runTest(a, src, &diag);
    for (result.tuple, [3]f64{ 104, 197, 10 }) |n, x| try std.testing.expectApproxEqAbs(x, n.length, 1e-10);
    for ([_]Text{ "203m", "205m" }) |n| {
        try std.testing.expectError(error.EvaluationFailed, runTest(a, try std.mem.replaceOwned(u8, a, src, "204m", n), &diag));
        try std.testing.expect(std.mem.find(u8, diag.message, "surveyed position") != null);
    }
    try std.testing.expectError(error.EvaluationFailed, runTest(a, try std.mem.replaceOwned(u8, a, src, "12m", "12.1m"), &diag));
}

test "invalid grids and ambiguous survey input fail before authoring" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    for ([_]Text{
        "grid(\"G\", {A: 0m, B: 0m}, {C: 0m, D: 1m})",
        "grid(\"G\", {A: 0m, B: 3deg}, {C: 0m, D: 1m})",
        "grid(\"G\", {A: 0m, B: 2m}, {C: 0m, D: 1m}, frame: frame((0m,0m,0m), z: :x, x: :y))",
        "g = grid(\"G\", {A: 0m, B: 2m}, {C: 0m, D: 1m})\ng.at(\"Z\", \"D\")",
        "survey_map((0m,0m,0m),1m,2m,3m, grid_bearing: 1m)",
        "survey_map((0m,0m,0m),1m,2m,3m, grid_bearing: 0deg, scale: 0)",
        "survey_map((0m,0m,0m),1m,2m,3m, grid_bearing: 0deg, second: 2m)",
        "survey_map((0m,0m,0m),1m,2m,3m, second: control_mark(\"P\", (0m,0m,3m), (1m,2m,6m)))",
    }) |source| try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), source, &diag));
}

test "large maps, repeated lookups and lexical prefixes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const a = arena.allocator();
    const large = try runTest(a,
        \\pairs = ns -> map(ns, i -> (text(i), i)) |> to_map()
        \\data = merge(pairs(0..5000), pairs(5001..10000))
        \\map(0..10000, i -> lookup(data, text(i)))
    , &diag);
    try std.testing.expectEqual(10001, large.list.len);
    for (large.list, 0..) |item, i| try std.testing.expectEqual(@as(f64, @floatFromInt(i)), item.scalar);
    const prefix = "f = x -> x + later\na = 1\nb = 2\nc = 3\nd = 4\ne = 5\ng = 6\nh = 7\ni = 8\nj = 9\nk = 10\nl = 11\nm = 12\no = 13\np = 14\nq = 15\nlater = 16\n";
    try std.testing.expectError(error.EvaluationFailed, runTest(a, prefix ++ "f(1)", &diag));
    try std.testing.expectEqualStrings("unknown name 'later'", diag.message);
    try std.testing.expectEqual(17, (try runTest(a, prefix ++ "a + later", &diag)).scalar);
}

test "work and arena limits reject excessive ranges before allocating" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), "0..50000000", &diag));
    try std.testing.expect(std.mem.find(u8, diag.message, "work") != null);
    try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), "0..30000000", &diag));
    try std.testing.expect(std.mem.find(u8, diag.message, "memory") != null);
}

test "angles use degrees and exact quarter turns, including negative rotations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const v = try runTest(arena.allocator(),
        \\(sin(0deg), cos(90deg), sin(-450deg), cos(-720deg), tan(180deg),
        \\ sin(30deg), cos(-60deg), tan(-45deg), atan2(1m, -1m), atan2(x: 0, y: -1))
    , &diag);
    for (v.tuple[0..5], [_]f64{ 0, 0, -1, 1, 0 }) |x, expected| try std.testing.expectEqual(expected, x.scalar);
    for (v.tuple[5..8], [_]f64{ 0.5, 0.5, -1 }) |x, expected| try std.testing.expectApproxEqAbs(expected, x.scalar, 1e-12);
    try std.testing.expectEqual(135, v.tuple[8].angle);
    try std.testing.expectEqual(-90, v.tuple[9].angle);
}

test "scalar roots, matching dimensions, absolute values and Euclidean remainders" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const v = try runTest(arena.allocator(),
        \\skin = layers("L", [layer("A", 125mm), layer("B", 375mm)])
        \\(sqrt(0), sqrt(9), abs(-2MPa), abs(0), min(-5mm, 0m), max(0deg, -30deg),
        \\ mod(-7m, 3m), mod(6, -3), mod(0, 1), skin.thickness)
    , &diag);
    try std.testing.expectEqual(0, v.tuple[0].scalar);
    try std.testing.expectEqual(3, v.tuple[1].scalar);
    try std.testing.expectEqual(2e6, v.tuple[2].pressure);
    try std.testing.expectEqual(0, v.tuple[3].scalar);
    try std.testing.expectEqual(-0.005, v.tuple[4].length);
    try std.testing.expectEqual(0, v.tuple[5].angle);
    try std.testing.expectEqual(2, v.tuple[6].length);
    try std.testing.expectEqual(0, v.tuple[7].scalar);
    try std.testing.expectEqual(0, v.tuple[8].scalar);
    try std.testing.expectEqual(0.5, v.tuple[9].length);
}

test "repeat and filter preserve decimal keys, source order and tuple unpacking" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const v = try runTest(arena.allocator(),
        \\xs = repeat(12, i -> (i, 2 * i)) |> filter((a, b) -> a > 8 and b < 22)
        \\(xs, repeat(0, i -> 1 / 0), filter([3, -2, 1], x -> x > 0),
        \\ filter({z: 2, b: 0, a: 1}, x -> x > 0), filter([], x -> true))
    , &diag);
    const xs = v.tuple[0].map;
    try std.testing.expectEqual(2, xs.len);
    try std.testing.expectEqualStrings("9", xs[0].name);
    try std.testing.expectEqualStrings("10", xs[1].name);
    try std.testing.expectEqual(20, xs[1].value.tuple[1].scalar);
    try std.testing.expectEqual(0, v.tuple[1].map.len);
    try std.testing.expectEqual(3, v.tuple[2].list[0].scalar);
    try std.testing.expectEqual(1, v.tuple[2].list[1].scalar);
    try std.testing.expectEqualStrings("z", v.tuple[3].map[0].name);
    try std.testing.expectEqualStrings("a", v.tuple[3].map[1].name);
    try std.testing.expectEqual(0, v.tuple[4].list.len);
}

test "runs break on gaps and before absolute multiples, keeping singleton and final runs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const v = try runTest(arena.allocator(),
        \\a = 1..10 |> runs(i -> i != 5 and i != 7, every: 3)
        \\(a, runs(1..0, i -> true), runs(0..5, i -> false), runs(0..2, i -> true, every: 1))
    , &diag);
    for (v.tuple[0].map, [_]Text{ "1", "3", "6", "8", "9" }, [_]f64{ 2, 4, 6, 8, 10 }) |f, key, last| {
        try std.testing.expectEqualStrings(key, f.name);
        try std.testing.expectEqual(try std.fmt.parseFloat(f64, key), f.value.tuple[0].scalar);
        try std.testing.expectEqual(last, f.value.tuple[1].scalar);
    }
    try std.testing.expectEqual(0, v.tuple[1].map.len);
    try std.testing.expectEqual(0, v.tuple[2].map.len);
    try std.testing.expectEqual(3, v.tuple[3].map.len);
}

test "new helpers reject invalid dimensions, domains, collections and predicates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    for ([_]Text{
        "sin(1)",                             "cos(1m)",                              "tan(-270deg)",          "tan(90deg)",                          "tan(1Pa)",                         "atan2(0, 0)",                          "atan2(1, 1m)",
        "sqrt(-1)",                           "sqrt(1m)",                             "abs(true)",             "min(1m, 1deg)",                       "max(1, 1Pa)",                      "mod(1m, 0m)",                          "mod(1m, 1)",
        "repeat(-1, x -> x)",                 "repeat(1m, x -> x)",                   "repeat(1.5, x -> x)",   "repeat(0, 1)",                        "filter(1, x -> true)",             "filter([0], x -> x)",                  "filter({x: 1}, x -> x)",
        "runs(1..2, x -> x)",                 "runs([0, 2], i -> true)",              "runs([0m], i -> true)", "runs(1..3, i -> true, every: 0)",     "runs(1..3, i -> true, every: -1)", "runs(1..3, i -> true, every: 1m)",     "runs(1..3, i -> true, every: 0.5)",
        "x = layers(\"X\", [])\nx.thickness", "x = layers(\"X\", [1m])\nx.thickness", "assemble([])",          "if(true, [], filter(1..3, i -> 1m))", "if(true, {}, runs(0..1, i -> 1))", "if(true, {}, repeat(3, i -> i + 1m))", "if(true, 0m, sin(1m) * 1m)",
        "if(true, 1, sqrt(4m))",              "if(true, 1m, min(2m, 2deg))",
    }) |src| {
        try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), src, &diag));
        try std.testing.expect(diag.message.len != 0);
    }
}

test "direction symbols agree with triples in frames, rotations and sweep references" {
    const frames = @import("frames.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const v = try runTest(arena.allocator(),
        \\f = (x, y, z) -> frame((0m, 0m, 0m), x: x, z: z)
        \\s = ref -> sweep(circle(1m), line((0m, 0m, 0m), (0m, 2m, 0m)), x: ref)
        \\(f(:x, :y, :z), f((1,0,0), (0,1,0), (0,0,1)), s(:z), s((0,0,1)))
    , &diag);
    try std.testing.expectEqualDeep(try frames.parse(v.tuple[0]), try frames.parse(v.tuple[1]));
    const geometry = @import("geometry.zig");
    var d = geometry.Diagnostic{ .a = arena.allocator(), .out = &diag };
    try std.testing.expectEqualDeep((try geometry.Solid.parse(&d, &.{}, v.tuple[2])).pose, (try geometry.Solid.parse(&d, &.{}, v.tuple[3])).pose);
}

test "collection syntax and source positions do not change the plan" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: Diagnostic = .{};
    const part = "p = part(\"P\", kind: :member, material: \"Steel\", body: extrude(circle(10mm), 1m))\n";
    const flat = try runTest(a, part ++ "assemble(repeat(3, i -> place(p, (i * 1m, 0m, 0m))))", &diag);
    const other = try runTest(a, "\n# moved\n" ++ part ++
        \\xs = 0..2 |> map(i -> (text(i), p |> place((i * 1m, 0m, 0m)))) |> to_map()
        \\assemble(xs)
    , &diag);
    try std.testing.expect(flat.record.at.?.line != other.record.at.?.line);
    const plan = try std.json.Stringify.valueAlloc(a, flat, .{});
    try std.testing.expect(std.mem.find(u8, plan, "test.slopifc") == null);
    try std.testing.expectEqualStrings(plan, try std.json.Stringify.valueAlloc(a, other, .{}));
    const with_empty = try runTest(a, part ++ "assemble(a: assemble(b: assemble(repeat(0, i -> p))) |> place((1m, 2m, 0m)), c: p)", &diag);
    const without = try runTest(a, part ++ "assemble(c: p)", &diag);
    try std.testing.expectEqualStrings(try std.json.Stringify.valueAlloc(a, with_empty, .{}), try std.json.Stringify.valueAlloc(a, without, .{}));
    try std.testing.expectError(error.EmptyAssembly, @import("assembly.zig").resolve(a, try runTest(a, "assemble(a: assemble())", &diag)));
}

test "assembly uses the library constructor, escaped path and exact product sources" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: Diagnostic = .{};
    const assembly = @import("assembly.zig");
    const entry = "scene.slopifc";
    const source =
        \\import "parts.slopifc" as lib
        \\local = part("L", kind: :member, body: extrude(circle(50mm), 1m), material: "Steel")
        \\assemble("a/b": assemble(pin: local), west: assemble(pin: lib.make("P")))
    ;
    const library =
        \\make = code ->
        \\  part(code, kind: :unknown, body: extrude(circle(50mm), 1m), material: "Steel")
    ;
    var overlays = [_]Overlay{ .{ .path = entry, .source = source }, .{ .path = "parts.slopifc", .source = library } };
    const raw = try evaluateWithOverlays(a, std.testing.io, entry, &diag, &overlays);
    try std.testing.expectError(error.InvalidGeometry, assembly.resolveWith(a, raw, &diag, null));
    try std.testing.expect(std.mem.endsWith(u8, diag.file, "parts.slopifc"));
    try std.testing.expectEqual(2, diag.line);
    try std.testing.expectEqual(3, diag.column);
    try std.testing.expect(std.mem.startsWith(u8, diag.message, "west/pin: part: unknown kind :unknown"));
    overlays[1].source = try std.mem.replaceOwned(u8, a, library, ":unknown", ":member");
    var sources: Sources = .{};
    const valid = try evaluateMapped(a, std.testing.io, entry, &diag, &overlays, &sources);
    const model = try assembly.resolveWith(a, valid, &diag, &sources.products);
    try std.testing.expectEqual(2, model.products.items.len);
    try std.testing.expect(std.mem.endsWith(u8, sources.products.get("west/pin").?.file, "parts.slopifc"));
    try std.testing.expect(std.mem.endsWith(u8, sources.products.get("a~1b/pin").?.file, entry));
}

test "a nested library opening points to the innermost project call and the library line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: Diagnostic = .{};
    const root = try runTest(a,
        \\import "std:windows" as win
        \\light = x -> win.at_centre(win.W12, x, 900mm)
        \\w = wall((0m,0m), (4m,0m), 200mm, from: level("G",0m), to: level("T",1.79497m))
        \\host(w, {front: light(2m)})
    , &diag);
    try std.testing.expectError(error.InvalidGeometry, @import("assembly.zig").resolveWith(a, root, &diag, null));
    try std.testing.expectEqualStrings("test.slopifc", diag.file);
    try std.testing.expectEqual(2, diag.line);
    try std.testing.expectEqual(14, diag.column);
    try std.testing.expect(std.mem.find(u8, diag.message, "opening head 2.1 m is 305 mm above the wall top 1.795 m (in std:windows:") != null);
}

test "opening diagnostics name both occurrences, dimensions and the failing call" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const resolve = @import("assembly.zig").resolveWith;
    var diag: Diagnostic = .{};
    const start =
        \\w = wall((0m, 0m), (4m, 0m), 200mm, from: level("G",0m), to: level("T",2.1m))
        \\d = opening(1m,2m) |> at(500mm)
        \\
    ;
    const high = try runTest(a, start ++ "x = opening(1m, 1.4m, sill: 800mm) |> at(2m)\nassemble(ground: assemble(south: host(w, {kitchen: x})))", &diag);
    try std.testing.expectError(error.InvalidGeometry, resolve(a, high, &diag, null));
    try std.testing.expectEqualStrings("ground/south/kitchen: opening head 2.2 m is 100 mm above the wall top 2.1 m", diag.message);
    try std.testing.expectEqual(3, diag.line);
    try std.testing.expectEqual(5, diag.column);
    const overlap = try runTest(a, start ++ "x = opening(1m, 1.4m, sill: 500mm) |> at(1.4m)\nassemble(south: host(w, {D01: d, kitchen: x}))", &diag);
    try std.testing.expectError(error.InvalidGeometry, resolve(a, overlap, &diag, null));
    try std.testing.expect(std.mem.startsWith(u8, diag.message, "south/kitchen: opening overlaps south/D01 by 100 mm"));
}

test "ten thousand placements and seventy thousand candidate crossings" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: Diagnostic = .{};
    const start = std.Io.Clock.awake.now(std.testing.io);
    const model = try runTest(a,
        \\stick = part("A", kind: :member, body: extrude(rectangle(50mm, 50mm), 1m), material: "Steel")
        \\assemble(1..10000 |> map(i -> (text(i), place(stick, (i * 1m, 0m, 0m)))) |> to_map())
    , &diag);
    const elapsed = start.durationTo(std.Io.Clock.awake.now(std.testing.io));
    if (@import("builtin").mode == .fast) try std.testing.expect(elapsed.toMilliseconds() < 200);
    const resolve = @import("assembly.zig").resolve;
    try std.testing.expectEqual(10000, (try resolve(a, model)).products.items.len);
    const lattice = try runTest(a,
        \\stick = part("A", kind: :member, body: extrude(rectangle(50mm, 50mm), 1m), material: "Steel")
        \\row = y -> runs(0..699, i -> mod(i, 7) == 0)
        \\  |> map((first, last) -> place(stick, (first * 1m, y * 1m, 0m))) |> assemble()
        \\assemble(repeat(100, row))
    , &diag);
    try std.testing.expectEqual(10000, (try resolve(a, lattice)).products.items.len);
}

test "named defaults see earlier arguments including overrides and keep captured prefixes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const v = try runTest(arena.allocator(),
        \\base = 50mm
        \\make = (w, h: w * 2, sill: h / 2 + base, project: x -> x + sill) -> project(w)
        \\caller = base -> make(1m)
        \\lazy = (x: 1 / 0) -> x
        \\(caller(100m), 1m |> make(h: 4m), make(sill: 900mm, w: 1m), lazy(x: 42))
    , &diag);
    try std.testing.expectApproxEqAbs(2.05, v.tuple[0].length, 1e-12);
    try std.testing.expectApproxEqAbs(3.05, v.tuple[1].length, 1e-12);
    try std.testing.expectApproxEqAbs(1.9, v.tuple[2].length, 1e-12);
    try std.testing.expectEqual(42, v.tuple[3].scalar);
}

test "defaults respect storeys, callback arity and inferred dimensions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const v = try runTest(arena.allocator(),
        \\ground = level("Ground", 2m)
        \\height = (base, sill: 900mm, top: base + sill + 1m) -> (top, top - base)
        \\calc = (i, step: 2) -> i * step
        \\rows = [(2, 3)] |> map((a, b, delta: 1) -> a + b + delta)
        \\keep = (i, cap: 2) -> i < cap
        \\(height(ground), repeat(3, calc), rows, filter(1..4, keep), runs(0..5, keep))
    , &diag);
    const record = v.tuple[0].tuple;
    try std.testing.expectEqualStrings("Ground", record[0].level.name);
    try std.testing.expectEqual(2, record[0].level.base.?);
    try std.testing.expectApproxEqAbs(3.9, record[0].level.elevation, 1e-12);
    try std.testing.expectApproxEqAbs(1.9, record[1].length, 1e-12);
    try std.testing.expectEqual(4, v.tuple[1].map[2].value.scalar);
    try std.testing.expectEqual(6, v.tuple[2].list[0].scalar);
    try std.testing.expectEqual(1, v.tuple[3].list.len);
    try std.testing.expectEqual(1, v.tuple[4].map[0].value.tuple[1].scalar);
}

test "default errors and constructor spans belong to the defining module" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const a = arena.allocator();
    const entry = "defaults.slopifc";
    const library =
        \\offset = 1m
        \\make = (width, shape: rectangle(width, offset)) -> shape
        \\bad = (x, y: sqrt(x)) -> y
    ;
    var overlays = [_]Overlay{
        .{ .path = entry, .source = "import \"sizes.slopifc\" as s\noffset = 2m\ns.make(3m)" },
        .{ .path = "sizes.slopifc", .source = library },
    };
    const shape = try evaluateWithOverlays(a, std.testing.io, entry, &diag, &overlays);
    try std.testing.expectEqual(1, values.field(shape, "1").?.length);
    try std.testing.expect(std.mem.endsWith(u8, shape.record.at.?.file, "sizes.slopifc"));
    try std.testing.expectEqual(2, shape.record.at.?.line);
    overlays[0].source = "import \"sizes.slopifc\" as s\ns.bad(-1)";
    try std.testing.expectError(error.EvaluationFailed, evaluateWithOverlays(a, std.testing.io, entry, &diag, &overlays));
    try std.testing.expect(std.mem.endsWith(u8, diag.file, "sizes.slopifc"));
    try std.testing.expectEqual(3, diag.line);
    try std.testing.expectEqual(14, diag.column);
}

test "default parameters reject positional overrides, forward references and bad dimensions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    for ([_]Text{
        "f = (x, y: 1) -> y\nf(1, 2)",
        "f = (x, y: 1) -> y\nf(1, x: 2)",
        "f = (x, y: 1) -> y\nf(1, z: 2)",
        "f = (x, y: 1) -> y\nf(y: 2)",
        "f = (x: y, y: 1) -> x\nf(y: 2)",
        "f = (x: later) -> x\nlater = 1\nf()",
        "f = (x, y: x + 1m) -> y\nif(true, 1m, f(1deg))",
        "f = (x, y: 1m) -> x + y\nif(true, 1m, f(1m, y: 2deg))",
    }) |src| try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), src, &diag));
}

test "postfix reads chain across calls, records and signed ranges" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diagnostic = .{};
    const v = try runTest(arena.allocator(),
        \\Size = record(x: :length)
        \\size = n -> Size(x: n * 1m)
        \\rows = [[size(1)], [size(2)]]
        \\(size(2).x, rows[1][0].x, (-1..1 |> map(i -> i + 1))[0], runs(-1..1, i -> true))
    , &d);
    try std.testing.expectEqual(2, v.tuple[0].length);
    try std.testing.expectEqual(2, v.tuple[1].length);
    try std.testing.expectEqual(0, v.tuple[2].scalar);
    try std.testing.expectEqualStrings("-1", v.tuple[3].map[0].name);
    for ([_]Text{ "-1", "1", "0.5" }) |i| {
        try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), try std.fmt.allocPrint(arena.allocator(), "[2][{s}]", .{i}), &d));
        try std.testing.expect(std.mem.find(u8, d.message, i) != null and std.mem.find(u8, d.message, "length 1") != null);
    }
}

test "properties preserves a product's type in an optional branch" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diagnostic = .{};
    const v = try runTest(arena.allocator(),
        \\p = part(kind: :plate, body: box(1m,1m,1m))
        \\if(true, p |> properties("Status", {Name: "New"}), {})
    , &d);
    try std.testing.expectEqualStrings("properties", v.record.name);
}

test "reserved end and concatenation before a pipe explain the source of the mistake" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diagnostic = .{};
    try std.testing.expectError(error.Syntax, runTest(arena.allocator(), "x -> do\nassemble(end: x)\nend", &d));
    try std.testing.expect(std.mem.find(u8, d.message, "'end' is reserved") != null);
    try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), "f = x -> x + 1\n[1m] <> (1..2) |> map(f)", &d));
    try std.testing.expectEqual(2, d.line);
    try std.testing.expect(std.mem.find(u8, d.message, "whole concatenation") != null);
    const v = try runTest(arena.allocator(), "[1] <> (1..2) |> map(x -> x + 1)", &d);
    try std.testing.expectEqual(2, v.list[0].scalar);
}

test "point arithmetic preserves arity and dimensions, even in skipped branches" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diagnostic = .{};
    const v = try runTest(arena.allocator(),
        \\a = (1m, 2m, 3m)
        \\b = a + (3m, 4m, 0m)
        \\(abs(b - a), direction(b - a), lerp(a, b, 0.5), lerp(20deg, 40deg, 0.25),
        \\ 2m * direction((0m, 4m)), -(b - a) / 2, scan([1m, 2m], 0m, (x,y) -> x + y), count([1,2]))
    , &d);
    try std.testing.expectEqual(5, v.tuple[0].length);
    try std.testing.expectApproxEqAbs(0.6, v.tuple[1].tuple[0].scalar, 1e-12);
    try std.testing.expectEqual(4, v.tuple[2].tuple[1].length);
    try std.testing.expectEqual(25, v.tuple[3].angle);
    try std.testing.expectEqual(2, v.tuple[4].tuple[1].length);
    try std.testing.expectEqual(-1.5, v.tuple[5].tuple[0].length);
    try std.testing.expectEqual(3, v.tuple[6].list[2].length);
    try std.testing.expectEqual(2, v.tuple[7].scalar);
    for ([_]Text{ "direction((0m,0m))", "lerp(1m,2deg,1)", "(1m,1m) + (1m,1m,1m)", "(1m,1) * 2", "(1m,1m) * 2m", "(1m,1m) / 0", "if(true,1,abs((1m,1m)+(1m,1m,1m)))", "if(true,1m,lerp(1m,2m,2deg))" }) |s|
        try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), s, &d));
}

test "common slips name the cause and what to write instead" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diagnostic = .{};
    for ([_]struct { Text, Text }{
        .{ "fs = [x -> x]\nfs[0](1)", "Only a name can be called" },
        .{ "(1m, 2m) == (1m, 2m)", "== cannot compare tuple with tuple. Compare coordinates" },
        .{ "material(\"A\") == material(\"B\")", "== cannot compare material with material. Compare material_name(a)" },
        .{ "count({a: 1})", "count expects a list or a nonnegative scalar, got map" },
        .{ "ceil_count(-1)", "ceil_count expects a nonnegative scalar, got -1" },
        .{ "[(1m, 2m)][0][1]", "Read a pair or point with .x and .y" },
        .{ "x = 1\nline = 3m\nline((0m, 0m, 0m), (1m, 0m, 0m))", "'line' was given another meaning on line 2: it is a value of type length" },
        .{ "f = line -> line(1)\nf(2m)", "'line' was given another meaning on line 1" },
        .{ "a = [1]\n  <> [2]\na", "A line cannot start with '<>'. End the previous line with it." },
        .{ "f = x -> do\n  x\n  * 2\nend\nf(1)", "A line cannot start with '*'" },
        .{ "x = do\n  1\nend\nx", "'do' belongs to a function" },
    }) |case| {
        if (runTest(arena.allocator(), case[0], &d)) |_| return error.TestUnexpectedResult else |_| {}
        try std.testing.expect(std.mem.find(u8, d.message, case[1]) != null);
    }
    // A minus still begins an expression, and a pipe still continues one.
    try std.testing.expectEqual(-1, (try runTest(arena.allocator(), "a = 1\n-a", &d)).scalar);
    try std.testing.expectEqual(1, (try runTest(arena.allocator(), "[1]\n  |> count()", &d)).scalar);
}

test "point and direction coordinates are fields even on calls" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: Diagnostic = .{};
    const v = try runTest(arena.allocator(), "size = n -> (n * 1m, 1m)\nsize(2).x * direction((0m, 1m)).y", &d);
    try std.testing.expectEqual(2, v.length);
    try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), "(1m, 2m).z", &d));
}

test "reference features travel through bindings and functions without modifying the original" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const result = try runTest(arena.allocator(),
        \\door = ref("front/door")
        \\endpoint = w -> do
        \\  last = w.end
        \\  last
        \\end
        \\[door, door.left_jamb, door.end_head, ref("front").end, endpoint(ref("rear"))]
    , &diag);
    try std.testing.expect(values.field(result.list[0], "feature") == null);
    for (result.list[1..], [_]Text{ "left_jamb", "end_head", "end", "end" }, [_]Text{ "front/door", "front/door", "front", "rear" }) |item, feature, name| {
        try std.testing.expectEqualStrings("ref", item.record.name);
        try std.testing.expectEqualStrings(feature, values.field(item, "feature").?.symbol);
        try std.testing.expectEqualStrings(name, values.field(item, "0").?.text);
    }
}

test "reference feature errors identify invalid paths, spelling and chained selection" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_][2]Text{
        .{ "ref(42)", "nonempty element path" },
        .{ "ref(\"  \")", "nonempty element path" },
        .{ "ref(\"door\").rihgt_jamb", "Did you mean '.right_jamb'?" },
        .{ "w = ref(\"wall\")\nw.unknown", "Unknown reference feature" },
        .{ "ref(\"door\").base.top", "Already selected .base" },
    }) |case| {
        var diag: Diagnostic = .{};
        try std.testing.expectError(error.EvaluationFailed, runTest(arena.allocator(), case[0], &diag));
        try std.testing.expect(std.mem.find(u8, diag.message, case[1]) != null);
    }
}

test "reference constraints wrap a project model and leave identity intact" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const result = try runTest(arena.allocator(),
        \\a = ref("a")
        \\b = ref("b")
        \\p = part(kind: :column, body: box(1m, 1m, 2m))
        \\assemble(a: p, b: p) |> project(identity: "pinned")
        \\  |> fix(a)
        \\  |> constrain(a.max_x, b.min_x, distance: 100mm)
        \\  |> align(a.centre_y, b.centre_y)
        \\  |> equal(a.width, b.width)
    , &diag);
    try std.testing.expectEqualStrings("pinned", values.field(result, "identity").?.text);
    var item = values.field(result, "model").?;
    for ([_]Text{ "equal", "align", "constrain", "fix" }) |name| {
        try std.testing.expectEqualStrings(name, item.record.name);
        item = values.field(item, "0").?;
    }
    try std.testing.expectEqualStrings("assemble", item.record.name);
}

test "locks solve per axis in dependency order and preserve project metadata" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: Diagnostic = .{};
    const program =
        \\post = part(kind: :column, body: box(200mm, 300mm, 2m))
        \\assemble(anchor: post |> move(2m, 3m), b: post, c: post)
        \\  |> project(identity: "locked")
        \\  |> lock("c", :min_x, "b", :max_x, offset: 500mm)
        \\  |> clearance("anchor", "b", axis: :x, min: 800mm)
        \\  |> lock("b", :min_x, "anchor", :max_x, offset: 800mm)
        \\  |> lock("anchor", :max_y, "c", :max_y, offset: -200mm)
        \\  |> lock("c", :min_z, "anchor", :max_z)
    ;
    const raw = try runTest(a, program, &diag);
    try std.testing.expectEqualStrings("locked", values.field(raw, "identity").?.text);
    const made = try @import("assembly.zig").resolveWith(a, raw, &diag, null);
    const ps = made.products.items;
    try std.testing.expectEqual(3, ps.len);
    try std.testing.expectApproxEqAbs(3.1, ps[1].pose.origin[0], 1e-9);
    try std.testing.expectApproxEqAbs(3.8, ps[2].pose.origin[0], 1e-9);
    try std.testing.expectApproxEqAbs(-0.05, ps[0].pose.origin[1], 1e-9);
    try std.testing.expectApproxEqAbs(2.0, ps[2].pose.origin[2], 1e-9);
}

test "reversed wall and opening locks solve before overlap checks and follow the moving host once" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: Diagnostic = .{};
    const raw = try runTest(a,
        \\g = level("G",0m)
        \\wall_a = wall((10m,0m),(0m,0m),200mm,from:g,to:g+3m)
        \\hole = opening(1m,1m) |> at(2m)
        \\base = slab(rect(10m,3m),200mm,top:g) |> move(2m,0m)
        \\assemble(front: wall_a |> host({a:hole, b:hole}), base:base)
        \\  |> lock("front", :min_x, "base", :min_x)
        \\  |> lock("front/b", :min_x, "front/a", :max_x, offset: 250mm)
        \\  |> lock("front/b", :min_z, "front/a", :max_z, offset: 150mm)
        \\  |> clearance("front/a", "front/b", axis: :x, min: 250mm)
    , &diag);
    const ps = (try @import("assembly.zig").resolveWith(a, raw, &diag, null)).products.items;
    try std.testing.expectEqual(4, ps.len);
    try std.testing.expectApproxEqAbs(12.0, ps[0].pose.origin[0], 1e-9);
    try std.testing.expectApproxEqAbs(10.5, ps[2].pose.origin[0], 1e-9);
    try std.testing.expectApproxEqAbs(11.75, ps[3].pose.origin[0], 1e-9);
    try std.testing.expectApproxEqAbs(1.15, ps[3].pose.origin[2], 1e-9);
}

test "constraint diagnostics identify the conflicting rule, element and axis" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = "p = part(kind: :column, body: box(1m, 1m, 2m))\nassemble(a:p, b:p |> move(1.2m,0m), c:p)\n  |> ";
    for ([_][2]Text{
        .{ "lock(\"a\", :min_x, \"a\", :max_x)", "cannot reference itself" },
        .{ "lock(\"a\", :max_x, \"b\", :max_y)", "same axis" },
        .{ "lock(\"a\", :min_x, \"gone\", :max_x)", "single element named \"gone\"" },
        .{ "lock(\"a\", :min_x, \"b\", :max_x, offset: 3)", "with units" },
        .{ "lock(\"a\", :min_x, \"b\", :max_x) |> lock(\"b\", :min_x, \"a\", :max_x)", "Circular lock on x" },
        .{ "lock(\"a\", :min_x, \"b\", :max_x) |> lock(\"a\", :min_x, \"c\", :max_x)", "already locked to b on x" },
        .{ "clearance(\"a\", \"b\", axis: :x, min: 300mm)", "200 mm. Minimum 300 mm. Increase the gap by 100 mm" },
        .{ "clearance(\"a\", \"b\", axis: :x, min: -1mm)", "cannot be negative" },
    }) |example| {
        var diag: Diagnostic = .{};
        const raw = try runTest(a, try std.mem.concat(a, u8, &.{ base, example[0] }), &diag);
        try std.testing.expectError(error.InvalidGeometry, @import("assembly.zig").resolveWith(a, raw, &diag, null));
        try std.testing.expect(std.mem.find(u8, diag.message, example[1]) != null);
        try std.testing.expectEqual(3, diag.line);
    }
}
