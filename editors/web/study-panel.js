import { element } from "./dom.js";
import { applyOption } from "./options.js";
import { parameters } from "./parameters.js";
import { studyOf } from "./studies.js";
import { layoutSheet, reviewCuts, sheetsPDF, stocks } from "./draft-sheets.js";

const $ = (id) => document.getElementById(id);
const values = (source) =>
  new Map(
    parameters(source ?? "").map((r) => [
      r.name,
      "on" in r ? String(r.on) : r.digits + r.unit,
    ]),
  );
const matches = (active, option) =>
  option.parameters.every(({ name, value }) => active.get(name) === value);
const reference = [
  ["Full set · 41 pages", "RB-DC01-P03.pdf"],
  ["Architecture · 12", "RB-DC01-A-P03.pdf"],
  ["Structure · 8", "RB-DC01-S-P03.pdf"],
  ["MEP · 19", "RB-DC01-MEP-P03.pdf"],
  ["Sheet register", "register.csv"],
];

function preview({ w, h, paths, labels }) {
  const svg = (tag, attrs) => {
    const node = document.createElementNS("http://www.w3.org/2000/svg", tag);
    for (const [key, value] of Object.entries(attrs))
      node.setAttribute(key, value);
    return node;
  };
  const sheet = svg("svg", {
    viewBox: "0 0 " + w + " " + h,
    width: w,
    height: h,
  });
  sheet.style.setProperty("--ratio", w / h);
  for (const { d, weight, shade } of paths) {
    const g = Math.round(255 * shade);
    sheet.append(
      svg("path", {
        d,
        fill: "none",
        stroke: "rgb(" + g + " " + g + " " + g + ")",
        "stroke-width": weight,
      }),
    );
  }
  for (const { x, y, value, size, bold } of labels) {
    const text = svg("text", {
      x,
      y,
      "font-size": size,
      "font-weight": bold ? 700 : 400,
    });
    text.textContent = value;
    sheet.append(text);
  }
  return sheet;
}

