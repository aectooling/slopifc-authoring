//! Quantities come from the resolved geometry, after joins and openings. Only
//! analytic values with a defined basis may go into the IFC and takeoff.
const std = @import("std");
const val = @import("value.zig");
const g = @import("geometry.zig");
const model = @import("assembly.zig");
const plan = @import("plan.zig");
const f = @import("frames.zig");
const Alloc = std.mem.Allocator;
const Text = []const u8;
const eq = val.eq;

pub const Kind = enum { length, area, volume, count };
pub const Row = struct {
    set: Text,
    name: Text,
    kind: Kind,
    value: f64,
    basis: enum { declared, measured },

    pub fn unit(row: Row) Text {
        return switch (row.kind) {
            .length => "m",
            .area => "m2",
            .volume => "m3",
            .count => "1",
        };
    }

    pub fn class(row: Row) Text {
        return switch (row.kind) {
            .length => "IfcQuantityLength",
            .area => "IfcQuantityArea",
            .volume => "IfcQuantityVolume",
            .count => "IfcQuantityCount",
        };
    }
};

fn label(s: Text) bool {
    return std.mem.trim(u8, s, " \t\r\n").len != 0 and (std.unicode.utf8CountCodepoints(s) catch return false) <= 255;
}

fn expected(name: Text) ?Kind {
    if (std.mem.endsWith(u8, name, "Volume")) return .volume;
    if (std.mem.endsWith(u8, name, "Area")) return .area;
    if (std.mem.endsWith(u8, name, "Count")) return .count;
    for ([_]Text{ "Length", "Width", "Depth", "Height", "Perimeter", "Diameter", "Thickness" }) |suffix|
        if (std.mem.endsWith(u8, name, suffix)) return .length;
    return null;
}

pub fn declared(d: *g.Diagnostic, v: val.Value, path: g.Path) ![]const Row {
    const name = try f.arg(v, "name");
    const fields = try f.arg(v, "fields");
    if (name != .text or !label(name.text) or fields != .map or fields.map.len == 0)
        return d.fail(v, path, "quantities: supply a set name of 1 to 255 characters and a nonempty map", .{});
    const rows = try d.a.alloc(Row, fields.map.len);
    for (fields.map, rows) |field, *row| {
        if (!label(field.name)) return d.fail(v, path, "quantities: each name needs 1 to 255 characters", .{});
        const kind: Kind = switch (field.value) {
            .scalar => .count,
            .length => .length,
            .area => .area,
            .volume => .volume,
            else => return d.fail(v, path, "quantities: {s} needs a length, area, volume or whole count", .{field.name}),
        };
        const n = switch (field.value) {
            .scalar, .length, .area, .volume => |n| n,
            else => unreachable,
        };
        if (!std.math.isFinite(n) or n < 0 or (kind == .count and @trunc(n) != n))
            return d.fail(v, path, "quantities: {s} must be nonnegative and counts must be whole numbers", .{field.name});
        if (std.mem.startsWith(u8, name.text, "Qto_")) {
            if (expected(field.name)) |wanted| if (kind != wanted)
                return d.fail(v, path, "quantities: {s}.{s} expects {s}, got {s}", .{ name.text, field.name, @tagName(wanted), @tagName(kind) });
            if (std.mem.endsWith(u8, field.name, "Weight")) return d.fail(v, path, "quantities: weight units are not supported for {s}", .{field.name});
        }
        row.* = .{ .set = name.text, .name = field.name, .kind = kind, .value = n, .basis = .declared };
    }
    return rows;
}

pub fn checkProperty(d: *g.Diagnostic, v: val.Value, owner: anytype, set: Text) !void {
    for (owner.quantities) |row| if (eq(row.set, set))
        return d.fail(v, owner.path, "properties: {s} is already a quantity set", .{set});
}

