import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { measure, reuseMeasurements } from "./measure.js";
import { open } from "./projects.js";
import { compiler } from "./wasm.js";
import { lengthsIn, nudged } from "./lengths.js";

const examples = fileURLToPath(new URL("../../examples/", import.meta.url));
const make = compiler(
  new WebAssembly.Module(
    await readFile(
      new URL("../../zig-out/bin/slopifc-compiler.wasm", import.meta.url),
    ),
  ),
);

const unitFrame = [
  [1, 0, 0],
  [0, 1, 0],
  [0, 0, 1],
];

function boxPoints(ox, oy, oz, sx = 1, sy = 2, sz = 3, copies = 4) {
  const pts = new Float64Array(copies * 24);
  let p = 0;
  for (let n = 0; n < copies; n++) {
    const z0 = oz + n * 0.1;
    for (let c = 0; c < 8; c++) {
      pts[p++] = ox + (c & 1 ? sx : 0);
      pts[p++] = oy + (c & 2 ? sy : 0);
      pts[p++] = z0 + (c & 4 ? sz : 0);
    }
  }
  return pts;
}

function shiftPoints(pts, dx, dy, dz) {
  const out = new Float64Array(pts.length);
  for (let i = 0; i < pts.length; i += 3) {
    out[i] = pts[i] + dx;
    out[i + 1] = pts[i + 1] + dy;
    out[i + 2] = pts[i + 2] + dz;
  }
  return out;
}

