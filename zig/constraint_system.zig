//! Sparse incremental elimination for translational constraints. Each row
//! supplies a requested change in metres. Prefer the second element's free
//! directions as pivots, then the first element's, then any upstream motion.
//! Any motion left unconstrained is zero, preserving the authored placement.
const std = @import("std");
const Alloc = std.mem.Allocator;
const tiny = 1e-10;
const Term = struct { column: usize, scale: f64 };
pub const Row = struct {
    rhs: f64,
    terms: std.ArrayList(Term) = .empty,

    pub fn add(row: *Row, a: Alloc, column: usize, scale: f64) !void {
        if (@abs(scale) <= tiny) return;
        for (row.terms.items, 0..) |*t, i| {
            if (t.column != column) continue;
            t.scale += scale;
            if (@abs(t.scale) <= tiny) _ = row.terms.orderedRemove(i);
            return;
        }
        try row.terms.append(a, .{ .column = column, .scale = scale });
    }
};
const Pivot = struct { column: usize, row: Row };

pub const System = struct {
    a: Alloc,
    // The equation solving each column, or null for a free variable.
    at: []?usize,
    pivots: std.ArrayList(Pivot) = .empty,

    pub fn init(a: Alloc, columns: usize) !System {
        const at = try a.alloc(?usize, columns);
        @memset(at, null);
        return .{ .a = a, .at = at };
    }

    /// Return the signed mismatch if the equation is already determined.
    pub fn insert(s: *System, row: *Row) !f64 {
        while (true) {
            // Substitute in creation order. A pivot only mentions later pivots
            // and free columns, so no column can be reintroduced after use.
            var next: ?usize = null;
            var index: usize = 0;
            for (row.terms.items, 0..) |term, i| {
                const at = s.at[term.column] orelse continue;
                if (next == null or at < next.?) {
                    next = at;
                    index = i;
                }
            }
            const pivot = s.pivots.items[next orelse break].row;
            const removed = row.terms.orderedRemove(index);
            row.rhs -= removed.scale * pivot.rhs;
            for (pivot.terms.items) |term|
                try row.add(s.a, term.column, -removed.scale * term.scale);
        }
        if (row.terms.items.len == 0) return row.rhs;

        // Respect the authored reference order unless the coefficient would
        // amplify rounding errors in a nearly parallel pair of directions.
        var largest: f64 = 0;
        for (row.terms.items) |term| largest = @max(largest, @abs(term.scale));
        var index: usize = 0;
        for (row.terms.items, 0..) |term, i| {
            if (@abs(term.scale) < largest * 1e-6) continue;
            index = i;
            break;
        }
        const selected = row.terms.orderedRemove(index);
        row.rhs /= selected.scale;
        for (row.terms.items) |*term| term.scale /= selected.scale;
        s.at[selected.column] = s.pivots.items.len;
        try s.pivots.append(s.a, .{ .column = selected.column, .row = row.* });
        return 0;
    }

    pub fn answer(s: *const System) ![]f64 {
        const values = try s.a.alloc(f64, s.at.len);
        @memset(values, 0);
        var i = s.pivots.items.len;
        while (i > 0) {
            i -= 1;
            const pivot = s.pivots.items[i];
            var solved = pivot.row.rhs;
            for (pivot.row.terms.items) |term| solved -= term.scale * values[term.column];
            values[pivot.column] = solved;
        }
        return values;
    }
};

test "a late pin reverses a chain, a redundant row agrees, a conflict gives the mismatch" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try System.init(a, 3);
    for (0..2) |i| {
        var row = Row{ .rhs = 2 };
        try row.add(a, i + 1, 1);
        try row.add(a, i, -1);
        try std.testing.expectEqual(0, try s.insert(&row));
    }
    try std.testing.expectEqualSlices(f64, &.{ 0, 2, 4 }, try s.answer());
    var pin = Row{ .rhs = 0 };
    try pin.add(a, 2, 1);
    try std.testing.expectEqual(0, try s.insert(&pin));
    try std.testing.expectEqualSlices(f64, &.{ -4, -2, 0 }, try s.answer());
    for ([_]f64{ 4, 5 }) |distance| {
        var check = Row{ .rhs = distance };
        try check.add(a, 2, 1);
        try check.add(a, 0, -1);
        try std.testing.expectEqual(distance - 4, try s.insert(&check));
    }
}
