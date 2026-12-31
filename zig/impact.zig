//! A comparison between two resolved designs. Keep the IFC evidence and the
//! differences in the issued reports separate. Group only comparable quantities.
const std = @import("std");
const comparison = @import("compare.zig");
const reports = @import("schedules.zig");
const Design = @import("design.zig").Design;
const eq = @import("value.zig").eq;
const Text = []const u8;
const Alloc = std.mem.Allocator;
const Row = reports.Row;
const Report = reports.Report;
const Field = struct { name: Text, before: ?Text, after: ?Text };
const Delta = struct {
    guid: ?Text,
    label: Text,
    class: Text,
    status: enum { added, removed, changed },
    fields: []const Field,
};
const Basis = enum { measured, declared };
const Metric = struct {
    label: Text,
    unit: Text,
    basis: ?Basis = null,
    before: ?f64,
    after: ?f64,
    partial: bool = false,
};
pub const Impact = struct {
    from: Text,
    to: Text,
    identity: Text,
    incomplete: ?Text,
    evidence: comparison.Evidence,
    schedule: []const Delta,
    orders: []const Delta,
    takeoff: []const Delta,
    totals: []const Metric,
    unavailable: [2]usize = .{ 0, 0 },
    without_net_volume: [2]usize = .{ 0, 0 },

    pub fn text(self: Impact, w: *std.Io.Writer) !void {
        try w.print("{s} -> {s}\n{s} IFC comparison · {d} affected IFC products\n", .{ self.from, self.to, if (self.incomplete == null) "complete" else "partial", self.evidence.products.len });
        for (self.totals) |m| {
            try w.writeAll(m.label);
            if (m.basis) |basis| try w.print(" ({s})", .{@tagName(basis)});
            try w.writeByte('\t');
            if (m.before) |x| try w.print("{d}", .{x}) else try w.writeAll("unknown");
            try w.writeAll(" -> ");
            if (m.after) |x| try w.print("{d}", .{x}) else try w.writeAll("unknown");
            try w.print(" {s}{s}\n", .{ m.unit, if (m.partial) " (partial)" else "" });
        }
        if (self.without_net_volume[0] + self.without_net_volume[1] > 0)
            try w.print("scheduled products with material but no recognized net volume\t{d} -> {d} items\n", .{ self.without_net_volume[0], self.without_net_volume[1] });
        if (self.unavailable[0] + self.unavailable[1] > 0)
            try w.print("unavailable measurements\t{d} -> {d} · check takeoff notes\n", .{ self.unavailable[0], self.unavailable[1] });
        inline for (comptime std.meta.tags(Report)) |report| {
            const rows = @field(self, @tagName(report));
            try w.print("{s}\t{d} changed rows\n", .{ @tagName(report), rows.len });
            for (rows) |row| {
                try w.print("  {s} {s}", .{ @tagName(row.status), row.label });
                for (row.fields) |field| try w.print("\t{s} {s} -> {s}", .{ field.name, field.before orelse "-", field.after orelse "-" });
                try w.writeByte('\n');
            }
        }
        for (self.evidence.products) |p| try w.print("{s}\t{s}\t{s}\t{s}\t{s}\n", .{ @tagName(p.status), p.guid, p.class, p.name, p.reasons });
        try w.writeAll(self.evidence.details);
    }
};

// Use the column names used for CSV export, including units and status.
fn index(comptime report: Report, comptime name: Text) usize {
    return comptime blk: {
        @setEvalBranchQuota(10000);
        var it = std.mem.splitScalar(u8, reports.header(report), ',');
        var i: usize = 0;
        while (it.next()) |field| : (i += 1) if (eq(field, name)) break :blk i;
        @compileError("unknown report column " ++ name);
    };
}
fn key(a: Alloc, comptime report: Report, row: Row) !Text {
    return switch (report) {
        .schedule => row[0],
        .orders => std.json.Stringify.valueAlloc(a, .{ row[0], row[1] }, .{}),
        .takeoff => std.json.Stringify.valueAlloc(a, .{ row[0], row[index(.takeoff, "Set")], row[index(.takeoff, "Quantity")] }, .{}),
    };
}