test("reuseMeasurements reconstructs every exact delta encoding and preserves identity", async () => {
  const unchanged = {
    points: boxPoints(0, 0, 0),
    frame: unitFrame,
    room: false,
  };
  const movedA = {
    points: boxPoints(1, 2, 3),
    frame: unitFrame,
    room: false,
  };
  const movedOpening = {
    points: boxPoints(4, 0, 0),
    frame: unitFrame,
    room: false,
    opening: {
      sill: [
        [4, 0, 1],
        [5, 0, 1],
      ],
      start_jamb: [
        [4, 0, 1],
        [4, 0, 3],
      ],
    },
  };
  const movedCustomOpening = {
    points: boxPoints(6, 0, 0),
    frame: unitFrame,
    room: false,
    opening: {
      sill: [
        [6, 0, 1],
        [7, 0, 1],
      ],
    },
  };
  const metaOnly = {
    points: boxPoints(8, 0, 0),
    frame: unitFrame,
    room: false,
    opening: {
      sill: [
        [8, 0, 1],
        [9, 0, 1],
      ],
    },
  };
  const nearTx = {
    points: boxPoints(10, 0, 0),
    frame: unitFrame,
    room: false,
  };
  const tplA = {
    points: boxPoints(20, 0, 0, 1, 1, 1, 2),
    frame: unitFrame,
    room: false,
  };
  const tplB = {
    points: boxPoints(30, 0, 0, 1, 1, 1, 2),
    frame: unitFrame,
    room: false,
  };
  const tplOutlier = {
    points: boxPoints(40, 0, 0, 1, 1, 1, 2),
    frame: unitFrame,
    room: false,
  };
  // Precision cancellation case where bp[i] + (ap[i] - bp[i]) !== ap[i] or huge magnitude.
  const sparseExact = {
    points: new Float64Array([1e16, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9]),
    frame: unitFrame,
    room: false,
  };
  const resized = {
    points: new Float64Array([0, 0, 0, 1, 1, 1]),
    frame: unitFrame,
  };
  const gone = {
    points: boxPoints(50, 0, 0),
    frame: unitFrame,
    room: true,
  };
  const grid = {
    points: new Float64Array([0, -1, 0, 0, 10, 0]),
    frame: unitFrame,
    grid: "grid A",
  };

  const base = new Map([
    ["unchanged", unchanged],
    ["movedA", movedA],
    ["movedOpening", movedOpening],
    ["movedCustomOpening", movedCustomOpening],
    ["metaOnly", metaOnly],
    ["nearTx", nearTx],
    ["tplA", tplA],
    ["tplB", tplB],
    ["tplOutlier", tplOutlier],
    ["sparseExact", sparseExact],
    ["resized", resized],
    ["gone", gone],
    ["grid", grid],
  ]);

  const nearPts = shiftPoints(nearTx.points, 0.25, -0.5, 0);
  nearPts[6] += 1e-12; // 1 tiny outlier corner
  const stretch = (pts) => {
    const out = new Float64Array(pts);
    for (let i = 0; i < out.length; i += 6) out[i] += 0.125;
    return out;
  };
  const tplOutlierPts = stretch(tplOutlier.points);
  tplOutlierPts[3] += 1e-12; // differs by 1e-12 from template

  const after = new Map([
    ["unchanged", structuredClone(unchanged)],
    [
      "movedA",
      {
        points: shiftPoints(movedA.points, 0.5, -0.25, 0.125),
        frame: structuredClone(unitFrame),
        room: false,
      },
    ],
    [
      "movedOpening",
      {
        points: shiftPoints(movedOpening.points, 0.5, -0.25, 0.125),
        frame: structuredClone(unitFrame),
        room: false,
        opening: {
          sill: [
            [4.5, -0.25, 1.125],
            [5.5, -0.25, 1.125],
          ],
          start_jamb: [
            [4.5, -0.25, 1.125],
            [4.5, -0.25, 3.125],
          ],
        },
      },
    ],
    [
      "movedCustomOpening",
      {
        points: shiftPoints(movedCustomOpening.points, 0.5, -0.25, 0.125),
        frame: structuredClone(unitFrame),
        room: false,
        opening: {
          sill: [
            [6.5, -0.25, 1.125],
            [7.50001, -0.25, 1.125],
          ],
        },
      },
    ],
    [
      "metaOnly",
      {
        points: new Float64Array(metaOnly.points),
        frame: [
          [0, 1, 0],
          [-1, 0, 0],
          [0, 0, 1],
        ],
        room: false,
        opening: {
          sill: [
            [8, 0, 1.0001],
            [9, 0, 1.0001],
          ],
        },
      },
    ],
    [
      "nearTx",
      {
        points: nearPts,
        frame: structuredClone(unitFrame),
        room: false,
      },
    ],
    [
      "tplA",
      {
        points: stretch(tplA.points),
        frame: structuredClone(unitFrame),
        room: false,
      },
    ],
    [
      "tplB",
      {
        points: stretch(tplB.points),
        frame: structuredClone(unitFrame),
        room: false,
      },
    ],
    [
      "tplOutlier",
      {
        points: tplOutlierPts,
        frame: structuredClone(unitFrame),
        room: false,
      },
    ],
    [
      "sparseExact",
      {
        points: new Float64Array([1e16 + 2, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9]),
        frame: structuredClone(unitFrame),
        room: false,
      },
    ],
    [
      "resized",
      {
        points: new Float64Array([0, 0, 0, 1, 1, 1, 2, 2, 2]),
        frame: structuredClone(unitFrame),
      },
    ],
    [
      "grid",
      {
        points: new Float64Array([0.5, -1, 0, 0.5, 10, 0]),
        frame: structuredClone(unitFrame),
        grid: "grid A",
      },
    ],
    [
      "added",
      {
        points: new Float64Array([9, 8, 7, 6, 5, 4]),
        frame: structuredClone(unitFrame),
        room: false,
        referenceOnly: true,
      },
    ],
  ]);

  const reuse = reuseMeasurements(base);
  await reuse("edit", () => after);

  // Simulate drivers.js lazily attaching cached local boxes onto base products.
  movedA.own = unitFrame;
  movedA.box = { min: [0, 0, 0], max: [1, 1, 1] };
  metaOnly.box = { min: [8, 0, 0], max: [9, 2, 3] };

  const got = await reuse("edit", () => assert.fail("should hit cache"));
  assert.deepEqual(got, after);
  assert.equal(got.get("unchanged"), unchanged);
  assert.equal(got.get("metaOnly").points, metaOnly.points);
  assert.equal(got.get("movedA").frame, unitFrame);
  assert.equal(got.get("movedA").box, undefined);
  assert.equal(got.get("movedA").own, undefined);
  assert.equal(got.get("metaOnly").box, undefined);
  assert.ok(!("room" in got.get("grid")));
  assert.ok(!("room" in got.get("resized")));
  assert.ok(!got.has("gone"));
  assert.ok(base.has("gone") && !base.has("added"));

  // Mutating a returned Map does not corrupt subsequent cache hits.
  got.delete("movedA");
  const gotAgain = await reuse("edit", () => assert.fail("should hit cache"));
  assert.deepEqual(gotAgain, after);
});

