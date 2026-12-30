//! One diagnostic format for native builds, preview and editor checks.
const std = @import("std");
const values = @import("value.zig");
const Value = values.Value;
const Alloc = std.mem.Allocator;
const Text = []const u8;
const Path = []const Text;
pub const Products = std.StringHashMapUnmanaged(values.Span);

pub fn displayName(a: Alloc, path: Path) !Text {
    var output = std.Io.Writer.Allocating.init(a);
    for (path, 0..) |key, i| {
        if (i > 0) try output.writer.writeByte('/');
        for (key) |ch| switch (ch) {
            '~' => try output.writer.writeAll("~0"),
            '/' => try output.writer.writeAll("~1"),
            else => try output.writer.writeByte(ch),
        };
    }
    return output.written();
}

pub const Warning = struct { file: Text, line: usize, column: usize, message: Text };

pub const Diagnostic = struct {
    file: Text = "",
    line: usize = 1,
    column: usize = 1,
    message: Text = "",
    // For a failure inside a helper, keep the call which supplied its inputs.
    caller: ?values.Span = null,
    /// What is worth a second look, though it builds.
    warnings: std.ArrayList(Warning) = .empty,

    pub fn locate(d: *Diagnostic, a: Alloc, at: values.Span) void {
        const primary = at.primary();
        d.file = primary.file;
        d.line = primary.line;
        d.column = primary.column;
        if (at.caller != null) d.message = std.fmt.allocPrint(a, "{s} (in {s}:{d}:{d})", .{ d.message, at.file, at.line, at.column }) catch d.message;
    }

    pub fn fail(d: *Diagnostic, a: Alloc, v: Value, path: Path, comptime format: Text, args: anytype) !void {
        const message = try std.fmt.allocPrint(a, format, args);
        d.message = if (path.len == 0) message else try std.fmt.allocPrint(a, "{s}: {s}", .{ try displayName(a, path), message });
        if (v == .record) if (v.record.at) |at| d.locate(a, at);
    }
};
