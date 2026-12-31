//! A product page is only one projection of a revision. The summary sets the
//! coverage, and the detailed entries also contain changes outside products.
const std = @import("std");
const ifc = @import("slopifc");
const Alloc = std.mem.Allocator;
const Text = []const u8;
const Writer = std.Io.Writer;
const eq = @import("value.zig").eq;

const Endpoint = struct { schema: Text };
const Summary = struct {
    status: Text,
    endpoints: struct { from: Endpoint, to: Endpoint },
    counts: struct { issues_dropped: usize },
    coverage: struct {
        attributes: Coverage,
        relationships: Coverage,
        properties: Coverage,
        representation: Coverage,
        placement: Coverage,
    },

    const Coverage = struct { state: Text, reason: ?Text };
};
const Side = struct {
    id: u64,
    type: Text,
    guid: ?Text,
};
const Product = struct {
    status: enum { added, removed, changed, unresolved },
    from: ?Side,
    to: ?Side,
    categories: []const Text,
    unresolved: []const Text,
};
const Entry = struct {
    kind: Text,
    from: ?Side,
    to: ?Side,
    products: []const usize,
    attribute: ?struct { name: Text } = null,
    path: []const struct { type: Text = "", attribute: ?usize = null } = &.{},
    before: ?Preview,
    after: ?Preview,
    detail: Text = "",

    const Preview = struct { step: Text, truncated: bool };
};

fn parse(comptime T: type, a: Alloc, text: Text) !T {
    return std.json.parseFromSliceLeaky(T, a, text, .{ .ignore_unknown_fields = true });
}

pub const Change = struct {
    status: @FieldType(Product, "status"),
    name: Text,
    class: Text,
    guid: Text,
    reasons: Text,

    fn less(_: void, x: Change, y: Change) bool {
        if (eq(x.name, y.name)) return std.mem.lessThan(u8, x.guid, y.guid);
        return std.mem.lessThan(u8, x.name, y.name);
    }
};
// Index the new side by STEP id. GlobalIds may be missing or ambiguous.
// Fold additional evidence into a single line for each affected product.
const Changes = struct {
    items: std.ArrayList(Change) = .empty,
    current: std.AutoHashMapUnmanaged(u64, usize) = .empty,

    fn add(self: *Changes, model: ifc.Model, id: u64, current: bool, change: Change) !void {
        if (current) try self.current.put(model.arena, id, self.items.items.len);
        try self.items.append(model.arena, change);
    }

    fn annotate(self: *Changes, model: ifc.Model, id: u64, reason: Text) !void {
        if (self.current.get(id)) |index| {
            const row = &self.items.items[index];
            row.reasons = if (row.reasons.len == 0) reason else try std.fmt.allocPrint(model.arena, "{s}, {s}", .{ row.reasons, reason });
            return;
        }
        try self.add(model, id, true, .{
            .status = .changed,
            .name = model.get(.text, id, "Name") catch "",
            .class = try model.typeName(id),
            .guid = try model.get(.text, id, "GlobalId"),
            .reasons = reason,
        });
    }
};

pub const Evidence = struct {
    products: []const Change = &.{},
    unchanged: ?usize = null,
    details: Text = "",
};
pub fn collect(a: Alloc, w: *Writer, from: ifc.Model, to: ifc.Model, evidence: ?*Evidence) !?Text {
    return (try compare(a, w, from, to, evidence)).incomplete;
}

pub const Outcome = struct {
    incomplete: ?Text,
    disjoint_products: bool = false,
};

