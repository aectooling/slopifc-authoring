//! Native .slopifc syntax. Allocate one tree per module in the compilation arena.
//! Names, decoded strings, spans and all child lists have that arena's lifetime.
const std = @import("std");
const Text = []const u8;
const Allocator = std.mem.Allocator;
const Nodes = std.ArrayList(*const Node);
const max_depth = 96;
const max_source = 1 << 20;
const max_tokens = 100_000;

pub const Kind = enum {
    program,
    import,
    bind,
    block,
    lambda,
    binary,
    unary,
    number,
    string,
    boolean,
    symbol,
    conditional,
    index,
    member,
    name,
    tuple,
    list,
    map,
    call,
    arg,
};

pub const Node = struct {
    kind: Kind,
    value: Text = "",
    children: []const *const Node = &.{},
    params: []const Text = &.{},
    param_labels: []const Text = &.{},
    alias: Text = "",
    member_columns: [2]usize = .{ 0, 0 },
    named: bool = false,
    line: usize,
    column: usize,
    depth: usize = 0,

    // Lambda child zero is the body. Remaining children are the trailing
    // parameters' defaults, in declaration order.
    pub fn requiredParams(n: *const Node) usize {
        return n.params.len - (n.children.len - 1);
    }
};

pub const Diagnostic = struct {
    line: usize = 1,
    column: usize = 1,
    message: Text = "",

    fn fail(self: *Diagnostic, t: Token, message: Text) error{Syntax} {
        self.* = .{ .line = t.line, .column = t.column, .message = message };
        return error.Syntax;
    }
};

pub const Token = struct {
    start: usize = 0,
    end: usize = 0,
    tag: enum { id, number, string, word, eol, eof } = .word,
    value: Text = "",
    line: usize = 1,
    column: usize = 1,

    fn is(self: Token, s: Text) bool {
        return self.tag == .word and eq(self.value, s);
    }

    pub fn precedence(self: Token) u8 {
        if (self.tag != .word) return 0;
        if (self.is("or")) return 1;
        if (self.is("and")) return 2;
        if (oneOf(self.value, &.{ "==", "!=", "<", "<=", ">", ">=" })) return 4;
        if (self.is("|>")) return 5;
        if (self.is("..")) return 6;
        if (self.is("<>")) return 7;
        if (self.is("+") or self.is("-")) return 8;
        if (self.is("*") or self.is("/")) return 9;
        return 0;
    }

    fn continues(self: Token) bool {
        return self.precedence() != 0 or self.is("=") or self.is("->") or self.is("not");
    }
};

fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

fn oneOf(s: Text, choices: []const Text) bool {
    for (choices) |v| if (eq(s, v)) return true;
    return false;
}

fn ident(c: u8) bool {
    return c == '_' or std.ascii.isAlphabetic(c);
}

fn codepoints(bytes: Text) usize {
    var n: usize = 0;
    for (bytes) |b| n += @intFromBool((b & 0xc0) != 0x80);
    return n;
}

