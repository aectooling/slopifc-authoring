//! Recovery-friendly lexical index for one immutable editor buffer. All ranges
//! are half-open UTF-8 byte ranges. Keep both the source and arena alive.
const std = @import("std");
const Text = []const u8;
const Allocator = std.mem.Allocator;
const eq = @import("value.zig").eq;

pub const Symbol = struct {
    name: Text,
    start: usize,
    end: usize,
    kind: Text,
    detail: Text,
    public: bool = false,
    scope_start: usize = 0,
    scope_end: usize = std.math.maxInt(usize),
    top_level: bool = false,
    used: bool = false,
};
pub const Ref = struct { name: Text, start: usize, end: usize, alias: ?Text = null, target: ?usize = null };
pub const Import = struct {
    alias: Text,
    path: Text,
    start: usize = 0,
    end: usize = 0,
    path_start: usize = 0,
    path_end: usize = 0,
};
pub const Diagnostic = struct { code: Text, message: Text, start: usize, end: usize, severity: u8 };
pub const Index = struct {
    symbols: []const Symbol,
    refs: []const Ref,
    imports: []const Import,
    diagnostics: []const Diagnostic,
    tokens: []const Token = &.{},
};
pub const Token = struct {
    tag: enum { id, number, string, word, eol, eof } = .word,
    value: Text,
    start: usize,
    end: usize,

    pub fn is(self: Token, raw: Text) bool {
        return eq(self.value, raw);
    }
};

fn oneOf(name: Text, choices: Text) bool {
    var it = std.mem.tokenizeScalar(u8, choices, ' ');
    while (it.next()) |word| if (eq(word, name)) return true;
    return false;
}

pub fn isKeyword(name: Text) bool {
    return oneOf(name, "import as true false if do end and or not");
}
pub fn isBuiltin(name: Text) bool {
    for (@import("value.zig").signatures) |sig| if (eq(name, sig.name)) return true;
    const values = @import("value.zig");
    return oneOf(name, values.numeric_helpers) or oneOf(name, values.collection_helpers) or eq(name, "record") or eq(name, "assemble") or values.geometryCall(name) != null;
}