/// Write usable evidence even on a partial result. Only complete comparisons
/// can establish that both product sets are nonempty and share no GlobalIds.
pub fn compare(a: Alloc, w: *Writer, from: ifc.Model, to: ifc.Model, evidence: ?*Evidence) !Outcome {
    const report = try ifc.compare(from, to);
    defer report.release();
    const summary = try parse(Summary, a, report.summary);
    const old = summary.endpoints.from.schema;
    const new = summary.endpoints.to.schema;
    if (eq(summary.status, "schema_mismatch")) return .{ .incomplete = try std.fmt.allocPrint(a, "schema_mismatch: cannot compare {s} with {s}", .{ old, new }) };

    var complete = eq(summary.status, "complete");
    inline for (comptime std.meta.fieldNames(@TypeOf(summary.coverage))) |name| {
        const coverage = @field(summary.coverage, name);
        if (!eq(coverage.state, "complete")) {
            complete = false;
            try w.print("coverage\t{s}\t{s}\t{s}\n", .{ name, coverage.state, coverage.reason orelse "" });
        }
    }
    if (summary.counts.issues_dropped > 0) {
        complete = false;
        try w.print("{d} comparison issues omitted by engine limit\n", .{summary.counts.issues_dropped});
    }

    var changes: Changes = .{};
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    var products = report.pages(.products);
    while (try products.next()) |page| {
        defer page.release();
        defer _ = scratch.reset(.retain_capacity);
        const parsed = try parse(struct { rows: []const Product }, scratch.allocator(), try page.bytes());
        for (parsed.rows) |row| {
            const side = row.to orelse row.from orelse return error.InvalidComparison;
            const model = if (row.to != null) to else from;
            var categories = try std.mem.join(a, ", ", row.categories);
            if (row.from != null and row.to != null and !eq(row.from.?.type, row.to.?.type)) {
                categories = try std.fmt.allocPrint(a, "type_changed {s} -> {s}{s}{s}", .{
                    row.from.?.type, row.to.?.type, if (categories.len == 0) @as(Text, "") else ", ", categories,
                });
            }
            if (row.unresolved.len != 0 or row.status == .unresolved) complete = false;
            try changes.add(model, side.id, row.to != null, .{
                .status = row.status,
                .guid = try a.dupe(u8, side.guid orelse "?"),
                .name = model.get(.text, side.id, "Name") catch "",
                .class = try a.dupe(u8, side.type),
                .reasons = if (row.unresolved.len == 0) categories else try std.fmt.allocPrint(a, "{s} ({s}, #{d}, unresolved: {s})", .{ categories, if (row.to == null) "old" else "new", side.id, try std.mem.join(a, ", ", row.unresolved) }),
            });
        }
    }

    var survey_text = Writer.Allocating.init(a);
    const mapped = if (complete) try survey(a, &survey_text.writer, from, to, old) else null;
    var entries = report.pages(.entries);
    var assignments = false;
    var materialChanges = false;
    var materials: Ids = .empty;
    var relabelled: std.AutoHashMapUnmanaged(u64, Text) = .empty;
    var totals: std.StringArrayHashMapUnmanaged([2]usize) = .empty;
    while (try entries.next()) |page| {
        defer page.release();
        defer _ = scratch.reset(.retain_capacity);
        const parsed = try parse(struct { rows: []const Entry }, scratch.allocator(), try page.bytes());
        for (parsed.rows) |row| {
            const side = row.to orelse row.from;
            const class = if (side) |s| s.type else "model";
            for ([_]?Side{ row.from, row.to }) |endpoint| if (endpoint) |s| {
                if (eq(s.type, "IFCRELASSIGNSTOPRODUCT") or eq(s.type, "IFCRELASSIGNSTOPROCESS")) assignments = true;
            };
            const material = eq(class, "IFCRELASSOCIATESMATERIAL") or (row.from != null and eq(row.from.?.type, "IFCRELASSOCIATESMATERIAL"));
            if (material) materialChanges = true;
            // The engine can match equivalent associations despite a new
            // GUID. Keep that pairing when comparing membership as well.
            if (material and eq(row.kind, "identity_changed") and row.from != null and row.to != null) {
                if (row.from.?.guid) |old_guid| try relabelled.put(a, row.to.?.id, try a.dupe(u8, old_guid));
            }
            const valueChange = material and row.to != null and row.attribute != null and eq(row.attribute.?.name, "RelatingMaterial");
            if (valueChange) try materials.put(a, row.to.?.id, {});
            if (row.products.len != 0 and !valueChange) continue;
            if (mapped) |fields| {
                if (eq(class, "IFCPROJECT") and fields.covers(row)) continue;
            }
            // A new assembly can add hundreds of ancillary relationships.
            // Group additions and removals without losing value changes.
            if (eq(row.kind, "added") or eq(row.kind, "removed")) {
                const slot = try totals.getOrPut(a, class);
                if (!slot.found_existing) {
                    slot.key_ptr.* = try a.dupe(u8, class);
                    slot.value_ptr.* = .{ 0, 0 };
                }
                slot.value_ptr[@intFromBool(eq(row.kind, "removed"))] += 1;
                continue;
            }
            try w.print("detail\t{s}\t{s}\t{s}", .{ row.kind, class, if (side) |s| s.guid orelse "?" else "-" });
            if (row.attribute) |attr| try w.print("\t{s}", .{attr.name});
            if (row.before != null or row.after != null) {
                for ([_]?Entry.Preview{ row.before, row.after }, 0..) |item, i| {
                    try w.writeAll(if (i == 0) "\t" else " -> ");
                    if (item) |v| {
                        try w.writeAll(v.step);
                        if (v.truncated) try w.writeAll("...");
                    } else try w.writeAll("-");
                }
            }
            if (row.detail.len > 0) try w.print("\t{s}", .{row.detail});
            try w.writeByte('\n');
        }
    }
    for (totals.keys(), totals.values()) |class, pair| try w.print("detail\t{s}\t{d} added, {d} removed\n", .{ class, pair[0], pair[1] });
    const ids = try to.ofType("IfcProduct");
    if (complete and assignments) try stages(a, &changes, from, to, ids);
    if (complete and materialChanges) try inherited(&changes, from, to, ids, materials, relabelled);
    if (complete) {
        try w.writeAll(survey_text.written());
        complete = mapped != null;
    } else try w.writeAll("survey\tunchecked\tpartial comparison\n");

    // A GUID can change class across the IfcProduct boundary. Only current
    // products that actually have a change row leave the unchanged total.
    var unchanged: usize = 0;
    for (ids) |id| if (!changes.current.contains(id)) {
        unchanged += 1;
    };
    std.mem.sort(Change, changes.items.items, {}, Change.less);
    var counts: std.enums.EnumArray(@FieldType(Product, "status"), usize) = .initFill(0);
    for (changes.items.items) |row| {
        counts.getPtr(row.status).* += 1;
        if (evidence == null) try w.print("{s}\t{s}\t{s}\t{s}\t{s}\n", .{ @tagName(row.status), row.guid, row.class, row.name, row.reasons });
    }
    const outcome = Outcome{
        .incomplete = if (complete) null else "partial comparison: some changes could not be determined",
        .disjoint_products = complete and unchanged == 0 and counts.get(.changed) == 0 and counts.get(.added) > 0 and counts.get(.removed) > 0,
    };
    if (evidence) |out| {
        out.products = changes.items.items;
        if (complete) out.unchanged = unchanged;
        return outcome;
    }
    try w.print("comparison {s} ({s} -> {s})\n", .{ if (complete) "complete" else "partial", old, new });
    try w.print("{d} added, {d} removed, {d} changed, ", .{ counts.get(.added), counts.get(.removed), counts.get(.changed) });
    if (!complete) {
        try w.print("{d} unresolved products\n", .{counts.get(.unresolved)});
    } else try w.print("{d} unchanged\n", .{unchanged});
    return outcome;
}