pub fn attach(d: *g.Diagnostic, v: val.Value, owner: anytype, rows: []const Row) !void {
    const set = rows[0].set;
    if (val.get(owner.sets, set) != null) return d.fail(v, owner.path, "quantities: {s} is already a property set", .{set});
    for (owner.quantities) |prev| if (eq(prev.set, set)) {
        for (rows) |row| if (eq(row.name, prev.name)) return d.fail(v, owner.path, "quantities: {s}.{s} already declared", .{ set, row.name });
    };
    owner.quantities = try merge(d.a, owner.quantities, rows);
}

// Keep a single contiguous run per set even if several calls extend it.
fn merge(a: Alloc, existing: []const Row, added: []const Row) ![]const Row {
    if (existing.len == 0) return added;
    var at = existing.len;
    for (existing, 0..) |row, i| if (eq(row.set, added[0].set)) {
        at = i + 1;
    };
    return std.mem.concat(a, Row, &.{ existing[0..at], added, existing[at..] });
}

// Geometry never replaces an explicit declaration. Preserve the source
// separately for each field, including in a mixed measured/declared set.
const Measures = struct {
    set: Text,
    p: *model.Product,
    rows: [8]Row = undefined,
    n: usize = 0,

    fn add(self: *Measures, name: Text, kind: Kind, value: f64) void {
        for (self.p.quantities) |row| if (eq(row.set, self.set) and eq(row.name, name)) return;
        if (value < 0 or !std.math.isFinite(value)) {
            self.p.measurement_warning = "Quantity is outside the measurable range";
            return;
        }
        self.rows[self.n] = .{ .set = self.set, .name = name, .kind = kind, .value = value, .basis = .measured };
        self.n += 1;
    }

    fn save(self: *Measures, a: Alloc) !void {
        if (self.n == 0) return;
        const before = self.p.quantities;
        const added = self.rows[0..self.n];
        self.p.quantities = if (before.len == 0) try a.dupe(Row, added) else try merge(a, before, added);
    }
};

fn sectionArea(s: g.Section) f64 {
    const area = switch (s.kind) {
        .rectangle => s.width * s.depth,
        .circle => std.math.pi * s.width * s.width / 4,
        .chs => std.math.pi * s.wall * (s.width - s.wall),
        .profile => plan.area(s.outer),
    };
    var total = area;
    for (s.holes) |hole| total -= switch (hole) {
        .circle => |c| std.math.pi * c.radius * c.radius,
        .ring => |ring| @abs(plan.area(ring)),
    };
    return total;
}

// Subtract a wall opening only once, whether or not it has a fill. The
// assembly has already checked that openings are clear of one another.
// A vertical cut is measurable only as a wholly interior, disjoint slab hole.
const Voids = struct {
    area: f64 = 0,
    cuts: std.ArrayList(plan.Ring) = .empty,
    unknown: bool = false,

    fn add(self: *Voids, a: Alloc, hole: model.Opening, pose: f.Frame) !void {
        if (self.unknown) return;
        if (hole.ring.len == 0) {
            self.area += if (hole.section) |s| sectionArea(s) else hole.width * hole.height;
            return;
        }
        self.unknown = true;
        const host = hole.host.host orelse return;
        if (host.wall != null) return;
        const local = hole.host.pose.inverse().compose(pose);
        if (@abs(local.z[2]) < 1 - 1e-12) return;
        const ring = try a.alloc(plan.Point, hole.ring.len);
        for (ring, hole.ring) |*target, pt| target.* = local.pointAt(.{ pt[0], pt[1], 0 })[0..2].*;
        if (!plan.inside(host.ring, ring[0]) or plan.touch(host.ring, ring)) return;
        for (self.cuts.items) |other| if (plan.touch(other, ring) or plan.inside(other, ring[0]) or plan.inside(ring, other[0])) return;
        try self.cuts.append(a, ring);
        self.area += @abs(plan.area(ring));
        self.unknown = false;
    }
};

