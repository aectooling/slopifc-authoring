//! Cursor queries on the editor's tolerant token stream. No evaluation or I/O.
//! Results and scratch allocations belong to the request arena.
const std = @import("std");
const analysis = @import("analysis.zig");
const kinds = @import("kinds.zig");
const catalog = @import("catalog.zig");
const values = @import("value.zig");
const units = @import("units.zig");
const editor = @import("editor.zig");
const Allocator = std.mem.Allocator;
const Text = []const u8;
const Token = analysis.Token;
const Document = editor.Document;
const fmt = std.fmt.allocPrint;

fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}
fn starts(s: Text, prefix: Text) bool {
    return std.mem.startsWith(u8, s, prefix);
}
fn trim(s: Text) Text {
    return std.mem.trim(u8, s, " \n\t\r");
}
fn json(a: Allocator, value: anytype) !Text {
    return std.json.Stringify.valueAlloc(a, value, .{});
}

const grid_at = Info{ .name = "at", .kind = "function", .signature = "at(column, row, level?)", .parameters = &.{ "column", "row", "level" }, .positional_count = 3, .documentation = "Locate an XY grid intersection. Pass a level to get an XYZ point." };
const Info = struct {
    name: Text,
    kind: Text,
    signature: Text,
    documentation: Text,
    parameters: []const Text = &.{},
    parameter_help: []const Text = &.{},
    param_labels: []const Text = &.{},
    positional_count: usize = 0,

    fn entry(e: catalog.Entry) Info {
        return .{ .name = e.name, .kind = e.kind, .signature = e.signature, .documentation = e.documentation, .parameters = e.parameters, .parameter_help = e.parameter_help, .positional_count = e.positional_count };
    }

    fn help(self: Info, index: usize) Text {
        return if (index < self.parameter_help.len) self.parameter_help[index] else "";
    }

    fn measurement(self: Info, index: usize) ?units.Measurement {
        if (self.help(index).len == 0) return null;
        return units.measurement(self.parameters[index]);
    }

    // Local records and lambdas carry the actual declaration text in the index.
    fn local(a: Allocator, doc: Document, sym: analysis.Symbol) !Info {
        var result: Info = .{ .name = sym.name, .kind = sym.kind, .signature = sym.detail, .documentation = doc.path };
        const rhs = trim(sym.detail[(std.mem.findScalar(u8, sym.detail, '=') orelse return result) + 1 ..]);
        if (eq(sym.kind, "function")) {
            // The index retains the complete header even while the caller is
            // unfinished. Parse it so commas in nested defaults stay together.
            const parser = @import("parser.zig");
            var problem: parser.Diagnostic = .{};
            const tree = parser.parse(a, try fmt(a, "{s} 0", .{rhs}), false, &problem) catch |err| switch (err) {
                error.Syntax => return result,
                else => return err,
            };
            const lambda = tree.children[0];
            if (lambda.kind != .lambda) return result;
            result.parameters = lambda.params;
            result.param_labels = lambda.param_labels;
            result.signature = try fmt(a, "{s}({s})", .{ sym.name, try std.mem.join(a, ", ", lambda.param_labels) });
        } else if (eq(sym.kind, "record")) {
            const header = rhs;
            const args = if (std.mem.findScalar(u8, header, '(')) |open|
                header[open + 1 .. std.mem.findScalarPos(u8, header, open + 1, ')') orelse return result]
            else
                trim(header);
            result.signature = try fmt(a, "{s}({s})", .{ sym.name, args });
            var names: std.ArrayList(Text) = .empty;
            var parts = std.mem.splitScalar(u8, args, ',');
            while (parts.next()) |part| {
                const name = trim(part[0 .. std.mem.findScalar(u8, part, ':') orelse part.len]);
                if (name.len > 0) try names.append(a, name);
            }
            result.parameters = names.items;
        } else if (sym.top_level and doc.inferred.get(sym.name).name.len != 0 and literalType(rhs) == null) {
            result.signature = try fmt(a, "{s}: {s} = {s}", .{ sym.name, doc.inferred.get(sym.name).name, rhs });
        } else if (literalType(rhs)) |kind| {
            result.signature = try fmt(a, "{s}: {s} = {s}", .{ sym.name, kind, rhs });
        }
        return result;
    }

    fn paramType(self: Info, index: usize) Text {
        if (!eq(self.kind, "record")) {
            if (index >= self.parameters.len or !eq(self.kind, "function")) return "";
            if (index < self.param_labels.len) {
                const label = self.param_labels[index];
                const colon = std.mem.findScalar(u8, label, ':') orelse return "";
                return literalType(trim(label[colon + 1 ..])) orelse "";
            }
            if ((eq(self.name, "runs") and eq(self.parameters[index], "every")) or (eq(self.name, "repeat") and eq(self.parameters[index], "n"))) return "integer";
            if (eq(self.name, "box") and eq(self.parameters[index], "centred")) return "bool";
            if (eq(self.name, "sqrt")) return "scalar or area";
            return if (@import("infer.zig").dimension(self.name, self.parameters[index], index)) |dim| @tagName(dim) else "";
        }
        const start = std.mem.findScalar(u8, self.signature, '(') orelse return "";
        var fields = std.mem.splitScalar(u8, self.signature[start + 1 ..], ',');
        var i: usize = 0;
        while (fields.next()) |field| : (i += 1) {
            if (i != index) continue;
            const colon = std.mem.findScalar(u8, field, ':') orelse return "";
            return std.mem.trim(u8, field[colon + 1 ..], " \n\t\r:)");
        }
        return "";
    }
};

