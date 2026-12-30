# Design: a small general language

Written after recreating nine sample models (house, stairs, roofs, Farnsworth, curtain wall, warehouse, diagrid, dome, lattice).
The old compiler contained one hard-coded house and one hard-coded box. This design replaces both with a few parts that compose.

## Rules

1. **No building lives in Zig.** Zig knows geometry, joins and IFC. Roof forms, stairs, sections, windows and doors are `.slopifc` libraries that a user can open, copy and change.
2. **One way to do a thing.** A special case earns its place only if the general form is unreadable.
3. **A valid number gives a valid model or an error that names the reason and the line.** Never a silent mismatch.
4. **Keys are identity.** A product's GlobalId comes from the namespace, its key path and its class. Never from size, order or position.
5. **The reference documents only what compiles.** Every code block in it runs in the tests.

No compatibility with 0.6 is needed. Remove what this replaces.

## Values

Lengths, areas and volumes use SI values internally. The parser, checker and evaluator agree on the power of length for products, quotients and square roots. A `6m * 3m * 300mm` volume can be written as `5.4m3`.

| Function | Meaning |
|---|---|
| `sin cos tan(angle)`, `atan2(y, x)` | Scalars from angles and back. `atan2` takes two values of one dimension. |
| `sqrt(scalar)`, `sqrt(area)`, `abs min max(…)`, `mod(a, b)` | `abs`, `min`, `max`, `mod` keep the dimension. |
| `lerp(a, b, t)` | Interpolate matching numbers or points at scalar fraction t. |
| `abs(v)`, `direction(v)` | Euclidean length and unit direction of a pair or triple of lengths or scalars. Zero has no direction. |
| `rows[i][j]`, `size(2).x` | Read a zero-based list item or a field, including on a call result. Vectors expose `x`, `y` and in 3D `z`. |
| `count(list)`, `scan(list, initial, f)` | List size and running totals, including the initial value. Ranges allow negative integers. |
| `repeat(n, i -> x)` | Map with keys `"0"` … `"n-1"`. `i` counts from 0. `repeat(0, f)` is empty. |
| `filter(collection, f)` | Keeps order and keys. |
| `(x, y, z: 0m) -> …` over a list | Takes a pair or a triple: what a tuple has beyond the required parameters fills the defaults in order. |
| `(a, b, c: 2m) -> …` | A parameter with a default. See Libraries. |
| `runs(range, f, every: n?)` | Unbroken stretches where `f` is true, as a map `text(first)` → `(first, last)`. |
| `layers.thickness` | Readable, like any field. |

Add and subtract points of equal dimension and arity. Scale by a scalar on either side. Dividing a length vector by a length gives scalars, and multiplying a scalar vector by a length gives lengths. Concatenation still binds before a pipe. To map only the right list, write `[a] <> (1..2 |> map(f))`.

A ring of 2D points may run either way round. A direction is `:x :y :z` (or `:-x` written as `(-1, 0, 0)`) or a triple of scalars. `assemble` accepts a map or named members; empty groups vanish; an empty model is an error.

## Solids

Coordinates are right-handed with +Z up. Geometric checks use a tolerance of 0.01 mm. For type sharing, compare lengths rounded to the nearest 0.01 mm so that equality is transitive. The shared geometry keeps the first part's dimensions. A solid has its own frame and is not in the model until a part holds it.

