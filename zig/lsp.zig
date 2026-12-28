//! SDK-free language server. A request sees one complete, immutable generation.
//! `main` serves it over stdio, web.zig as WebAssembly inside the playground.
const std = @import("std");
const editor = @import("editor.zig");
const diagnose = @import("diagnose.zig");
const assist = @import("assist.zig");
const navigation = @import("navigation.zig");
const formatter = @import("format.zig");
const catalog = @import("catalog.zig");
const naming = @import("names.zig");
const eq = @import("value.zig").eq;
const Allocator = std.mem.Allocator;
const Text = []const u8;
const Json = std.json.Value;
const Document = editor.Document;
const Arena = std.heap.ArenaAllocator;

fn get(obj: Json, key: Text) Json {
    return if (obj == .object) obj.object.get(key) orelse .null else .null;
}
fn string(obj: Json, key: Text) !Text {
    const value = get(obj, key);
    return if (value == .string) value.string else error.InvalidParams;
}
fn integer(obj: Json, key: Text) !i64 {
    const value = get(obj, key);
    return if (value == .integer) value.integer else error.InvalidParams;
}
fn coord(obj: Json, key: Text) !usize {
    return std.math.cast(usize, try integer(obj, key)) orelse error.InvalidParams;
}
fn json(a: Allocator, value: anytype) !Text {
    return std.json.Stringify.valueAlloc(a, value, .{});
}
fn write(io: std.Io, body: Text) !void {
    var buf: [80]u8 = undefined;
    const header = try std.fmt.bufPrint(&buf, "Content-Length: {d}\r\n\r\n", .{body.len});
    try std.Io.File.stdout().writeStreamingAll(io, header);
    try std.Io.File.stdout().writeStreamingAll(io, body);
}
fn read(a: Allocator, r: *std.Io.Reader) !?Text {
    var len: ?usize = null;
    var total: usize = 0;
    while (try r.takeDelimiter('\n')) |raw| {
        total += raw.len + 1;
        if (total > 8192) return error.HeaderTooLong;
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0) {
            const n = len orelse return error.MissingLength;
            if (n > 8 << 20) return error.FrameTooLong;
            const body = try a.alloc(u8, n);
            try r.readSliceAll(body);
            return body;
        }
        const colon = std.mem.findScalar(u8, line, ':') orelse return error.BadHeader;
        if (std.ascii.eqlIgnoreCase(line[0..colon], "Content-Length")) {
            if (len != null) return error.DuplicateLength;
            len = try std.fmt.parseInt(usize, std.mem.trim(u8, line[colon + 1 ..], " \t"), 10);
        }
    }
    return null;
}

fn initialize(a: Allocator) !Text {
    return json(a, .{
        .serverInfo = .{ .name = "slopifc-lsp", .version = "0.6.0" },
        .capabilities = .{
            .positionEncoding = "utf-16",
            .textDocumentSync = .{ .openClose = true, .change = 1, .save = true },
            .completionProvider = .{ .triggerCharacters = &[_]Text{ ".", "(", ",", "/" } },
            .signatureHelpProvider = .{ .triggerCharacters = &[_]Text{ "(", ",", ":" } },
            .documentFormattingProvider = true,
            .hoverProvider = true,
            .definitionProvider = true,
            .referencesProvider = true,
            .renameProvider = .{ .prepareProvider = true },
            .documentSymbolProvider = true,
            .workspaceSymbolProvider = true,
            .semanticTokensProvider = .{
                .legend = .{ .tokenTypes = std.meta.fieldNames(naming.Type), .tokenModifiers = std.meta.fieldNames(naming.Modifier) },
                .full = true,
            },
        },
    });
}

fn byUri(docs: []const Document, uri: Text) ?usize {
    for (docs, 0..) |doc, i| if (eq(doc.uri, uri)) return i;
    return null;
}