test("reuseMeasurements preserves -0, NaN, empty diffs, and >65535 scalar indices", async () => {
  const bigBasePts = new Float64Array(66000);
  bigBasePts[65997] = 10;
  const bigAfterPts = new Float64Array(bigBasePts);
  bigAfterPts[65997] = 11.5;

  const base = new Map([
    [
      "zeros",
      {
        points: new Float64Array([-0, 0, 1, -0, 2, 3]),
        frame: unitFrame,
        room: false,
      },
    ],
    [
      "nan",
      {
        points: new Float64Array([NaN, 1, 2, 3, 4, 5]),
        frame: unitFrame,
        room: false,
      },
    ],
    [
      "big",
      {
        points: bigBasePts,
        frame: unitFrame,
        room: false,
      },
    ],
  ]);

  const after = new Map([
    [
      "zeros",
      {
        // Keep -0 at index 0 and 3 while translating y by +1.
        points: new Float64Array([-0, 1, 1, -0, 3, 3]),
        frame: unitFrame,
        room: false,
      },
    ],
    [
      "nan",
      {
        points: new Float64Array([NaN, 1, 2, 3, 4, 6]),
        frame: unitFrame,
        room: false,
      },
    ],
    [
      "big",
      {
        points: bigAfterPts,
        frame: unitFrame,
        room: false,
      },
    ],
  ]);

  const reuse = reuseMeasurements(base);
  await reuse("edge", () => after);
  const got = await reuse("edge", () => assert.fail("should hit cache"));
  assert.deepEqual(got, after);
  assert.ok(Object.is(got.get("zeros").points[0], -0));
  assert.ok(Object.is(got.get("zeros").points[3], -0));
  assert.equal(got.get("big").points[65997], 11.5);

  // Flipping -0 to +0 must be detected as a change, not ignored.
  const flipZero = new Map([
    [
      "zeros",
      {
        points: new Float64Array([0, 0, 1, -0, 2, 3]),
        frame: unitFrame,
        room: false,
      },
    ],
    ["nan", base.get("nan")],
    ["big", base.get("big")],
  ]);
  await reuse("flip", () => flipZero);
  const gotFlip = await reuse("flip", () => assert.fail("should hit cache"));
  assert.ok(Object.is(gotFlip.get("zeros").points[0], 0));
  assert.ok(Object.is(gotFlip.get("zeros").points[3], -0));

  // Identical model returns base directly.
  await reuse("same", () => new Map(base));
  assert.equal(
    await reuse("same", () => assert.fail("should hit cache")),
    base,
  );
  await reuse("identity", () => base);
  assert.equal(
    await reuse("identity", () => assert.fail("should hit cache")),
    base,
  );
});

test("reuseMeasurements packs many moved-but-shape-identical products compactly within budget", async () => {
  // 400 products x 64 points (192 floats = 1536 B each) => ~600 KiB raw per probe.
  // 20 probes would be >12 MiB raw (and >28 MiB under the old 2048 B/product tax),
  // yet as exact translations they fit easily inside a 512 KiB budget.
  const base = new Map();
  for (let i = 0; i < 400; i++) {
    base.set(`p${i}`, {
      points: boxPoints(i * 2, 0, 0, 1, 1, 1, 8),
      frame: unitFrame,
      room: false,
    });
  }
  const reuse = reuseMeasurements(base, 512 * 1024);
  const probes = [];
  for (let k = 0; k < 20; k++) {
    const dx = (k + 1) * 0.001;
    const after = new Map();
    for (let i = 0; i < 400; i++) {
      const bp = base.get(`p${i}`);
      after.set(`p${i}`, {
        points: shiftPoints(bp.points, dx, 0, 0),
        frame: unitFrame,
        room: false,
      });
    }
    probes.push([`k${k}`, after]);
    await reuse(`k${k}`, () => after);
  }
  for (const [key, expected] of probes) {
    const got = await reuse(key, () => assert.fail(`missed ${key}`));
    assert.deepEqual(got, expected);
  }
});

