//! Syntax colours from the editor's own tokens, for a view without a grammar.
const std = @import("std");
const analysis = @import("analysis.zig");
const Allocator = std.mem.Allocator;
const Token = analysis.Token;

/// The playground names these in the same order, see language.js.
pub const Kind = enum(u32) { comment, string, symbol, keyword, operator, call, label, number, unit };
/// Half-open, in UTF-16 units as the browser counts them.
pub const Span = extern struct { start: u32, end: u32, kind: Kind };

fn classify(tokens: []const Token, i: usize) ?Kind {
    const t = tokens[i];
    const next = tokens[@min(i + 1, tokens.len - 1)];
    const before: ?Token = if (i > 0) tokens[i - 1] else null;
    switch (t.tag) {
        .string => return .string,
        .number => return .number,
        .word => {
            if (t.is("true") or t.is("false")) return .number;
            if (analysis.isKeyword(t.value)) return .keyword;
            if (t.is("->") or t.is("|>")) return .operator;
            if (t.is(":") and next.tag == .id and next.start == t.end and !(before != null and (before.?.tag == .id or before.?.tag == .string))) return .symbol;
            return null;
        },
        .id => {
            if (before) |b| {
                if (b.is(":") and b.end == t.start and classify(tokens, i - 1) == .symbol) return .symbol;
                // The limits of a number, as in x = 0m in -1m .. 1m.
                if (t.is("in") and b.tag == .number) return .keyword;
            }
            if (next.is("(") and next.start == t.end) return .call;
            return if (next.is(":")) .label else null;
        },
        else => return null,
    }
}

pub fn spans(a: Allocator, source: []const u8) ![]const Span {
    const tokens = try analysis.tokenize(a, source);
    var result: std.ArrayList(Span) = .empty;
    var byte: usize = 0;
    var unit: u32 = 0;
    const count = struct {
        fn to(text: []const u8, at: *usize, n: *u32, end: usize) u32 {
            for (text[at.*..end]) |b| n.* += @import("editor.zig").utf16Units(b);
            at.* = end;
            return n.*;
        }
    }.to;
    for (tokens, 0..) |t, i| {
        // The tokens leave comments out. Between two of them is nothing else.
        const from = if (i > 0) tokens[i - 1].end else 0;
        if (std.mem.findScalar(u8, source[from..t.start], '#')) |n| {
            const start = count(source, &byte, &unit, from + n);
            try result.append(a, .{ .start = start, .end = count(source, &byte, &unit, t.start), .kind = .comment });
        }
        const kind = classify(tokens, i) orelse continue;
        const start = count(source, &byte, &unit, t.start);
        const digits = if (t.tag == .number) @import("units.zig").suffixStart(source, t.start) else t.end;
        const middle = count(source, &byte, &unit, digits);
        try result.append(a, .{ .start = start, .end = middle, .kind = kind });
        if (digits < t.end) try result.append(a, .{ .start = middle, .end = count(source, &byte, &unit, t.end), .kind = .unit });
    }
    return result.items;
}

test "colours follow the tokens and count UTF-16 units" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "x = 2mm in 1mm .. 4mm # \u{1f3e0} \"a\"\nin = part(\"\u{1f3e0} #\", kind: :wall) |> f(then)\nend";
    const units = try std.unicode.utf8ToUtf16LeAlloc(a, source);
    var out: std.ArrayList(u8) = .empty;
    for (try spans(a, source)) |s|
        try out.appendSlice(a, try std.fmt.allocPrint(a, "{t} {s}\n", .{ s.kind, try std.unicode.utf16LeToUtf8Alloc(a, units[s.start..s.end]) }));
    try std.testing.expectEqualStrings("number 2\nunit mm\nkeyword in\nnumber 1\nunit mm\nnumber 4\nunit mm\ncomment # \u{1f3e0} \"a\"\ncall part\nstring \"\u{1f3e0} #\"\nlabel kind\nsymbol :\nsymbol wall\noperator |>\ncall f\nkeyword end\n", out.items);
}

test "symbols can follow punctuation without a space" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "aggregate(:door) [:a,:b] {kind::wall,\"x\":value}";
    var symbols: std.ArrayList(u8) = .empty;
    for (try spans(arena.allocator(), source)) |s| {
        if (s.kind == .symbol) try symbols.appendSlice(arena.allocator(), source[s.start..s.end]);
    }
    try std.testing.expectEqualStrings(":door:a:b:wall", symbols.items);
}
