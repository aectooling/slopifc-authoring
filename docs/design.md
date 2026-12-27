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

Existing literals, pipes, functions, `do` blocks, records, maps, lists, levels, materials and layers stay. Added:

| Function | Meaning |
|---|---|
| `sin cos tan(angle)`, `atan2(y, x)` | Scalars from angles and back. `atan2` takes two values of one dimension. |
| `sqrt(scalar)`, `abs min max(…)`, `mod(a, b)` | `abs`, `min`, `max`, `mod` keep the dimension. |
| `lerp(a, b, t)` | Interpolate matching numbers or points at scalar fraction t. |
| `abs(v)`, `direction(v)` | Euclidean length and unit direction of a pair or triple of lengths or scalars. Zero has no direction. |
| `rows[i][j]`, `size(2).x` | Read a zero-based list item or a field, including on a call result. |
| `count(list)`, `scan(list, initial, f)` | List size and running totals, including the initial value. Ranges allow negative integers. |
| `repeat(n, i -> x)` | Map with keys `"0"` … `"n-1"`. `i` counts from 0. `repeat(0, f)` is empty. |
| `filter(collection, f)` | Keeps order and keys. |
| `(a, b, c: 2m) -> …` | A parameter with a default. See Libraries. |
| `runs(range, f, every: n?)` | Unbroken stretches where `f` is true, as a map `text(first)` → `(first, last)`. |
| `layers.thickness` | Readable, like any field. |

Add and subtract points of equal dimension and arity. Scale by a scalar on either side. Dividing a length vector by a length gives scalars, and multiplying a scalar vector by a length gives lengths. Concatenation still binds before a pipe. To map only the right list, write `[a] <> (1..2 |> map(f))`.

A direction is `:x :y :z` (or `:-x` written as `(-1, 0, 0)`) or a triple of scalars. `assemble` accepts a map or named members; empty groups vanish; an empty model is an error.

## Solids

Coordinates are right-handed with +Z up. Geometric checks use a tolerance of 0.01 mm. For type sharing, compare lengths rounded to the nearest 0.01 mm so that equality is transitive. The shared geometry keeps the first part's dimensions. A solid has its own frame and is not in the model until a part holds it.

| Function | Meaning |
|---|---|
| `rectangle(w, d)`, `circle(d)`, `chs(d, wall:)` | Sections in XY, centred on the origin. |
| `profile(ring, holes: [ring or circle]?)` | A section from a counterclockwise 2D `ring([points])`, where it is drawn. Holes lie strictly inside. |
| `extrude(section, length)` | Along +Z from the section. |
| `box(w, d, h, centred: false)` | Fill +X +Y +Z, or centre in XY with the base at Z = 0. |
| `line(a, b)`, `arc(a, through, b)`, `polyline([points])` | Paths through 3D points. |
| `sweep(section, path, x:?)` | The section's origin follows the path, its Z along the path, its X toward `x:`. Round sections need no `x:`. On an arc `x:` is the normal of the arc's plane. A polyline takes round sections only; corners mitre. |
| `panel(points, thickness, edges: :square)` | A flat plate through 3D points. See below. |
| `frame(origin, z:, x:)` | Axes at a point: Z as given, X is `x:` squared to Z, Y = Z × X. |
| `move(x, dx, dy, dz?)` | Shifts a plan, a solid or a component. |
| `place(x, where?, turn:?, about:?, on:?)` | `where` is a point or a frame. `turn:` follows the right-hand rule about a direction (default +Z), applied before the shift. Without a point it turns about the origin. A frame already specifies the rotation. Placements nest; the inner one applies first. |

**Panel.** `points` are at least three 3D points in one plane, the first not repeated. They are one face. The panel grows by `thickness`, measured square to that face, toward the side from which the points run counterclockwise. A roof lists its underside counterclockwise seen from above and grows upward; a pane lists its inner face counterclockwise seen from outside. `:square` edges are square to the face. `:plumb` edges are vertical in the frame of the points, so sloping panels meet cleanly at ridges, hips and valleys.

## Products

`part(code?, kind:, role:?, material:?, body:)`. `body` is a solid or a list of solids. `kind` picks the class from one table: `member beam column plate slab covering railing furniture stair_flight chimney fastener` (IfcMember … IfcMechanicalFastener). The [class table](../zig/kinds.zig) also covers foundations, reinforcement, building services, transport, site and civil works. Use IFC4 PredefinedType where present. Civil elements use ObjectType alone. `role` is matched, ignoring case and underscores, against the class's PredefinedType (`:roof`, `:base_slab`, `:curtain_panel`). No match gives USERDEFINED with the role as ObjectType; no role gives NOTDEFINED.

