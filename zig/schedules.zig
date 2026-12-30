//! All three reports use the resolved assembly and the IFC writer's identity
//! function. Running them in the playground needs no native filesystem or mesh.
const std = @import("std");
const api = @import("assembly.zig");
const guid = @import("components.zig").guid;
const g = @import("geometry.zig");
const eq = @import("value.zig").eq;
const Product = api.Product;
const Text = []const u8;
const Alloc = std.mem.Allocator;
const Writer = std.Io.Writer;

pub const Report = enum { schedule, orders, takeoff };

/// RFC 4180 escaping. Keep author text beginning with a spreadsheet formula
/// marker literal when a schedule is opened directly in a spreadsheet.
fn cell(w: *Writer, value: Text) !void {
    const trimmed = std.mem.trimStart(u8, value, " \t\r\n");
    const guard = trimmed.len > 0 and std.mem.findScalar(u8, "=+-@", trimmed[0]) != null;
    if (!guard and std.mem.findAny(u8, value, ",\"\r\n") == null) return w.writeAll(value);
    try w.writeByte('"');
    if (guard) try w.writeByte('\'');
    var it = std.mem.splitScalar(u8, value, '"');
    try w.writeAll(it.first());
    while (it.next()) |part| {
        try w.writeAll("\"\"");
        try w.writeAll(part);
    }
    try w.writeByte('"');
}

// Suppress roundoff from geometry arithmetic (e.g. 5.3999999999999995).
// Never turn a small nonzero measurement into an apparent zero.
fn number(w: *Writer, x: f64) !void {
    const rounded = @round(x * 1e9) / 1e9;
    try w.print("{d}", .{if (@abs(x - rounded) <= @abs(x) * 1e-14) rounded else x});
}

fn fields(w: *Writer, values: anytype) !void {
    inline for (values, 0..) |item, i| {
        if (i != 0) try w.writeByte(',');
        switch (@TypeOf(item)) {
            ?f64 => if (item) |x| try number(w, x),
            f64 => try number(w, item),
            usize => try w.print("{d}", .{item}),
            else => try cell(w, item),
        }
    }
}

fn mm(metres: ?f64) ?f64 {
    const x = metres orelse return null;
    return @round(x * 100000) / 100;
}

fn role(p: *const Product) Text {
    return p.role.custom orelse p.role.predefined;
}

fn material(p: *const Product) Text {
    if (p.host) |h| {
        if (h.section.layers) |stack| return stack.name;
        if (h.section.material) |mat| return mat.name;
    }
    if (p.definition) |d| if (d.material) |mat| return mat.name;
    return "";
}

fn partOfJoinery(p: *const Product) bool {
    var ancestor = p.parent;
    while (ancestor) |q| : (ancestor = q.parent) if (q.joinery != null) return true;
    return false;
}

const common = "GlobalId,Class,Path,Mark,Type,Building,Storey,Built,Removed,Material";

fn occurrence(a: Alloc, w: *Writer, m: api.Assembly, p: *const Product, identity: Text) !void {
    const id = guid(identity, p.class, p.path);
    const code = if (p.joinery) |j| j.code else if (p.definition) |d| d.code orelse "" else "";
    try fields(w, .{
        &id,
        p.class,
        try p.name(a),
        p.mark(),
        code,
        if (p.building) |b| b.name else "",
        p.level orelse "",
        if (p.built) |i| m.stages[i].name else "",
        if (p.removed) |i| m.stages[i].name else "",
        material(p),
    });
}