fn literalType(rhs: Text) ?Text {
    if (eq(rhs, "true") or eq(rhs, "false")) return "bool";
    if (starts(rhs, "level(")) return "level";
    if (starts(rhs, "\"")) return "text";
    if (starts(rhs, ":")) return "symbol";
    const unsigned = if (starts(rhs, "-")) rhs[1..] else rhs;
    if (unsigned.len == 0 or !std.ascii.isDigit(unsigned[0])) return null;
    const suffix = std.mem.findNone(u8, unsigned, "0123456789.") orelse return if (std.mem.findScalar(u8, unsigned, '.') == null) "integer" else "scalar";
    if (units.lookup(unsigned[suffix..])) |u| return @tagName(u.dimension);
    return null;
}

const Query = struct {
    a: Allocator,
    docs: []const Document,
    doc: Document,
    entries: []const catalog.Entry,
    offset: usize,
    // Includes a token under construction, excludes the synthetic EOF.
    tokens: []const Token,

    fn module(self: Query, alias: Text) ?Text {
        for (self.doc.index.imports) |imp| if (imp.end <= self.offset and eq(imp.alias, alias)) return imp.path;
        return null;
    }

    fn lookup(self: Query, alias: ?Text, name: Text, position: usize) !?Info {
        if (alias) |key| {
            if (eq(name, "at") and eq(self.doc.inferred.get(key).name, "grid")) return grid_at;
            const path = self.module(key) orelse return null;
            for (self.entries) |e| if (eq(e.module, path) and eq(e.name, name)) return Info.entry(e);
            const other = self.docs[editor.resolve(self.docs, self.doc, key) orelse return null];
            for (other.index.symbols) |sym| if (sym.public and eq(sym.name, name)) return try Info.local(self.a, other, sym);
            return null;
        }
        var i = self.doc.index.symbols.len;
        while (i > 0) {
            i -= 1;
            const sym = self.doc.index.symbols[i];
            if (!eq(name, sym.name)) continue;
            if (sym.start == position or (sym.scope_start <= position and position < sym.scope_end))
                return try Info.local(self.a, self.doc, sym);
        }
        for (self.entries) |e| if (e.module.len == 0 and eq(e.name, name)) return Info.entry(e);
        return null;
    }

    fn member(self: Query, end: usize) ?Text {
        if (end >= 2 and self.tokens[end - 1].is(".") and self.tokens[end - 2].tag == .id)
            return self.tokens[end - 2].value;
        return null;
    }

    // An incomplete trailing dot prevents inference. Also recognise the
    // common direct and bound ref("path") forms from the token stream.
    fn reference(self: Query, end: usize) !bool {
        if (end < 2 or !self.tokens[end - 1].is(".")) return false;
        const key = self.member(end);
        if (key) |name| {
            const t = self.doc.inferred.get(name);
            if (t.name.len != 0) return t.schema == null and eq(t.name, "reference");
        }
        for (self.doc.index.symbols) |sym| {
            if (eq(sym.name, "ref") and sym.scope_start <= self.offset and self.offset < sym.scope_end) return false;
        }
        if (key) |name| {
            const bound = try self.lookup(null, name, self.offset) orelse return false;
            if (!eq(bound.kind, "binding")) return false;
            const rhs = trim(bound.signature[(std.mem.findScalar(u8, bound.signature, '=') orelse return false) + 1 ..]);
            const ts = try analysis.tokenize(self.a, rhs);
            return ts.len == 5 and ts[0].is("ref") and ts[1].is("(") and ts[3].is(")");
        }
        return end >= 5 and self.tokens[end - 5].is("ref") and self.tokens[end - 4].is("(") and
            self.tokens[end - 2].is(")") and (end == 5 or !self.tokens[end - 6].is("."));
    }

    // Prefer resolved schemas, falling back to lexical constructor hints
    // when only the current line is available.
    fn record(self: Query, key: Text) !?Info {
        const bound = try self.lookup(null, key, self.offset) orelse return null;
        if (!eq(bound.kind, "binding")) return null;
        const t = self.doc.inferred.get(key);
        if (eq(t.name, "frame"))
            return .{ .kind = "record", .name = "frame", .signature = "frame(origin: point3, x: vector3, y: vector3, z: vector3)", .parameters = &.{ "origin", "x", "y", "z" }, .documentation = "A point and three unit directions." };
        if (t.get("x").name.len > 0 and t.schema == null) {
            const xyz: []const Text = if (t.get("z").name.len > 0) &.{ "x", "y", "z" } else &.{ "x", "y" };
            var fields: std.ArrayList(Text) = .empty;
            for (xyz) |axis| try fields.append(self.a, try fmt(self.a, "{s}: {s}", .{ axis, t.get(axis).name }));
            return .{ .kind = "record", .name = t.name, .signature = try fmt(self.a, "{s}({s})", .{ t.name, try std.mem.join(self.a, ", ", fields.items) }), .parameters = xyz, .documentation = "Vector coordinates." };
        }
        if (eq(t.name, "layers") or starts(trim(bound.signature[(std.mem.findScalar(u8, bound.signature, '=') orelse return null) + 1 ..]), "layers("))
            return .{ .kind = "record", .name = "layers", .signature = "layers(name: text, items: list, thickness: length)", .parameters = &.{ "name", "items", "thickness" }, .documentation = "Ordered layers with their total thickness." };
        if (t.schema != null and !t.constructor) {
            var sig: std.ArrayList(u8) = .empty;
            try sig.appendSlice(self.a, try fmt(self.a, "{s}(", .{t.name}));
            const params = try self.a.alloc(Text, t.fields.len);
            for (t.fields, params, 0..) |f, *p, i| {
                p.* = f.name;
                try sig.appendSlice(self.a, try fmt(self.a, "{s}{s}: :{s}", .{ if (i == 0) @as(Text, "") else ", ", f.name, f.ty.name }));
            }
            try sig.append(self.a, ')');
            return .{ .kind = "record", .name = t.name, .signature = sig.items, .parameters = params, .documentation = self.doc.path };
        }
        const tokens = try analysis.tokenize(self.a, bound.signature);
        if (tokens.len < 5 or tokens[2].tag != .id) return null;
        const qualified = tokens[3].is(".");
        const name: usize = if (qualified) 4 else 2;
        if (tokens.len <= name + 1 or !tokens[name + 1].is("(")) return null;
        const info = try self.lookup(if (qualified) tokens[2].value else null, tokens[name].value, self.offset) orelse return null;
        return if (eq(info.kind, "record")) info else null;
    }

    fn call(self: Query) !?Call {
        // Start at the innermost unclosed call. Skip closed tuples, maps,
        // lists and nested calls, even in a partially written argument list.
        var i = self.tokens.len;
        var depth: usize = 0;
        while (i > 0) {
            i -= 1;
            const t = self.tokens[i];
            if (closing(t)) depth += 1;
            if (!opening(t)) continue;
            if (depth > 0) {
                depth -= 1;
                continue;
            }
            if (!t.is("(") or i == 0) return null;
            const head = self.tokens[i - 1];
            if (head.tag != .id and !head.is("if")) return null;
            const alias = self.member(i - 1);
            const info = try self.lookup(alias, head.value, head.start) orelse return null;
            if (info.parameters.len == 0) return null;
            var begin = if (alias != null) i - 3 else i - 1;
            while (begin > 0 and self.tokens[begin - 1].tag == .eol) begin -= 1;
            const supplied = try self.a.alloc(bool, info.parameters.len);
            @memset(supplied, false);
            if (begin > 0 and self.tokens[begin - 1].is("|>")) supplied[0] = true;
            var result = Call{ .info = info, .supplied = supplied };
            var start = i + 1;
            for (self.tokens[start..], start..) |arg, j| {
                if (opening(arg)) depth += 1;
                if (closing(arg)) depth -|= 1;
                if (depth == 0 and arg.is(",")) {
                    result.argument(self.tokens[start..j], true);
                    start = j + 1;
                }
            }
            result.argument(self.tokens[start..], false);
            return result;
        }
        return null;
    }

    fn signature(self: Query) !?Text {
        const c = try self.call() orelse return null;
        const Parameter = struct { label: Text, documentation: Text };
        const params = try self.a.alloc(Parameter, c.info.parameters.len);
        for (params, c.info.parameters, 0..) |*p, name, i| p.* = .{ .label = name, .documentation = c.info.help(i) };
        const sig = .{ .label = c.info.signature, .documentation = c.info.documentation, .parameters = params, .activeParameter = c.active };
        return try json(self.a, .{ .signatures = .{sig}, .activeSignature = 0, .activeParameter = c.active });
    }

    fn complete(self: Query) !Text {
        const a = self.a;
        var list: std.ArrayList(Item) = .empty;
        var end = self.tokens.len;
        var prefix: Text = "";
        if (end > 0) {
            const last = self.tokens[end - 1];
            if (last.tag == .id and last.end >= self.offset) {
                prefix = self.doc.source[last.start..self.offset];
                end -= 1;
            }
        }
        if (try self.reference(end)) {
            for (values.reference_features) |group| {
                var names = std.mem.tokenizeScalar(u8, group.names, ' ');
                while (names.next()) |name| if (starts(name, prefix))
                    try list.append(a, .{ .label = name, .kind = 5, .detail = "feature", .documentation = group.help, .insertText = name });
            }
            return json(a, list.items);
        }
        if (self.member(end)) |key| {
            if (self.module(key)) |path| {
                if (starts(path, "std:")) {
                    for (self.entries) |e| {
                        if (eq(path, e.module) and starts(e.name, prefix)) try list.append(a, Item.from(Info.entry(e)));
                    }
                } else if (editor.resolve(self.docs, self.doc, key)) |target| {
                    const other = self.docs[target];
                    for (other.index.symbols) |sym| {
                        if (sym.public and starts(sym.name, prefix)) try list.append(a, Item.from(try Info.local(a, other, sym)));
                    }
                }
            } else if (eq(self.doc.inferred.get(key).name, "grid")) {
                if (starts("at", prefix)) try list.append(a, Item.from(grid_at));
            } else if (try self.record(key)) |info| {
                for (info.parameters, 0..) |name, i| {
                    if (starts(name, prefix)) try list.append(a, .{ .label = name, .kind = 5, .detail = info.paramType(i), .insertText = name });
                }
            }
            return json(a, list.items);
        }
        if (try self.call()) |c| {
            if (end > 0 and self.tokens[end - 1].is(":") and (eq(c.info.name, "part") or eq(c.info.name, "aggregate") or eq(c.info.name, "system"))) {
                const param = c.info.parameters[c.active];
                if (eq(param, "kind")) {
                    const aggregate = eq(c.info.name, "aggregate");
                    const colon = end >= 2 and self.tokens[end - 2].is("kind");
                    for (kinds.table) |k| {
                        if (!k.accepts(aggregate) or !starts(k.name, prefix)) continue;
                        try list.append(a, .{ .label = k.name, .kind = 20, .detail = k.class, .documentation = k.roles, .insertText = if (colon) try fmt(a, ":{s}", .{k.name}) else k.name });
                    }
                    return json(a, list.items);
                }
                if (eq(param, "role")) if (if (eq(c.info.name, "system")) @as(?kinds.Kind, kinds.system) else c.product) |k| {
                    var roles = std.mem.tokenizeScalar(u8, k.roles, ' ');
                    while (roles.next()) |role| {
                        const label = try std.ascii.allocLowerString(a, role);
                        if (!starts(label, prefix)) continue;
                        try list.append(a, .{ .label = label, .kind = 20, .detail = k.class, .insertText = if (end >= 2 and self.tokens[end - 2].is("role")) try fmt(a, ":{s}", .{label}) else label });
                    }
                    return json(a, list.items);
                };
            }
            if (end > 0 and self.tokens[end - 1].tag == .number and self.tokens[end - 1].end >= self.offset) {
                const t = self.tokens[end - 1];
                // Only the area overload of sqrt takes a unit suffix.
                const kind = c.info.paramType(c.active);
                const dimension: units.Dimension = if (c.info.measurement(c.active)) |m|
                    m.dimension
                else if (eq(kind, "scalar or area"))
                    .area
                else
                    std.meta.stringToEnum(units.Dimension, kind) orelse return "[]";
                const typed = self.doc.source[t.start..self.offset];
                const cut = std.mem.findNone(u8, typed, "0123456789.") orelse typed.len;
                const Edit = struct { range: editor.Range, newText: Text };
                const Suggestion = struct { label: Text, kind: u8 = 11, detail: Text, textEdit: Edit };
                var suffixes: std.ArrayList(Suggestion) = .empty;
                for (units.all) |u| {
                    if (u.dimension != dimension or !starts(u.suffix, typed[cut..])) continue;
                    const literal = try fmt(a, "{s}{s}", .{ typed[0..cut], u.suffix });
                    try suffixes.append(a, .{ .label = literal, .detail = c.info.help(c.active), .textEdit = .{ .range = editor.range(self.doc.source, t.start, t.end), .newText = literal } });
                }
                return json(a, suffixes.items);
            }
            if (c.suggest_names and c.active >= c.info.positional_count) {
                names: for (c.info.parameters, 0..) |name, i| {
                    if (i < c.info.positional_count or c.supplied[i] or !starts(name, prefix)) continue;
                    if (c.info.measurement(i)) |m| {
                        if (eq(name, m.legacy) and prefix.len <= m.name.len) continue;
                        for (c.info.parameters, c.supplied) |param, supplied| {
                            if (supplied and (eq(param, m.name) or eq(param, m.legacy))) continue :names;
                        }
                    }
                    const kind = c.info.paramType(i);
                    const label = try fmt(a, "{s}:", .{name});
                    try list.append(a, .{
                        .label = label,
                        .kind = 5,
                        .detail = if (kind.len == 0) c.info.signature else kind,
                        .documentation = c.info.help(i),
                        .insertText = try fmt(a, "{s} {s}", .{ label, if (eq(name, "every")) @as(Text, "1") else placeholder(kind) }),
                    });
                }
                if (list.items.len > 0 or eq(c.info.kind, "record")) return json(a, list.items);
            }
        }
        for (self.doc.index.symbols) |sym| {
            if (self.offset >= sym.scope_start and self.offset < sym.scope_end and starts(sym.name, prefix))
                try list.append(a, Item.from(try Info.local(a, self.doc, sym)));
        }
        for (self.entries) |e| if (e.module.len == 0 and starts(e.name, prefix)) try list.append(a, Item.from(Info.entry(e)));
        return json(a, list.items);
    }

    fn hover(self: Query) !?Text {
        if (self.tokens.len == 0) return null;
        const i = self.tokens.len - 1;
        const t = self.tokens[i];
        if (t.end < self.offset) return null;
        if (t.tag == .number) {
            const cut = std.mem.findNone(u8, t.value, "0123456789.") orelse return null;
            const u = units.lookup(t.value[cut..]) orelse return null;
            const raw = std.fmt.parseFloat(f64, t.value[0..cut]) catch return null;
            if (!std.math.isFinite(u.convert(raw))) return null;
            const help = try fmt(self.a, "{s} · {s} = {d} {s}", .{ @tagName(u.dimension), t.value, u.convert(raw), u.base() });
            return try json(self.a, .{ .contents = .{ .kind = "plaintext", .value = help }, .range = editor.range(self.doc.source, t.start, t.end) });
        }
        var info: Info = undefined;
        if (t.tag == .string) {
            // Do not treat arbitrary project strings or custom schedule codes as stock.
            // Only a lookup against the actual bundled catalogue identifies a key.
            if (i < 6 or !self.tokens[i - 6].is("lookup") or !self.tokens[i - 5].is("(") or
                !self.tokens[i - 3].is(".") or !self.tokens[i - 2].is("catalog") or !self.tokens[i - 1].is(",")) return null;
            const alias = self.tokens[i - 4].value;
            if (!eq(self.module(alias) orelse return null, "std:windows")) return null;
            if (t.value.len < 2 or t.value[t.value.len - 1] != '"') return null;
            info = try self.lookup(alias, t.value[1 .. t.value.len - 1], t.start) orelse return null;
            if (!eq(info.kind, "value")) return null;
        } else {
            if (t.tag != .id and !t.is("if")) return null;
            if (i > 0 and self.tokens[i - 1].is(":")) if (try self.call()) |c| {
                if (c.product) |k| {
                    const param = c.info.parameters[c.active];
                    const help = if (eq(param, "kind")) try fmt(self.a, "{s}\n{s}", .{ k.class, k.roles }) else if (eq(param, "role")) try fmt(self.a, "{s} · {s}", .{ k.class, k.role(t.value) }) else return null;
                    return try json(self.a, .{ .contents = .{ .kind = "plaintext", .value = help }, .range = editor.range(self.doc.source, t.start, t.end) });
                }
            };
            // A named argument can also be the spelling of a global function
            // (e.g. wall(..., material: ...)). Prefer its call-specific help.
            if (starts(std.mem.trimStart(u8, self.doc.source[t.end..], " \t"), ":")) {
                const call_site = try self.call() orelse return null;
                for (call_site.info.parameters, 0..) |param, n| {
                    if (!eq(param, t.value)) continue;
                    const help = call_site.info.help(n);
                    if (help.len == 0) return null;
                    return try json(self.a, .{ .contents = .{ .kind = "plaintext", .value = help }, .range = editor.range(self.doc.source, t.start, t.end) });
                }
                return null;
            }
            const key = self.member(i);
            if (try self.reference(i)) {
                const help = values.referenceHelp(t.value) orelse return null;
                info = .{ .name = t.value, .kind = "field", .signature = try fmt(self.a, "ref.{s}: feature", .{t.value}), .documentation = help };
            } else if (key != null and self.module(key.?) == null) {
                const schema = try self.record(key.?) orelse return null;
                for (schema.parameters, 0..) |name, j| {
                    if (!eq(name, t.value)) continue;
                    info = .{ .name = name, .kind = "field", .signature = try fmt(self.a, "{s}.{s}: {s}", .{ schema.name, name, schema.paramType(j) }), .documentation = schema.documentation };
                    break;
                } else return null;
            } else info = try self.lookup(key, t.value, t.start) orelse return null;
        }
        const value = try fmt(self.a, "{s}\n\n{s}", .{ info.signature, info.documentation });
        return try json(self.a, .{ .contents = .{ .kind = "plaintext", .value = value }, .range = editor.range(self.doc.source, t.start, t.end) });
    }
};

