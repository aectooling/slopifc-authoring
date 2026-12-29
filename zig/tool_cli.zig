//! Standalone commands for editing and reviewing .slopifc sources. No IFC SDK needed.
const std = @import("std");
const parser = @import("parser.zig");
const formatter = @import("format.zig");
const analysis = @import("analysis.zig");
const catalog = @import("catalog.zig");
const Text = []const u8;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const cwd = Io.Dir.cwd;

const usage =
    \\slopifc-tools fmt [--check | --write] PATH...
    \\slopifc-tools lint [--json] PATH...
    \\slopifc-tools reference [--json]
    \\
    \\fmt prints one file to stdout by default. --check lists files needing
    \\formatting. Only --write replaces files. lint and both fmt flags accept
    \\directories recursively. Use - for stdin except with --write.
    \\
;

fn eq(x: Text, y: Text) bool {
    return std.mem.eql(u8, x, y);
}

const Options = struct {
    mode: enum { print, check, write, lint, reference, help },
    json: bool = false,
    paths: []const Text = &.{},

    fn parse(a: Allocator, args: []const Text) !Options {
        if (args.len == 0) return error.Usage;
        var opt: Options = .{
            .mode = if (eq(args[0], "fmt"))
                .print
            else if (eq(args[0], "lint"))
                .lint
            else if (eq(args[0], "reference"))
                .reference
            else if (eq(args[0], "--help") or eq(args[0], "-h"))
                .help
            else
                return error.Usage,
        };
        var inputs: std.ArrayList(Text) = .empty;
        var flags = true;
        for (args[1..]) |arg| {
            if (arg.len == 0) return error.Usage;
            if (!flags or arg[0] != '-' or eq(arg, "-")) {
                try inputs.append(a, arg);
            } else if (eq(arg, "--")) {
                flags = false;
            } else if (eq(arg, "--help") or eq(arg, "-h")) {
                return .{ .mode = .help };
            } else if (eq(arg, "--check") and opt.mode == .print) {
                opt.mode = .check;
            } else if (eq(arg, "--write") and opt.mode == .print) {
                opt.mode = .write;
            } else if (eq(arg, "--json") and !opt.json and (opt.mode == .reference or opt.mode == .lint)) {
                opt.json = true;
            } else return error.Usage;
        }
        opt.paths = inputs.items;
        switch (opt.mode) {
            .help, .reference => if (opt.paths.len != 0) return error.Usage,
            .print => if (opt.paths.len != 1) return error.Usage,
            else => if (opt.paths.len == 0) return error.Usage,
        }
        for (opt.paths) |path| {
            if (eq(path, "-") and (opt.mode == .write or opt.paths.len != 1)) return error.Usage;
        }
        return opt;
    }
};

fn less(_: void, x: Text, y: Text) bool {
    return std.mem.order(u8, x, y) == .lt;
}

fn collect(a: Allocator, io: Io, opt: Options, paths: *std.ArrayList(Text), path: Text) !void {
    if (eq(path, "-")) return paths.append(a, path);
    const stat = try cwd().statFile(io, path, .{ .follow_symlinks = opt.mode != .write });
    if (stat.kind == .file) return paths.append(a, path);
    if (stat.kind != .directory) return error.ExpectedRegularFile;
    if (opt.mode == .print) return error.UseCheckOrWriteForDirectory;

    var dir = try cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walkSelectively(a);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        switch (entry.kind) {
            .directory => {
                if (entry.basename[0] == '.' or eq(entry.basename, "zig-out") or eq(entry.basename, "node_modules")) continue;
                try walker.enter(io, entry);
            },
            .file => if (std.mem.endsWith(u8, entry.basename, ".slopifc")) {
                try paths.append(a, try std.fs.path.join(a, &.{ path, entry.path }));
            },
            else => {},
        }
    }
}

const max_input: Io.Limit = .limited((1 << 20) + 1);
fn read(a: Allocator, io: Io, path: Text) !Text {
    if (!eq(path, "-")) return cwd().readFileAlloc(io, path, a, max_input);
    var buf: [4096]u8 = undefined;
    var input = Io.File.stdin().readerStreaming(io, &buf);
    return input.interface.allocRemaining(a, max_input);
}

