// Record a second, unretimed demo. Every input event invokes the extension's
// scheduler and the packaged native worker, with no prebuilt scene frames.
const fs = require("node:fs"),
  path = require("node:path"),
  assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const launch = require("./browser.cjs");
const { buildSync } = require("esbuild");
const ext = path.dirname(__dirname),
  root = path.resolve(ext, "../..");
const out = path.join(root, "out/demo-050"),
  base = path.join(root, "examples/scratch/alder");
const read = (file) => fs.readFileSync(file, "utf8");
const dist = (name) => path.join(ext, "dist", name);
const src = (name) => path.join(base, "lib", name + ".slopifc");
const original = {
  datums: read(src("datums")),
  materials: read(src("materials")),
};
const datum = original.datums.split(/\r?\n/),
  finish = original.materials.split(/\r?\n/);
const editor = {
  datums: [
    [
      [2, datum[1]],
      [3, datum[2]],
      [4, datum[3]],
      [5, datum[4]],
      [6, datum[5]],
      [7, ""],
    ],
    2,
    "2.7m",
  ],
  materials: [
    [
      [6, finish[5].split(",")[0] + ", …)"],
      [7, finish[6]],
      [8, "  |> thermal(…)"],
      [9, finish[8]],
      [10, '  |> properties("AlderFinish", …)'],
      [11, finish[10].split(",")[0] + ", …)"],
    ],
    3,
    "161, 74, 54",
  ],
};
const code = buildSync({
  entryPoints: [path.join(ext, "src/worker.ts")],
  write: false,
  platform: "node",
  bundle: true,
}).outputFiles[0].text;
const mod = { exports: {} };
new Function("module", "require", code)(mod, require);
const { Refresh, run } = mod.exports;
const source = read(path.join(__dirname, "live.html"))
  .replace("/*VIEWER_CSS*/", () => read(dist("viewer.css")))
  .replace("/*VIEWER_JS*/", () =>
    read(dist("viewer.js")).replaceAll("</script", "<\\/script"),
  );
async function main() {
  const browser = await launch();
  let refresh;
  try {
    const size = { width: 1600, height: 900 };
    const ctx = await browser.newContext({
      offline: true,
      viewport: size,
      recordVideo: { dir: out, size },
    });
    const page = await ctx.newPage(),
      video = page.video();
    page.setDefaultTimeout(9000);
    const files = { ...original },
      errors = [],
      runs = [];
    page.on("pageerror", (e) => {
      errors.push(String(e).slice(0, 150));
      console.log(errors.at(-1));
    });
    const send = (p) => p.catch((e) => errors.push(String(e).slice(0, 150)));
    refresh = new Refresh(
      async (signal) => {
        const start = performance.now(),
          revision = refresh.revision;
        const data = await run(
          dist("slopifc-authoring.exe"),
          path.join(base, "house.slopifc"),
          Object.entries(files).map(([file, source]) => ({
            path: src(file),
            source,
          })),
          signal,
        );
        const h = JSON.parse(
          Buffer.from(
            data,
            4,
            new DataView(data).getUint32(0, true),
          ).toString(),
        );
        runs.push({
          revision,
          workerMs: Math.round(performance.now() - start),
          fallbacks: h.fallbacks,
          products: h.products.length,
          ids: h.products.map((p) => p.guid).sort(),
        });
        return data;
      },
      (revision, data) =>
        send(
          page.evaluate(
            ([r, b]) => accept(r, b),
            [revision, Buffer.from(data).toString("base64")],
          ),
        ),
      (revision, error) =>
        send(
          page.evaluate(
            ([revision, message]) => host({ type: "error", revision, message }),
            [revision, error.replaceAll("\\", "/").split("/").at(-1)],
          ),
        ),
    );
    await page.exposeFunction("edit", (file, value) => {
      assert(Object.hasOwn(editor, file));
      files[file] = original[file].replace(editor[file][2], () => value);
      return refresh.schedule();
    });
    const show = (file) =>
      page.evaluate(
        ([file, args]) => present(file, ...args),
        [file, editor[file]],
      );
    const title = (...args) => page.evaluate((args) => describe(...args), args);
    const stay = (n) => page.waitForTimeout(n);
    const shot = (id) =>
      page.screenshot({ path: path.join(out, "shot-live" + id + ".png") });
    const result = async (index, kind = "rendered") => {
      await page.waitForFunction((i) => events.length > i, index);
      const m = await page.evaluate((i) => events[i], index);
      assert.equal(m.type, kind);
      console.log(m.type, m.revision, m.ms, m.products);
      await stay(200);
      await shot(index);
      return m;
    };
    const replace = async (text) => {
      await page.locator("#edit").selectText();
      await stay(450);
      await page.locator("#edit").pressSequentially(text, { delay: 75 });
    };
    await page.setContent(source);
    await show("datums");
    const first = await result(0);
    await stay(1500);
    await title(
      "02 / 04   ·   SHARED HEIGHT",
      "Raise both storeys",
      "Change the shared height from 2.7 m to 3.2 m. Watch the roof rise by a metre.",
    );
    await stay(700);
    await replace("3.2m");
    const changed = await result(1);
    assert.deepEqual(first.camera, changed.camera);
    assert(Math.abs(changed.bounds[5] - first.bounds[5] - 1) < 0.0001);
    await stay(1800);
    await title(
      "03 / 04   ·   DIAGNOSTICS",
      "Try degrees instead",
      "A storey needs a length. The preview keeps the last valid house in view.",
    );
    await stay(600);
    await replace("3.2deg");
    const bad = await result(2, "failed");
    assert.match(bad.error, /length/);
    await stay(2000);
    await title(
      "03 / 04   ·   DIAGNOSTICS",
      "Restore metres",
      "The error clears as soon as the worker accepts the new value. The camera stays in place.",
    );
    await replace("3.2m");
    const restored = await result(3);
    assert.deepEqual(restored.bounds, changed.bounds);
    assert.deepEqual(restored.camera, first.camera);
    await stay(1600);
    await title(
      "04 / 04   ·   MATERIALS",
      "Switch the brick colour",
      "Edit a second library while the new storey height is still unsaved.",
    );
    await show("materials");
    await stay(1050);
    await replace("232, 205, 154");
    const end = await result(4);
    assert.deepEqual(end.camera, first.camera);
    assert.deepEqual(end.bounds, changed.bounds);
    await stay(2600);
    assert.equal(await page.evaluate(() => events.length), 5);
    assert.equal(runs.length, 4);
    for (const r of runs) {
      assert.equal(r.fallbacks, 0);
      assert.deepEqual(r.ids, runs[0].ids);
    }
    for (const file of Object.keys(original))
      assert.equal(read(src(file)), original[file]);
    assert.deepEqual(errors, []);
    const log = {
      events: await page.evaluate(() => events),
      native: runs.map(({ ids, ...rest }) => rest),
    };
    fs.writeFileSync(
      path.join(out, "live-run.json"),
      JSON.stringify(log, null, 2) + "\n",
    );
    await ctx.close();
    const recording = await video.path();
    execFileSync(
      "ffmpeg",
      [
        "-v",
        "error",
        "-y",
        "-i",
        recording,
        "-an",
        "-c:v",
        "libx264",
        "-crf",
        "16",
        "-pix_fmt",
        "yuv420p",
        "-movflags",
        "+faststart",
        path.join(out, "slopifc-live.mp4"),
      ],
      { windowsHide: true },
    );
  } finally {
    refresh?.stop();
    await browser.close();
  }
}
main().catch((e) => {
  console.error(String(e.stack || e).slice(0, 520));
  process.exitCode = 1;
});
