import assert from "node:assert/strict";
import { execFileSync, fork } from "node:child_process";
import { once } from "node:events";
import {
  mkdir,
  mkdtemp,
  readFile,
  readdir,
  realpath,
  rm,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { compiler, wasm } from "./wasm.js";

test("a portable playground opens offline and saves a copy outside the examples", async (t) => {
  const temp = await mkdtemp(join(tmpdir(), "slopifc portable-"));
  t.after(() => rm(temp, { recursive: true, force: true }));
  const cwd = join(temp, "playground");
  const models = join(temp, "My Models");
  await mkdir(models);
  const pack = () =>
    execFileSync(
      process.execPath,
      [join(import.meta.dirname, "package.mjs"), cwd],
      {
        cwd: temp,
        windowsHide: true,
        stdio: "pipe",
      },
    );
  pack();
  assert.throws(pack, /Choose a new folder/);
  const paths = await readdir(cwd, { recursive: true });
  assert(
    !paths.some((path) => /node_modules|zig-sdk|\.(exe|dll|a)$/.test(path)),
  );
  const notices = await readFile(join(cwd, "ThirdPartyNotices.txt"), "utf8");
  for (const name of [
    "slopifc native SDK",
    "@codemirror/view",
    "fflate",
    "@react-three/fiber",
  ])
    assert(notices.includes(name), name);
  assert.equal(paths.filter((path) => path.endsWith("-OFL.txt")).length, 2);

  const project = { from: "examples", entry: "alder/house.slopifc" };
  for (const [args, expected] of [
    [[], null],
    [["examples/alder"], null],
    [["../My Models"], await realpath(models)],
  ]) {
    const server = fork("server.mjs", args, {
      cwd,
      env: { SLOPIFC_PORT: "0" },
      windowsHide: true,
    });
    try {
      const [origin] = await once(server, "message", {
        signal: AbortSignal.timeout(10000),
      });
      assert.match(origin, /^http:\/\/127\.0\.0\.1:\d+$/);
      const post = async (path, body, status = 200) => {
        const response = await fetch(origin + path, {
          method: "POST",
          headers: { Origin: origin, "Content-Type": "application/json" },
          body: JSON.stringify(body),
        });
        assert.equal(response.status, status, path);
        return response.json();
      };
      const { folder, examples, library } = await post("/list", {});
      assert.equal(folder, expected);
      if (!folder) {
        await post("/save", { folder, project }, 409);
        continue;
      }
      assert(library["std:roofs"]);
      assert(examples.some(({ entry }) => entry === project.entry));
      for (const path of [
        "/",
        "/app.js",
        "/worker.js",
        "/app.css",
        "/style.css",
        "/host-grotesk-latin-wght-normal.woff2",
        "/fragment-mono-latin-400-normal.woff2",
      ]) {
        const response = await fetch(origin + path);
        assert(response.ok && (await response.arrayBuffer()).byteLength, path);
      }
      const { entry, files } = await post("/open", { project });
      const load = (path) => WebAssembly.compileStreaming(fetch(origin + path));
      assert(wasm(await load("/language.wasm")).format(files[entry]));
      const make = compiler(await load("/compiler.wasm"));
      assert(make.preview({ entry, sources: files }).byteLength > 0);
      const original = files[entry];
      files[entry] += "\n# Saved copy\n";
      const copy = await post("/save", {
        folder,
        project,
        files,
        name: "Copy",
      });
      assert.equal(copy.entry, "Copy/house.slopifc");
      assert.equal(
        await readFile(join(models, copy.entry), "utf8"),
        files[entry],
      );
      assert.equal((await post("/open", { project })).files[entry], original);
    } finally {
      if (server.connected) {
        const exit = once(server, "exit");
        server.disconnect();
        await exit;
      }
    }
  }
});
