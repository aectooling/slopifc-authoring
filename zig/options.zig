//! A design option supplies literals for existing top-level parameters.
//! Files are matched only as the evaluator loads them. No path from an
//! option is ever opened, and the ordinary parser rechecks the edited limits.
const std = @import("std");
const parser = @import("parser.zig");
const units = @import("units.zig");
const Diagnostic = @import("diagnostic.zig").Diagnostic;
const Text = []const u8;
const Alloc = std.mem.Allocator;
const eq = @import("value.zig").eq;

pub const Setting = struct { file: Text, name: Text, value: Text };
pub const Option = struct {
    name: Text,
    parameters: []const Setting,

    pub fn read(a: Alloc, io: std.Io, path: Text, diag: *Diagnostic) !Option {
        diag.file = path;
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20));
        return std.json.parseFromSliceLeaky(Option, a, bytes, .{}) catch |err| {
            diag.message = try std.fmt.allocPrint(a, "invalid design option ({s}). Expected a name and parameters with file, name and value strings", .{@errorName(err)});
            return err;
        };
    }
};

fn invalid(a: Alloc, diag: *Diagnostic, setting: Setting, why: Text) !noreturn {
    diag.message = try std.fmt.allocPrint(a, "option parameter {s} in {s}: {s}", .{ setting.name, setting.file, why });
    return error.InvalidOption;
}

// Distinguish counts from scalars and compare the exact written units.
// The replacement is a single literal, never an expression.
fn kind(literal: Text) ?Text {
    if (eq(literal, "true") or eq(literal, "false")) return "boolean";
    const s = std.mem.cutPrefix(u8, literal, "-") orelse literal;
    if (s.len == 0 or !std.ascii.isDigit(s[0])) return null;
    const end = units.suffixStart(s, 0);
    if (end == s.len) return if (std.mem.findScalar(u8, s, '.') == null) "integer" else "scalar";
    if (units.lookup(s[end..]) == null) return null;
    return s[end..];
}

const Bindings = std.StringHashMapUnmanaged(Setting);
pub const Overrides = struct {
    files: std.StringHashMapUnmanaged(Bindings) = .empty,

    pub fn init(a: Alloc, option: Option, diag: *Diagnostic) !Overrides {
        if (std.mem.trim(u8, option.name, " \t\r\n").len == 0 or option.name.len > 160 or option.parameters.len > 4096) {
            diag.message = "give the option a name (up to 160 bytes) and at most 4096 parameters";
            return error.InvalidOption;
        }
        var result: Overrides = .{};
        for (option.parameters) |item| {
            if (std.mem.findAny(u8, item.file, "\\:") != null or !std.mem.endsWith(u8, item.file, ".slopifc"))
                try invalid(a, diag, item, "use a relative project path with forward slashes");
            var path = std.mem.splitScalar(u8, item.file, '/');
            while (path.next()) |part| if (part.len == 0 or eq(part, ".") or eq(part, ".."))
                try invalid(a, diag, item, "invalid project path");
            if (kind(item.value) == null) try invalid(a, diag, item, "expected a number with its unit, true or false");
            const slot = try result.files.getOrPut(a, item.file);
            if (!slot.found_existing) slot.value_ptr.* = .empty;
            const setting = try slot.value_ptr.getOrPut(a, item.name);
            if (setting.found_existing) try invalid(a, diag, item, "duplicate setting");
            setting.value_ptr.* = item;
        }
        return result;
    }

    pub fn finish(self: *Overrides, a: Alloc, diag: *Diagnostic) !void {
        var it = self.files.valueIterator();
        if (it.next()) |bindings| {
            var remaining = bindings.valueIterator();
            try invalid(a, diag, remaining.next().?.*, "file is not part of this project");
        }
    }

    pub fn apply(self: *Overrides, a: Alloc, root: Text, file: Text, source: Text, library: bool, diag: *Diagnostic) !Text {
        if (self.files.count() == 0 or std.mem.startsWith(u8, file, "std:")) return source;
        const rel = std.mem.trimStart(u8, file[root.len..], "/\\");
        const key = if (std.fs.path.sep == '\\') try std.mem.replaceOwned(u8, a, rel, "\\", "/") else rel;
        var settings = (self.files.fetchRemove(key) orelse return source).value;
        diag.* = .{ .file = file };
        var d: parser.Diagnostic = .{};
        const input = parser.parseWithTokens(a, source, library, &d) catch |err| {
            diag.* = .{ .file = file, .line = d.line, .column = d.column, .message = d.message };
            return err;
        };
        var out = std.Io.Writer.Allocating.init(a);
        var cursor: usize = 0;
        var token: usize = 0;
        for (input.tree.children) |binding| {
            if (binding.kind != .bind) continue;
            const setting = (settings.fetchRemove(binding.value) orelse continue).value;
            diag.line = binding.line;
            const value = binding.children[0];
            const negative = value.kind == .unary and eq(value.value, "-") and value.children[0].kind == .number;
            if (binding.column != 1 or value.line != binding.line or !(negative or value.kind == .number or value.kind == .boolean))
                try invalid(a, diag, setting, "expected a top-level number or switch");
            while (input.tokens[token].line < binding.line) token += 1;
            if (token + 2 >= input.tokens.len or !eq(input.tokens[token].value, binding.value))
                try invalid(a, diag, setting, "expected a single literal on its own line");
            const first = input.tokens[token + 2];
            const last = input.tokens[token + 2 + @as(usize, @intFromBool(negative))];
            const original = source[first.start..last.end];
            const old = kind(original) orelse try invalid(a, diag, setting, "expected a plain literal");
            if (!eq(old, kind(setting.value).?)) try invalid(a, diag, setting, "use the same unit or scalar type as the source");
            try out.writer.writeAll(source[cursor..first.start]);
            try out.writer.writeAll(setting.value);
            cursor = last.end;
        }
        var unused = settings.valueIterator();
        if (unused.next()) |item| try invalid(a, diag, item.*, "no such parameter");
        try out.writer.writeAll(source[cursor..]);
        return out.written();
    }
};