fn lex(a: Allocator, src: Text, diagnostic: *Diagnostic) ![]const Token {
    if (!std.unicode.utf8ValidateSlice(src)) return diagnostic.fail(.{}, "Invalid UTF-8");
    var tokens: std.ArrayList(Token) = .empty;
    var i: usize = 0;
    var line: usize = 1;
    var col: usize = 1;
    var pending: ?Token = null;
    // Inside (...) or [...] a newline is normally whitespace. A do block
    // temporarily restores line-sensitive forms, even inside a function call.
    var regions: std.ArrayList(usize) = .empty;
    var nesting: usize = 0;
    while (i < src.len) {
        const start = i;
        const c = src[i];
        var t: Token = .{ .start = start, .line = line, .column = col };
        i += 1;
        switch (c) {
            ' ', '\t' => {
                col += 1;
                continue;
            },
            '#' => {
                while (i < src.len and src[i] != '\n' and src[i] != '\r') : (i += 1) {
                    if (src[i] == 0) return diagnostic.fail(.{ .line = line, .column = col + codepoints(src[start..i]) }, "Invalid source character");
                }
                col += codepoints(src[start..i]);
                continue;
            },
            '\r', '\n' => {
                if (c == '\r') {
                    if (i >= src.len or src[i] != '\n') return diagnostic.fail(t, "Bare carriage return");
                    i += 1;
                }
                if (nesting == 0 and pending == null and tokens.items.len > 0 and !tokens.items[tokens.items.len - 1].continues()) {
                    pending = .{ .tag = .eol, .line = line, .column = col };
                }
                line += 1;
                col = 1;
                continue;
            },
            'a'...'z', 'A'...'Z', '_' => {
                while (i < src.len and (ident(src[i]) or std.ascii.isDigit(src[i]))) i += 1;
                t.value = src[start..i];
                // A wall's .end is a member name even inside a do block.
                const member_end = eq(t.value, "end") and tokens.items.len > 0 and tokens.items[tokens.items.len - 1].is(".");
                if (member_end or !oneOf(t.value, &.{ "import", "as", "true", "false", "if", "do", "end", "and", "or", "not" })) t.tag = .id;
            },
            '0'...'9' => {
                const unit = @import("units.zig").suffixStart(src, start);
                i = @import("units.zig").suffixEnd(src, unit);
                if (unit != i and @import("units.zig").lookup(src[unit..i]) == null) return diagnostic.fail(t, try std.fmt.allocPrint(a, "Unknown unit '{s}'. Use a supported suffix such as mm, m or deg.", .{src[unit..i]}));
                t.tag = .number;
                t.value = src[start..i];
            },
            '"' => {
                while (i < src.len and src[i] != '"') : (i += 1) {
                    if (src[i] == '\\' and i + 1 < src.len) i += 1;
                }
                if (i >= src.len) return diagnostic.fail(t, "Unterminated string");
                i += 1;
                t.tag = .string;
                t.value = std.json.parseFromSliceLeaky(Text, a, src[start..i], .{}) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return diagnostic.fail(t, "Invalid JSON string literal"),
                };
            },
            else => {
                if (i < src.len and oneOf(src[start .. i + 1], &.{ "->", "|>", "..", "<>", "==", "!=", "<=", ">=" })) {
                    i += 1;
                } else if (std.mem.indexOfScalar(u8, "+*/=.,:(){}[]<>-", c) == null) return diagnostic.fail(t, "Unexpected character");
                t.value = src[start..i];
            },
        }
        t.end = i;
        if (pending) |eol| {
            if (!t.is("|>")) {
                // A minus can also begin an expression.
                if (t.precedence() != 0 and !t.is("-")) return diagnostic.fail(t, try std.fmt.allocPrint(a, "A line cannot start with '{s}'. End the previous line with it.", .{t.value}));
                try tokens.append(a, eol);
            }
            pending = null;
        }
        if (t.is("do")) {
            try regions.append(a, nesting);
            nesting = 0;
        } else if (t.is("end")) {
            const rest = std.mem.trimStart(u8, src[i..], " \t");
            if (nesting != 0 or (rest.len != 0 and (rest[0] == ':' or rest[0] == '=')))
                return diagnostic.fail(t, "'end' is reserved for closing a do block. Choose another name.");
            nesting = regions.pop() orelse return diagnostic.fail(t, "Unexpected 'end', reserved for closing a do block");
        } else if (t.is("(") or t.is("[") or t.is("{")) {
            nesting += 1;
        } else if (t.is(")") or t.is("]") or t.is("}")) {
            if (nesting == 0) return diagnostic.fail(t, "Unexpected closing delimiter");
            nesting -= 1;
        }
        if (tokens.items.len >= max_tokens) return diagnostic.fail(t, "Too many tokens");
        try tokens.append(a, t);
        col += codepoints(src[start..i]);
    }
    if (tokens.items.len != 0) try tokens.append(a, pending orelse .{ .tag = .eol, .line = line, .column = col });
    try tokens.append(a, .{ .tag = .eof, .line = line, .column = col, .start = src.len, .end = src.len });
    return tokens.items;
}