fn ident(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// Keep every line break for cursor tools. Recover at a line break after an
/// unfinished string, even if the preceding character was a backslash.
pub fn tokenize(a: Allocator, source: Text) ![]const Token {
    var result: std.ArrayList(Token) = .empty;
    var pos: usize = 0;
    while (pos < source.len and result.items.len < 100_000) {
        const start = pos;
        const ch = source[pos];
        pos += 1;
        var tok = Token{ .start = start, .end = pos, .value = "" };
        switch (ch) {
            ' ', '\t' => continue,
            '#' => {
                while (pos < source.len and source[pos] != '\n' and source[pos] != '\r') pos += 1;
                continue;
            },
            '\n', '\r' => {
                if (ch == '\r' and pos < source.len and source[pos] == '\n') pos += 1;
                tok.tag = .eol;
            },
            '"' => {
                tok.tag = .string;
                while (pos < source.len and source[pos] != '\n' and source[pos] != '\r') {
                    const c = source[pos];
                    pos += 1;
                    if (c == '"') break;
                    if (c == '\\' and pos < source.len and source[pos] != '\n' and source[pos] != '\r') pos += 1;
                }
            },
            '0'...'9' => {
                tok.tag = .number;
                pos = @import("units.zig").suffixStart(source, start);
                pos = @import("units.zig").editingSuffixEnd(source, pos);
            },
            '_', 'A'...'Z', 'a'...'z' => {
                while (pos < source.len and ident(source[pos])) pos += 1;
                const member_end = eq(source[start..pos], "end") and result.items.len > 0 and result.items[result.items.len - 1].is(".");
                if (member_end or !isKeyword(source[start..pos])) tok.tag = .id;
            },
            else => {
                if (pos < source.len and oneOf(source[start .. pos + 1], "-> |> .. <> == != <= >=")) pos += 1;
                while (pos < source.len and source[pos] & 0xc0 == 0x80) pos += 1;
            },
        }
        tok.value = source[start..pos];
        tok.end = pos;
        try result.append(a, tok);
    }
    try result.append(a, .{ .tag = .eof, .start = pos, .end = pos, .value = "" });
    return result.items;
}

fn opens(t: Token) bool {
    return t.is("(") or t.is("[") or t.is("{") or t.is("do");
}
fn closes(t: Token) bool {
    return t.is(")") or t.is("]") or t.is("}") or (t.tag == .word and t.is("end"));
}

const Scope = struct {
    parent: ?*const Scope = null,
    names: std.StringHashMapUnmanaged(usize) = .empty,
    end: usize,
    fn get(self: *const Scope, name: Text) ?usize {
        var cursor: ?*const Scope = self;
        while (cursor) |scope| : (cursor = scope.parent) {
            if (scope.names.get(name)) |id| return id;
        }
        return null;
    }
};

const Scanner = struct {
    a: Allocator,
    source: Text,
    ts: []const Token,
    mate: []usize,
    symbols: std.ArrayList(Symbol) = .empty,
    refs: std.ArrayList(Ref) = .empty,
    imports: std.ArrayList(Import) = .empty,
    diagnostics: std.ArrayList(Diagnostic) = .empty,

    // Drop insignificant eols and pair delimiters once. Missing closers point
    // to the end of the buffer or a fresh binding on a subsequent line.
    fn init(a: Allocator, source: Text, raw: []const Token) !Scanner {
        var stack: std.ArrayList(usize) = .empty;
        var ts = try a.alloc(Token, raw.len);
        const mate = try a.alloc(usize, raw.len);
        var n: usize = 0;
        var newline: ?Token = null;
        for (raw, 0..) |tok, i| {
            if (tok.tag == .eol) {
                if (newline == null and n != 0) newline = tok;
                continue;
            }
            if (newline) |eol| {
                if (tok.tag == .id and raw[i + 1].is("=")) {
                    while (stack.items.len > 0 and !ts[stack.items[stack.items.len - 1]].is("do")) {
                        mate[stack.pop().?] = n;
                    }
                }
                const significant = stack.items.len == 0 or ts[stack.items[stack.items.len - 1]].is("do");
                if (significant and !tok.is("|>") and !oneOf(ts[n - 1].value, "= -> not or and == != < <= > >= |> .. <> + - * /")) {
                    ts[n] = eol;
                    n += 1;
                }
                newline = null;
            }
            ts[n] = tok;
            if (opens(tok)) {
                try stack.append(a, n);
            } else if (closes(tok)) {
                if (stack.pop()) |open| mate[open] = n;
            }
            n += 1;
        }
        for (stack.items) |open| mate[open] = n - 1;
        return .{ .a = a, .source = source, .ts = ts[0..n], .mate = mate };
    }

    fn diagnostic(self: *Scanner, start: usize, end: usize, severity: u8, code: Text, comptime format: Text, args: anytype) !void {
        if (self.diagnostics.items.len >= 100) return;
        try self.diagnostics.append(self.a, .{ .start = start, .end = end, .severity = severity, .code = code, .message = try std.fmt.allocPrint(self.a, format, args) });
    }

    fn declare(self: *Scanner, scope: *Scope, t: Token, kind: Text, detail: Text, visible: usize) !usize {
        const id = self.symbols.items.len;
        var cut = if (eq(kind, "function")) detail.len else @min(detail.len, 256);
        while (cut < detail.len and cut > 0 and detail[cut] & 0xc0 == 0x80) cut -= 1;
        try self.symbols.append(self.a, .{
            .name = t.value,
            .start = t.start,
            .end = t.end,
            .kind = kind,
            .detail = detail[0..cut],
            .public = scope.parent == null and !eq(kind, "import") and t.value[0] != '_',
            .top_level = scope.parent == null,
            .scope_start = visible,
            .scope_end = scope.end,
        });
        return id;
    }

    fn bind(self: *Scanner, scope: *Scope, id: usize) !void {
        const s = self.symbols.items[id];
        if (scope.names.contains(s.name) or (!eq(s.kind, "parameter") and scope.get(s.name) != null)) {
            try self.diagnostic(s.start, s.end, 1, "E_NAME", "Duplicate binding '{s}'", .{s.name});
        }
        try scope.names.put(self.a, s.name, id);
    }

    fn boundary(self: *Scanner, start: usize, stop: usize) usize {
        var i = start;
        while (i < stop) : (i += 1) {
            const t = self.ts[i];
            if (t.tag == .eol or t.is(",")) return i;
            if (opens(t)) {
                i = @min(self.mate[i], stop);
                if (i < stop and self.ts[i].tag == .eol) return i;
            }
        }
        return stop;
    }

    fn arrow(self: *Scanner, start: usize, stop: usize) ?usize {
        if (start + 1 >= stop) return null;
        const t = self.ts[start];
        if (t.tag == .id and self.ts[start + 1].is("->")) return start + 1;
        if (!t.is("(")) return null;
        const close = self.mate[start];
        if (close + 1 >= stop or !self.ts[close + 1].is("->")) return null;
        return close + 1;
    }

    fn forms(self: *Scanner, scope: *Scope, start: usize, stop: usize, depth: usize) error{OutOfMemory}!void {
        var i = start;
        while (i < stop) {
            const end = self.boundary(i, stop);
            const t = self.ts[i];
            if (t.is("import") and i + 3 < end and self.ts[i + 1].tag == .string and self.ts[i + 2].is("as") and self.ts[i + 3].tag == .id) {
                const path = self.ts[i + 1];
                const alias = self.ts[i + 3];
                const name = std.json.parseFromSliceLeaky(Text, self.a, path.value, .{}) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => "",
                };
                const id = try self.declare(scope, alias, "import", self.source[t.start..alias.end], alias.end);
                try self.bind(scope, id);
                try self.imports.append(self.a, .{ .alias = alias.value, .path = name, .start = alias.start, .end = alias.end, .path_start = path.start, .path_end = path.end });
            } else if (t.tag == .id and i + 1 < end and self.ts[i + 1].is("=")) {
                const rhs = i + 2;
                const arrow_at = self.arrow(rhs, end);
                const kind: Text = if (arrow_at != null) "function" else if (rhs < end and self.ts[rhs].is("record")) "record" else "binding";
                const last = arrow_at orelse end - 1;
                const id = try self.declare(scope, t, kind, self.source[t.start..self.ts[last].end], self.ts[end].end);
                try self.expr(scope, rhs, end, depth);
                // Bind only after evaluating the entire RHS, including closures.
                try self.bind(scope, id);
            } else {
                try self.expr(scope, i, end, depth);
            }
            i = end + 1;
        }
    }

    fn importsModule(self: *Scanner, scope: *Scope, token: Token, name: Text) bool {
        const symbol = self.symbols.items[scope.get(token.value) orelse return false];
        if (!eq(symbol.kind, "import")) return false;
        for (self.imports.items) |imp| if (imp.start == symbol.start) return eq(imp.path, name);
        return false;
    }

    // Lint only unambiguous section constructors. A variable could equally
    // be a circular tube, and an arbitrary library can define its own member.
    fn memberAxis(self: *Scanner, scope: *Scope, alias: usize, stop: usize) !void {
        const open = alias + 3;
        if (open >= stop or !self.ts[open].is("(") or !self.importsModule(scope, self.ts[alias], "std:layout")) return;
        const close = self.mate[open];
        if (close >= stop or !self.ts[close].is(")")) return;
        var positional: usize = @intFromBool(alias > 0 and self.ts[alias - 1].is("|>"));
        var directional = false;
        var i = open + 1;
        while (i < close) {
            const end = self.boundary(i, close);
            const named = i + 1 < end and self.ts[i + 1].is(":");
            if (named and self.ts[i].is("x")) return;
            const section = if (named) self.ts[i].is("section") else positional == 2;
            if (section) {
                const arg = self.ts[if (named) i + 2 else i..end];
                directional = (arg.len >= 2 and oneOf(arg[0].value, "rectangle profile") and arg[1].is("(") and scope.get(arg[0].value) == null) or
                    (arg.len >= 4 and arg[1].is(".") and arg[3].is("(") and self.importsModule(scope, arg[0], "std:profiles") and
                        oneOf(arg[2].value, "wide_flange angle channel rhs tee zed rectangular flanged"));
            }
            if (!named) positional += 1;
            i = end + 1;
        }
        if (directional) try self.diagnostic(self.ts[alias].start, self.ts[alias + 2].end, 2, "W_MEMBER_AXIS", "The default axis can roll this section as its slope changes. Set x: or use {s}.upright.", .{self.ts[alias].value});
    }

    fn expr(self: *Scanner, scope: *Scope, start: usize, stop: usize, depth: usize) error{OutOfMemory}!void {
        if (depth > 96) {
            try self.diagnostic(self.ts[start].start, self.ts[start].end, 1, "E_LIMIT", "Expression too deeply nested", .{});
            return;
        }
        var i = start;
        while (i < stop) {
            const t = self.ts[i];
            if ((t.tag == .id or t.tag == .string) and i + 1 < stop and self.ts[i + 1].is(":")) {
                i += 2;
                continue;
            }
            if (t.is(":") or t.is(".")) {
                i += if (i + 1 < stop and self.ts[i + 1].tag == .id) @as(usize, 2) else 1;
                continue;
            }
            if (self.arrow(i, stop)) |at| {
                const last = self.boundary(at + 1, stop);
                const end = if (self.ts[last].tag == .eof) self.source.len + 1 else self.ts[last].start;
                var local = Scope{ .parent = scope, .end = end };
                const parens = t.is("(");
                var j = if (parens) i + 1 else i;
                const close = if (parens) at - 1 else at;
                while (j < close) {
                    const param = self.ts[j];
                    const next = self.boundary(j, close);
                    if (param.tag == .id) {
                        // The new name becomes visible only after its default.
                        if (j + 1 < next and self.ts[j + 1].is(":")) try self.expr(&local, j + 2, next, depth + 1);
                        const id = try self.declare(&local, param, "parameter", param.value, self.ts[next].end);
                        try self.bind(&local, id);
                    }
                    j = next + 1;
                }
                try self.expr(&local, at + 1, last, depth + 1);
                i = last;
                continue;
            }
            if (opens(t)) {
                const last = @min(stop, self.mate[i]);
                if (t.is("do")) {
                    const end = if (self.ts[last].tag == .eof) self.source.len + 1 else self.ts[last].start;
                    var frame = Scope{ .parent = scope, .end = end };
                    try self.forms(&frame, i + 1, last, depth + 1);
                } else try self.expr(scope, i + 1, last, depth + 1);
                i = last + 1;
                continue;
            }
            // The limits of a number, as in x = 20 in 4 .. 40.
            if (t.is("in") and i > start and self.ts[i - 1].tag == .number) {
                i += 1;
                continue;
            }
            if (t.tag == .id) {
                const target = scope.get(t.value);
                try self.refs.append(self.a, .{ .name = t.value, .start = t.start, .end = t.end, .target = target });
                if (target) |id| {
                    const s = &self.symbols.items[id];
                    s.used = true;
                    if (eq(s.kind, "import") and i + 2 < stop and self.ts[i + 1].is(".") and self.ts[i + 2].tag == .id) {
                        const member = self.ts[i + 2];
                        if (member.is("member")) try self.memberAxis(scope, i, stop);
                        try self.refs.append(self.a, .{ .name = member.value, .alias = t.value, .start = member.start, .end = member.end });
                        i += 2;
                    }
                } else if (!isBuiltin(t.value)) {
                    try self.diagnostic(t.start, t.end, 1, "E_NAME", "Unknown name '{s}'", .{t.value});
                }
            }
            i += 1;
        }
    }
};

