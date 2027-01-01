// Run separately with Playwright and Chromium installed (see README.md).
import assert from "node:assert/strict";
import { fork } from "node:child_process";
import { once } from "node:events";
import { readFile } from "node:fs/promises";
import { after, before, test } from "node:test";
import { PDFDocument } from "pdf-lib";
import { chromium } from "playwright";

let server, origin, browser;
before(async () => {
  server = fork(new URL("./server.mjs", import.meta.url), [], {
    env: { ...process.env, SLOPIFC_PORT: "0" },
    windowsHide: true,
  });
  [origin] = await once(server, "message", {
    signal: AbortSignal.timeout(10000),
  });
  browser = await chromium.launch();
});
after(async () => {
  await browser?.close();
  if (server?.connected) server.disconnect();
});
async function open(t, model, width, height) {
  const page = await browser.newPage({ viewport: { width, height } });
  t.after(() => page.close());
  await page.goto(origin + "/#examples/" + model + ".slopifc");
  await page.waitForSelector("#p-0");
  await page.evaluate(() => document.fonts.ready);
  return page;
}

test("worked examples follow the brief, cut the current geometry and export at paper size", async (t) => {
  const page = await open(t, "reedbank/centre", 1250, 740);
  const ready = (label) =>
    page.waitForFunction(
      (summary) =>
        !document.querySelector("#study-open").disabled &&
        document.querySelector("#study-count").textContent === summary,
      label,
    );
  const option = (name) =>
    page.locator("#study-choices").getByText(name, { exact: true }).click();
  assert.equal(await page.locator("#worked a").count(), 3);
  await ready("160 cabinets");
  await option("Opening day");
  await ready("80 cabinets");
  await option("Expansion");
  await ready("192 cabinets");
  await option("Roof off");
  await ready("192 cabinets");
  await page.click("#study-open");
  assert.equal(await page.locator("#drawing-list button").count(), 3);
  assert.doesNotMatch(await page.innerText("#drawing-list"), /Roof framing/);
  assert.match(await page.textContent("#drawing-plot"), /192 cabinets/);
  await page.keyboard.press("Escape");
  await option("Roof on");
  await page.click("#study-open:enabled");
  assert.equal(await page.locator("#drawing-list button").count(), 4);
  await page.selectOption("#drawing-paper", "A3");
  await page.selectOption("#drawing-orientation", "Portrait");
  await page.click("#drawing-list button:nth-child(4)");
  assert.match(await page.textContent("#drawing-plot"), /Chilled water/);
  const [download] = await Promise.all([
    page.waitForEvent("download"),
    page.click("#drawing-pdf"),
  ]);
  const doc = await PDFDocument.load(await readFile(await download.path()));
  assert.equal(doc.getPageCount(), 4);
  for (const sheet of doc.getPages()) {
    assert.equal(Math.round((sheet.getWidth() * 25.4) / 72), 297);
    assert.equal(Math.round((sheet.getHeight() * 25.4) / 72), 420);
  }
  await page.click("#drawing-close");
  await page.click('#worked a[href*="alder/"]');
  await ready("14 rooms");
  await option("No garage");
  await ready("13 rooms");
  await page.click('#worked a[href*="outpatient/"]');
  await ready("600 mm gap");
  await option("750 mm");
  await ready("750 mm gap");
  await page.setViewportSize({ width: 390, height: 820 });
  await page.click("#study-open");
  assert.equal(await page.locator("#drawing-list button").count(), 2);
  assert.match(await page.textContent("#drawing-plot"), /750 mm gap/);
  assert.equal(await page.inputValue("#drawing-paper"), "A4");
  assert.equal(await page.isVisible("#issued"), false);
  await page.keyboard.press("Escape");
  await page.keyboard.press("Control+z");
  await ready("600 mm gap");
  await page.click("#coding");
  await page.locator(".cm-content").press("Control+a");
  await page.keyboard.insertText("bad =");
  await page.waitForSelector("#study-open:disabled");
  await page.waitForFunction(
    () => document.querySelector("#study-count").textContent === "Check model",
  );
  assert.equal(await page.isVisible("#drawings"), false);
});

