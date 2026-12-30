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
const Metric = struct {
    label: Text,
    unit: Text,
    before: f64 = 0,
    after: f64 = 0,
    partial: bool = false,
};
const Metrics = std.StringArrayHashMapUnmanaged(Metric);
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
    unavailable: [2]usize,

    pub fn text(self: Impact, w: *std.Io.Writer) !void {
        try w.print("{s} -> {s}\n{s} comparison · {d} affected IFC products\n", .{ self.from, self.to, if (self.incomplete == null) "complete" else "partial", self.evidence.products.len });
        for (self.totals) |m| try w.print("{s}\t{d} -> {d} {s}{s}\n", .{ m.label, m.before, m.after, m.unit, if (m.partial) " (partial)" else "" });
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

fn total(a: Alloc, metrics: *Metrics, label: Text, unit: Text, value: f64, side: usize) !void {
    const entry = try metrics.getOrPut(a, label);
    if (!entry.found_existing) entry.value_ptr.* = .{ .label = label, .unit = unit };
    if (side == 0) entry.value_ptr.before += value else entry.value_ptr.after += value;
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
    var metrics: Metrics = .empty;
    var gaps = [2]std.StringHashMapUnmanaged(void){ .empty, .empty };
    var result: Impact = .{ .from = from, .to = to, .identity = identity, .incomplete = incomplete, .evidence = evidence, .schedule = &.{}, .orders = &.{}, .takeoff = &.{}, .totals = &.{}, .unavailable = .{ 0, 0 } };
    inline for (comptime std.meta.tags(Report)) |report| {
        var tables = [2]Table{ .empty, .empty };
        for ([_]Design{ old, new }, 0..) |d, i| {
            const rows = try reports.table(a, report, d.assembly, identity);
            for (rows) |row| {
                const entry = try tables[i].getOrPut(a, try key(a, report, row));
                if (entry.found_existing) return error.AmbiguousReportRow;
                entry.value_ptr.* = row;
                if (report == .orders) {
                    try total(a, &metrics, "Doors and windows to order", "units", try std.fmt.parseFloat(f64, row[index(.orders, "OrderCount")]), i);
                    continue;
                }
                if (row[index(report, "Removed")].len != 0) continue;
                if (report == .schedule) {
                    try total(a, &metrics, "Scheduled products", "items", 1, i);
                    const area = row[index(.schedule, "Footprint_m2")];
                    if (area.len != 0) try total(a, &metrics, "Drawn room area", "m2", try std.fmt.parseFloat(f64, area), i);
                } else {
                    const basis = row[index(.takeoff, "Basis")];
                    const missing = eq(basis, "unavailable");
                    if (missing) result.unavailable[i] += 1;
                    if (eq(row[1], "IfcSpace")) continue;
                    if (!missing and (!eq(basis, "measured") or !eq(row[index(.takeoff, "Quantity")], "NetVolume") or !eq(row[index(.takeoff, "Unit")], "m3"))) continue;
                    const material = row[index(.takeoff, "Material")];
                    if (material.len == 0) continue;
                    const label = try std.fmt.allocPrint(a, "{s} · {s} net", .{ material, row[1] });
                    if (missing) {
                        try gaps[i].put(a, label, {});
                        continue;
                    }
                    try total(a, &metrics, label, "m3", try std.fmt.parseFloat(f64, row[index(.takeoff, "Value")]), i);
                }
            }
        }
        @field(result, @tagName(report)) = try difference(a, report, tables);
    }
    var totals: std.ArrayList(Metric) = .empty;
    for (metrics.values()) |m| {
        // A group with only unmeasurable products on one side has no
        // defensible zero. Keep the per-product notes and omit that total.
        if ((m.before == 0 and gaps[0].contains(m.label)) or (m.after == 0 and gaps[1].contains(m.label))) continue;
        try totals.append(a, .{
            .label = m.label,
            .unit = m.unit,
            .before = reports.roundedNumber(m.before),
            .after = reports.roundedNumber(m.after),
            .partial = gaps[0].contains(m.label) or gaps[1].contains(m.label),
        });
    }
    result.totals = totals.items;
    return result;
}
