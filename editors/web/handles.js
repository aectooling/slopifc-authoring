// The dimensions of the object that was clicked in the model. Finds the lengths
// of the code that set it, and writes what is typed or dragged into the text.
// How they are found: "Dimensions on the model" in docs/editor-tooling.md.
import { isolateHistory } from "@codemirror/commands";
import { EditorView } from "@codemirror/view";
import { asked, elementOf, frameOf, sets, wayOf } from "./drivers.js";
import { lengthsIn, metres, ordered, written } from "./lengths.js";
import { measure } from "./measure.js";
import { hold } from "./numbers.js";
import { steps } from "./snap.js";
import {
  driverOf,
  itemsOf,
  leading,
  placing,
  rate,
  sorted,
  stringsOf,
  targets,
} from "./spans.js";
import { typed } from "./typed.js";

const patience = 4000; // milliseconds of building for one object, then ask
const listed = 5; // names under "also set by"
const add = (a, b) => a.map((v, i) => v + b[i]);
const keyOf = ({ file, index }) => file + ":" + index;
// As on a drawing: in millimetres without a unit, to half of one.
const inMm = (m) => String(Math.round(m * 2000) / 2);
// What was typed for a part, in metres. 4.2 is metres, 4200 and 90 are not, nor
// is 9.5 for a part of a few centimetres.
function lengthOf(text, now) {
  text = text.trim();
  if (now >= 0.1 && /^\d{0,2}[.,]\d+$/.test(text)) text += "m";
  const digits = inMm(now);
  const read = typed(text, { digits, value: Number(digits), unit: "mm" });
  return read === null ? null : Number(read) / 1000;
}