/// A default can run over several lines. A signature is one.
fn oneLine(a: Allocator, source: Text, tokens: []const Token) !Text {
    var out: std.ArrayList(u8) = .empty;
    var end = tokens[0].start;
    for (tokens) |t| {
        if (t.tag == .eol) continue;
        if (t.start > end and std.mem.findScalar(u8, source[end..t.start], '\n') != null) {
            if (std.mem.findScalar(u8, "([{", source[end - 1]) == null and std.mem.findScalar(u8, ")]}", source[t.start]) == null) try out.append(a, ' ');
            end = t.start;
        }
        try out.appendSlice(a, source[end..t.end]);
        end = t.end;
    }
    return out.items;
}

const ParseError = error{ Syntax, OutOfMemory };
const Parser = struct {
    a: Allocator,
    tokens: []const Token,
    source: Text,
    diagnostic: *Diagnostic,
    pos: usize = 0,
    depth: usize = 0,

    fn current(p: *Parser) Token {
        return p.tokens[p.pos];
    }

    fn accept(p: *Parser, word: Text) bool {
        if (!p.current().is(word)) return false;
        p.pos += 1;
        return true;
    }

    fn expect(p: *Parser, comptime word: Text) ParseError!void {
        if (!p.accept(word)) return p.diagnostic.fail(p.current(), "Expected '" ++ word ++ "'");
    }

    fn id(p: *Parser) ParseError!Text {
        const t = p.current();
        if (t.tag != .id) return p.diagnostic.fail(t, "Expected an identifier");
        p.pos += 1;
        return t.value;
    }

    fn node(p: *Parser, t: Token, kind: Kind, value: Text, children: []const *const Node) ParseError!*Node {
        var depth: usize = 0;
        for (children) |child| depth = @max(depth, child.depth + 1);
        if (depth > max_depth) return p.diagnostic.fail(t, "Expression is nested too deeply");
        const n = try p.a.create(Node);
        n.* = .{ .kind = kind, .value = value, .line = t.line, .column = t.column, .children = try p.a.dupe(*const Node, children), .depth = depth };
        return n;
    }

    fn endLine(p: *Parser) ParseError!void {
        if (p.current().tag != .eol) return p.diagnostic.fail(p.current(), "Expected a line break");
        p.pos += 1;
    }

    fn program(p: *Parser, library: bool) ParseError!*const Node {
        const start = p.current();
        var forms: Nodes = .empty;
        while (p.current().is("import")) {
            const t = p.current();
            p.pos += 1;
            const path = p.current();
            if (path.tag != .string) return p.diagnostic.fail(path, "Expected a quoted import path");
            p.pos += 1;
            try p.expect("as");
            const n = try p.node(t, .import, path.value, &.{});
            n.alias = try p.id();
            try p.endLine();
            try forms.append(p.a, n);
        }
        try p.readForms(&forms, library);
        if (p.current().tag != .eof) return p.diagnostic.fail(p.current(), if (library) "Expected a library binding" else "Unexpected input after final expression");
        return p.node(start, .program, "", forms.items);
    }

    fn readForms(p: *Parser, forms: *Nodes, library: bool) ParseError!void {
        while (p.current().tag == .id and p.tokens[p.pos + 1].is("=")) {
            const t = p.current();
            p.pos += 2;
            const first = p.pos;
            const value = try p.expression(1);
            if (p.current().tag == .id and eq(p.current().value, "in")) try p.limits(t.value, first, value);
            try forms.append(p.a, try p.node(t, .bind, t.value, &.{value}));
            try p.endLine();
        }
        if (!library) {
            try forms.append(p.a, try p.expression(1));
            if (p.current().tag == .eol) p.pos += 1;
        }
    }

    // `storeys = 20 in 4 .. 40`. The limits are checked here and then done with,
    // so the binding is the plain number. `in` stays free as a name elsewhere.
    fn limits(p: *Parser, name_text: Text, first: usize, value: *const Node) ParseError!void {
        const word = p.current();
        if (p.depth != 0) return p.diagnostic.fail(word, "Limits belong to a number at the top level of a file, not inside a do block");
        const negative = value.kind == .unary and eq(value.value, "-") and value.children[0].kind == .number;
        const start = p.tokens[first];
        if ((value.kind != .number and !negative) or start.is("(")) return p.diagnostic.fail(word, "Only a plain number can have limits, as in storeys = 20 in 4 .. 40");
        p.pos = first;
        const n = try p.limit();
        p.pos += 1; // in
        const low = try p.limit();
        try p.expect("..");
        const high = try p.limit();
        for ([_]Limit{ low, high }) |end| {
            if (!eq(end.unit, n.unit)) return p.diagnostic.fail(end.at, if (n.unit.len == 0)
                try std.fmt.allocPrint(p.a, "{s} has no unit, so its limits have none either", .{name_text})
            else
                try std.fmt.allocPrint(p.a, "Write the limits of {s} in {s}, like the number itself", .{ name_text, n.unit }));
        }
        if (low.value >= high.value) return p.diagnostic.fail(low.at, "The lower limit comes first, and the two must differ");
        if (n.value < low.value or n.value > high.value) return p.diagnostic.fail(start, try std.fmt.allocPrint(p.a, "{s} is {s}, outside its limits {s} .. {s}", .{ name_text, n.text, low.text, high.text }));
    }

    const Limit = struct { at: Token, text: Text, value: f64, unit: Text };

    fn limit(p: *Parser) ParseError!Limit {
        const at = p.current();
        const negative = p.accept("-");
        const t = p.current();
        if (t.tag != .number) return p.diagnostic.fail(t, "Expected a plain number as a limit, as in 4 .. 40");
        p.pos += 1;
        const split = @import("units.zig").suffixStart(t.value, 0);
        const value = std.fmt.parseFloat(f64, t.value[0..split]) catch unreachable;
        return .{
            .at = at,
            .text = p.source[at.start .. t.start + t.value.len],
            .value = if (negative) -value else value,
            .unit = t.value[split..],
        };
    }

    // A colon after a parameter cannot occur in an ordinary tuple.
    fn startsFunction(p: *Parser) bool {
        var i = p.pos;
        if (p.current().tag == .id) return p.tokens[i + 1].is("->");
        if (!p.current().is("(")) return false;
        i += 1;
        while (p.tokens[i].tag == .id) {
            i += 1;
            if (p.tokens[i].is(":")) return true;
            if (p.tokens[i].is(")")) return p.tokens[i + 1].is("->");
            if (!p.tokens[i].is(",")) break;
            i += 1;
        }
        return false;
    }

    fn function(p: *Parser) ParseError!*const Node {
        const t = p.current();
        var params: std.ArrayList(Text) = .empty;
        var labels: std.ArrayList(Text) = .empty;
        var children: Nodes = .empty;
        _ = try children.addOne(p.a); // body
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        const parens = p.accept("(");
        while (true) {
            const first = p.pos;
            const here = p.current();
            const param = try p.id();
            if ((try seen.getOrPut(p.a, param)).found_existing) return p.diagnostic.fail(here, "Duplicate parameter");
            if (parens and p.accept(":")) {
                try children.append(p.a, try p.expression(1));
                if (p.current().tag == .eof or p.current().tag == .eol) return p.diagnostic.fail(p.current(), "Expected ')' after parameters");
                if (labels.items.len == 0) try labels.appendSlice(p.a, params.items);
                try labels.append(p.a, try oneLine(p.a, p.source, p.tokens[first..p.pos]));
            } else if (children.items.len > 1) return p.diagnostic.fail(here, "Required parameters must precede parameters with defaults");
            try params.append(p.a, param);
            if (!parens or !p.accept(",")) break;
        }
        if (parens) try p.expect(")");
        try p.expect("->");
        const start = p.current();
        const body = if (p.accept("do")) blk: {
            try p.endLine();
            var forms: Nodes = .empty;
            try p.readForms(&forms, false);
            try p.expect("end");
            break :blk try p.node(start, .block, "", forms.items);
        } else try p.expression(1);
        children.items[0] = body;
        const n = try p.node(t, .lambda, "", children.items);
        n.params = params.items;
        n.param_labels = if (labels.items.len == 0) params.items else labels.items;
        return n;
    }

    fn expression(p: *Parser, minimum: u8) ParseError!*const Node {
        if (p.depth >= max_depth) return p.diagnostic.fail(p.current(), "Expression is nested too deeply");
        p.depth += 1;
        defer p.depth -= 1;
        if (minimum == 1 and p.startsFunction()) return p.function();
        var left = try p.prefix(minimum);
        while (true) {
            const t = p.current();
            if (p.accept("[")) {
                const index = try p.expression(1);
                try p.expect("]");
                left = try p.node(t, .index, "", &.{ left, index });
            } else if (p.accept(".")) {
                const field = p.current();
                left = try p.node(field, .member, try p.id(), &.{left});
            } else break;
        }
        if (p.current().is("(")) return p.diagnostic.fail(p.current(), "Only a name can be called. Give this function a name first, as in f = fs[0], then f(1).");
        var previous: u8 = 10;
        while (p.current().precedence() >= minimum) {
            const t = p.current();
            const rank = t.precedence();
            if (rank > previous) return p.diagnostic.fail(t, "Parenthesize the pipeline first");
            if (rank == previous and (rank == 4 or rank == 6)) return p.diagnostic.fail(t, "Comparisons and ranges cannot be chained");
            p.pos += 1;
            if (t.is("|>")) {
                var stages: Nodes = .empty;
                try stages.append(p.a, left);
                while (true) {
                    try stages.append(p.a, try p.name(true));
                    if (!p.accept("|>")) break;
                }
                left = try p.node(t, .binary, t.value, stages.items);
            } else {
                left = try p.node(t, .binary, t.value, &.{ left, try p.expression(rank + 1) });
            }
            previous = rank;
        }
        return left;
    }

    fn prefix(p: *Parser, minimum: u8) ParseError!*const Node {
        const t = p.current();
        switch (t.tag) {
            .number, .string => {
                p.pos += 1;
                return p.node(t, if (t.tag == .number) .number else .string, t.value, &.{});
            },
            .id => return p.name(false),
            else => {},
        }
        if (p.accept("-") or (minimum <= 3 and p.accept("not"))) {
            return p.node(t, .unary, t.value, &.{try p.expression(if (t.is("-")) 10 else 3)});
        }
        if (p.accept("true") or p.accept("false")) return p.node(t, .boolean, t.value, &.{});
        if (p.accept(":")) return p.node(t, .symbol, try p.id(), &.{});
        if (p.accept("if")) {
            try p.expect("(");
            const condition = try p.expression(1);
            try p.expect(",");
            const yes = try p.expression(1);
            try p.expect(",");
            const no = try p.expression(1);
            try p.expect(")");
            return p.node(t, .conditional, "", &.{ condition, yes, no });
        }
        if (p.accept("(")) {
            const first = try p.expression(1);
            if (p.accept(")")) return first;
            var items: Nodes = .empty;
            try items.append(p.a, first);
            while (p.accept(",")) try items.append(p.a, try p.expression(1));
            try p.expect(")");
            return p.node(t, .tuple, "", items.items);
        }
        if (p.accept("[")) {
            var items: Nodes = .empty;
            while (!p.current().is("]")) {
                try items.append(p.a, try p.expression(1));
                if (!p.accept(",")) break;
            }
            try p.expect("]");
            return p.node(t, .list, "", items.items);
        }
        if (p.accept("{")) return p.node(t, .map, "", try p.arguments(null));
        if (t.is("do")) return p.diagnostic.fail(t, "'do' belongs to a function, as in x -> do. A value is written without it.");
        return p.diagnostic.fail(t, "Expected an expression");
    }

    fn name(p: *Parser, require_call: bool) ParseError!*const Node {
        const t = p.current();
        var callee = try p.id();
        var columns: [2]usize = .{ 0, 0 };
        for (&columns) |*column| {
            if (!p.accept(".")) break;
            column.* = p.current().column;
            callee = try std.mem.concat(p.a, u8, &.{ callee, ".", try p.id() });
        }
        const result = if (!require_call and !p.current().is("(")) try p.node(t, .name, callee, &.{}) else blk: {
            try p.expect("(");
            break :blk try p.node(t, .call, callee, try p.arguments(callee));
        };
        result.member_columns = columns;
        return result;
    }

    fn arguments(p: *Parser, callee: ?Text) ParseError![]const *const Node {
        var labels: std.StringHashMapUnmanaged(void) = .empty;
        var args: Nodes = .empty;
        const quoted = callee == null or oneOf(callee.?, &.{ "assemble", "host" });
        while (!p.current().is(if (callee == null) "}" else ")")) {
            const t = p.current();
            const named = (t.tag == .id or t.tag == .string) and p.tokens[p.pos + 1].is(":");
            if (named) {
                if (t.tag == .string and !quoted) return p.diagnostic.fail(t, "Quoted argument name is not allowed here");
                if ((try labels.getOrPut(p.a, t.value)).found_existing) return p.diagnostic.fail(t, "Duplicate label");
                p.pos += 2;
            } else if (callee == null) {
                return p.diagnostic.fail(t, "Expected a map key and ':'");
            } else if (labels.count() != 0) {
                return p.diagnostic.fail(t, "Positional argument after a named argument");
            }
            const arg = try p.node(t, .arg, if (named) t.value else "", &.{try p.expression(1)});
            arg.named = named;
            try args.append(p.a, arg);
            if (!p.accept(",")) break;
        }
        if (callee == null) try p.expect("}") else try p.expect(")");
        return args.items;
    }
};