fn opening(token: Token) bool {
    return token.is("(") or token.is("[") or token.is("{");
}
fn closing(token: Token) bool {
    return token.is(")") or token.is("]") or token.is("}");
}

const Call = struct {
    info: Info,
    supplied: []bool,
    active: usize = 0,
    suggest_names: bool = false,
    product: ?kinds.Kind = null,

    fn argument(self: *Call, raw: []const Token, complete: bool) void {
        var args = raw;
        while (args.len > 0 and args[0].tag == .eol) args = args[1..];
        const named = args.len >= 2 and args[0].tag == .id and args[1].is(":");
        self.suggest_names = args.len == 0 or (args.len == 1 and args[0].tag == .id);
        self.active = std.mem.findScalar(bool, self.supplied, false) orelse self.supplied.len - 1;
        if (named) {
            for (self.info.parameters, 0..) |name, n| {
                if (eq(args[0].value, name)) {
                    self.active = n;
                    break;
                }
            } else return;
        }
        if (eq(self.info.parameters[self.active], "kind") and args.len >= 2 and args[args.len - 2].is(":"))
            self.product = kinds.find(args[args.len - 1].value, eq(self.info.name, "aggregate"));
        if (complete) self.supplied[self.active] = true;
    }
};

const Item = struct {
    label: Text,
    kind: u8,
    detail: Text,
    documentation: Text = "",
    insertText: Text,
    fn from(info: Info) Item {
        return .{
            .label = info.name,
            .kind = if (eq(info.kind, "record")) 22 else if (eq(info.kind, "function")) 3 else if (eq(info.kind, "import")) 9 else 6,
            .detail = info.signature,
            .documentation = info.documentation,
            .insertText = info.name,
        };
    }
};
fn placeholder(kind: Text) Text {
    if (eq(kind, "length")) return "0mm";
    if (eq(kind, "area")) return "0m2";
    if (eq(kind, "volume")) return "0m3";
    if (eq(kind, "angle")) return "0deg";
    for (units.measurements) |m| if (eq(kind, @tagName(m.dimension))) return m.example;
    if (eq(kind, "point2")) return "(0mm, 0mm)";
    if (eq(kind, "point3")) return "(0mm, 0mm, 0mm)";
    if (eq(kind, "text")) return "\"\"";
    if (eq(kind, "integer") or eq(kind, "scalar")) return "0";
    if (eq(kind, "bool")) return "false";
    return "";
}

