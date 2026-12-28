const fs = require("node:fs"),
  path = require("node:path");
const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const { buildSync } = require("esbuild");
const root = path.resolve(__dirname, "../../..");
const out = path.join(root, "out/alder-datums");
const src = path.join(root, "examples/scratch/alder");
const project = path.join(out, "project");
const entry = path.join(project, "house.slopifc");
const cli =
  process.env.SLOPIFC_WORKER ||
  path.resolve(__dirname, "../dist/slopifc-authoring.exe");
const read = (name) => fs.readFileSync(name, "utf8");
const verify = process.argv.includes("--verify");
if (!verify) {
  fs.mkdirSync(project, { recursive: true });
  fs.cpSync(path.join(src, "lib"), path.join(project, "lib"), {
    recursive: true,
  });
}
const input = read(path.join(src, "house.slopifc"));
const source = require("./alder-grid.cjs")(input);
if (verify) assert.equal(read(entry), source);
else fs.writeFileSync(entry, source);
function frame(file) {
  const bytes = execFileSync(cli, ["preview", file], {
    input: "[]",
    windowsHide: true,
    maxBuffer: 64 * 1024 * 1024,
  });
  const size = bytes.readUInt32LE(0);
  const header = JSON.parse(bytes.subarray(4, size + 4));
  const body = bytes.subarray(size + 4);
  for (const product of header.products) product.source = null;
  return { body, header };
}
const { body, header } = frame(entry);
const base = frame(path.join(src, "house.slopifc"));
assert.deepEqual(header.coordinates.levels, base.header.coordinates.levels);
assert.deepEqual(
  header.products.map((p) => p.guid),
  base.header.products.map((p) => p.guid),
);
assert(body.equals(base.body), "The grid must leave IFC geometry unchanged");
console.log(header.coordinates, header.products.length, body.length);
const json = Buffer.from(JSON.stringify(header));
const prefix = Buffer.alloc(4 + Math.ceil(json.length / 4) * 4, 32);
prefix.writeUInt32LE(prefix.length - 4);
json.copy(prefix, 4);
const bytes = Buffer.concat([prefix, body]);
if (process.argv.includes("--inspect")) {
  const mod = { exports: {} };
  new Function(
    "module",
    "require",
    buildSync({
      entryPoints: [path.resolve(__dirname, "../src/scene.ts")],
      write: false,
      bundle: true,
      platform: "node",
      external: ["three"],
    }).outputFiles[0].text,
  )(mod, require);
  const scene = mod.exports.decode(
    bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.length),
  );
  console.log(scene.bounds);
  const bounds = scene.parts.map(({ geometry, matrix, product: p }) => {
    const box = geometry.boundingBox.clone().applyMatrix4(matrix);
    return [
      p.kind,
      p.name,
      ...[...box.min, ...box.max].map((x) => +x.toFixed(4)),
    ].join(" ");
  });
  fs.writeFileSync(path.join(out, "bounds.txt"), bounds.join("\n"));
  process.exit();
}

const js = buildSync({
  entryPoints: [path.join(__dirname, "alder.js")],
  write: false,
  bundle: true,
  minify: true,
  legalComments: "inline",
}).outputFiles[0].text;
const html = read(path.join(__dirname, "alder.html"))
  .replace("FRAME", () => bytes.toString("base64"))
  .replace(
    "VIEWER",
    () =>
      js.replaceAll("</script", "<\\/script") +
      "\n/*" +
      read(path.resolve(__dirname, "../node_modules/three/LICENSE")) +
      "*/",
  );
const output = path.join(out, "Alder-Lane.html");
if (verify) assert(read(output) === html, "Outdated offline HTML");
else fs.writeFileSync(output, html);
async function test() {
  const browser = await require("./browser.cjs")();
  try {
    const page = await browser.newPage({
      offline: true,
      viewport: { width: 960, height: 740 },
    });
    page.setDefaultTimeout(6500);
    const errors = [];
    page.on("pageerror", (e) => {
      console.error(String(e).slice(0, 200));
      errors.push(e.message);
    });
    await page.goto(require("node:url").pathToFileURL(output).href + "#film");
    await page.waitForFunction(() => window.seek);
    for (const width of [960, 390]) {
      await page.setViewportSize({ width, height: width > 600 ? 740 : 770 });
      for (const key of ["3D", "Front", "Ground", "First"]) {
        await page
          .locator("nav button")
          .getByText(key, { exact: true })
          .click();
        if (!verify)
          await page.screenshot({ path: path.join(out, key + width + ".png") });
      }
    }
    await page.setViewportSize({ width: 960, height: 740 });
    await page.locator("nav button").first().click();
    const labels = () =>
      page.locator("#overlay").evaluate((c) => c.toDataURL().length);
    const both = await labels();
    await page.locator("#levels").click();
    const grids = await labels();
    await page.locator("#grids").click();
    const empty = await labels();
    await page.locator("#levels").click();
    const levels = await labels();
    assert(both > grids && both > levels && levels > empty && grids > empty);
    await page.locator("#grids").click();
    await page.locator("#model").click({ position: { x: 330, y: 200 } });
    assert.match(await page.locator("#detail").innerText(), /IFC/);
    await page.locator("#tour").click();
    await page.getByText(/Pause/).click();
    await page.locator("#fit").click();
    if (process.argv.includes("--film")) await record(page);
    console.log(
      "Verified all four views, toggles, product picking, mobile layout and tour controls.",
    );
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
}
test().catch((e) => {
  console.error(String(e.stack).slice(0, 400));
  process.exitCode = 1;
});

async function record(page) {
  const { once } = require("node:events");
  const fps = 24;
  const ff = require("node:child_process").spawn(
    "ffmpeg",
    [
      "-y",
      "-loglevel",
      "error",
      "-f",
      "image2pipe",
      "-vcodec",
      "png",
      "-framerate",
      String(fps),
      "-i",
      "pipe:0",
      "-vcodec",
      "libx264",
      "-preset",
      "fast",
      "-crf",
      "15",
      "-pix_fmt",
      "yuv420p",
      "-movflags",
      "+faststart",
      path.join(out, "Alder-Lane.mp4"),
    ],
    { stdio: ["pipe", "ignore", "inherit"], windowsHide: true },
  );
  const done = once(ff, "close");
  try {
    await page.setViewportSize({ width: 1200, height: 900 });
    await page.mouse.move(0, 0);
    await page.evaluate(() => document.activeElement.blur());
    for (let i = 0; i < 20 * fps; ) {
      const t = i / fps;
      await page.evaluate((t) => window.seek(t), t);
      const still = await page.screenshot();
      const copies = t >= 5 && t < 17 ? 4 * fps : 1;
      for (let j = 0; j < copies; j++)
        if (!ff.stdin.write(still)) await once(ff.stdin, "drain");
      i += copies;
    }
  } finally {
    ff.stdin.end();
  }
  assert.equal((await done)[0], 0);
}