fn schedule(a: Alloc, w: *Writer, m: api.Assembly, identity: Text) !void {
    try w.writeAll(common ++ ",Role,Width_mm,Height_mm,Sill_mm,Profile,Length_mm,NominalDiameter_mm,NominalLength_mm,Room,Footprint_m2\r\n");
    for (m.products.items) |p| {
        if (p.opening != null or partOfJoinery(p)) continue;
        try occurrence(a, w, m, p, identity);
        try w.writeByte(',');
        const hole = if (p.fill) |opening| opening.opening else null;
        const def = p.definition;
        const solid = if (def != null and def.?.body.len == 1) def.?.body[0] else null;
        const profile = if (solid) |s| s.section.stock else null;
        const space = eq(p.class, "IfcSpace");
        try fields(w, .{
            role(p),
            if (hole) |h| mm(h.width) else null,
            if (hole) |h| mm(h.height) else null,
            if (hole) |h| mm(p.fill.?.pose.origin[2] - h.host.pose.origin[2]) else null,
            profile orelse "",
            if (profile != null and solid.?.depth > 0) mm(solid.?.depth) else null,
            if (def) |d| mm(d.nominal_diameter) else null,
            if (def) |d| mm(d.nominal_length) else null,
            if (space) try g.label(p.source, "1") else "",
            if (space) @as(?f64, @import("plan.zig").area(p.host.?.ring)) else null,
        });
        try w.writeAll("\r\n");
    }
}

fn orders(w: *Writer, m: api.Assembly) !void {
    try w.writeAll("Class,Type,Role,Width_mm,Height_mm,OrderCount,Existing,Temporary,Demolish\r\n");
    for (m.joinery.values()) |j| {
        var unit: ?*Product = null;
        var counts: std.enums.EnumArray(Product.Status, usize) = .initFill(0);
        for (j.members.items) |q| {
            if (partOfJoinery(q)) continue;
            unit = q;
            counts.getPtr(if (m.stages.len == 0) .NEW else q.stageStatus()).* += 1;
        }
        const p = unit orelse continue;
        const hole = if (p.fill) |opening| opening.opening else null;
        try fields(w, .{
            p.class,
            j.code,
            role(p),
            if (hole) |h| mm(h.width) else null,
            if (hole) |h| mm(h.height) else null,
            counts.get(.NEW),
            counts.get(.EXISTING),
            counts.get(.TEMPORARY),
            counts.get(.DEMOLISH),
        });
        try w.writeAll("\r\n");
    }
}

fn takeoff(a: Alloc, w: *Writer, m: api.Assembly, identity: Text) !void {
    try w.writeAll(common ++ ",Set,Quantity,Value,Unit,Basis,Note\r\n");
    for (m.buildings.items) |b| {
        if (b.quantities.len == 0) continue;
        const id = guid(identity, "building", b.path);
        const path = try @import("diagnostic.zig").displayName(a, b.path);
        for (b.quantities) |q| {
            try fields(w, .{ &id, "IfcBuilding", path, "", "", b.name, "", "", "", "", q.set, q.name, q.value, q.unit(), @tagName(q.basis), "" });
            try w.writeAll("\r\n");
        }
    }
    for (m.products.items) |p| {
        if (p.quantities.len == 0 and p.measurement_warning == null) continue;
        var prefix = Writer.Allocating.init(a);
        try occurrence(a, &prefix.writer, m, p, identity);
        for (p.quantities) |q| {
            try w.writeAll(prefix.written());
            try w.writeByte(',');
            try fields(w, .{ q.set, q.name, q.value, q.unit(), @tagName(q.basis), "" });
            try w.writeAll("\r\n");
        }
        if (p.measurement_warning) |why| {
            try w.writeAll(prefix.written());
            try w.writeAll(",,,,,unavailable,");
            try cell(w, why);
            try w.writeAll("\r\n");
        }
    }
}

pub fn csv(a: Alloc, report: Report, m: api.Assembly, identity: Text) !Text {
    var out = Writer.Allocating.init(a);
    switch (report) {
        .schedule => try schedule(a, &out.writer, m, identity),
        .orders => try orders(&out.writer, m),
        .takeoff => try takeoff(a, &out.writer, m, identity),
    }
    return out.written();
}

test "CSV quotes labels with delimiters, line breaks, quotes or formula markers" {
    var out = Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    try fields(&out.writer, .{ "Front, \"west\"", "x\ny", "  =2+2", @as(?f64, null), mm(0.0125) });
    try std.testing.expectEqualStrings("\"Front, \"\"west\"\"\",\"x\ny\",\"'  =2+2\",,12.5", out.written());
}
