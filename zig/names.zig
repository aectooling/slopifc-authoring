//! What each name in a text is, as LSP semantic tokens. The type says what it is
//! to the language, the modifiers where it comes from and what its value is.
//! Keywords, literals and labels are left to the grammar or to colors.zig, which
//! need no analysis.
const std = @import("std");
const analysis = @import("analysis.zig");
const editor = @import("editor.zig");
const infer = @import("infer.zig");
const eq = @import("value.zig").eq;
const Allocator = std.mem.Allocator;
const Text = []const u8;

pub const Type = enum { namespace, function, type, parameter, variable, property };
/// The last ones are those of `infer.Look`, by name.
pub const Modifier = enum { declaration, defaultLibrary, library, quantity, shape, product, level, material, text };

const Name = struct {
    type: Type,
    look: infer.Look = .unknown,
    from: enum { file, library, builtin } = .file,
    declaration: bool = false,

    fn modifiers(n: Name) u32 {
        var bits: u32 = 0;
        const set = struct {
            fn bit(m: Modifier) u32 {
                return @as(u32, 1) << @backingInt(m);
            }
        }.bit;
        if (n.declaration) bits |= set(.declaration);
        if (n.from == .builtin) bits |= set(.defaultLibrary);
        if (n.from == .library) bits |= set(.library);
        if (std.meta.stringToEnum(Modifier, @tagName(n.look))) |m| bits |= set(m);
        return bits;
    }
};

/// Five numbers for each name, as the protocol wants them.
pub fn tokens(a: Allocator, docs: []const editor.Document, i: usize, cache: *editor.Cache) ![]const u32 {
    const doc = docs[i];
    const ts = doc.index.tokens;
    const looks = try cache.looks(a, docs, i);

    // The syntax tree counts lines and characters from one.
    const known = try a.alloc(infer.Look, ts.len);
    var line: usize = 1;
    var column: usize = 1;
    var byte: usize = 0;
    for (ts, known) |t, *look| {
        for (doc.source[byte..t.start]) |c| column += @intFromBool(c & 0xc0 != 0x80);
        byte = t.start;
        look.* = if (t.tag == .id) looks.found.get(.{ line, column }) orelse .unknown else .unknown;
        if (t.tag == .eol) {
            line += 1;
            column = 1;
            byte = t.end;
        }
    }
    // A name looks the same wherever it is written.
    const at = try a.alloc(?*const analysis.Ref, ts.len);
    const symbols = try a.alloc(infer.Look, doc.index.symbols.len);
    const mixed = try a.alloc(bool, symbols.len);
    @memset(at, null);
    @memset(symbols, .unknown);
    @memset(mixed, false);
    var declared: std.AutoHashMapUnmanaged(usize, usize) = .empty;
    for (doc.index.symbols, 0..) |s, id| try declared.put(a, s.start, id);
    var refs: std.AutoHashMapUnmanaged(usize, *const analysis.Ref) = .empty;
    for (doc.index.refs) |*r| try refs.put(a, r.start, r);
    for (ts, known, at) |t, look, *ref| {
        if (t.tag != .id) continue;
        ref.* = refs.get(t.start);
        const id = declared.get(t.start) orelse if (ref.*) |r| r.target orelse continue else continue;
        if (look == .unknown) continue;
        if (symbols[id] != .unknown and symbols[id] != look) mixed[id] = true;
        symbols[id] = look;
    }
    for (symbols, mixed) |*look, m| if (m) {
        look.* = .unknown;
    };

    var out: std.ArrayList(u32) = .empty;
    var last_line: usize = 0;
    var last_character: usize = 0;
    line = 0;
    var character: usize = 0;
    byte = 0;
    for (ts, known, at, 0..) |t, look, ref, k| {
        for (doc.source[byte..t.start]) |c| character += if (c >= 0xf0) @as(usize, 2) else @intFromBool(c & 0xc0 != 0x80);
        byte = t.start;
        if (t.tag == .eol) {
            line += 1;
            character = 0;
            byte = t.end;
        }
        if (t.tag != .id) continue;
        const called = ts[k + 1].is("(");
        const name: Name = if (declared.get(t.start)) |id|
            of(doc.index.symbols[id], symbols[id], true)
        else if (ref) |r| blk: {
            if (r.target) |id| {
                var name = of(doc.index.symbols[id], symbols[id], false);
                if (called) name.type = .function;
                break :blk name;
            }
            if (r.alias) |alias| {
                const bundled = for (doc.index.imports) |imp| {
                    if (eq(imp.alias, alias)) break std.mem.startsWith(u8, imp.path, "std:");
                } else false;
                break :blk .{ .type = if (called or look == .function) .function else .variable, .look = look, .from = if (bundled) .library else .file };
            }
            if (!analysis.isBuiltin(t.value)) continue;
            break :blk .{ .type = .function, .from = .builtin };
        } else blk: {
            if (k == 0 or !ts[k - 1].is(".")) continue;
            break :blk if (called) .{ .type = .function, .from = .builtin } else .{ .type = .property, .look = look };
        };
        try out.appendSlice(a, &.{
            @intCast(line - last_line),
            @intCast(if (line == last_line) character - last_character else character),
            @intCast(t.value.len),
            @backingInt(name.type),
            name.modifiers(),
        });
        last_line = line;
        last_character = character;
    }
    return out.items;
}