fn addChange(a: Alloc, comptime report: Report, rows: *std.ArrayList(Delta), before: ?Row, after: ?Row) !void {
    const row = after orelse before.?;
    var fields: std.ArrayList(Field) = .empty;
    var columns = std.mem.splitScalar(u8, reports.header(report), ',');
    for (0..row.len) |i| {
        const name = columns.next().?;
        const l = if (before) |b| b[i] else "";
        const r = if (after) |b| b[i] else "";
        if (eq(l, r) or eq(name, "GlobalId")) continue;
        try fields.append(a, .{ .name = name, .before = if (before == null) null else l, .after = if (after == null) null else r });
    }
    if (fields.items.len == 0) return;
    const label = switch (report) {
        .schedule => row[index(.schedule, "Path")],
        .orders => row[index(.orders, "Type")],
        .takeoff => try std.fmt.allocPrint(a, "{s} · {s} {s}", .{ row[index(.takeoff, "Path")], row[index(.takeoff, "Set")], row[index(.takeoff, "Quantity")] }),
    };
    try rows.append(a, .{ .guid = if (report == .orders) null else row[0], .class = row[index(report, "Class")], .label = label, .status = if (before == null) .added else if (after == null) .removed else .changed, .fields = fields.items });
}
const Table = std.StringArrayHashMapUnmanaged(Row);
fn difference(a: Alloc, comptime report: Report, tables: [2]Table) ![]const Delta {
    var changes: std.ArrayList(Delta) = .empty;
    for (tables[0].keys(), tables[0].values()) |id, row| try addChange(a, report, &changes, row, tables[1].get(id));
    for (tables[1].keys(), tables[1].values()) |id, row| if (!tables[0].contains(id)) try addChange(a, report, &changes, null, row);
    return changes.items;
}

fn tablesFor(a: Alloc, comptime report: Report, old: Design, new: Design, identity: Text) ![2]Table {
    var tables = [2]Table{ .empty, .empty };
    for ([_]Design{ old, new }, 0..) |d, i| {
        const rows = try reports.table(a, report, d.assembly, identity);
        for (rows) |row| {
            const entry = try tables[i].getOrPut(a, try key(a, report, row));
            if (entry.found_existing) return error.AmbiguousReportRow;
            entry.value_ptr.* = row;
        }
    }
    return tables;
}

const Volume = struct {
    count: usize = 0,
    sum: f64 = 0,

    fn subtotal(self: Volume, products: usize) ?f64 {
        // Zero is valid for an absent group or an actual zero quantity.
        if (self.count == 0 and products != 0) return null;
        return reports.roundedNumber(self.sum);
    }
};
const Group = struct {
    products: usize = 0,
    measured: Volume = .{},
    declared: Volume = .{},
};