| Function | Meaning |
|---|---|
| `rectangle(w, d)`, `circle(d)`, `chs(d, wall:)` | Sections in XY, centred on the origin. `move(dx, dy)` shifts any section. |
| `profile(ring, holes: [ring or circle]?)` | A section from a 2D `ring([points])`, where it is drawn. Holes are rings or circles, moved to their place, strictly inside and clear of each other. |
| `extrude(section, length)` | Along +Z from the section. |
| `box(w, d, h, centred: false)` | Fill +X +Y +Z, or centre in XY with the base at Z = 0. |
| `line(a, b)`, `arc(a, through, b)`, `polyline([points])`, `curve([points])` | Paths through 3D points. A polyline has corners, a curve passes smoothly through its points. Either is a closed loop when its last point repeats its first. |
| `sweep(section, path, x:?)` | The section's origin follows the path, its Z along the path, its X toward `x:`. Round sections need no `x:`. On an arc `x:` is the normal of the arc's plane. See below. |
| `revolve(section, angle: 360deg)` | Turns a section about its own Y axis. The solid has that axis on Z and starts in its XZ plane, turning counterclockwise seen from above. |
| `loft(sections)` | A body through sections of 3D points. See below. |
| `surface(rows, thickness)` | A curved skin through a grid of 3D points. See below. |
| `subtract(solid, cuts)` | The solid without one solid or a list of them. See below. |
| `panel(points, thickness, edges: :square)` | A flat plate through 3D points. See below. |
| `frame(origin, z:, x:)` | A plane, as axes at a point: Z as given, X is `x:` squared to Z, Y = Z × X. Read `plane.origin` as a point and `plane.x`, `plane.y`, `plane.z` as unit directions. |
| `move(x, dx, dy, dz?)`, `move(x, v)` | Shifts a plan, a section, a solid, a component or a frame, by lengths or by one pair or triple of lengths. |
| `place(x, where?, from:?, turn:?, about:?, on:?)` | `where` is a point or a frame. `from:` is the point or frame of `x` that lands there. `turn:` follows the right-hand rule about a direction (default +Z), applied before the shift. Without a point it turns about the origin. A frame already specifies the rotation. Placements nest; the inner one applies first. |

**Plane to plane.** `place(b, target, from: source)` carries `source`, a frame or a point in `b`'s own axes, onto `target`. A frame lands axis on axis, so the transform of `b` is target × inverse(source). With a point as target the order is: `source` goes to the origin (a frame with its axes on X, Y and Z), then `turn:` turns about the origin, then the shift to the point. Without a target, `source` stays on the origin. With `on:` the target counts from the level, as always.

**Moving a plane.** `move` and `place` take a frame and give a frame, with the meaning they have for a component: `plane |> move(0m, 0m, 3m)` rises along the Z around it, not along its own. A frame belongs to no storey, so it takes no `on:`.

**Sweep.** On a polyline or a curve the section stands at every point square to the path there, its X toward `x:`, and the faces between two points are straight. A corner mitres: the section there lies in the plane that halves the corner, stretched so each leg keeps its size. On a path in one plane with `x:` square to that plane or in it, every leg is an exact prism. Elsewhere a leg whose two ends disagree about X twists between them. Any section follows any path; holes follow too.

**Loft.** `sections` are two or more rings of 3D points with the same count of at least three. Point k of a ring joins point k of the next, by a flat face or, where the four points are not in one plane, by four triangles around their mean point. The first and the last ring are flat and closed by a face. A ring whose points coincide in one point or on one line needs no face, so a body may end in a tip or an edge; a single point may be written in place of such a ring. When the last ring repeats the first, the body is a closed loop. Rings may run either way round, all the same way.

**Surface.** `rows` are two or more rows of 3D points with the same count of at least two. They are one face of the skin. It grows by `thickness` toward the side from which each row reads from left to right and the rows follow from bottom to top: rows listed from south to north, each from west to east, grow upward. Thickness is measured at each point along the mean normal of the faces around it. A cell of four points in one plane is one face, else four triangles around their mean point. Rows that end on their first point close the skin around; a last row that repeats the first closes it the other way; a row of one repeated point is a pole.

**Subtract.** The cuts are solids in the frame the solid has at that point of the pipe: a move before `subtract` moves the solid alone, a move after it moves both. Cuts may touch or pass through faces. The compiler checks that each cut reaches the solid's box. It does not form the difference; the program that reads the file does.

**Points that coincide** within 0.01 mm are one point. Faces without area vanish. What remains must be closed and enclose a volume.

**Curves.** A curve is drawn with straight segments whose ends lie on it. A segment strays at most 2 mm from the curve and turns at most 22.5°: an arc of radius r and angle a takes ⌈a / min(22.5°, 2·acos(1 − 2 mm / r))⌉ segments. A full circle has 16 sides up to a diameter of 208 mm, 36 at 1 m and 112 at 10 m. The preview draws arcs, round sections and revolved solids by the same rule; the file keeps them exact. `curve` is a centripetal Catmull-Rom spline.

**Panel.** `points` are at least three 3D points in one plane, the first not repeated. The plane is that of the first three points that are not in one line. They are one face. The panel grows by `thickness`, measured square to that face, toward the side from which the points run counterclockwise. A roof lists its underside counterclockwise seen from above and grows upward; a pane lists its inner face counterclockwise seen from outside. `:square` edges are square to the face. `:plumb` edges are vertical in the frame of the points, so sloping panels meet cleanly at ridges, hips and valleys.

