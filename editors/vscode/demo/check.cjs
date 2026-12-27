// Exercise the portable file offline with real pointer input and scaled layouts.
const launch = require("./browser.cjs");
const path = require("node:path");
const { pathToFileURL } = require("node:url");
const assert = require("node:assert/strict");
const out = path.resolve(__dirname, "../../../out/demo-050");
async function main() {
  const browser = await launch();
  try {
    for (const [width, height] of [
      [390, 844],
      [1440, 900],
      [360, 640],
    ]) {
      const page = await browser.newPage({
        viewport: { width, height },
        offline: true,
      });
      const errors = [];
      page.on("pageerror", (e) => errors.push(String(e).slice(0, 220)));
      page.on("request", (r) => {
        if (/^https?:/.test(r.url())) errors.push("Network request");
      });
      page.setDefaultTimeout(6500);
      await page.goto(
        pathToFileURL(path.join(out, "slopifc-replay.html")).href,
      );
      await page.waitForFunction(() => window.demo?.status.lastDraw);
      await page.click("#toggle");
      assert.equal(
        await page.evaluate(() => window.demo.status.playing),
        false,
      );
      const settled = async () =>
        page.evaluate(async () => {
          for (let i = 0; i < 4; i++)
            await new Promise((r) => requestAnimationFrame(r));
        });
      const chapter = async (i) => {
        await page.click("#progress button:nth-child(" + i + ")");
        await page.waitForFunction(
          () =>
            window.demo.status.current === "error" ||
            window.demo.status.lastDraw.revision ===
              window.demo.status.revision,
        );
        await settled();
      };
      const count = () =>
        page.evaluate(() => window.demo.status.lastDraw.products);
      const pose = () =>
        page.evaluate(() => [
          ...window.poseControl.camera.position.toArray(),
          ...window.poseControl.control.target.toArray(),
        ]);
      const screen = () => page.locator("canvas:not(.guides)").boundingBox();
      const bounds = await screen(),
        region = await page.locator("#screen").boundingBox();
      assert(
        Math.abs(bounds.width - region.width) < 1,
        "Canvas should span the full preview",
      );
      const original = await page.evaluate(
        () => window.demo.status.lastDraw.bounds,
      );
      await chapter(2);
      const changed = await page.evaluate(
        () => window.demo.status.lastDraw.bounds,
      );
      assert(
        Math.abs(changed[5] - original[5] - 1) < 0.0001,
        "One metre higher",
      );
      await chapter(3);
      assert.equal(await count(), 143);
      await page.evaluate(() => window.demo.timeline(13.99999));
      await settled();
      const before = await pose();
      const pixels = await page.locator("canvas:not(.guides)").screenshot();
      await chapter(4);
      assert.equal(
        await page.locator("header span").textContent(),
        "Last valid model",
      );
      assert.match(await page.locator("[role=alert]").textContent(), /length/);
      assert.ok(before.every(Number.isFinite));
      assert((await pose()).every((x, i) => Math.abs(before[i] - x) < 0.0001));
      // Hide only the overlaid diagnostic to compare the whole canvas.
      await page.evaluate(() => {
        document.querySelector("[role=alert]").style.visibility = "hidden";
      });
      assert.ok(
        pixels.equals(await page.locator("canvas:not(.guides)").screenshot()),
        "Last good canvas changed",
      );
      await chapter(5);
      assert.equal(await page.locator("[role=alert]").count(), 0);
      const point = await page.evaluate(() => {
        const [x, y] = zoomPoint(),
          el = document.getElementById("screen"),
          box = el.getBoundingClientRect(),
          k = box.width / el.offsetWidth;
        return [box.left + x * k, box.top + y * k];
      });
      await page.mouse.click(...point);
      await page.waitForSelector("aside strong");
      assert.equal(
        await page.locator("aside strong").textContent(),
        "Window W01",
      );
      await page.click("aside button:not(.close)");
      assert.equal(
        await page.evaluate(() => window.demo.status.selectedSource?.line),
        30,
      );
      assert.equal(
        await page.locator("#file").textContent(),
        "lib/ground.slopifc",
      );
      await page.screenshot({ path: path.join(out, "shot-" + width + ".png") });
      await page.click("aside button.close");
      const start = await pose();
      await page.mouse.move(...point);
      await page.mouse.down();
      await page.mouse.move(point[0] + 45, point[1] - 40, { steps: 6 });
      await page.mouse.up();
      await settled();
      assert.notDeepEqual(await pose(), start);
      await chapter(6);
      assert.equal(await count(), 3);
      await chapter(7);
      assert.equal(await count(), 1);
      await chapter(8);
      assert.equal(await count(), 143);
      await chapter(5);
      await page.click("#toggle");
      await page.waitForFunction(() => window.demo.status.clock >= 23);
      assert.equal(
        await page.evaluate(() => window.demo.status.selectedSource?.line),
        30,
      );
      assert(await page.evaluate(() => window.demo.status.playing));
      assert.deepEqual(errors, []);
      console.log(
        width,
        height,
        "offline scene, edit, retention, recovery, pick, source, orbit, playback OK",
      );
      await page.close();
    }
  } finally {
    await browser.close();
  }
}
main().catch((e) => {
  console.error(String(e.stack || e).slice(0, 550));
  process.exitCode = 1;
});