pub fn respond(a: Allocator, method: Text, docs: []const Document, current: usize, offset: usize) !?Text {
    return respondWithCatalog(a, method, docs, current, offset, try catalog.entries(a));
}

pub fn respondWithCatalog(a: Allocator, method: Text, docs: []const Document, current: usize, offset: usize, entries: []const catalog.Entry) !?Text {
    if (current >= docs.len) return null;
    const doc = docs[current];
    const hover = eq(method, "textDocument/hover");
    const complete = eq(method, "textDocument/completion");
    const signature = eq(method, "textDocument/signatureHelp");
    if (!hover and !complete and !signature) return null;
    const cursor = @min(offset, doc.source.len);
    var n: usize = 0;
    var end: usize = 0;
    var in_string = false;
    for (doc.index.tokens) |t| {
        if (t.tag == .eof or t.start > cursor or (t.start == cursor and !(hover and (t.tag == .id or t.tag == .string or t.tag == .number)))) break;
        n += 1;
        end = t.end;
        in_string = t.tag == .string and (cursor < t.end or t.value.len < 2 or t.value[t.value.len - 1] != '"');
    }
    if ((end < cursor and std.mem.findScalar(u8, doc.source[end..cursor], '#') != null) or
        (in_string and complete))
        return if (complete) "[]" else null;
    const q = Query{ .a = a, .docs = docs, .doc = doc, .offset = cursor, .tokens = doc.index.tokens[0..n], .entries = entries };
    if (hover) return q.hover();
    if (signature) return q.signature();
    return try q.complete();
}