pub fn analyze(a: Allocator, source: Text) !Index {
    const tokens = try tokenize(a, source);
    var scan = try Scanner.init(a, source, tokens);
    var root = Scope{ .end = source.len + 1 };
    try scan.forms(&root, 0, scan.ts.len - 1, 0);
    for (scan.symbols.items) |s| {
        if (!s.used and !s.public and !eq(s.kind, "parameter") and !eq(s.name, "_")) {
            const what: Text = if (eq(s.kind, "import")) "import" else if (s.top_level) "private binding" else "local binding";
            try scan.diagnostic(s.start, s.end, 2, "W_UNUSED", "Unused {s} '{s}'", .{ what, s.name });
        }
    }
    return .{ .symbols = scan.symbols.items, .refs = scan.refs.items, .imports = scan.imports.items, .diagnostics = scan.diagnostics.items, .tokens = tokens };
}

test "alias, member, symbol literal, escaped string, map labels and units" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const src =
        \\import ".\/dims.slopifc" as d
        \\height = d.datum.height # d.datum.height
        \\values = {height: height, kind: :height, "d": "d.\"height", pitch: 30deg, width: 1.5m}
    ;
    const index = try analyze(arena.allocator(), src);
    try std.testing.expectEqual(@as(usize, 0), index.diagnostics.len);
    try std.testing.expectEqualStrings("./dims.slopifc", index.imports[0].path);
    try std.testing.expectEqual(@as(usize, 3), index.refs.len);
    try std.testing.expectEqual(@as(usize, 0), index.refs[0].target.?);
    try std.testing.expectEqualStrings("d", index.refs[1].alias.?);
    try std.testing.expectEqualStrings("datum", index.refs[1].name);
    try std.testing.expectEqual(@as(usize, 1), index.refs[2].target.?);
    for (index.refs) |r| try std.testing.expectEqualStrings(src[r.start..r.end], r.name);
}

