const fs = require("node:fs"),
  path = require("node:path"),
  assert = require("node:assert/strict");
const { buildSync } = require("esbuild");
const { createHash } = require("node:crypto");
const mod = { exports: {} };
new Function(
  "module",
  "require",
  buildSync({
    entryPoints: [path.join(__dirname, "../src/scene.ts")],
    bundle: true,
    platform: "node",
    external: ["three"],
    write: false,
  }).outputFiles[0].text,
)(mod, require);

module.exports = ({ source, frame, runs, invoke, out }) => {
  const dest = fs.mkdtempSync(path.join(out, "examples-"));
  const lines = {},
    levels = {},
    axes = {};
  function capture(id, file, edit = (x) => x) {
    const entry = "components/" + file;
    const code = edit(source(entry));
    const files = { [entry]: code };
    const { data } = frame(id, entry, files);
    const scene = mod.exports.decode(Uint8Array.from(data).buffer);
    const exportPath = path.join(dest, id);
    const result = invoke(entry, files, "build-buffers", ["-o", exportPath]);
    assert.equal(result.status, 0, result.stderr.toString());
    const manifest = JSON.parse(
      fs.readFileSync(path.join(exportPath, "manifest.json")),
    );
    const ifc = fs.readFileSync(path.join(exportPath, "model.ifc"), "utf8");
    assert.equal(
      createHash("sha256").update(ifc).digest("hex"),
      manifest.ifc_sha256,
    );
    assert(
      runs[id].ids.every((key) =>
        manifest.identities.some((row) => row.GlobalId === key),
      ),
    );
    const name = path.basename(file) + ".slopifc";
    fs.writeFileSync(path.join(exportPath, name), code);
    if (file === "envelope/building") {
      fs.writeFileSync(
        path.join(exportPath, "catalog.slopifc"),
        source("components/envelope/catalog"),
      );
      levels[id] = Object.fromEntries(
        [
          ...ifc.matchAll(
            /IFCBUILDINGSTOREY\('[^']+',\$,'([^']+)',.*?,([-.\d]+)\);/g,
          ),
        ].map((m) => [m[1], Number(m[2])]),
      );
      assert.deepEqual(levels[id], {
        Ground: 0,
        Eaves: id === "original" ? 3 : 4,
      });
    }
    if (file === "axis-frame") {
      const points = {};
      for (const part of scene.parts) {
        const hit = part.product.name.match(/\/(front|back)\/([ABC])$/);
        if (hit)
          points[hit[2] + (hit[1] === "front" ? 1 : 2)] =
            part.matrix.elements.slice(12, 15);
      }
      assert.equal(Object.keys(points).length, 6);
      for (const [i, c] of [..."ABC"].entries())
        for (const j of [1, 2])
          assert.deepEqual(points[c + j], [
            i * (id === "grid" ? 3 : 4),
            4 * (j - 1),
            0,
          ]);
      assert(!ifc.includes("IFCGRID("));
      axes[id] = { points, top: scene.bounds.max.z };
    }
    if (file === "casements")
      assert.equal(
        scene.products.find((p) => p.name.endsWith("/W02")).width,
        id === "windows" ? 1 : 1.6,
      );
    lines[id] = code.split(/\r?\n/);
    scene.dispose();
  }
  capture("original", "envelope/building");
  capture("high", "envelope/building", (s) =>
    s.replace('"Eaves", 3m', '"Eaves", 4m'),
  );
  capture("windows", "casements");
  capture("wide", "casements", (s) => s.replace("width: 1m", "width: 1.6m"));
  capture("fix", "fixings");
  capture("grid", "axis-frame");
  capture("long", "axis-frame", (s) => s.replace("bay = 3m", "bay = 4m"));
  return { payload: { examples: true, runs, lines, levels, axes }, dest };
};
