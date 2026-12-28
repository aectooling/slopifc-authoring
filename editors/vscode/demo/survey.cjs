// Offline copy of the production viewer and native frame, with source links disabled.
const fs = require("node:fs"),
  path = require("node:path"),
  assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const { pathToFileURL } = require("node:url");
const launch = require("./browser.cjs");
const root = path.resolve(__dirname, "../../..");
const out = path.join(root, "out/survey-060");
const dist = path.resolve(__dirname, "../dist");
const read = (name) => fs.readFileSync(path.join(dist, name), "utf8");
const cli =
  process.env.SLOPIFC_WORKER || path.join(dist, "slopifc-authoring.exe");
const entry = path.join(root, "examples/components/survey-frame.slopifc");
const bytes = execFileSync(cli, ["preview", entry], {
  input: "[]",
  windowsHide: true,
});
const size = bytes.readUInt32LE(0);
const header = JSON.parse(bytes.subarray(4, 4 + size));
for (const p of header.products) p.source = null;
const prefix = Buffer.from(JSON.stringify(header));
assert(prefix.length <= size);
bytes.fill(32, 4, size + 4);
prefix.copy(bytes, 4);
fs.mkdirSync(out, { recursive: true });
const url = path.join(out, "survey-frame.html");
const html =
  '<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>slopifc · Survey frame</title><style>' +
  read("viewer.css") +
  ':root{--vscode-foreground:#e7f2f4;--vscode-editorWidget-background:#102530;--vscode-descriptionForeground:#a6bac2;--vscode-button-foreground:#08221e;--vscode-button-background:#8de8d5;--vscode-button-secondaryBackground:#28414d;--vscode-button-secondaryForeground:#e7f2f4;--vscode-font-size:15px;--vscode-font-family:"Segoe UI",sans-serif}body{background:#102530}section{background:linear-gradient(#e9f1f3,#f7f8f4 58%,#e4ebe7)}header{padding-top:15px}footer{padding-block:14px}</style><body><main id="root"></main><script>window.acquireVsCodeApi=()=>({postMessage(m){if(m.type==="ready")window.postMessage({type:"scene",revision:1,data:Uint8Array.from(atob("' +
  bytes.toString("base64") +
  '"),c=>c.charCodeAt(0)).buffer},"*");if(m.type==="rendered")window.drawn=true;}})</script><script>' +
  read("viewer.js").replaceAll("</script", "<\\/script") +
  "</script><template>" +
  read("ThirdPartyNotices.txt").replaceAll("<", "&lt;") +
  "</template></body></html>";
fs.writeFileSync(url, html);
async function run() {
  const browser = await launch();
  try {
    const page = await browser.newPage({
      offline: true,
      viewport: { width: 840, height: 640 },
    });
    const errors = [];
    page.on("pageerror", (e) => errors.push(String(e).slice(0, 160)));
    page.setDefaultTimeout(5500);
    await page.goto(pathToFileURL(url).href);
    await page.waitForFunction(() => window.drawn);
    const button = (name) => page.getByRole("button", { name, exact: true });
    const guide = () =>
      page.evaluate(() => document.querySelector(".guides").toDataURL().length);
    const settled = () =>
      page.evaluate(
        () =>
          new Promise((r) =>
            requestAnimationFrame(() => requestAnimationFrame(() => r())),
          ),
      );
    const grid = await guide();
    await button("Grids").click();
    await settled();
    assert((await guide()) < grid);
    await button("Grids").click();
    await button("Levels").click();
    await settled();
    assert((await guide()) > grid);
    await button("Survey").click();
    await settled();
    await page.getByText(/Example site grid/).waitFor();
    await page.screenshot({ path: path.join(out, "survey-frame.png") });
    for (let i = 0; i < 16 && (await page.locator("aside").count()) === 0; i++)
      await page.mouse.click(420, 160 + i * 21);
    await page.locator(".spot").waitFor();
    assert.match(await page.locator(".spot").innerText(), /E 10\d\d\./);
    await button("Survey").click();
    assert.match(await page.locator(".spot").innerText(), /X /);
    await page.setViewportSize({ width: 390, height: 740 });
    await settled();
    await page.screenshot({ path: path.join(out, "narrow.png") });
    assert.deepEqual(errors, []);
    console.log(
      "Offline grid, levels, survey toggle, picking and resize passed.",
    );
  } finally {
    await browser.close();
  }
}
run().catch((e) => {
  console.error(String(e.stack).slice(0, 280));
  process.exitCode = 1;
});
