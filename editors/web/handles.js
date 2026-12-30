// The dimensions of the object that was clicked in the model. Finds the lengths
// of the code that set it, and writes what is typed or dragged into the text.
// How they are found: "Dimensions on the model" in docs/editor-tooling.md.
import { isolateHistory } from "@codemirror/commands";
import { EditorView } from "@codemirror/view";
import { asked, elementOf, frameOf, sets, wayOf } from "./drivers.js";
import {
  lengthsIn,
  metres,
  nudged,
  ordered,
  written,
  put as putDigits,
} from "./lengths.js";
import { measure, overlay, reuseMeasurements } from "./measure.js";
import {
  measurements,
  centreBreakdown,
  referencesOf,
  solvedCentres,
} from "./measured.js";
import { hold } from "./numbers.js";
import { steps } from "./snap.js";
import {
  clearanceStrings,
  declaredDistance,
  distanceOf,
  driverOf,
  itemsOf,
  leading,
  matchesSpan,
  placing,
  rate,
  sorted,
  stringsOf,
  targets,
} from "./spans.js";
import {
  dimensionEdit,
  refineDimension,
  inMm,
  lengthOf,
  stepDimension,
} from "./dimension-edit.js";

const patience = 4000; // milliseconds of building for one object, then ask
const large = 250; // products before indexing the displayed scene pays off
const listed = 5; // names under "also set by"
const labelTolerance = 0.00025; // half a displayed step, in metres
const add = (a, b) => a.map((v, i) => v + b[i]);
const keyOf = ({ file, index }) => file + ":" + index;

// Keep the original source order for driverOf's tie-breaker. The order
// workers ask questions in only determines how soon we get useful replies.
function inputs(s, sources, scene, product, prior) {
  const queue = ordered(sources, [product.caller, product.source]);
  const spans = s.strings.flatMap((str) => str.parts);
  const locks = spans
    .map((part) => part.pair?.rule)
    .filter((r) => r?.distance_source);
  const priority = (l) => {
    if (l.constrained && locks.some((r) => distanceOf(l, r))) return 0;
    if (prior.has(keyOf(l))) return 1;
    if (l.si && spans.some(({ a, b }) => matchesSpan(l, a, b)))
      return l.name === l.statement?.name ? 2 : 3;
    return 4;
  };
  queue.forEach((length, i) => {
    length.order = i;
    length.constrained = scene.constraints?.some((rule) =>
      distanceOf(length, rule),
    );
    length.priority = priority(length);
  });
  return queue.sort((a, b) => a.priority - b.priority);
}

// Save only completed probes. A worker still running when the selection
// changed must be asked again (or joined through reuseMeasurements).
// Budget for answers, their witness maps and the lists of affected GUIDs.
function remember(s) {
  if (!s) return;
  const { recent } = s;
  const { signature, queue, tried, answers, waiting, extended } = s;
  if (!tried.size) return;
  const cost =
    queue.length * 1024 +
    answers.reduce(
      (sum, a) => sum + 1024 + 512 * a.moves.size + 16 * a.others.length,
      0,
    );
  recent.delete(signature);
  let room = 8 * 1024 * 1024 - cost;
  if (room < 0) return;
  for (const entry of recent.values()) room -= entry.cost;
  while (room < 0 || recent.size >= 12) {
    const oldest = recent.keys().next().value;
    room += recent.get(oldest).cost;
    recent.delete(oldest);
  }
  recent.set(signature, { queue, tried, answers, waiting, extended, cost });
}

// Resolve a pick identically in a trial, a freshly committed model and the
// initial view. In particular, the axes may turn as a sloping member grows.
function selectionIn(products, base, picked) {
  if (!base.has(picked)) return;
  const { room } = base.get(picked);
  const parts = elementOf(products, picked).filter(
    (g) => base.get(g)?.room === room,
  );
  const guids = [picked, ...parts.filter((g) => g !== picked)];
  const all = itemsOf(products, base, room);
  const own = [...all.values()].find((i) => i.guids.includes(picked));
  if (!own) return;
  own.guids = guids;
  const guide = leading(own, all).guids;
  const frame = frameOf(base, guide);
  return { own, guids, all, guide, frame, place: placing(base, frame) };
}

// A row can gain a member as its span grows. Count the actual numbered
// siblings of the two marks, including those beyond the displayed ticks.
function changedCount(a, b, before, after) {
  if (a.item === b.item || a.item.kind !== b.item.kind) return;
  const group = (name) => /^(.*)\/\d+$/.exec(name)?.[1];
  const path = group(a.item.name);
  if (!path || path !== group(b.item.name)) return;
  const count = (items) => {
    let n = 0;
    for (const item of items.values())
      if (item.kind === a.item.kind && group(item.name) === path) n++;
    return n;
  };
  const from = count(before);
  const to = count(after);
  if (from !== to) return `${path} changes from ${from} to ${to} parts.`;
}

