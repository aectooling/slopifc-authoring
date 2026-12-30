//! Resolve named features in the assembly's final frame, before creating
//! openings, fills and takeoffs. Directional locks keep their graph semantics.
//! Geometric relations and pins are solved together as translation equations.
const std = @import("std");
const api = @import("assembly.zig");
const val = @import("value.zig");
const g = @import("geometry.zig");
const f = @import("frames.zig");
const plan = @import("plan.zig");
const linear = @import("constraint_system.zig");
const display = @import("diagnostic.zig").displayName;
const Text = []const u8;
const eq = val.eq;
const Face = enum { min, centre, max };
const axes = "xyz";
pub const Kind = enum { lock, clearance, constrain, @"align", coincident, equal, parallel, perpendicular, fix };
const directions = [_]f.V{ f.X, f.Y, f.Z };
const Ref = struct { name: Text, feature: ?Text };

fn reference(d: *g.Diagnostic, v: val.Value, base: g.Path, key: Text) !Ref {
    const raw = val.field(v, key) orelse return error.InvalidGeometryArguments;
    if (raw != .record or raw.record.schema != null or !eq(raw.record.name, "ref"))
        return d.fail(v, base, "{s}: expected a geometric reference such as ref(\"front/door\").right_jamb.", .{v.record.name});
    const name = try pathOf(d, raw, base, "0");
    const feature = if (val.field(raw, "feature")) |value| switch (value) {
        .symbol => value.symbol,
        else => return d.fail(v, base, "Select a named feature of {s}.", .{name}),
    } else null;
    return .{ .name = name, .feature = feature };
}

fn readFace(d: *g.Diagnostic, v: val.Value, key: Text) !struct { axis: usize, side: Face } {
    const raw = val.field(v, key).?;
    if (raw == .symbol) {
        const name = raw.symbol;
        if (name.len > 2 and name[name.len - 2] == '_') {
            const side = std.meta.stringToEnum(Face, name[0 .. name.len - 2]);
            const axis = std.mem.findScalar(u8, axes, name[name.len - 1]);
            if (axis != null and side != null) return .{ .axis = axis.?, .side = side.? };
        }
    }
    return d.fail(v, &.{}, "lock: choose :min_x, :centre_x or :max_x, or the same faces on y or z.", .{});
}

fn pathOf(d: *g.Diagnostic, v: val.Value, base: g.Path, key: Text) !Text {
    const name = g.label(v, key) catch return d.fail(v, base, "{s}: name an element by its path, such as \"front/W01\".", .{v.record.name});
    if (base.len == 0) return name;
    return std.mem.concat(d.a, u8, &.{ try display(d.a, base), "/", name });
}

pub const Rule = struct {
    source: val.Value,
    kind: Kind = .lock,
    first: Text,
    second: Text,
    first_feature: ?Text = null,
    second_feature: ?Text = null,
    axis: usize = 0,
    side: Face = .centre,
    target: Face = .centre,
    distance: f64 = 0,
    minimum: bool = false,
    // Preview provenance for the actual solved variable, including reversed pins.
    centre_of: ?Text = null,
    centre_binding: ?*const val.Binding = null,

    pub fn read(d: *g.Diagnostic, v: val.Value, base: g.Path) !Rule {
        const kind = std.meta.stringToEnum(Kind, v.record.name) orelse return error.InvalidGeometryArguments;
        if (kind != .lock and kind != .clearance) {
            const a = try reference(d, v, base, "1");
            const b = if (kind == .fix) a else try reference(d, v, base, "2");
            if (kind != .fix) {
                if (a.feature == null or b.feature == null)
                    return d.fail(v, base, "{s}: select a feature on both elements, such as ref(\"{s}\").centre_x.", .{ v.record.name, if (a.feature == null) a.name else b.name });
                if (eq(a.name, b.name))
                    return d.fail(v, base, "{s}: {s} cannot reference itself. Pick a different element.", .{ v.record.name, a.name });
            }
            const raw = val.field(v, if (kind == .constrain) "distance" else "offset") orelse val.Value{ .length = 0 };
            const distance = f.length(raw) catch return d.fail(v, base, "{s}: give a distance with units, such as 100mm.", .{v.record.name});
            return .{ .source = v, .kind = kind, .first = a.name, .second = b.name, .first_feature = a.feature, .second_feature = if (kind == .fix) null else b.feature, .distance = distance };
        }
        const minimum = kind == .clearance;
        const first = try pathOf(d, v, base, "1");
        const second = try pathOf(d, v, base, if (minimum) "2" else "3");
        if (eq(first, second)) return d.fail(v, base, "{s}: {s} cannot reference itself. Pick a different element.", .{ v.record.name, first });
        const raw = val.field(v, if (minimum) "min" else "offset") orelse val.Value{ .length = 0 };
        const distance = f.length(raw) catch return d.fail(v, base, "{s}: give a distance with units, such as 100mm.", .{v.record.name});
        if (minimum) {
            if (distance < 0) return d.fail(v, base, "clearance: the minimum gap cannot be negative.", .{});
            const symbol = val.field(v, "axis").?;
            const axis = if (symbol == .symbol and symbol.symbol.len == 1) std.mem.findScalar(u8, axes, symbol.symbol[0]) else null;
            return .{ .source = v, .kind = kind, .first = first, .second = second, .axis = axis orelse return d.fail(v, base, "clearance: choose axis: :x, :y or :z.", .{}), .side = .max, .target = .min, .distance = distance, .minimum = true };
        }
        const left = try readFace(d, v, "2");
        const right = try readFace(d, v, "4");
        if (left.axis != right.axis) return d.fail(v, base, "lock: {s} uses {c} and {s} uses {c}. Choose faces on the same axis.", .{ first, axes[left.axis], second, axes[right.axis] });
        return .{ .source = v, .first = first, .second = second, .axis = left.axis, .side = left.side, .target = right.side, .distance = distance, .minimum = false };
    }
};

