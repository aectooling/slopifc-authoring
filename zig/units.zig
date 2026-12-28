//! Literal units shared by the strict parser, tolerant index and formatter.
const std = @import("std");
const Text = []const u8;
pub const Dimension = enum { length, angle, pressure, density, conductivity, specific_heat };
pub const Unit = struct {
    suffix: Text,
    dimension: Dimension,
    scale: f64 = 1,

    pub fn base(self: Unit) Text {
        for (all) |u| if (u.dimension == self.dimension and u.scale == 1) return u.suffix;
        unreachable;
    }
    pub fn convert(self: Unit, x: f64) f64 {
        // Preserve the original millimetre rounding.
        return if (self.scale < 1) x / (1 / self.scale) else x * self.scale;
    }
};
pub const all = [_]Unit{
    .{ .suffix = "m", .dimension = .length },
    .{ .suffix = "mm", .dimension = .length, .scale = 0.001 },
    .{ .suffix = "deg", .dimension = .angle },
    .{ .suffix = "Pa", .dimension = .pressure },
    .{ .suffix = "kPa", .dimension = .pressure, .scale = 1e3 },
    .{ .suffix = "MPa", .dimension = .pressure, .scale = 1e6 },
    .{ .suffix = "GPa", .dimension = .pressure, .scale = 1e9 },
    .{ .suffix = "kg/m3", .dimension = .density },
    .{ .suffix = "g/cm3", .dimension = .density, .scale = 1e3 },
    .{ .suffix = "W/mK", .dimension = .conductivity },
    .{ .suffix = "J/kgK", .dimension = .specific_heat },
    .{ .suffix = "kJ/kgK", .dimension = .specific_heat, .scale = 1e3 },
};
pub fn lookup(s: Text) ?Unit {
    for (all) |u| if (std.mem.eql(u8, s, u.suffix)) return u;
    return null;
}
fn word(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}
pub fn suffixStart(src: Text, start: usize) usize {
    var pos = start;
    while (pos < src.len and std.ascii.isDigit(src[pos])) pos += 1;
    if (pos + 1 < src.len and src[pos] == '.' and std.ascii.isDigit(src[pos + 1])) {
        pos += 1;
        while (pos < src.len and std.ascii.isDigit(src[pos])) pos += 1;
    }
    return pos;
}
// Consume a slash only within a recognized compound unit. 1m/x is division.
pub fn suffixEnd(src: Text, start: usize) usize {
    return scanSuffix(src, start, false);
}
pub fn editingSuffixEnd(src: Text, start: usize) usize {
    return scanSuffix(src, start, true);
}
fn scanSuffix(src: Text, start: usize, editing: bool) usize {
    var end = start;
    while (end < src.len and word(src[end])) end += 1;
    if (end > start and end < src.len and src[end] == '/') {
        var tail = end + 1;
        while (tail < src.len and word(src[tail])) tail += 1;
        if (lookup(src[start..tail]) != null) return tail;
        if (editing) {
            for (all) |u| if (std.mem.startsWith(u8, u.suffix, src[start..tail])) return tail;
        }
    }
    return end;
}

pub const Measurement = struct { name: Text, legacy: Text, dimension: Dimension, example: Text };
pub const measurements = [_]Measurement{
    .{ .name = "density", .legacy = "density_kg_m3", .dimension = .density, .example = "7850kg/m3" },
    .{ .name = "conductivity", .legacy = "conductivity_w_mk", .dimension = .conductivity, .example = "50W/mK" },
    .{ .name = "specific_heat", .legacy = "specific_heat_j_kgk", .dimension = .specific_heat, .example = "470J/kgK" },
    .{ .name = "young_modulus", .legacy = "young_modulus_pa", .dimension = .pressure, .example = "210GPa" },
    .{ .name = "yield_strength", .legacy = "yield_strength_pa", .dimension = .pressure, .example = "355MPa" },
};
pub fn measurement(name: Text) ?Measurement {
    for (measurements) |m| if (std.mem.eql(u8, name, m.name) or std.mem.eql(u8, name, m.legacy)) return m;
    return null;
}