const Ids = std.AutoHashMapUnmanaged(u64, void);

// Compare relationship membership by GlobalId, never by STEP number or
// display text. Keep the task label for the explanation only.
const Link = struct {
    role: Text,
    guid: Text,
    name: Text = "",
    edited: bool = false,

    fn less(_: void, x: Link, y: Link) bool {
        if (eq(x.role, y.role)) return std.mem.lessThan(u8, x.guid, y.guid);
        return std.mem.lessThan(u8, x.role, y.role);
    }

    fn changed(left: []const Link, right: []const Link) bool {
        if (left.len != right.len) return true;
        for (left, right) |x, y| {
            if (y.edited or !eq(x.role, y.role) or !eq(x.guid, y.guid)) return true;
        }
        return false;
    }

    fn describe(a: Alloc, list: []const Link) !Text {
        if (list.len == 0) return "-";
        var out = Writer.Allocating.init(a);
        for (list, 0..) |item, i| {
            if (i > 0) try out.writer.writeAll(", ");
            try out.writer.print("{s} {s} [{s}]", .{ item.role, item.name, item.guid });
        }
        return out.written();
    }
};

const Links = struct {
    by_id: std.AutoHashMapUnmanaged(u64, std.ArrayList(Link)) = .empty,
    const ByGuid = std.StringHashMapUnmanaged([]const Link);

    fn add(self: *Links, a: Alloc, id: u64, link: Link) !void {
        const entry = try self.by_id.getOrPut(a, id);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.append(a, link);
    }

    fn products(self: Links, model: ifc.Model, ids: []const u64) !ByGuid {
        var result: ByGuid = .empty;
        if (self.by_id.count() == 0) return result;
        for (ids, try model.read(struct { GlobalId: Text }, ids)) |id, row| {
            const list = self.by_id.get(id) orelse continue;
            std.mem.sort(Link, list.items, {}, Link.less);
            try result.put(model.arena, row.GlobalId, list.items);
        }
        return result;
    }
};