const State = enum { free, visiting, solved };
const Element = struct {
    name: Text,
    product: ?*api.Product = null,
    light: ?*api.Light = null,
    // Authored opening limits along the host's own X direction.
    jambs: [2]f64 = .{ 0, 0 },
    host: ?*Element = null,
    box: g.Box = .{},
    vertical: bool = true,
    fixed: ?Text = null,
    drivers: [3]?*const Rule = @splat(null),
    state: [3]State = @splat(.free),
    delta: f.V = @splat(0),
    basis: [3]f.V = undefined,
    count: usize = 0,
    column: usize = 0,
    // Model axes on which fix(...) holds this element.
    pinned: [3]bool = @splat(false),
    // Something else moves with it: its openings, or the first side of a lock.
    leads: bool = false,
    // Which rule explains this opening's horizontal position. This is
    // reoriented when a later constraint anchors the far end of a chain.
    centre_from: ?*Element = null,
    centre_via: ?*Rule = null,

    fn ownsCentre(e: *Element, column: usize) bool {
        if (e.light == null or column < e.column or column >= e.column + e.count) return false;
        return @abs(f.dot(e.basis[column - e.column], e.product.?.pose.x)) >= 1 - 1e-8;
    }

    fn explainCentre(start: *Element, other: *Element, rule: *Rule, column: usize, limit: usize) bool {
        // Usually the pivot belongs to start. After elimination it may
        // instead belong to an upstream opening. Only reverse a path that
        // reaches that actual pivot, never infer a driver from a displacement.
        var end = start;
        var hops: usize = 0;
        while (!end.ownsCentre(column)) : (hops += 1) {
            if (end == other or hops >= limit) return false;
            end = end.centre_from orelse return false;
        }
        var current = start;
        var from = other;
        var via = rule;
        while (true) {
            const next = current.centre_from;
            const previous = current.centre_via;
            current.centre_from = from;
            current.centre_via = via;
            via.centre_of = current.name;
            via.centre_binding = current.light.?.field.value.record.centre_binding;
            if (current == end) return true;
            from = current;
            current = next.?;
            via = previous.?;
        }
    }

    fn plane(e: *const Element, k: usize, side: Face) f64 {
        return switch (side) {
            .min => e.box.lo[k],
            .max => e.box.hi[k],
            .centre => (e.box.lo[k] + e.box.hi[k]) / 2,
        };
    }

    fn position(e: *const Element, x: f64, z: f64) f.V {
        const p = e.product.?;
        const pt = p.pose.pointAt(.{ x, 0, 0 });
        return .{ pt[0], pt[1], z };
    }

    // Only make directions requested by driving rules available to the
    // solver. A parent merely mentioned as a reference must not be displaced
    // to push an opening off its wall. Build an orthonormal basis starting
    // with the first requested normal, so a lone oblique plane moves squarely.
    fn enable(e: *Element, normal: f.V) void {
        if (e.count == 3) return;
        var dir = e.reach(normal);
        for (e.basis[0..e.count]) |prev| dir = f.sub(dir, f.mul(prev, f.dot(dir, prev)));
        if (f.norm(dir) <= 1e-10) return;
        e.basis[e.count] = f.unit(dir) catch return;
        e.count += 1;
    }

    // The part of a direction in which this element may move by itself.
    fn reach(e: *const Element, normal: f.V) f.V {
        if (e.fixed != null) return @splat(0);
        const p = e.product.?;
        if (e.light != null) return f.add(f.mul(p.pose.x, f.dot(normal, p.pose.x)), f.mul(f.Z, normal[2]));
        return if (heightFixed(p)) .{ normal[0], normal[1], 0 } else normal;
    }

    fn enableAll(e: *Element) void {
        for ([_]f.V{ e.product.?.pose.x, f.X, f.Y, f.Z }) |dir| e.enable(dir);
    }

    // Why no constraint can move this element in a direction. A pin is not
    // such a reason, since the author can remove it.
    fn held(e: *const Element, normal: f.V) ?Text {
        if (e.fixed) |why| return why;
        if (f.norm(e.reach(normal)) > 1e-10) return null;
        if (e.light == null) return "takes its height from a level";
        // A wall with constraints of its own carries its openings along.
        if (e.host) |host| for (host.basis[0..host.count]) |dir| {
            if (@abs(f.dot(dir, normal)) > 1e-10) return null;
        };
        return "can only slide along its wall";
    }

    fn isPinned(e: *const Element, normal: f.V) bool {
        for (normal, e.pinned) |n, pin| if (@abs(n) > 1e-10 and !pin) return false;
        return true;
    }

    fn terms(e: *const Element, row: *linear.Row, a: std.mem.Allocator, dir: f.V) !void {
        for (e.basis[0..e.count], 0..) |basis, i|
            try row.add(a, e.column + i, f.dot(dir, basis));
    }

    fn requireMovable(e: *const Element, d: *g.Diagnostic, r: *const Rule) !void {
        const p = e.product.?;
        if (e.light != null) {
            if (r.axis != 2 and @abs(p.pose.x[r.axis]) < 1 - 1e-10)
                return d.fail(r.source, &.{}, "lock: {s} must stay on its wall. Move along the wall or change its height on z.", .{e.name});
            return;
        }
        if (e.fixed) |why| return d.fail(r.source, &.{}, "lock: {s} {s}. Choose it as the reference instead.", .{ e.name, why });
        if (r.axis == 2 and heightFixed(p)) return d.fail(r.source, &.{}, "lock: {s} already has a level controlling its height. Change the level or lock x or y.", .{e.name});
    }

    // An opening with no driver on this axis follows its host. An explicit
    // driver replaces that inherited movement, never adds a second shift.
    fn resolve(e: *Element, d: *g.Diagnostic, items: *Elements, k: usize, via: *const Rule, depth: usize) anyerror!f64 {
        if (e.state[k] == .solved) return e.delta[k];
        if (e.state[k] == .visiting) {
            var chain = std.Io.Writer.Allocating.init(d.a);
            var current = e;
            try chain.writer.writeAll(e.name);
            while (true) {
                current = if (current.drivers[k]) |rule| items.getPtr(rule.second).? else current.host.?;
                try chain.writer.print(" → {s}", .{current.name});
                if (current == e) break;
            }
            return d.fail(via.source, &.{}, "Circular lock on {c}: {s}. Remove one lock in this chain.", .{ axes[k], chain.written() });
        }
        if (depth >= 128) return d.fail(via.source, &.{}, "lock: the chain at {s} exceeds 128 links.", .{e.name});
        e.state[k] = .visiting;
        if (e.drivers[k]) |r| {
            const other = items.getPtr(r.second).?;
            const by = try other.resolve(d, items, k, r, depth + 1);
            e.delta[k] = other.plane(k, r.target) + by + r.distance - e.plane(k, r.side);
            if (!std.math.isFinite(e.delta[k])) return d.fail(r.source, &.{}, "lock: the offset for {s} is too large.", .{r.first});
        } else if (e.host) |host| e.delta[k] = try host.resolve(d, items, k, via, depth + 1);
        e.state[k] = .solved;
        return e.delta[k];
    }
};
const Elements = std.StringHashMapUnmanaged(Element);