pub fn parse(a: Allocator, source: Text, library: bool, diagnostic: *Diagnostic) !*const Node {
    return (try parseWithTokens(a, source, library, diagnostic)).tree;
}

pub fn parseWithTokens(a: Allocator, source: Text, library: bool, diagnostic: *Diagnostic) !struct { tree: *const Node, tokens: []const Token } {
    diagnostic.* = .{};
    if (source.len > max_source) return diagnostic.fail(.{}, "Source file is too large");
    const bytes = try a.dupe(u8, source);
    const tokens = try lex(a, bytes, diagnostic);
    var p: Parser = .{ .a = a, .source = bytes, .tokens = tokens, .diagnostic = diagnostic };
    return .{ .tree = try p.program(library), .tokens = tokens };
}

test "imports, typed records, field access, nested map and pipeline continuation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const tree = try parse(arena.allocator(),
        \\import "std:windows" as rows
        \\Width = record(width: :length)
        \\spec = Width(width: rows.W18.width)
        \\members = {"a-1": spec, b: Width(width: 2m)}
        \\members
        \\  |> map(item -> item.width)
    , false, &diag);
    try std.testing.expectEqual(Kind.program, tree.kind);
    try std.testing.expectEqualStrings("rows", tree.children[0].alias);
    try std.testing.expectEqualStrings("rows.W18.width", tree.children[2].children[0].children[0].children[0].value);
    try std.testing.expectEqualStrings("a-1", tree.children[3].children[0].children[0].value);
    const pipe = tree.children[4];
    try std.testing.expectEqualStrings("|>", pipe.value);
    try std.testing.expectEqual(@as(usize, 6), pipe.line);
    try std.testing.expectEqualStrings("item", pipe.children[1].children[0].children[0].params[0]);
}