test "member axis lint is limited to known directional sections without x" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const src =
        \\import "std:layout" as l
        \\import "std:profiles" as steel
        \\import "./parts.slopifc" as parts
        \\a = (0m,0m,0m)
        \\b = (6m,0m,2.91m)
        \\one = l.member(a,b,steel.wide_flange(200mm,500mm,10mm,16mm),"Steel")
        \\two = a |> l.member(b,rectangle(1m,2m),"Pine")
        \\three = l.member(a,b,material:"Pine",section:rectangle(1m,2m))
        \\round = l.member(a,b,circle(200mm),"Steel")
        \\axis = l.member(a,b,rectangle(1m,2m),"Pine",x: :y)
        \\stable = l.upright(a,b,rectangle(1m,2m),"Pine")
        \\local = parts.member(a,b,rectangle(1m,2m),"Pine")
        \\shadow = l -> l.member(a,b,rectangle(1m,2m),"Pine")
        \\unfinished = l.member(a,b,rectangle(1m,2m),
    ;
    const index = try analyze(arena.allocator(), src);
    try std.testing.expectEqual(3, index.diagnostics.len);
    for (index.diagnostics) |d| {
        try std.testing.expectEqualStrings("W_MEMBER_AXIS", d.code);
        try std.testing.expectEqualStrings("l.member", src[d.start..d.end]);
    }
}

