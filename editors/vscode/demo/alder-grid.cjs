module.exports = function withGrid(input) {
  const axes = [
    "# Reference axes at the cavity wall, hall, landing and garage wall centrelines.",
    'axes = grid("Alder Lane",',
    "  x: {A: d.axis, B: d.x1, C: d.x2, D: d.width - d.axis,",
    "      E: d.width + d.garage_width - d.garage_wall / 2},",
    '  y: {"1": d.axis, "2": d.study, "3": d.kitchen, "4": d.depth - d.axis},',
    "  elevation: d.ground, extension: 1.5m)",
    "",
  ].join("\n");
  return (
    input.replace("ground_plan =", axes + "\nground_plan =").trimEnd() +
    "\n  |> project(grid: axes, levels: [d.foundation, d.ground, d.first, d.loft])\n"
  );
};
