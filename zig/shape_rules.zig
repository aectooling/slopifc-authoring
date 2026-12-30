//! Solve orientation and size components before positional constraints.
//! All measurements here are in each product's own axes. Rotating a wall
//! moves its hosted shapes later, when assembly builds the openings.
const std = @import("std");
const api = @import("assembly.zig");
const Rule = @import("constraints.zig").Rule;
const display = @import("diagnostic.zig").displayName;
const g = @import("geometry.zig");
const f = @import("frames.zig");
const plan = @import("plan.zig");
const val = @import("value.zig");
const is = @import("coordinates.zig").is;
const Text = []const u8;
const Feature = enum { axis, width, depth, height };

pub fn box(p: *const api.Product) ?val.Value {
    const def = p.definition orelse return null;
    if (def.body.len != 1) return null;
    var body = val.field(p.source, "body") orelse return null;
    if (body == .list) body = body.list[0];
    while (is(body, "move") or is(body, "place")) body = val.field(body, "0").?;
    return if (is(body, "box")) body else null;
}

/// An occurrence may change its dimensions without redefining a catalogue
/// code, editing a named profile, or changing the parts of a supplied fill.
pub fn resizable(p: *const api.Product) bool {
    if (p.parent != null or p.fill != null) return false;
    if (p.opening) |o|
        return o.ring.len == 0 and o.section == null and val.field(p.source, "fill") == null;
    const def = p.definition orelse return false;
    return box(p) != null and def.code == null and def.nominal_diameter == null and def.nominal_length == null;
}

const Subject = struct {
    name: Text,
    product: ?*api.Product = null,
    light: ?*api.Light = null,
    blocked: ?Text = null,
    fixed: [4]bool = @splat(false),
    jamb_pin: bool = false,
    nodes: [4]?usize = @splat(null),

    fn turn(s: *Subject, target: f.V) void {
        const p = s.product.?;
        // Axes are lines. Retain a reversed wall's handedness by choosing the
        // nearer of the two solutions, with a positive turn for exact ties.
        const x = if (f.dot(target, p.pose.x) < -1e-10) f.mul(target, -1) else target;
        if (f.norm(f.sub(x, p.pose.x)) <= 1e-10) return;
        p.pose.x = x;
        if (p.host) |h| {
            const w = &h.wall.?;
            w.axis = x[0..2].*;
            w.b = plan.along(w.a, w.axis, w.length);
        }
    }

    fn resize(s: *Subject, m: *api.Assembly, sizes: [3]?f64) !void {
        if (s.light) |light| {
            // Only this occurrence changes. The source opening might also be
            // reused by other walls or at another location on this wall.
            const at = &light.field.value.record;
            const outer = try m.a.dupe(val.Field, at.fields);
            at.fields = outer;
            for (outer) |*arg| if (val.eq(arg.name, "0")) {
                const op = &arg.value.record;
                const inner = try m.a.dupe(val.Field, op.fields);
                op.fields = inner;
                for (inner) |*v| {
                    const size = if (val.eq(v.name, "0")) sizes[0] else if (val.eq(v.name, "1")) sizes[2] else null;
                    if (size) |length| v.value = .{ .length = length };
                }
            };
            return;
        }

        const p = s.product.?;
        const old = p.definition.?;
        const body = try m.a.dupe(g.Solid, old.body);
        const section = &body[0].section;
        const w = sizes[0] orelse section.width;
        const d = sizes[1] orelse section.depth;
        const centred = val.field(box(p).?, "centred") orelse val.Value{ .boolean = false };
        if (!centred.boolean)
            p.pose.origin = p.pose.pointAt(.{ (w - section.width) / 2, (d - section.depth) / 2, 0 });
        section.width = w;
        section.depth = d;
        body[0].depth = sizes[2] orelse body[0].depth;

        // Use the same key as an identical authored part. Never mutate a
        // shared definition, including when two instances have the same code.
        const kind = try g.symbol(p.source, "kind");
        const key = try api.partContent(m.a, kind, old.role, old.material, body, null, null);
        const slot = try m.defs.getOrPut(m.a, key);
        if (!slot.found_existing) {
            const def = try m.a.create(api.Definition);
            def.* = old.*;
            def.key = key;
            def.content = key;
            def.first = p.path;
            def.body = body;
            slot.value_ptr.* = def;
        }
        p.definition = slot.value_ptr.*;
    }
};
const Subjects = std.StringHashMapUnmanaged(Subject);

