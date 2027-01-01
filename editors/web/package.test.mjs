import assert from "node:assert/strict";
import { execFileSync, fork } from "node:child_process";
import { createHash } from "node:crypto";
import { once } from "node:events";
import {
  mkdir,
  mkdtemp,
  readFile,
  readdir,
  realpath,
  rm,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { compiler, wasm } from "./wasm.js";
import { issuedFiles } from "./issued.mjs";

test("published examples are optional and never pick up an unverified local issue", async (t) => {
  const root = await mkdtemp(join(tmpdir(), "slopifc reference-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.equal(issuedFiles(root).size, 0);
  const folder = join(root, "output/pdf/Reed-Bank-P03");
  await mkdir(folder, { recursive: true });
  for (const name of [
    "RB-DC01-P03.pdf",
    "RB-DC01-A-P03.pdf",
    "RB-DC01-S-P03.pdf",
    "RB-DC01-MEP-P03.pdf",
    "register.csv",
    "another-project.pdf",
  ])
    await writeFile(join(folder, name), "unverified local content");
  assert.equal(issuedFiles(root).size, 0);
});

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
  const launch = await readFile(join(cwd, "Start playground.cmd"), "utf8");
  assert.match(launch, /node\.exe "%~dp0server\.mjs"\r\n/);
  const info = await readFile(join(cwd, "BUILD.txt"), "utf8");
  const [id, checksums] = info.split("\n\nSHA-256\n");
  const digest = (value) => createHash("sha256").update(value).digest("hex");
  assert.equal(id, "Playground build " + digest(checksums).slice(0, 16));
  const names = new Set();
  for (const line of checksums.trimEnd().split("\n")) {
    const [hash, path] = line.split("  ");
    assert.equal(digest(await readFile(join(cwd, path))), hash, path);
    names.add(path);
  }
  for (const file of [
    "wasm/slopifc-compiler.wasm",
    "app.js",
    "Start playground.cmd",
  ])
    assert(names.has(file), file);

  const project = { from: "examples", entry: "alder/house.slopifc" };
  for (const [args, expected] of [
    [[], null],
    [["."], null],
    [["lib/std"], null],
    [["examples/alder"], null],
    [[".."], await realpath(temp)],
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
      const { folder, examples, library, projects, reedBankIssue } = await post(
        "/list",
        {},
      );
      assert.equal(folder, expected);
      const ref = "output/pdf/Reed-Bank-P03/RB-DC01-P03.pdf";
      assert.equal(reedBankIssue, names.has(ref));
      if (!args.length) {
        const response = await fetch(origin + "/" + ref);
        assert.equal(response.status, reedBankIssue ? 200 : 404);
        if (reedBankIssue) {
          assert.equal(response.headers.get("Content-Type"), "application/pdf");
          assert.equal(
            digest(new Uint8Array(await response.arrayBuffer())),
            digest(await readFile(join(cwd, ref))),
          );
        }
        assert.equal(
          (await fetch(origin + "/output/pdf/other.pdf")).status,
          404,
        );
      }
      if (!folder) {
        await post("/save", { folder, project }, 409);
        continue;
      }
      if (args[0] === "..") {
        assert.deepEqual(projects, []);
        await post(
          "/open",
          {
            project: {
              from: "folder",
              entry: "playground/lib/std/roofs.slopifc",
            },
          },
          403,
        );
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