test "the limits of a number are not a name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const index = try analyze(arena.allocator(), "storeys = 20 in 4 .. 40\nstoreys");
    try std.testing.expectEqual(@as(usize, 0), index.diagnostics.len);
    try std.testing.expectEqual(@as(usize, 1), index.refs.len);
}

test "sibling closures, nested do, lexical capture, public declarations and lint" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const src =
        \\import "std:fittings" as unused
        \\_spare = 10mm
        \\step = 5mm
        \\f = (x, y) -> do
        \\  orphan = x
        \\  h = x + step
        \\  map(y, x -> h + x)
        \\end
        \\g = x -> x
        \\g(x)
    ;
    const index = try analyze(arena.allocator(), src);
    try std.testing.expectEqual(@as(usize, 4), index.diagnostics.len);
    try std.testing.expectEqualStrings("E_NAME", index.diagnostics[0].code);
    try std.testing.expectEqual(src.len - 2, index.diagnostics[0].start);
    for (index.diagnostics[1..]) |d| try std.testing.expectEqualStrings("W_UNUSED", d.code);
    try std.testing.expect(index.symbols[3].public);
    try std.testing.expectEqualStrings("f = (x, y) ->", index.symbols[3].detail);
    var i: usize = 0;
    for (index.refs) |r| {
        if (eq(r.name, "x")) {
            try std.testing.expectEqual(([_]?usize{ 4, 4, 8, 10, null })[i], r.target);
            i += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 5), i);
}