fn block(m: *api.Assembly, subjects: *Subjects, p: *api.Product, reason: Text) !void {
    var root = p;
    while (root.parent) |parent| root = parent;
    if (subjects.getPtr(try root.name(m.a))) |entry| entry.blocked = reason;
}

fn subjectsOf(m: *api.Assembly) !Subjects {
    var subjects: Subjects = .empty;
    for (m.rules.items) |r| switch (r.kind) {
        .equal, .parallel, .perpendicular, .fix => for ([_]Text{ r.first, r.second }) |name| {
            try subjects.put(m.a, name, .{ .name = name });
        },
        else => {},
    };
    for (m.rules.items) |r| if (r.kind == .fix) {
        const s = subjects.getPtr(r.first).?;
        if (r.first_feature) |feature| {
            if (std.meta.stringToEnum(Feature, feature)) |k| s.fixed[@backingInt(k)] = true;
            // A fixed plane retains its direction, unlike a single point.
            if (val.known(feature, "interior exterior")) s.fixed[0] = true;
            if (val.known(feature, "left right start_jamb end_jamb left_jamb right_jamb")) s.jamb_pin = true;
        } else s.fixed = @splat(true);
    };
    for (m.products.items) |p| {
        if (p.parent != null or p.fill != null) continue;
        const entry = subjects.getPtr(try p.name(m.a));
        if (entry) |s| s.product = p;
        const host = p.host orelse continue;
        if (host.wall == null) continue;
        if (entry) |s| {
            if (host.join_group) s.blocked = "in a wall join";
            if (host.from.level == null or host.to.level == null) s.blocked = "roof-trimmed";
        }
        for (host.lights.items) |*light| {
            const path = try std.mem.concat(m.a, Text, &.{ p.path, &.{light.field.name} });
            const s = subjects.getPtr(try display(m.a, path)) orelse continue;
            s.product = p;
            s.light = light;
            if (light.cuts.items.len > 0) s.blocked = "in a cut group";
            if ((s.fixed[0] or s.jamb_pin) and entry != null) entry.?.blocked = "hosting a fixed opening or jamb";
        }
    }
    for (m.links.items) |link| {
        try block(m, &subjects, link.from, "connected at a port");
        try block(m, &subjects, link.to, "connected at a port");
    }
    for (m.cuts.items) |cut| for (cut.targets.items) |p| try block(m, &subjects, p, "in a cut group");
    return subjects;
}

const Edge = struct { other: usize, rule: *const Rule };
const Node = struct {
    subject: *Subject,
    feature: Feature,
    fixed: ?Text,
    size: f64 = 0,
    incoming: bool = false,
    edges: std.ArrayList(Edge) = .empty,
    // In an orientation component this records a quarter turn from its root.
    // For a size component it is always false.
    parity: ?bool = null,
    solution: ?usize = null,

    fn axis(n: Node) f.V {
        const x = n.subject.product.?.pose.x;
        return if (n.parity.?) f.cross(f.Z, x) else x;
    }
};