## Products

`part(code?, kind:, role:?, material:?, body:, nominal_diameter:?, nominal_length:?)` takes a solid or a list of solids. The [class table](../zig/kinds.zig) supplies the IFC4 kind, role names and allowed forms for parts and aggregates. Civil elements use ObjectType alone. `role` is matched, ignoring case and underscores, against the class's PredefinedType (`:roof`, `:base_slab`, `:curtain_panel`). No match gives USERDEFINED with the role as ObjectType; no role gives NOTDEFINED.

Parts are **equal** when kind, role, material, nominal dimensions and body agree once the body's own pose is taken out: a straight sweep from `a` to `b` is an extrusion placed at `a`; a panel is a polygon placed at its first point. Equal parts share one type and one geometry, and the pose goes to the placement. A code names that type and keys its GlobalId. Without a code the type has no key, so its GlobalId comes from its content: a resize makes a new type while every occurrence keeps its own id.

`assemble` makes a **group**. A group only adds keys; wherever a component is expected a map of components is a group. Keys from `repeat` are positions: adding at the end keeps every id, adding at the start shifts them. Use named keys where position is not identity.

`aggregate(group, kind, role:?, code:?)` turns a group into one parent product: `stair roof curtain_wall assembly door window`. Ramps, transport elements and distribution equipment can also own pieces. The parent has no geometry, sits at the group's origin and owns every product in the group. Aggregates nest. Give nested aggregates of the same kind distinct keys. Spaces belong to the spatial structure and cannot be aggregate children or opening fills. For a door the role fills OperationType (`:rolling_up`), for a window PartitioningType.

For doors and windows, `code:` names the shared specification. Marks, sills and placements belong to each occurrence. `named_profile` lets cuts of different lengths share a section independently of the finished part type.

`properties(component, "Pset_X", {Field: value})` attaches text, booleans, numbers, lengths, areas, volumes and angles. On a group it reaches each product. An aggregate counts as its parent alone. Give doors and windows their own sets. A second call with the same set merges fields. A repeated field is an error.

`quantities(component, "Order", {Spare: 0.27m3, TestCubes: 3})` writes an IfcElementQuantity on a single product, aggregate or building. Use nonnegative lengths, areas, volumes or whole counts. A declaration overrides a measurement with the same set and field. Use `quantities` for names starting with `Qto_`. See [schedules and takeoffs](schedules.md) for supported measurements and limitations.

`cut(component, {key: ring})` cuts vertically through every product of the component that the ring overlaps in plan, the ring being read in the frame of the call. A cut reaches existing opening fills. A space cannot be cut. Each product cut gets its own opening, keyed `<product>/<key>`. A hole that belongs to a section (a tube, a bolt hole) goes in `profile`; a hole in a product (stair well, hatch, chimney) is a `cut`.

## Information

Geometry says where a thing is. Three more facts are stated about products that already exist: what feeds what, when it is built or taken away, and which issue of the design this is. None of them draws anything.

**Paths.** A product is named from outside by its keys, as errors and the file's Name already show it: `plant/pumps/0/set`. A path is text, read from the component that the call wraps. `*` stands for any one key, so `taps/*/neck` names the neck of every tap, however many there are. For a stage, a path that ends on a group names every product in it, with the doors and windows of its walls. A path that names nothing is an error, so a repeat with fewer bays cannot leave a reference behind.

| Function | Meaning |
|---|---|
| `feed(group, a, b, …, back: false)` | The product at path `a` feeds the one at `b`, `b` feeds the next. One side of each step is one product, the other may be many: a main feeds every branch, or every grille feeds one duct. |
| `system(component, name, role:?)` | Every duct, pipe, cable, fitting, terminal and piece of equipment in the component belongs to the named system. `role` is matched like a part's role (`:fireprotection`, `:airconditioning`). Calls with one name make one system. |
| `stage(name, built:?, removed:?, days:?, start:?, finish:?)` | One step of the works. `built:` and `removed:` take a path or a list of paths. `days:` is a whole number, `start:` and `finish:` are dates as text, `"2027-03-01"`. |
| `stages(model, [stage, …])` | The steps in order. Once in a model. |
| `revision(model, label, reason:?, date:?)` | The issue this file is. Once in a model. |

