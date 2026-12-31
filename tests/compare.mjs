// Run after zig build. The native CLI accepts both programs and issued IFCs.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const compiler = process.env.SLOPIFC_WORKER ?? join(root, "zig-out/bin/slopifc-authoring" +
  (process.platform === "win32" ? ".exe" : ""));
const dir = mkdtempSync(join(tmpdir(), "slopifc-compare-"));
function write(name, source) {
  const file = join(dir, name);
  writeFileSync(file, source);
  return file;
}
function compare(a, b, failure, json = false) {
  const args = ["compare", a, b];
  if (json) args.push("--json");
  const run = spawnSync(compiler, args, { encoding: "utf8", windowsHide: true });
  if (run.error) throw run.error;
  assert.equal(run.status, failure ? 1 : 0, run.stderr);
  assert.doesNotMatch(run.stdout, /warning:/);
  assert.doesNotMatch(run.stderr, /no shared product GlobalIds/);
  if (a.endsWith(".ifc") && b.endsWith(".ifc")) assert.doesNotMatch(run.stderr, /warning:/);
  if (failure) assert.match(run.stderr, failure);
  if (json) {
    const result = JSON.parse(run.stdout);
    if (failure) {
      assert.match(result.incomplete, failure);
      assert.equal(result.evidence.unchanged, null);
    } else assert.equal(result.incomplete, null);
    return result.evidence;
  }
  if (failure) {
    assert.doesNotMatch(run.stdout, /unchanged|comparison complete/);
  } else {
    assert.match(run.stdout, /comparison complete/);
  }
  return run.stdout;
}

