//! The language server for a web page, as WebAssembly without any imports. The
//! page writes a request at `input`, calls one of the functions with its length
//! and finds as many bytes as that returns at `output`.
//!
//! There is no file system: each file of the project is an open document. All
//! that is left of `std.Io` is to clean up a path.
const std = @import("std");
const lsp = @import("lsp.zig");
const path = std.fs.path;
const Dir = std.Io.Dir;
const gpa = std.heap.wasm_allocator;

const io: std.Io = .{ .userdata = null, .vtable = &vtable };
const vtable = blk: {
    var table = std.Io.failing.vtable.*;
    table.dirRealPathFile = realPath;
    table.dirOpenDir = openDir;
    table.dirClose = closeDir;
    break :blk table;
};
// A source is not on disk, so the server looks for it in the open documents.
fn realPath(_: ?*anyopaque, _: Dir, name: []const u8, out: []u8) Dir.RealPathFileError!usize {
    if (std.mem.endsWith(u8, name, ".slopifc")) return error.FileNotFound;
    var fixed = std.heap.FixedBufferAllocator.init(out);
    const real = path.resolve(fixed.allocator(), &.{ "/", name }) catch return error.NameTooLong;
    std.mem.copyForwards(u8, out, real);
    return real.len;
}
// Every folder is empty. The server adds the open documents to its listing.
fn openDir(_: ?*anyopaque, dir: Dir, _: []const u8, _: Dir.OpenOptions) Dir.OpenError!Dir {
    return dir;
}
fn closeDir(_: ?*anyopaque, _: []const Dir) void {}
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

var given: []u8 = &.{};
var answer: std.heap.ArenaAllocator = .init(gpa);
var answered: []const u8 = "";
var server: ?lsp.Server = null;

export fn input(len: usize) [*]u8 {
    gpa.free(given);
    given = &.{};
    given = gpa.alloc(u8, @max(len, 1)) catch @trap();
    return given.ptr;
}
export fn output() [*]const u8 {
    return answered.ptr;
}
fn reply(bytes: []const u8) usize {
    // Nothing has no address, here and in `input`.
    answered = if (bytes.len == 0) "" else bytes;
    return bytes.len;
}
fn fresh() std.mem.Allocator {
    _ = answer.reset(.{ .retain_with_limit = 1 << 20 });
    return answer.allocator();
}

/// One JSON-RPC message in, a JSON list of messages out.
export fn serve(len: usize) usize {
    const a = fresh();
    if (server == null) server = lsp.Server.init(io, gpa, gpa) catch @trap();
    _ = server.?.receive(a, given[0..len]) catch @trap();
    const list = std.mem.join(a, ",", server.?.sent.items) catch @trap();
    return reply(std.mem.concat(a, u8, &.{ "[", list, "]" }) catch @trap());
}
/// The formatted text, or nothing for text that does not parse.
export fn format(len: usize) usize {
    return reply(@import("format.zig").format(fresh(), given[0..len]) catch "");
}
/// Triples of start, end and kind.
export fn colors(len: usize) usize {
    return reply(std.mem.sliceAsBytes(@import("colors.zig").spans(fresh(), given[0..len]) catch @trap()));
}
