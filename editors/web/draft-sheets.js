// These are model review cuts through the current preview meshes. The separately
// issued, manually annotated PDFs never change as a result of a browser edit.
import { PDFDocument, StandardFonts, grayscale } from "pdf-lib";
import sizes from "../../scripts/drawing_paper.json" with { type: "json" };

export const stocks = Object.keys(sizes);
const mm = 72 / 25.4;
const round = (n) => Math.round(n * 1000) / 1000;
const heavy = new Set([
  "IfcWall",
  "IfcBeam",
  "IfcSlab",
  "IfcColumn",
  "IfcFooting",
]);

// Work in world metres. Use one half-open intersection rule for shared edges,
// including triangles with a vertex exactly on the cutting plane.
function intersect({ geometry, matrix }, axis, station, lines) {
  const { min, max } = geometry.boundingBox;
  const m = matrix.elements;
  let lo = m[12 + axis],
    hi = lo;
  for (let i = 0; i < 3; i++) {
    const a = m[4 * i + axis] * min.getComponent(i);
    const b = m[4 * i + axis] * max.getComponent(i);
    lo += Math.min(a, b);
    hi += Math.max(a, b);
  }
  if (lo > station || hi <= station) return;
  const pos = geometry.attributes.position;
  const indices = geometry.index.array;
  const vertices = new Float64Array(3 * pos.count);
  for (let i = 0; i < pos.count; i++) {
    const x = pos.getX(i),
      y = pos.getY(i),
      z = pos.getZ(i);
    for (let j = 0; j < 3; j++)
      vertices[i * 3 + j] = m[j] * x + m[j + 4] * y + m[j + 8] * z + m[j + 12];
  }
  const vertical = 3 - axis; // A Z cut shows XY, a Y cut shows XZ.
  for (let i = 0; i < indices.length; i += 3) {
    let first;
    for (let j = 0; j < 3; j++) {
      const a = indices[i + j] * 3,
        b = indices[i + ((j + 1) % 3)] * 3;
      const da = vertices[a + axis] - station,
        db = vertices[b + axis] - station;
      if (da > 0 === db > 0) continue;
      const t = da / (da - db);
      const x = vertices[a] + t * (vertices[b] - vertices[a]);
      const y =
        vertices[a + vertical] +
        t * (vertices[b + vertical] - vertices[a + vertical]);
      if (!first) first = [x, y];
      else if (Math.hypot(first[0] - x, first[1] - y) > 1e-6)
        lines.push([first[0], first[1], x, y]);
    }
  }
}

export function reviewCuts(scene, study) {
  const planes = [
    ["A-101", "Ground floor plan", 2, 1.2],
    ["A-301", "Building section", 1, study.section],
    ...(study.planes ?? []),
  ];
  const cuts = [];
  for (const [number, title, axis, station, highlight] of planes) {
    const context = [],
      detail = [];
    for (const part of scene.parts) {
      const { name, kind } = part.product;
      if (study.omit && name.startsWith(study.omit)) continue;
      const bold = highlight ? name.startsWith(highlight) : heavy.has(kind);
      intersect(part, axis, station, bold ? detail : context);
    }
    // A roof-off study has no roof sheet. Never reuse a previous cut.
    if (highlight ? !detail.length : !detail.length && !context.length)
      continue;
    const bounds = [Infinity, Infinity, -Infinity, -Infinity];
    for (const lines of [context, detail])
      for (const [a, b, c, d] of lines) {
        bounds[0] = Math.min(bounds[0], a, c);
        bounds[1] = Math.min(bounds[1], b, d);
        bounds[2] = Math.max(bounds[2], a, c);
        bounds[3] = Math.max(bounds[3], b, d);
      }
    const rooms =
      axis === 2 && !highlight
        ? scene.rooms.filter(
            (room) =>
              room.floor <= station && 2 * room.label[2] - room.floor > station,
          )
        : [];
    cuts.push({
      number,
      title,
      axis,
      station,
      bounds,
      context,
      detail,
      highlight,
      rooms,
    });
  }
  return cuts;
}