pub const Server = struct {
    io: std.Io,
    gpa: Allocator,
    snapshot: Arena,
    cache: editor.Cache,
    boundary: ?Text = null,
    choices: std.ArrayList(Text) = .empty,
    checked: []const diagnose.Checked = &.{},
    reparsed: usize = 0,
    retyped: usize = 0,
    evaluated: usize = 0,
    entries: []const catalog.Entry,
    docs: []const Document = &.{},
    initialized: bool = false,
    shutdown: bool = false,
    /// What to send after the last message, in the arena given to `receive`.
    sent: std.ArrayList(Text) = .empty,

    fn publish(s: *Server, a: Allocator, uri: Text, version: ?i64, findings: []const diagnose.Finding) !void {
        const msg = .{ .jsonrpc = "2.0", .method = "textDocument/publishDiagnostics", .params = .{ .uri = uri, .version = version, .diagnostics = findings } };
        try s.sent.append(a, try std.json.Stringify.valueAlloc(a, msg, .{ .emit_null_optional_fields = false }));
    }

    fn changed(s: *Server, tmp: Allocator, method: Text, params: Json) !void {
        const obj = get(params, "textDocument");
        const refresh = eq(method, "workspace/didChangeWatchedFiles") or eq(method, "slopifc/selectEntry");
        const uri = if (refresh) "" else try string(obj, "uri");
        const old = byUri(s.docs, uri);
        const closing = eq(method, "textDocument/didClose");
        const saving = refresh or eq(method, "textDocument/didSave");
        const opening = eq(method, "textDocument/didOpen");
        if (!refresh and !opening and (old == null or s.docs[old.?].version == null)) return;
        var arena = Arena.init(s.gpa);
        var adopted = false;
        defer if (!adopted) arena.deinit();
        const a = arena.allocator();
        var opened: std.ArrayList(Document) = .empty;
        const before = s.cache.serial;
        const file = if (refresh) "" else if (old) |i| s.docs[i].path else try editor.canonical(tmp, s.io, try editor.fromUri(tmp, uri));
        for (s.docs) |doc| {
            if (doc.version == null or (!saving and eq(doc.path, file))) continue;
            var copy = try s.cache.get(a, doc.uri, doc.path, doc.source, doc.version);
            if (doc.source.len == 0 and doc.problem != null) {
                copy.problem = doc.problem;
                copy.complete = false;
            }
            try opened.append(a, copy);
        }
        if (!closing and !saving) {
            const version = try integer(obj, "version");
            if (!opening and version <= s.docs[old.?].version.?) return;
            const source = if (opening) try string(obj, "text") else blk: {
                const changes = get(params, "contentChanges");
                if (changes != .array or changes.array.items.len == 0) return error.InvalidParams;
                const change = changes.array.items[changes.array.items.len - 1];
                if (get(change, "range") != .null) return error.InvalidParams;
                break :blk try string(change, "text");
            };
            // Replace the old index even for an oversized edit. A stale range
            // must never be used for formatting, rename or a dependent module.
            const oversized = source.len > 1 << 20;
            var doc = try s.cache.get(a, uri, file, if (oversized) "" else source, version);
            if (oversized) {
                doc.complete = false;
                doc.problem = .{ .message = "Source exceeds 1 MiB" };
            }
            try opened.append(a, doc);
        }
        // Reuse discovery on ordinary edits. A save, file watcher event,
        // import change or opening/closing a buffer rebuilds the candidates.
        if (eq(method, "textDocument/didChange") and editor.sameImports(s.docs[old.?], opened.items[opened.items.len - 1])) {
            for (opened.items) |*d| {
                const prev = s.docs[editor.find(s.docs, d.path) orelse continue];
                const names = try a.alloc(Text, prev.candidates.len);
                for (names, prev.candidates) |*out, name| out.* = try a.dupe(u8, name);
                d.candidates = names;
                d.reuse_candidates = true;
            }
        }
        const old_type = s.cache.next_type;
        const docs = try editor.workspace(a, s.io, opened.items, &s.cache, s.boundary, s.choices.items);
        s.reparsed = s.cache.serial - before;
        s.retyped = s.cache.next_type - old_type;
        s.evaluated = 0;
        const checked = try a.alloc(diagnose.Checked, docs.len);
        const findings = try diagnose.incremental(a, s.io, docs, s.checked, checked, &s.evaluated);

        for (s.docs) |prev| if (byUri(docs, prev.uri) == null) try s.publish(tmp, prev.uri, null, &.{});
        for (docs, findings) |doc, list| try s.publish(tmp, doc.uri, doc.version, list);
        s.snapshot.deinit();
        s.snapshot = arena;
        adopted = true;
        s.checked = checked;
        s.docs = docs;
        s.cache.sweep(false);
    }

    fn request(s: *Server, a: Allocator, method: Text, params: Json) !Text {
        if (eq(method, "initialize") and !s.initialized) {
            s.initialized = true;
            if (get(params, "rootUri") == .string) {
                if (editor.fromUri(a, get(params, "rootUri").string)) |file| {
                    if (editor.canonical(a, s.io, file)) |dir| s.boundary = try s.gpa.dupe(u8, dir) else |_| {}
                } else |_| {}
            }
            return initialize(a);
        }
        if (!s.initialized) return error.NotInitialized;
        if (s.shutdown) return error.Shutdown;
        if (eq(method, "shutdown")) {
            s.shutdown = true;
            return "null";
        }
        if (eq(method, "slopifc/project") or eq(method, "slopifc/selectEntry")) {
            const uri = try string(get(params, "textDocument"), "uri");
            const doc = s.docs[byUri(s.docs, uri) orelse return error.InvalidParams];
            if (eq(method, "slopifc/selectEntry")) {
                const entry = try string(params, "entry");
                for (doc.candidates) |candidate| {
                    if (eq(candidate, entry)) break;
                } else return error.InvalidParams;
                var i = s.choices.items.len;
                while (i > 0) {
                    i -= 1;
                    if (eq(std.fs.path.dirname(s.choices.items[i]).?, std.fs.path.dirname(entry).?)) s.gpa.free(s.choices.orderedRemove(i));
                }
                try s.choices.insert(s.gpa, 0, try s.gpa.dupe(u8, entry));
                try s.changed(a, method, params);
            }
            const current = s.docs[byUri(s.docs, uri) orelse return error.InvalidParams];
            return json(a, .{ .entry = current.selected, .entries = current.candidates, .parsed = s.reparsed, .inferred = s.retyped, .evaluated = s.evaluated });
        }
        if (eq(method, "workspace/symbol")) return try navigation.respond(a, method, s.docs, 0, 0, params) orelse "[]";
        const supported = [_]Text{ "textDocument/formatting", "textDocument/definition", "textDocument/references", "textDocument/prepareRename", "textDocument/rename", "textDocument/documentSymbol", "textDocument/completion", "textDocument/signatureHelp", "textDocument/hover", "textDocument/semanticTokens/full" };
        for (supported) |name| {
            if (eq(name, method)) break;
        } else return error.MethodNotFound;
        const uri = try string(get(params, "textDocument"), "uri");
        // Closed files have no LSP version. Refresh their exact contents
        // before issuing workspace edits, including clients without watchers.
        if (eq(method, "textDocument/rename") or eq(method, "textDocument/prepareRename")) {
            const old = byUri(s.docs, uri) orelse return error.InvalidRename;
            const revision = s.docs[old].revision;
            try s.changed(a, "workspace/didChangeWatchedFiles", .null);
            if (s.docs[byUri(s.docs, uri) orelse return error.InvalidRename].revision != revision) return error.InvalidRename;
        }
        const i = byUri(s.docs, uri) orelse return "null";
        const doc = s.docs[i];
        if (eq(method, "textDocument/formatting")) {
            if (doc.problem != null) return "[]";
            const tidy = formatter.format(a, doc.source) catch return "[]";
            if (eq(doc.source, tidy)) return "[]";
            return json(a, .{.{ .range = editor.range(doc.source, 0, doc.source.len), .newText = tidy }});
        }
        if (eq(method, "textDocument/semanticTokens/full")) return json(a, .{ .data = try naming.tokens(a, s.docs, i, &s.cache) });
        const pos = get(params, "position");
        const byte = if (eq(method, "textDocument/documentSymbol")) 0 else editor.offset(doc.source, .{ .line = try coord(pos, "line"), .character = try coord(pos, "character") });
        if (eq(method, "textDocument/completion") or eq(method, "textDocument/signatureHelp") or eq(method, "textDocument/hover"))
            return try assist.respondWithCatalog(a, method, s.docs, i, byte, s.entries) orelse "null";
        var scope = s.docs;
        if (eq(method, "textDocument/rename") or eq(method, "textDocument/prepareRename") or eq(method, "textDocument/references")) {
            if (navigation.publicTarget(s.docs, i, byte)) |target| scope = try editor.consumers(a, s.io, s.docs, target, &s.cache, s.boundary);
        }
        return try navigation.respond(a, method, scope, i, byte, params) orelse "null";
    }

    fn handle(s: *Server, a: Allocator, msg: Json) !bool {
        const method = try string(msg, "method");
        const params = get(msg, "params");
        const id = get(msg, "id");
        if (id == .null) {
            if (eq(method, "exit")) return false;
            if (!s.initialized or s.shutdown) return true;
            if (eq(method, "workspace/didChangeWatchedFiles") or eq(method, "textDocument/didOpen") or eq(method, "textDocument/didChange") or eq(method, "textDocument/didClose") or eq(method, "textDocument/didSave"))
                try s.changed(a, method, params);
            return true;
        }
        const result = s.request(a, method, params) catch |err| {
            const code: i32 = switch (err) {
                error.NotInitialized => -32002,
                error.MethodNotFound => -32601,
                error.InvalidParams => -32602,
                error.InvalidRename => -32803,
                error.Shutdown => -32600,
                else => -32603,
            };
            const message: Text = if (err == error.InvalidRename) "Cannot safely rename this symbol. Check for name collisions, identity keys or an incomplete project." else @errorName(err);
            try s.sent.append(a, try json(a, .{ .jsonrpc = "2.0", .id = id, .@"error" = .{ .code = code, .message = message } }));
            return true;
        };
        try s.sent.append(a, try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}", .{ try json(a, id), result }));
        return true;
    }

    pub fn init(io: std.Io, gpa: Allocator, permanent: Allocator) !Server {
        return .{ .io = io, .gpa = gpa, .cache = .{ .gpa = gpa }, .snapshot = Arena.init(gpa), .entries = try catalog.entries(permanent) };
    }

    /// Take one JSON-RPC message and fill `sent`. False after `exit`.
    pub fn receive(s: *Server, a: Allocator, body: Text) !bool {
        s.sent = .empty;
        const message = std.json.parseFromSliceLeaky(Json, a, body, .{}) catch {
            try s.sent.append(a, "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}");
            return true;
        };
        return s.handle(a, message) catch |err| {
            std.log.warn("language server: {s}", .{@errorName(err)});
            return true;
        };
    }
};

