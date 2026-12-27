import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { fork } from "node:child_process";
import { once } from "node:events";
let server, origin, catalog;
before(async () => {
  server = fork(new URL("./server.mjs", import.meta.url), {
    env: { ...process.env, SLOPIFC_PORT: "0" },
    windowsHide: true,
  });
  [origin] = await once(server, "message", {
    signal: AbortSignal.timeout(10000),
  });
  catalog = await (await fetch(origin + "/samples")).json();
});
after(async () => {
  if (server.connected) {
    const end = once(server, "exit");
    server.disconnect();
    await end;
  }
});
function request(method, sample, changes = {}) {
  return fetch(origin + "/" + method, {
    method: "POST",
    headers: { "Content-Type": "application/json", Origin: origin },
    body: JSON.stringify({
      sample,
      sources: catalog[sample].sources,
      file: catalog[sample].focus,
      ...changes,
    }),
  });
}
async function scene(sample, changes) {
  const res = await request("preview", sample, changes);
  if (!res.ok) assert.fail(await res.text());
  const bytes = Buffer.from(await res.arrayBuffer());
  return JSON.parse(bytes.subarray(4, 4 + bytes.readUInt32LE(0)));
}
test("all native examples and source destinations", async () => {
  for (const [name, count] of Object.entries({
    alder: 143,
    "survey-frame": 11,
    slanted: 3,
    bend: 1,
  })) {
    const { products } = await scene(name);
    assert.equal(products.length, count);
    assert(products.some((p) => p.source));
    for (const p of products)
      if (p.source) assert(Object.hasOwn(catalog[name].sources, p.source.path));
  }
});
test("Alder unsaved library geometry and explicit IFC export", async () => {
  const { focus, sources } = catalog.alder;
  const change = (value) => ({
    sources: {
      ...sources,
      [focus]: sources[focus].replace(
        "storey_height = 2.7m",
        "storey_height = " + value,
      ),
    },
  });
  const edit = change("3.1m");
  const loft = (header) =>
    header.coordinates.levels.find((l) => l.name === "Loft").elevation;
  assert.equal(loft(await scene("alder", edit)), 6.2);
  const bad = await request("preview", "alder", change("3.1deg"));
  assert.equal(bad.status, 422);
  assert.match(await bad.text(), /length/);
  assert.equal(loft(await scene("alder")), 5.4);
  const ifc = await (await request("export", "alder", edit)).text();
  assert.equal(ifc.match(/=IFCGRIDAXIS\(/g)?.length, 9);
  assert.match(ifc, /=IFCBUILDINGSTOREY\(.*'Loft'.*6\.2\);/);
});
test("language server hover and completion", async () => {
  const params = { position: { line: 2, character: 11 } };
  const hover = await (await request("hover", "alder", params)).json();
  assert.match(hover.contents.value, /level\(name, elevation\)/);
  const options = await (await request("completion", "alder", params)).json();
  assert(options.some((o) => o.label === "level"));
});
