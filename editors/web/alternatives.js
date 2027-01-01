import { snapshot, applyOption } from "./options.js";
import { element } from "./dom.js";
import wider from "../../examples/alder/wider.option.json" with { type: "json" };
import compact from "../../examples/alder/compact.option.json" with { type: "json" };
import opening from "../../examples/reedbank/opening.option.json" with { type: "json" };
import expanded from "../../examples/reedbank/expanded.option.json" with { type: "json" };
import cutaway from "../../examples/reedbank/cutaway.option.json" with { type: "json" };

// Only run the second compilation when a comparison is visible. A pending
// answer is valid only for the same project, revision and baseline.
export function alternatives({
  button,
  show,
  current,
  compile,
  key,
  askText,
  note,
  edit,
  storageArea = localStorage,
}) {
  let open = false,
    generation = 0;
  const storage = (p) => "options " + key(p);
  const saved = (p) => JSON.parse(storageArea.getItem(storage(p)) ?? "[]");
  function choices(p) {
    const variants = [snapshot("On disk", p.file, p.was)];
    if (p.from === "examples" && p.entry === "alder/house.slopifc") {
      for (const example of [wider, compact])
        variants.push(
          snapshot(example.name, p.file, applyOption(p.was, example)),
        );
    }
    // Fit-out and cutaway choices compose. Apply only the settings in the
    // option files, just as the native CLI does, to preserve the user's brief.
    if (p.from === "examples" && p.entry === "reedbank/centre.slopifc")
      variants.push(opening, expanded, cutaway);
    if (p.previous) variants.push(p.previous);
    return variants;
  }
  function toggle() {
    open = !open;
    button.setAttribute("aria-pressed", String(open));
    if (open) return refresh();
    else {
      generation++;
      show({ options: undefined, impact: undefined });
    }
  }
  button.onclick = toggle;
  const fresh = (p) =>
    p.good &&
    !p.failure &&
    Object.keys(p.sources).every((f) => p.good[f] === p.sources[f]);
  const compare = async (p, from) =>
    JSON.parse(
      new TextDecoder().decode(
        await compile("impact", { entry: p.file, sources: p.good, from }),
      ),
    );
  async function refresh(pending = false) {
    if (!open) return;
    const p = current(),
      ticket = ++generation;
    const live = () => ticket === generation && p === current();
    const fail = (e) => {
      if (live()) note(e.message);
    };
    try {
      const fixed = choices(p),
        local = saved(p),
        all = fixed.concat(local);
      const index = Math.max(
        0,
        all.findIndex((o) => o.name === p.baseline),
      );
      const from = all[index];
      const ready = !pending && fresh(p);
      const add = async (option) => {
        if (!live() || !fresh(p))
          throw Error("Wait for the current model to build.");
        if (
          !option?.name?.trim() ||
          all.some((o) => o.name === option.name) ||
          option.name === "Previous edits"
        )
          throw Error("Choose an unused option name.");
        await compare(p, option);
        if (!live() || !fresh(p)) throw Error("The model changed. Try again.");
        const latest = saved(p);
        if (latest.some((o) => o.name === option.name))
          throw Error("That name is already in use.");
        storageArea.setItem(storage(p), JSON.stringify([...latest, option]));
        p.baseline = option.name;
        note();
        return refresh();
      };
      const options = {
        names: all.map((o) => o.name),
        selected: index,
        close: toggle,
        select(i) {
          p.baseline = all[i].name;
          return refresh();
        },
        save: ready
          ? () =>
              askText("Option name", "", "Save", (name) =>
                add(snapshot(name, p.file, p.good)),
              )
          : undefined,
        load() {
          const file = element("input", { type: "file", accept: ".json" });
          file.onchange = async () => {
            try {
              const input = file.files[0];
              if (!input) return;
              if (input.size > 1048576)
                throw Error("Options are limited to 1 MiB.");
              await add(JSON.parse(await input.text()));
            } catch (e) {
              fail(e);
            }
          };
          file.click();
        },
        remove:
          index < fixed.length
            ? undefined
            : () => {
                if (
                  !confirm(
                    "Delete the saved option “" +
                      from.name +
                      "” from this browser?",
                  )
                )
                  return;
                try {
                  storageArea.setItem(
                    storage(p),
                    JSON.stringify(
                      saved(p).filter((o) => o.name !== from.name),
                    ),
                  );
                  p.baseline = undefined;
                  refresh();
                } catch (e) {
                  fail(e);
                }
              },
        download() {
          const href = URL.createObjectURL(
            new Blob([JSON.stringify(from, null, 2) + "\n"], {
              type: "application/json",
            }),
          );
          element("a", { href, download: from.name + ".option.json" }).click();
          setTimeout(() => URL.revokeObjectURL(href), 30000);
        },
      };
      const notice = ready
        ? "Comparing…"
        : p.failure
          ? "Fix the model to compare options."
          : "Updating…";
      show({ impact: undefined, options: { ...options, notice } });
      if (!ready) return;
      try {
        const impact = await compare(p, from);
        if (!live() || !fresh(p)) return;
        const next = applyOption(p.good, from);
        if (Object.keys(next).some((f) => next[f] !== p.sources[f]))
          options.apply = () => {
            if (!live() || !fresh(p)) return;
            p.previous = snapshot("Previous edits", p.file, p.sources);
            p.baseline = p.previous.name;
            edit(p, next);
          };
        show({ options, impact });
      } catch (e) {
        if (live()) show({ options: { ...options, notice: e.message } });
      }
    } catch (e) {
      show({ impact: undefined, options: undefined });
      fail(e);
    }
  }
  return refresh;
}