Parts are **equal** when kind, role, material and body agree once the body's own pose is taken out: a straight sweep from `a` to `b` is an extrusion placed at `a`; a panel is a polygon placed at its first point. Equal parts share one type and one geometry, and the pose goes to the placement. A code names that type and keys its GlobalId. Without a code the type has no key, so its GlobalId comes from its content: a resize makes a new type while every occurrence keeps its own id.

`assemble` makes a **group**. A group only adds keys; wherever a component is expected a map of components is a group. Keys from `repeat` are positions: adding at the end keeps every id, adding at the start shifts them. Use named keys where position is not identity.

`aggregate(group, kind, role:?)` turns a group into one parent product: `stair roof curtain_wall assembly door window`. Ramps, transport elements and distribution equipment can also own pieces. The parent has no geometry, sits at the group's origin and owns every product in the group. Aggregates nest. Give nested aggregates of the same kind distinct keys. Spaces belong to the spatial structure and cannot be aggregate children or opening fills. For a door the role fills OperationType (`:rolling_up`), for a window PartitioningType.

`properties(component, "Pset_X", {Field: value})` attaches a set. Text, true or false, a number, a length and an angle are accepted. On a group it reaches every product in it; an aggregate counts as its parent alone, and doors and windows in a wall are not reached, so give them their own. A second call with the same set merges; a repeated field is an error.

`cut(component, {key: ring})` cuts vertically through every product of the component that the ring overlaps in plan, the ring being read in the frame of the call. A cut reaches existing opening fills. A space cannot be cut. Each product cut gets its own opening, keyed `<product>/<key>`. A hole that belongs to a section (a tube, a bolt hole) goes in `profile`; a hole in a product (stair well, hatch, chimney) is a `cut`.

## Levels and storeys

`level("Name", z)` is an absolute height. `level ± length` is a height in the same storey; `level - level` is a length. Each named level the model uses is one storey. There is one site and one building.

`place(x, where?, on: level)`: z in `where` counts from the level, and everything in `x` belongs to its storey unless it names a level itself. An inner `on:` wins. A product's storey is the level of its own `from:` or `top:` (its `to:` if `from:` is a roof), else the nearest `on:` around it. With neither it is contained in the building.

A level fixes height. A group that holds anything fixed to a level (`on:`, `from:`, `to:`, `top:`) can be moved and turned in plan, never lifted or tilted.

## Walls, floors, rooms

`rect(w, d)` has its south-west corner on the origin and fields `x y width depth`. `ring([points])` is any counterclockwise outline. Several storeys and several separate volumes are normal. There is no shell with a built-in floor and roof.

| Function | Meaning |
|---|---|
| `wall(a, b, thickness or layers, from:, to:, material:?)` | Straight and vertical, centred on the line from `a` to `b`. Layers are listed from the right of that direction to the left. |
| `walls(rect, …)` | Exactly `assemble(south:, east:, north:, west:) \|> join()`, each wall running counterclockwise, so the first layer is outside. Other plans are written as named walls. |
| `join(group)` | Joins the walls in the group, at any depth. Everything else is left alone. |
| `opening(width, height, sill: 0m, fill: component?)` | A rectangular hole through a wall. |
| `at(opening, s)` | Puts the opening's centre `s` along the centreline from `a`; for `walls`, from the plan corner where that side starts. Joins do not move it. |
| `host(wall, {key: opening})`, `host(group, wall_key: {…}, …)` | Adds openings by key. |
| `slab(plan, thickness or layers, top:, material:?)` | A floor below `top:`. Layers are listed bottom to top. |
| `space(plan, name, from:, to:)` | A room. Its plan is drawn, never guessed from walls. |

**Joins.** Two ends on one point make a corner: both walls run to the line through the crossing of their right faces and the crossing of their left faces. Equal walls give a mitre; unequal walls and layered walls use the same line. An end on another wall's centreline makes a T: it stops at that wall's nearer face and the other wall is unchanged. Joins are made in plan and hold over the full height. Walls with disjoint height ranges are left alone. Parallel overlaps and angled ends that overlap a face are errors.

**Openings.** `sill` counts from the wall's `from:` level. The fill is one product, placed with its origin at the foot of the opening's first jamb on the centreline, X along the wall, Y to the wall's left, Z up. A door or window takes its overall size from the opening. An opening must clear both faces of the wall after joins.

**Trimming to a roof.** `from:` and `to:` take a level, or a component. The component's `:slab` parts with `panel` bodies are the roof; its other parts and its cuts are ignored. Over each point of the wall's plan, `to:` stops the wall at the first panel underside above its base and `from:` starts it on the highest panel top. The whole thickness and every layer are cut, so a wall under a slope has a sloping top and a wall under a ridge, hip or valley has one cut for each panel. The top may meet the base at an end, as a dormer cheek does, but not cross it. Openings stay below the cut across the whole thickness. The roof must cover the wall's whole plan, both faces included. `space` is trimmed the same way.