const Datum = struct {
    point: f.V,
    // Null identifies a point. Planes have a signed unit normal, independent
    // of the view direction, so a positive offset means the same after orbit.
    normal: ?f.V = null,

    fn bound(e: *const Element, k: usize, side: Face) Datum {
        var point: f.V = @splat(0);
        point[k] = e.plane(k, side);
        return .{ .point = point, .normal = directions[k] };
    }

    fn of(d: *g.Diagnostic, r: *const Rule, e: *const Element, key: Text) !Datum {
        const p = e.product.?;
        const wall = if (p.host) |h| h.wall else null;
        const opening = e.light != null;
        const bottom = e.box.lo[2];
        const top = e.box.hi[2];
        if (eq(key, "centre")) {
            if (!e.vertical) return d.fail(r.source, &.{}, "{s} is roof-trimmed. Select an X or Y reference.", .{e.name});
            if (opening) return .{ .point = e.position((e.jambs[0] + e.jambs[1]) / 2, (bottom + top) / 2) };
            if (wall) |w| return .{ .point = e.position(w.length / 2, (bottom + top) / 2) };
            return .{ .point = f.mul(f.add(e.box.lo, e.box.hi), 0.5) };
        }
        if (opening) {
            const start = val.known(key, "left start_jamb left_jamb start_sill start_head");
            if (start or val.known(key, "right end_jamb right_jamb end_sill end_head")) {
                const corner = val.known(key, "start_sill start_head end_sill end_head");
                return .{
                    .point = e.position(e.jambs[@intFromBool(!start)], if (val.known(key, "start_head end_head")) top else bottom),
                    .normal = if (corner) null else p.pose.x,
                };
            }
            if (eq(key, "head")) return bound(e, 2, .max);
            if (eq(key, "sill")) return bound(e, 2, .min);
        } else if (wall) |w| {
            if (val.known(key, "start end")) {
                const z = p.host.?.from.level orelse return d.fail(r.source, &.{}, "{s} has no flat base for .{s}. Use .axis or a model-axis reference.", .{ e.name, key });
                return .{ .point = e.position(if (eq(key, "start")) 0 else w.length, z) };
            }
            if (val.known(key, "exterior interior")) {
                const y = if (eq(key, "exterior")) w.right else w.left();
                return .{ .point = p.pose.pointAt(.{ 0, y, 0 }), .normal = f.cross(f.Z, p.pose.x) };
            }
        }
        if (eq(key, "axis") and !opening and (wall != null or p.definition != null)) {
            if (f.norm(f.sub(p.pose.z, f.Z)) > 1e-8) return d.fail(r.source, &.{}, "{s}.axis needs an upright element. Select a model-axis reference instead.", .{e.name});
            return .{ .point = p.pose.origin, .normal = f.cross(f.Z, p.pose.x) };
        }
        if (eq(key, "left")) return bound(e, 0, .min);
        if (eq(key, "right")) return bound(e, 0, .max);
        if (eq(key, "front")) return bound(e, 1, .min);
        if (eq(key, "back")) return bound(e, 1, .max);
        if (!e.vertical and val.known(key, "base bottom top min_z centre_z max_z"))
            return d.fail(r.source, &.{}, "{s} is roof-trimmed. Use an X or Y reference.", .{e.name});
        if (val.known(key, "base bottom")) return bound(e, 2, .min);
        if (eq(key, "top")) return bound(e, 2, .max);
        if (key.len > 2 and key[key.len - 2] == '_') {
            if (std.mem.findScalar(u8, axes, key[key.len - 1])) |k|
                if (std.meta.stringToEnum(Face, key[0 .. key.len - 2])) |side| return bound(e, k, side);
        }
        if (dimension(key)) return d.fail(r.source, &.{}, "{s}.{s} is a size. Use equal for sizes, or select positions such as .centre_x.", .{ e.name, key });
        return d.fail(r.source, &.{}, "{s} has no .{s} reference. {s}", .{ e.name, key, if (opening) @as(Text, "Select a jamb, .head or .sill.") else if (wall != null) "Select .start, .end, .axis, .exterior or .interior." else "Select a bound such as .min_x, .centre_y or .top." });
    }
};

fn dimension(key: Text) bool {
    return val.known(key, "width depth height");
}

fn heightFixed(p: *const api.Product) bool {
    if (p.host != null or p.level != null) return true;
    for (p.children.items) |child| if (heightFixed(child)) return true;
    return false;
}

pub fn shape(p: *const api.Product, box: *g.Box) bool {
    if (p.host != null) return false;
    if (p.definition) |def| for (def.body) |solid| {
        var s = solid;
        s.pose = p.pose.compose(s.pose);
        const b = s.box();
        box.add(b.lo);
        box.add(b.hi);
    };
    for (p.children.items) |child| if (!shape(child, box)) return false;
    return true;
}

fn describe(m: *api.Assembly, p: *api.Product, e: *Element) !void {
    if (p.host) |h| {
        const ring = if (h.wall) |w| try w.outline(m.a, w.right, w.width) else h.ring;
        const slab = eq(p.class, "IfcSlab");
        e.vertical = slab or (h.from.level != null and h.to.level != null);
        if (!e.vertical) e.fixed = "is trimmed to a roof";
        if (h.join_group) e.fixed = "belongs to a wall join group";
        const z = if (slab) p.pose.origin[2] else h.from.level orelse 0;
        const top = if (slab) z + h.height else h.to.level orelse z;
        for (ring) |q| {
            var a = p.pose.pointAt(.{ q[0], q[1], 0 });
            a[2] = z;
            e.box.add(a);
            a[2] = top;
            e.box.add(a);
        }
    } else if (!shape(p, &e.box)) return;
    e.product = p;
}

fn freeze(items: *Elements, m: *api.Assembly, p: *api.Product, reason: Text) !void {
    var root = p;
    while (root.parent) |parent| root = parent;
    if (items.getPtr(try root.name(m.a))) |e| e.fixed = reason;
}
fn translate(p: *api.Product, delta: f.V) void {
    p.pose.origin = f.add(p.pose.origin, delta);
    if (p.host) |h| if (h.wall) |*w| {
        w.a = plan.along(w.a, delta[0..2].*, 1);
        w.b = plan.along(w.b, delta[0..2].*, 1);
    };
    for (p.children.items) |child| translate(child, delta);
}

// After a failed lookup, look for the same path inside a repeated or
// nested assembly. Only suggest complete, selectable names from this model.
fn examplePath(m: *api.Assembly, name: Text) !?Text {
    const tail = std.mem.cutPrefix(u8, name, "*/") orelse name;
    if (tail.len == 0) return null;
    const suffix = try std.mem.concat(m.a, u8, &.{ "/", tail });
    for (m.products.items) |p| {
        if (p.fill != null or (p.parent != null and (p.host == null or p.host.?.wall == null))) continue;
        const path = try p.name(m.a);
        if (std.mem.endsWith(u8, path, suffix)) return path;
        const host = p.host orelse continue;
        if (host.wall == null or host.from.level == null) continue;
        for (host.lights.items) |*light| {
            const parts = try std.mem.concat(m.a, Text, &.{ p.path, &.{light.field.name} });
            const opening = try display(m.a, parts);
            if (std.mem.endsWith(u8, opening, suffix)) return opening;
        }
    }
    return null;
}