// #444: SDKs predating occurrence attribution expose type-level changes
// only on the association. Inspect both issues for removals and retargeting.
fn inheritedLinks(model: ifc.Model, ids: []const u64, edited: Ids, relabelled: std.AutoHashMapUnmanaged(u64, Text)) !Links.ByGuid {
    const a = model.arena;
    const links = try model.ofType("IfcRelAssociatesMaterial");
    const rows = try model.read(struct { GlobalId: Text, RelatedObjects: []const u64 }, links);
    var direct: Links = .{};
    for (links, rows) |id, row| for (row.RelatedObjects) |target| {
        try direct.add(a, target, .{ .role = "material", .guid = relabelled.get(id) orelse row.GlobalId, .edited = edited.contains(id) });
    };
    var instances: Links = .{};
    const types = try model.ofType("IfcRelDefinesByType");
    for (try model.read(struct { RelatingType: u64, RelatedObjects: []const u64 }, types)) |row| {
        const assigned = direct.by_id.get(row.RelatingType) orelse continue;
        for (row.RelatedObjects) |target| {
            if (direct.by_id.contains(target)) continue; // direct override
            for (assigned.items) |item| try instances.add(a, target, item);
        }
    }
    return instances.products(model, ids);
}

fn inherited(changes: *Changes, from: ifc.Model, to: ifc.Model, products: []const u64, edited: Ids, relabelled: std.AutoHashMapUnmanaged(u64, Text)) !void {
    const before = try inheritedLinks(from, try from.ofType("IfcProduct"), .empty, .empty);
    const after = try inheritedLinks(to, products, edited, relabelled);
    if (before.count() == 0 and after.count() == 0) return;
    for (products, try to.read(struct { GlobalId: Text }, products)) |id, p| {
        if (Link.changed(before.get(p.GlobalId) orelse &.{}, after.get(p.GlobalId) orelse &.{}))
            try changes.annotate(to, id, "inherited material");
    }
}

fn taskLinks(model: ifc.Model, products: []const u64) !Links.ByGuid {
    const a = model.arena;
    const tasks = try model.ofType("IfcTask");
    if (tasks.len == 0) return .empty;
    const Task = struct { Name: Text, GlobalId: Text };
    var by_id: std.AutoHashMapUnmanaged(u64, Task) = .empty;
    for (tasks, try model.read(Task, tasks)) |id, t| try by_id.put(a, id, t);
    var links: Links = .{};
    const outputs = try model.ofType("IfcRelAssignsToProduct");
    for (try model.read(struct { RelatingProduct: u64, RelatedObjects: []const u64 }, outputs)) |r| {
        for (r.RelatedObjects) |task| {
            const t = by_id.get(task) orelse continue;
            try links.add(a, r.RelatingProduct, .{ .role = "built by", .guid = t.GlobalId, .name = t.Name });
        }
    }
    const inputs = try model.ofType("IfcRelAssignsToProcess");
    for (try model.read(struct { RelatingProcess: u64, RelatedObjects: []const u64 }, inputs)) |r| {
        const t = by_id.get(r.RelatingProcess) orelse continue;
        for (r.RelatedObjects) |p| try links.add(a, p, .{ .role = "input to", .guid = t.GlobalId, .name = t.Name });
    }
    return links.products(model, products);
}

fn stages(a: Alloc, changes: *Changes, from: ifc.Model, to: ifc.Model, products: []const u64) !void {
    const before = try taskLinks(from, try from.ofType("IfcProduct"));
    const after = try taskLinks(to, products);
    if (before.count() == 0 and after.count() == 0) return;
    for (products, try to.read(struct { GlobalId: Text }, products)) |id, product| {
        const left = before.get(product.GlobalId) orelse &.{};
        const right = after.get(product.GlobalId) orelse &.{};
        if (Link.changed(left, right))
            try changes.annotate(to, id, try std.fmt.allocPrint(a, "stage {s} -> {s}", .{ try Link.describe(a, left), try Link.describe(a, right) }));
    }
}