test "library bodies, CRLF, JSON escapes, operators and do blocks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const lib = try parse(arena.allocator(), "t = \"\\uD83D\\uDEAA\"\r\n", true, &diag);
    try std.testing.expectEqualStrings("🚪", lib.children[0].children[0].value);
    const tree = try parse(arena.allocator(),
        \\map(xs, (w, h) -> do
        \\    dims = (w, h)
        \\    if(not w < 1m, dims, (2m, 2m))
        \\end)
    , false, &diag);
    const function_node = tree.children[0].children[1].children[0];
    try std.testing.expectEqualStrings("h", function_node.params[1]);
    const condition = function_node.children[0].children[1].children[0];
    try std.testing.expectEqualStrings("not", condition.value);
    try std.testing.expectEqualStrings("<", condition.children[0].value);
}

test "a number at the top level can have limits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const a = arena.allocator();
    const tree = try parse(a, "storeys = 20 in 4 .. 40 # floors\nwest = -2m in -3.5m .. -1m\nin = 4\nin + storeys", false, &diag);
    try std.testing.expectEqualStrings("20", tree.children[0].children[0].value);
    try std.testing.expectEqual(1, tree.children[1].children.len);
    try std.testing.expectEqualStrings("in", tree.children[2].value);
    for ([_][2]Text{
        .{ "x = 50 in 4 .. 40", "x is 50, outside its limits 4 .. 40" },
        .{ "x = -5m in -4m .. 4m", "x is -5m, outside its limits -4m .. 4m" },
        .{ "x = 5m in 4 .. 40", "Write the limits of x in m, like the number itself" },
        .{ "x = 5 in 4m .. 40m", "x has no unit, so its limits have none either" },
        .{ "x = 5 in 40 .. 4", "The lower limit comes first, and the two must differ" },
        .{ "x = 5 in 4", "Expected '..'" },
        .{ "x = 5 in 4 .. y", "Expected a plain number as a limit, as in 4 .. 40" },
        .{ "x = 2 + 3 in 4 .. 40", "Only a plain number can have limits, as in storeys = 20 in 4 .. 40" },
        .{ "x = true in 4 .. 40", "Only a plain number can have limits, as in storeys = 20 in 4 .. 40" },
        .{ "f = a -> do\n  x = 5 in 4 .. 40\n  x\nend", "Limits belong to a number at the top level of a file, not inside a do block" },
    }) |case| {
        try std.testing.expectError(error.Syntax, parse(a, case[0], true, &diag));
        try std.testing.expectEqualStrings(case[1], diag.message);
    }
}