export function studyPanel({ current, commit, edit, download, warn }) {
  const guide = $("study"),
    dialog = $("drawings"),
    open = $("study-open");
  const paper = $("drawing-paper"),
    orientation = $("drawing-orientation");
  const plot = $("drawing-plot"),
    pdf = $("drawing-pdf"),
    zoom = $("drawing-zoom");
  const list = $("drawing-list");
  let study,
    model,
    review,
    issued = false;
  paper.append(
    ...stocks.map((name) => element("option", { textContent: name })),
  );
  $("issue-links").append(
    ...reference.map(([label, name]) =>
      element(
        "a",
        { href: "/output/pdf/Reed-Bank-P03/" + name, download: name },
        label,
        element("span", { textContent: name.endsWith(".pdf") ? "PDF" : "CSV" }),
      ),
    ),
  );
  const ready = (p) =>
    model?.project === p &&
    model.sources === p.good &&
    !p.failure &&
    Object.keys(p.sources).every(
      (file) => p.sources[file] === model.sources[file],
    );

  function update() {
    const p = current(),
      next = studyOf(p);
    guide.hidden = !next;
    if (dialog.open && (!next || !ready(p) || review?.model !== model))
      dialog.close();
    if (next !== study) {
      study = next;
      if (!study) return;
      paper.value = study.paper;
      orientation.selectedIndex = 0;
      $("study-task").textContent = study.prompt;
      $("study-choices").replaceChildren(
        ...study.choices.map(([name, option, reverse]) =>
          element("button", {
            textContent: name,
            onclick() {
              if (!commit()) return;
              try {
                const project = current();
                let choice = option;
                if (
                  reverse &&
                  matches(values(project.sources[study.brief]), option)
                ) {
                  const original = values(project.was[study.brief]);
                  choice = {
                    parameters: option.parameters.map((r) => ({
                      ...r,
                      value: original.get(r.name),
                    })),
                  };
                }
                const changes = applyOption(project.sources, choice);
                edit(study.brief, changes[study.brief]);
              } catch (error) {
                warn(error.message);
              }
            },
          }),
        ),
      );
    }
    if (!study) return;
    const active = values(p.sources[study.brief]);
    study.choices.forEach(([name, option, reverse], i) => {
      const selected = matches(active, option);
      const button = $("study-choices").children[i];
      if (reverse) button.textContent = selected ? reverse : name;
      else button.setAttribute("aria-pressed", String(selected));
    });
    $("study-count").textContent = p.failure
      ? "Check model"
      : ready(p)
        ? model.summary
        : "Updating…";
    open.disabled = !ready(p);
  }
  $("study-brief").onclick = () => {
    if (commit()) edit(study.brief);
  };

  function zoomTo(on) {
    plot.classList.toggle("enlarged", on);
    zoom.setAttribute("aria-pressed", String(on));
    zoom.textContent = on ? "Fit sheet" : "Zoom in";
    plot.scrollTo(0, 0);
  }
  zoom.onclick = () => zoomTo(!plot.classList.contains("enlarged"));
  function select(index) {
    review.index = index;
    const sheet = review.sheets[index];
    [...list.children].forEach((el, i) =>
      el.setAttribute("aria-pressed", String(index === i)),
    );
    plot.replaceChildren(preview(sheet));
    $("drawing-scale").textContent =
      paper.value +
      "   /   " +
      sheet.w +
      " × " +
      sheet.h +
      " mm   /   1:" +
      sheet.scale;
    zoomTo(false);
  }
  function layout() {
    review.sheets = review.cuts.map((cut) =>
      layoutSheet(
        cut,
        study,
        model.summary,
        paper.value,
        orientation.value === "Portrait",
      ),
    );
    select(review.index);
  }
  paper.onchange = orientation.onchange = layout;

  open.onclick = () => {
    if (!commit() || !ready(current())) return;
    const cuts = reviewCuts(model.scene, study);
    if (!cuts.length)
      return warn(
        "The example cuts miss this model. Check its position and levels.",
      );
    review = { cuts, index: 0, model };
    $("drawing-title").textContent = study.title;
    $("issued").hidden = !issued || study.code !== "RB-DC01";
    list.replaceChildren(
      ...cuts.map((cut, i) =>
        element(
          "button",
          { onclick: () => select(i) },
          element("span", { textContent: cut.number }),
          cut.title,
        ),
      ),
    );
    pdf.textContent =
      "Download " +
      cuts.length +
      (cuts.length === 1 ? " sheet" : " sheets") +
      " · PDF";
    pdf.disabled = false;
    $("drawing-note").textContent =
      "Cuts from the current model. Print at 100% for review only.";
    layout();
    dialog.showModal();
  };
  $("drawing-close").onclick = () => dialog.close();
  dialog.addEventListener("keydown", (event) => event.stopPropagation());
  dialog.onclose = () => {
    plot.replaceChildren();
    review = undefined;
  };
  for (const format of ["bundle", "source"])
    $("drawing-" + format).onclick = () => {
      dialog.close();
      download(format);
    };
  pdf.onclick = async () => {
    const snapshot = review;
    pdf.disabled = true;
    try {
      const data = await sheetsPDF(snapshot.sheets, study.title);
      if (review !== snapshot || !dialog.open || !ready(current())) return;
      const href = URL.createObjectURL(
        new Blob([data], { type: "application/pdf" }),
      );
      element("a", {
        href,
        download: study.code + ".draft.drawings.pdf",
      }).click();
      setTimeout(() => URL.revokeObjectURL(href), 30000);
    } catch (error) {
      if (review === snapshot) $("drawing-note").textContent = error.message;
    } finally {
      if (review === snapshot) pdf.disabled = false;
    }
  };
  return {
    update,
    issued(value) {
      issued = value;
    },
    drawn(project, scene) {
      const selected = studyOf(project);
      model = selected && {
        project,
        scene,
        sources: project.good,
        summary: selected.summary?.(scene) ?? scene.rooms.length + " rooms",
      };
      update();
    },
  };
}