// Cutting a row around an opening can add, remove or reorder its members.
// Measure the new neighbours, but keep the two marks being edited together
// until the user accepts. Never display a distance to a vanished member.
function previewRow(string, next, place, own, at, a, b) {
  const { key, k, marks, parts } = string;
  if (!key.startsWith("row")) return string;
  const row = next.find((s) => s.key === key && s.k === k);
  const custom = marks.some((m) => m.from !== m.id);
  let current =
    row && !custom
      ? sorted(row.marks, k, place, own).map((m) => ({ ...m, from: m.id }))
      : marks
          .map((m) => ({ ...m, at: at(m, k) }))
          .filter((m) => Number.isFinite(m.at));
  if (parts.some((p) => p.a === a && p.b === b)) {
    const start = at(a, k),
      end = at(b, k);
    current = current.filter(
      (m) => m.id !== a.id && m.id !== b.id && (m.at < start || m.at > end),
    );
    current.push({ ...a, at: start }, { ...b, at: end });
  }
  current.sort((l, r) => l.at - r.at);
  if (current.length < 2) return [];
  if (
    current.length === marks.length &&
    current.every((m, i) => m.id === marks[i].id)
  )
    return string;
  return {
    ...string,
    marks: current,
    parts: current.slice(1).map((right, i) => {
      const left = current[i];
      return (
        parts.find((p) => p.a.id === left.id && p.b.id === right.id) ?? {
          a: left,
          b: right,
        }
      );
    }),
  };
}