test "incomplete input recovers declarations after unfinished call or string" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const index = try analyze(arena.allocator(), "a = level(\r\nb = \"unfinished\r\nc = b\r\nd = x -> x.");
    try std.testing.expectEqual(@as(usize, 5), index.symbols.len);
    try std.testing.expectEqualStrings("c", index.symbols[2].name);
    try std.testing.expectEqual(@as(usize, 1), index.refs[1].target.?);
    try std.testing.expectEqual(@as(usize, 4), index.refs[2].target.?);
}

test "no forward references or recursion" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const index = try analyze(arena.allocator(), "f = v -> f(v) + n\nn = 2\nn = 3");
    try std.testing.expectEqual(@as(usize, 3), index.diagnostics.len);
    for (index.diagnostics) |d| try std.testing.expectEqualStrings("E_NAME", d.code);
}
test "Alder and component libraries resolve without lexical errors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const samples = [_]Text{
        "examples/alder/house.slopifc",
        "examples/alder/lib/datums.slopifc",
        "examples/alder/lib/fitout.slopifc",
        "examples/alder/lib/floors.slopifc",
        "examples/alder/lib/garage.slopifc",
        "examples/alder/lib/roof.slopifc",
        "examples/alder/lib/site.slopifc",
        "examples/alder/lib/spaces.slopifc",
        "examples/alder/lib/walls.slopifc",
        "examples/components/bend.slopifc",
        "examples/components/bolts.slopifc",
        "examples/components/brace.slopifc",
        "examples/components/materials.slopifc",
        "examples/components/studio.slopifc",
        "examples/components/survey.slopifc",
        "examples/components/windows.slopifc",
        "examples/roofs.slopifc",
        "examples/stairs.slopifc",
        "examples/pipes.slopifc",
        "examples/outline.slopifc",
        "examples/fill.slopifc",
        "examples/street.slopifc",
        "examples/farmhouse.slopifc",
        "examples/honeycomb.slopifc",
        "examples/showroom.slopifc",
        "lib/std/fill.slopifc",
        "lib/std/runs.slopifc",
        "lib/std/roofs.slopifc",
        "lib/std/stairs.slopifc",
        "lib/std/materials.slopifc",
        "lib/std/fittings.slopifc",
        "lib/std/profiles.slopifc",
        "lib/std/windows.slopifc",
        "lib/std/layout.slopifc",
    };
    for (samples) |name| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, name, a, .limited(1 << 20));
        const index = try analyze(a, bytes);
        for (index.diagnostics) |d| std.debug.print("{s} at {d}: {s}\n", .{ name, d.start, d.message });
        try std.testing.expectEqual(0, index.diagnostics.len);
    }
}

test "defaults use the defining scope and earlier parameters in the tolerant index" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const index = try analyze(arena.allocator(), "base = 1m\nf = (x, y: max(x, base), z: y) -> z\nf(2m)");
    try std.testing.expectEqual(0, index.diagnostics.len);
    try std.testing.expectEqual(5, index.symbols.len);
    try std.testing.expectEqualStrings("function", index.symbols[1].kind);
    try std.testing.expect(index.symbols[2].used and index.symbols[3].used);
    const bad = try analyze(arena.allocator(), "f = (x: y, y: 1) -> x");
    try std.testing.expectEqualStrings("E_NAME", bad.diagnostics[0].code);
}
