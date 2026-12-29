//! How a page and a WebAssembly module of ours talk. The page writes a request
//! at `input`, calls a function with its length and finds as many bytes as that
//! returns at `output`.
//!
//! There is no file system: a program comes with the text of all its files. All
//! that is left of `std.Io` is to clean up a path.
const std = @import("std");
const path = std.fs.path;
const Dir = std.Io.Dir;
pub const gpa = if (@import("builtin").link_libc) std.heap.c_allocator else std.heap.wasm_allocator;

pub const io: std.Io = .{ .userdata = null, .vtable = &vtable };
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
pub var given: []u8 = &.{};
var answer: std.heap.ArenaAllocator = .init(gpa);
var answered: []const u8 = "";

export fn input(len: usize) [*]u8 {
    gpa.free(given);
    given = &.{};
    given = gpa.alloc(u8, @max(len, 1)) catch @trap();
    return given.ptr;
}
export fn output() [*]const u8 {
    return answered.ptr;
}
pub fn reply(bytes: []const u8) usize {
    // Nothing has no address, here and in `input`.
    answered = if (bytes.len == 0) "" else bytes;
    return bytes.len;
}
pub fn fresh() std.mem.Allocator {
    _ = answer.reset(.{ .retain_with_limit = 1 << 20 });
    return answer.allocator();
}