fn replace(a: Allocator, io: Io, path: Text, source: Text, formatted: Text) !void {
    const stat = try cwd().statFile(io, path, .{ .follow_symlinks = false });
    if (stat.kind != .file) return error.ExpectedRegularFile;
    const read_only = if (@import("builtin").os.tag == .windows) stat.permissions.toAttributes().READONLY else stat.permissions.readOnly();
    if (read_only) return error.ReadOnly;
    var temp = try cwd().createFileAtomic(io, path, .{ .replace = true, .permissions = stat.permissions });
    defer temp.deinit(io);
    try temp.file.writeStreamingAll(io, formatted);
    // Do not overwrite edits made between reading and formatting the source.
    if (!eq(source, try read(a, io, path))) return error.FileChanged;
    try temp.replace(io);
}

fn syntaxError(a: Allocator, source: Text) !?parser.Diagnostic {
    var entry: parser.Diagnostic = .{};
    var lib: parser.Diagnostic = .{};
    _ = parser.parse(a, source, false, &entry) catch |err| switch (err) {
        error.Syntax => parser.parse(a, source, true, &lib) catch |lib_err| switch (lib_err) {
            error.Syntax => return entry,
            else => return lib_err,
        },
        else => return err,
    };
    return null;
}

// Parser columns count Unicode code points, while editor diagnostics use byte offsets.
fn byteOffset(source: Text, line: usize, column: usize) usize {
    var offset: usize = 0;
    for (1..line) |_| offset = (std.mem.findScalarPos(u8, source, offset, '\n') orelse return source.len) + 1;
    for (1..column) |_| {
        if (offset >= source.len or source[offset] == '\n') break;
        offset += std.unicode.utf8ByteSequenceLength(source[offset]) catch 1;
    }
    return @min(source.len, offset);
}

fn earlier(_: void, x: analysis.Diagnostic, y: analysis.Diagnostic) bool {
    return x.start < y.start;
}

