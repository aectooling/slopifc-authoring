//! From the text of a program to its IFC model. The command line and the
//! playground's page (web_compiler.zig) both go this way.
const std = @import("std");
const ifc = @import("slopifc");
const coords = @import("coordinates.zig");
const exchange = @import("coordinate_ifc.zig");
const eval = @import("eval.zig");
const val = @import("value.zig");
const Assembly = @import("assembly.zig").Assembly;
const Text = []const u8;
const Allocator = std.mem.Allocator;

pub const Design = struct {
    raw: val.Value,
    datums: ?coords.Data,
    assembly: Assembly,

    pub fn read(a: Allocator, io: std.Io, entry: Text, overlays: []const eval.Overlay, sources: ?*eval.Sources, diag: *eval.Diagnostic) !Design {
        return readOption(a, io, entry, overlays, sources, null, diag);
    }

    pub fn readOption(a: Allocator, io: std.Io, entry: Text, overlays: []const eval.Overlay, sources: ?*eval.Sources, option: ?@import("options.zig").Option, diag: *eval.Diagnostic) !Design {
        const raw = try eval.evaluateOption(a, io, entry, diag, overlays, sources, option);
        var datums = if (coords.is(raw, "project")) try coords.parse(a, raw, &diag.message) else null;
        const assembly = try @import("assembly.zig").resolveWith(a, raw, diag, if (sources) |s| &s.products else null);
        if (datums) |*metadata| {
            // With several buildings, each has its own levels.
            const levels = try a.alloc(val.Level, if (assembly.buildings.items.len > 0) 0 else assembly.levels.items.len);
            for (levels, assembly.levels.items[0..levels.len]) |*to, l| to.* = .{ .name = l.name, .elevation = l.elevation };
            metadata.levels = levels;
        }
        return .{ .raw = raw, .datums = datums, .assembly = assembly };
    }

    /// Only the outer project can choose a namespace. A component key called
    /// "identity" in a plain map is just another occurrence.
    pub fn declaredIdentity(d: Design) ?Text {
        if (!coords.is(d.raw, "project")) return null;
        return if (val.field(d.raw, "identity")) |key| key.text else null;
    }

    pub fn bytes(d: Design, a: Allocator, project: Text, identity: Text) !Text {
        const model = try d.author(a, project, identity);
        defer model.close();
        return model.bytes();
    }

    /// The caller closes the model.
    pub fn author(d: Design, a: Allocator, project: Text, identity: Text) !ifc.Model {
        return d.authorWith(a, project, identity, null);
    }

    pub fn authorWith(d: Design, a: Allocator, project: Text, identity: Text, snapshot: ?*@import("rebuild.zig").Snapshot) !ifc.Model {
        const model = try @import("components.zig").emitWith(a, d.assembly, project, identity, snapshot);
        errdefer model.close();
        if (d.datums) |datums| {
            // Grids, survey data and extra levels belong to a separate
            // transaction. Always attach them to the new assembly.
            if (snapshot) |s| if (s.blocks.items.len != 0) {
                s.file = try model.bytes();
            };
            try exchange.attach(a, model, identity, datums, d.assembly.buildings.items.len > 0);
        }
        return model;
    }
};

/// What has to hold for a file that is given away.
pub fn verify(a: Allocator, model: ifc.Model, datums: ?coords.Data) !void {
    if (datums) |d| try exchange.verify(model, d);
    if ((try model.ofType("IfcProduct")).len == 0) return error.EmptyModel;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (try model.ofType("IfcRoot")) |id| {
        const guid = try model.get(.text, id, "GlobalId");
        if (guid.len != 22 or (try seen.getOrPut(a, guid)).found_existing) return error.InvalidIdentity;
    }
}