pub fn main(init: std.process.Init) !u8 {
    var server = try Server.init(init.io, init.gpa, init.arena.allocator());
    defer server.snapshot.deinit();
    defer server.cache.sweep(true);
    defer if (server.boundary) |dir| init.gpa.free(dir);
    defer {
        for (server.choices.items) |choice| init.gpa.free(choice);
        server.choices.deinit(init.gpa);
    }
    var buf: [8192]u8 = undefined;
    var stdin = std.Io.File.stdin().readerStreaming(init.io, &buf);
    while (true) {
        var arena = Arena.init(init.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const frame = try read(a, &stdin.interface) orelse break;
        const keep = try server.receive(a, frame);
        for (server.sent.items) |body| try write(init.io, body);
        if (!keep) break;
    }
    return if (server.shutdown) 0 else 1;
}

test "content length frames and size limits" {
    var arena = Arena.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r = std.Io.Reader.fixed("content-length: 2\r\nContent-Type: application/json\r\n\r\n{}Content-Length: 99999999\r\n\r\n");
    try std.testing.expectEqualStrings("{}", (try read(a, &r)).?);
    try std.testing.expectError(error.FrameTooLong, read(a, &r));
}
test {
    _ = editor;
    _ = diagnose;
    _ = assist;
    _ = navigation;
    _ = naming;
    _ = catalog;
    _ = formatter;
    _ = @import("analysis.zig");
    _ = @import("colors.zig");
}