test "diagnostics and parser limits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    var nested: [201]u8 = undefined;
    @memset(nested[0..100], '(');
    nested[100] = 'x';
    @memset(nested[101..], ')');
    var chain: [201]u8 = undefined;
    for (&chain, 0..) |*c, i| c.* = if (i % 2 == 0) '1' else '+';
    for ([_]Text{
        "1e3",    "2ft",           "x\rx",    "{}",           "f(x:1,2)",            "1 |> f",      "1 |> f() + 2",
        "a.b.c.", "x < y < z",     "1..2..3", "(a,a) -> a",   "f(,)",                "(1,)",        "()",
        "x = 1",  "x -> do x end", "[:do]",   "f(\"key\":1)", "{a:1,\"\\u0061\":2}", "\"\\udfff\"", &nested,
        &chain,
    }, 0..) |src, idx| {
        try std.testing.expectError(error.Syntax, parse(arena.allocator(), src, idx == 3, &diag));
        try std.testing.expect(diag.message.len > 0);
    }
    try std.testing.expectError(error.Syntax, parse(arena.allocator(), "\"🚪\" @", false, &diag));
    try std.testing.expectEqual(@as(usize, 5), diag.column);
}

test "lambda defaults are trailing expressions with complete signature labels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const a = arena.allocator();
    const node = (try parse(a, "(x, y: max(x, 2), pair: (x, y)) -> pair", false, &diag)).children[0];
    try std.testing.expectEqual(1, node.requiredParams());
    try std.testing.expectEqualStrings("y: max(x, 2)", node.param_labels[1]);
    const lines = (try parse(a, "(x, y: f(\n  x,\n  2\n)) -> y", false, &diag)).children[0];
    try std.testing.expectEqualStrings("y: f(x, 2)", lines.param_labels[1]);
    const commented = (try parse(a, "(x, y: f(\"#\", # note\n  x)) -> y", false, &diag)).children[0];
    try std.testing.expectEqualStrings("y: f(\"#\", x)", commented.param_labels[1]);
    try std.testing.expectEqual(Kind.tuple, node.children[2].kind);
    for ([_]Text{ "(x: 1, y) -> y", "(x, x: 1) -> x", "(x:) -> x", "(x: 1, y: ) -> x", "(x: 1", "(x: 1)" }) |src|
        try std.testing.expectError(error.Syntax, parse(a, src, false, &diag));
}
