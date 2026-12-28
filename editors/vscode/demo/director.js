// The film and interactive replay use the same timed sequence. The worker's
// binary frames and real source locations are embedded by build.cjs.
const $ = (id) => document.getElementById(id);
const film = location.hash === "#film";
if (film) $("stage").classList.add("film");
function resize() {
  const wide = innerWidth / innerHeight > 1.22;
  $("stage").classList.toggle("wide", wide);
  const w = wide ? 1220 : 540,
    h = wide ? 640 : 960;
  const scale = Math.min(innerWidth / w, innerHeight / h);
  Object.assign($("stage").style, {
    transform: "scale(" + scale + ")",
    left: (innerWidth - w * scale) / 2 + "px",
    top: (innerHeight - h * scale) / 2 + "px",
  });
}
resize();
window.addEventListener("resize", resize);
const cuts = [0, 4, 9, 14, 19, 25, 30, 34, 39];
const duration = cuts.at(-1);
let current = "",
  revision = 0,
  playing = !film,
  clock = 0,
  ready = false,
  selectedSource = null,
  lastDraw = null;
const cameraView = (a, e, d, x = 7, y = 4, z = 4.5) => {
  const rig = window.poseControl;
  if (!rig) return;
  const { control, camera, invalidate } = rig;
  control.target.set(x, y, z);
  camera.position.set(
    x + d * Math.sin(a) * Math.cos(e),
    y - d * Math.cos(a) * Math.cos(e),
    z + d * Math.sin(e),
  );
  control.update();
  camera.updateMatrixWorld();
  invalidate();
};
function host(m) {
  window.dispatchEvent(new MessageEvent("message", { data: m }));
}
function loadFrame(key) {
  if (current === key) return;
  if (key === "error" && current !== "colour") {
    loadFrame("colour");
  }
  current = key;
  if (key === "error") {
    host({ type: "error", revision: ++revision, message: tape.message });
    return;
  }
  const s = atob(tape.runs[key].bytes),
    u = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) u[i] = s.charCodeAt(i);
  host({ type: "scene", revision: ++revision, data: u.buffer });
}
function escapeText(s) {
  return s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;");
}
function syntax(line, highlight) {
  const s = escapeText(line.trimEnd());
  const part = (v) =>
    v.replace(
      /"[^"]*"|\b[\d.]+(?:deg|mm|m)?\b|:\w+|\b\w+(?=\()/g,
      (t) =>
        '<span class="' +
        (t[0] === '"'
          ? "str"
          : t[0] === ":"
            ? "sym"
            : /^\d/.test(t)
              ? "num"
              : "fn") +
        '">' +
        t +
        "</span>",
    );
  const i = highlight ? s.indexOf(highlight) : -1;
  return i < 0
    ? part(s)
    : part(s.slice(0, i)) +
        "<mark>" +
        escapeText(highlight) +
        "</mark>" +
        part(s.slice(i + highlight.length));
}
let codeKey = "";
function code(file, rows, hit, highlight = "", dirty = false, bad = false) {
  const hash = JSON.stringify([file, rows, hit, highlight, dirty, bad]);
  if (hash === codeKey) return;
  codeKey = hash;
  $("file").textContent = file;
  $("file").className = dirty ? "dirty" : "";
  $("rows").innerHTML = rows
    .map(
      ([n, line], i) =>
        '<div class="row ' +
        (i === hit ? (bad ? "bad" : "hit") : "") +
        '"><span class="line">' +
        n +
        '</span><span style="font-size:' +
        Math.min(
          18,
          Math.floor(700 / Math.max(1, line.length + (highlight ? 1 : 0))),
        ) +
        'px">' +
        syntax(line, i === hit ? highlight : null) +
        "</span></div>",
    )
    .join("");
}
function from(lines, start) {
  return lines.map((line, i) => [i + start, line]);
}
function chapter(i, topic, title, subtitle) {
  $("index").textContent = "0" + (i + 1) + " / 08   ·   " + topic;
  $("title").textContent = title;
  $("subtitle").textContent = subtitle;
}
function sourceView(location) {
  const name = location.file.split("/").slice(-2).join("/");
  code(
    name,
    from(location.lines, location.start),
    location.line - location.start,
    "",
    false,
  );
}
function receive(m) {
  if (m.type === "ready") {
    ready = true;
    loadFrame("original");
  }
  if (m.type === "rendered") lastDraw = m;
  if (m.type === "source" && m.revision === revision) {
    const location = tape.runs[current]?.sources[m.guid];
    if (location) {
      selectedSource = location;
      sourceView(location);
      if (!film && !playing) {
        $("title").textContent = "Source line " + location.line;
        $("subtitle").textContent = location.file;
      }
    }
  }
}
window.acquireVsCodeApi = () => ({ postMessage: receive });
const smooth = (f) => {
  f = Math.max(0, Math.min(f, 1));
  return f * f * (3 - 2 * f);
};
const lerp = (a, b, t) => a + (b - a) * smooth(t);
function positionCursor(x, y, show) {
  const c = $("cursor");
  c.hidden = !show;
  c.style.left = x + "px";
  c.style.top = y + "px";
}
function zoomPoint() {
  const { camera, gl } = window.poseControl;
  const point = camera.position.clone().set(2.3, 0, 1.46).project(camera);
  return [
    ((point.x + 1) * gl.domElement.clientWidth) / 2,
    46 + ((1 - point.y) * gl.domElement.clientHeight) / 2,
  ];
}
function pick(x, y) {
  const canvas = window.poseControl.gl.domElement;
  const rect = $("screen").getBoundingClientRect(),
    k = rect.width / $("screen").offsetWidth;
  const init = {
    clientX: rect.left + x * k,
    clientY: rect.top + y * k,
    button: 0,
    bubbles: true,
    pointerId: 1,
    pointerType: "mouse",
    isPrimary: true,
  };
  for (const name of ["pointerdown", "pointerup", "click"]) {
    canvas.dispatchEvent(new PointerEvent(name, init));
  }
}
let picked = false,
  jumped = false;
