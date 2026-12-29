//! The compiler for a web page, as WebAssembly with the slopifc engine inside.
//! How the page calls it is in page.zig.
const std = @import("std");
const eval = @import("eval.zig");
const page = @import("page.zig");
const design = @import("design.zig");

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
    return answer(len, scene);
}
/// The IFC file.
export fn ifc(len: usize) usize {
    return answer(len, file);
}

fn answer(len: usize, comptime make: anytype) usize {
    const a = page.fresh();
    var diag: eval.Diagnostic = .{};
    refused = false;
    const bytes = make(a, page.given[0..len], &diag) catch |err| blk: {
        refused = true;
        const message = if (diag.message.len != 0) diag.message else @errorName(err);
        break :blk std.fmt.allocPrint(a, "{s}:{d}:{d}: {s}", .{ local(diag.file), diag.line, diag.column, message }) catch @trap();
    };
    return page.reply(bytes);
}
/// The files of the project, by their place in its folder. The first is the entry.
fn parse(a: std.mem.Allocator, body: []const u8) ![]const eval.Overlay {
    const given = try std.json.parseFromSliceLeaky([]const struct { path: []const u8, source: []const u8 }, a, body, .{});
    if (given.len == 0) return error.Usage;
    const files = try a.alloc(eval.Overlay, given.len);
    for (files, given) |*to, f| to.* = .{ .path = try std.mem.concat(a, u8, &.{ root, f.path }), .source = f.source };
    return files;
}
fn scene(a: std.mem.Allocator, body: []const u8, diag: *eval.Diagnostic) ![]const u8 {
    const files = try parse(a, body);
    const name = std.fs.path.stem(files[0].path);
    var sources: eval.Sources = .{};
    const d = try design.Design.read(a, page.io, files[0].path, files, &sources, diag);
    const model = try d.author(a, name, name);
    defer model.close();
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
    try @import("preview.zig").emit(a, &out.writer, try model.bytes(), sources, diag, d);
    return out.written();
}
fn file(a: std.mem.Allocator, body: []const u8, diag: *eval.Diagnostic) ![]const u8 {
    const files = try parse(a, body);
    const name = std.fs.path.stem(files[0].path);
    const d = try design.Design.read(a, page.io, files[0].path, files, null, diag);
    const model = try d.author(a, name, name);
    defer model.close();
    const bytes = try model.bytes();
    // Read it back, as the command line does before it publishes.
    const again = try @import("slopifc").Model.openBytes(a, bytes);
    defer again.close();
    try design.verify(a, again, d.datums);
    return bytes;
}