const Output = struct {
    out: *Io.Writer,
    err: *Io.Writer,
    json_count: usize = 0,

    fn fmt(self: *Output, a: Allocator, io: Io, path: Text, source: Text, opt: Options) !u8 {
        const formatted = formatter.format(a, source) catch |err| switch (err) {
            error.Syntax => {
                const diag = (try syntaxError(a, source)) orelse return error.FormatterChangedSyntax;
                try self.err.print("{s}:{d}:{d} E_SYNTAX {s}\n", .{ path, diag.line, diag.column, diag.message });
                return 1;
            },
            else => return err,
        };
        if (!eq(source, formatted)) {
            switch (opt.mode) {
                .check => {
                    try self.out.print("{s}\n", .{path});
                    return 1;
                },
                .write => try replace(a, io, path, source, formatted),
                .print => {},
                else => unreachable,
            }
        }
        if (opt.mode == .print) try self.out.writeAll(formatted);
        return 0;
    }

    fn lint(self: *Output, a: Allocator, path: Text, source: Text, json: bool) !u8 {
        var syntax: [1]analysis.Diagnostic = undefined;
        const diagnostics = if (try syntaxError(a, source)) |diag| blk: {
            const start = byteOffset(source, diag.line, diag.column);
            syntax[0] = .{ .code = "E_SYNTAX", .message = diag.message, .start = start, .end = start, .severity = 1 };
            break :blk syntax[0..];
        } else try a.dupe(analysis.Diagnostic, (try analysis.analyze(a, source)).diagnostics);
        // Name resolution and unused checks run in separate passes. Report findings
        // in source order and advance the Unicode position only once per file.
        std.mem.sort(analysis.Diagnostic, diagnostics, {}, earlier);
        var status: u8 = 0;
        var offset: usize = 0;
        var line: usize = 1;
        var column: usize = 1;
        for (diagnostics) |d| {
            while (offset < d.start and offset < source.len) : (offset += 1) {
                if (source[offset] == '\n') {
                    line += 1;
                    column = 1;
                } else if (source[offset] & 0xc0 != 0x80) column += 1;
            }
            if (json) {
                if (self.json_count != 0) try self.out.writeByte(',');
                self.json_count += 1;
                try std.json.Stringify.value(.{
                    .file = path,
                    .line = line,
                    .column = column,
                    .code = d.code,
                    .message = d.message,
                    .severity = d.severity,
                    .start = d.start,
                    .end = d.end,
                }, .{}, self.out);
            } else {
                const severity: Text = switch (d.severity) {
                    1 => "error",
                    2 => "warning",
                    else => "info",
                };
                try self.out.print("{s}:{d}:{d} {s} {s} {s}\n", .{ path, line, column, severity, d.code, d.message });
            }
            if (d.severity <= 2) status = 1;
        }
        return status;
    }

    fn execute(self: *Output, a: Allocator, io: Io, args: []const Text) !u8 {
        const opt = Options.parse(a, args) catch |err| switch (err) {
            error.Usage => {
                try self.err.writeAll(usage);
                return 2;
            },
            else => return err,
        };
        if (opt.mode == .help) {
            try self.out.writeAll(usage);
            return 0;
        }
        if (opt.mode == .reference) {
            if (opt.json) {
                try std.json.Stringify.value(try catalog.entries(a), .{ .whitespace = .indent_2 }, self.out);
                try self.out.writeByte('\n');
            } else try self.out.writeAll(try catalog.markdown(a));
            return 0;
        }
        var paths: std.ArrayList(Text) = .empty;
        for (opt.paths) |path| {
            collect(a, io, opt, &paths, path) catch |err| {
                try self.err.print("{s}: {s}\n", .{ path, @errorName(err) });
                return 2;
            };
        }
        std.mem.sortUnstable(Text, paths.items, {}, less);
        if (opt.json) try self.out.writeByte('[');
        var status: u8 = 0;
        for (paths.items, 0..) |path, i| {
            if (i > 0 and eq(path, paths.items[i - 1])) continue;
            var arena = std.heap.ArenaAllocator.init(a);
            defer arena.deinit();
            const scratch = arena.allocator();
            const source = read(scratch, io, path) catch |err| {
                try self.err.print("{s}: {s}\n", .{ path, @errorName(err) });
                status = 2;
                continue;
            };
            const result = if (opt.mode == .lint) self.lint(scratch, path, source, opt.json) else self.fmt(scratch, io, path, source, opt);
            const item_status = result catch |err| {
                try self.err.print("{s}: {s}\n", .{ path, @errorName(err) });
                status = 2;
                continue;
            };
            status = @max(status, item_status);
        }
        if (opt.json) try self.out.writeAll("]\n");
        return status;
    }
};

pub fn run(a: Allocator, io: Io, args: []const Text) !u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stderr_buf: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &stdout_buf);
    var stderr = Io.File.stderr().writerStreaming(io, &stderr_buf);
    var output: Output = .{ .out = &stdout.interface, .err = &stderr.interface };
    const status = try output.execute(a, io, args);
    try stdout.interface.flush();
    try stderr.interface.flush();
    return status;
}

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    return run(a, init.io, args[1..]);
}

fn invoke(a: Allocator, args: []const Text) !struct { status: u8, out: Text, err: Text } {
    var stdout = Io.Writer.Allocating.init(a);
    var stderr = Io.Writer.Allocating.init(a);
    var output: Output = .{ .out = &stdout.writer, .err = &stderr.writer };
    const status = try output.execute(a, std.testing.io, args);
    return .{ .status = status, .out = stdout.written(), .err = stderr.written() };
}

test "tool CLI validates switches before touching files" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const Text{
        &.{ "fmt", "--write", "--check", "a.slopifc" },
        &.{ "lint", "--write", "a.slopifc" },
        &.{ "fmt", "--write", "-" },
        &.{ "fmt", "a.slopifc", "b.slopifc" },
        &.{ "reference", "x" },
    }) |args| try std.testing.expectEqual(2, (try invoke(a, args)).status);
    const help = try invoke(a, &.{"--help"});
    try std.testing.expectEqual(0, help.status);
    try std.testing.expect(std.mem.startsWith(u8, help.out, "slopifc-tools fmt"));
}