fn queryAtEnd(a: Allocator, method: Text, source: Text) !Text {
    const doc = Document{
        .uri = "file:///model.slopifc",
        .path = "/model.slopifc",
        .source = source,
        .index = try analysis.analyze(a, source),
    };
    return try respond(a, method, &.{doc}, 0, source.len) orelse error.MissingResponse;
}

test "reference completion, hover and distance help work before the model is complete" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "door = ref(\"front/door\")\n";
    const fields = try queryAtEnd(a, "textDocument/completion", src ++ "door.right_");
    try std.testing.expect(std.mem.find(u8, fields, "\"label\":\"right_jamb\"") != null);
    const inline_ref = try queryAtEnd(a, "textDocument/completion", "ref(\"wall\").en");
    try std.testing.expect(std.mem.find(u8, inline_ref, "\"label\":\"end\"") != null);
    const help = try queryAtEnd(a, "textDocument/hover", src ++ "door.right_jamb");
    try std.testing.expect(std.mem.find(u8, help, "nearer the end") != null);
    const units_list = try queryAtEnd(a, "textDocument/completion", src ++ "model |> constrain(door.right, win.left, distance: 30m");
    try std.testing.expect(std.mem.find(u8, units_list, "\"label\":\"30mm\"") != null);
    const nested = "last = w -> do\n  p = w.end\n  p\nend\nlast(ref(\"wall\"))";
    const index = try analysis.analyze(a, nested);
    try std.testing.expectEqual(0, index.diagnostics.len);
    try std.testing.expect(std.mem.find(u8, try @import("format.zig").format(a, nested), "w.end") != null);
}

