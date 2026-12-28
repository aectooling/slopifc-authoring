//! The bundled modules, named once for the build script, the evaluator and the catalog.
pub const modules = [_][]const u8{ "std:profiles", "std:fittings", "std:windows", "std:materials", "std:roofs", "std:stairs", "std:layout", "std:solids", "std:runs", "std:fill" };
/// The names as a sentence lists them.
pub const names = blk: {
    var text: []const u8 = modules[0];
    for (modules[1..], 2..) |name, i| text = text ++ (if (i == modules.len) " or " else ", ") ++ name;
    break :blk text;
};
