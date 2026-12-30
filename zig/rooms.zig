//! Plan areas and review warnings for drawn spaces. Product indices refer to
//! the resolved assembly, so the CLI and preview use the very same pairs.
const std = @import("std");
const assembly = @import("assembly.zig");
const val = @import("value.zig");
const plan = @import("plan.zig");
const roof = @import("roof.zig");
const Frame = @import("frames.zig").Frame;
const Alloc = std.mem.Allocator;
const Point = plan.Point;
const Ring = plan.Ring;
const eps = plan.eps;

pub const Room = struct { product: usize, name: []const u8, area: f64, label: [3]f64 };
pub const Overlap = struct { first: usize, second: usize, area: f64 };
pub const Report = struct { rooms: []const Room, overlaps: []const Overlap };

fn placed(a: Alloc, pose: Frame, ring: Ring) !Ring {
    const result = try a.alloc(Point, ring.len);
    for (result, ring) |*out, p| out.* = pose.pointAt(.{ p[0], p[1], 0 })[0..2].*;
    return result;
}

// A flat level is one plane over the whole room. Roof limits already have
// world elevations, but their plans and normals follow the room placement.
fn planes(a: Alloc, pose: Frame, limit: roof.Limit) ![]const roof.Plane {
    if (limit.level) |z| return a.dupe(roof.Plane, &.{.{
        .origin = .{ 0, 0, z },
        .normal = .{ 0, 0, 1 },
        .ring = &.{},
        .base = false,
    }});
    const result = try a.alloc(roof.Plane, limit.panels.items.len);
    for (result, limit.panels.items) |*out, panel| {
        out.* = panel;
        out.ring = try placed(a, pose, panel.ring);
        out.normal = pose.apply(panel.normal);
        out.origin = pose.pointAt(.{ panel.origin[0], panel.origin[1], 0 });
        out.origin[2] = panel.origin[2];
    }
    return result;
}

const Footprint = struct {
    product: usize,
    ring: Ring,
    lo: Point,
    hi: Point,
    bottom: []const roof.Plane,
    top: []const roof.Plane,

    fn less(_: void, p: Footprint, q: Footprint) bool {
        if (p.lo[0] == q.lo[0]) return p.product < q.product;
        return p.lo[0] < q.lo[0];
    }

    fn label(p: Footprint, a: Alloc) ![3]f64 {
        var mid = plan.centre(p.ring);
        // The average can land in a recess. Pick the centre of the largest
        // interior cell in that case.
        if (!plan.inside(p.ring, mid) or plan.edgeDistance(p.ring, mid) <= eps) {
            var best: f64 = 0;
            const cells = try plan.Cells.init(a, p.ring);
            for (cells.pieces.items) |cell| {
                const area = plan.area(cell);
                if (area > best) {
                    best = area;
                    mid = plan.centre(cell);
                }
            }
        }
        // Include both sides when the label is on a roof seam.
        var low = -std.math.inf(f64);
        var high = std.math.inf(f64);
        for (p.bottom) |b| if (covers(b, mid) or plan.edgeDistance(b.ring, mid) <= eps) {
            low = @max(low, b.z(mid));
        };
        for (p.top) |t| if (covers(t, mid) or plan.edgeDistance(t.ring, mid) <= eps) {
            high = @min(high, t.z(mid));
        };
        return .{ mid[0], mid[1], (low + high) / 2 };
    }
};

fn covers(face: roof.Plane, point: Point) bool {
    return face.ring.len == 0 or plan.inside(face.ring, point);
}

// Each bottom face must be below every top face that covers this cell.
// Clipping by those linear inequalities also handles two sloping limits
// crossing part-way through the shared plan.
fn clipHeight(a: Alloc, cell: Ring, bottom: roof.Plane, top: roof.Plane) !Ring {
    var high = -std.math.inf(f64);
    var low = std.math.inf(f64);
    for (cell) |p| {
        const d = top.z(p) - bottom.z(p);
        low = @min(low, d);
        high = @max(high, d);
    }
    if (high <= eps) return &.{};
    if (low >= 0) return cell;
    var out: std.ArrayList(Point) = .empty;
    for (cell, 0..) |p, i| {
        const q = cell[(i + 1) % cell.len];
        const u = top.z(p) - bottom.z(p);
        const v = top.z(q) - bottom.z(q);
        if (u >= 0) try out.append(a, p);
        if ((u > 0 and v < 0) or (v > 0 and u < 0))
            try out.append(a, plan.along(p, plan.sub(q, p), u / (u - v)));
    }
    return out.items;
}