**Feed.** Both ends are distribution elements: the kinds that are a duct, pipe or cable, their fittings, terminals and equipment. An end is one product, never a group; an aggregate counts as its parent. A duct, a pipe, a cable and a cable carrier each connect only to their own kind or to equipment. The boxes of the two products must touch within 1 mm, so a run that no longer reaches its unit after a change is reported. Flow runs from the first to the second. A return or a waste run is laid out like its supply, from the plant outwards, while the flow comes the other way: `back: true` keeps the paths in that order and turns the flow round. Flow rate, pressure and sizes are not calculated.

**Stages.** The list is the order: each stage follows the one before. A product is built by at most one stage and removed by at most one, after it was built. From this each product but an opening has one status: built is new, removed is to be demolished, built and later removed is temporary, and a product that no stage builds was there before the works and is existing. A stage with neither products nor days is a milestone. Durations and dates are recorded as given. Nothing is derived from them, except that a finish may not lie before its start.

**Revisions.** The entry can declare a stable `project(identity: ...)`. Each file records one issue. `compare OLD NEW` checks product IDs, assignments, type materials and survey alignment across programs or IFC files. Only complete comparisons report an unchanged count. Partial or incompatible inputs give a nonzero exit.

## Levels and storeys

`level("Name", z)` is an absolute height. `level ± length` is a height in the same storey; `level - level` is a length. Each named level the model uses is one storey.

`place(x, where?, on: level)`: z in `where` counts from the level, and everything in `x` belongs to its storey unless it names a level itself. An inner `on:` wins. A product's storey is the level of its own `from:` or `top:` (its `to:` if `from:` is a roof), else the nearest `on:` around it. With neither it is contained in the building, or in the site if it stands in none.

A level fixes height. A group that holds anything fixed to a level (`on:`, `from:`, `to:`, `top:`) can be moved and turned in plan, never lifted or tilted.

**Buildings.** `building(component, name)` makes the component a building on the site. Its pose is the base: its levels count from there, so the whole can be lifted, and one value stands at any height on a slope without a change to its walls or types. It turns about the vertical only. Each building has its own storeys, one for each level used in it; the same name in two buildings is two storeys. What stands in no building belongs to the site. A model that names none is one building. The name is a label: identity is the key path, and a building adds no key. Buildings do not nest and are not part of an aggregate.

## Walls, floors, rooms

`rect(w, d)` has its south-west corner on the origin and fields `x y width depth`. `ring([points])` is any counterclockwise outline. `offset(outline, by)` moves its edges out, or in with a negative distance. Several storeys and several separate volumes are normal. There is no shell with a built-in floor and roof.

| Function | Meaning |
|---|---|
| `wall(a, b, thickness or layers, from:, to:, material:?, line: :middle)` | Straight and vertical, on the line from `a` to `b`. Layers are listed from the right of that direction to the left. |
| `walls(outline, …)` | One wall for each edge of a rect or ring, joined, each running counterclockwise, so the first layer is outside. Keys are `south east north west` for a rect and `"0"`, `"1"` … for a ring. |
| `join(group)` | Joins the walls in the group, at any depth. Everything else is left alone. |
| `opening(width, height, sill: 0m, fill: component?)` | A rectangular hole through a wall. |
| `opening(section, sill: 0m, fill: component?)` | A hole of any section, drawn with X along the wall and Y up. Where the section is drawn does not matter: its box takes the place of width and height. |
| `at(opening, s)` | Puts the opening's centre `s` along the line from `a`; for `walls`, from the plan corner where that side starts. Joins do not move it. |
| `host(wall, {key: opening})`, `host(group, wall_key: {…}, …)` | Adds openings by key. `host(group, [{…}, {}, …])` takes one map for each wall, in the order of the group. |
| `slab(plan, thickness or layers, top:, material:?)` | A floor below `top:`. Layers are listed bottom to top. |
| `space(plan, name, from:, to:, allow_overlap: false)` | A room with a drawn footprint. Areas shared by rooms with intersecting heights in the same building and storey raise a warning unless an overlap is allowed. |

**The line of a wall.** The two points say where one part of the wall lies: `line: :outside` puts its right face there, `:inside` its left face, `:middle` the middle, and a length counts from the outside, so `line: 102.5mm` is the back of a facing brick. That part stays where it is when the thickness changes. Corners are cut again, and openings keep their places. The file records it as the offset of the layers from the wall's axis.