fn slab(q: *Measures, area: f64, depth: f64, holes: Voids) void {
    q.add("Depth", .length, depth);
    q.add("GrossArea", .area, area);
    q.add("GrossVolume", .volume, area * depth);
    if (holes.unknown) {
        q.p.measurement_warning = "Net slab quantities unavailable for this cut";
        return;
    }
    q.add("NetArea", .area, area - holes.area);
    q.add("NetVolume", .volume, (area - holes.area) * depth);
}

fn hostMeasures(a: Alloc, p: *model.Product, h: *model.Host, holes: Voids) !void {
    const area = plan.area(h.ring);
    const trimmed = h.from.panels.items.len != 0 or h.to.panels.items.len != 0;
    const space = eq(p.class, "IfcSpace");
    var q = Measures{ .set = if (space) "Qto_SpaceBaseQuantities" else if (h.wall != null) "Qto_WallBaseQuantities" else "Qto_SlabBaseQuantities", .p = p };
    if (space) {
        q.add("NetFloorArea", .area, area);
        if (trimmed) {
            p.measurement_warning = "Room height and volume unavailable for a roof-trimmed space";
        } else {
            q.add("Height", .length, h.height);
            q.add("NetVolume", .volume, area * h.height);
        }
    } else if (h.wall) |wall| {
        if (trimmed) {
            p.measurement_warning = "Wall quantities unavailable for a roof-trimmed wall";
            return;
        }
        // Use the finished centre plane for length and side areas. The
        // actual joined footprint also handles different mitres at each face.
        const length = wall.ends[1].at(wall.middle()) - wall.ends[0].at(wall.middle());
        q.add("Length", .length, length);
        q.add("Width", .length, wall.width);
        q.add("Height", .length, h.height);
        q.add("GrossFootprintArea", .area, area);
        q.add("GrossSideArea", .area, length * h.height);
        q.add("GrossVolume", .volume, area * h.height);
        if (holes.unknown) {
            p.measurement_warning = "Net wall quantities unavailable for a vertical cut";
        } else {
            q.add("NetSideArea", .area, length * h.height - holes.area);
            q.add("NetVolume", .volume, area * h.height - holes.area * wall.width);
        }
    } else {
        slab(&q, area, h.height, holes);
    }
    try q.save(a);
}

/// Collect the openings in a single pass. Groups and aggregates do not
/// inherit their members' quantities.
pub fn measure(m: *model.Assembly) !void {
    var holes: std.AutoHashMapUnmanaged(*model.Product, Voids) = .empty;
    for (m.products.items) |p| if (p.opening) |o| {
        const entry = try holes.getOrPut(m.a, o.host);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        try entry.value_ptr.add(m.a, o, p.pose);
    };
    for (m.products.items) |p| {
        const cuts = holes.get(p) orelse Voids{};
        if (p.host) |h| {
            try hostMeasures(m.a, p, h, cuts);
        } else if (p.definition) |def| {
            if (!eq(p.class, "IfcSlab")) continue;
            const body = def.body[0];
            if (def.body.len != 1 or body.mesh != null or body.line.len != 0 or body.radius != 0 or body.turn != 0 or body.cuts.len != 0 or
                body.section.holes.len != 0 or body.section.wall != 0 or !std.meta.eql(body.direction, f.Z))
            {
                p.measurement_warning = "Slab quantities require one straight extrusion without internal cuts";
                continue;
            }
            var q = Measures{ .set = "Qto_SlabBaseQuantities", .p = p };
            const area = sectionArea(body.section);
            // A sweep can run along a slab edge. Its section is then a
            // cross-section, and its extrusion length is not the thickness.
            if (@abs(p.pose.z[2]) < 1 - 1e-12) {
                const volume = area * body.depth;
                q.add("GrossVolume", .volume, volume);
                if (!cuts.unknown) q.add("NetVolume", .volume, volume);
                p.measurement_warning = if (cuts.unknown)
                    "Slab areas, depth and net volume unavailable for this nonvertical extrusion with cuts"
                else
                    "Slab areas and depth unavailable for a nonvertical extrusion";
            } else {
                slab(&q, area, body.depth, cuts);
            }
            try q.save(m.a);
        }
    }
}