// Both renderers consume the same paths and type positions, in plotted mm
// from the top left. Only the scale denominator changes when the paper changes.
export function layoutSheet(cut, study, summary, stock, portrait) {
  const [long, short] = sizes[stock];
  const [w, h] = portrait ? [short, long] : [long, short];
  const [x0, y0, x1, y1] = cut.bounds;
  const dx = x1 - x0,
    dy = y1 - y0;
  const fit = Math.max((dx * 1000) / (w - 88), (dy * 1000) / (h - 105));
  const scale =
    [
      10, 20, 25, 50, 75, 100, 125, 150, 200, 250, 300, 400, 500, 750, 1000,
    ].find((n) => n >= fit) ?? Math.ceil(fit / 1000) * 1000;
  const k = 1000 / scale;
  const left = (w - k * dx) / 2,
    right = w - left;
  const top = (h - 24 - k * dy) / 2,
    bottom = top + k * dy;
  const paths = [],
    labels = [];
  const path = (d, weight = 0.22, shade = 0) =>
    paths.push({ d, weight, shade });
  const line = (x, y, u, v, weight) =>
    path("M" + x + " " + y + "L" + u + " " + v, weight);
  const text = (x, y, value, size, bold = false) =>
    labels.push({ x, y, value, size, bold });
  const u = Math.min(1.5, Math.max(0.8, w / 520));
  for (const group of [cut.context, cut.detail]) {
    if (!group.length) continue;
    const d = group
      .map(
        ([a, b, c, d]) =>
          "M" +
          round(left + (a - x0) * k) +
          " " +
          round(bottom - (b - y0) * k) +
          "L" +
          round(left + (c - x0) * k) +
          " " +
          round(bottom - (d - y0) * k),
      )
      .join("");
    const light = group === cut.context;
    path(
      d,
      (light ? 0.24 : 0.52) * u,
      light ? (cut.highlight ? 0.6 : 0.25) : 0,
    );
  }
  // A tight plan can have a room label behind a cabinet or a partition.
  // Skip it rather than covering linework or another room's name.
  const taken = [];
  for (const {
    name,
    label: [x, y],
  } of cut.rooms) {
    if (!/^[ -~]+$/.test(name)) continue; // standard PDF fonts
    const size = Math.max(2.8, 3 * u);
    const half = (size * name.length * 0.3 + 1) / k;
    const rise = size / k;
    const hits = ([a, b, c, d]) =>
      Math.min(a, c) <= x + half &&
      Math.max(a, c) >= x - half &&
      Math.min(b, d) <= y + rise &&
      Math.max(b, d) >= y - rise;
    if (
      x - half < x0 ||
      x + half > x1 ||
      y - rise < y0 ||
      y + rise > y1 ||
      taken.some(hits) ||
      cut.detail.some(hits) ||
      cut.context.some(hits)
    )
      continue;
    taken.push([x - half, y - rise, x + half, y + rise]);
    text(
      left + (x - x0) * k - size * name.length * 0.24,
      bottom - (y - y0) * k + size * 0.35,
      name,
      size,
      true,
    );
  }
  // Dimension the extents actually intersected, including cladding and plant.
  for (const x of [left, right]) {
    line(x, bottom + 3, x, bottom + 11);
    line(x - 1, bottom + 10, x + 1, bottom + 8, 0.35);
  }
  for (const y of [top, bottom]) {
    line(left - 11, y, left - 3, y);
    line(left - 10, y + 1, left - 8, y - 1, 0.35);
  }
  line(left, bottom + 9, right, bottom + 9);
  line(left - 9, top, left - 9, bottom);
  text(w / 2 - 5 * u, bottom + 15, String(Math.round(dx * 1000)), 3.3 * u);
  text(left - 25, (top + bottom) / 2, String(Math.round(dy * 1000)), 3.1);
  path("M12 12H" + (w - 12) + "V" + (h - 12) + "H12Z", 0.45);
  text(
    18,
    22,
    (cut.axis === 2 ? "PLAN    /    Z" : "SECTION    /    Y") +
      " = " +
      cut.station.toFixed(2) +
      " m",
    3.2 * u,
    true,
  );
  text(
    w - 67 * u,
    22,
    cut.axis === 2 ? "NORTH   /   PAGE UP" : "LOOKING NORTH",
    3.2 * u,
    true,
  );
  // A 30 mm print check independent of the chosen model scale.
  const mid = w / 2;
  line(mid - 15, 22, mid + 15, 22, 0.5);
  for (const x of [mid - 15, mid, mid + 15]) line(x, 20, x, 23);
  text(mid - 6, 19, round(30 / k) + " m", 2.8, true);
  const y = h - 42;
  line(12, y, w - 12, y, 0.5);
  for (const x of [w * 0.44, w * 0.74]) line(x, y, x, h - 12);
  text(17, y + 7, study.code + "   /   REVIEW DRAFT", 3, true);
  text(17, y + 16, study.title, 5 * u, true);
  text(17, y + 24, "NOT FOR CONSTRUCTION", 3);
  text(w * 0.44 + 4, y + 7, cut.number, 3.4, true);
  text(w * 0.44 + 4, y + 16, cut.title, 4.6 * u, true);
  text(w * 0.44 + 4, y + 24, summary, 3);
  text(w * 0.74 + 4, y + 7, stock + "   /   1:" + scale, 3.6, true);
  text(w * 0.74 + 4, y + 16, "Print at 100%", 3);
  text(w * 0.74 + 4, y + 24, "Cut extents in mm", 2.7);
  return { w, h, paths, labels, scale };
}

export async function sheetsPDF(sheets, title) {
  const doc = await PDFDocument.create();
  doc.setTitle(title + " - Review draft");
  const regular = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  for (const { w, h, paths, labels } of sheets) {
    const page = doc.addPage([w * mm, h * mm]);
    for (const { d, weight, shade } of paths)
      page.drawSvgPath(d, {
        x: 0,
        y: h * mm,
        scale: mm,
        borderWidth: weight,
        borderColor: grayscale(shade),
      });
    for (const label of labels)
      page.drawText(label.value, {
        x: label.x * mm,
        y: (h - label.y) * mm,
        size: label.size * mm,
        font: label.bold ? bold : regular,
        color: grayscale(0),
      });
  }
  return doc.save();
}