fn sharedArea(a: Alloc, p: Footprint, q: Footprint) !f64 {
    var cells = try plan.Cells.init(a, p.ring);
    try cells.partition(q.ring);
    for ([_][]const roof.Plane{ p.bottom, p.top, q.bottom, q.top }) |limit| {
        for (limit) |panel| try cells.partition(panel.ring);
    }
    var total: f64 = 0;
    next: for (cells.pieces.items) |cell| {
        const mid = plan.centre(cell);
        if (!plan.inside(q.ring, mid)) continue;
        var piece = cell;
        for ([_]Footprint{ p, q }) |base| for ([_]Footprint{ p, q }) |lid| {
            for (base.bottom) |b| if (covers(b, mid)) {
                for (lid.top) |t| if (covers(t, mid)) {
                    piece = try clipHeight(a, piece, b, t);
                    if (piece.len < 3) continue :next;
                };
            };
        };
        total += plan.area(piece);
    }
    return total;
}

pub fn analyze(a: Alloc, m: assembly.Assembly) !Report {
    var rooms: std.ArrayList(Room) = .empty;
    var candidates: std.ArrayList(Footprint) = .empty;
    var overlaps: std.ArrayList(Overlap) = .empty;
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    for (m.products.items, 0..) |p, index| {
        if (!val.eq(p.class, "IfcSpace")) continue;
        const host = p.host.?;
        const ring = try placed(a, p.pose, host.ring);
        var room: Footprint = .{
            .product = index,
            .ring = ring,
            .lo = ring[0],
            .hi = ring[0],
            .bottom = try planes(a, p.pose, host.from),
            .top = try planes(a, p.pose, host.to),
        };
        for (ring) |pt| inline for (0..2) |k| {
            room.lo[k] = @min(room.lo[k], pt[k]);
            room.hi[k] = @max(room.hi[k], pt[k]);
        };
        try rooms.append(a, .{
            .product = index,
            .name = try @import("geometry.zig").label(p.source, "1"),
            .area = plan.area(host.ring),
            .label = try room.label(scratch.allocator()),
        });
        _ = scratch.reset(.retain_capacity);
        if (val.field(p.source, "allow_overlap")) |allow| if (allow.boolean) continue;
        try candidates.append(a, room);
    }
    // Sweep along X, rejecting separated boxes before splitting polygons.
    std.mem.sort(Footprint, candidates.items, {}, Footprint.less);
    for (candidates.items, 0..) |u, i| {
        const p = m.products.items[u.product];
        for (candidates.items[i + 1 ..]) |v| {
            if (v.lo[0] >= u.hi[0] - eps) break;
            if (v.lo[1] >= u.hi[1] - eps or u.lo[1] >= v.hi[1] - eps) continue;
            const q = m.products.items[v.product];
            if (p.building != q.building or !val.eq(p.level orelse "", q.level orelse "")) continue;
            // Match the viewer's stage boundaries. A replacement built in the
            // stage that removes the old room never stands alongside it.
            if (p.removed) |end| if (q.built) |start| if (end <= start) continue;
            if (q.removed) |end| if (p.built) |start| if (end <= start) continue;
            if (p.pose.origin[2] + p.host.?.height <= q.pose.origin[2] + eps or
                q.pose.origin[2] + q.host.?.height <= p.pose.origin[2] + eps) continue;
            const area = try sharedArea(scratch.allocator(), u, v);
            _ = scratch.reset(.retain_capacity);
            if (area > eps * eps) try overlaps.append(a, .{
                .first = @min(u.product, v.product),
                .second = @max(u.product, v.product),
                .area = area,
            });
        }
    }
    return .{ .rooms = rooms.items, .overlaps = overlaps.items };
}

fn readRooms(a: Alloc, src: []const u8) !Report {
    const eval = @import("eval.zig");
    var diag: eval.Diagnostic = .{};
    const entry = "rooms.slopifc";
    const input = try eval.evaluateWithOverlays(a, std.testing.io, entry, &diag, &.{.{ .path = entry, .source = src }});
    return analyze(a, try assembly.resolve(a, input));
}