The roof is read as a value. Its own `place` and `move` apply, and the result is taken to share the frame of the wall's points. Write both in one group and move the group. Naming a roof draws nothing; add it to the model yourself.

## What is written

IFC4. Nothing is written as a mesh.

| Source | IFC |
|---|---|
| `extrude`, `box`, straight `sweep` | IfcExtrudedAreaSolid of IfcRectangleProfileDef, IfcCircleProfileDef, IfcCircleHollowProfileDef, IfcArbitraryClosedProfileDef or IfcArbitraryProfileDefWithVoids |
| `panel` | IfcExtrudedAreaSolid of the face polygon, square to the face, or vertical with depth `thickness / cos(tilt)` for `:plumb` |
| `sweep` on an arc | IfcSweptDiskSolid for round sections, else IfcRevolvedAreaSolid |
| `sweep` on a polyline | IfcSweptDiskSolidPolygonal |
| equal parts | one type, one IfcRepresentationMap, an IfcMappedItem and IfcLocalPlacement for each occurrence |
| `wall` | IfcWall, IfcMaterialLayerSetUsage on AXIS2, an `Axis` line and a `Body` of one extrusion per layer over the joined outline |
| trimmed `wall`, `space` | that extrusion in IfcBooleanClippingResult, one IfcPolygonalBoundedHalfSpace per roof panel |
| `join` | IfcRelConnectsPathElements for each pair |
| `opening`, `cut` | IfcOpeningElement and IfcRelVoidsElement; a fill adds IfcRelFillsElement |
| `slab` | IfcSlab FLOOR, IfcMaterialLayerSetUsage on AXIS3 |
| `space` | IfcSpace, Name from the key, LongName from `name`, aggregated under its storey |
| `aggregate` | the parent and IfcRelAggregates; only the outermost parent is contained in the storey |
| `properties` | one IfcPropertySet and IfcRelDefinesByProperties per product |
| group | nothing |

## Refused

| Case | Message |
|---|---|
| Panel not flat | `panel: point 4 is 12 mm off the plane of points 1 to 3` |
| Plumb edges on a vertical panel | `panel: a vertical face cannot have plumb edges` |
| Sweep without `x:` | `sweep: a rectangle needs x: to orient it` |
| Polyline with another section | `sweep: only circle and chs can follow a polyline` |
| One code, two shapes | `part "Rail": straight/left/rail (4200 mm) and dogleg/left/rail (1960 mm) differ. Drop the code or use two.` |
| Lift or tilt around a level | `garage/front: Ground fixes this wall's height, but the move around it lifts it 300 mm` |
| Roof does not cover the wall | `walls/west: the roof stops 150 mm short of the wall's outer face` |
| Top crosses the base | `dormer/left: the wall top is 40 mm below its base, 1.3 m along the wall` |
| Roof part is not a panel | `walls/east: roof/vault is a sweep. Only panels can trim a wall.` |
| Opening through the cut | `walls/east/W08: opening head 5.9 m is 140 mm above the roof underside at its north jamb` |
| Opening in a join | `walls/south/door: the opening starts 60 mm inside the corner with walls/west` |
| Opening in a wall that starts on a roof | `dormer/left/light: an opening needs a wall that starts on a level` |
| Walls cross | `join: kitchen and hall cross at (4 m, 2 m). End one of them there.` |
| End inside another wall | `join: kitchen ends 40 mm inside hall. End it on hall's centreline or at its face.` |
| Three ends on one point | `join: three walls end at (0 m, 0 m). A corner takes two.` |
| Cut misses | `floors/first: cut "stair" overlaps no product` |
| Fill is a group | `walls/south/door: a fill is one product. Wrap the group in aggregate(…, :door).` |
| Property value | `properties: FireRating is a list. Use text, true or false, a number, a length or an angle.` |

## Libraries, in slopifc

`std:profiles` (wide flange, channel, angle, tee, zed, rhs) · `std:roofs` (flat, shed, gable, hip, butterfly, sawtooth, folded plate) · `std:stairs` (flight, straight, dog-leg, spiral, helix, railing) · `std:windows` (window, door: an `opening` with a fill).

`std:layout` supplies `row` between endpoints by count or maximum spacing, `grid` by step, `around` a circle, `along` a polyline by distance with a tangent at each station, `posts` on a rectangle sharing corners, and `catalogue` on plinths with explicit sample keys. `polar` gives a 3D point and `member` sweeps a section between points. `std:windows.screen` makes a framed grid in XZ with optional panes independently of an opening.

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