/// The elements that rules can name: those they do, or all in the model.
fn gather(m: *api.Assembly, all: bool) !Elements {
    const d = m.diag;
    var items: Elements = .empty;
    for (m.rules.items) |r| for ([_]Text{ r.first, r.second }) |name| {
        try items.put(m.a, name, .{ .name = name });
    };
    if (all) for (m.products.items) |p| {
        const name = try p.name(m.a);
        try items.put(m.a, name, .{ .name = name });
    };
    // No insertions past this point. Pointers into the map are stable.
    for (m.products.items) |p| {
        // Inside an assembly a wall stays with its parent, but its hosted
        // openings still have independent positions along that wall. A solved
        // model has its openings as products too. They are read as lights.
        if (p.fill != null or p.opening != null or (p.parent != null and (p.host == null or p.host.?.wall == null))) continue;
        const host = items.getPtr(try p.name(m.a));
        if (host) |e| {
            try describe(m, p, e);
            if (p.parent != null) e.fixed = "belongs to an assembly";
        }
        const h = p.host orelse continue;
        const wall = h.wall orelse continue;
        for (h.lights.items) |*light| {
            const path = try std.mem.concat(m.a, Text, &.{ p.path, &.{light.field.name} });
            const e = items.getPtr(try display(m.a, path)) orelse continue;
            const s = m.lightShape(light.field.value, path) catch |err| return d.explain(light.field.value, path, err);
            const z = h.from.level orelse continue;
            for ([_]f64{ s.x, s.x + s.width }) |x| for ([_]f64{ wall.right, wall.left() }) |y| {
                var a = p.pose.pointAt(.{ x, y, 0 });
                a[2] = z + s.sill;
                e.box.add(a);
                a[2] += s.height;
                e.box.add(a);
            };
            e.product = p;
            e.light = light;
            e.host = host;
            e.jambs = .{ s.x, s.x + s.width };
        }
    }
    for (m.links.items) |link| {
        try freeze(&items, m, link.from, "is connected by feed");
        try freeze(&items, m, link.to, "is connected by feed");
    }
    for (m.cuts.items) |cut| for (cut.targets.items) |p| try freeze(&items, m, p, "belongs to a cut group");
    for (m.rules.items) |*r| {
        for ([_]Text{ r.first, r.second }) |name| {
            const e = items.getPtr(name).?;
            if (e.product == null) {
                if (try examplePath(m, name)) |path|
                    return d.fail(r.source, &.{}, "{s}: cannot find \"{s}\" here. Include the instance in the path. For example, \"{s}\" is a match from the top level.", .{ r.source.record.name, name, path });
                return d.fail(r.source, &.{}, "{s}: cannot find a single element named \"{s}\". Check the path or whether the element is switched off. For a door or window name its opening.", .{ r.source.record.name, name });
            }
            if (r.axis == 2 and !e.vertical) return d.fail(r.source, &.{}, "{s} is roof-trimmed. Use a horizontal axis or reference a level instead.", .{name});
        }
        if (r.kind != .lock) continue;
        const e = items.getPtr(r.first).?;
        try e.requireMovable(d, r);
        if (e.drivers[r.axis]) |prev| return d.fail(r.source, &.{}, "{s} is already locked to {s} on {c}. Remove that lock before locking it to {s}.", .{ r.first, prev.second, axes[r.axis], r.second });
        e.drivers[r.axis] = r;
    }
    return items;
}

// (second displacement - first displacement) dot normal = required change.
// A pin uses the world origin as its first term. The scalar equation is
// shared by model bounds, wall-local planes and point coordinates.
const Equation = struct {
    first: ?*Element,
    second: *Element,
    normal: f.V,
    change: f64,
    rule: *Rule,

    fn terms(q: Equation, a: std.mem.Allocator) !linear.Row {
        var row = linear.Row{ .rhs = q.change };
        // The opening's variables are relative to its host. Expanding both
        // sides here also cancels the common host of neighbouring openings.
        const opposite = f.mul(q.normal, -1);
        try q.second.terms(&row, a, q.normal);
        if (q.first) |first| try first.terms(&row, a, opposite);
        if (q.second.host) |host| try host.terms(&row, a, q.normal);
        if (q.first) |first| if (first.host) |host| try host.terms(&row, a, opposite);
        return row;
    }

    fn insert(q: Equation, d: *g.Diagnostic, system: *linear.System) !void {
        var row = try q.terms(d.a);
        const before = system.pivots.items.len;
        try q.check(d, try system.insert(&row));
        if (q.first == null or system.pivots.items.len == before) return;
        const column = system.pivots.items[before].column;
        if (!q.second.explainCentre(q.first.?, q.rule, column, before))
            _ = q.first.?.explainCentre(q.second, q.rule, column, before);
    }

    fn check(q: Equation, d: *g.Diagnostic, mismatch: f64) !void {
        const r = q.rule;
        if (!std.math.isFinite(mismatch)) return d.fail(r.source, &.{}, "{s}: the offset for {s} is too large.", .{ @tagName(r.kind), q.second.name });
        if (@abs(mismatch) <= plan.eps) return;
        if (r.kind == .fix)
            return d.fail(r.source, &.{}, "Cannot keep {s} fixed. The other constraints require a change of {d} mm. Release a pin or change the geometry.", .{ r.first, g.mm(@abs(mismatch)) });
        if (r.kind == .constrain or r.kind == .@"align") {
            return d.fail(r.source, &.{}, "Cannot keep a {d} mm offset between {s}.{s} and {s}.{s}. Off by {d} mm. {s}", .{ g.mm(r.distance), r.first, r.first_feature.?, r.second, r.second_feature.?, g.mm(@abs(mismatch)), try q.cause(d.a) });
        }
        if (r.kind == .lock)
            return d.fail(r.source, &.{}, "Cannot lock {s}.{s}_{c} to {s}.{s}_{c}. Off by {d} mm. {s}", .{ r.first, @tagName(r.side), axes[r.axis], r.second, @tagName(r.target), axes[r.axis], g.mm(@abs(mismatch)), try q.cause(d.a) });
        return d.fail(r.source, &.{}, "Cannot satisfy {s} between {s}.{s} and {s}.{s}. Off by {d} mm. {s}", .{ @tagName(r.kind), r.first, r.first_feature.?, r.second, r.second_feature.?, g.mm(@abs(mismatch)), try q.cause(d.a) });
    }

    // Say what holds each side and what to change. Only suggest removing a
    // pin when there is one, and when removing it would free the element.
    fn cause(q: Equation, a: std.mem.Allocator) error{OutOfMemory}!Text {
        const lock = q.rule.kind == .lock;
        const sides = [_]*const Element{ q.first.?, q.second };
        const held = [_]?Text{ if (lock) "is the reference of this lock" else sides[0].held(q.normal), sides[1].held(q.normal) };
        const adjust: Text = if (q.rule.kind == .coincident) "remove this rule" else "adjust the offset";
        if (held[0] != null and held[1] != null) {
            const level = sides[0].fixed == null and sides[1].fixed == null and sides[0].light == null and sides[1].light == null;
            return std.fmt.allocPrint(a, "Constraints cannot move either: {s} {s} and {s} {s}. Change {s} or {s}.", .{ sides[0].name, held[0].?, sides[1].name, held[1].?, if (level) @as(Text, "a level") else "where one is placed", adjust });
        }
        var text: Text = "";
        var pin: ?Text = null;
        var free: ?Text = null;
        for (sides, held) |e, why| {
            if (why) |reason| {
                text = try std.fmt.allocPrint(a, "Constraints cannot move {s}: it {s}. ", .{ e.name, reason });
            } else if (e.isPinned(q.normal)) {
                if (pin != null) return std.fmt.allocPrint(a, "Both are pinned by fix. Unpin one or {s}.", .{adjust});
                pin = e.name;
            } else {
                if (free != null) return std.fmt.allocPrint(a, "Other rules already set this distance. Remove one or {s}.", .{adjust});
                free = e.name;
            }
        }
        if (free) |name| text = try std.fmt.allocPrint(a, "{s}Other rules already place {s}. ", .{ text, name });
        if (pin) |name| return std.fmt.allocPrint(a, "{s}{s} is pinned by fix. Unpin it or {s}.", .{ text, name, adjust });
        return std.fmt.allocPrint(a, "{s}Remove one or {s}.", .{ text, adjust });
    }
};

