//! Declare, measure, serialize and read back quantity sets through the SDK.
const std = @import("std");
const eval = @import("eval.zig");
const asm_api = @import("assembly.zig");
const ifc = @import("slopifc");
const author = @import("components.zig").author;
const Row = @import("quantities.zig").Row;
const expect = std.testing.expect;
const eq = @import("value.zig").eq;
const Alloc = std.mem.Allocator;
const Text = []const u8;

fn read(a: Alloc, src: Text, d: *eval.Diagnostic) !@import("value.zig").Value {
    const entry = "takeoff.slopifc";
    return eval.evaluateWithOverlays(a, std.testing.io, entry, d, &.{.{ .path = entry, .source = src }});
}
fn find(rows: []const Row, name: Text) ?Row {
    for (rows) |r| if (eq(r.name, name)) return r;
    return null;
}
fn checkValue(rows: []const Row, name: Text, expected: f64) !void {
    const row = find(rows, name) orelse return error.MissingQuantity;
    try std.testing.expectApproxEqAbs(expected, row.value, 1e-10);
}

const sample =
    \\g = level("G",0m)
    \\w = wall((0m,0m),(6m,0m),300mm,from:g,to:g+3m)
    \\s = slab(rect(6m,4m),200mm,top:g)
    \\
;
test "declared and measured quantities share a single set and retain their basis through IFC" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: eval.Diagnostic = .{};
    const raw = try read(a, sample ++
        \\front = w |> host({door: opening(1m,2m) |> at(2m)})
        \\  |> quantities("Order",{Cubes: 3})
        \\  |> quantities("Qto_WallBaseQuantities",{Length: 5900mm})
        \\  |> quantities("Order",{Area: 2m*3m, Allowance: 0.25m3})
        \\assemble(front:front) |> building("A") |> quantities("Contract",{Units: 1})
    , &d);
    const m = try asm_api.resolve(a, raw);
    try checkValue(m.buildings.items[0].quantities, "Units", 1);
    const rows = m.products.items[0].quantities;
    try expect(find(rows, "Units") == null);
    try checkValue(rows, "GrossVolume", 5.4);
    try checkValue(rows, "NetVolume", 4.8);
    try checkValue(rows, "NetSideArea", 16);
    try checkValue(rows, "Length", 5.9);
    try checkValue(rows, "Area", 6);
    try expect(m.products.items[1].quantities.len == 0);
    const file = try author(a, raw, "Job", "Job");
    defer file.close();
    const saved = try ifc.Model.openBytes(a, try file.bytes());
    defer saved.close();
    const sets = try saved.read(struct { Name: Text, Quantities: []const u64 }, try saved.ofType("IfcElementQuantity"));
    try std.testing.expectEqual(3, sets.len);
    for (sets) |set| {
        const expected: usize = if (eq(set.Name, "Order")) 3 else if (eq(set.Name, "Contract")) 1 else 8;
        try std.testing.expectEqual(expected, set.Quantities.len);
    }
    try std.testing.expectEqual(2, (try saved.ofType("IfcQuantityCount")).len);
    const lengths = try saved.read(struct { Name: Text, Description: Text, LengthValue: f64 }, try saved.ofType("IfcQuantityLength"));
    try std.testing.expectEqual(3, lengths.len);
    for (lengths) |l| if (eq(l.Name, "Length")) {
        try std.testing.expectApproxEqAbs(5.9, l.LengthValue, 1e-10);
        try std.testing.expectEqualStrings("declared", l.Description);
    } else try std.testing.expectEqualStrings("measured", l.Description);
}

test "cut geometry is measured only when supported and touching voids are never counted twice" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: eval.Diagnostic = .{};
    const m = try asm_api.resolve(a, try read(a, sample ++
        \\hole = rect(1m,1m) |> move(1m,1m)
        \\assemble(
        \\  wallFace: w |> host({round: opening(circle(1m)) |> at(2m)}),
        \\  deck: s |> cut({riser: hole}) |> place((3m,1m),turn:30deg),
        \\  edge: s |> cut({notch: rect(1m,1m)}),
        \\  twoCuts: s |> cut({a:hole,b:hole |> move(500mm,0m)}),
        \\  office: space(rect(3m,4m),"Office",from:g,to:g+3m)
        \\)
    , &d));
    const p = m.products.items;
    try checkValue(p[0].quantities, "NetSideArea", 18 - std.math.pi / 4.0);
    try checkValue(p[1].quantities, "NetArea", 23);
    try checkValue(p[1].quantities, "NetVolume", 4.6);
    for (p[2..4]) |uncertain| {
        try expect(uncertain.measurement_warning != null);
        try expect(find(uncertain.quantities, "NetVolume") == null);
        try checkValue(uncertain.quantities, "GrossVolume", 4.8);
    }
    try checkValue(p[4].quantities, "NetFloorArea", 12);
}

test "outside-referenced walls use the joined footprint, counting each corner just once" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: eval.Diagnostic = .{};
    const m = try asm_api.resolve(a, try read(a, sample ++
        \\shell = walls(rect(4m,3m),200mm,from:g,to:g+3m,line: :outside)
        \\assemble(shell:shell)
    , &d));
    var total: f64 = 0;
    for (m.products.items) |p| total += (find(p.quantities, "GrossVolume") orelse return error.MissingQuantity).value;
    try std.testing.expectApproxEqAbs((4 * 3 - 3.6 * 2.6) * 3, total, 1e-10);
    try checkValue(m.products.items[0].quantities, "Length", 3.8);
}

test "a side-extruded slab has volume but no inferred thickness or floor area" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var d: eval.Diagnostic = .{};
    const a = arena.allocator();
    const m = try asm_api.resolve(a, try read(a,
        \\assemble(
        \\  vertical: part(kind: :slab, body: extrude(rectangle(200mm,4m), 6m)),
        \\  side: part(kind: :slab, body: sweep(rectangle(4m,200mm), line((0m,0m,0m),(6m,0m,0m)), x: :y)))
    , &d));
    try checkValue(m.products.items[0].quantities, "GrossArea", 0.8);
    const side = m.products.items[1];
    try expect(side.measurement_warning != null);
    for ([_]Text{ "GrossArea", "NetArea", "Depth" }) |name| try expect(find(side.quantities, name) == null);
    try checkValue(side.quantities, "GrossVolume", 4.8);
    try checkValue(side.quantities, "NetVolume", 4.8);
}

test "reject duplicate, mistyped and ambiguous quantities on check" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad = [_][2]Text{
        .{ "quantities(\"Order\",{Number:1.5})", "counts must be whole" },
        .{ "quantities(\"Order\",{Waste: -1m3})", "nonnegative" },
        .{ "quantities(\"Qto_WallBaseQuantities\",{NetVolume:5m2})", "expects volume" },
        .{ "properties(\"Qto_WallBaseQuantities\",{NetVolume:5})", "use quantities" },
        .{ "quantities(\"A\",{Length:1m}) |> quantities(\"A\",{Length:2m})", "already declared" },
        .{ "quantities(\"A\",{Length:1m}) |> properties(\"A\",{Other:2})", "already a quantity set" },
        .{ "properties(\"A\",{Other:2}) |> quantities(\"A\",{Length:1m})", "already a property set" },
    };
    for (bad) |row| {
        var diag: eval.Diagnostic = .{};
        const raw = try read(a, try std.mem.concat(a, u8, &.{ sample, "w |> ", row[0] }), &diag);
        try std.testing.expectError(error.InvalidGeometry, asm_api.resolveWith(a, raw, &diag, null));
        try expect(std.mem.find(u8, diag.message, row[1]) != null);
    }
}