test "assist: incomplete imports and named record arguments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const prefix = "import \"std:windows\" as glazing\n";
    const all = try queryAtEnd(a, "textDocument/completion", prefix ++ "glazing.");
    try std.testing.expect(std.mem.find(u8, all, "\"label\":\"W18\"") != null);
    try std.testing.expect(std.mem.find(u8, all, "\"label\":\"_stock\"") == null);
    const partial = prefix ++ "glazing.Station(code: \"W18,()\", \n  ";
    const rest = try queryAtEnd(a, "textDocument/completion", partial);
    try std.testing.expect(std.mem.find(u8, rest, "centre: 0mm") != null);
    try std.testing.expect(std.mem.find(u8, rest, "sill: 0mm") != null);
    try std.testing.expect(std.mem.find(u8, rest, "\"label\":\"code:\"") == null);
    const sig = try queryAtEnd(a, "textDocument/signatureHelp", partial ++ "sill: ");
    try std.testing.expect(std.mem.find(u8, sig, "\"activeParameter\":2") != null);
}

test "assist: area and volume slots offer only compatible units" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const prefix = "Takeoff = record(face: :area, net: :volume)\nTakeoff(";
    const names = try queryAtEnd(a, "textDocument/completion", prefix);
    try std.testing.expect(std.mem.find(u8, names, "face: 0m2") != null);
    try std.testing.expect(std.mem.find(u8, names, "net: 0m3") != null);
    const options = try queryAtEnd(a, "textDocument/completion", prefix ++ "net: 3m");
    try std.testing.expect(std.mem.find(u8, options, "\"label\":\"3mm3\"") != null);
    try std.testing.expect(std.mem.find(u8, options, "\"label\":\"3m3\"") != null);
    try std.testing.expect(std.mem.find(u8, options, "\"label\":\"3m2\"") == null);
    const roots = try queryAtEnd(a, "textDocument/completion", "side = sqrt(9m");
    try std.testing.expect(std.mem.find(u8, roots, "\"label\":\"9m2\"") != null);
    try std.testing.expect(std.mem.find(u8, roots, "\"label\":\"9mm2\"") != null);
    try std.testing.expect(std.mem.find(u8, roots, "\"label\":\"9m3\"") == null);
    const help = try queryAtEnd(a, "textDocument/hover", "face = 250000mm2");
    try std.testing.expect(std.mem.find(u8, help, "250000mm2 = 0.25 m2") != null);
}

test "assist: material pipes skip the input and retain units" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "material(\"Sheet\")\n  |> physical(density_kg_m3: 1000)\n  |> thermal(";
    const choices = try queryAtEnd(a, "textDocument/completion", source);
    try std.testing.expect(std.mem.find(u8, choices, "\"label\":\"material:\"") == null);
    try std.testing.expect(std.mem.find(u8, choices, "\"label\":\"conductivity:\"") != null);
    const legacy = try queryAtEnd(a, "textDocument/completion", source ++ "conductivity_");
    try std.testing.expect(std.mem.find(u8, legacy, "\"label\":\"conductivity_w_mk:\"") != null);
    try std.testing.expect(std.mem.find(u8, choices, "J/(kg·K)") != null);
    const chain = source ++ "conductivity_w_mk: 2)\n  |> appearance(rgb(10, 20, 30))\n  |> properties(\"Surface\", ";
    const help = try queryAtEnd(a, "textDocument/signatureHelp", chain);
    try std.testing.expect(std.mem.find(u8, help, "\"activeParameter\":2") != null);
    try std.testing.expect(std.mem.find(u8, help, "Nonempty map") != null);
}