/// Upstream #445. Compare the declared map alignment once, independently of
/// local placements. Omit STEP entity numbers and use the resolved matrix so
/// renumbering and equivalent decimal spellings do not create a change.
const Operation = struct {
    status: Text,
    reason: ?Text,
    crs: ?struct {
        name: ?Text,
        description: ?Text,
        geodetic_datum: ?Text,
        vertical_datum: ?Text,
        map_projection: ?Text,
        map_zone: ?Text,
    },
    target_metres_per_unit: ?f64,
    map_from_model_metres: ?[16]f64,
    true_north: ?[2]f64,
};

fn alignment(model: ifc.Model, schema: Text) ![]const Operation {
    // IFC2X3 encodes map conversions as property sets.
    if (!std.mem.startsWith(u8, schema, "IFC2X3") and (try model.ofType("IfcCoordinateOperation")).len == 0) return &.{};
    return (try ifc.georeferencing(model, struct { operations: []const Operation })).operations;
}

// Newer engines also return a STEP witness under RepresentationContexts.
// Omit it only when the survey report shows that same field. Keep other
// context edits and raw changes that disappear in the resolved matrix.
const SurveyFields = struct {
    crs: bool = false,
    axes: bool = false,
    origin: [3]bool = @splat(false),

    fn covers(self: SurveyFields, row: Entry) bool {
        if (!eq(row.kind, "attribute_changed") or row.attribute == null or
            !eq(row.attribute.?.name, "RepresentationContexts") or row.path.len == 0) return false;
        const leaf = row.path[row.path.len - 1];
        const index = leaf.attribute orelse return false;
        if (eq(leaf.type, "IFCPROJECTEDCRS")) return index < 6 and self.crs;
        if (!eq(leaf.type, "IFCMAPCONVERSION")) return false;
        return switch (index) {
            2...4 => self.origin[index - 2],
            5...7 => self.axes,
            else => false,
        };
    }
};

fn survey(a: Alloc, w: *Writer, from: ifc.Model, to: ifc.Model, schema: Text) !?SurveyFields {
    var values: [2]?Operation = .{ null, null };
    for ([_]ifc.Model{ from, to }, &values) |model, *value| {
        const ops = try alignment(model, schema);
        if (ops.len == 0) continue;
        if (ops.len > 1 or !eq(ops[0].status, "supported") or ops[0].map_from_model_metres == null) {
            try w.print("survey\tunchecked\t{s}\n", .{if (ops.len > 1) "multiple map operations" else ops[0].reason orelse ops[0].status});
            return null;
        }
        // Equal matrices do not prove that the same representations use
        // them. The legacy API has no stable identity for a source context.
        const contexts = try model.ofType("IfcGeometricRepresentationContext");
        const subcontexts = try model.ofType("IfcGeometricRepresentationSubContext");
        if (contexts.len > subcontexts.len + 1) {
            try w.writeAll("survey\tunchecked\tmultiple source contexts\n");
            return null;
        }
        value.* = ops[0];
    }
    if (values[0] == null or values[1] == null) {
        if (values[0] != null or values[1] != null)
            try w.print("survey\tmap alignment {s}\n", .{if (values[0] == null) "added" else "removed"});
        return .{};
    }
    const left = values[0].?;
    const right = values[1].?;
    var fields: SurveyFields = .{};
    fields.crs = try delta(a, w, "projected CRS", left.crs, right.crs);
    _ = try delta(a, w, "metres per map unit", left.target_metres_per_unit, right.target_metres_per_unit);
    _ = try delta(a, w, "true north", left.true_north, right.true_north);
    const x = left.map_from_model_metres.?;
    const y = right.map_from_model_metres.?;
    fields.axes = try delta(a, w, "map axes", x[0..12].*, y[0..12].*);
    for ([_]Text{ "origin easting", "origin northing", "origin height" }, 0..) |field, i|
        fields.origin[i] = try delta(a, w, field, x[12 + i], y[12 + i]);
    return fields;
}

fn delta(a: Alloc, w: *Writer, field: Text, left: anytype, right: @TypeOf(left)) !bool {
    const x = try std.json.Stringify.valueAlloc(a, left, .{ .emit_null_optional_fields = false });
    const y = try std.json.Stringify.valueAlloc(a, right, .{ .emit_null_optional_fields = false });
    if (eq(x, y)) return false;
    try w.print("survey\t{s}\t{s} -> {s}\n", .{ field, x, y });
    return true;
}