// `show` sets what the view shows. `where` gives the project in the editor and
// the editor, or nothing while another project is in the view. `goTo` opens a
// file, `build` builds the text now, `rest` shows what the cursor's line makes.
// `pointed` marks a length in the text, or none, as its dimension is used.
export function handling({ show, where, goTo, build, rest, pointed }) {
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
    picked = search = drag = view = undefined;
    run++;
    pointed();
    show({ handles: undefined });
  }

  async function look() {
    const now = ++run;
    if (!picked || !fresh()) return;
    const { p, sources } = model;
    const product = p.products.find((x) => x.guid === picked);
    if (!product) {
      drop();
      show({ selected: [] });
      return rest();
    }
    // The selection is drawn first. Measuring a large model takes a moment.
    await new Promise((drawn) => setTimeout(drawn));
    if (now !== run) return;
    model.base ??= measure(model.bytes);
    const { base } = model;
    // An aggregate without its own mesh has nothing to measure.
    if (!base.has(picked)) {
      search = view = undefined;
      return show({ handles: undefined });
    }
    // Rooms and building elements share a preview, but are drawn separately.
    const { room } = base.get(picked);
    const parts = elementOf(p.products, picked).filter(
      (g) => base.get(g)?.room === room,
    );
    const guids = [picked, ...parts.filter((g) => g !== picked)];
    const items = itemsOf(p.products, base, room);
    const mine = [...items.values()].find((i) => i.guids.includes(picked));
    const own = { ...mine, guids };
    items.set(own.id, own);
    const frame = frameOf(base, leading(own, items).guids);
    const place = placing(base, frame);
    const first = (l) => (prior.has(keyOf(l)) ? 0 : 1);
    const queue = ordered(sources, [product.caller, product.source]).sort(
      (a, b) => first(a) - first(b),
    );
    queue.forEach((length, i) => (length.order = i));
    search = {
      own,
      guids,
      frame,
      place,
      all: items,
      queue,
      counts: Object.groupBy(queue, (l) => l.file),
      tried: new Set(),
      answers: [],
      used: new Map(), // the lengths that can be changed here, by key
      also: [],
    };
    lay();
    show({ selected: guids });
    render();
    await more(now);
  }
  // The strings through the marks they have by default, or where the user has
  // put them.
  function lay() {
    const s = search,
      { own, all, place, frame } = s;
    const mine = moved.get(own.id) ?? {};
    s.strings = stringsOf(own, all, place, frame[2][2] > 0.999)
      .map((string) => {
        const marks = sorted(string.marks, string.k, place, own);
        const put = mine[string.key] ?? {};
        const now = marks.flatMap((m) => {
          if (!(m.id in put)) return [{ ...m, from: m.id }];
          const item = all.get(put[m.id]?.id);
          return item ? [{ item, side: put[m.id].side, from: m.id }] : [];
        });
        return { ...string, marks: sorted(now, string.k, place, own) };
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
      { p, sources, base } = model;
    const until = performance.now() + patience;
    const todo = s.queue.filter((l) => !s.tried.has(l));
    s.waiting = false;
    const work = async (probe) => {
      while (todo.length) {
        if (performance.now() > until) return;
        const length = todo.shift();
        const build = (text) =>
          probe("measure", { entry: p.file, sources: text });
        const found = await asked(build, base, sources, s, length);
        if (now !== run) return;
        s.tried.add(length);
        if (found) s.answers.push(found);
        render();
      }
    };
    await Promise.all(probes.map(work));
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
      const along = wayOf(answer, s.frame);
      return along ? [{ key: keyOf(answer.length), answer, along }] : [];
    });
    for (const string of s.strings) {
      string.parts = string.marks.slice(1).map((b, i) => {
        const a = string.marks[i];
        const driver = driverOf(s.answers, a, b, string.k, s.own);
        if (driver) s.used.set(keyOf(driver.answer.length), driver.answer);
        return { a, b, driver };
      });
    }
    // One that moves other things too is dragged only where a part shows it.
    s.ways = s.ways.filter(
      ({ key, answer }) => !answer.others.length || s.used.has(key),
    );
    for (const { key, answer } of s.ways) s.used.set(key, answer);
    if (done) prior = new Set(s.used.keys());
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
    s.note = s.waiting
      ? `${s.tried.size} of ${s.queue.length} numbers tried`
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
  const point = (key, scroll) => pointed(lengthAt(key), scroll);
  // Shows the strings. `by` is how far the number in the hand has gone, in
  // metres: every mark goes with it as far as it is known to.
  function present({ by = 0, ...moving } = {}) {
    const s = search,
      { frame } = s;
    const world = (c) =>
      [0, 1, 2].map(
        (i) => c[0] * frame[0][i] + c[1] * frame[1][i] + c[2] * frame[2][i],
      );
    const strings = s.strings.map(({ key, k, marks, parts, around, row }) => {
      const went = (m) => (by ? rate(drag.answer, m, k) * by : 0);
      const at = marks.map((m) => m.at + went(m));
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
      const centre = [0, 1, 2].map((a) => (around.max[a] + around.min[a]) / 2);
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
        parts: parts.map(({ a, b, driver }, n) => {
          const length = driver?.answer.length;
          return {
            key: `${key} ${a.id} ${b.id}`,
            text: inMm(at[n + 1] - at[n]),
            number: length && keyOf(length),
            others: driver?.answer.others ?? [],
            title: driver
              ? about(length, driver.answer.others)
              : s.done
                ? "Worked out from other numbers"
                : "",
            fixed: !driver && s.done,
            ready: !!driver,
            pending: !!s.stale || !!drag?.done,
          };
        }),
      };
    });
    view = {
      lit: lit(),
      point,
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
      more: s.waiting && !s.stale ? () => more() : undefined,
      reset: moved.has(s.own.id)
        ? () => {
            moved.delete(s.own.id);
            again();
          }
        : undefined,
      type,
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
      mine(() => goTo(length.file, length.row, length.column));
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

  // What is wrong with what was typed for a part of a string, or nothing when
  // the number behind it is written. `number` is the one that was offered: by
  // now another can have been found that fits better.
  function type(key, input, number) {
    const part = search?.strings
      .flatMap((x) =>
        x.parts.map((part) => ({ ...part, string: x.key, k: x.k })),
      )
      .find(({ a, b, string }) => key === `${string} ${a.id} ${b.id}`);
    const { a, b, k } = part ?? {};
    const offered = search?.answers.filter((x) => keyOf(x.length) === number);
    const driver = part && driverOf(offered, a, b, k, search.own);
    if (!usable() || !driver) return "The text has changed. Try again.";
    const { length } = driver.answer;
    const now = b.at - a.at;
    const wanted = lengthOf(input, now);
    if (wanted === null || wanted < 0)
      return "Type a length or a sum, such as 4200, 4.2m, +100 or 8m/3";
    if (inMm(wanted) === inMm(now)) return;
    // The number changes by as much as the part has to, at its own rate.
    const si = length.si + (wanted - now) / driver.grows;
    const { least, most, unit } = length;
    const value = si / metres("1", unit);
    if (value < least - 1e-6 || value > most + 1e-6)
      return `${length.name} would be ${written(si, { unit, least: -Infinity, most: Infinity })}${unit}, ${
        value < least ? `under ${least}` : `over ${most}`
      }${unit}`;
    editorAt(length).dispatch({
      changes: {
        from: length.from,
        to: length.to,
        insert: written(si, length),
      },
      effects: EditorView.scrollIntoView(length.from, { y: "nearest" }),
      annotations: isolateHistory.of("full"),
      userEvent: "drag",
    });
    build();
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
    // A product was clicked, or nothing was.
    pick(product) {
      free = false;
      prior = new Set();
      if (!product) return picked && drop();
      picked = product.guid;
      drag = search = undefined;
      look();
    },
    // A model is in the view: `bytes` is the frame, made from `p.good`.
    drawn(p, bytes) {
      model = { p, sources: p.good, bytes };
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
