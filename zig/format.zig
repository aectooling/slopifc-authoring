//! Whitespace-only formatter. Delimiters and spellings come from the source,
//! since a syntax tree alone loses e.g. redundant parentheses and escapes.
const std = @import("std");
const parser = @import("parser.zig");
const Text = []const u8;
const Allocator = std.mem.Allocator;

fn eq(lhs: Text, rhs: Text) bool {
    return std.mem.eql(u8, lhs, rhs);
}

fn sameTree(lhs: *const parser.Node, rhs: *const parser.Node) bool {
    if (lhs.kind != rhs.kind or lhs.named != rhs.named or
        !eq(lhs.value, rhs.value) or !eq(lhs.alias, rhs.alias) or
        lhs.children.len != rhs.children.len or lhs.params.len != rhs.params.len) return false;
    for (lhs.params, rhs.params) |x, y| if (!eq(x, y)) return false;
    for (lhs.children, rhs.children) |x, y| if (!sameTree(x, y)) return false;
    return true;
}

// The parser already checked the input. Split only at token boundaries, leaving
// comment bodies, JSON strings, numeric precision and unit suffixes opaque.
const Kind = enum {
    name,
    literal,
    open,
    close,
    comma,
    dot,
    key_colon,
    symbol_colon,
    op,
    negative,
    begin_block,
    end_block,
    comment,
};

const Piece = struct {
    kind: Kind,
    bytes: Text,

    fn endsExpression(t: Piece) bool {
        return switch (t.kind) {
            .name, .literal, .close, .end_block => true,
            else => false,
        };
    }
    fn continues(t: Piece) bool {
        return switch (t.kind) {
            .op, .negative, .key_colon => true,
            else => false,
        };
    }
};

