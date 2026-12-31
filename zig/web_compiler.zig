//! The compiler for a web page, as WebAssembly with the slopifc engine inside.
//! How the page calls it is in page.zig.
const std = @import("std");
const eval = @import("eval.zig");
const page = @import("page.zig");
const design = @import("design.zig");
const view = @import("preview.zig");
const reports = @import("schedules.zig");

fn quiet(comptime _: std.log.Level, comptime _: @EnumLiteral(), comptime _: []const u8, _: anytype) void {}
pub const std_options: std.Options = .{ .logFn = quiet };

/// The folder that the files of the project are in, as far as the compiler knows.
const root = "/project/";
fn local(name: []const u8) []const u8 {
    return std.mem.cutPrefix(u8, name, root) orelse name;
}
var refused = false;

/// Whether the last answer is what is wrong with the program.
export fn failed() bool {
    return refused;
}
/// What the view draws, see preview.zig.
export fn preview(len: usize) usize {
    return answer(len, .preview);
}
/// The interactive view can keep local meshes from its previous drawing.
export fn redraw(len: usize) usize {
    return answer(len, .redraw);
}
/// Where the products are, for measure.js. It reads a preview the same way.
export fn measure(len: usize) usize {
    return answer(len, .measure);
}
/// Index the displayed project without rebuilding its IFC geometry.
export fn measure_base(len: usize) usize {
    return answer(len, .base);
}
/// Measure the groups that differ from the last successful measure_base.
export fn measure_delta(len: usize) usize {
    return answer(len, .delta);
}
/// The IFC file.
export fn ifc(len: usize) usize {
    return answer(len, .ifc);
}
export fn bundle(len: usize) usize {
    return answer(len, .bundle);
}
// Read immediately after a successful download, even when the preview lags.
var named_by_file = false;
var overlaps: usize = 0;
export fn uses_filename() bool {
    return named_by_file;
}
export fn room_overlaps() usize {
    return overlaps;
}
export fn schedule(len: usize) usize {
    return answer(len, .{ .csv = .schedule });
}
export fn orders(len: usize) usize {
    return answer(len, .{ .csv = .orders });
}
export fn takeoff(len: usize) usize {
    return answer(len, .{ .csv = .takeoff });
}
export fn impact(len: usize) usize {
    return answer(len, .impact);
}
const Output = union(enum) { preview, redraw, measure, base, delta, ifc, bundle, impact, csv: reports.Report };
fn answer(len: usize, output: Output) usize {
    const a = page.fresh();
    var diag: eval.Diagnostic = .{};
    refused = false;
    const bytes = compile(a, page.given[0..len], output, &diag) catch |err| blk: {
        refused = true;
        const message = if (diag.message.len != 0) diag.message else @errorName(err);
        if (diag.caller) |at| break :blk std.fmt.allocPrint(a, "{s}:{d}:{d}: {s}\nCalled from {s}:{d}:{d}", .{ local(diag.file), diag.line, diag.column, message, local(at.file), at.line, at.column }) catch @trap();
        break :blk std.fmt.allocPrint(a, "{s}:{d}:{d}: {s}", .{ local(diag.file), diag.line, diag.column, message }) catch @trap();
    };
    return page.reply(bytes);
}
fn compile(a: std.mem.Allocator, body: []const u8, output: Output, diag: *eval.Diagnostic) ![]const u8 {
    if (output == .impact) {
        const Option = @import("options.zig").Option;
        const request = try std.json.parseFromSliceLeaky(struct {
            files: []const struct { path: []const u8, source: []const u8 },
            from: ?Option = null,
            to: ?Option = null,
        }, a, body, .{});
        if (request.files.len == 0 or (request.from == null and request.to == null)) return error.Usage;
        const inputs = try a.alloc(eval.Overlay, request.files.len);
        for (inputs, request.files) |*f, src| f.* = .{ .path = try std.mem.concat(a, u8, &.{ root, src.path }), .source = src.source };
        const path = inputs[0].path;
        const title = std.fs.path.stem(path);
        const old = try design.Design.readOption(a, page.io, path, inputs, null, request.from, diag);
        const new = try design.Design.readOption(a, page.io, path, inputs, null, request.to, diag);
        const key = new.declaredIdentity() orelse title;
        if (!std.mem.eql(u8, old.declaredIdentity() orelse title, key)) return error.DifferentProjects;
        const result = try @import("impact.zig").evaluate(a, old, new, title, key, if (request.from) |o| o.name else "Current", if (request.to) |o| o.name else "Current");
        return std.json.Stringify.valueAlloc(a, result, .{});
    }
    const files = try view.decode(a, body);
    for (files) |*f| f.path = try std.mem.concat(a, u8, &.{ root, f.path });
    if (files.len == 0) return error.Usage;
    const entry = files[0].path;
    const name = std.fs.path.stem(entry);
    var sources: eval.Sources = .{};
    const probing = output == .measure or output == .delta;
    const d = try design.Design.read(a, page.io, entry, files, if (output == .preview or output == .redraw or probing) &sources else null, diag);
    const identity = d.declaredIdentity() orelse name;
    if (output == .csv or output == .ifc or output == .bundle) {
        named_by_file = d.declaredIdentity() == null;
        overlaps = (try @import("rooms.zig").analyze(a, d.assembly)).overlaps.len;
    }
    if (output == .csv) return reports.csv(a, output.csv, d.assembly, identity);
    if (output == .base) {
        try @import("measure.zig").baseline(a, identity, d.assembly);
        return "";
    }
    if (probing) {
        var out: std.Io.Writer.Allocating = .init(a);
        // Without a measurement the preview says what is wrong.
        if (@import("measure.zig").emit(a, &out.writer, name, identity, d, sources, output == .delta)) return out.written() else |_| {}
    }
    if (output == .bundle) {
        const delivery = @import("delivery.zig");
        const bytes = try d.bytes(a, name, identity);
        const plan = try delivery.plan(a, d, identity);
        const manifest = try delivery.manifest(a, bytes, plan, identity, d.datums);
        // One evaluation for all six files. Only lengths go through JSON.
        const parts = [_]struct { file: []const u8, data: []const u8 }{
            .{ .file = "model.ifc", .data = bytes },
            .{ .file = "plan.json", .data = plan },
            .{ .file = "manifest.json", .data = manifest.bytes },
            .{ .file = "schedule.csv", .data = try reports.csv(a, .schedule, d.assembly, identity) },
            .{ .file = "orders.csv", .data = try reports.csv(a, .orders, d.assembly, identity) },
            .{ .file = "takeoff.csv", .data = try reports.csv(a, .takeoff, d.assembly, identity) },
        };
        var directory: [parts.len]struct { file: []const u8, length: usize } = undefined;
        for (parts, &directory) |part, *row| row.* = .{ .file = part.file, .length = part.data.len };
        var out: std.Io.Writer.Allocating = .init(a);
        try view.head(&out.writer, try std.json.Stringify.valueAlloc(a, directory, .{}));
        for (parts) |part| try out.writer.writeAll(part.data);
        return out.written();
    }
    if (output == .ifc) {
        const bytes = try d.bytes(a, name, identity);
        const again = try @import("slopifc").Model.openBytes(a, bytes);
        defer again.close();
        try design.verify(a, again, d.datums);
        return bytes;
    }
    var spans = sources.products.valueIterator();
    while (spans.next()) |span| {
        span.file = local(span.file);
        if (span.caller) |site| {
            const own = try a.create(@TypeOf(site.*));
            own.* = site.*;
            own.file = local(site.file);
            span.caller = own;
        }
    }
    if (sources.fallback) |*last| last.path = local(last.path);
    const interactive = output == .redraw and d.assembly.products.items.len >= 250;
    var snapshot: @import("rebuild.zig").Snapshot = .{};
    defer snapshot.deinit();
    const model = try d.authorWith(a, name, identity, if (interactive) &snapshot else null);
    var saved: ?[]const u8 = null;
    defer {
        model.close();
        if (saved) |file| snapshot.remember(name, identity, file);
    }
    const bytes = try model.bytes();
    if (interactive) saved = if (snapshot.file.len != 0) snapshot.file else bytes;
    errdefer saved = null;
    var out: std.Io.Writer.Allocating = .init(a);
    if (interactive) {
        // Any ambiguity or incomplete geometry goes through the regular
        // drawing path, including its source-located error messages.
        var trial: eval.Diagnostic = .{};
        if (@import("redraw.zig").emit(a, &out.writer, model, bytes, identity, sources, &trial, d)) return out.written() else |_| {}
        out = .init(a);
    }
    const scene = try view.Scene.open(bytes);
    defer scene.close();
    try view.emitScene(a, &out.writer, scene, model, sources, diag, d);
    return out.written();
}
