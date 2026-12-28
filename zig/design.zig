//! Resolved house inputs. Coordinates in metres, pitches in degrees.
const Text = []const u8;
const XY = [2]f64;
pub const Location = struct { latitude: [3]i32, longitude: [3]i32, elevation: f64 };
pub const Partition = struct { mark: Text, title: Text, start: XY, finish: XY };
pub const Opening = struct { mark: Text, host: Text, kind: Text, centre: f64, sill: f64, hand: Text };
pub const Floor = struct { partitions: []const Partition, joins: []const [2]Text, openings: []const Opening };
pub const Room = struct { first: bool, number: Text, title: Text, outline: []const XY, heated: bool, base: f64 };
pub const Placement = struct { mark: Text, first: bool, kind: Text, position: XY, facing: Text };
pub const Tree = struct { mark: Text, species: Text, position: XY, scale: f64 };
pub const Design = struct {
    project: Text,
    street: Text,
    identity: Text,
    name: Text,
    brick: Text,
    tile: Text,
    finishes: ?@import("residential_materials.zig").Schedule = null,
    location: ?Location,
    frontage: f64,
    plot_depth: f64,
    setback: f64,
    width: f64,
    depth: f64,
    hall: f64,
    foundation: f64,
    first: f64,
    loft: f64,
    pitch: f64,
    garage_width: f64,
    garage_start: f64,
    garage_end: f64,
    garage_floor: f64,
    garage_pitch: f64,
    going: f64,
    stair_start: f64,
    risers: usize,
    well: [2]XY,
    dormer: bool,
    chimney: [3]f64,
    lower: Floor,
    upper: Floor,
    rooms: []const Room,
    furniture: []const Placement,
    trees: []const Tree,
};