fn nodeFor(m: *api.Assembly, nodes: *std.ArrayList(Node), r: *const Rule, s: *Subject, feature: ?Text) !usize {
    const d = m.diag;
    const p = s.product orelse return d.fail(r.source, &.{}, "{s}: cannot find element \"{s}\". Check its path or whether it is switched off.", .{ @tagName(r.kind), s.name });
    const k = std.meta.stringToEnum(Feature, feature orelse "");
    if (r.kind == .equal) {
        if (k == null or k == .axis) return d.fail(r.source, &.{}, "equal: choose a .width, .depth or .height on {s}.", .{s.name});
    } else if (k != .axis) return d.fail(r.source, &.{}, "{s}: select .axis on {s}.", .{ @tagName(r.kind), s.name });
    const i = @backingInt(k.?);
    if (s.nodes[i]) |id| return id;
    var n = Node{ .subject = s, .feature = k.?, .fixed = if (s.fixed[i]) "fixed" else s.blocked };
    if (k == .axis) {
        if (s.light != null or (p.definition == null and (p.host == null or p.host.?.wall == null)) or f.norm(f.sub(p.pose.z, f.Z)) > 1e-10)
            return d.fail(r.source, &.{}, "{s}: {s}.axis needs a straight wall or an upright part. Choose a horizontal axis in plan.", .{ @tagName(r.kind), s.name });
    } else if (s.light) |light| {
        if (k == .depth) return d.fail(r.source, &.{}, "equal: {s} takes its depth from the wall. Use .width or .height.", .{s.name});
        const path = try std.mem.concat(m.a, Text, &.{ p.path, &.{light.field.name} });
        const shape = m.lightShape(light.field.value, path) catch |err| return d.explain(light.field.value, path, err);
        n.size = if (k == .width) shape.width else shape.height;
        const win = val.field(light.field.value, "0").?;
        if (shape.section != null or val.field(win, "fill") != null) n.fixed = "set by its profile or fill";
    } else {
        if (box(p) == null) return d.fail(r.source, &.{}, "equal: {s} needs a single box body or a wall opening to supply .{s}.", .{ s.name, @tagName(k.?) });
        const body = p.definition.?.body[0];
        n.size = switch (k.?) {
            .width => body.section.width,
            .depth => body.section.depth,
            .height => body.depth,
            .axis => unreachable,
        };
        if (!resizable(p)) n.fixed = "defined by a catalogue code or nominal size";
    }
    const id = nodes.items.len;
    s.nodes[i] = id;
    try nodes.append(m.a, n);
    return id;
}

// Traverse both directions. A pinned or inherently fixed endpoint can be at
// either end of a chain and a fully consistent loop needs no special ordering.
fn resolve(m: *api.Assembly, nodes: []Node, start: usize, queue: *std.ArrayList(usize)) !void {
    queue.clearRetainingCapacity();
    try queue.append(m.a, start);
    nodes[start].parity = false;
    var leader = start;
    var index: usize = 0;
    while (index < queue.items.len) : (index += 1) {
        const id = queue.items[index];
        const n = &nodes[id];
        const chosen = &nodes[leader];
        if (n.fixed != null and chosen.fixed != null) {
            const conflict = if (n.feature == .axis)
                f.norm(f.cross(n.axis(), chosen.axis())) > 1e-10
            else
                @abs(n.size - chosen.size) > plan.eps;
            if (conflict) {
                const r = n.edges.items[0].rule;
                if (n.feature == .axis)
                    return m.diag.fail(r.source, &.{}, "Incompatible axis constraints on {s} ({s}) and {s} ({s}). Free one axis or change its direction.", .{ chosen.subject.name, chosen.fixed.?, n.subject.name, n.fixed.? });
                return m.diag.fail(r.source, &.{}, "equal: {s}.{s} is {d} mm ({s}) but {s}.{s} is {d} mm ({s}). Free one dimension or change the source sizes.", .{ chosen.subject.name, @tagName(chosen.feature), g.mm(chosen.size), chosen.fixed.?, n.subject.name, @tagName(n.feature), g.mm(n.size), n.fixed.? });
            }
        } else if (n.fixed != null or (chosen.fixed == null and chosen.incoming and !n.incoming)) leader = id;
        for (n.edges.items) |edge| {
            const other = &nodes[edge.other];
            const parity = n.parity.? != (edge.rule.kind == .perpendicular);
            if (other.parity) |known| {
                if (known != parity)
                    return m.diag.fail(edge.rule.source, &.{}, "Incompatible axis constraints on {s} and {s}. The chain makes these axes both parallel and perpendicular. Remove one relation.", .{ n.subject.name, other.subject.name });
            } else {
                other.parity = parity;
                try queue.append(m.a, edge.other);
            }
        }
    }
    for (queue.items) |id| nodes[id].solution = leader;
}