fn summarize(a: Alloc, result: *Impact, schedule: [2]Table, orders: [2]Table, takeoff: [2]Table) !void {
    var groups: std.StringArrayHashMapUnmanaged([2]Group) = .empty;
    var scheduled = [2]f64{ 0, 0 };
    var area = [2]f64{ 0, 0 };
    var order = [2]f64{ 0, 0 };
    var existing = [2]f64{ 0, 0 };
    for (0..2) |i| {
        for (orders[i].values()) |row| {
            order[i] += try std.fmt.parseFloat(f64, row[index(.orders, "OrderCount")]);
            existing[i] += try std.fmt.parseFloat(f64, row[index(.orders, "Existing")]);
        }

        // Index only recognized net volumes and explicit warnings. A null
        // entry means a warning without a volume. A warning about another
        // measurement must never overwrite an available volume.
        var by_id: std.StringHashMapUnmanaged(?Row) = .empty;
        for (takeoff[i].values()) |row| {
            if (row[index(.takeoff, "Removed")].len != 0) continue;
            if (eq(row[index(.takeoff, "Basis")], "unavailable")) {
                result.unavailable[i] += 1;
                const entry = try by_id.getOrPut(a, row[0]);
                if (!entry.found_existing) entry.value_ptr.* = null;
                continue;
            }
            if (!eq(row[index(.takeoff, "Quantity")], "NetVolume") or !eq(row[index(.takeoff, "Unit")], "m3")) continue;
            const class = row[index(.takeoff, "Class")];
            const set = if (eq(class, "IfcBuildingElementProxy"))
                "Qto_BuildingElementProxyQuantities"
            else
                try std.fmt.allocPrint(a, "Qto_{s}BaseQuantities", .{class["Ifc".len..]});
            if (eq(row[index(.takeoff, "Set")], set)) try by_id.put(a, row[0], row);
        }
        for (schedule[i].values()) |row| {
            if (row[index(.schedule, "Removed")].len != 0) continue;
            scheduled[i] += 1;
            const footprint = row[index(.schedule, "Footprint_m2")];
            if (footprint.len != 0) area[i] += try std.fmt.parseFloat(f64, footprint);
            const material = row[index(.schedule, "Material")];
            const class = row[index(.schedule, "Class")];
            if (material.len == 0 or eq(class, "IfcSpace")) continue;
            const label = try std.fmt.allocPrint(a, "{s} · {s} net", .{ material, class });
            const entry = try groups.getOrPut(a, label);
            if (!entry.found_existing) entry.value_ptr.* = .{ .{}, .{} };
            const group = &entry.value_ptr[i];
            group.products += 1;
            const quantity = by_id.get(row[0]) orelse {
                result.without_net_volume[i] += 1;
                continue;
            };
            const net = quantity orelse continue;
            const volume = if (eq(net[index(.takeoff, "Basis")], "declared")) &group.declared else &group.measured;
            volume.count += 1;
            volume.sum += try std.fmt.parseFloat(f64, net[index(.takeoff, "Value")]);
        }
    }
    var totals: std.ArrayList(Metric) = .empty;
    try totals.append(a, .{ .label = "Scheduled products", .unit = "items", .before = scheduled[0], .after = scheduled[1] });
    if (area[0] + area[1] > 0)
        try totals.append(a, .{ .label = "Drawn room area", .unit = "m2", .before = reports.roundedNumber(area[0]), .after = reports.roundedNumber(area[1]) });
    if (orders[0].count() + orders[1].count() > 0)
        try totals.append(a, .{ .label = "Doors and windows to order", .unit = "units", .before = order[0], .after = order[1] });
    if (existing[0] + existing[1] > 0)
        try totals.append(a, .{ .label = "Existing doors and windows", .unit = "units", .before = existing[0], .after = existing[1] });
    for (groups.keys(), groups.values()) |label, sides| {
        inline for (comptime std.meta.tags(Basis)) |basis| {
            const left = @field(sides[0], @tagName(basis));
            const right = @field(sides[1], @tagName(basis));
            if (left.count + right.count > 0) try totals.append(a, .{
                .label = label,
                .basis = basis,
                .unit = "m3",
                .before = left.subtotal(sides[0].products),
                .after = right.subtotal(sides[1].products),
                .partial = left.count < sides[0].products or right.count < sides[1].products,
            });
        }
    }
    result.totals = totals.items;
}

pub fn evaluate(a: Alloc, old: Design, new: Design, title: Text, identity: Text, from: Text, to: Text) !Impact {
    const before = try old.author(a, title, identity);
    defer before.close();
    const after = try new.author(a, title, identity);
    defer after.close();
    var detail = std.Io.Writer.Allocating.init(a);
    var evidence: comparison.Evidence = .{};
    const incomplete = try comparison.collect(a, &detail.writer, before, after, &evidence);
    evidence.details = detail.written();
    const schedule = try tablesFor(a, .schedule, old, new, identity);
    const orders = try tablesFor(a, .orders, old, new, identity);
    const takeoff = try tablesFor(a, .takeoff, old, new, identity);
    var result: Impact = .{
        .from = from,
        .to = to,
        .identity = identity,
        .incomplete = incomplete,
        .evidence = evidence,
        .schedule = try difference(a, .schedule, schedule),
        .orders = try difference(a, .orders, orders),
        .takeoff = try difference(a, .takeoff, takeoff),
        .totals = &.{},
    };
    try summarize(a, &result, schedule, orders, takeoff);
    return result;
}
