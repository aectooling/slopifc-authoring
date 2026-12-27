const launch = require("./browser.cjs");
const path = require("node:path"),
  fs = require("node:fs");
const { pathToFileURL } = require("node:url");
const { spawn } = require("node:child_process");
const { once } = require("node:events");
const assert = require("node:assert/strict");
const examples = process.argv.includes("--examples");
const out = path.resolve(
  __dirname,
  "../../../out",
  examples ? "demo-examples" : "demo-050",
);
const film = process.argv.includes("--film");
const short = (e) => String(e?.stack || e).slice(0, 400);
async function main() {
  const browser = await launch();
  try {
    const page = await browser.newPage({
      viewport: { width: 540, height: 960 },
      deviceScaleFactor: film ? 2 : 1,
      offline: true,
    });
    const errors = [];
    page.on("pageerror", (e) => {
      errors.push(short(e));
      console.log(short(e));
    });
    page.on("console", (m) => {
      if (m.type() === "error") console.log(m.text().slice(0, 220));
    });
    await page.goto(
      pathToFileURL(path.join(out, "slopifc-replay.html")).href + "#film",
    );
    await page.waitForFunction(() => window.demo?.status.lastDraw, null, {
      timeout: 12000,
    });
    async function frame(t) {
      return await page.evaluate(async (time) => {
        const before = window.demo.status.revision;
        window.demo.timeline(time);
        const wait = () =>
          new Promise((resolve) => requestAnimationFrame(() => resolve()));
        if (before !== window.demo.status.revision) {
          for (
            let i = 0;
            i < 30 &&
            window.demo.status.current !== "error" &&
            window.demo.status.lastDraw.revision !==
              window.demo.status.revision;
            i++
          )
            await wait();
        }
        await wait();
        await wait();
        const { current, name, selectedSource, lastDraw, revision, mark } =
          window.demo.status;
        return {
          time,
          current,
          name,
          line: selectedSource?.line,
          count: lastDraw.products,
          mark,
          revision,
          draw: lastDraw.revision,
        };
      }, t);
    }
    if (!film) {
      for (const t of examples
        ? [
            0, 3.9, 4.2, 7, 10, 13, 14.1, 18.9, 21, 24.9, 26, 29, 30.3, 32, 35,
            38,
          ]
        : [0, 4.2, 6, 10, 12, 15, 18, 21, 22, 23, 25.1, 28, 30.2, 33, 37]) {
        const data = await frame(t);
        console.log(
          t,
          data.current,
          data.count,
          data.mark,
          data.name,
          data.line,
        );
        await page.screenshot({ path: path.join(out, "shot-" + t + ".png") });
      }
    } else {
      const fps = 24;
      const output = path.join(out, "slopifc-demo.mp4");
      const proc = spawn(
        "ffmpeg",
        [
          "-hide_banner",
          "-loglevel",
          "error",
          "-y",
          "-f",
          "image2pipe",
          "-framerate",
          String(fps),
          "-c:v",
          "mjpeg",
          "-i",
          "pipe:0",
          "-an",
          "-c:v",
          "libx264",
          "-preset",
          "fast",
          "-pix_fmt",
          "yuv420p",
          "-crf",
          "17",
          "-movflags",
          "+faststart",
          output,
        ],
        { stdio: ["pipe", "inherit", "inherit"], windowsHide: true },
      );
      const done = once(proc, "exit");
      try {
        for (let i = 0; i < 39 * fps; i++) {
          const t = i / fps;
          const data = await frame(t);
          if (t % 2 === 0)
            console.log(
              new Date().toISOString(),
              t,
              data.current,
              data.count,
              data.name,
              data.line,
            );
          if (!examples && t === 22) assert.equal(data.name, "Window W01");
          if (!examples && t === 24) assert.equal(data.line, 30);
          if (examples)
            assert.equal(data.count, t < 9 ? 11 : t < 14 ? 3 : t < 19 ? 6 : 11);
          if (data.current !== "error") assert.equal(data.revision, data.draw);
          assert.equal(errors.length, 0);
          const shot = await page.screenshot({ type: "jpeg", quality: 96 });
          if (!proc.stdin.write(shot)) await once(proc.stdin, "drain");
        }
      } finally {
        proc.stdin.end();
      }
      assert.equal((await done)[0], 0);
      console.log("Encoded", output, fs.statSync(output).size);
    }
    assert.equal(errors.length, 0);
  } finally {
    await browser.close();
  }
}
main().catch((e) => {
  console.error(short(e));
  process.exitCode = 1;
});