fn addEquations(m: *api.Assembly, equations: *std.ArrayList(Equation), rule: *Rule, a: ?*Element, b: *Element, from: Datum, to: Datum) !void {
    if (from.normal) |n| if (to.normal) |other| {
        if (f.norm(f.cross(n, other)) > 1e-8) {
            if (rule.kind == .fix)
                return m.diag.fail(rule.source, &.{}, "Cannot turn the fixed plane {s}.{s}. Free its orientation or select a point instead.", .{ rule.first, rule.first_feature.? });
            return m.diag.fail(rule.source, &.{}, "{s}: {s}.{s} and {s}.{s} are not parallel. Choose parallel faces or align the axes first.", .{ @tagName(rule.kind), rule.first, rule.first_feature.?, rule.second, rule.second_feature.? });
        }
    };
    const dir = from.normal orelse to.normal;
    if (dir == null and rule.distance != 0)
        return m.diag.fail(rule.source, &.{}, "A distance between two points needs a direction. Choose a face such as .centre_x or make the points coincident.", .{});
    const normals: []const f.V = if (dir) |n| &.{n} else &directions;
    for (normals) |n| {
        const change = f.dot(f.sub(from.point, to.point), n) + rule.distance;
        if (rule.kind != .lock) if (a) |e| e.enable(n);
        b.enable(n);
        if (rule.kind == .fix) for (&b.pinned, n) |*pin, x| {
            if (@abs(x) > 1e-10) pin.* = true;
        };
        try equations.append(m.a, .{ .first = a, .second = b, .normal = n, .change = change, .rule = rule });
    }
}

// This also enables the directions in which the rules may move each element.
fn equationsOf(m: *api.Assembly, items: *Elements, original: ?[]const Datum) ![]const Equation {
    const d = m.diag;
    var equations: std.ArrayList(Equation) = .empty;
    for (m.rules.items, 0..) |*r, i| {
        const a = items.getPtr(r.first).?;
        const b = items.getPtr(r.second).?;
        switch (r.kind) {
            .fix => {
                if (r.first_feature) |key| {
                    if (dimension(key)) {
                        const valid = if (a.light != null) !eq(key, "depth") else @import("shape_rules.zig").box(a.product.?) != null;
                        if (!valid) return d.fail(r.source, &.{}, "fix: {s}.{s} needs a single box or the width or height of a wall opening.", .{ r.first, key });
                        continue;
                    }
                    const now = try Datum.of(d, r, a, key);
                    try addEquations(m, &equations, r, null, a, if (original) |before| before[i] else now, now);
                } else {
                    const origin = Datum{ .point = @splat(0) };
                    try addEquations(m, &equations, r, null, a, origin, origin);
                }
            },
            .lock => try addEquations(m, &equations, r, b, a, Datum.bound(b, r.axis, r.target), Datum.bound(a, r.axis, r.side)),
            .@"align", .constrain, .coincident => try addEquations(m, &equations, r, a, b, try Datum.of(d, r, a, r.first_feature.?), try Datum.of(d, r, b, r.second_feature.?)),
            else => {},
        }
    }
    return equations.items;
}

fn number(items: *Elements) usize {
    var columns: usize = 0;
    var it = items.valueIterator();
    while (it.next()) |e| {
        e.column = columns;
        columns += e.count;
    }
    return columns;
}

fn translations(m: *api.Assembly, items: *Elements, original: ?[]const Datum) !void {
    const d = m.diag;
    const equations = try equationsOf(m, items, original);
    var system = try linear.System.init(m.a, number(items));
    // Pins are hard conditions wherever authored. Process directed locks next
    // so mixed declarations always preserve the old follower direction.
    for (equations) |q| if (q.rule.kind == .fix) try q.insert(d, &system);
    for (equations) |q| if (q.rule.kind == .lock) try q.insert(d, &system);
    for (equations) |q| if (q.rule.kind != .fix and q.rule.kind != .lock) try q.insert(d, &system);
    const answer = try system.answer();
    var it = items.valueIterator();
    while (it.next()) |e| {
        e.delta = @splat(0);
        for (e.basis[0..e.count], 0..) |dir, j| e.delta = f.add(e.delta, f.mul(dir, answer[e.column + j]));
    }
    it = items.valueIterator();
    while (it.next()) |e| if (e.host) |host| {
        e.delta = f.add(e.delta, host.delta);
    };
    // Never write a model if ill-conditioned inputs lost the requested fit.
    for (equations) |q| {
        const delta = if (q.first) |e| f.sub(q.second.delta, e.delta) else q.second.delta;
        try q.check(d, q.change - f.dot(delta, q.normal));
    }
}

/// For each element, the directions in which one more rule could still move
/// it. What holds it is what holds it in solve: a join, a feed, a level, a
/// wall around an opening, a pin, or rules that lead to one of those.
pub const Freedom = std.StringHashMapUnmanaged([]const f.V);