fn word(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn nextPiece(src: Text, previous: ?Piece) Piece {
    const c = src[0];
    var n: usize = 1;
    const kind: Kind = switch (c) {
        '#' => return .{ .kind = .comment, .bytes = src },
        '"' => blk: {
            while (n < src.len) {
                const ch = src[n];
                n += 1;
                if (ch == '"') break;
                if (ch == '\\') n += 1;
            }
            break :blk .literal;
        },
        'a'...'z', 'A'...'Z', '_' => blk: {
            while (n < src.len and word(src[n])) n += 1;
            const s = src[0..n];
            if (eq(s, "do")) break :blk .begin_block;
            if (eq(s, "end")) break :blk .end_block;
            if (eq(s, "and") or eq(s, "or") or eq(s, "not")) break :blk .op;
            // The limits of a number, as in x = 0m in -1m .. 1m.
            if (eq(s, "in") and previous != null and previous.?.kind == .literal) break :blk .op;
            break :blk .name;
        },
        '0'...'9' => blk: {
            n = @import("units.zig").suffixStart(src, 0);
            n = @import("units.zig").suffixEnd(src, n);
            break :blk .literal;
        },
        '(', '[', '{' => .open,
        ')', ']', '}' => .close,
        ',' => .comma,
        ':' => if (previous != null and previous.?.endsExpression()) .key_colon else .symbol_colon,
        else => blk: {
            if (src.len >= 2) {
                for ([_]Text{ "->", "|>", "..", "<>", "==", "!=", "<=", ">=" }) |pair| {
                    if (eq(src[0..2], pair)) {
                        n = 2;
                        break :blk .op;
                    }
                }
            }
            if (c == '.') break :blk .dot;
            if (c == '-' and (previous == null or !previous.?.endsExpression())) break :blk .negative;
            break :blk .op;
        },
    };
    return .{ .kind = kind, .bytes = src[0..n] };
}

fn gap(left: Piece, right: Piece) usize {
    if (right.kind == .comment) return 2;
    switch (right.kind) {
        .dot, .comma, .close, .key_colon => return 0,
        .open => if ((eq(right.bytes, "(") and left.kind == .name) or (eq(right.bytes, "[") and left.endsExpression())) return 0,
        else => {},
    }
    return switch (left.kind) {
        .open, .dot, .negative, .symbol_colon => 0,
        else => 1,
    };
}

const Frame = struct {
    indent: usize,
    block: bool,
};

const Layout = struct {
    out: std.ArrayList(u8) = .empty,
    frames: std.ArrayList(Frame) = .empty,
    previous: ?Piece = null,
    a: Allocator,

    fn line(self: *Layout, src: Text) !void {
        var rest = src;
        var left: ?Piece = null;
        const frame = self.frames.getLastOrNull();
        // A do block re-enables significant newlines even inside a call.
        const grouped = frame != null and !frame.?.block;
        var indent: usize = if (frame) |f| f.indent + 2 else 0;
        while (true) {
            rest = std.mem.trimStart(u8, rest, " \t");
            if (rest.len == 0) break;
            const piece = nextPiece(rest, left orelse if (grouped) self.previous else null);
            rest = rest[piece.bytes.len..];
            const closing = piece.kind == .close or piece.kind == .end_block;
            if (closing) {
                const opener = self.frames.pop() orelse return error.Syntax;
                if (left == null) indent = opener.indent;
            }
            if (left) |prior| {
                try self.out.appendNTimes(self.a, ' ', gap(prior, piece));
            } else {
                if (!closing and (eq(piece.bytes, "|>") or (self.previous != null and self.previous.?.continues()))) indent += 2;
                try self.out.appendNTimes(self.a, ' ', indent);
            }
            if (piece.kind == .open or piece.kind == .begin_block) {
                try self.frames.append(self.a, .{ .indent = indent, .block = piece.kind == .begin_block });
            }
            try self.out.appendSlice(self.a, piece.bytes);
            if (piece.kind == .comment) break;
            left = piece;
            self.previous = piece;
        }
    }

    fn replay(self: *Layout, source: Text) !Text {
        var rest = source;
        while (std.mem.indexOfScalar(u8, rest, '\n')) |end| {
            const finish = if (end != 0 and rest[end - 1] == '\r') end - 1 else end;
            try self.line(rest[0..finish]);
            try self.out.appendSlice(self.a, rest[finish .. end + 1]);
            rest = rest[end + 1 ..];
        }
        try self.line(rest);
        return self.out.items;
    }
};

/// Parse an entry or library, format and strictly reparse using the same mode.
/// The caller owns the returned bytes, even for already formatted documents.
pub fn format(a: Allocator, source: Text) !Text {
    var tmp = std.heap.ArenaAllocator.init(a);
    defer tmp.deinit();
    const scratch = tmp.allocator();
    var diag: parser.Diagnostic = .{};
    var library = false;
    const tree = parser.parse(scratch, source, false, &diag) catch |err| switch (err) {
        error.Syntax => blk: {
            library = true;
            break :blk try parser.parse(scratch, source, true, &diag);
        },
        else => return err,
    };
    var layout = Layout{ .a = scratch };
    const result = try layout.replay(source);
    const after = try parser.parse(scratch, result, library, &diag);
    if (!sameTree(tree, after)) return error.SyntaxChanged;
    return a.dupe(u8, result);
}

fn example(before: Text, expected: Text) !void {
    const a = std.testing.allocator;
    const result = try format(a, before);
    defer a.free(result);
    try std.testing.expectEqualStrings(expected, result);
    const second = try format(a, result);
    defer a.free(second);
    try std.testing.expectEqualStrings(result, second);
}

test "formatter preserves escapes, opaque comments, numeric tokens and line endings" {
    try example("x=7.85g/cm3/2\ny=50W/mK\nz=1m/x\n210GPa/1MPa", "x = 7.85g/cm3 / 2\ny = 50W/mK\nz = 1m / x\n210GPa / 1MPa");
    try example("  # π  \r\n\tw= 001.500m #  keep \" # \t\r\n" ++
        "f  = ( ( w+ 0.5m ) )  \n" ++
        "items={\"w\\\"#\": \"\\u0023\\n \\\\#\",z : (1mm ,2deg)} # door\r\n", "# π  \r\nw = 001.500m  #  keep \" # \t\r\n" ++
        "f = ((w + 0.5m))\n" ++
        "items = {\"w\\\"#\": \"\\u0023\\n \\\\#\", z: (1mm, 2deg)}  # door\r\n");
    try example("  #standalone #  \n  \t\n", "#standalone #  \n\n");
    try example("", "");
}

test "formatter preserves grouping, unary minus, symbols, chained fields and no final LF" {
    try example("import \"std:profiles\" as p\nx=((p . R80 . width*-2)+-1m)\ny = {first::a,before: - (x - - x)}\nif (not (x>=0m) and true,x,-x)", "import \"std:profiles\" as p\nx = ((p.R80.width * -2) + -1m)\ny = {first: :a, before: -(x - -x)}\nif(not (x >= 0m) and true, x, -x)");
    try example("xs=1..4\nys = [\n-1,-2,\n(4\n-3),\n]\n-1", "xs = 1 .. 4\nys = [\n  -1, -2,\n  (4\n    - 3),\n]\n-1");
}

test "formatter indents pipe continuations and restores nested do block regions" {
    try example("v=\n rect (8m ,6m)\n|>walls (200mm,from:g,to:f)\n # host\n|>host(south:{\na:door(1m)|>at(1m)\n})\nassemble(house:v)\n", "v =\n  rect(8m, 6m)\n  |> walls(200mm, from: g, to: f)\n# host\n  |> host(south: {\n    a: door(1m) |> at(1m)\n  })\nassemble(house: v)\n");
    try example("f=(a,b)->do\n t=map(a,x->do\nq=x+b\n q\n|>text()\nend)\n t\nend\n", "f = (a, b) -> do\n  t = map(a, x -> do\n    q = x + b\n    q\n      |> text()\n  end)\n  t\nend\n");
}

test "formatter spaces the limits of a number" {
    try example("x=-2m   in -3m..-1m# west\nin=1\nin-x", "x = -2m in -3m .. -1m  # west\nin = 1\nin - x");
}

test "formatter leaves malformed input unformatted" {
    for ([_]Text{ "w =", "x= (1mm, \n", "x=1ft", "x = \"unterminated", "x = 1m\ry = 2m", "broken = {a:1,a:2}" }) |bad| {
        try std.testing.expectError(error.Syntax, format(std.testing.allocator, bad));
    }
}

test "all shipped examples and libraries are idempotent and preserve syntax" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    for ([_]Text{ "examples", "lib/std" }) |root| {
        var dir = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
        defer dir.close(io);
        var walker = try dir.walk(a);
        defer walker.deinit();
        var count: usize = 0;
        while (try walker.next(io)) |item| {
            if (item.kind != .file or !std.mem.endsWith(u8, item.basename, ".slopifc")) continue;
            errdefer std.debug.print("while formatting {s}/{s}\n", .{ root, item.path });
            const src = try item.dir.readFileAlloc(io, item.basename, a, .limited(1 << 20));
            defer a.free(src);
            const first = try format(a, src);
            defer a.free(first);
            const second = try format(a, first);
            defer a.free(second);
            try std.testing.expectEqualStrings(first, second);
            count += 1;
        }
        try std.testing.expect(count > 0);
    }
}

test "formatter keeps range, callback and named split boundaries" {
    try example("1..20|>runs(i->mod(i,2)==0,every:4)", "1 .. 20 |> runs(i -> mod(i, 2) == 0, every: 4)");
    try example("repeat(2,i->sin(i*90deg))|>filter(x->x>0)", "repeat(2, i -> sin(i * 90deg)) |> filter(x -> x > 0)");
}

test "formatter preserves defaults with nested arguments and expressions" {
    try example("f=(w,h:max(w,2m),sill:900mm)->h+sill\nf(1m,sill:0mm)", "f = (w, h: max(w, 2m), sill: 900mm) -> h + sill\nf(1m, sill: 0mm)");
}