fn of(s: analysis.Symbol, look: infer.Look, declaration: bool) Name {
    const kind: Type = if (eq(s.kind, "import")) .namespace else if (eq(s.kind, "record")) .type else std.meta.stringToEnum(Type, s.kind) orelse .variable;
    return .{ .type = if (kind == .variable and look == .function) .function else kind, .look = look, .declaration = declaration };
}

test "names are what they are wherever they are written" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cache = editor.Cache{ .gpa = std.testing.allocator };
    defer cache.sweep(true);
    const source =
        \\import "std:windows" as win
        \\wide = 8m
        \\plan = rect(wide, 5m)
        \\oak = material("Oak")
        \\post = (h, mat) -> part("🏠", kind: :column, material: mat, body: box(1m, 1m, h))
        \\posts = repeat(2, i -> post(wide / 2, oak) |> move(i * wide, 0m))
        \\ground = level("Ground", 0m)
        \\clear = win.W18.width
        \\open = (
        \\win.W18.width + plan.
    ;
    var docs = [_]editor.Document{try cache.get(a, "", "a.slopifc", source, 1)};
    docs[0].semantic = 0;
    try cache.inferAll(&docs);
    const data = try tokens(a, &docs, 0, &cache);
    var out: std.ArrayList(u8) = .empty;
    var line: usize = 0;
    var character: usize = 0;
    var i: usize = 0;
    while (i < data.len) : (i += 5) {
        if (data[i] > 0) character = 0;
        line += data[i];
        character += data[i + 1];
        const start = editor.offset(source, .{ .line = line, .character = character });
        try out.print(a, "{s}{s} {t}", .{ if (data[i] > 0) "\n" else if (i > 0) ", " else "", source[start..][0..data[i + 2]], @as(Type, @fromBackingInt(@intCast(data[i + 3]))) });
        for (std.enums.values(Modifier)) |m| if (data[i + 4] >> @backingInt(m) & 1 == 1) try out.print(a, " {t}", .{m});
    }
    try std.testing.expectEqualStrings(
        \\win namespace declaration
        \\wide variable declaration quantity
        \\plan variable declaration shape, rect function defaultLibrary, wide variable quantity
        \\oak variable declaration material, material function defaultLibrary
        \\post function declaration, h parameter declaration quantity, mat parameter declaration material, part function defaultLibrary, mat parameter material, box function defaultLibrary, h parameter quantity
        \\posts variable declaration product, repeat function defaultLibrary, i parameter declaration quantity, post function, wide variable quantity, oak variable material, move function defaultLibrary, i parameter quantity, wide variable quantity
        \\ground variable declaration level, level function defaultLibrary
        \\clear variable declaration quantity, win namespace, W18 variable library, width property quantity
        \\open variable declaration
        \\win namespace, W18 variable library, width property, plan variable shape
    , out.items);
}