/// Reads a solved model, for the preview.
pub fn freedom(m: *api.Assembly) !Freedom {
    var items = try gather(m, true);
    const equations = try equationsOf(m, &items, null);
    for (m.rules.items) |r| if (r.kind == .lock) {
        items.getPtr(r.second).?.leads = true;
    };
    var it = items.valueIterator();
    while (it.next()) |e| if (e.host) |host| {
        host.leads = true;
    };
    var result: Freedom = .empty;
    var scratch = std.heap.ArenaAllocator.init(m.a);
    defer scratch.deinit();
    // A new rule makes only its own two elements available to the solver.
    // Freeing one that leads would seem to free all that go with it, so each
    // of those takes a system of its own. The others do not affect each other.
    it = items.valueIterator();
    while (it.next()) |e| if (e.product != null and !e.leads) e.enableAll();
    try probe(m.a, scratch.allocator(), &items, equations, null, &result);
    it = items.valueIterator();
    while (it.next()) |e| {
        if (e.product == null or !e.leads) continue;
        const before = e.count;
        e.enableAll();
        if (e.count == 0) {
            try result.put(m.a, e.name, &.{});
            continue;
        }
        _ = scratch.reset(.retain_capacity);
        try probe(m.a, scratch.allocator(), &items, equations, e, &result);
        e.count = before;
    }
    return result;
}

// Express displacements on X, Y and Z in what the rules leave free. Each free
// variable then moves the element along one direction.
fn probe(a: std.mem.Allocator, scratch: std.mem.Allocator, items: *Elements, equations: []const Equation, only: ?*Element, result: *Freedom) !void {
    const columns = number(items);
    var system = try linear.System.init(scratch, columns + 1);
    for (equations) |q| {
        var row = try q.terms(scratch);
        _ = try system.insert(&row);
    }
    var it = items.valueIterator();
    while (it.next()) |e| {
        if (if (only) |one| e != one else e.product == null or e.leads) continue;
        var moves: std.AutoArrayHashMapUnmanaged(usize, f.V) = .empty;
        for (directions, 0..) |dir, k| {
            // The first term becomes the pivot, solved for the others. It is
            // in no other row, so it holds nothing and can be used again.
            system.at[columns] = null;
            var row = linear.Row{ .rhs = 0 };
            try row.add(scratch, columns, -1);
            try e.terms(&row, scratch, dir);
            if (e.host) |host| try host.terms(&row, scratch, dir);
            _ = try system.insert(&row);
            for (row.terms.items) |term| {
                const slot = try moves.getOrPut(scratch, term.column);
                if (!slot.found_existing) slot.value_ptr.* = @splat(0);
                slot.value_ptr[k] = -term.scale;
            }
        }
        var free: std.ArrayList(f.V) = .empty;
        for (moves.values()) |move| {
            var dir = move;
            for (free.items) |prev| dir = f.sub(dir, f.mul(prev, f.dot(dir, prev)));
            if (f.norm(dir) > 1e-9) try free.append(a, try f.unit(dir));
        }
        try result.put(a, e.name, free.items);
    }
}

pub fn solve(m: *api.Assembly) !void {
    const d = m.diag;
    var reshape = false;
    var bidirectional = false;
    var pins = false;
    for (m.rules.items) |r| switch (r.kind) {
        .parallel, .perpendicular, .equal => reshape = true,
        .constrain, .coincident, .@"align" => bidirectional = true,
        .fix => pins = true,
        else => {},
    };
    var original: ?[]Datum = null;
    if (reshape) {
        // A face pinned before a resize still refers to its original position.
        if (pins) {
            var before = try gather(m, false);
            original = try m.a.alloc(Datum, m.rules.items.len);
            for (m.rules.items, 0..) |*r, i| {
                if (r.kind != .fix) continue;
                const key = r.first_feature orelse continue;
                if (!dimension(key)) original.?[i] = try Datum.of(d, r, before.getPtr(r.first).?, key);
            }
        }
        try @import("shape_rules.zig").apply(m);
    }
    var items = try gather(m, false);
    // Keep lock-only behavior (including circular-chain diagnostics) intact.
    var it = items.valueIterator();
    while (it.next()) |e| for (0..3) |k| {
        _ = try e.resolve(d, &items, k, &m.rules.items[0], 0);
    };
    if (bidirectional or pins) {
        try translations(m, &items, original);
    } else for (m.rules.items) |*r| {
        if (r.kind != .lock or r.axis == 2) continue;
        const e = items.getPtr(r.first).?;
        const light = e.light orelse continue;
        r.centre_of = e.name;
        r.centre_binding = light.field.value.record.centre_binding;
    }
    for (m.rules.items) |r| {
        if (!r.minimum) continue;
        const a = items.getPtr(r.first).?;
        const b = items.getPtr(r.second).?;
        const k = r.axis;
        const gap = b.box.lo[k] + b.delta[k] - a.box.hi[k] - a.delta[k];
        if (gap + plan.eps < r.distance) {
            if (k < 2 and a.light != null and b.light != null and a.product == b.product and @abs(a.product.?.pose.x[k]) < 1 - plan.eps)
                return d.fail(r.source, &.{}, "Clearance from {s} to {s} on {c} is {d} mm. Minimum {d} mm. The openings' bounding boxes need {d} mm more on the model {c} axis. To set a distance along this wall, use constrain between .end_jamb and .start_jamb.", .{ r.first, r.second, axes[k], g.mm(gap), g.mm(r.distance), g.mm(r.distance - gap), axes[k] });
            return d.fail(r.source, &.{}, "Clearance from {s} to {s} on {c} is {d} mm. Minimum {d} mm. Increase the gap by {d} mm or check the element order.", .{ r.first, r.second, axes[k], g.mm(gap), g.mm(r.distance), g.mm(r.distance - gap) });
        }
    }
    it = items.valueIterator();
    while (it.next()) |e| {
        const p = e.product.?;
        if (e.light) |light| {
            const relative = if (e.host) |host| f.sub(e.delta, host.delta) else e.delta;
            light.shift = .{ f.dot(relative, p.pose.x), relative[2] };
        } else if (e.delta[0] != 0 or e.delta[1] != 0 or e.delta[2] != 0) translate(p, e.delta);
    }
}

fn model(a: std.mem.Allocator, text: Text, diag: *@import("eval.zig").Diagnostic) !api.Assembly {
    const eval = @import("eval.zig");
    const path = "geometry-refs.slopifc";
    const raw = try eval.evaluateWithOverlays(a, std.testing.io, path, diag, &.{.{ .path = path, .source = text }});
    return api.resolveWith(a, raw, diag, null);
}

