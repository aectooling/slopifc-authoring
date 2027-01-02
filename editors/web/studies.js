import wider from "../../examples/alder/wider.option.json" with { type: "json" };
import compact from "../../examples/alder/compact.option.json" with { type: "json" };
import opening from "../../examples/reedbank/opening.option.json" with { type: "json" };
import expanded from "../../examples/reedbank/expanded.option.json" with { type: "json" };
import cutaway from "../../examples/reedbank/cutaway.option.json" with { type: "json" };

const gap = (mm) => ({
  name: mm + " mm gap",
  parameters: [
    { file: "dimensions.slopifc", name: "entrance_gap", value: mm + "mm" },
  ],
});

function jambGap(scene) {
  const jamb = (name, feature) =>
    scene.references.find(
      (r) => r.name === "walls/south/" + name && r.feature === feature,
    )?.a[0];
  const distance =
    jamb("reception", "start_jamb") - jamb("entrance", "end_jamb");
  if (Number.isFinite(distance)) return Math.round(distance * 1000) + " mm gap";
}

// Each choice changes just the named inputs, even with an edited brief.
export const studies = new Map([
  [
    "reedbank/centre.slopifc",
    {
      code: "RB-DC01",
      title: "Reed Bank data centre",
      paper: "A1",
      brief: "brief.slopifc",
      section: 17.5,
      omit: "site/",
      planes: [
        ["S-101", "Roof framing", 2, 5.85, "building/roof/structure/"],
        ["M-101", "Chilled water", 2, 3.98, "plant/water/"],
      ],
      prompt:
        "Change the fit-out, then check the racks and cooling in section.",
      choices: [
        ["Opening day", opening],
        [
          "Both halls",
          {
            name: "Both halls",
            parameters: [
              { file: "brief.slopifc", name: "hall_b", value: "true" },
              { file: "brief.slopifc", name: "racks_per_row", value: "20" },
            ],
          },
        ],
        ["Expansion", expanded],
        ["Roof off", cutaway, "Roof on"],
      ],
      summary: (scene) =>
        scene.products.filter(
          (p) => p.kind === "IfcFurniture" && p.name.includes("/racks/"),
        ).length + " cabinets",
    },
  ],
  [
    "alder/house.slopifc",
    {
      code: "AL-01",
      title: "Alder Lane",
      paper: "A3",
      brief: "lib/datums.slopifc",
      section: 4.5,
      omit: "garden/",
      prompt:
        "Widen the house or remove the garage. Check the footprint and upper floor.",
      choices: [
        ["Wider house", wider, "Original width"],
        ["No garage", compact, "Restore garage"],
      ],
    },
  ],
  [
    "outpatient/entrance.slopifc",
    {
      code: "OP-01",
      title: "Outpatient entrance",
      paper: "A4",
      brief: "dimensions.slopifc",
      section: 0.15,
      summary: jambGap,
      prompt:
        "Change the gap beside the door. Check the reception window on plan.",
      choices: [
        ["600 mm", gap(600)],
        ["750 mm", gap(750)],
        ["900 mm", gap(900)],
      ],
    },
  ],
]);

export function studyOf(project) {
  return project?.from === "examples" ? studies.get(project.entry) : undefined;
}