**Joins.** Walls that end on one point are cut together, two or more. Neighbours part along the line from that point to where their faces meet, so equal walls give a mitre and equal layers run on. Among three or more, two walls in one line run through and the others stop at their face; where two pairs cross, the thicker one runs through. An end on another wall's line makes a T: it stops at that wall's nearer face and the other wall is unchanged. Joins are made in plan and hold over the full height. Walls with disjoint height ranges are left alone. Two walls that cross midway, parallel overlaps and angled ends that overlap a face are errors.

**Openings.** `sill` counts from the wall's `from:` level. The fill is one product, placed with its origin at the foot of the opening's first jamb on the centreline, X along the wall, Y to the wall's left, Z up. A door or window takes its overall size from the opening. An opening must clear both faces of the wall after joins.

**Trimming to a roof.** `from:` and `to:` take a level, or a component. The component's `:slab` parts with `panel` bodies are the roof; its other parts and its cuts are ignored. Over each point of the wall's plan, `to:` stops the wall at the first panel underside above its base and `from:` starts it on the highest panel top. The whole thickness and every layer are cut, so a wall under a slope has a sloping top and a wall under a ridge, hip or valley has one cut for each panel. The top may meet the base at an end, as a dormer cheek does, but not cross it. Openings stay below the cut across the whole thickness. The roof must cover the wall's whole plan, both faces included. `space` is trimmed the same way.

The roof is read as a value. Its own `place` and `move` apply, and the result is taken to share the frame of the wall's points. Write both in one group and move the group. Naming a roof draws nothing; add it to the model yourself.

**Slopes.** `slopes(outline, pitch, overhang:?)` raises a plane from every edge of an outline and cuts each where it meets the others. A pitch is from 0.5° to 90°, and 90° is a gable: a plane that stays upright and has no face. The faces cover the eaves outline once. Between slopes they meet at one height. A step remains where eaves of different height meet in an inner corner, and where a gable at an inner corner stands above the lower roof. When a slope comes into line with another that faces the same way, the flatter one goes on over both. An outline has no holes, and all slopes start at one height.

## What is written

IFC4. Faces are written only where IFC has no exact solid: `loft`, `surface` and the sweeps named below.

| Source | IFC |
|---|---|
| `extrude`, `box`, straight `sweep` | IfcExtrudedAreaSolid of IfcRectangleProfileDef, IfcCircleProfileDef, IfcCircleHollowProfileDef, IfcArbitraryClosedProfileDef or IfcArbitraryProfileDefWithVoids |
| `panel` | IfcExtrudedAreaSolid of the face polygon, square to the face, or vertical with depth `thickness / cos(tilt)` for `:plumb` |
| `sweep` on an arc | IfcSweptDiskSolid for round sections, else IfcRevolvedAreaSolid |
| `sweep` on a polyline or curve | IfcSweptDiskSolidPolygonal for round sections on an open path; else faces |
| `revolve` | IfcRevolvedAreaSolid |
| `loft`, `surface`, faces | IfcTriangulatedFaceSet when every face is a triangle, else IfcPolygonalFaceSet. Closed. Ends with holes are IfcIndexedPolygonalFaceWithVoids |
| `subtract` | IfcBooleanResult DIFFERENCE, one for each cut, in a `CSG` representation |
| a body of several kinds | `SolidModel`, or `SurfaceOrSolidModel` when one has faces. A difference stands in an IfcCsgSolid there |
| `opening(section)` | IfcOpeningElement with the section extruded through the wall |
| equal parts | one type, one IfcRepresentationMap, an IfcMappedItem and IfcLocalPlacement for each occurrence |
| `wall` | IfcWall, IfcMaterialLayerSetUsage on AXIS2, an `Axis` line and a `Body` of one extrusion per layer over the joined outline |
| trimmed `wall`, `space` | that extrusion in IfcBooleanClippingResult, one IfcPolygonalBoundedHalfSpace per roof panel |
| `join` | IfcRelConnectsPathElements for each pair |
| `opening`, `cut` | IfcOpeningElement and IfcRelVoidsElement; a fill adds IfcRelFillsElement |
| `slab` | IfcSlab FLOOR, IfcMaterialLayerSetUsage on AXIS3 |
| `space` | IfcSpace, Name from the key, LongName from `name`, aggregated under its storey |
| `building` | IfcBuilding under the one IfcSite, placed where it stands, with its IfcBuildingStoreys, whose Elevation counts from its base. Without one, a single IfcBuilding with the project's name |
| `aggregate` | the parent and IfcRelAggregates; only the outermost parent is contained in the storey |
| `properties` | one IfcPropertySet and IfcRelDefinesByProperties per product |
| `quantities` | IfcElementQuantity per set and product, with a measured or declared basis per field |
| `named_profile` | A shared IfcProfileDef with ProfileName for stock sections |
| Door and window aggregates | An IfcDoorType or IfcWindowType per code, with the mark on each occurrence |
| `feed` | an IfcDistributionPort on each end (SOURCE, then SINK; DUCT, PIPE, CABLE or CABLECARRIER), nested in its product by IfcRelNests, and IfcRelConnectsPorts from the source to the sink |
| `system` | IfcDistributionSystem and IfcRelAssignsToGroup |
| `stages` | IfcWorkSchedule declared in the project, with an IfcTask for each stage under IfcRelAssignsToControl and IfcRelSequence FINISH_START between neighbours. Days and dates go to its IfcTaskTime. The task is CONSTRUCTION, DEMOLITION or, with both, RENOVATION. The schedule starts on the first `start:` given, else on the file's date |
| `built:`, `removed:` | IfcRelAssignsToProduct from the task to each product built, IfcRelAssignsToProcess for those removed. `Status` (NEW, EXISTING, DEMOLISH, TEMPORARY) as an IfcPropertyEnumeratedValue in the product's `Pset_…Common`, merged with a set of that name from `properties`. Terrain and rooms have no such set in IFC4 and get none |
| `revision` | IfcDocumentInformation (Revision, Description, LastRevisionTime) associated with the project |
| group | nothing |

