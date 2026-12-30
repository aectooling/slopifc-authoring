// Removing a rule, through the compiler and the formatter that the page uses.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import {
  appendRule,
  constraints,
  measuredRule,
  withoutRule,
} from "./constraints.js";
import { compiler, wasm } from "./wasm.js";

const moduleOf = async (name) =>
  new WebAssembly.Module(
    await readFile(new URL("../../zig-out/bin/" + name, import.meta.url)),
  );
const make = compiler(await moduleOf("slopifc-compiler.wasm"));
const { format } = wasm(await moduleOf("slopifc-lsp.wasm"));
const entry = "model.slopifc";
const example = async (name) =>
  (
    await readFile(
      new URL("../../examples/" + name + ".slopifc", import.meta.url),
      "utf8",
    )
  ).replaceAll("\r\n", "\n");

function compiled(source, more) {
  const bytes = Buffer.from(
    make.preview({ entry, sources: { [entry]: source, ...more } }),
  );
  return JSON.parse(bytes.subarray(4, 4 + bytes.readUInt32LE(0)));
}
// What makes a rule the same one after the lines have moved.
const facts = (r) => [
  r.kind,
  r.first,
  r.first_feature,
  r.second,
  r.second_feature,
  r.axis,
  r.side,
  r.target,
  r.distance,
];
// Removes a rule and checks that the model loses that one and no other.
function removed(source, rule, more) {
  const next = withoutRule(source, rule);
  assert.notEqual(next, undefined, "cannot remove line " + rule.line);
  const { constraints: before } = compiled(source, more);
  assert.deepEqual(
    compiled(next, more).constraints.map(facts),
    before.filter((r) => facts(r) + "" !== facts(rule) + "").map(facts),
  );
  return next;
}
// The panel is closed. Its fields only have to exist.
const field = () => ({
  hidden: true,
  value: "",
  options: [],
  classList: { toggle() {}, contains: () => false },
  setAttribute() {},
  replaceChildren() {},
  querySelector: field,
});
const crlf = (text) => text.replaceAll("\n", "\r\n");

const posts = `p = part(kind: :column, body: box(1m, 1m, 2m))
a = ref("a")
b = ref("b")
c = ref("c")
gap = 250mm
assemble(a: p, b: p |> move(2m, 0m), c: p |> move(5m, 0m))
`;
const only = (source, more) => {
  const { constraints } = compiled(source, more);
  assert.equal(constraints.length, 1);
  return constraints[0];
};

test("a lock written by the padlock can be removed after Format and Save", async () => {
  const base = await example("components/pick");
  const rule = measuredRule(
    { name: "front/entry", feature: "end_jamb" },
    { name: "front/view", feature: "start_jamb" },
    1100,
  );
  const wrapped = format(appendRule(base, rule));
  assert.match(
    wrapped,
    /\|> constrain\(\n\s+ref\("front\/entry"\)\.end_jamb,\n/,
  );
  for (const [text, bare] of [
    [wrapped, base],
    [crlf(wrapped), crlf(base)],
  ]) {
    assert.equal(removed(text, only(text)), bare);
    // Without a line break at the end of the file.
    const open = text.trimEnd();
    assert.equal(removed(open, only(open)), bare.trimEnd());
  }
});

test("the garden office unlocks behind the closing bracket", async () => {
  const text = await example("models/garden_office");
  assert.match(text, /\n\) \|> constrain\([^\n]+\)\n$/);
  assert.equal(format(text), text);
  const bare = text.replace(/ \|> constrain\([^\n]+\)\n$/, "\n");
  assert.equal(removed(text, only(text)), bare);
  assert.equal(removed(crlf(text), only(crlf(text))), crlf(bare));
  assert.equal(format(bare), bare);
});