test "assist: material signatures, units, local assignment and bundled examples" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "import \"std:materials\" as stock\n";
    const items = try queryAtEnd(a, "textDocument/completion", src ++ "stock.");
    try std.testing.expect(std.mem.find(u8, items, "\"label\":\"insulated_wall\"") != null);
    const brick = try queryAtEnd(a, "textDocument/hover", src ++ "stock.brick");
    try std.testing.expect(std.mem.find(u8, brick, "Demo facing brick") != null);
    const call = "material(\"example\", appearance: rgb(10, 20, 30), ";
    const suggestions = try queryAtEnd(a, "textDocument/completion", call);
    try std.testing.expect(std.mem.find(u8, suggestions, "\"label\":\"appearance:\"") == null);
    try std.testing.expect(std.mem.find(u8, suggestions, "\"label\":\"young_modulus:\"") != null);
    try std.testing.expect(std.mem.find(u8, suggestions, "kg/m³") != null);
    const help = try queryAtEnd(a, "textDocument/signatureHelp", call ++ "poisson_ratio: ");
    try std.testing.expect(std.mem.find(u8, help, "\"activeParameter\":6") != null);
    const layer = try queryAtEnd(a, "textDocument/completion", "rect(1m, 2m) |> slab(100mm, ");
    try std.testing.expect(std.mem.find(u8, layer, "\"label\":\"material:\"") != null);
    const full = call ++ "conductivity_w_mk: 0.8)";
    const doc = Document{ .uri = "file:///m.slopifc", .path = "/m.slopifc", .source = full, .index = try analysis.analyze(a, full) };
    const hint = (try respond(a, "textDocument/hover", &.{doc}, 0, call.len + 1)).?;
    try std.testing.expect(std.mem.find(u8, hint, "W/(m·K)") != null);
}

test "assist: pipeline consumes the first parameter and nested commas do not count" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "import \"std:roofs\" as roofs\nrect(11m,9m)\n  |> roofs.gable(";
    const piped = try queryAtEnd(a, "textDocument/signatureHelp", src);
    try std.testing.expect(std.mem.find(u8, piped, "\"activeParameter\":1") != null);
    const after = try queryAtEnd(a, "textDocument/signatureHelp", src ++ "level(\"Plate\", 3m), ");
    try std.testing.expect(std.mem.find(u8, after, "\"activeParameter\":2") != null);
}

test "assist: hover uses the catalogue and respects quoted keys and comments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "import \"std:windows\" as g\n";
    const h = try queryAtEnd(a, "textDocument/hover", src ++ "g.W18");
    try std.testing.expect(std.mem.find(u8, h, "1800mm") != null);
    const lookup = try queryAtEnd(a, "textDocument/hover", src ++ "lookup(g.catalog, \"W18\"");
    try std.testing.expect(std.mem.find(u8, lookup, "1350mm") != null);
    try std.testing.expectError(error.MissingResponse, queryAtEnd(a, "textDocument/hover", src ++ "\"W18\""));
    try std.testing.expectEqualStrings("[]", try queryAtEnd(a, "textDocument/completion", src ++ "# g."));
}

test "assist: local record and function signatures" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rec = try queryAtEnd(a, "textDocument/completion", "Post = record(height: :length, name: :text)\nPost(name: \"a\", h");
    try std.testing.expect(std.mem.find(u8, rec, "height: 0mm") != null);
    const sig = try queryAtEnd(a, "textDocument/signatureHelp", "make = (x, y) -> x + y\nmake(1, ");
    try std.testing.expect(std.mem.find(u8, sig, "make(x, y)") != null);
    const h = try queryAtEnd(a, "textDocument/hover", "study = 3.1m\nstudy");
    try std.testing.expect(std.mem.find(u8, h, "study: length = 3.1m") != null);
}

test "assist: respect positional-only geometry arguments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first = try queryAtEnd(a, "textDocument/completion", "opening(");
    try std.testing.expect(std.mem.find(u8, first, "\"label\":\"width:\"") == null);
    const next = try queryAtEnd(a, "textDocument/completion", "opening(1m, 1.2m, ");
    try std.testing.expect(std.mem.find(u8, next, "\"label\":\"height:\"") == null);
    try std.testing.expect(std.mem.find(u8, next, "\"label\":\"sill:\"") != null);
}

test "assist: instance members come from the constructor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "import \"std:windows\" as g\nrow = g.Station(code: \"W18\", centre: 2m, sill: 900mm)\n";
    const fields = try queryAtEnd(a, "textDocument/completion", src ++ "row.si");
    try std.testing.expect(std.mem.find(u8, fields, "\"label\":\"sill\"") != null);
    try std.testing.expect(std.mem.find(u8, fields, "\"label\":\"centre\"") == null);
    const h = try queryAtEnd(a, "textDocument/hover", src ++ "row.sill");
    try std.testing.expect(std.mem.find(u8, h, "Station.sill: length") != null);
}

test "assist: dirty imported datum, private members and UTF-16 hover range" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "import \"./grid.slopifc\" as d\n(\"\u{1f3e0}\", d.study)";
    const grid = "study = 3.3m\n_storey = 2.7m\n";
    var links = [_]?usize{1};
    const docs = [_]Document{
        .{ .uri = "file:///house.slopifc", .path = "/house.slopifc", .source = src, .index = try analysis.analyze(a, src), .links = &links },
        .{ .uri = "file:///grid.slopifc", .path = "/grid.slopifc", .source = grid, .index = try analysis.analyze(a, grid), .version = 3 },
    };
    const entries = try catalog.entries(a);
    const offset = std.mem.find(u8, src, "d.study").? + 2;
    const list = (try respondWithCatalog(a, "textDocument/completion", &docs, 0, offset, entries)).?;
    try std.testing.expect(std.mem.find(u8, list, "\"label\":\"study\"") != null);
    try std.testing.expect(std.mem.find(u8, list, "_storey") == null);
    const h = (try respondWithCatalog(a, "textDocument/hover", &docs, 0, offset + 1, entries)).?;
    try std.testing.expect(std.mem.find(u8, h, "study: length = 3.3m") != null);
    try std.testing.expect(std.mem.find(u8, h, "/grid.slopifc") != null);
    const result = try std.json.parseFromSliceLeaky(std.json.Value, a, h, .{});
    const start = result.object.get("range").?.object.get("start").?.object;
    try std.testing.expectEqual(@as(i64, 9), start.get("character").?.integer);
}