## Refused

| Case | Message |
|---|---|
| Panel not flat | `panel: point 4 is 12 mm off the plane of points 1 to 3` |
| Plumb edges on a vertical panel | `panel: a vertical face cannot have plumb edges` |
| Sweep without `x:` | `sweep: a rectangle needs x: to orient it` |
| Sweep along its own `x:` | `sweep: the path runs along x: at point 4. Choose another x:` |
| Sweep turns back | `sweep: the path turns back at point 3` |
| Corner too tight | `sweep: the mitre between points 2 and 3 needs more than 80 mm, but the segment is 50 mm` |
| Loft sections differ | `loft: section 3 has 5 points, section 1 has 4` |
| Loft end not flat | `loft: point 2 of section 1 is 6 mm off the plane of that end. The first and last sections are flat.` |
| Loft end crosses itself | `loft: section 1 crosses itself or has no area` |
| Loft section reversed or turned | `loft: section 4 runs the other way round than section 3, or turns more than 90° from it. List both the same way round, or add a section between` |
| Nothing enclosed | `loft: the sections enclose no volume` |
| Surface rows differ | `surface: row 2 has 5 points, row 1 has 6` |
| Skin too thick | `surface: 300 mm is too thick at point 4 of row 3. The skin curves tighter than that.` |
| Revolve across the axis | `revolve: the section reaches 50 mm across the axis. Keep it on the positive side of X.` |
| Cut misses | `subtract: cut 2 does not reach the solid` |
| Hole outside | `profile: hole 2 is not inside the outer ring` / `touches the outer ring` / `overlaps hole 1` |
| One code, two shapes | `part "Rail": straight/left/rail (4200 mm) and dogleg/left/rail (1960 mm) differ. Drop the code or use two.` |
| Shift is not lengths | `move: give a pair or triple of lengths, or dx, dy and dz` |
| Section lifted | `move: a plan, ring or section moves in its own plane. Give dx and dy, or a pair of lengths` |
| `from:` is neither | `place: from: needs a point or a frame in the object's own axes` |
| Frame on a level | `place: a frame belongs to no storey and takes no on:. Place the component on the level` |
| Lift or tilt around a level | `garage/front: Ground fixes this wall's height, but the move around it lifts it 300 mm` |
| Building in a building | `homes/0/shed: building "Shed" stands inside building "House". Put them side by side` |
| Building in a product | `stair/core: building "Core" is part of another product. A building stands on the site` |
| Building tilted | `barn: building "Barn" is tilted. Turn it about :z only` |
| Storeys listed twice | `project: each building has its own storeys, from the levels used in it. Leave levels: out` |
| Roof does not cover the wall | `walls/west: the roof stops 150 mm short of the wall's outer face` |
| Top crosses the base | `dormer/left: the wall top is 40 mm below its base, 1.3 m along the wall` |
| Roof part is not a panel | `walls/east: roof/vault is a sweep. Only panels can trim a wall.` |
| Opening through the cut | `walls/east/W08: opening head 5.9 m is 140 mm above the roof underside at its north jamb` |
| Opening in a join | `walls/south/door: the opening starts 60 mm inside the corner with walls/west` |
| Opening in a wall that starts on a roof | `dormer/left/light: an opening needs a wall that starts on a level` |
| Walls cross | `join: kitchen and hall cross at (4 m, 2 m). End one of them there.` |
| End inside another wall | `join: kitchen ends 40 mm inside hall. End it on hall's line or at its face.` |
| Two walls end on a third from one side | `join: b and c meet at (2 m, 0 m) on the side of a wall that passes by. End that wall there and start another, so that all of them end on one point.` |
| Cut misses | `floors/first: cut "stair" overlaps no product` |
| Fill is a group | `walls/south/door: a fill is one product. Wrap the group in aggregate(…, :door).` |
| Path names nothing | `east/supply/0/outer: feed: nothing is called taps/5/neck` |
| End is a group | `feed: pump is a group of 4 products. Name one, such as pump/set` |
| Connected twice | `feed: pump already feeds main` |
| End cannot connect | `feed: walls/south is an IfcWall. Only ducts, pipes, cables, their fittings, terminals and equipment connect.` |
| System with two roles | `system "Air" has two roles, HEATING and EXHAUST. Give it one` |
| Kinds differ | `feed: riser is a pipe and roof/main is a duct` |
| Ends apart | `feed: riser stops 125 mm short of neck` |
| Many to many | `feed: taps/*/neck names 6 products and faces/* names 6. One side of a connection is one product.` |
| Stage names nothing | `stages: "Garden hall" builds hal, which names nothing` |
| Built twice | `stages: "Fit-out" builds reading/floors/0/cap, which "Frame" already builds` |
| Removed before built | `stages: "Enabling" removes crane, which "Frame" builds later` |
| Finish before start | `stage "Frame": finish 2027-02-01 is before start 2027-03-01` |
| Status written by hand | `pump: properties: Pset_PumpTypeCommon.Status comes from the stages. Leave it out` |
| Property value | `properties: FireRating is a list. Use text, true or false, a number, a length, an area, a volume or an angle.` |

