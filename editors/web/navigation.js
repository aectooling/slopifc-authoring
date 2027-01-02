// The navigation beside the text: your models, the examples by what they are,
// the libraries, and at its foot the files of the open model. Every entry is a
// link to an address such as #examples/alder/house.slopifc,lib/walls.slopifc.
// The page only follows its address, so the browser's Back works too.

import { element } from "./dom.js";
import { studies } from "./studies.js";

// The comma parts the two, so one in a name is written as %2C.
const part = (path) => encodeURI(path).replaceAll(",", "%2C");
export const linkTo = (key, file) =>
  "#" + part(key) + (file ? "," + part(file) : "");
export function placeIn(address) {
  try {
    const [, from, entry, file] =
      address.match(/^#(\w+)\/([^,]+\.slopifc)(?:,(.+))?$/) ?? [];
    if (!from) return null;
    return {
      from,
      entry: decodeURIComponent(entry),
      file: file && decodeURIComponent(file),
    };
  } catch {
    return null;
  }
}

// The browser may have no room left, which only costs this comfort.
export function remember(key, value) {
  try {
    localStorage.setItem(key, value);
  } catch {}
}

// Text to search in, without accents and capitals.
export const plain = (text) =>
  text.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();
export const finds = (query, text) =>
  plain(query)
    .split(/\s+/)
    .every((word) => text.includes(word));

// The examples as examples/library.json orders them: sections of groups, and
// for each example its disciplines.
export function shelvesOf(catalogue, examples) {
  const known = new Map(examples.map((e) => [e.entry, e]));
  return Object.entries(catalogue).map(([title, groups]) => ({
    title,
    groups: Object.entries(groups).map(([name, entries]) => ({
      name,
      items: Object.entries(entries)
        .filter(([path]) => known.has(path + ".slopifc"))
        .map(([path, tags]) => ({ ...known.get(path + ".slopifc"), tags })),
    })),
  }));
}

function markUnsaved(link, on) {
  link.classList.toggle("unsaved", on);
  link.ariaLabel = on ? link.firstChild.textContent + ", unsaved" : null;
}
const $ = (id) => document.getElementById(id);
const memory = "slopifc navigation";

// `unsaved` tells whether a model has unsaved text. `leave` puts the keyboard
// back in the text.
export function navigation({ unsaved, leave }) {
  const root = $("nav"),
    search = $("search"),
    discipline = $("discipline");
  const narrow = matchMedia("(max-width: 1099px)");
  // On a wide page it stays, unless `pinned` is off. `open` has the groups.
  const saved = { pinned: true, open: ["folder"] };
  try {
    Object.assign(saved, JSON.parse(localStorage.getItem(memory)));
  } catch {}
  const open = new Set(saved.open);
  const store = () =>
    remember(memory, JSON.stringify({ ...saved, open: [...open] }));
  let groups = [],
    files, // the group at the foot
    current, // the open model, see show
    drawer = false, // it lies over the page until something is picked
    keys = false; // the keyboard is in use here, not the mouse

  // ---- Where it is ----
  function lay() {
    const pinned = saved.pinned && !narrow.matches;
    if (pinned) drawer = false;
    root.hidden = !pinned && !drawer;
    $("scrim").hidden = !drawer;
    $("work").inert = drawer;
    root.classList.toggle("drawer", drawer);
    $("toggle").setAttribute("aria-expanded", !root.hidden);
  }
  function close() {
    drawer = false;
    lay();
  }
  function toggle() {
    if (drawer) drawer = false;
    else if (narrow.matches) return reveal();
    else saved.pinned = !saved.pinned;
    store();
    const held = root.contains(document.activeElement);
    lay();
    if (root.hidden && held) $("toggle").focus();
  }
  const appear = () => {
    drawer = root.hidden || drawer;
    lay();
  };
  function find() {
    appear();
    search.focus();
    search.select();
  }
  // Go to the open model in the list, or to its file at the foot.
  function reveal(inFiles) {
    appear();
    if (!search.value) openGroupOf(current?.key);
    const place = inFiles ? $("files") : $("shelves");
    (place.querySelector("[aria-current]") ?? search).focus();
  }

  // ---- What it lists ----
  function groupOf(name, items, id = name) {
    const rows = items.map(
      ({ key, file, title, small, about, tags, words }) => {
        const link = element(
          "a",
          { href: linkTo(key, file), title: about ?? "" },
          element("span", { textContent: title }),
        );
        if (small) link.append(element("small", { textContent: small }));
        if (about) link.append(element("p", { textContent: about }));
        const text = plain([title, small, about, words, tags].join(" "));
        return { key, file, tags, link, text, title: plain(title) };
      },
    );
    const list = element("ul", { ariaLabel: name });
    for (const row of rows) list.append(element("li", {}, row.link));
    const count = element("small");
    const button = element("button", {}, name, count);
    button.onclick = () => {
      if (!open.delete(id)) open.add(id);
      store();
      filter();
    };
    return { id, rows, list, count, button };
  }
  function fill({ folder, projects, examples, catalogue, library }) {
    const projectOf = (from, p, more) => ({
      ...p,
      ...more,
      key: from + "/" + p.entry,
    });
    const blank = groupOf("New", [
      { key: "new/untitled.slopifc", title: "New model" },
    ]);
    const mine = groupOf(
      folder?.split(/[\\/]/).filter(Boolean).at(-1) ?? "",
      projects.map((p) =>
        projectOf("folder", p, { small: p.entry.replace(/\.slopifc$/, "") }),
      ),
      "folder",
    );
    mine.button.title = folder ?? "";
    const catalogueShelves = shelvesOf(catalogue, examples);
    const featured = new Map();
    for (const shelf of catalogueShelves)
      for (const group of shelf.groups)
        group.items = group.items.filter((p) => {
          if (!studies.has(p.entry)) return true;
          featured.set(
            p.entry,
            projectOf("examples", p, {
              small: studies.get(p.entry).paper,
              words: [
                shelf.title,
                group.name,
                p.entry,
                "worked examples drawings PDF plan section",
              ].join(" "),
            }),
          );
          return false;
        });
    const guides = groupOf(
      "Worked examples",
      [...studies.keys()].map((k) => featured.get(k)).filter(Boolean),
    );
    guides.always = true;
    const shelves = catalogueShelves.map((shelf) => ({
      title: shelf.title,
      groups: shelf.groups.map(({ name, items }) =>
        groupOf(
          name,
          items.map((p) =>
            projectOf("examples", p, {
              words: [shelf.title, name, p.entry].join(" "),
            }),
          ),
        ),
      ),
    }));
    const standard = groupOf(
      "Standard library",
      Object.keys(library).map((file) => ({ file, title: file })),
    );
    const own = folder ? [blank, mine] : [blank];
    groups = [...own, guides, ...shelves.flatMap((s) => s.groups), standard];
    for (const { rows } of groups)
      for (const { key, link } of rows)
        if (key) markUnsaved(link, unsaved(key));

    const domOf = (g) => element("div", {}, g.button, g.list);
    $("shelves").replaceChildren(
      element("section", {}, blank.list, ...(folder ? [domOf(mine)] : [])),
      element(
        "section",
        { id: "worked" },
        element("h2", { textContent: "Worked examples" }),
        guides.list,
      ),
      ...shelves.map((s) =>
        element(
          "section",
          {},
          element("h2", { textContent: s.title }),
          ...s.groups.map(domOf),
        ),
      ),
      element("section", {}, domOf(standard)),
    );
    blank.always = true;
    const tags = groups.flatMap((g) =>
      g.rows.flatMap((r) => r.tags?.split(", ").filter(Boolean) ?? []),
    );
    const { value } = discipline;
    discipline.replaceChildren(
      element("option", { value: "", textContent: "All disciplines" }),
      ...[...new Set(tags)].sort().map((tag) =>
        element("option", {
          value: tag,
          textContent: tag[0].toUpperCase() + tag.slice(1),
        }),
      ),
    );
    discipline.value = value;
    const now = current;
    current = null;
    if (now) show(now);
    else filter();
  }

  // The open model: its key, the `file` in the editor, and all its `files` as
  // { file, title, small, unsaved }.
  function show(now) {
    if (JSON.stringify(now) === JSON.stringify(current)) return;
    const namesOf = (p) =>
      p?.key + p?.files.map((f) => f.file + (f.small ?? ""));
    const moved = current?.key !== now.key;
    if (namesOf(now) !== namesOf(current)) {
      files = groupOf(
        "Files",
        now.files.map((f) => ({ ...f, key: now.key })),
      );
      $("files").replaceChildren(
        element("h2", { textContent: "Files" }),
        files.list,
      );
    }
    current = now;
    now.files.forEach((f, i) => markUnsaved(files.rows[i].link, !!f.unsaved));
    const edited = now.files.some((f) => f.unsaved);
    for (const { rows } of [...groups, files])
      for (const { key, file, link } of rows) {
        if (file) link.href = linkTo(now.key, file);
        else if (key === now.key) markUnsaved(link, edited);
        const here = file ? file === now.file : key === now.key;
        if (here) link.setAttribute("aria-current", file ? "true" : "page");
        else link.removeAttribute("aria-current");
      }
    if (moved) openGroupOf(now.key);
    else filter();
  }
  function openGroupOf(key) {
    const row = (g) => g.rows.find((r) => r.key === key);
    const group = groups.find(row);
    if (group && !open.has(group.id)) {
      open.add(group.id);
      store();
    }
    filter();
    if (group) row(group).link.scrollIntoView({ block: "nearest" });
  }

  // ---- Search ----
  let best; // what Enter opens
  function filter() {
    const query = search.value.trim();
    const found = [];
    for (const g of files ? [...groups, files] : groups) {
      let shown = 0;
      for (const row of g.rows) {
        const fits =
          (!query || finds(query, row.text)) &&
          (row.tags === undefined || row.tags.includes(discipline.value));
        row.link.parentElement.hidden = !fits;
        if (fits) shown++;
        if (fits && g !== files) found.push(row);
      }
      const unfolded = !!query || g === files || g.always || open.has(g.id);
      g.list.hidden = !unfolded || !shown;
      g.button.hidden = !shown;
      g.button.setAttribute("aria-expanded", unfolded);
      g.count.textContent = shown;
    }
    for (const section of $("shelves").children)
      section.hidden = !section.querySelector("li:not([hidden])");
    $("files").hidden = !files || files.rows.length < 2 || files.list.hidden;
    root.classList.toggle("searching", !!query);
    best?.link.classList.remove("best");
    best = query
      ? (found.find((r) => r.title.includes(plain(query))) ?? found[0])
      : null;
    best?.link.classList.add("best");
    const n = query
      ? found.length
      : found.filter((r) => r.tags !== undefined).length;
    $("found").textContent = query
      ? n
        ? n + " found"
        : "Nothing found"
      : n + " examples";
  }
  search.oninput = discipline.onchange = () => {
    filter();
    $("shelves").scrollTo(0, 0);
  };

  // ---- Keyboard ----
  root.addEventListener("pointerdown", () => (keys = false));
  root.addEventListener("keydown", (e) => {
    keys = true;
    const at = e.target;
    if (at === discipline) return;
    const all = [
      search,
      ...root.querySelectorAll("#shelves button, #shelves a, #files a"),
    ].filter((dom) => dom.checkVisibility());
    const step = { ArrowDown: 1, ArrowUp: -1 }[e.key];
    const fold = { ArrowRight: "false", ArrowLeft: "true" }[e.key];
    if (step) all[all.indexOf(at) + step]?.focus();
    else if (e.key === "Escape" && search.value) {
      search.value = "";
      filter();
      search.focus();
    } else if (e.key === "Escape") {
      close();
      leave();
    } else if (at === search) {
      if (e.key !== "Enter" || !best) return;
      keys = false;
      // Following the current address won't fire hashchange.
      if (best.link.hash === location.hash) {
        close();
        leave();
      } else best.link.click();
    } else if (e.key === "Home") all[0].focus();
    else if (e.key === "End") all.at(-1).focus();
    else if (fold && at.getAttribute("aria-expanded") === fold) at.click();
    else if (e.key === "ArrowLeft" && at.matches("#shelves a"))
      at.closest("div")?.querySelector("button")?.focus();
    else return;
    e.preventDefault();
  });
  addEventListener("keydown", (e) => {
    if (!(e.ctrlKey || e.metaKey) || e.shiftKey || e.altKey) return;
    const act = { k: find, b: toggle }[e.key.toLowerCase()];
    if (!act) return;
    e.preventDefault();
    act();
  });
  narrow.addEventListener("change", lay);
  $("toggle").onclick = toggle;
  $("scrim").onclick = close;
  lay();
  return {
    fill,
    show,
    reveal,
    close,
    // Whether the keyboard stays here, to go from one model to the next.
    keeps: () => keys && !root.hidden && root.contains(document.activeElement),
  };
}