test "tool CLI fmt outputs one file, detects recursive drift and replaces only on request" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    try tmp.dir.createDir(io, "lib", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "lib/axes.slopifc", .data = "width=2m\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "unrelated.txt", .data = "width=1m\n" });
    const axes = try tmp.dir.realPathFileAlloc(io, "lib/axes.slopifc", a);
    const formatted = try invoke(a, &.{ "fmt", axes });
    try std.testing.expectEqual(0, formatted.status);
    try std.testing.expectEqualStrings("width = 2m\n", formatted.out);
    const initial = try invoke(a, &.{ "fmt", "--check", dir });
    try std.testing.expectEqual(1, initial.status);
    try std.testing.expectEqualStrings(axes, std.mem.trimEnd(u8, initial.out, "\n"));
    try std.testing.expectEqualStrings("width=2m\n", try read(a, io, axes));
    try std.testing.expectEqual(0, (try invoke(a, &.{ "fmt", dir, "--write" })).status);
    try std.testing.expectEqualStrings(formatted.out, try read(a, io, axes));
    try std.testing.expectEqual(0, (try invoke(a, &.{ "fmt", "--check", dir })).status);
    try std.testing.expectEqualStrings("width=1m\n", try tmp.dir.readFileAlloc(io, "unrelated.txt", a, max_input));
    try std.testing.expectError(error.FileChanged, replace(a, io, axes, "old source", "stale edit"));
    try std.testing.expectEqualStrings(formatted.out, try read(a, io, axes));
}

test "tool CLI reports parse and lint errors without editing source" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    try tmp.dir.writeFile(io, .{ .sub_path = "broken.slopifc", .data = "x = (" });
    const invalid = try invoke(a, &.{ "fmt", "--write", dir });
    try std.testing.expectEqual(1, invalid.status);
    try std.testing.expect(std.mem.find(u8, invalid.err, "E_SYNTAX") != null);
    try std.testing.expectEqualStrings("x = (", try tmp.dir.readFileAlloc(io, "broken.slopifc", a, max_input));
    try tmp.dir.writeFile(io, .{ .sub_path = "unused.slopifc", .data = "_width = 2m\n" });
    const linted = try invoke(a, &.{ "lint", "--json", dir });
    try std.testing.expectEqual(1, linted.status);
    const diagnostics = try std.json.parseFromSliceLeaky(std.json.Value, a, linted.out, .{});
    try std.testing.expectEqual(2, diagnostics.array.items.len);
    try std.testing.expectEqualStrings("E_SYNTAX", diagnostics.array.items[0].object.get("code").?.string);
    try std.testing.expectEqualStrings("W_UNUSED", diagnostics.array.items[1].object.get("code").?.string);
}

test "tool CLI reference shares its public API with JSON clients" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const markdown = try invoke(a, &.{"reference"});
    const published = try read(a, std.testing.io, "docs/api-reference.md");
    try std.testing.expectEqualStrings(markdown.out, try std.mem.replaceOwned(u8, a, published, "\r\n", "\n"));
    try std.testing.expect(std.mem.find(u8, markdown.out, "std:windows") != null);
    const result = try invoke(a, &.{ "reference", "--json" });
    const entries = try std.json.parseFromSliceLeaky(std.json.Value, a, result.out, .{});
    try std.testing.expectEqual((try catalog.entries(a)).len, entries.array.items.len);
}

test "tool CLI lint sorts findings and reports code point columns with byte offsets" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stdout = Io.Writer.Allocating.init(a);
    var stderr = Io.Writer.Allocating.init(a);
    var output: Output = .{ .out = &stdout.writer, .err = &stderr.writer };
    const source = "_unused = 1m\n\"\u{1f3e0}\" <> unknown\n";
    try std.testing.expectEqual(1, try output.lint(a, "project", source, false));
    try std.testing.expect(std.mem.startsWith(u8, stdout.written(), "project:1:1 warning W_UNUSED"));
    try std.testing.expect(std.mem.find(u8, stdout.written(), "project:2:8 error E_NAME") != null);
    try std.testing.expectEqualStrings("unknown\n", source[byteOffset(source, 2, 8)..]);
}