// `show` sets what the view shows. `where` gives the project in the editor and
// the editor, or nothing while another project is in the view. `goTo` opens a
// file, `build` builds the text now, `rest` shows what the cursor's line makes.
// `pointed` marks a length in the text, or none, as its dimension is used.
export function handling({
  show,
  where,
  goTo,
  build,
  rest,
  pointed,
  lock,
  describe,
  trial,
}) {
  // A checked drawing is the only one allowed to use its prospective probe.
  const ahead = new WeakMap();
  const confirmed = new WeakMap();
  let probes, // each builds a text and measures it, in a worker of its own
    picked, // the guid of the clicked product
    model, // the model in the view: { p, sources, bytes, base }
    view, // what the view was given last
    search, // what is known about the clicked object
    prior = new Set(), // the lengths that were used last time
    moved = new Map(), // where the user put the ends of the strings, by object
    drag, // the drag in the hand, or the one whose model is still being built
    free = false, // the user has moved the cursor since the click
    own = false, // the cursor is being moved from here
    run = 0;

  // The answers hold for the text that was built, and for no other.
  const fresh = () => {
    const p = where()?.p;
    return (
      !!model &&
      p === model.p &&
      Object.keys(p.sources).length === Object.keys(model.sources).length &&
      Object.keys(p.sources).every((f) => p.sources[f] === model.sources[f])
    );
  };
  const mine = (work) => {
    own = true;
    try {
      return work();
    } finally {
      own = false;
    }
  };
  function drop() {
    remember(search);
    picked = search = drag = view = undefined;
    run++;
    pointed();
    show({ handles: undefined });
  }

  async function look() {
    const now = ++run;
    if (!picked || !fresh()) return;
    const { p, sources, scene } = model;
    const product = p.products.find((x) => x.guid === picked);
    if (!product) {
      drop();
      show({ selected: [] });
      return rest();
    }
    // The selection is drawn first. Measuring a large model takes a moment.
    await new Promise((drawn) => setTimeout(drawn));
    if (now !== run) return;
    remember(search);
    model.base ??= measure(model.bytes, scene, {
      lazy: p.products.length >= large,
    });
    const { base } = model;
    model.reuse ??= reuseMeasurements(base);
    // An aggregate without its own mesh has nothing to measure.
    const selection = selectionIn(p.products, base, picked);
    if (!selection) {
      search = view = undefined;
      return show({ handles: undefined });
    }
    model.pairFor ??= measurements(scene, referencesOf(scene));
    search = {
      ...selection,
      recent: model.recent,
      survey: scene.coordinates?.survey,
      pairFor: model.pairFor,
      used: new Map(), // the lengths that can be changed here, by key
      also: [],
    };
    lay();
    show({ selected: selection.guids });
    const s = search;
    // A selection can change its witness lines. Only reuse probe answers
    // for the same measured elements of this exact compiled scene.
    s.signature = JSON.stringify([picked, ...s.items.map((item) => item.id)]);
    const known = model.recent.get(s.signature);
    model.recent.delete(s.signature);
    s.queue = known?.queue ?? inputs(s, sources, scene, product, prior);
    s.counts = Object.groupBy(s.queue, (l) => l.file);
    s.tried = known?.tried ?? new Set();
    s.answers = known?.answers ?? [];
    s.waiting = known?.waiting ?? false;
    s.extended = known?.extended ?? false;
    const last = confirmed.get(base);
    confirmed.delete(base);
    for (const string of s.strings) {
      for (const part of string.parts) {
        const rule = part.pair?.rule;
        // Two checked drawings established this one-to-one size change.
        // Keep that field editable during discovery on the same two faces.
        // The normal probe supplies movements and drag handles.
        if (
          !rule &&
          last?.picked === picked &&
          last.k === string.k &&
          last.a === part.a.id &&
          last.b === part.b.id
        ) {
          const length = s.queue.find((l) => keyOf(l) === last.key);
          if (
            length?.from === last.from &&
            length.text === last.text &&
            matchesSpan(length, part.a, part.b)
          )
            part.direct = {
              confirmed: true,
              answer: { length, others: [], moves: new Map() },
              grows: 1,
            };
        }
        if (!rule?.distance_source) continue;
        const l = s.queue.find((l) => distanceOf(l, rule));
        if (l) part.direct = declaredDistance(l, rule, part.a, part.b);
      }
    }
    render();
    if (!s.done && !s.waiting) await more(now);
  }
  // The strings through the marks they have by default, or where the user has
  // put them.
  function lay() {
    const s = search,
      { own, all, place, frame } = s;
    const mine = moved.get(own.id) ?? {};
    const strings = stringsOf(own, all, place, frame[2][2] > 0.999);
    const minimum = clearanceStrings(
      strings,
      own,
      all,
      frame,
      place,
      model.scene.constraints,
    );
    s.strings = strings
      .map((string) => {
        const marks = sorted(string.marks, string.k, place, own);
        const put = mine[string.key] ?? {};
        const now = marks.flatMap((m) => {
          if (!(m.id in put)) return [{ ...m, from: m.id }];
          const item = all.get(put[m.id]?.id);
          return item ? [{ item, side: put[m.id].side, from: m.id }] : [];
        });
        const ordered = sorted(now, string.k, place, own);
        const parts = ordered.slice(1).map((b, i) => {
          const a = ordered[i];
          return {
            a,
            b,
            pair: s.pairFor(a, b, frame[string.k], own),
            limit: minimum(string.k, a, b),
          };
        });
        return { ...string, marks: ordered, parts };
      })
      .filter(({ marks }) => marks.length > 1);
    // One part alone is the whole already.
    const along = s.strings.find((x) => x.key === "along");
    if (along?.marks.length === 2)
      s.strings = s.strings.filter((x) => x.key !== "whole");
    s.items = [
      ...new Set(s.strings.flatMap((x) => x.marks.map((m) => m.item))),
    ];
  }
  // Try the next lengths, for as long as someone would wait.
  async function more(now = ++run) {
    const s = search,
      { p, sources, base, reuse } = model;
    const incremental = p.products.length >= large;
    const until = performance.now() + patience;
    const todo = s.queue.filter((l) => !s.tried.has(l));
    if (s.waiting) {
      s.waiting = false;
      s.extended = true;
      render();
    }
    let painted = performance.now();
    let announced = s.used.size > 0;
    let scheduled;
    const paint = () => {
      clearTimeout(scheduled);
      scheduled = undefined;
      if (now !== run) return;
      render();
      announced = s.used.size > 0;
      painted = performance.now();
    };
    const work = async (probe) => {
      while (todo.length) {
        if (now !== run || performance.now() > until) return;
        const length = todo.shift();
        const build = (text, by) =>
          reuse(keyOf(length) + "/" + by, async () => {
            const project = { entry: p.file, sources: text };
            if (!incremental) return probe("measure", project);
            const proposed = ahead.get(base);
            let early;
            if (
              proposed?.file === length.file &&
              proposed.text === text[length.file]
            ) {
              ahead.delete(base);
              early = await proposed.request;
            }
            const trial =
              early ??
              (await probe("probe", {
                ...project,
                original: sources,
              }));
            return overlay(base, trial) ?? probe("measure", project);
          });
        const found = await asked(
          build,
          base,
          sources,
          s,
          length,
          () => now === run,
        );
        if (now !== run) return;
        s.tried.add(length);
        if (found) s.answers.push(found);
        // Batch answers that arrive in the same frame. Flush a useful
        // answer even if the next worker spends seconds on a shared edit.
        const delay = 75 - (performance.now() - painted);
        if (
          length.constrained ||
          (!announced && found && (length.priority < 4 || sets(found))) ||
          delay <= 0
        )
          paint();
        else if (found && scheduled === undefined)
          scheduled = setTimeout(paint, delay);
      }
    };
    await Promise.all(probes.map(work));
    clearTimeout(scheduled);
    if (now !== run) return;
    s.waiting = todo.length > 0;
    render();
  }

  const about = (length, others) =>
    [
      length.name + (/^line /.test(length.name) ? "" : ", line " + length.row),
      length.file !== model.p.file && length.file,
      others.length &&
        `changes ${others.length} other ${others.length > 1 ? "objects" : "object"} too`,
    ]
      .filter(Boolean)
      .join(" · ");
  const nameOf = ({ item, side }) =>
    item.name.replace(/\/fill$/, "") +
    (item.kind === "grid" ? "" : side === 1 ? ", centre" : ", edge");
  function render() {
    const s = search;
    if (!s || drag) return;
    // In the order of the code, whichever worker was first.
    s.answers.sort((a, b) => a.length.order - b.length.order);
    const done = s.tried.size >= s.queue.length;
    s.used = new Map();
    s.ways = s.answers.flatMap((answer) => {
      const along = !answer.rotates && wayOf(answer, s.frame);
      return along ? [{ key: keyOf(answer.length), answer, along }] : [];
    });
    for (const string of s.strings) {
      for (const part of string.parts) {
        const { a, b, pair } = part;
        // A door width can answer before the window centre has been tried.
        // Don't offer that provisional edit for a gap between openings.
        const probing = a.item !== b.item && !done && !s.waiting && !s.extended;
        let driver = driverOf(s.answers, a, b, string.k, s.own, pair);
        if (
          probing &&
          driver &&
          !distanceOf(driver.answer.length, pair?.rule)
        ) {
          // Offer a confirmed, one-to-one named spacing immediately. Keep
          // looking for positions when the only candidate resizes a door.
          const { length } = driver.answer;
          if (
            pair?.rule ||
            driver.resize ||
            length.name !== length.statement?.name ||
            !matchesSpan(length, a, b) ||
            Math.abs(Math.abs(driver.grows) - 1) > 1e-6
          )
            driver = undefined;
          else driver.alternatives = [];
        }
        if (part.direct && !s.tried.has(part.direct.answer.length))
          driver = part.direct;
        if (driver) s.used.set(keyOf(driver.answer.length), driver.answer);
        part.driver = driver;
      }
    }
    // One that moves other things too is dragged only where a part shows it.
    s.ways = s.ways.filter(
      ({ key, answer }) => !answer.others.length || s.used.has(key),
    );
    for (const { key, answer } of s.ways) s.used.set(key, answer);
    if (s.used.size || done) prior = new Set(s.used.keys());
    const also = s.answers.filter(
      (a) => sets(a) && !s.used.has(keyOf(a.length)),
    );
    s.also = also.map(({ length, others }) => ({
      key: keyOf(length),
      length,
      text: length.name,
      title: about(length, others),
      go: () => goToLength(length),
    }));
    s.done = done;
    s.note = !done
      ? s.waiting
        ? `${s.tried.size} of ${s.queue.length} numbers tried`
        : `Finding inputs… ${s.tried.size} of ${s.queue.length}`
      : done && !s.used.size && !also.length
        ? "No length in your files sets it"
        : s.also.length > listed
          ? `and ${s.also.length - listed} more`
          : undefined;
    present();
  }
  // The number that is used in the text or on its card.
  function lit() {
    const { p, at } = where() ?? {};
    const here = ({ file, from, to }) =>
      file === p.active && from <= at && at <= to;
    if (at === undefined) return;
    for (const [key, { length }] of search.used) if (here(length)) return key;
    return search.also.find((a) => here(a.length))?.key;
  }
  const lengthAt = (key) =>
    search?.used.get(key)?.length ??
    search?.also.find((a) => a.key === key)?.length;
  const point = (key, scroll) =>
    pointed(
      lengthAt(key) ??
        search?.answers.find((a) => keyOf(a.length) === key)?.length,
      scroll,
    );
  const report = (calc, checked) =>
    describe?.(calc, checked ? search?.draft?.solved : undefined);
  // Shows the strings. `by` is how far the number in the hand has gone, in
  // metres: every mark goes with it as far as it is known to.
  function present({ by = 0, ...moving } = {}) {
    const s = search,
      frame = s.draft?.frame ?? s.frame;
    const world = (c) =>
      [0, 1, 2].map(
        (i) => c[0] * frame[0][i] + c[1] * frame[1][i] + c[2] * frame[2][i],
      );
    const strings = (s.draft?.strings ?? s.strings).map(
      ({ key, k, marks, parts, around: original, row }) => {
        const around = s.draft?.bounds.get(key) ?? original;
        const went = (m) => (by ? rate(drag.answer, m, k) * by : 0);
        const at = marks.map((m) => s.draft?.at(m, k) ?? m.at + went(m));
        const [i, j] = [0, 1, 2].filter((a) => a !== k);
        const lines = [];
        for (const u of [around.min[i], around.max[i]])
          for (const v of [around.min[j], around.max[j]]) {
            const zero = [];
            zero[k] = 0;
            zero[i] = u;
            zero[j] = v;
            lines.push(world(zero));
          }
        const half = [0, 1, 2].map((a) => (around.max[a] - around.min[a]) / 2);
        const centre = [0, 1, 2].map(
          (a) => (around.max[a] + around.min[a]) / 2,
        );
        half[k] = (Math.max(...at) - Math.min(...at)) / 2;
        centre[k] = (Math.max(...at) + Math.min(...at)) / 2;
        return {
          key,
          along: frame[k],
          lines,
          half,
          centre: world(centre),
          row,
          marks: marks.map((m, n) => ({
            id: m.from,
            at: at[n],
            name: nameOf(m),
          })),
          parts: parts.map((part, n) => {
            const { a, b, driver: primary, pair, limit } = part;
            const drivers = primary
              ? [primary, ...(primary.alternatives ?? [])]
              : [];
            const variants =
              drivers.length > 1
                ? drivers.map((candidate) => ({
                    key: keyOf(candidate.answer.length),
                    name: candidate.answer.length.name,
                    title: about(
                      candidate.answer.length,
                      candidate.answer.others,
                    ),
                    row: candidate.answer.length.row,
                    select: () => offer(candidate),
                  }))
                : undefined;
            function offer(driver) {
              const length = driver?.answer.length;
              const value = at[n + 1] - at[n];
              const current = () => s === search && usable() && !s.stale;
              return {
                key: `${key} ${a.id} ${b.id}`,
                text: inMm(value),
                variants,
                minimum: limit && {
                  mm: inMm(limit.distance),
                  projected: limit.projected,
                  axis: limit.axis.toUpperCase(),
                  line: limit.line,
                  first: limit.first,
                  second: limit.second,
                },
                step: driver
                  ? (input, count) => stepDimension(input, value, count)
                  : undefined,
                plan: driver
                  ? (input) => plan(s, a, b, k, driver, input, limit)
                  : undefined,
                explain:
                  !drag && !s.stale
                    ? (input) => {
                        const wanted =
                          input === undefined ? value : lengthOf(input, value);
                        if (
                          wanted === null ||
                          wanted < 0 ||
                          !Number.isFinite(wanted)
                        )
                          return;
                        const unchanged = inMm(wanted) === inMm(value);
                        // The field may have opened before the first worker
                        // replied. Use the actual preview or the confirmed
                        // movement of that same source for its explanation.
                        if (
                          driver?.declared &&
                          !unchanged &&
                          s.draft?.driver === driver &&
                          s.draft.wanted === wanted
                        ) {
                          const solved = s.draft.solved.find(
                            (c) => c.opening === pair.rule.centre_of,
                          );
                          if (solved) return solved;
                        }
                        const measured =
                          driver?.declared &&
                          part.driver?.answer.length === length
                            ? part.driver
                            : driver;
                        const breakdown = centreBreakdown(
                          pair,
                          measured,
                          k,
                          unchanged ? undefined : wanted,
                        );
                        if (breakdown) {
                          // One authored number can set several gaps on this
                          // string. Preview the whole edit before Enter.
                          if (!unchanged && measured && pair.rule) {
                            const by = (wanted - value) / measured.grows;
                            breakdown.related = parts.flatMap((other) => {
                              if (other.pair === pair || !other.pair?.rule)
                                return [];
                              const { answer } = measured;
                              const from = rate(answer, other.a, k),
                                to = rate(answer, other.b, k);
                              if (!from && !to) return [];
                              const grows = to - from;
                              const gap =
                                Math.abs(other.pair.distance) / 1000 +
                                by * grows;
                              const next = centreBreakdown(
                                other.pair,
                                { answer, grows },
                                k,
                                gap,
                                by,
                              );
                              return next?.binding ? [next] : [];
                            });
                          }
                          return breakdown;
                        }
                        if (!driver || unchanged) return;
                        const checked =
                          s.draft?.driver === driver &&
                          s.draft.wanted === wanted;
                        const change = checked
                          ? s.draft.source - length.si
                          : (wanted - value) / driver.grows;
                        return {
                          name: length.name,
                          result: length.si + change,
                          rows: [
                            ["Source value", length.si],
                            ["Change in source", change],
                          ],
                          note:
                            checked && s.draft.refined
                              ? `Line ${length.row} · checked against the new geometry`
                              : "Line " +
                                length.row +
                                " · +1 mm in source changes the measurement by " +
                                Number(driver.grows.toFixed(4)) +
                                " mm",
                        };
                      }
                    : undefined,
                lock:
                  pair && lock && !s.stale && !drag
                    ? {
                        locked: !!pair.rule,
                        from: pair.first.name + "." + pair.first.feature,
                        to: pair.second.name + "." + pair.second.feature,
                        line: pair.rule?.line,
                        run: () =>
                          current()
                            ? lock(pair)
                            : Promise.resolve(
                                "The measurement has changed. Select it again.",
                              ),
                      }
                    : undefined,
                number: length && keyOf(length),
                others: driver?.answer.others ?? [],
                title: driver
                  ? about(length, driver.answer.others) +
                    (driver.declared || driver.confirmed
                      ? " · checking what else moves"
                      : "")
                  : s.done
                    ? pair?.rule
                      ? `Held by the constraint on line ${pair.rule.line} · edit the rule in Code`
                      : "Worked out from other numbers"
                    : s.waiting
                      ? "Choose Check more to look for an editable number"
                      : "Looking for the number that sets this dimension…",
                fixed: !driver && s.done,
                ready: !!driver,
                pending: !!s.stale || !!drag?.done,
              };
            }
            return offer(primary);
          }),
        };
      },
    );
    view = {
      lit: lit(),
      point,
      describe: report,
      axes: frame,
      strings,
      ways: s.stale
        ? []
        : s.ways.map(({ key, along, answer }) => ({
            key,
            along,
            others: answer.others,
          })),
      also: s.also.slice(0, listed),
      note: s.note,
      more:
        s.waiting && !s.stale
          ? () => {
              if (search === s && s.waiting && usable()) return more();
            }
          : undefined,
      reset: moved.has(s.own.id)
        ? () => {
            moved.delete(s.own.id);
            again();
          }
        : undefined,
      preview: s.draft?.bytes,
      previewHeader: s.draft?.scene,
      drag: begin,
      targets: (key) => {
        const { k } = s.strings.find((x) => x.key === key);
        return targets(s.own, s.all, k, s.place).map((t) => ({
          id: t.item.id,
          side: t.side,
          at: t.at,
          name: nameOf(t),
        }));
      },
      put,
      turn,
      ...moving,
    };
    show({ handles: view });
  }
  // The strings have other ends. The numbers known to matter are tried first.
  function again() {
    if (fresh()) look();
  }
  // Moves the end `mark` of a string to an edge, a centre or a grid line. On
  // another end of the string, the two become one.
  function put(key, mark, target) {
    const { own } = search;
    const mine = moved.get(own.id) ?? {};
    const string = { ...mine[key], [mark]: target };
    if (!target || target.id + "@" + target.side === mark) delete string[mark];
    const ends = { ...mine, [key]: string };
    if (!Object.keys(string).length) delete ends[key];
    if (Object.keys(ends).length) moved.set(own.id, ends);
    else moved.delete(own.id);
    again();
  }
  // From one edge of the thing to its centre, and on to the other edge. Not to
  // one that the string goes through already.
  function turn(key, mark) {
    const { marks } = search.strings.find((x) => x.key === key) ?? {};
    const { item, side } = marks?.find((m) => m.from === mark) ?? {};
    if (!item || item.kind === "grid") return;
    const next = [(side + 1) % 3, (side + 2) % 3].find(
      (side) => !marks.some((m) => m.item === item && m.side === side),
    );
    if (next !== undefined) put(key, mark, { id: item.id, side: next });
  }

  // The file of a length in the editor. The cursor stays where it is, unless
  // the file had to be opened: then it goes to the number.
  function editorAt(length) {
    const { p, editor } = where();
    if (p.active !== length.file)
      mine(() =>
        goTo(length.file, length.row, length.column, undefined, false),
      );
    return editor;
  }
  function goToLength(length) {
    if (!fresh()) return;
    mine(() => goTo(length.file, length.row, length.column));
    const { from, to } = length;
    mine(() =>
      where().editor.dispatch({ selection: { anchor: from, head: to } }),
    );
  }
  const usable = () => fresh() && !search?.stale && !drag;

  // While the drawing worker validates the edit, let a search worker ask
  // the first question for the proposed text. Re-read the literal so that
  // changing the digit count, unit limits or sign cannot shift the probe.
  function prepareNext({ entry, sources }, { file, index, from, unit }) {
    if (model.p.products.length < large || probes.length < 2) return;
    const next = lengthsIn(file, sources[file])[index];
    if (!next || next.from !== from || next.unit !== unit) return;
    const tried = nudged(sources[file], next);
    if (!tried) return;
    const { text } = tried;
    const ask = async () =>
      probes[0]("probe", {
        entry,
        sources: { ...sources, [file]: text },
        original: sources,
      });
    return { file, text, request: ask().catch(() => undefined) };
  }

  // Keep an edit tied to the exact measurement and source number offered on
  // click, even if a worker later finds another candidate. A probe estimates a
  // local rate, it cannot guarantee that a larger edit has the same effect.
  function plan(s, a, b, k, driver, input, limit) {
    const stale =
      "The selection or source changed. Select the dimension again.";
    const current = () => search === s && usable();
    if (!current()) return { error: stale };
    const edit = dimensionEdit(input, b.at - a.at, driver);
    const { changes, file, wanted } = edit;
    if (file !== model.p.active) edit.external = true;
    if (limit && changes && wanted < limit.distance - 0.0000001)
      return {
        ...edit,
        suggestion: Number((limit.distance * 1000).toFixed(3)) + "mm",
        error: `Leave at least ${inMm(limit.distance)} mm between ${limit.first} and ${limit.second} (line ${limit.line}).`,
      };
    if (!changes) return edit;
    const { length } = driver.answer;
    let result;
    // A running WASM call is synchronous in its worker. If the user has
    // already typed two more values, only send the latest one after it.
    async function start() {
      s.latest = edit;
      if (s.checking) await s.checking;
      if (!current() || s.latest !== edit) return { error: stale };
      const pending = check();
      s.checking = pending;
      try {
        return await pending;
      } finally {
        if (s.checking === pending) s.checking = undefined;
      }
    }
    async function check(candidate = edit, attempt = 0, previous) {
      if (!current() || s.latest !== edit) return { error: stale };
      const { changes } = candidate;
      const sources = {
        ...model.sources,
        [file]: putDigits(model.sources[file], changes, changes.insert),
      };
      const project = { entry: model.p.file, sources };
      try {
        const drawing = trial(project);
        const proposed = prepareNext(project, length);
        const { bytes, products, scene } = await drawing;
        if (!current() || s.latest !== edit) return { error: stale };
        const base = measure(bytes, scene, { lazy: products.length >= large });
        const nextPick = selectionIn(products, base, picked);
        if (nextPick?.own.id !== s.own.id)
          return {
            error:
              "This edit removes the selected element. Choose another value.",
          };
        const { own, all: items, frame, place } = nextPick;
        const at = (m, k) => {
          const item = items.get(m.item.id);
          if (!item) return;
          return place.at({ item, side: m.side }, k);
        };
        const actual = at(b, k) - at(a, k);
        if (!Number.isFinite(actual)) {
          const reason = changedCount(a, b, s.all, items);
          return {
            error:
              (reason ? reason + " " : "") +
              "This edit removes a measured edge. Choose another value.",
          };
        }
        // The label rounds to half a millimetre, but the source keeps
        // tenths. Even a straight bay can pick up probe noise far from
        // the origin. Keep the closer verified edit if a retry is worse.
        const residual = Math.abs(actual - wanted);
        if (residual > 0.00005 && attempt < 2) {
          const retry = refineDimension(
            input,
            b.at - a.at,
            driver,
            candidate,
            actual,
            previous,
          );
          if (retry) {
            const next = check(retry.next, attempt + 1, retry.previous);
            if (residual > labelTolerance) return next;
            const refined = await next;
            if (!current()) return { error: stale };
            if (!refined.error && refined.residual < residual) return refined;
          }
        }
        if (residual > labelTolerance) {
          const reason = changedCount(a, b, s.all, items);
          const difference = `${Number((actual * 1000).toFixed(3))} mm instead of ${Number((wanted * 1000).toFixed(3))} mm.`;
          return {
            error: reason
              ? `${reason} The spacing becomes ${difference} Try a smaller change or adjust the count in Code.`
              : `Changing ${length.name} to ${candidate.after} gives ${difference} Try a smaller change or edit the source.`,
          };
        }
        const next = stringsOf(own, items, place, frame[2][2] > 0.999);
        clearanceStrings(
          next,
          own,
          items,
          frame,
          place,
          scene?.constraints ?? model.scene.constraints,
        );
        const bounds = new Map(next.map((x) => [x.key, x.around]));
        const draft = {
          bytes,
          scene,
          at,
          strings: s.strings.flatMap((string) =>
            previewRow(string, next, place, own, at, a, b),
          ),
          bounds,
          frame,
          driver,
          wanted,
          source: metres(changes.insert, length.unit),
          refined: attempt > 0,
          solved: solvedCentres(scene),
        };
        return {
          residual,
          after: candidate.after,
          preview() {
            if (!current()) return;
            s.draft = draft;
            present();
            return () => {
              if (s.draft !== draft) return;
              s.draft = undefined;
              if (current()) present();
            };
          },
          apply() {
            if (!current()) return stale;
            s.draft = undefined;
            editorAt(length).dispatch({
              changes,
              effects: EditorView.scrollIntoView(length.from, { y: "nearest" }),
              annotations: isolateHistory.of("full"),
              userEvent: "drag",
            });
            prior = new Set([keyOf(length)]);
            if (
              products.length >= large &&
              a.item === s.own &&
              b.item === s.own &&
              !length.constrained &&
              driver.grows === 1 &&
              length.si > 0 &&
              draft.source > 0 &&
              matchesSpan(length, a, b) &&
              Math.abs(actual - draft.source) < 0.00005 &&
              Math.abs(actual - (b.at - a.at) - (draft.source - length.si)) <
                0.00005
            )
              confirmed.set(base, {
                picked,
                k,
                a: a.id,
                b: b.id,
                key: keyOf(length),
                from: length.from,
                text: changes.insert + length.unit,
              });
            if (proposed && products.length >= large) ahead.set(base, proposed);
            build({ project, bytes, scene, base });
          },
        };
      } catch (e) {
        return {
          error: e.message || "The model couldn't be built with that value.",
        };
      }
    }
    // Enter can arrive while the preview is compiling. Share one check.
    return { ...edit, check: () => (result ??= start()) };
  }

  function begin(key) {
    const way = usable() && search.ways.find((w) => w.key === key);
    if (!way) return { to() {}, end() {} };
    const { answer, along } = way;
    const { length } = answer;
    const held = hold(editorAt(length), length.from, length.digits);
    run++; // The search goes on when the drag is over.
    drag = { key, answer, along, digits: length.digits };
    pointed(length, true);
    follow();
    return {
      to(far, coarse) {
        const step =
          metres(steps[length.unit], length.unit) * (coarse ? 10 : 1);
        const si = Math.round((length.si + far) / step) * step;
        drag.digits = written(si, length);
        held.put(drag.digits);
        follow();
      },
      end(cancelled) {
        held.end(cancelled);
        pointed();
        if (cancelled || drag.digits === length.digits) {
          drag = undefined;
          // A pause in the drag can have built another text.
          if (!fresh()) return edited();
          render();
          return more();
        }
        drag.done = true;
        settle();
      },
    };
  }
  // Draw the object and its dimensions where the number in the hand puts them.
  function follow() {
    const { key, answer, along, digits } = drag;
    const { length } = answer;
    const to = metres(digits, length.unit);
    const built = model.sources[length.file].slice(length.from);
    const drawn = metres(built.match(/^-?\d+(?:\.\d+)?/)[0], length.unit);
    const by = along.map((v) => v * (to - length.si));
    present({
      by: to - length.si,
      // The object may be out of sight until the model is built: a door in
      // a wall that has no hole for it yet. Its box is always seen.
      outline: cornersOf(search).map((corner) => add(corner, by)),
      shift: along.map((v) => v * (to - drawn)),
      held: key,
    });
  }
  // The corners of the box. Two that differ in one bit share an edge.
  function cornersOf({ own, frame, place }) {
    const { min, max } = place.box(own);
    return Array.from({ length: 8 }, (_, n) => {
      const c = [0, 1, 2].map((k) => ((n >> k) & 1 ? max[k] : min[k]));
      return [0, 1, 2].map(
        (i) => c[0] * frame[0][i] + c[1] * frame[1][i] + c[2] * frame[2][i],
      );
    });
  }
  // After a drag, wait for the model of the new text.
  function settle() {
    if (!fresh()) return follow();
    drag = undefined;
    look();
  }

  // The text has changed.
  function edited() {
    if (drag && !drag.done) return;
    run++;
    if (drag) return settle();
    const s = search;
    if (!s) return;
    if (!where()) return drop();
    if (s.draft) {
      s.draft = undefined;
      present();
    }
    // The same text as the model again, after an undo.
    if (fresh()) return look();
    const { sources } = where().p;
    const now = {};
    s.stale = true;
    // The numbers are the same ones if there are as many as before.
    for (const [key, answer] of s.used) {
      const { file, index, unit } = answer.length;
      now[file] ??= lengthsIn(file, sources[file] ?? "");
      const length = now[file][index];
      if (now[file].length === s.counts[file]?.length && length.unit === unit)
        s.used.set(key, { ...answer, length });
      else s.used.delete(key);
    }
    present();
  }

  return {
    use: (compilers) => (probes = compilers),
    // Prepare the first worker without generating the displayed geometry
    // a second time. A click can go straight to the same operation.
    async prepare() {
      if (picked || !fresh() || model.base || !probes?.length) return;
      await probes[0]("prepare", {
        entry: model.p.file,
        sources: model.sources,
      }).catch(() => undefined);
    },
    // A product was clicked, or nothing was.
    pick(product) {
      free = false;
      prior = new Set();
      // No trial geometry, highlights or inputs from the previous pick can
      // remain on screen, including during a pending source rebuild.
      if (picked) drop();
      if (!product) return;
      picked = product.guid;
      look();
    },
    // A model is in the view: `bytes` is the frame, made from `p.good`.
    drawn(p, bytes, scene, base) {
      model = { p, sources: p.good, bytes, scene, base, recent: new Map() };
      if (drag) return drag.done ? settle() : follow();
      look();
    },
    edited,
    // The cursor went somewhere.
    cursor() {
      if (!own) free = true;
    },
    // Another number is used in the text or on the cards.
    light() {
      if (!view || !search || lit() === view.lit) return;
      view = { ...view, lit: lit() };
      show({ handles: view });
    },
    // Whether the clicked object stays selected when the cursor's line makes
    // `made`. It gives way once the user goes to a line that makes another.
    keeps(made) {
      if (!picked) return false;
      if (!free || !made.length || made.includes(picked)) return true;
      drop();
      return false;
    },
    leave() {
      if (!picked) return false;
      drop();
      show({ selected: [] });
      return true;
    },
  };
}