test("reuseMeasurements stays strictly bounded, resists sequential scan thrashing, and never caches errors", async () => {
  const base = new Map();
  for (let i = 0; i < 30; i++) {
    base.set(`p${i}`, {
      points: boxPoints(i, 0, 0, 1, 1, 1, 4),
      frame: unitFrame,
      room: false,
    });
  }

  // Zero / NaN budget never caches.
  for (const badBudget of [0, -100, NaN]) {
    const noCache = reuseMeasurements(base, badBudget);
    let calls = 0;
    await noCache("x", () => (++calls, base));
    await noCache("x", () => (++calls, base));
    assert.equal(calls, 2);
  }

  // Never cache async rejections, synchronous throws, or nullish builds; dedupe in-flight.
  const reuse = reuseMeasurements(base, 64 * 1024);
  await assert.rejects(
    reuse("err-async", () => Promise.reject(Error("worker stopped"))),
    /worker stopped/,
  );
  await assert.rejects(
    reuse("err-sync", () => {
      throw Error("sync crash");
    }),
    /sync crash/,
  );
  assert.equal(await reuse("err-async", () => base), base);
  assert.equal(await reuse("err-sync", () => base), base);
  let nullCalls = 0;
  assert.equal(await reuse("empty-res", () => (++nullCalls, null)), null);
  assert.equal(await reuse("empty-res", () => (++nullCalls, base)), base);
  assert.equal(nullCalls, 2);

  let rejectInFlight;
  let attempts = 0;
  const inflightA = reuse(
    "shared-fail",
    () =>
      new Promise((_, bad) => {
        attempts++;
        rejectInFlight = bad;
      }),
  );
  const inflightB = reuse("shared-fail", () => assert.fail("duplicate build"));
  rejectInFlight(Error("transient"));
  await assert.rejects(inflightA, /transient/);
  await assert.rejects(inflightB, /transient/);
  assert.equal(attempts, 1);
  assert.equal(await reuse("shared-fail", () => base), base);

  // Oversized single entry must not evict existing cached entries.
  const dense = (seed, count) => {
    const after = new Map(base);
    for (let i = 0; i < count; i++) {
      const pts = new Float64Array(96);
      for (let j = 0; j < pts.length; j++) pts[j] = seed * 100 + i + j * 0.137;
      after.set(`p${i}`, { points: pts, frame: unitFrame, room: false });
    }
    return after;
  };
  const tight = reuseMeasurements(base, 12 * 1024);
  const smallA = new Map(base);
  smallA.set("p0", {
    points: shiftPoints(base.get("p0").points, 0.1, 0, 0),
    frame: unitFrame,
    room: false,
  });
  await tight("smallA", () => smallA);
  // Dense 30-product probe is >25 KiB (>12 KiB budget) -> rejected without evicting smallA.
  const huge = dense(1, 30);
  assert.equal(await tight("huge", () => huge), huge);
  assert.deepEqual(
    await tight("smallA", () => assert.fail("smallA should survive huge miss")),
    smallA,
  );

  // Scan-resistant eviction: sequential scan larger than budget keeps high hit rate.
  const scanBudget = reuseMeasurements(base, 20 * 1024);
  const keys = [];
  for (let i = 0; i < 12; i++) {
    const after = dense(i + 10, 4); // ~3.8 KiB each -> ~4 fit in 20 KiB
    keys.push([`d${i}`, after]);
    await scanBudget(`d${i}`, () => after);
  }
  let hits = 0;
  for (const [k, after] of keys) {
    let missed = false;
    const got = await scanBudget(k, () => ((missed = true), after));
    if (!missed) {
      hits++;
      assert.deepEqual(got, after);
    }
  }
  assert.ok(hits >= 4, `expected scan-resistant hits >= 4, got ${hits}`);
});

test("reuseMeasurements matches freshly compiled models bit-for-bit on fill and clinic probes", async () => {
  for (const [modelPath, maxProbes] of [
    ["fill.slopifc", 12],
    ["models/clinic.slopifc", 12],
  ]) {
    const { entry, files } = await open(examples, modelPath);
    const bytes = make.preview({ entry, sources: files });
    const base = measure(bytes);
    const lengths = lengthsIn(entry, files[entry]).slice(0, maxProbes);
    const reuse = reuseMeasurements(base, 512 * 1024);
    const expected = [];
    for (const length of lengths) {
      const tried = nudged(files[length.file], length, false);
      if (!tried) continue;
      let after;
      try {
        after = make.measure({
          entry,
          sources: { ...files, [length.file]: tried.text },
        });
      } catch {
        continue;
      }
      const key = `${length.file}:${length.index}/${tried.by}`;
      await reuse(key, () => after);
      expected.push([key, after]);
    }
    assert.ok(expected.length >= 8, modelPath);
    for (const [key, after] of expected) {
      const got = await reuse(key, () =>
        assert.fail(`missed ${modelPath} ${key}`),
      );
      assert.deepEqual(got, after, `${modelPath} ${key}`);
      for (const [id, prod] of base) {
        if (got.has(id) && got.get(id) === prod) {
          assert.deepEqual(after.get(id), prod);
        }
      }
    }
  }
});
