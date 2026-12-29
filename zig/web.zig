//! The language server for a web page, as WebAssembly without any imports.
//! How the page calls it is in page.zig.
const std = @import("std");
const lsp = @import("lsp.zig");
const page = @import("page.zig");
const Dir = std.Io.Dir;

// What std asks of a target that it does not know.
pub fn std_options_cwd() Dir {
    return .{ .handle = undefined };
}
pub const os = struct {
    pub const PATH_MAX = 4096;
    pub const NAME_MAX = 255;
};
fn quiet(comptime _: std.log.Level, comptime _: @EnumLiteral(), comptime _: []const u8, _: anytype) void {}
pub const std_options: std.Options = .{ .logFn = quiet };

var server: ?lsp.Server = null;

/// One JSON-RPC message in, a JSON list of messages out.
export fn serve(len: usize) usize {
    const a = page.fresh();
    if (server == null) server = lsp.Server.init(page.io, page.gpa, page.gpa) catch @trap();
    _ = server.?.receive(a, page.given[0..len]) catch @trap();
    const list = std.mem.join(a, ",", server.?.sent.items) catch @trap();
    return page.reply(std.mem.concat(a, u8, &.{ "[", list, "]" }) catch @trap());
}
/// The formatted text, or nothing for text that does not parse.
export fn format(len: usize) usize {
    return page.reply(@import("format.zig").format(page.fresh(), page.given[0..len]) catch "");
}
/// Triples of start, end and kind.
export fn colors(len: usize) usize {
    return page.reply(std.mem.sliceAsBytes(@import("colors.zig").spans(page.fresh(), page.given[0..len]) catch @trap()));
}