test "geometry refs distance follows a reversed oblique wall and a point follows the jamb" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: @import("eval.zig").Diagnostic = .{};
    const m = try model(arena.allocator(),
        \\g = level("G", 0m)
        \\w = wall((6m, 8m), (0m, 0m), 250mm, from: g, to: g + 3m)
        \\a = ref("front/a")
        \\b = ref("front/b")
        \\p = part(kind: :column, body: box(100mm, 100mm, 1m))
        \\x = opening(1m, 2m) |> at(1m)
        \\y = opening(1m, 1m, sill: 1m) |> at(4m)
        \\assemble(front: w |> host({a: x, b: y}), post: p)
        \\  |> constrain(a.end_jamb, b.start_jamb, distance: 300mm)
        \\  |> coincident(b.start_head, ref("post").centre)
    , &diag);
    const ps = m.products.items;
    const gap = f.dot(f.sub(ps[3].pose.origin, ps[2].pose.origin), ps[0].pose.x) - 1;
    try std.testing.expectApproxEqAbs(0.3, gap, 1e-9);
    const corner = ps[0].pose.pointAt(.{ 1.8, 0, 2 });
    var box: g.Box = .{};
    try std.testing.expect(shape(ps[1], &box));
    const centre = f.mul(f.add(box.lo, box.hi), 0.5);
    try std.testing.expectApproxEqAbs(0.0, f.norm(f.sub(corner, centre)), 1e-9);
}

test "geometry refs pin the second end of a chain and preserve an old lock and clearance" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: @import("eval.zig").Diagnostic = .{};
    const m = try model(arena.allocator(),
        \\p = part(kind: :column, body: box(1m, 1m, 1m))
        \\assemble(a:p, b:p, c:p |> move(8m,1m), d:p)
        \\  |> constrain(ref("a").right, ref("b").left, distance: 1m)
        \\  |> align(ref("b").centre_x, ref("c").centre_x, offset: 3m)
        \\  |> fix(ref("c").min_x)
        \\  |> lock("d", :min_x, "a", :max_x, offset: 100mm)
        \\  |> clearance("a", "d", axis: :x, min: 100mm)
        \\  |> align(ref("d").centre_y, ref("c").centre_y)
    , &diag);
    for (m.products.items, [_]f64{ 3, 5, 8, 4.1 }) |p, x| {
        var box: g.Box = .{};
        try std.testing.expect(shape(p, &box));
        try std.testing.expectApproxEqAbs(x, box.lo[0], 1e-9);
        try std.testing.expectApproxEqAbs(0.0, box.lo[1], 1e-9);
    }
}

test "geometry refs pin a face at its original position across a size change" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: @import("eval.zig").Diagnostic = .{};
    const m = try model(arena.allocator(),
        \\p = part(kind: :column, body: box(1m, 1m, 1m))
        \\q = part(kind: :column, body: box(2m, 1m, 1m))
        \\assemble(a:p, b:q)
        \\  |> equal(ref("b").width, ref("a").width)
        \\  |> fix(ref("a").max_x)
    , &diag);
    var box: g.Box = .{};
    try std.testing.expect(shape(m.products.items[0], &box));
    try std.testing.expectApproxEqAbs(1.0, box.hi[0], 1e-9);
    try std.testing.expectApproxEqAbs(-1.0, box.lo[0], 1e-9);
}

test "missing instance paths and projected opening clearances say how to correct the reference" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const base =
        \\g = level("G", 0m)
        \\w = wall((0m, 0m), (6m, 0m), 330mm, from: g, to: g + 3m)
        \\door = opening(1m, 2m) |> at(1.2m)
        \\bay = opening(1.8m, 1.8m, sill: 600mm) |> at(3.2m)
        \\front = assemble(front: w |> host({door: door, bay: bay}))
        \\assemble(repeat(2, i -> front |> move(i * 6m, 0m))) |> place(turn: -20deg)
        \\  |>
    ;
    for ([_][2]Text{
        .{ "fix(ref(\"front/door\"))", "\"0/front/door\"" },
        .{ "fix(ref(\"front\"))", "\"0/front\"" },
        .{ "fix(ref(\"ont/door\"))", "Check the path" },
        .{ "clearance(\"1/front/door\", \"1/front/bay\", axis: :x, min: 500mm)", "model x axis" },
    }) |example| {
        var diag: @import("eval.zig").Diagnostic = .{};
        const src = try std.mem.concat(arena.allocator(), u8, &.{ base, " ", example[0] });
        try std.testing.expectError(error.InvalidGeometry, model(arena.allocator(), src, &diag));
        try std.testing.expect(std.mem.find(u8, diag.message, example[1]) != null);
    }
}

test "geometry refs report conflicts, incompatible references and mismatches in millimetres" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const base =
        \\p = part(kind: :column, body: box(1m,1m,1m))
        \\a = ref("a")
        \\b = ref("b")
        \\assemble(a:p, b:p |> move(3m,0m))
        \\  |>
    ;
    for ([_][2]Text{
        .{ "align(a.max_x, b.min_x) |> fix(a) |> fix(b)", "Off by 2000 mm" },
        .{ "constrain(a.max_x, b.min_x, distance: 200mm) |> fix(a) |> fix(b)", "200 mm offset between a.max_x and b.min_x. Off by 1800 mm. Both are pinned by fix. Unpin one or adjust the offset." },
        .{ "align(a.max_x, b.min_x) |> align(b.min_x, a.max_x, offset: 500mm)", "Off by 500 mm" },
        .{ "align(a.max_x, b.min_y)", "not parallel" },
        .{ "align(a.sill, b.min_z)", "a has no .sill" },
        .{ "constrain(a.centre, b.centre, distance: 5mm)", "needs a direction" },
        .{ "align(a, b)", "select a feature" },
    }) |example| {
        var diag: @import("eval.zig").Diagnostic = .{};
        const src = try std.mem.concat(arena.allocator(), u8, &.{ base, " ", example[0] });
        try std.testing.expectError(error.InvalidGeometry, model(arena.allocator(), src, &diag));
        try std.testing.expect(std.mem.find(u8, diag.message, example[1]) != null);
    }
}

