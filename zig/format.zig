//! Formatter. It only changes the space between the tokens, since a syntax tree
//! alone loses e.g. redundant parentheses and escapes. Where lines break depends
//! on their width and not on how the author broke them, see docs/editor-tooling.md.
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
const Kind = enum { name, literal, open, close, comma, dot, key_colon, symbol_colon, op, negative, begin_block, end_block, eof };

const Comment = struct { text: Text, blank: bool };
const Piece = struct {
    kind: Kind,
    bytes: Text,
    /// Comments on lines of their own before it, and the one behind it.
    before: []const Comment = &.{},
    after: ?Text = null,
    /// An empty line stands before it.
    blank: bool = false,
    /// The first of a statement: the line break before it means something.
    starts: bool = false,
    mate: usize = 0,

    fn is(t: Piece, bytes: Text) bool {
        return t.kind != .literal and eq(t.bytes, bytes);
    }
    fn endsExpression(t: Piece) bool {
        return switch (t.kind) {
            .name, .literal, .close, .end_block => true,
            else => false,
        };
    }
    fn rank(t: Piece) u8 {
        if (t.starts or t.kind != .op) return 0;
        const levels = [_][]const Text{ &.{"or"}, &.{"and"}, &.{}, &.{ "==", "!=", "<", "<=", ">", ">=" }, &.{"|>"}, &.{".."}, &.{"<>"}, &.{ "+", "-" }, &.{ "*", "/" } };
        for (levels, 1..) |ops, level| for (ops) |op| if (eq(op, t.bytes)) return @intCast(level);
        return 0;
    }
};