pub fn apply(m: *api.Assembly) !void {
    var subjects = try subjectsOf(m);
    var graph: std.ArrayList(Node) = .empty;
    for (m.rules.items) |*r| switch (r.kind) {
        .equal, .parallel, .perpendicular => {
            const a = try nodeFor(m, &graph, r, subjects.getPtr(r.first).?, r.first_feature);
            const b = try nodeFor(m, &graph, r, subjects.getPtr(r.second).?, r.second_feature);
            graph.items[b].incoming = true;
            try graph.items[a].edges.append(m.a, .{ .other = b, .rule = r });
            try graph.items[b].edges.append(m.a, .{ .other = a, .rule = r });
        },
        else => {},
    };

    // Validate every component before writing any geometry. Apply sizes once
    // per occurrence so combined width and depth changes share one IFC type.
    const nodes = graph.items;
    var queue: std.ArrayList(usize) = .empty;
    for (nodes, 0..) |n, i| if (n.solution == null) try resolve(m, nodes, i, &queue);
    var it = subjects.valueIterator();
    while (it.next()) |s| {
        if (s.nodes[0]) |id| {
            const n = nodes[id];
            if (n.fixed == null and n.solution.? != id) {
                const leader = nodes[n.solution.?];
                const basis = leader.subject.product.?.pose.x;
                s.turn(if (n.parity != leader.parity) f.cross(f.Z, basis) else basis);
            }
        }
        var dims: [3]?f64 = @splat(null);
        var changed = false;
        for (s.nodes[1..], &dims) |opt, *dim| if (opt) |id| {
            const n = nodes[id];
            const target = nodes[n.solution.?].size;
            if (n.fixed == null and @abs(n.size - target) > plan.eps) {
                dim.* = target;
                changed = true;
            }
        };
        if (changed) try s.resize(m, dims);
    }
}

fn model(a: std.mem.Allocator, text: Text, diag: *@import("eval.zig").Diagnostic) !api.Assembly {
    const eval = @import("eval.zig");
    const path = "shape-rules.slopifc";
    const raw = try eval.evaluateWithOverlays(a, std.testing.io, path, diag, &.{.{ .path = path, .source = text }});
    return api.resolveWith(a, raw, diag, null);
}

test "shape rules resize one box, reusing the canonical definition without changing a sibling" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: @import("eval.zig").Diagnostic = .{};
    const m = try model(arena.allocator(),
        \\small = part(kind: :column, body: box(1m, 200mm, 3m))
        \\large = part(kind: :column, body: box(2m, 200mm, 3m))
        \\assemble(a: small, b: small |> move(4m, 0m), c: large |> move(8m, 0m))
        \\  |> equal(ref("a").width, ref("c").width)
        \\  |> fix(ref("c").width)
    , &diag);
    const ps = m.products.items;
    try std.testing.expect(ps[0].definition == ps[2].definition);
    try std.testing.expect(ps[1].definition != ps[0].definition);
    try std.testing.expectApproxEqAbs(1.0, ps[0].pose.origin[0], 1e-10);
    try std.testing.expectApproxEqAbs(1.0, ps[1].definition.?.body[0].section.width, 1e-10);
}

test "shape rules turn a wall with an opening about its start through a reversed chain" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: @import("eval.zig").Diagnostic = .{};
    const m = try model(arena.allocator(),
        \\g = level("G", 0m)
        \\a = wall((0m,0m), (2m,0m), 200mm, from: g, to: g + 3m)
        \\b = wall((2m,1m), (6m,1m), 200mm, from: g, to: g + 3m)
        \\c = wall((3m,5m), (3m,9m), 200mm, from: g, to: g + 3m)
        \\assemble(a: a, b: b |> host({w: opening(500mm, 1m) |> at(1m)}), c: c)
        \\  |> perpendicular(ref("a").axis, ref("b").axis)
        \\  |> parallel(ref("b").axis, ref("c").axis)
        \\  |> fix(ref("c"))
    , &diag);
    const ps = m.products.items;
    try std.testing.expectApproxEqAbs(0.0, f.dot(ps[0].pose.x, ps[1].pose.x), 1e-10);
    try std.testing.expectApproxEqAbs(1.0, f.dot(ps[1].pose.x, ps[2].pose.x), 1e-10);
    try std.testing.expectApproxEqAbs(5.0, ps[1].host.?.wall.?.b[1], 1e-10);
    try std.testing.expectApproxEqAbs(2.0, ps[3].pose.origin[0], 1e-10);
    try std.testing.expectApproxEqAbs(1.75, ps[3].pose.origin[1], 1e-10);
}