## Left out

- **Mirroring** is not a word. A frame is rigid, so a mirrored component would need a mirrored form of every solid, wall layer and opening. Mirror the points: `points |> map((x, y, z) -> (-x, y, z))`. Rings and lofts take either winding, so a mirrored half is the same call again. `std:solids` has `mirror`.
- **Self-crossing** of a loft, a surface or a sweep with itself (a path through its own body) is not searched for. The solid stays closed; its volume counts the overlap twice.
- **Loft sections with holes.** Subtract an inner loft, or list the sections out along the outside and back along the inside and repeat the first.
- **Union and intersection.** A part's body is already a list of solids.
- **The difference itself.** The compiler writes it and does not compute it, so a cut that removes everything is not reported.
- **Curved walls and openings in solids as products.** `cut` and `subtract` cover holes; an opening with a fill needs a wall.
- **Flow, cost and scheduling.** `feed` states a connection, `stage` a step and what it was given. Flow rates, pressure drops, prices, calendars, floats and dates worked out from durations belong to the programs that read the file.
- **Parallel stages and lags.** Stages follow one another. A programme with overlapping activities is drawn in a planning tool from this order.
- **A history inside one file.** One file is one issue. `compare` reads two.
- **Port positions and sizes.** A port says which two products meet and which way the flow runs, not where on them.

## Libraries, in slopifc

`std:solids` (`rectangle_at`, `circle_at`, `taper`, `cone`, `dome`, `sphere`, `arch`, `band`, `mirror`: each a few lines over `loft` and `revolve`) · `std:profiles` (wide flange, channel, angle, tee, zed, rhs) · `std:roofs` (flat, shed, gable, hip, butterfly, sawtooth, folded plate) · `std:stairs` (flight, straight, dog-leg, spiral, helix, railing) · `std:windows` (window, door: an `opening` with a fill).

`std:layout` supplies `row` between endpoints by count or maximum spacing, `grid` by step, `around` a circle, `along` a polyline by distance with a tangent at each station, `posts` on a rectangle sharing corners, and `catalogue` on plinths with explicit sample keys. `polar` gives a 3D point and `member` sweeps a section between points. `std:windows.screen` makes a framed grid in XZ with optional panes independently of an opening.