fn word(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn nextPiece(src: Text, previous: ?Piece) Piece {
    const c = src[0];
    var n: usize = 1;
    const kind: Kind = switch (c) {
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

/// The tokens, each with its comments. Of the line breaks only those that end
/// a statement and the empty lines are kept. All others are for the printer.
fn scan(a: Allocator, source: Text) ![]Piece {
    var pieces: std.ArrayList(Piece) = .empty;
    var comments: std.ArrayList(Comment) = .empty;
    var opened: std.ArrayList(usize) = .empty;
    // Inside brackets a line break is a space, until a do block opens.
    var nesting: std.ArrayList(usize) = .empty;
    try nesting.append(a, 0);
    var i: usize = 0;
    var breaks: usize = 0;
    var broken = false;
    while (true) {
        while (i < source.len and std.ascii.isWhitespace(source[i])) : (i += 1) breaks += @intFromBool(source[i] == '\n');
        const last: ?*Piece = if (pieces.items.len > 0) &pieces.items[pieces.items.len - 1] else null;
        const blank = breaks > 1 and (last != null or comments.items.len > 0);
        broken = broken or breaks > 0;
        if (i < source.len and source[i] == '#') {
            const end = std.mem.indexOfAnyPos(u8, source, i, "\r\n") orelse source.len;
            if (last != null and breaks == 0) {
                last.?.after = source[i..end];
            } else try comments.append(a, .{ .text = source[i..end], .blank = blank });
            breaks = 0;
            i = end;
            continue;
        }
        const depth = &nesting.items[nesting.items.len - 1];
        const ends = if (last) |p| p.kind != .op and p.kind != .negative else true;
        const starts = depth.* == 0 and broken and ends and !std.mem.startsWith(u8, source[i..], "|>");
        var piece: Piece = if (i == source.len) .{ .kind = .eof, .bytes = "" } else nextPiece(source[i..], if (last == null or starts) null else last.?.*);
        piece.starts = starts;
        piece.blank = blank;
        piece.before = try comments.toOwnedSlice(a);
        const at = pieces.items.len;
        switch (piece.kind) {
            .open => {
                depth.* += 1;
                try opened.append(a, at);
            },
            .close => {
                depth.* -= 1;
                pieces.items[opened.pop().?].mate = at;
            },
            .begin_block => try nesting.append(a, 0),
            .end_block => _ = nesting.pop(),
            else => {},
        }
        try pieces.append(a, piece);
        if (piece.kind == .eof) return pieces.items;
        i += piece.bytes.len;
        breaks = 0;
        broken = false;
    }
}

fn gap(left: Piece, right: Piece) usize {
    switch (right.kind) {
        .dot, .comma, .close, .key_colon, .eof => return 0,
        .open => if ((eq(right.bytes, "(") and left.kind == .name) or (eq(right.bytes, "[") and left.endsExpression())) return 0,
        else => {},
    }
    return switch (left.kind) {
        .open, .dot, .negative, .symbol_colon => 0,
        else => 1,
    };
}

/// What belongs together, as ranges of pieces. Finer than that the printer
/// never breaks a line.
const Node = struct {
    kind: enum {
        /// Pieces on one line.
        run,
        /// Parts without a break between them, as in `f`, `(x)`, `[0]`.
        join,
        /// Items between brackets.
        bracket,
        /// Operands of operators of one rank.
        binary,
        /// A value and its steps.
        pipe,
        /// Parameters and body.
        function,
        /// The statements between do and end.
        block,
        /// A name and its value, after `=` or `:`.
        named,
    },
    first: usize,
    end: usize,
    kids: []const Node = &.{},

    fn last(n: Node) Node {
        return n.kids[n.kids.len - 1];
    }
    /// A pair of brackets, or a call that ends in one.
    fn bracketed(n: Node) bool {
        return n.kind == .bracket or (n.kind == .join and n.last().kind == .bracket);
    }
};

const Reader = struct {
    a: Allocator,
    pieces: []Piece,
    i: usize = 0,

    fn at(r: *Reader) Piece {
        return r.pieces[r.i];
    }
    fn take(r: *Reader, count: usize) Node {
        defer r.i += count;
        return .{ .kind = .run, .first = r.i, .end = r.i + count };
    }
    fn node(r: *Reader, kind: @FieldType(Node, "kind"), first: usize, kids: []const Node) !Node {
        return .{ .kind = kind, .first = first, .end = r.i, .kids = try r.a.dupe(Node, kids) };
    }

    fn statements(r: *Reader) error{OutOfMemory}![]const Node {
        var list: std.ArrayList(Node) = .empty;
        while (r.at().kind != .eof and r.at().kind != .end_block) {
            const first = r.i;
            if (r.at().is("import")) {
                try list.append(r.a, r.take(4));
            } else if (r.pieces[r.i + 1].is("=")) {
                r.i += 2;
                var value = try r.expression(1);
                if (r.at().kind == .op and r.at().is("in")) {
                    var count: usize = 1;
                    while (!r.pieces[r.i + count].starts and r.pieces[r.i + count].kind != .eof) count += 1;
                    value = try r.node(.join, value.first, &.{ value, r.take(count) });
                    value.end = r.i;
                }
                try list.append(r.a, try r.node(.named, first, &.{value}));
            } else try list.append(r.a, try r.expression(1));
        }
        return list.items;
    }

    fn expression(r: *Reader, minimum: u8) error{OutOfMemory}!Node {
        const first = r.i;
        const arrow = if (r.at().is("(")) r.at().mate + 1 else r.i + 1;
        if (minimum == 1 and r.at().kind != .eof and r.pieces[arrow].is("->")) {
            const params = if (r.at().kind == .open) try r.bracket() else r.take(1);
            r.i += 1;
            const body = if (r.at().kind == .begin_block) blk: {
                const start = r.i;
                r.i += 1;
                const list = try r.statements();
                r.i += 1;
                break :blk try r.node(.block, start, list);
            } else try r.expression(1);
            return r.node(.function, first, &.{ params, body });
        }
        var left = try r.operand();
        while (true) {
            const rank = r.at().rank();
            if (rank == 0 or rank < minimum) return left;
            const pipe = r.at().is("|>");
            var kids: std.ArrayList(Node) = .empty;
            try kids.append(r.a, left);
            while (r.at().rank() == rank) {
                r.i += 1;
                try kids.append(r.a, if (pipe) try r.operand() else try r.expression(rank + 1));
            }
            left = try r.node(if (pipe) .pipe else .binary, first, kids.items);
        }
    }

    fn operand(r: *Reader) error{OutOfMemory}!Node {
        const first = r.i;
        var parts: std.ArrayList(Node) = .empty;
        const t = r.at();
        if (t.kind == .negative or t.is("not")) {
            try parts.append(r.a, r.take(1));
            try parts.append(r.a, if (t.kind == .negative) try r.operand() else try r.expression(4));
            return r.node(.join, first, parts.items);
        }
        if (t.kind == .open) {
            try parts.append(r.a, try r.bracket());
        } else {
            try parts.append(r.a, r.take(if (t.kind == .symbol_colon) 2 else 1));
        }
        while (!r.at().starts) {
            if (r.at().kind == .dot) {
                try parts.append(r.a, r.take(2));
            } else if (r.at().is("[") or (r.at().is("(") and r.pieces[r.i - 1].kind == .name)) {
                try parts.append(r.a, try r.bracket());
            } else break;
        }
        return if (parts.items.len == 1) parts.items[0] else r.node(.join, first, parts.items);
    }

    fn bracket(r: *Reader) error{OutOfMemory}!Node {
        const first = r.i;
        r.i += 1;
        var items: std.ArrayList(Node) = .empty;
        while (r.at().kind != .close) {
            const start = r.i;
            if (r.pieces[r.i + 1].kind == .key_colon) {
                r.i += 2;
                const value = try r.expression(1);
                try items.append(r.a, try r.node(.named, start, &.{value}));
            } else try items.append(r.a, try r.expression(1));
            if (r.at().kind == .comma) r.i += 1;
        }
        r.i += 1;
        return r.node(.bracket, first, items.items);
    }
};

const max_width = 80;
/// A chain of at least three steps goes on lines of its own beyond this.
const long_chain = 60;

const Printer = struct {
    a: Allocator,
    pieces: []const Piece,
    /// Sums over all pieces before one: the width on one endless line, and how
    /// many things among them need a line break.
    column: []usize,
    forced: []usize,
    before: []usize,
    after: []usize,
    newline: Text,
    out: std.ArrayList(u8) = .empty,
    col: usize = 0,
    indent: usize = 0,
    /// A line break to write before the next piece, and whether an empty line
    /// of the author may stand there.
    pending: ?struct { indent: usize, blank: bool = false } = null,
    /// Behind a comment nothing else can stand on the line.
    commented: bool = false,

    fn init(a: Allocator, pieces: []const Piece, newline: Text) !Printer {
        var p = Printer{ .a = a, .pieces = pieces, .newline = newline, .column = undefined, .forced = undefined, .before = undefined, .after = undefined };
        for ([_]*[]usize{ &p.column, &p.forced, &p.before, &p.after }) |sums| {
            sums.* = try a.alloc(usize, pieces.len + 1);
            sums.*[0] = 0;
        }
        for (pieces, 0..) |piece, i| {
            const space = if (i + 1 < pieces.len) gap(piece, pieces[i + 1]) else 0;
            p.column[i + 1] = p.column[i] + (std.unicode.utf8CountCodepoints(piece.bytes) catch piece.bytes.len) + space;
            p.forced[i + 1] = p.forced[i] + @intFromBool(piece.kind == .begin_block);
            p.before[i + 1] = p.before[i] + piece.before.len;
            p.after[i + 1] = p.after[i] + @intFromBool(piece.after != null);
        }
        return p;
    }
    fn force(p: *Printer, at: usize) void {
        for (p.forced[at + 1 ..]) |*n| n.* += 1;
    }

    fn width(p: *Printer, first: usize, end: usize) usize {
        return p.column[end] - p.column[first] - (if (end < p.pieces.len) gap(p.pieces[end - 1], p.pieces[end]) else 0);
    }
    /// Whether it can stand on one line at all.
    fn whole(p: *Printer, first: usize, end: usize) bool {
        return p.forced[end] == p.forced[first] and p.before[end] == p.before[first + 1] and p.after[end - 1] == p.after[first];
    }
    fn here(p: *Printer, first: usize) usize {
        if (p.pending) |next| return next.indent;
        if (p.commented or p.pieces[first].before.len > 0) return max_width;
        return p.col + (if (first > 0) gap(p.pieces[first - 1], p.pieces[first]) else 0);
    }
    /// Whether it fits on this line, with `tail` characters behind it.
    fn fits(p: *Printer, first: usize, end: usize, tail: usize) bool {
        return p.whole(first, end) and p.here(first) + p.width(first, end) + tail <= max_width;
    }
    fn fitsBelow(p: *Printer, n: Node, indent: usize, tail: usize) bool {
        return p.whole(n.first, n.end) and indent + p.width(n.first, n.end) + tail <= max_width;
    }

    fn line(p: *Printer, indent: usize, blank: bool) void {
        p.pending = .{ .indent = indent, .blank = blank };
    }
    fn write(p: *Printer, text: Text) !void {
        try p.out.appendSlice(p.a, text);
        p.col += std.unicode.utf8CountCodepoints(text) catch text.len;
    }
    fn breakLine(p: *Printer, indent: usize, blank: bool) !void {
        if (p.out.items.len > 0) {
            try p.write(p.newline);
            if (blank) try p.write(p.newline);
        }
        try p.out.appendNTimes(p.a, ' ', indent);
        p.col = indent;
        p.indent = indent;
    }
    fn put(p: *Printer, i: usize) !void {
        return p.putWith(i, null);
    }
    /// The comments before a closing bracket stand with the items inside it.
    fn putWith(p: *Printer, i: usize, inside: ?usize) !void {
        const piece = p.pieces[i];
        const wanted = p.pending != null or p.commented or piece.before.len > 0;
        const to = if (p.pending) |l| l.indent else p.indent + 2;
        const blank = p.pending != null and p.pending.?.blank;
        for (piece.before, 0..) |comment, k| {
            try p.breakLine(inside orelse to, comment.blank and (blank or k > 0));
            try p.write(comment.text);
        }
        if (piece.kind == .eof) return;
        if (wanted) {
            try p.breakLine(to, piece.blank and (blank or (piece.before.len > 0 and inside == null)));
        } else if (i > 0) try p.out.appendNTimes(p.a, ' ', gap(p.pieces[i - 1], piece));
        if (!wanted and i > 0) p.col += gap(p.pieces[i - 1], piece);
        try p.write(piece.bytes);
        p.pending = null;
        p.commented = piece.after != null;
        if (piece.after) |comment| {
            try p.write("  ");
            try p.write(comment);
        }
    }
    fn flat(p: *Printer, first: usize, end: usize) !void {
        for (first..end) |i| try p.put(i);
    }

    /// `indent` is that of the line that `n` begins on. `tail` characters
    /// follow it on the line where it ends.
    fn print(p: *Printer, n: Node, indent: usize, tail: usize) error{OutOfMemory}!void {
        if (p.commented and p.pending == null) {
            p.line(indent + 2, false);
            return p.print(n, indent + 2, tail);
        }
        if (n.kind == .run or p.fits(n.first, n.end, tail)) return p.flat(n.first, n.end);
        switch (n.kind) {
            .run => unreachable,
            .join => for (n.kids, 0..) |kid, i| {
                const rest = if (i + 1 < n.kids.len) p.width(n.kids[i + 1].first, n.end) else 0;
                try p.print(kid, indent, tail + rest);
            },
            .named => {
                try p.flat(n.first, n.first + 2);
                const value = n.kids[0];
                // A sum moves to the next line if that is enough. Anything
                // else begins here.
                if (value.kind == .binary and p.fitsBelow(value, indent + 2, tail)) p.line(indent + 2, false);
                try p.print(value, indent, tail);
            },
            .function => {
                const params = n.kids[0];
                const body = n.kids[1];
                try p.print(params, indent, if (body.kind == .block) 6 else 3);
                try p.put(params.end);
                if (body.kind == .block) return p.print(body, indent, tail);
                if (p.fits(body.first, body.end, tail)) return p.flat(body.first, body.end);
                // A condition has to fit behind its if.
                const fitting = !p.pieces[body.first].is("if") or p.fits(body.first, body.kids[1].kids[0].end, 1);
                if (body.bracketed() and fitting and !p.fitsBelow(body, indent + 2, tail)) return p.print(body, indent, tail);
                p.line(indent + 2, false);
                try p.print(body, indent + 2, tail);
            },
            .block => {
                try p.put(n.first);
                for (n.kids, 0..) |kid, i| {
                    p.line(indent + 2, i > 0);
                    try p.print(kid, indent + 2, 0);
                }
                p.line(indent, false);
                try p.putWith(n.end - 1, indent + 2);
            },
            .binary => {
                // Operands fill the lines. If one is too long for that, the rest
                // goes on behind its bracket, as in `] <> [`.
                const lines = for (n.kids) |kid| {
                    if (!p.fitsBelow(kid, indent + 2, 3)) break false;
                } else true;
                for (n.kids, 0..) |kid, i| {
                    if (i > 0) try p.put(kid.first - 1);
                    const more: usize = if (i + 1 < n.kids.len) 3 else tail;
                    const below = i > 0 and !p.fits(kid.first, kid.end, more) and (lines or !kid.bracketed());
                    if (below) p.line(indent + 2, false);
                    try p.print(kid, if (below) indent + 2 else indent, more);
                }
            },
            .pipe => try p.pipe(n, indent, tail),
            .bracket => try p.bracket(n, indent, tail),
        }
    }

    fn pipe(p: *Printer, n: Node, indent: usize, tail: usize) !void {
        const value = n.kids[0];
        const step = n.kids[1];
        // A single step stays behind the bracket that closes a broken value, or
        // on the line of the value if a function opens in it.
        var beside = false;
        if (n.kids.len == 2 and p.pieces[step.first - 1].before.len == 0 and p.pieces[value.end - 1].after == null) {
            beside = if (p.fits(value.first, value.end, 0))
                step.last().kids.len > 0 and step.last().last().kind == .function and !p.fitsBelow(step, indent + 5, tail) and p.hugs(step.last(), p.here(value.first) + p.width(value.first, step.last().first + 1))
            else
                value.bracketed() and p.fitsBelow(step, indent + 5, tail);
        }
        try p.print(value, indent, 0);
        for (n.kids[1..], 2..) |kid, i| {
            if (!beside) p.line(indent + 2, false);
            try p.put(kid.first - 1);
            try p.print(kid, if (beside) indent else indent + 2, if (i == n.kids.len) tail else 0);
        }
    }

    fn bracket(p: *Printer, n: Node, indent: usize, tail: usize) !void {
        try p.put(n.first);
        const close = n.end - 1;
        if (n.kids.len > 0 and p.hugs(n, p.col)) {
            const last = n.last();
            try p.flat(n.first + 1, last.first);
            try p.print(last, indent, tail + 1);
            // The body of a function stands on lines of its own.
            const below = last.kind == .function and p.indent > indent and p.pieces[last.end - 1].kind != .end_block;
            if (below) p.line(indent, false);
            for (last.end..close + 1) |i| try p.put(i);
            return;
        }
        // Plain values fill the lines. Anything else gets a line for each.
        const parameters = p.pieces[n.end].is("->");
        const conditional = n.first > 0 and p.pieces[n.first - 1].is("if");
        const fill = !conditional and for (n.kids) |kid| {
            if (!p.plain(if (parameters and kid.kind == .named) kid.kids[0] else kid)) break false;
        } else true;
        for (n.kids, 0..) |kid, i| {
            const beside = if (i == 0) conditional and p.fits(kid.first, kid.end, 1) else fill and p.fits(kid.first, kid.end, 1);
            if (!beside) p.line(indent + 2, i > 0);
            if (p.tabular(n, kid, indent + 2)) try p.table(kid) else try p.print(kid, indent + 2, 1);
            if (p.pieces[kid.end].kind == .comma) try p.put(kid.end);
        }
        p.line(indent, false);
        try p.putWith(close, indent + 2);
    }

    /// A labelled record of plain values in a call that is broken, such as the
    /// lines of a grid. Its entries stand below each other to compare them.
    fn tabular(p: *Printer, call: Node, n: Node, indent: usize) bool {
        if (n.kind != .named or call.first == 0 or p.pieces[call.first - 1].kind != .name) return false;
        const record = n.kids[0];
        if (record.kind != .bracket or !p.pieces[record.first].is("{") or record.kids.len < 2) return false;
        const col = indent + p.width(n.first, record.first + 1);
        for (record.kids) |kid| if (kid.kind != .named or !p.plain(kid.kids[0]) or !p.fitsBelow(kid, col, 1)) return false;
        for (p.pieces[record.first + 1 .. record.end], record.first..) |piece, before|
            if (piece.is("(") and p.pieces[before].kind == .name) return false;
        return p.pieces[record.first].before.len == 0 and p.pieces[record.first].after == null and p.pieces[record.kids[0].first].before.len == 0;
    }
    fn table(p: *Printer, n: Node) !void {
        const record = n.kids[0];
        try p.flat(n.first, record.first + 1);
        const col = p.col;
        for (record.kids, 0..) |kid, i| {
            if (i > 0) p.line(col, true);
            try p.flat(kid.first, kid.end);
            if (p.pieces[kid.end].kind == .comma) try p.put(kid.end);
        }
        p.line(col, false);
        try p.putWith(record.end - 1, col);
    }

    /// Whether the last item can open on the line of the bracket, which ends at
    /// `col`, and close with it, as in `repeat(3, i -> do`.
    fn hugs(p: *Printer, n: Node, col: usize) bool {
        const last = n.last();
        if (p.pieces[last.first].before.len > 0 or p.pieces[n.end - 1].before.len > 0) return false;
        const only = n.kids.len == 1;
        const inner = if (only and last.kind == .named) last.kids[0] else last;
        const head = switch (inner.kind) {
            .function => inner.kids[0].end + 1,
            .bracket => if (only or !p.pieces[inner.first].is("(")) inner.first + 1 else return false,
            .join => if (only and inner.bracketed()) inner.last().first + 1 else return false,
            else => return false,
        };
        // Both conditions and pairs of lists read better one below the other.
        if (n.first > 0 and p.pieces[n.first - 1].is("if")) return false;
        if (p.pieces[inner.first].is("if")) return false;
        for (n.kids[0 .. n.kids.len - 1]) |kid| if (kid.kind == .bracket and inner.kind == .bracket and !p.pieces[kid.first].is("(")) return false;
        const do: usize = if (inner.kind == .function and inner.kids[1].kind == .block) 3 else 0;
        return p.whole(n.first, head) and col + p.width(n.first + 1, head) + do <= max_width;
    }

    /// A number, name, sum or point. A tuple with a text or a symbol is more of
    /// a record.
    fn plain(p: *Printer, n: Node) bool {
        for (p.pieces[n.first..n.end], n.first..) |piece, i| switch (piece.kind) {
            .key_colon, .begin_block => return false,
            .open => if (!piece.is("(") or (i > 0 and p.pieces[i - 1].kind == .name and p.width(n.first, n.end) > 24)) return false,
            .op => if (piece.is("->") or piece.is("|>")) return false,
            .symbol_colon => if (i > n.first) return false,
            .literal => if (piece.bytes[0] == '"' and i > n.first) return false,
            else => {},
        };
        return true;
    }
};

fn forceChains(p: *Printer, nodes: []const Node) void {
    for (nodes) |n| {
        if (n.kind == .pipe and n.kids.len > 3 and p.width(n.first, n.end) > long_chain) p.force(n.kids[1].first - 1);
        forceChains(p, n.kids);
    }
}

fn layout(a: Allocator, source: Text) !Text {
    const pieces = try scan(a, source);
    var reader = Reader{ .a = a, .pieces = pieces };
    const forms = try reader.statements();
    const first = std.mem.findScalar(u8, source, '\n');
    const crlf = first != null and first.? > 0 and source[first.? - 1] == '\r';
    var p = try Printer.init(a, pieces, if (crlf) "\r\n" else "\n");
    forceChains(&p, forms);
    for (forms, 0..) |form, i| {
        p.line(0, i > 0);
        try p.print(form, 0, 0);
    }
    p.line(0, true);
    try p.put(pieces.len - 1);
    if (p.out.items.len > 0 and source[source.len - 1] == '\n') try p.write(p.newline);
    return p.out.items;
}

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
    const result = try layout(scratch, source);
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
        "f  = ( ( w+ 0.5m ) )  \r\n" ++
        "items={\"w\\\"#\": \"\\u0023\\n \\\\#\",z : (1mm ,2deg)} # door\r\n", "# π  \r\nw = 001.500m  #  keep \" # \t\r\n" ++
        "f = ((w + 0.5m))\r\n" ++
        "items = {\"w\\\"#\": \"\\u0023\\n \\\\#\", z: (1mm, 2deg)}  # door\r\n");
    try example("  #standalone #  \n  \t\n", "#standalone #  \n");
    try example("", "");
}

test "formatter preserves grouping, unary minus, symbols, chained fields and no final LF" {
    try example("import \"std:profiles\" as p\nx=((p . R80 . width*-2)+-1m)\ny = {first::a,before: - (x - - x)}\nif (not (x>=0m) and true,x,-x)", "import \"std:profiles\" as p\nx = ((p.R80.width * -2) + -1m)\ny = {first: :a, before: -(x - -x)}\nif(not (x >= 0m) and true, x, -x)");
    // The line break before the last minus ends a statement, the others do not.
    try example("xs=1..4\nys = [\n-1,-2,\n(4\n-3),\n]\n-1", "xs = 1 .. 4\nys = [-1, -2, (4 - 3),]\n-1");
}

test "a line that fits is one line, however the author broke it" {
    try example("v=\n rect (8m ,6m)\n|>walls (200mm,from:g,to:f)\nassemble(\n  house:v\n)\n", "v = rect(8m, 6m) |> walls(200mm, from: g, to: f)\nassemble(house: v)\n");
}

test "the outermost thing breaks first, and the steps of a chain stand below each other" {
    try example(
        \\assemble(
        \\  walls: plan |> walls(thick, from: ground, to: cover, material: "Brick")
        \\    |> host(south: {door: win.door(1m, 2.1m) |> at(4m), kitchen: win.window(1.6m, 1.3m) |> at(1.8m)}), roof: cover)
    ,
        \\assemble(
        \\  walls: plan
        \\    |> walls(thick, from: ground, to: cover, material: "Brick")
        \\    |> host(south: {
        \\      door: win.door(1m, 2.1m) |> at(4m),
        \\      kitchen: win.window(1.6m, 1.3m) |> at(1.8m)
        \\    }),
        \\  roof: cover
        \\)
    );
    // Three steps get their own lines even where they would fit.
    try example(
        "roof = outline |> offset(overhang) |> slab(350mm, top: top) |> place(on: from)",
        "roof = outline\n  |> offset(overhang)\n  |> slab(350mm, top: top)\n  |> place(on: from)",
    );
    // One step stays behind the bracket that closes.
    try example(
        \\legs = assemble(left: part(kind: :member, body: leg), right: part(kind: :member, body: leg)) |> join()
    ,
        \\legs = assemble(
        \\  left: part(kind: :member, body: leg),
        \\  right: part(kind: :member, body: leg)
        \\) |> join()
    );
}

test "the lines of a grid stand below each other" {
    try example(
        \\axes = grid("Frame", x: {A: 0m, B: bay, C: 2 * bay}, y: {"1": 0m,
        \\  "2": depth}, extension: 750mm, elevation: 1m)
        \\short = grid("Frame", x: {A: 0m, B: bay}, y: {"1": 0m, "2": depth})
    ,
        \\axes = grid(
        \\  "Frame",
        \\  x: {A: 0m,
        \\      B: bay,
        \\      C: 2 * bay
        \\      },
        \\  y: {"1": 0m,
        \\      "2": depth
        \\      },
        \\  extension: 750mm,
        \\  elevation: 1m
        \\)
        \\short = grid("Frame", x: {A: 0m, B: bay}, y: {"1": 0m, "2": depth})
    );
}

test "plain values fill the lines, a condition stays with its if" {
    try example(
        \\corners = [(0m, 0m), (2m, 0m), (2m, -reach), (2m + wing, -reach), (2m + wing, 0m), (long, 0m)]
        \\role = if(count(faces) == 1, :shed_roof, if(count(faces) < count(points), :gable_roof, :hip_roof))
        \\height = first_storey + second_storey + third_storey + fourth_storey + the_parapet_above
    ,
        \\corners = [
        \\  (0m, 0m), (2m, 0m), (2m, -reach), (2m + wing, -reach), (2m + wing, 0m),
        \\  (long, 0m)
        \\]
        \\role = if(count(faces) == 1,
        \\  :shed_roof,
        \\  if(count(faces) < count(points), :gable_roof, :hip_roof)
        \\)
        \\height = first_storey + second_storey + third_storey + fourth_storey +
        \\  the_parapet_above
    );
}

test "functions open on the line of the call, and their blocks keep their statements" {
    try example("f=(a,b)->do\n t=map(a,x->do\nq=x+b\n\n\n q\n|>text()\nend)\n t\nend\n", "f = (a, b) -> do\n  t = map(a, x -> do\n    q = x + b\n\n    q |> text()\n  end)\n  t\nend\n");
    try example(
        \\posts = (1 .. panes) |> map(i -> part(kind: :member, role: :post, body: upright) |> move(i * pitch, 0m))
        \\gable = (plan, from, pitch, overhang: 400mm, thickness: 180mm, material: "Slate") -> _pair(plan, from)
    ,
        \\posts = (1 .. panes) |> map(i ->
        \\  part(kind: :member, role: :post, body: upright) |> move(i * pitch, 0m)
        \\)
        \\gable = (
        \\  plan, from, pitch, overhang: 400mm, thickness: 180mm, material: "Slate"
        \\) -> _pair(plan, from)
    );
}

test "comments stay where they are and break the line they are in" {
    try example(
        "a = f(1, # one\n 2)\nb = [ # first\n\n # second\n x,\n\n # third\n y\n # last\n]\nc = v\n # why\n |> g()  # g\nd = # sum\n f(1)\n\n\n# end",
        "a = f(\n  1,  # one\n  2\n)\nb = [  # first\n  # second\n  x,\n\n  # third\n  y\n  # last\n]\nc = v\n  # why\n  |> g()  # g\nd =  # sum\n  f(1)\n\n# end",
    );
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