test("a dirty model leaves both toolbars inside their panes", async (t) => {
  const page = await open(t, "alder/house", 1120, 700);
  await page.press("#p-0", "ArrowUp");
  await page.waitForSelector("#save");
  await page.click("#reports summary");
  const box = (selector) => page.locator(selector).boundingBox();
  async function inside(parent, ...children) {
    const p = await box(parent);
    for (const selector of children) {
      const b = await box(selector);
      assert(b && b.width && b.height, selector + " visible");
      assert(b.x >= p.x && b.x + b.width <= p.x + p.width, selector);
      assert(b.y >= p.y && b.y + b.height <= p.y + p.height, selector);
    }
  }
  for (const [width, height, split] of [
    [1120, 700, "75%"],
    [1280, 720, "320px"],
  ]) {
    await page.setViewportSize({ width, height });
    await page.evaluate((split) => {
      document.body.style.setProperty("--split", split);
      document.querySelector("#file").textContent = "long_file_name".repeat(10);
      document.querySelector("#about").textContent = "Long description ".repeat(
        20,
      );
    }, split);
    await inside(
      "#left",
      "#toggle",
      "#project",
      "#file",
      "#save",
      "#views",
      "#coding",
    );
    await inside("#view", "#exports", "#reports div");
    const about = await box("#about");
    if (width === 1280) assert(about);
    if (about) assert(about.x + about.width <= (await box("#exports")).x);
  }
  await page.setViewportSize({ width: 800, height: 600 });
  await page.click("#constraints");
  await inside("#fields", ".card:first-child");
  await inside(".card:first-child", "#p-0");
  await page.click("#coding");
  assert((await box("#editor")).height >= 3 * 23);
});

test("Enter in search returns to Numbers or Code, even at the same address", async (t) => {
  const page = await open(t, "components/pick", 800, 600);
  async function search(title, focus) {
    await page.keyboard.press("Control+k");
    await page.fill("#search:focus", title);
    await page.keyboard.press("Enter");
    await page.waitForSelector(focus + ":focus");
    assert.equal(await page.textContent("#project"), title);
    assert.equal(await page.getAttribute("#work", "inert"), null);
  }
  await search("Garden office", "#p-0");
  await search("Garden office", "#p-0");
  await page.setViewportSize({ width: 1120, height: 700 });
  await page.waitForSelector("#nav:not(.drawer)");
  await search("Pick two edges", "#p-0");
  await page.click("#coding");
  await search("Garden office", ".cm-content");
  await search("Garden office", ".cm-content");
});

test("Escape leaves the active control, pick or panel one at a time", async (t) => {
  const page = await open(t, "components/pick", 800, 600);
  const escape = async (focus) => {
    await page.keyboard.press("Escape");
    assert(await page.isVisible(focus + ":focus"), focus);
  };
  await page.click("#constraints");
  await page.click("#pick-follower");
  await page.click("#options");
  await page.focus(".impact select");
  await escape("#options");
  assert.equal(await page.getAttribute("#options", "aria-pressed"), "false");
  await page.click("#reports summary");
  await escape("#reports summary");
  await page.click("#coding");
  await escape(".cm-content");
  await page.click("#numbers");
  await page.fill("#p-0", "123");
  await escape("#p-0");
  assert.equal(await page.inputValue("#p-0"), "1.5");
  assert.equal(
    await page.getAttribute("#pick-follower", "aria-pressed"),
    "true",
  );
  await page.focus("#rule-distance");
  await escape("#pick-follower");
  assert.equal(
    await page.getAttribute("#pick-follower", "aria-pressed"),
    "false",
  );
  await escape("#constraints");
  assert(await page.isHidden("#rules"));
});