function timeline(t) {
  clock = t;
  const i = cuts.findLastIndex((v, j) => j < 8 && v <= t);
  const s = t - cuts[i];
  for (const [j, button] of Array.from($("progress").children).entries()) {
    button.firstChild.style.width =
      Math.max(0, Math.min(1, (t - cuts[j]) / (cuts[j + 1] - cuts[j]))) * 100 +
      "%";
  }
  if (tape.examples) return showExamples(i, s);
  let pose = [0.37, 0.26, 30, 7, 4, 3.6];
  const datum = (value, error = false) =>
    code(
      "lib/datums.slopifc",
      from(
        tape.lines.datum.map((v) => v.replace("2.7m", value)),
        4,
      ),
      0,
      value,
      value !== "2.7m",
      error,
    );
  positionCursor(0, 0, false);
  if (i !== 4) {
    picked = false;
    jumped = false;
    selectedSource = null;
  }
  if (i === 0) {
    loadFrame("original");
    pose = [
      lerp(0.75, 0.37, s / 4),
      lerp(0.43, 0.26, s / 4),
      lerp(37, 30, s / 4),
      7,
      4,
      3.6,
    ];
    chapter(
      i,
      "Alder Lane",
      "A house from source",
      "Watch one line of code change both storeys of this IFC model.",
    );
    datum("2.7m");
  } else if (i === 1) {
    const after = s >= 1.6;
    loadFrame(after ? "height" : "original");
    chapter(
      i,
      "Shared dimensions",
      "Raise both storeys",
      after
        ? "The roof rises by 1 metre. The camera stays in place."
        : "Change one shared height from 2.7 m to 3.2 m.",
    );
    datum(s >= 1.2 ? "3.2m" : "2.7m");
  } else if (i === 2) {
    const after = s >= 1.6;
    loadFrame(after ? "colour" : "height");
    pose = [lerp(0.37, -0.22, (s - 1.7) / 3.3), 0.26, 30, 7, 4, 3.6];
    chapter(
      i,
      "Material library",
      "Change the brick colour",
      after
        ? "Every wall using this finish updates from the same material definition."
        : "Switch the facing brick from red to sand in the unsaved catalogue.",
    );
    const rgb = s >= 1.2 ? "232, 205, 154" : "161, 74, 54";
    const b = tape.lines.brick;
    code(
      "lib/materials.slopifc",
      [
        [
          6,
          b[5]
            .split(",")[0]
            .replace("Brick red", s >= 1.2 ? "Sand brick" : "Brick red") +
            ", …)",
        ],
        [7, b[6]],
        [9, b[8].replace("161, 74, 54", rgb)],
      ],
      2,
      rgb,
      s >= 1.2,
    );
  } else if (i === 3) {
    pose = [-0.22, 0.26, 30, 7, 4, 3.6];
    const bad = s < 3.2;
    loadFrame(bad ? "error" : "colour");
    chapter(
      i,
      "Dimensional checks",
      bad ? "Catch a wrong unit" : "Back to a valid model",
      bad
        ? "A storey needs a length. The last valid view stays visible while you fix the error."
        : "Restoring metres clears the error and resumes live preview.",
    );
    datum(bad ? "3.2deg" : "3.2m", bad);
  } else if (i === 4) {
    loadFrame("colour");
    const f = smooth(s / 1.45);
    pose = [
      -0.22 + 0.81 * f,
      0.26 - 0.09 * f,
      30 - 17 * f,
      7 - 6.3 * f,
      4 - 3.7 * f,
      3.6 - 1.25 * f,
    ];
    chapter(
      i,
      "Product inspection",
      s < 3.5 ? "Pick a window" : "Jump to its source",
      s < 3.5
        ? "W01 carries its IFC identity, dimensions and material colour."
        : "The window links back to its opening in the ground-floor schedule.",
    );
    if (!selectedSource) datum("3.2m");
    else sourceView(selectedSource);
  } else if (i === 5) {
    loadFrame("brace");
    pose = [
      lerp(-0.47, -1.25, s / 5),
      lerp(0.29, 0.69, s / 5),
      9.5,
      1.45,
      1,
      2.05,
    ];
    chapter(
      i,
      "Local coordinates",
      "Sweep a steel section",
      "One L profile follows two sloping braces and a horizontal return.",
    );
    const b = tape.lines.brace;
    code(
      "components/slanted.slopifc",
      [
        [7, b[6]],
        [9, b[8]],
        [11, b[10]],
      ],
      1,
      "sweep",
    );
  } else if (i === 6) {
    loadFrame("bend");
    pose = [
      lerp(-1.19, -0.28, s / 4),
      lerp(0.39, 1.07, s / 4),
      2.29,
      0.55,
      0.55,
      0,
    ];
    chapter(
      i,
      "Circular sweep",
      "Follow a quarter turn",
      "The preview uses a mesh. The IFC stores the bend as an exact revolution.",
    );
    const [a, b] = tape.lines.bend;
    code(
      "components/bend.slopifc",
      [
        [1, a],
        [2, b.split(" |>")[0]],
        ["", "  |>" + b.split("|>")[1]],
      ],
      2,
      "sweep",
    );
  } else {
    loadFrame("colour");
    pose = [
      lerp(-0.43, 0.53, s / 5),
      lerp(0.28, 0.43, s / 5),
      lerp(31, 37, s / 5),
      7,
      4,
      3.6,
    ];
    chapter(
      i,
      "Explicit export",
      "Save the IFC model",
      "All " +
        tape.runs.colour.ids.length +
        " visible products keep their GlobalIds in the exported IFC.",
    );
    code(
      "alder / export",
      [
        ["✓", "model.ifc       " + tape.exported + " IFC products"],
        ["✓", "plan.json       Resolved design"],
        ["✓", "manifest.json   IDs and hashes"],
      ],
      0,
      "model.ifc",
    );
  }
  cameraView(...pose);
  if (i === 4 && s > 1.5 && window.poseControl) {
    const [x, y] = zoomPoint();
    positionCursor(x, y, (playing || film) && s < 2.55);
    if (s >= 2 && !picked) {
      picked = true;
      pick(x, y);
    }
    if (s >= 3.55 && !jumped) {
      const action = $("root").querySelector("aside button:not(.close)");
      if (action) {
        jumped = true;
        action.click();
      }
    }
  }
}
let start = 0;
function pause() {
  playing = false;
  $("cursor").hidden = true;
  $("toggle").textContent = clock >= duration ? "Replay" : "Play";
}
function play() {
  if (clock >= duration) clock = 0;
  playing = true;
  start = performance.now() - clock * 1000;
  $("toggle").textContent = "Pause";
}
function jump(j) {
  pause();
  picked = jumped = false;
  selectedSource = null;
  $("root").querySelector("aside button.close")?.click();
  const i = Math.max(0, Math.min(7, j));
  timeline(cuts[i] + (i === 4 ? 1.55 : 2.25));
  requestAnimationFrame(() => requestAnimationFrame(() => timeline(clock)));
}
for (let i = 0; i < 8; i++) {
  const b = document.createElement("button");
  b.setAttribute("aria-label", "Chapter " + (i + 1));
  b.append(document.createElement("div"));
  b.onclick = () => jump(i);
  $("progress").append(b);
}
$("prev").onclick = () => jump(cuts.findLastIndex((t) => t <= clock) - 1);
$("next").onclick = () => jump(cuts.findLastIndex((t) => t <= clock) + 1);
$("toggle").onclick = () => (playing ? pause() : play());
$("screen").addEventListener(
  "pointerdown",
  (e) => {
    if (e.isTrusted && !film) pause();
  },
  true,
);
$("screen").addEventListener(
  "wheel",
  () => {
    if (!film) pause();
  },
  { passive: true },
);
window.demo = {
  timeline,
  get status() {
    return {
      ready,
      revision,
      current,
      lastDraw,
      selectedSource,
      clock,
      playing,
      name: document.querySelector("aside strong")?.textContent,
      mark: document.querySelector("header span")?.textContent,
    };
  },
};
function tick(now) {
  if (!start) {
    if (lastDraw) {
      start = now;
      timeline(0);
    }
  } else if (playing) {
    timeline(Math.min(duration, (now - start) / 1000));
    if (clock >= duration) pause();
  }
  requestAnimationFrame(tick);
}
requestAnimationFrame(tick);