test("every plain rule in the examples can be removed before and after Format", async () => {
  for (const [name, calculated] of [
    ["components/returns", 0],
    ["components/jambs", 1],
    ["components/constraints", 0],
    ["models/bakery", 0],
    ["models/reading_room", 0],
  ]) {
    const source = await example(name);
    for (const text of [source, format(source), crlf(source)]) {
      const { constraints } = compiled(text);
      const kept = constraints.filter((r) => {
        const next = withoutRule(text, r);
        if (next === undefined) return true;
        // Some rules hold others up, such as a chain of locks.
        assert.equal(
          compiled(next).constraints.length,
          constraints.length - 1,
          name + " line " + r.line,
        );
        const lines = text.split("\n");
        lines.splice(r.line - 1, 1);
        assert.equal(next, lines.join("\n"));
      });
      assert.equal(kept.length, calculated, name);
      // fix(if(pin_window, ...)) is a decision, not a plain pin.
      for (const r of kept)
        assert.match(text.split("\n")[r.line - 1], /fix\(if\(/);
    }
  }
});

test("a distance from another file and references from a name are followed", () => {
  const dims = { "dims.slopifc": 'gap = 250mm\nfirst = ref("a")\n' };
  const model = 'import "./dims.slopifc" as dims\n' + posts;
  for (const rule of [
    "constrain(a.max_x, b.min_x, distance: dims.gap)",
    "constrain(a.max_x, b.min_x, distance: -dims.gap)",
    "constrain(dims.first.max_x, b.min_x, distance: gap)",
    'align(ref("a").top, b.top, offset: dims.gap)',
    "align(a.max_x, b.min_x)",
    "coincident(a.centre, b.centre)",
    "equal(a.width, b.height)",
    "perpendicular(a.axis, b.axis)",
    "fix(a)",
    "fix(dims.first)",
    "fix(a.min_x)",
  ])
    for (const text of [
      appendRule(model, rule),
      model.trimEnd() + " |> " + rule + "\n",
      appendRule(model, rule.replace("(", "(\n    ").replace(/\)$/, "\n  )")),
      model.trimEnd() + " |>\n  " + rule + "\n",
    ])
      assert.equal(removed(text, only(text, dims), dims), model, text);
});

test("locks and clearances survive the formatter too", () => {
  const long = "a_post_with_a_name_long_enough_for_a_line_of_its_own";
  const model = posts.replace("assemble(a: p", "assemble(" + long + ": p");
  for (const rule of [
    `lock("${long}", :min_x, "b", :max_x, offset: gap)`,
    `lock("${long}", :max_x, "b", :min_x, offset: -100mm)`,
    `clearance("${long}", "b", axis: :x, min: gap)`,
  ]) {
    const text = format(appendRule(model, rule));
    assert.match(text, /(?:lock|clearance)\(\n/);
    assert.equal(removed(text, only(text)), format(model));
  }
});

test("steps that share a line are told apart, or left alone", () => {
  const line = (rules) => posts + "  |> " + rules.join(" |> ") + "\n";
  const two = [
    "constrain(a.max_x, b.min_x, distance: gap)",
    "constrain(b.max_x, c.min_x, distance: gap)",
  ];
  const text = line(two);
  const [first, second] = compiled(text).constraints;
  assert.equal(first.line, second.line);
  assert.equal(removed(text, first), line([two[1]]));
  assert.equal(removed(text, second), line([two[0]]));

  const pins = line(["fix(a.min_x)", "fix(a.max_x)", "fix(a)"]);
  const { constraints } = compiled(pins);
  assert.deepEqual(
    constraints.map((r) => withoutRule(pins, r)),
    [
      line(["fix(a.max_x)", "fix(a)"]),
      line(["fix(a.min_x)", "fix(a)"]),
      line(["fix(a.min_x)", "fix(a.max_x)"]),
    ],
  );
  // The same rule twice, a calculated neighbour, and names that a function
  // gives another meaning.
  for (const text of [
    line(["fix(a)", "fix(a)"]),
    line(["fix(a)", "fix(if(gap > 1m, b, c))"]),
    posts.replace(
      /assemble.*\n/,
      (all) => "held = (g, a, b) -> g |> fix(a) |> fix(b)\n" + all,
    ) + "  |> held(b, a)\n",
  ])
    for (const r of compiled(text).constraints)
      assert.equal(withoutRule(text, r), undefined, text);
});

test("comments and calculated values stay with the author", () => {
  const rule = "constrain(a.max_x, b.min_x, distance: gap)";
  for (const step of [
    "  |> " + rule + " # for the pram\n",
    "  |> constrain(\n    a.max_x, # the wide one\n    b.min_x,\n    distance: gap\n  )\n",
    "  |> # measured on site\n  " + rule + "\n",
    "  |> " + rule + " |> fix(a) # both\n",
    "  |> constrain(a.max_x, b.min_x, distance: gap * 2)\n",
    "  |> constrain(a.max_x, b.min_x, distance: gap + 10mm)\n",
    "  |> constrain(a.max_x, b.min_x, distance: max(gap, 1m))\n",
    "  |> constrain(a.max_x, if(gap > 1m, c, b).min_x, distance: gap)\n",
    "  |> constrain([a, c][0].max_x, b.min_x, distance: gap)\n",
  ]) {
    const text = posts + step;
    const r = compiled(text).constraints.find((r) => r.kind === "constrain");
    assert.equal(withoutRule(text, r), undefined, step);
  }
  // Text in a string or a comment is not a rule.
  const quiet =
    posts.replace("gap =", "# |> fix(a)\ngap =") + '  |> fix(ref("a"))\n';
  assert.equal(
    removed(quiet, only(quiet)),
    quiet.replace(/  \|> fix.*\n$/, ""),
  );
  // Remarks around the rule are kept, and never swallow what follows.
  const around = posts.trimEnd() + " # three posts\n  # keep clear\n";
  const noted = around + "  |> " + rule + "\n  # last\n  |> fix(c)\n";
  const [r] = compiled(noted).constraints;
  assert.equal(removed(noted, r), around + "  # last\n  |> fix(c)\n");
  const inside = (step) =>
    posts.replace(
      /assemble.*\n/,
      (all) =>
        "project(model: " +
        all.trimEnd() +
        " # posts\n" +
        step +
        ', identity: "x")\n',
    );
  const nested = inside("  |> " + rule);
  assert.equal(removed(nested, only(nested)), inside("  "));
});

test("a rule in a function is removed from the function, never from its call", () => {
  const model = (steps) =>
    posts.replace(
      /assemble.*\n/,
      (all) =>
        "held = (group, a) -> group\n" +
        steps +
        all.trimEnd() +
        " |> held(b) |> fix(a)\n",
    );
  const text = model("  |> fix(a.min_x)\n");
  const [inner, outer] = compiled(text).constraints;
  assert.deepEqual([inner.first, outer.first], ["b", "a"]);
  assert.equal(removed(text, inner), model(""));
  assert.equal(removed(text, outer), text.replace(" |> fix(a)\n", "\n"));
});

test("text that changed since the model was built is not touched", () => {
  const text = appendRule(
    posts,
    "constrain(a.max_x, b.min_x, distance: 250mm)",
  );
  const r = only(text);
  for (const [from, to] of [
    ["a.max_x", "a.min_x"],
    ["b.min_x", "c.min_x"],
    ["250mm)", "300mm)"],
    ["constrain", "align"],
    ["p =", "\np ="],
    ["p =", "~p ="],
  ])
    assert.equal(withoutRule(text.replace(from, to), r), undefined, to);
});

test("a measured lock drops floating noise and keeps an authored fraction", () => {
  const written = (mm) =>
    measuredRule(
      { name: "a", feature: "max_x" },
      { name: "b", feature: "min_x" },
      mm,
    ).match(/distance: (.*)\)$/)[1];
  for (const [mm, text] of [
    [1410.0001, "1410mm"],
    [1409.9999, "1410mm"],
    [-1410.0001, "-1410mm"],
    [0.0001, "0mm"],
    [-0.0001, "0mm"],
    [312.5, "312.5mm"],
    [1410.2501, "1410.25mm"],
    [1410.125, "1410.125mm"],
    [1971.4286, "1971.4286mm"],
    [333.3333, "333.3333mm"],
  ])
    assert.equal(written(mm), text);
});

test("the padlock locks, survives Format and unlocks against the full model", async () => {
  const base = await example("components/pick");
  const p = {
    file: entry,
    sources: { [entry]: base },
    good: { [entry]: base },
  };
  const wentTo = [];
  const rules = constraints({
    $: field,
    current: () => p,
    show() {},
    goTo: (...at) => wentTo.push(at),
    trial: async (_, source) => compiled(source),
    apply: (_, source) => use(source),
  });
  let scene;
  const use = (source) => {
    p.sources = { [entry]: source };
    p.good = p.sources;
    rules.update(p, (scene = compiled(source)));
  };
  use(base);
  const pair = {
    first: { name: "front/entry", feature: "end_jamb" },
    second: { name: "front/view", feature: "start_jamb" },
    distance: 1900.0001,
  };
  assert.equal(await rules.measured(pair), undefined);
  assert.match(p.good[entry], /distance: 1900mm\)\n$/);
  use(format(p.good[entry]));
  assert.match(p.good[entry], /constrain\(\n/);
  const [rule] = scene.constraints;
  assert.equal(await rules.measured({ ...pair, rule }), undefined);
  assert.equal(p.good[entry], base);
  // A rule with a remark opens in Code instead.
  use(
    appendRule(base, measuredRule(pair.first, pair.second, 1900)).trimEnd() +
      " # pram\n",
  );
  const noted = p.good[entry];
  const [kept] = scene.constraints;
  assert.match(await rules.measured({ ...pair, rule: kept }), /in Code/);
  assert.equal(p.good[entry], noted);
  assert.deepEqual(wentTo, [[entry, kept.line]]);

  // An edited distance should not snap back to the previous unlocked value.
  use(format(appendRule(base, measuredRule(pair.first, pair.second, 1450))));
  const [changed] = scene.constraints;
  assert.equal(await rules.measured({ ...pair, rule: changed }), undefined);
  assert.equal(
    p.good[entry],
    base.replace("window_centre = 4.5m", "window_centre = 4.05m"),
  );
});

// ---- Unlocking where the openings stand ----
// A project of several files. It keeps what the padlock hands to the page.
function session(files, { during, page = field } = {}) {
  const p = { file: entry, sources: { ...files }, good: { ...files } };
  const s = { p, trials: [], applied: [], wentTo: [] };
  const elements = {};
  const compile = (source, extra) => {
    const { [entry]: _, ...others } = { ...p.good, ...extra };
    return compiled(source, others);
  };
  const rules = constraints({
    $: (id) => (elements[id] ??= page()),
    current: () => p,
    show() {},
    goTo: (...at) => s.wentTo.push(at),
    async trial(_, source, extra) {
      s.trials.push({ source, extra });
      await during?.(p, s.trials.length);
      return compile(source, extra);
    },
    apply(_, source, reveal, extra) {
      s.applied.push({ source, reveal, extra });
      s.use({ ...p.good, ...extra, [entry]: source });
    },
  });
  s.elements = elements;
  s.rules = rules;
  s.use = (sources) => {
    p.sources = { ...sources };
    p.good = { ...sources };
    s.scene = compile(sources[entry]);
    rules.update(p, s.scene);
  };
  s.unlock = (i) => rules.measured({ rule: s.scene.constraints[i] });
  s.use(files);
  return s;
}
function unmoved(before, after) {
  const names = (scene) => scene.references.map((r) => r.name + r.feature);
  assert.deepEqual(names(after), names(before));
  for (const [i, r] of before.references.entries())
    for (const k of ["a", "b"])
      for (const [j, x] of r[k].entries())
        assert.ok(
          Math.abs(after.references[i][k][j] - x) < 1e-6,
          r.name + "." + r.feature,
        );
}
// Unlocks a rule, and gives the lines that differ in each file.
async function unlocked(files, i, options) {
  const s = session(files, options);
  const { scene } = s;
  assert.equal(await s.unlock(i), undefined);
  assert.equal(s.applied.length, 1);
  unmoved(scene, s.scene);
  assert.deepEqual(
    s.scene.constraints.map(facts),
    scene.constraints.filter((_, k) => k !== i).map(facts),
  );
  const [{ extra }] = s.applied;
  for (const [file, text] of Object.entries(extra)) {
    assert.notEqual(file, entry);
    assert.notEqual(text, files[file], file + " did not change");
  }
  const lines = (text) => text.split("\n");
  s.written = Object.fromEntries(
    Object.entries(s.p.good).map(([file, text]) => [
      file,
      lines(text).filter((line) => !lines(files[file]).includes(line)),
    ]),
  );
  return s;
}
async function refused(files, i, message, options) {
  const s = session(files, options);
  const good = { ...s.p.good };
  assert.match((await s.unlock(i)) ?? "unlocked", message);
  assert.equal(s.applied.length, 0);
  assert.deepEqual(s.p.good, good);
  return s;
}

const facade = (openings, steps, top = "") => `import "std:windows" as win
${top}g = level("G", 0m)
w = walls(rect(12m, 6m), 260mm, from: g, to: g + 3.6m)
  |> host(south: {
${openings.map(([key, at]) => `    ${key}: win.window(1.2m, 1.2m, sill: 900mm) |> at(${at})`).join(",\n")}
  })
assemble(shop: w)
${steps.map((step) => "  |> " + step + "\n").join("")}`;
const pier = (a, b, distance) =>
  `constrain(ref("shop/south/${a}").end_jamb, ref("shop/south/${b}").start_jamb, distance: ${distance})`;
const pair = [
  ["a", "dims.a_centre"],
  ["b", "dims.b_centre"],
];
const dims = "params/寸法_étage.slopifc";
const useDims = `import "./${dims}" as dims\n`;

test("relocking the same gap keeps its imported name without overwriting a later edit", async () => {
  const files = {
    [entry]: facade(pair, [pier("a", "b", "dims.gap")], useDims),
    [dims]: "a_centre = 1.5m\nb_centre = 4500mm\ngap = 1400mm\n",
  };
  const pick = {
    first: { name: "shop/south/a", feature: "end_jamb" },
    second: { name: "shop/south/b", feature: "start_jamb" },
    distance: 1400,
  };
  const s = session(files);
  const release = () =>
    s.rules.measured({ ...pick, rule: s.scene.constraints[0] });
  assert.equal(await release(), undefined);
  assert.match(s.p.good[dims], /b_centre = 4100mm/);
  assert.equal(await s.rules.measured(pick), undefined);
  assert.equal(s.p.good[entry], files[entry]);
  assert.match(s.p.good[dims], /b_centre = 4100mm/);
  assert.equal(await release(), undefined);
  s.use({ ...s.p.good, [entry]: "# New comment\n" + s.p.good[entry] });
  assert.equal(await s.rules.measured(pick), undefined);
  assert.match(s.p.good[entry], /^# New comment/);
  assert.match(s.p.good[entry], /distance: 1400mm/);
});

test("formatting both files on Save preserves a named gap for relocking", async () => {
  const files = {
    [entry]: facade(pair, [pier("a", "b", "dims.gap")], useDims).replace(
      "g = level",
      "g=level",
    ),
    [dims]: "a_centre=1.5m\nb_centre=4500mm\ngap=1400mm\n",
  };
  const pick = {
    first: { name: "shop/south/a", feature: "end_jamb" },
    second: { name: "shop/south/b", feature: "start_jamb" },
    distance: 1400,
  };
  const s = session(files);
  const original = s.scene;
  assert.equal(
    await s.rules.measured({ ...pick, rule: s.scene.constraints[0] }),
    undefined,
  );
  const saved = {};
  for (const [file, previous] of Object.entries(s.p.good)) {
    const next = format(previous);
    assert.notEqual(next, previous);
    s.rules.formatted(s.p, file, previous, next, format);
    saved[file] = next;
  }
  s.use(saved);
  assert.equal(await s.rules.measured(pick), undefined);
  assert.equal(s.p.good[entry], format(files[entry]));
  assert.match(s.p.good[dims], /b_centre = 4100mm/);
  unmoved(original, s.scene);
});

test("an edited gap unlocks when the centres are in an imported file", async () => {
  const files = {
    [entry]: facade(pair, [pier("a", "b", "dims.gap")], useDims),
    [dims]: "a_centre = 1.5m\nb_centre = 4500mm # b\ngap = 1400mm\n",
    "unused.slopifc": "a_centre = 1m\n",
  };
  for (const change of [(text) => text, crlf]) {
    const all = Object.fromEntries(
      Object.entries(files).map(([file, text]) => [file, change(text)]),
    );
    const s = await unlocked(all, 0);
    // One trial is enough for the opening of the rule itself.
    assert.equal(s.trials.length, 1);
    assert.deepEqual(s.applied[0].extra, {
      [dims]: all[dims].replace("4500mm", "4100mm"),
    });
    assert.equal(s.p.good[entry], change(facade(pair, [], useDims)));
    assert.ok(!s.applied[0].reveal);
  }
});

test("a rule in an imported file unlocks, with its centre in any file", async () => {
  const rule = pier("a", "b", "900mm");
  const kit = "kit.slopifc";
  const hold = "hold = (group) -> group\n  |> " + rule + "\n";
  const held = (files) => ({ "other.slopifc": "x = 1m\n", ...files });
  const names = [
    ["a", "a_c"],
    ["b", "b_c"],
  ];
  const local = held({
    [entry]: facade(
      names,
      ["kit.hold()"],
      'import "./kit.slopifc" as kit\na_c = 1.5m\nb_c = 4.5m\n',
    ),
    [kit]: hold,
  });
  const here = await unlocked(local, 0);
  assert.deepEqual(here.written[entry], ["b_c = 3.6m"]);
  assert.deepEqual(here.applied[0].extra, {
    [kit]: "hold = (group) -> group\n",
  });

  // The rule and the centre in the same file, below each other.
  const inKit = names.map(([key, name]) => [key, "kit." + name]);
  const both = held({
    [entry]: facade(inKit, ["kit.hold()"], 'import "./kit.slopifc" as kit\n'),
    [kit]: hold + "a_c = 1.5m\nb_c = 4.5m\n",
  });
  const there = await unlocked(both, 0);
  assert.equal(there.applied[0].source, both[entry]);
  assert.deepEqual(there.applied[0].extra, {
    [kit]: "hold = (group) -> group\na_c = 1.5m\nb_c = 3.6m\n",
  });

  // The function is called twice. Without its one line both rules would go.
  const twice = both[entry].replace("kit.hold()", "kit.hold() |> kit.hold()");
  await refused({ ...both, [entry]: twice }, 0, /more than one constraint/);
});

const three = [
  ["a", "a_c"],
  ["b", "b_c"],
  ["c", "c_c"],
];
const centres = (a, b, c) => `a_c = ${a}\nb_c = ${b}\nc_c = ${c}\n`;
const chain = (steps, at = centres("1.6m", "3.9m", "6.7m")) => ({
  [entry]: facade(three, steps, at),
});

test("only the opening that comes loose from a chain gets a new centre", async () => {
  const links = [pier("a", "b", "750mm"), pier("b", "c", "750mm")];
  for (const [steps, i, written] of [
    // Each follows the one before it.
    [links, 0, ["b_c = 3.55m"]],
    [links, 1, ["c_c = 5.5m"]],
    // The far end is pinned, so the chain is solved from there.
    [[...links, 'fix(ref("shop/south/c").start_jamb)'], 0, ["a_c = 2.8m"]],
    [[...links, 'fix(ref("shop/south/c").start_jamb)'], 1, ["a_c = 2.8m"]],
    [['fix(ref("shop/south/c"))', ...links], 1, ["a_c = 2.8m"]],
    // The middle is pinned, and each end hangs on its own rule.
    [[...links, 'fix(ref("shop/south/b"))'], 0, ["a_c = 1.95m"]],
    [[...links, 'fix(ref("shop/south/b"))'], 1, ["c_c = 5.85m"]],
  ]) {
    const s = await unlocked(chain(steps), i);
    assert.deepEqual(s.written[entry], written, steps.join("\n") + " · " + i);
    assert.ok(s.trials.length <= 2);
  }
});

test("a chain unlocks where the written centres would overlap", async () => {
  const pinned = [
    pier("a", "b", "750mm"),
    pier("b", "c", "750mm"),
    'fix(ref("shop/south/c"))',
  ];
  const at = centres("6.5m", "6.6m", "6.7m");
  for (const i of [0, 1]) {
    const s = await unlocked(chain(pinned, at), i);
    assert.deepEqual(s.written[entry], ["a_c = 2.8m"]);
  }
  // Unlocked one after the other, everything still stands where it was.
  const s = session(chain(pinned, at));
  const { scene } = s;
  assert.equal(await s.unlock(1), undefined);
  assert.equal(await s.unlock(0), undefined);
  assert.equal(s.scene.constraints.length, 1);
  unmoved(scene, s.scene);
});

test("limits, calculated centres and names with other uses are left alone", async () => {
  const two = three.slice(0, 2);
  const steps = [pier("a", "b", "750mm")]; // b stands at 3.55 m
  const model = (at, more = "") => ({
    [entry]: facade(two, steps, "a_c = 1.6m\n" + at + "\n" + more),
  });
  await refused(
    model("b_c = 3.9m in 3.7m .. 5m"),
    0,
    /b_c would be 3\.55m.*limits/,
  );
  const within = await unlocked(model("b_c = 3900mm in 3500mm .. 5000mm"), 0);
  assert.deepEqual(within.written[entry], ["b_c = 3550mm in 3500mm .. 5000mm"]);
  await refused(model("b_c = a_c + 2.3m"), 0, /calculated/);

  // The preview has no reference for a leg inside a table.
  const desk = `desk = aggregate({
  top: part(kind: :column, body: box(1m, 1m, 100mm)),
  leg: part(kind: :column, body: box(100mm, 100mm, b_c / 40))
}, :assembly)
`;
  const table = model("b_c = 3.9m", desk);
  table[entry] = table[entry].replace(
    "shop: w",
    "shop: w, desk: desk |> move(2m, 3m)",
  );
  await refused(table, 0, /b_c is also used elsewhere/);

  // Another file can read the same number.
  const shared = {
    [entry]: facade(pair, steps, useDims),
    [dims]: "a_centre = 1.6m\nb_centre = 3.9m\n",
    "annex.slopifc": `import "./${dims}" as size\nx = size.b_centre\n`,
  };
  await refused(shared, 0, /b_centre is also used elsewhere/);
  shared["annex.slopifc"] = `import "./${dims}" as size\nx = size.a_centre\n`;
  await unlocked(shared, 0);

  // A key, a label or a symbol with that name is not a use of the number.
  const named = [
    ["a", "a_c"],
    ["b", "b"],
  ];
  const keyed = await unlocked(
    { [entry]: facade(named, steps, "a_c = 1.6m\nb = 3.9m\n") },
    0,
  );
  assert.deepEqual(keyed.written[entry], ["b = 3.55m"]);
});

test("repeating a wall does not hide another use of its opening centre", async () => {
  const model = `c = 3.9m
g = level("G", 0m)
w = wall((0m, 0m), (9m, 0m), 250mm, from: g, to: g + 3m) |> host({
  a: opening(1m, 2.1m) |> at(1.6m),
  b: opening(1.2m, 1.2m, sill: 900mm) |> at(c)
})
desk = aggregate({
  top: part(kind: :column, body: box(1m, 1m, 100mm)),
  leg: part(kind: :column, body: box(100mm, 100mm, c / 40))
}, :assembly)
assemble(one: w, two: w |> move(0m, 6m), desk: desk |> move(2m, 3m))
  |> constrain(ref("one/a").end_jamb, ref("one/b").start_jamb, distance: 750mm)
  |> constrain(ref("two/a").end_jamb, ref("two/b").start_jamb, distance: 750mm)
`;
  // The two windows share one at(c). The desk leg has no reference of its own.
  await refused({ [entry]: model }, 0, /c is also used elsewhere/);
  const imported =
    useDims +
    model
      .replace("c = 3.9m\n", "")
      .replace("at(c)", "at(dims.c)")
      .replace("c / 40", "dims.c / 40");
  await refused(
    { [entry]: imported, [dims]: "c = 3.9m\n" },
    1,
    /c is also used elsewhere/,
  );
  const safe = await unlocked({ [entry]: model.replace("c / 40", "100mm") }, 0);
  assert.deepEqual(safe.written[entry], ["c = 3.45m"]);

  // Two calls to the same helper read c at different columns on one line.
  const calls = model
    .replace("w = wall", "w = x -> wall")
    .replace("at(c)", "at(x)")
    .replace("one: w, two: w", "one: w(c), two: w(c)");
  await refused({ [entry]: calls }, 0, /c is also used elsewhere/);
  await unlocked({ [entry]: calls.replace("c / 40", "100mm") }, 0);
});

test("a forwarded centre is not rewritten when the helper also sizes a part", async () => {
  const model = `c = 3.9m
g = level("G", 0m)
bay = x -> assemble(w: wall((0m, 0m), (9m, 0m), 250mm, from: g, to: g + 3m) |> host({
  a: opening(1m, 2.1m) |> at(1.6m),
  b: opening(1.2m, 1.2m, sill: 900mm) |> at(x)
}), desk: aggregate({
  top: part(kind: :column, body: box(1m, 1m, 100mm)),
  leg: part(kind: :column, body: box(100mm, 100mm, x / 40))
}, :assembly) |> move(2m, 3m))
assemble(bay: bay(c))
  |> constrain(ref("bay/w/a").end_jamb, ref("bay/w/b").start_jamb, distance: 750mm)
`;
  await refused({ [entry]: model }, 0, /c is also used elsewhere/);
  const nested = model
    .replace("bay = x", "unit = x")
    .replace(
      "assemble(bay: bay(c))",
      "bay = y -> unit(y)\nassemble(bay: bay(c))",
    );
  await refused({ [entry]: nested }, 0, /c is also used elsewhere/);
  const safe = await unlocked({ [entry]: nested.replace("x / 40", "100mm") }, 0);
  assert.deepEqual(safe.written[entry], ["c = 3.45m"]);

  const defaults = model
    .replace("bay = x ->", "bay = (x, h: x / 40) ->")
    .replace("100mm, x / 40", "100mm, h");
  await refused({ [entry]: defaults }, 0, /c is also used elsewhere/);

  // A nested function may capture x or declare a separate parameter named x.
  const helper = (name) =>
    model
      .replace("x / 40", "height(4m)")
      .replace("x -> assemble", `x -> do\n  height = ${name} -> x / 40\n  assemble`)
      .replace("assemble(bay:", "end\nassemble(bay:");
  await refused({ [entry]: helper("y") }, 0, /c is also used elsewhere/);
  await unlocked({ [entry]: helper("x") }, 0);
});

test("one centre for two locked openings changes only if both agree", async () => {
  const model = (second) => `import "std:windows" as win
door = 1.6m
c = 3.9m
g = level("G", 0m)
f = level("F", 3m)
at_level = z -> wall((0m, 0m), (9m, 0m), 250mm, from: z, to: z + 3m)
assemble(
  low: at_level(g) |> host({
    door: win.door(1m, 2.1m) |> at(door),
    near: win.window(1.2m, 1.2m, sill: 900mm) |> at(c)
  }),
  up: at_level(f) |> host({above: win.window(1.2m, 1.2m, sill: 900mm) |> at(c)})
)
  |> constrain(ref("low/door").end_jamb, ref("low/near").start_jamb, distance: 500mm)
  |> ${second}
`;
  // The window above follows a rule of its own, so it doesn't mind.
  const follows = await unlocked(
    { [entry]: model('lock("up/above", :centre_x, "low/near", :centre_x)') },
    0,
  );
  assert.deepEqual(follows.written[entry], ["c = 3.2m"]);
  // This one is placed by the number alone and would move along.
  await refused(
    { [entry]: model('fix(ref("low/door"))') },
    0,
    /c is also used elsewhere/,
  );
});

test("an edit during the trial is never overwritten", async () => {
  const files = {
    [entry]: facade(pair, [pier("a", "b", "dims.gap")], useDims),
    [dims]: "a_centre = 1.5m\nb_centre = 4.5m\ngap = 1400mm\n",
  };
  for (const file of [entry, dims]) {
    const s = session(files, {
      during: (p) => (p.sources[file] = "# typing\n" + files[file]),
    });
    assert.match(await s.unlock(0), /changed while checking/);
    assert.equal(s.applied.length, 0);
    assert.equal(s.trials.length, 1);
    assert.equal(s.p.sources[file], "# typing\n" + files[file]);
    assert.match(await s.unlock(0), /Wait for the current edit/);
  }
  // Also between the first and the second trial.
  const pinned = chain([
    pier("a", "b", "750mm"),
    pier("b", "c", "750mm"),
    'fix(ref("shop/south/c"))',
  ]);
  const s = session(pinned, {
    during(p, count) {
      if (count === 2) p.sources[entry] += "# typing\n";
    },
  });
  assert.match(await s.unlock(1), /changed while checking/);
  assert.equal(s.applied.length, 0);
  // Of two clicks only the last one counts.
  const twice = session(files);
  const [first, last] = await Promise.all([twice.unlock(0), twice.unlock(0)]);
  assert.match(first, /changed while checking/);
  assert.equal(last, undefined);
  assert.equal(twice.applied.length, 1);
});

test("the panel removes a plain rule from an imported file", async () => {
  // Only what the list of rules needs from a page.
  const node = () => ({
    ...field(),
    children: [],
    append(...more) {
      this.children.push(...more);
    },
    add() {},
    replaceChildren(...all) {
      this.children = all;
    },
    querySelector: node,
  });
  const { document, Option } = globalThis;
  globalThis.document = { createElement: node };
  globalThis.Option = function (text, value) {
    return { text, value };
  };
  try {
    const kit = "kit.slopifc";
    const model = (calls) => 'import "./kit.slopifc" as kit\n' + posts + calls;
    const rule = "  |> constrain(a.max_x, b.min_x, distance: 1m)\n";
    const names = 'a = ref("a")\nb = ref("b")\n';
    const hold = names + "hold = (group) -> group\n";
    const buttons = (calls, step) => {
      const s = session(
        { [entry]: model(calls), [kit]: hold + step },
        { page: node },
      );
      s.elements["#constraints"].onclick();
      const [row] = s.elements["#rule-list"].children;
      return { s, buttons: row.children };
    };
    const one = buttons("  |> kit.hold()\n", rule);
    assert.equal(one.buttons[1].textContent, "Remove");
    assert.equal(await one.buttons[1].onclick(), undefined);
    assert.deepEqual(one.s.applied, [
      {
        source: model("  |> kit.hold()\n"),
        reveal: false,
        extra: { [kit]: hold },
      },
    ]);
    assert.equal(one.s.scene.constraints.length, 0);
    // An older list never writes over text that changed since.
    const old = buttons("  |> kit.hold()\n", rule);
    old.s.p.sources[kit] += "# typing\n";
    await old.buttons[1].onclick();
    assert.equal(old.s.trials.length + old.s.applied.length, 0);
    // Both rules come from the one line.
    const two = buttons("  |> kit.hold() |> kit.hold()\n", rule);
    assert.match(await two.buttons[1].onclick(), /more than one constraint/);
    assert.equal(two.s.applied.length, 0);
    // A calculated rule can only be opened in Code.
    const calculated = buttons(
      "  |> kit.hold()\n",
      rule.replace("1m", "1m * 2"),
    );
    assert.equal(calculated.buttons.length, 1);
  } finally {
    Object.assign(globalThis, { document, Option });
  }
});
