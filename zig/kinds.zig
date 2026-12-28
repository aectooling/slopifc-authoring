//! IFC4 classes and their enumeration spellings. Doors and windows use the
//! operation or partitioning enumeration for the role.
const std = @import("std");
const Text = []const u8;
pub const Kind = struct {
    name: Text,
    class: Text,
    roles: Text,
    aggregate: bool = false,
    pub fn role(k: Kind, input: ?Text) Text {
        const word = input orelse return "NOTDEFINED";
        var it = std.mem.tokenizeScalar(u8, k.roles, ' ');
        while (it.next()) |token| if (matches(word, token)) return token;
        return if (matches(word, "NOTDEFINED")) "NOTDEFINED" else "USERDEFINED";
    }
};
fn matches(a: Text, b: Text) bool {
    var i: usize = 0;
    for (a) |c| {
        if (c == '_') continue;
        while (i < b.len and b[i] == '_') i += 1;
        if (i >= b.len or std.ascii.toUpper(c) != b[i]) return false;
        i += 1;
    }
    return i == b.len;
}
pub const table = [_]Kind{
    .{ .name = "member", .class = "IfcMember", .roles = "BRACE CHORD COLLAR MEMBER MULLION PLATE POST PURLIN RAFTER STRINGER STRUT STUD" },
    .{ .name = "beam", .class = "IfcBeam", .roles = "BEAM JOIST HOLLOWCORE LINTEL SPANDREL T_BEAM" },
    .{ .name = "column", .class = "IfcColumn", .roles = "COLUMN PILASTER" },
    .{ .name = "plate", .class = "IfcPlate", .roles = "CURTAIN_PANEL SHEET" },
    .{ .name = "slab", .class = "IfcSlab", .roles = "FLOOR ROOF LANDING BASESLAB" },
    .{ .name = "covering", .class = "IfcCovering", .roles = "CEILING FLOORING CLADDING ROOFING MOLDING SKIRTINGBOARD INSULATION MEMBRANE SLEEVING WRAPPING" },
    .{ .name = "railing", .class = "IfcRailing", .roles = "HANDRAIL GUARDRAIL BALUSTRADE" },
    .{ .name = "furniture", .class = "IfcFurniture", .roles = "CHAIR TABLE DESK BED FILECABINET SHELF SOFA" },
    .{ .name = "stair_flight", .class = "IfcStairFlight", .roles = "STRAIGHT WINDER SPIRAL CURVED FREEFORM" },
    .{ .name = "chimney", .class = "IfcChimney", .roles = "" },
    .{ .name = "fastener", .class = "IfcMechanicalFastener", .roles = "ANCHORBOLT BOLT DOWEL NAIL NAILPLATE RIVET SCREW SHEARCONNECTOR STAPLE STUDSHEARCONNECTOR" },
    .{ .name = "stair", .class = "IfcStair", .aggregate = true, .roles = "STRAIGHT_RUN_STAIR TWO_STRAIGHT_RUN_STAIR QUARTER_WINDING_STAIR QUARTER_TURN_STAIR HALF_WINDING_STAIR HALF_TURN_STAIR TWO_QUARTER_WINDING_STAIR TWO_QUARTER_TURN_STAIR THREE_QUARTER_WINDING_STAIR THREE_QUARTER_TURN_STAIR SPIRAL_STAIR DOUBLE_RETURN_STAIR CURVED_RUN_STAIR TWO_CURVED_RUN_STAIR" },
    .{ .name = "roof", .class = "IfcRoof", .aggregate = true, .roles = "FLAT_ROOF SHED_ROOF GABLE_ROOF HIP_ROOF HIPPED_GABLE_ROOF GAMBREL_ROOF MANSARD_ROOF BARREL_ROOF RAINBOW_ROOF BUTTERFLY_ROOF PAVILION_ROOF DOME_ROOF FREEFORM" },
    .{ .name = "curtain_wall", .class = "IfcCurtainWall", .aggregate = true, .roles = "" },
    .{ .name = "assembly", .class = "IfcElementAssembly", .aggregate = true, .roles = "ACCESSORY_ASSEMBLY ARCH BEAM_GRID BRACED_FRAME GIRDER REINFORCEMENT_UNIT RIGID_FRAME SLAB_FIELD TRUSS" },
    .{ .name = "door", .class = "IfcDoor", .aggregate = true, .roles = "SINGLE_SWING_LEFT SINGLE_SWING_RIGHT DOUBLE_DOOR_SINGLE_SWING DOUBLE_DOOR_SINGLE_SWING_OPPOSITE_LEFT DOUBLE_DOOR_SINGLE_SWING_OPPOSITE_RIGHT DOUBLE_SWING_LEFT DOUBLE_SWING_RIGHT DOUBLE_DOOR_DOUBLE_SWING SLIDING_TO_LEFT SLIDING_TO_RIGHT DOUBLE_DOOR_SLIDING FOLDING_TO_LEFT FOLDING_TO_RIGHT DOUBLE_DOOR_FOLDING REVOLVING ROLLINGUP SWING_FIXED_LEFT SWING_FIXED_RIGHT" },
    .{ .name = "window", .class = "IfcWindow", .aggregate = true, .roles = "SINGLE_PANEL DOUBLE_PANEL_VERTICAL DOUBLE_PANEL_HORIZONTAL TRIPLE_PANEL_VERTICAL TRIPLE_PANEL_BOTTOM TRIPLE_PANEL_TOP TRIPLE_PANEL_LEFT TRIPLE_PANEL_RIGHT TRIPLE_PANEL_HORIZONTAL" },
};
pub fn find(name: Text, aggregate: bool) ?Kind {
    for (table) |k| if (k.aggregate == aggregate and std.mem.eql(u8, name, k.name)) return k;
    return null;
}