test "geometry refs name what holds each side, and only suggest unpinning a pin" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const base =
        \\p = part(kind: :pump, body: box(1m, 1m, 1m))
        \\g = level("G", 0m)
        \\w = (a, b) -> wall(a, b, 200mm, from: g, to: g + 3m)
        \\fed = {pump: p, tank: p |> move(1m, 0m), post: p |> move(6m, 0m)}
        \\pump = ref("pump")
        \\tank = ref("tank")
        \\post = ref("post")
        \\
    ;
    const both = "Constraints cannot move either: pump is connected by feed and tank is connected by feed. Change where one is placed or ";
    for ([_][2]Text{
        .{ "assemble(fed) |> feed(\"pump\", \"tank\") |> constrain(pump.max_x, tank.min_x, distance: 500mm)", both ++ "adjust the offset." },
        // The feed still holds a product whose pin is removed.
        .{ "assemble(fed) |> feed(\"pump\", \"tank\") |> fix(pump) |> constrain(pump.max_x, tank.min_x, distance: 500mm)", both ++ "adjust the offset." },
        .{ "assemble(fed) |> feed(\"pump\", \"tank\") |> coincident(pump.centre, tank.centre)", both ++ "remove this rule." },
        .{ "assemble(fed) |> feed(\"pump\", \"tank\") |> fix(post) |> align(post.min_x, tank.max_x)", "Constraints cannot move tank: it is connected by feed. post is pinned by fix. Unpin it or adjust the offset." },
        .{ "assemble(fed) |> feed(\"pump\", \"tank\") |> align(tank.max_x, post.min_x) |> align(pump.max_x, post.min_x)", "Constraints cannot move pump: it is connected by feed. Other rules already place post. Remove one or adjust the offset." },
        .{ "assemble(fed) |> feed(\"pump\", \"tank\") |> lock(\"pump\", :max_x, \"tank\", :min_x)", "lock: pump is connected by feed. Choose it as the reference instead." },
        .{ "assemble(fed) |> fix(pump) |> fix(post) |> lock(\"post\", :min_x, \"pump\", :max_x)", "Cannot lock post.min_x to pump.max_x. Off by 5000 mm. Constraints cannot move pump: it is the reference of this lock. post is pinned by fix. Unpin it or adjust the offset." },
        // A pin on y does not hold x.
        .{ "assemble(fed) |> fix(post.min_y) |> align(pump.max_x, post.min_x) |> align(pump.max_x, post.min_x, offset: 1m)", "Off by 1000 mm. Other rules already set this distance. Remove one or adjust the offset." },
        .{ "assemble(front: w((0m, 0m), (4m, 0m)), back: w((0m, 3m), (4m, 3m))) |> constrain(ref(\"front\").base, ref(\"back\").base, distance: 1m)", "Constraints cannot move either: front takes its height from a level and back takes its height from a level. Change a level or adjust the offset." },
        .{ "assemble(walls: join({a: w((0m, 0m), (4m, 0m)), b: w((4m, 0m), (4m, 4m))}), post: p) |> fix(post) |> align(post.min_x, ref(\"walls/b\").max_x)", "Constraints cannot move walls/b: it belongs to a wall join group. post is pinned by fix. Unpin it or adjust the offset." },
        .{ "assemble(front: w((0m, 0m), (4m, 0m)) |> host({d: opening(1m, 2m) |> at(1m)}), post: p) |> fix(post) |> align(post.centre_y, ref(\"front/d\").centre_y)", "Constraints cannot move front/d: it can only slide along its wall. post is pinned by fix. Unpin it or adjust the offset." },
    }) |example| {
        var diag: @import("eval.zig").Diagnostic = .{};
        const src = try std.mem.concat(arena.allocator(), u8, &.{ base, example[0] });
        try std.testing.expectError(error.InvalidGeometry, model(arena.allocator(), src, &diag));
        errdefer std.debug.print("{s}\n", .{diag.message});
        try std.testing.expect(std.mem.endsWith(u8, diag.message, example[1]));
    }
    // Following the advice for a pin does free that side.
    var diag: @import("eval.zig").Diagnostic = .{};
    _ = try model(arena.allocator(), base ++ "assemble(fed) |> feed(\"pump\", \"tank\") |> align(post.min_x, tank.max_x)", &diag);
}

test "freedom is what a join, a level, a feed, a pin or a chain of rules leaves" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base =
        \\g = level("G", 0m)
        \\w = (a, b) -> wall(a, b, 200mm, from: g, to: g + 3m)
        \\p = part(kind: :pump, body: box(1m, 1m, 1m))
        \\d = {d: opening(1m, 2m) |> at(1m)}
        \\s = {
        \\  room: join({a: w((0m, 0m), (6m, 0m)) |> host(d), b: w((6m, 0m), (6m, 4m))}),
        \\  free: w((0m, 9m), (4m, 12m)) |> host(d),
        \\  pump: p |> move(0m, 20m), tank: p |> move(1m, 20m),
        \\  x: p |> move(10m, 0m), y: p |> move(12m, 0m), z: p |> move(14m, 0m)
        \\}
        \\x = ref("x")
        \\y = ref("y")
        \\z = ref("z")
        \\assemble(s) |> feed("pump", "tank")
        \\
    ;
    const slope = f.V{ 0.8, 0.6, 0 };
    const Case = struct { rules: Text = "", name: Text, free: []const f.V = &.{}, held: []const f.V = &.{} };
    for ([_]Case{
        .{ .name = "room/a", .held = &directions },
        .{ .name = "room/a/d", .free = &.{ f.X, f.Z }, .held = &.{f.Y} },
        .{ .name = "free", .free = &.{ f.X, f.Y }, .held = &.{f.Z} },
        // The wall is free, but a rule on the opening alone leaves it there.
        .{ .name = "free/d", .free = &.{ slope, f.Z }, .held = &.{.{ -0.6, 0.8, 0 }} },
        .{ .name = "pump", .held = &directions },
        .{ .name = "x", .free = &directions },
        .{ .rules = "|> fix(x.min_x)", .name = "x", .free = &.{ f.Y, f.Z }, .held = &.{f.X} },
        // A chain moves as one, until something holds it.
        .{ .rules = "|> align(x.min_x, y.min_x) |> align(y.min_x, z.min_x)", .name = "z", .free = &directions },
        .{ .rules = "|> align(x.min_x, y.min_x) |> align(y.min_x, z.min_x) |> fix(x)", .name = "z", .free = &.{f.Y}, .held = &.{f.X} },
        .{ .rules = "|> align(ref(\"room/b\").min_x, x.min_x)", .name = "x", .free = &.{f.Y}, .held = &.{f.X} },
        // A lock never moves its reference, which can still move by a rule of its own.
        .{ .rules = "|> lock(\"y\", :min_x, \"x\", :max_x)", .name = "y", .free = &.{f.Y}, .held = &.{f.X} },
        .{ .rules = "|> lock(\"y\", :min_x, \"x\", :max_x)", .name = "x", .free = &directions },
        .{ .rules = "|> align(ref(\"room/a\").start, ref(\"room/a/d\").start_jamb)", .name = "room/a/d", .free = &.{f.Z}, .held = &.{f.X} },
    }) |case| {
        var diag: @import("eval.zig").Diagnostic = .{};
        errdefer std.debug.print("{s} {s}: {s}\n", .{ case.name, case.rules, diag.message });
        var m = try model(a, try std.mem.concat(a, u8, &.{ base, "  ", case.rules }), &diag);
        const free = (try freedom(&m)).get(case.name).?;
        for ([_][]const f.V{ case.free, case.held }, [_]bool{ true, false }) |dirs, expected| for (dirs) |dir| {
            var moves = false;
            for (free) |own| moves = moves or @abs(f.dot(own, dir)) > 1e-8;
            try std.testing.expectEqual(expected, moves);
        };
    }
}
