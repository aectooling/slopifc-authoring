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
/// The IFC file.
export fn ifc(len: usize) usize {
    return answer(len, .ifc);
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
const Output = union(enum) { preview, ifc, impact, csv: reports.Report };
fn answer(len: usize, output: Output) usize {
    const a = page.fresh();
    var diag: eval.Diagnostic = .{};
    refused = false;
    const bytes = compile(a, page.given[0..len], output, &diag) catch |err| blk: {
        refused = true;
        const message = if (diag.message.len != 0) diag.message else @errorName(err);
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
    const d = try design.Design.read(a, page.io, entry, files, if (output == .preview) &sources else null, diag);
    const identity = d.declaredIdentity() orelse name;
    if (output == .csv) return reports.csv(a, output.csv, d.assembly, identity);
    const bytes = try d.bytes(a, name, identity);
    if (output == .ifc) {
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
    var out: std.Io.Writer.Allocating = .init(a);
    try view.emit(a, &out.writer, bytes, sources, diag, d);
    return out.written();
}