test "shape rules size only the selected opening and keep its centre and sill" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: @import("eval.zig").Diagnostic = .{};
    const m = try model(arena.allocator(),
        \\g = level("G",0m)
        \\w = wall((0m,0m), (6m,0m), 200mm, from: g, to: g + 3m)
        \\small = opening(400mm, 1m, sill: 700mm) |> at(1m)
        \\large = opening(1200mm, 1300mm) |> at(4m)
        \\assemble(front: w |> host({a: small, b: large}), rear: w |> move(0m,3m) |> host({a: small}))
        \\  |> equal(ref("front/b").width, ref("front/a").width)
        \\  |> equal(ref("front/b").height, ref("front/a").height)
    , &diag);
    const ps = m.products.items;
    try std.testing.expectApproxEqAbs(1.2, ps[2].opening.?.width, 1e-10);
    try std.testing.expectApproxEqAbs(1.3, ps[2].opening.?.height, 1e-10);
    try std.testing.expectApproxEqAbs(0.4, ps[2].pose.origin[0], 1e-10);
    try std.testing.expectApproxEqAbs(0.7, ps[2].pose.origin[2], 1e-10);
    try std.testing.expectApproxEqAbs(0.4, ps[4].opening.?.width, 1e-10);
}

test "shape rules preserve the plane of a pinned wall face or jamb" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const base =
        \\g = level("G",0m)
        \\x = wall((0m,0m), (6m,0m), 200mm, from: g, to: g + 3m)
        \\y = wall((7m,0m), (7m,5m), 200mm, from: g, to: g + 3m)
        \\assemble(a: x, b: y |> host({w: opening(1m, 1m) |> at(2m)}))
        \\  |> parallel(ref("a").axis, ref("b").axis)
    ;
    for ([_]Text{ "ref(\"b\").exterior", "ref(\"b/w\").start_jamb" }) |pin| {
        var diag: @import("eval.zig").Diagnostic = .{};
        const src = try std.mem.concat(arena.allocator(), u8, &.{ base, " |> fix(", pin, ")" });
        const m = try model(arena.allocator(), src, &diag);
        const ps = m.products.items;
        try std.testing.expectApproxEqAbs(1.0, ps[0].pose.x[1], 1e-10);
        try std.testing.expectApproxEqAbs(1.0, ps[1].pose.x[1], 1e-10);
        try std.testing.expectApproxEqAbs(7.0, ps[2].pose.origin[0], 1e-10);
    }
}

test "shape rules report conflicting sizes, fixed directions and inconsistent cycles" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const base =
        \\a = part("A", kind: :column, body: box(1m, 1m, 1m))
        \\b = part("B", kind: :column, body: box(2m, 1m, 1m))
        \\assemble(a: a, b: b)
        \\  |>
    ;
    for ([_][2]Text{
        .{ "equal(ref(\"a\").width, ref(\"b\").width)", "catalogue code" },
        .{ "perpendicular(ref(\"a\").axis, ref(\"b\").axis) |> fix(ref(\"a\")) |> fix(ref(\"b\"))", "Incompatible axis constraints" },
        .{ "parallel(ref(\"a\").axis, ref(\"b\").axis) |> perpendicular(ref(\"b\").axis, ref(\"a\").axis)", "both parallel and perpendicular" },
    }) |example| {
        var diag: @import("eval.zig").Diagnostic = .{};
        const src = try std.mem.concat(arena.allocator(), u8, &.{ base, " ", example[0] });
        try std.testing.expectError(error.InvalidGeometry, model(arena.allocator(), src, &diag));
        try std.testing.expect(std.mem.find(u8, diag.message, example[1]) != null);
    }
}