try {
  const stages = join(root, "examples/fundamentals/stages.slopifc");
  const swap = write("swap.slopifc", readFileSync(stages, "utf8")
    .replace(/built: "(posts|roof)"/g, (_, name) => 'built: "' + (name === "posts" ? "roof" : "posts") + '"'));
  const moved = compare(stages, swap);
  assert.match(moved, /posts\/0\tstage built by Posts .* -> built by Roof/);
  assert.match(moved, /roof\tstage built by Roof .* -> built by Posts/);
  assert.match(moved, /4 changed, 3 unchanged/);
  assert.match(compare(stages, stages), /0 changed, 7 unchanged/);
  const removals = source => write("remove-" + basename(source),
    readFileSync(source, "utf8").replace(/built: "(posts|roof)"/g, 'removed: "$1"'));
  const demolition = compare(removals(stages), removals(swap));
  assert.match(demolition, /posts\/0\tstage input to Posts .* -> input to Roof/);
  assert.match(demolition, /4 changed, 3 unchanged/);

  const survey = join(root, "examples/components/survey.slopifc");
  const original = readFileSync(survey, "utf8");
  const east = write("east.slopifc", original.replace("1000m", "1001m").replace("1001.690473m", "1002.690473m"));
  const alignment = compare(survey, east);
  assert.match(alignment, /survey\torigin easting\t1000 -> 1001/);
  assert.doesNotMatch(alignment, /^changed\t/m);
  // SDKs with project-level survey witnesses and the legacy SDK should
  // both report the movement just once.
  assert.doesNotMatch(alignment, /^detail\t.*\tRepresentationContexts\t/m);
  const crs = write("crs.slopifc", original.replace("Example site grid", "Another CRS"));
  const newCrs = compare(survey, crs);
  assert.match(newCrs, /survey\tprojected CRS\t.*Example site grid.* -> .*Another CRS/);
  assert.doesNotMatch(newCrs, /^detail\t.*\tRepresentationContexts\t/m);
  assert.doesNotMatch(compare(survey, survey), /^survey\t/m);

  const density = n => write(`density-${n}.slopifc`, `
    post = part(kind: :column, material: material("Concrete", density: ${n}kg/m3), body: box(1m,1m,2m))
    assemble(a: post, b: post |> move(2m,0m))`);
  const material = compare(density(2500), density(2600));
  assert.match(material, /IFCMASSDENSITYMEASURE\(2500\.\).*IFCMASSDENSITYMEASURE\(2600\.\)/);
  assert.match(material, /2 changed, 2 unchanged/);
  const bare = write("bare.slopifc", 'assemble(c: part("C", kind: :column, body: box(1m,1m,2m)))');
  const steel = write("steel.slopifc", readFileSync(bare, "utf8").replace("body:", 'material: "Steel", body:'));
  for (const [from, to] of [[bare, steel], [steel, bare]]) {
    const changed = compare(from, to);
    assert.match(changed, /^changed\t.*\tc\t/m);
    assert.match(changed, /1 changed, 2 unchanged/);
  }

  const minimal = `ISO-10303-21;
HEADER;
FILE_DESCRIPTION((''),'2;1');
FILE_NAME('test.ifc','2026-01-01T00:00:00',(''),(''),'','','');
FILE_SCHEMA(('IFC4'));
ENDSEC;
DATA;
#1=IFCCARTESIANPOINT((0.,0.,0.));
#2=IFCAXIS2PLACEMENT3D(#1,$,$);
#3=IFCSIUNIT(*,.LENGTHUNIT.,$,.METRE.);
#4=IFCUNITASSIGNMENT((#3));
#5=IFCGEOMETRICREPRESENTATIONCONTEXT($,'Model',3,1.E-5,#2,$);
#8=IFCPROJECT('0000000000000000000008',$,'Sample',$,$,$,$,(#5),#4);
#10=IFCCOLUMN('0000000000000000000010',$,'C1',$,$,$,$,$,.NOTDEFINED.);
ENDSEC;
END-ISO-10303-21;
`;
  const a = write("base.ifc", minimal);
  const old = write("old.ifc", minimal.replace("IFC4", "IFC2X3").replace(",$,.NOTDEFINED.", ",$"));
  compare(a, old, /schema_mismatch.*IFC4.*IFC2X3/);
  compare(old, a, /schema_mismatch.*IFC2X3.*IFC4/);
  compare(a, old, /schema_mismatch.*IFC4.*IFC2X3/, true);
  const renamed = write("renamed.ifc", minimal.replace("Sample", "Revised"));
  assert.match(compare(a, renamed), /detail\tattribute_changed\tIFCPROJECT.*Sample.*Revised/);
  const invalid = write("invalid.ifc", minimal.replace("0000000000000000000010", "invalid"));
  const partial = compare(invalid, a, /partial comparison/);
  assert.ok(compare(invalid, a, /partial comparison/, true).products.some(p => p.status === "unresolved"));
  assert.match(partial, /^unresolved\t.*invalid_guid/m);
  assert.match(partial, /0 changed, \d+ unresolved products/);

  // The direct material on C2 takes precedence over the material of its type.
  const extend = rows => minimal.replace("\nENDSEC;\nEND-ISO", rows + "\nENDSEC;\nEND-ISO");
  const two = extend("\n#17=IFCCOLUMN('0000000000000000000017',$,'C2',$,$,$,$,$,.NOTDEFINED.);");
  // Pure additions/removals, and replacements that retain a product, are quiet.
  const empty = write("empty.ifc", minimal.replace(/#10=IFCCOLUMN.*;/, ""));
  const pair = write("two.ifc", two);
  for (const [from, to] of [[empty, a], [a, pair]]) {
    assert.match(compare(from, to), /1 added, 0 removed/);
    assert.match(compare(to, from), /0 added, 1 removed/);
  }
  const replace = write("replace.ifc", two.replace("0000000000000000000017", "0000000000000000000018"));
  assert.match(compare(pair, replace), /1 added, 1 removed, 0 changed, 1 unchanged/);
  const edit = write("edit.ifc", readFileSync(replace, "utf8").replace("C1", "Edited"));
  assert.match(compare(pair, edit), /1 added, 1 removed, 1 changed, 0 unchanged/);
  const group = two.replace(/#10=IFCCOLUMN.*;/, "#10=IFCGROUP('0000000000000000000010',$,'C1',$,$);");
  const retyped = compare(pair, write("group.ifc", group));
  assert.match(retyped, /type_changed IFCCOLUMN -> IFCGROUP/);
  assert.match(retyped, /1 changed, 1 unchanged/);

  // Changing a task's label must not affect product membership, even when
  // there is a genuine reassignment elsewhere in the same issue.
  const plan = join(dir, "tasks");
  const build = spawnSync(compiler, ["build", stages, "-o", plan], { encoding: "utf8", windowsHide: true });
  assert.equal(build.status, 0, build.stderr);
  const file = join(plan, "model.ifc");
  const text = readFileSync(file, "utf8");
  const task = (name) => text.split("\n").find(line => line.includes("=IFCTASK(") && line.includes("'" + name + "'")).split("=")[0];
  const relabelled = text.replace("'Posts'", "'Frame'");
  const reassigned = relabelled.replace("(" + task("Roof") + "),$,#", "(" + task("Base") + "),$,#");
  assert.match(compare(file, write("renamed-task.ifc", relabelled)), /0 changed, 7 unchanged/);
  const movedTask = compare(file, write("reassigned.ifc", reassigned));
  assert.match(movedTask, /roof\t.*built by Roof .* -> built by Base/);
  assert.match(movedTask, /1 changed, 6 unchanged/);
  const taskLink = extend("\n#21=IFCTASK('0000000000000000000021',$,'Base',$,$,'1',$,$,$,.F.,$,$,.CONSTRUCTION.);\n" +
    "#22=IFCGROUP('0000000000000000000022',$,'Crew',$,$);\n" +
    "#23=IFCRELASSIGNSTOPRODUCT('0000000000000000000023',$,$,$,(#21),$,#10);");
  const columnLink = write("build-column.ifc", taskLink);
  const groupLink = write("group-task.ifc", taskLink.replace("ASSIGNSTOPRODUCT", "ASSIGNSTOGROUP").replace("(#21),$,#10", "(#21),$,#22"));
  for (const [from, to] of [[columnLink, groupLink], [groupLink, columnLink]]) {
    assert.match(compare(from, to), /1 changed, 0 unchanged/);
  }
  const shared = n => write(`shared-${n}.ifc`, extend(`
#11=IFCCOLUMNTYPE('0000000000000000000011',$,'CT',$,$,$,$,$,$,.NOTDEFINED.);
#12=IFCRELDEFINESBYTYPE('0000000000000000000012',$,$,$,(#10,#17),#11);
#13=IFCMATERIAL('Concrete',$,$);
#14=IFCPROPERTYSINGLEVALUE('MassDensity',$,IFCMASSDENSITYMEASURE(${n}.),$);
#15=IFCMATERIALPROPERTIES('Pset_MaterialCommon',$,(#14),#13);
#16=IFCRELASSOCIATESMATERIAL('0000000000000000000016',$,$,$,(#11),#13);
#17=IFCCOLUMN('0000000000000000000017',$,'C2',$,$,$,$,$,.NOTDEFINED.);
#18=IFCMATERIAL('Brick',$,$);
#19=IFCRELASSOCIATESMATERIAL('0000000000000000000019',$,$,$,(#17),#18);`));
  const edited = compare(shared(2500), shared(2600));
  assert.match(edited, /^changed\t.*\tC1\t/m);
  assert.equal(edited.match(/^changed\t/gm)?.length, 1);
  assert.doesNotMatch(edited, /^changed\t.*\tC2\t/m);
  assert.match(edited, /1 changed, 1 unchanged/);
  const rekey = n => write("rekey-" + n + ".ifc", readFileSync(shared(n), "utf8")
    .replace("0000000000000000000016", "0000000000000000000026"));
  assert.match(compare(shared(2500), rekey(2500)), /0 changed, 2 unchanged/);
  assert.match(compare(shared(2500), rekey(2600)), /1 changed, 1 unchanged/);
  const mapRows = "\n#6=IFCPROJECTEDCRS('EPSG:25832',$,$,$,$,$,#3);\n" +
    "#7=IFCMAPCONVERSION(#5,#6,585400.,5548200.,412.,1.,0.,1.);";
  const mapped = extend(mapRows);
  const surveyed = write("surveyed.ifc", mapped);
  const combined = compare(surveyed, write("combined.ifc", mapped
    .replace("585400.", "585401.").replace("25832", "25833")));
  assert.match(combined, /survey\torigin easting\t585400 -> 585401/);
  assert.match(combined, /survey\tprojected CRS\t.*25832.*25833/);
  assert.doesNotMatch(combined, /^detail\t.*\tRepresentationContexts\t/m);
  const context = compare(surveyed, write("plan.ifc", mapped.replace("'Model'", "'Plan'")));
  assert.match(context, /RepresentationContexts\t'Model' -> 'Plan'/);
  const ambiguous = write("ambiguous.ifc", extend(`
#6=IFCPROJECTEDCRS('EPSG:25832',$,$,$,$,$,#3);
#7=IFCMAPCONVERSION(#5,#6,585400.,5548200.,412.,1.,0.,1.);
#9=IFCMAPCONVERSION(#5,#6,585401.,5548200.,412.,1.,0.,1.);`));
  assert.match(compare(ambiguous, ambiguous, /partial comparison/), /survey\tunchecked/);
  const contexts = extend(mapRows + "\n#9=IFCGEOMETRICREPRESENTATIONCONTEXT('Other','Model',3,1.E-5,#2,$);")
    .replace("(#5),#4", "(#5,#9),#4");
  const newContext = contexts.replace("MAPCONVERSION(#5,", "MAPCONVERSION(#9,");
  assert.match(compare(write("contexts.ifc", contexts), write("context-change.ifc", newContext), /partial comparison/), /survey\tunchecked/);

  const many = n => write(`many-${n}.slopifc`, `
    assemble(posts: repeat(110, i -> part(kind: :column, body: box(1m,1m,2m)) |> move(i * 3m,${n}m)))`);
  const pages = compare(many(0), many(1));
  assert.equal(pages.match(/^changed\t/gm).length, 110);
  assert.match(pages, /110 changed, 2 unchanged/);
  console.log("Revision coverage, task, material, survey and paging tests passed");
} finally {
  rmSync(dir, { recursive: true, force: true });
}