test "assist: unit, layer field and run splitting suggestions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const completion = "textDocument/completion";
    for ([_][2]Text{ .{ "sin(90d", "90deg" }, .{ "1..5 |> runs(i -> true, ev", "every: 1" }, .{ "s = layers(\"Test\", [])\ns.th", "thickness" }, .{ "rep", "repeat" } }) |item| {
        try std.testing.expect(std.mem.find(u8, try queryAtEnd(a, completion, item[0]), item[1]) != null);
    }
    const sig = try queryAtEnd(a, "textDocument/signatureHelp", "1..5 |> runs(i -> true, every: ");
    try std.testing.expect(std.mem.find(u8, sig, "runs(range, fn, every:?)") != null);
    try std.testing.expect(std.mem.find(u8, sig, "\"activeParameter\":2") != null);
}

test "assist: placement knows from: and a shift in one piece" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const start = "box(1m,1m,1m) |> ";
    for ([_][3]Text{
        .{ "completion", "place((0m,0m,0m), fr", "\"label\":\"from:\"" },
        .{ "hover", "place((0m,0m,0m), from: 1m", "place(component, where?, from:?, turn:?, about:?, on:?)" },
        .{ "signatureHelp", "place((0m,0m,0m), from: ", "own axes that lands on where" },
        .{ "signatureHelp", "move(", "whole shift as a pair or triple" },
    }) |item| {
        const method = try std.mem.concat(a, u8, &.{ "textDocument/", item[0] });
        const source = try std.mem.concat(a, u8, &.{ start, item[1] });
        const text = if (std.mem.eql(u8, item[0], "hover")) try queryAtEnd(a, method, start ++ "place") else try queryAtEnd(a, method, source);
        errdefer std.debug.print("{s}\n", .{text});
        try std.testing.expect(std.mem.find(u8, text, item[2]) != null);
    }
}

test "assist: defaults retain nested expressions and named-only slots" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "opening = (w, h: max(w, 2m), sill: 900mm) -> h + sill\n1m |> opening(";
    const sig = try queryAtEnd(a, "textDocument/signatureHelp", src ++ "sill: ");
    try std.testing.expect(std.mem.find(u8, sig, "opening(w, h: max(w, 2m), sill: 900mm)") != null);
    try std.testing.expect(std.mem.find(u8, sig, "\"activeParameter\":2") != null);
    const names = try queryAtEnd(a, "textDocument/completion", src ++ "h: 1m, ");
    try std.testing.expect(std.mem.find(u8, names, "sill: 0mm") != null);
    try std.testing.expect(std.mem.find(u8, names, "\"label\":\"h:\"") == null);
    const units_result = try queryAtEnd(a, "textDocument/completion", src ++ "sill: 90m");
    try std.testing.expect(std.mem.find(u8, units_result, "90mm") != null);
}

test "assist: connections, stages and revisions complete, sign and explain themselves" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2]Text{ .{ "fee", "feed" }, .{ "sys", "system" }, .{ "stag", "stages" }, .{ "stag", "\"stage\"" }, .{ "revi", "revision" }, .{ "buildi", "building" } }) |item| {
        try std.testing.expect(std.mem.find(u8, try queryAtEnd(a, "textDocument/completion", item[0]), item[1]) != null);
    }
    const named = try queryAtEnd(a, "textDocument/completion", "stage(\"Frame\", ");
    for ([_]Text{ "built:", "removed:", "days:", "start:", "finish:" }) |label| try std.testing.expect(std.mem.find(u8, named, label) != null);
    const roles = try queryAtEnd(a, "textDocument/completion", "p |> system(\"Sprinklers\", role: :fire");
    try std.testing.expect(std.mem.find(u8, roles, "fireprotection") != null);
    const sig = try queryAtEnd(a, "textDocument/signatureHelp", "p |> feed(\"pump\", ");
    try std.testing.expect(std.mem.find(u8, sig, "feed(group, from, to..., back:?)") != null);
    const hover = try queryAtEnd(a, "textDocument/hover", "p |> revision");
    try std.testing.expect(std.mem.find(u8, hover, "issue this file is") != null);
    const stages = try queryAtEnd(a, "textDocument/hover", "p |> stages");
    try std.testing.expect(std.mem.find(u8, stages, "stages(model, steps)") != null);
}

test "IFC completion separates parent classes and suggests roles from the chosen kind" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const classes = try queryAtEnd(a, "textDocument/completion", "part(kind: :san");
    try std.testing.expect(std.mem.find(u8, classes, "sanitary_terminal") != null);
    const roles = try queryAtEnd(a, "textDocument/completion", "p |> aggregate(:transport_element, role: :ele");
    try std.testing.expect(std.mem.find(u8, roles, "elevator") != null);
    const hover = try queryAtEnd(a, "textDocument/hover", "part(kind: :valve");
    try std.testing.expect(std.mem.find(u8, hover, "IfcValve") != null);
    try std.testing.expect(std.mem.find(u8, hover, "ISOLATING") != null);
}