test "rooms: area and labels use the room footprint and its placed frame, overlaps name product indices" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const report = try readRooms(arena.allocator(),
        \\g = level("Ground", 0m)
        \\r = name -> space(rect(4m,3m), name, from:g, to:g+3m)
        \\assemble(floor: slab(rect(7m,3m), 100mm, top:g), a:r("Office"), b:r("Hall") |> move(3m,0m))
        \\  |> building("Main") |> place((10m,10m,5m),turn:90deg)
    );
    try std.testing.expectEqual(2, report.rooms.len);
    try std.testing.expectEqualStrings("Office", report.rooms[0].name);
    try std.testing.expectEqual(1, report.rooms[0].product);
    try std.testing.expectApproxEqAbs(12.0, report.rooms[0].area, eps);
    for (report.rooms[0].label, [3]f64{ 8.5, 12, 6.5 }) |x, y| try std.testing.expectApproxEqAbs(y, x, eps);
    try std.testing.expectEqual(1, report.overlaps.len);
    try std.testing.expectEqual(1, report.overlaps[0].first);
    try std.testing.expectEqual(2, report.overlaps[0].second);
    try std.testing.expectApproxEqAbs(3.0, report.overlaps[0].area, eps);
}

test "rooms: edge contact, different levels, buildings, height bands and intentional overlaps" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const report = try readRooms(arena.allocator(),
        \\g = level("G",0m)
        \\p = rect(3m,3m)
        \\r = space(p,"Office",from:g,to:g+2m)
        \\assemble(
        \\  first:assemble(
        \\    a:r, b:r |> move(3m,0m),
        \\    plenum:space(p,"Void",from:g+2m,to:g+3m),
        \\    other:space(p,"Other level",from:level("G2",0m),to:g+3m),
        \\    zone:space(p,"Zone",from:g,to:g+3m,allow_overlap:true)
        \\  ) |> building("West"),
        \\  second:r |> building("East")
        \\)
    );
    try std.testing.expectEqual(6, report.rooms.len);
    try std.testing.expectEqual(0, report.overlaps.len);
    try std.testing.expectError(error.EvaluationFailed, readRooms(arena.allocator(),
        \\g = level("Ground", 0m)
        \\assemble(a:space(rect(1m,1m),"A",from:g,to:g+3m,allow_overlap:1))
    ));
}

test "rooms: only warn about rooms that stand together in at least one stage" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const report = try readRooms(arena.allocator(),
        \\g = level("Ground",0m)
        \\r = name -> space(rect(4m,3m),name,from:g,to:g+3m)
        \\assemble(old:r("Store"), new:r("Office"), later:r("Meeting"))
        \\  |> stages([stage("Refit",removed:"old",built:"new"), stage("Fit-out",built:"later")])
    );
    try std.testing.expectEqual(3, report.rooms.len);
    try std.testing.expectEqual(1, report.overlaps.len);
    try std.testing.expectEqual(1, report.overlaps[0].first);
    try std.testing.expectEqual(2, report.overlaps[0].second);
}

test "rooms: a concave space keeps its label inside and excludes the notch" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const report = try readRooms(arena.allocator(),
        \\g = level("G",0m)
        \\l = ring([(0m,0m),(4m,0m),(4m,1m),(1m,1m),(1m,4m),(0m,4m)])
        \\assemble(a:space(l,"L",from:g,to:g+3m), b:space(rect(2m,2m),"Square",from:g,to:g+3m))
    );
    const label = report.rooms[0].label;
    try std.testing.expect(label[0] < 1 or label[1] < 1);
    try std.testing.expectApproxEqAbs(7.0, report.rooms[0].area, eps);
    try std.testing.expectEqual(1, report.overlaps.len);
    try std.testing.expectApproxEqAbs(3.0, report.overlaps[0].area, eps);
}

test "rooms: only the portion below the sloping roof with headroom overlaps" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const report = try readRooms(arena.allocator(),
        \\g = level("G",0m)
        \\p = rect(4m,3m)
        \\lid = part(kind: :slab,body:panel([(0m,0m,1m),(4m,0m,3m),(4m,3m,3m),(0m,3m,1m)],100mm,edges: :plumb))
        \\assemble(a:space(p,"Sloping",from:g,to:lid), b:space(p,"High",from:g+2m,to:g+4m)) |> place(turn:30deg)
    );
    try std.testing.expectEqual(1, report.overlaps.len);
    try std.testing.expectApproxEqAbs(6.0, report.overlaps[0].area, eps);
}