`std:runs` turns a line of points into the straight legs, bends and tees of a pipe or duct, each its own product, joined with `feed`. It is written in the language with no word of its own in the compiler. The points are where the straight legs would cross, as an architect draws them. A bend of radius r with a turn of a takes r · tan(a / 2) from both legs, so the ends of the arc and of the legs are the same points. A leg too short for its bends is an error that names the corner, the length needed and the largest bend that fits. A duct carries its width from leg to leg, so a bend that would twist it is refused. Finding a way round obstacles, sizes and flow are left out. So are reducers, crosses and pipe walls: a pipe is drawn solid.

A parameter may have a default, written like a named argument: `window = (width, height, sill: 900mm) -> …`. Parameters with a default come last, are passed by name, and may use earlier parameters. Two bodies, as proof that the builtins are enough:

```slopifc
# std:roofs. The underside meets `from` along the plan's south and north edges. Ridge along X.
gable = (plan, from, pitch, overhang: 400mm, thickness: 180mm, material: "Slate") -> do
  rise = plan.depth / 2 * tan(pitch)
  drop = -overhang * tan(pitch)
  mid = plan.y + plan.depth / 2
  west = plan.x - overhang
  east = plan.x + plan.width + overhang
  # Counterclockwise seen from above, so each panel grows upward.
  slope = (eave, a, b) -> part(kind: :slab, role: :roof, material: material,
    body: panel([(a, eave, drop), (b, eave, drop), (b, mid, rise), (a, mid, rise)],
      thickness, edges: :plumb))
  assemble(
    south: slope(plan.y - overhang, west, east),
    north: slope(plan.y + plan.depth + overhang, east, west))
    |> aggregate(:roof, role: :gable_roof)
    |> place(on: from)
end

# std:stairs. The foot of the first riser is on the origin. The flight fills +X and climbs toward +Y.
# The last riser lands on `to`, so there are risers - 1 treads.
straight = (from, to, width: 1m, going: 280mm, max_riser: 180mm, tread: 45mm, material: "Oak") -> do
  risers = ceil_count((to - from) / max_riser)
  rise = (to - from) / risers
  step = box(width, going, tread)
  treads = (1 .. risers - 1) |> map(i -> step |> move(0m, (i - 1) * going, i * rise - tread))
  flight = part(kind: :stair_flight, role: :straight, material: material, body: treads)
    |> properties("Pset_StairFlightCommon", {NumberOfRiser: risers,
      NumberOfTreads: risers - 1, RiserHeight: rise, TreadLength: going})
  assemble(flight: flight)
    |> aggregate(:stair, role: :straight_run_stair)
    |> place(on: from)
end
```

## Limits and errors

- Each source file allows 1 MiB and 100,000 tokens. The entry and imports together allow 64 modules.
- Syntax trees allow 96 levels of nesting. Evaluation allows 160 nested expressions, 64 active calls, 50,000,000 units of work and 1 GiB of allocation. Successive pipe stages count as work and share one nesting level.
- A model allows 1,000,000 products, including parents and openings. Each key must be nonempty. The escaped product path must fit the IFC label limit of 255 characters.
- Every record made by a call keeps `at: ?Span` (file, line, column of that call). Every product keeps the span of the call that made it.
- An error has a location, the key path if there is one, the values involved, and what would be accepted:
  `ground/south/kitchen: opening head 2.2 m is 100 mm above the wall top 2.1 m`.

## Target

```slopifc
# A small house. Change any number.
import "std:roofs" as roofs
import "std:windows" as win

length = 8m
depth = 5m
thick = 300mm
pitch = 35deg
ground = level("Ground", 0m)
eaves = ground + 2.6m

plan = rect(length, depth)
inside = rect(length - thick, depth - thick) |> move(thick / 2, thick / 2)
cover = roofs.gable(plan, thickness: 250mm, from: eaves, pitch: pitch, overhang: 500mm, material: "Slate")

assemble(
  walls: plan |> walls(thick, from: ground, to: cover, material: "Brick")
    |> host(south: {door: win.door(1m, 2.1m) |> at(4m), kitchen: win.window(1.6m, 1.3m, sill: 900mm) |> at(1.8m)}),
  floor: plan |> slab(200mm, top: ground, material: "Concrete"),
  roof: cover,
  room: inside |> space("Living room", from: ground, to: cover))
```
