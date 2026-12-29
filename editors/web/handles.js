// The dimensions of the object that was clicked in the model. Finds the lengths
// of the code that set it, and writes what is typed or dragged into the text.
// How they are found: "Dimensions on the model" in docs/editor-tooling.md.
import { isolateHistory } from "@codemirror/commands";
import { EditorView } from "@codemirror/view";
import {
  asked,
  boxIn,
  elementOf,
  frameOf,
  landmarks,
  read,
} from "./drivers.js";
import { lengthsIn, metres, ordered, written } from "./lengths.js";
import { measure } from "./measure.js";
import { hold } from "./numbers.js";
import { steps } from "./snap.js";
import { typed } from "./typed.js";

const patience = 4000; // milliseconds of building for one object, then ask
const listed = 5; // names under "also set by"
const add = (a, b) => a.map((v, i) => v + b[i]);
const keyOf = ({ file, index }) => file + ":" + index;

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
    prior = new Set(), // the lengths that were dimensions last time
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
    // A product without a shape, such as a room, has nothing to measure.
    if (!base.has(picked)) {
      search = view = undefined;
      return show({ handles: undefined });
    }
    const parts = elementOf(p.products, picked).filter((g) => base.has(g));
    const guids = [picked, ...parts.filter((g) => g !== picked)];
    const frame = frameOf(base, guids);
    const first = (l) => (prior.has(keyOf(l)) ? 0 : 1);
    const queue = ordered(sources, [product.caller, product.source]).sort(
      (a, b) => first(a) - first(b),
    );
    queue.forEach((length, i) => (length.order = i));
    search = {
      guids,
      frame,
      box: boxIn(base, guids, frame),
      landmark: landmarks(base, guids),
      queue,
      counts: Object.groupBy(queue, (l) => l.file),
      tried: new Set(),
      // What was shown stays, faded, until the same lengths are measured again.
      kept: search?.guids[0] === picked ? queue.filter((l) => !first(l)) : [],
      answers: [],
      dims: [],
    };
    show({ selected: guids });
    render();
    await more(now);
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
        if (performance.now() > until) return void (s.waiting = true);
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
    if (now === run) render();
  }

  const titleOf = ({ length, others, along, lines }) =>
    [
      length.name + (/^line /.test(length.name) ? "" : ", line " + length.row),
      length.file !== model.p.file && length.file,
      others.length &&
        `changes ${others.length} other ${others.length > 1 ? "objects" : "object"} too`,
      along && !lines.length && "drag the object to change it",
    ]
      .filter(Boolean)
      .join(" · ");
  function render() {
    const s = search;
    if (!s || drag || s.kept.some((l) => !s.tried.has(l))) return;
    // In the order of the code, whichever worker was first.
    s.answers.sort((a, b) => a.length.order - b.length.order);
    const found = read(s.box, s.frame, s.answers, s.landmark);
    s.centre = found.centre;
    s.corners = found.corners;
    s.axes = found.axes;
    s.half = found.half;
    const all = [...found.dimensions, ...found.also];
    // Also those that are not drawn: a position can be dragged all the same.
    s.dims = all
      .filter((d) => d.lines.length || d.along)
      .map((d) => ({ ...d, key: keyOf(d.length) }));
    prior = new Set(found.dimensions.map((d) => keyOf(d.length)));
    s.also = found.also.map((d) => ({
      key: keyOf(d.length),
      length: d.length,
      text: d.length.name,
      title: titleOf(d),
      go: () => goToLength(d.length),
    }));
    const done = s.tried.size >= s.queue.length;
    s.note = s.waiting
      ? `${s.tried.size} of ${s.queue.length} numbers tried`
      : done && !all.length
        ? "No length in your files sets it"
        : s.also.length > listed
          ? `and ${s.also.length - listed} more`
          : undefined;
    present(s.dims);
  }
  // The dimension of the number that is used in the text or on its card.
  function lit() {
    const { p, at } = where() ?? {};
    const here = ({ length: { file, from, to } }) =>
      file === p.active && from <= at && at <= to;
    return at === undefined
      ? undefined
      : (search.dims.find(here) ?? search.also?.find(here))?.key;
  }
  function point(key, scroll) {
    const all = [...(search?.dims ?? []), ...(search?.also ?? [])];
    pointed(all.find((d) => d.key === key)?.length, scroll);
  }
  function present(dims, moving = {}) {
    const s = search;
    view = {
      lit: lit(),
      point,
      dimensions: dims.map((d) => ({
        key: d.key,
        text: d.text ?? d.length.text,
        title: titleOf(d),
        lines: d.lines,
        along: d.along,
        others: d.others,
        pending: d.pending,
      })),
      centre: s.centre,
      axes: s.axes,
      half: s.half,
      also: s.also.slice(0, listed),
      note: s.note,
      more: s.waiting && !s.stale ? () => more() : undefined,
      type,
      drag: begin,
      ...moving,
    };
    show({ handles: view });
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
  const usable = (key) =>
    fresh() && !search?.stale && search?.dims.find((d) => d.key === key);

  // What is wrong with the typed text, or nothing when it is written.
  function type(key, input) {
    const d = usable(key);
    if (!d) return "The text has changed. Try again.";
    const { length } = d;
    const { least, most, unit } = length;
    const digits = typed(input, { ...length, limits: { low: least } });
    if (digits === null)
      return "Type a length or a sum, such as 4.2m, +100mm or 8/3";
    if (Number(digits) < least || Number(digits) > most)
      return most === Infinity
        ? `Not under ${least}${unit}`
        : `Between ${least}${unit} and ${most}${unit}`;
    if (digits === length.digits) return;
    editorAt(length).dispatch({
      changes: { from: length.from, to: length.to, insert: digits },
      effects: EditorView.scrollIntoView(length.from, { y: "nearest" }),
      annotations: isolateHistory.of("full"),
      userEvent: "drag",
    });
    build();
  }

  function begin(key) {
    const d = usable(key);
    if (!d?.along) return { to() {}, end() {} };
    const { length } = d;
    const held = hold(editorAt(length), length.from, length.digits);
    run++; // The search goes on when the drag is over.
    drag = { d, digits: length.digits, dims: search.dims };
    pointed(length, true);
    follow();
    return {
      to(far, coarse) {
        const step =
          metres(steps[length.unit], length.unit) * (coarse ? 10 : 1);
        const si = Math.round((length.si + far) / step) * step;
        drag.digits = written(Math.max(0, si), length);
        held.put(drag.digits);
        follow();
      },
      end(cancelled) {
        held.end(cancelled);
        pointed();
        if (cancelled || drag.digits === length.digits) {
          drag = undefined;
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
    const { d, digits, dims, done } = drag;
    const { length, along } = d;
    const to = metres(digits, length.unit);
    const built = model.sources[length.file].slice(length.from);
    const drawn = metres(built.match(/^\d+(?:\.\d+)?/)[0], length.unit);
    const by = along.map((v) => v * (to - length.si));
    const moved = (line) => line.map((end) => add(end, by));
    present(
      dims.map((x) =>
        x !== d
          ? { ...x, lines: x.lines.map(moved), pending: true }
          : {
              ...x,
              text: digits + length.unit,
              pending: done,
              lines: x.lines.length
                ? x.lines.map(([from, end]) => [from, add(end, by)])
                : [moved([x.to, x.to])],
            },
      ),
      {
        centre: add(search.centre, by),
        // The object may be out of sight until the model is built: a door in
        // a wall that has no hole for it yet. Its box is always seen.
        outline: search.corners.map((corner) => add(corner, by)),
        shift: along.map((v) => v * (to - drawn)),
        held: d.key,
      },
    );
  }
  // After a drag, wait for the model of the new text.
  function settle() {
    if (!fresh()) return follow();
    drag = undefined;
    look();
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
    // The text has changed.
    edited() {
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
      s.dims = s.dims.flatMap((d) => {
        const { file, index, unit } = d.length;
        now[file] ??= lengthsIn(file, sources[file] ?? "");
        const length = now[file][index];
        return now[file].length === s.counts[file]?.length &&
          length.unit === unit
          ? [{ ...d, length, pending: true }]
          : [];
      });
      present(s.dims);
    },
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
