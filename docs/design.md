# Design: a small general language

Written after recreating nine sample models (house, stairs, roofs, Farnsworth, curtain wall, warehouse, diagrid, dome, lattice).
The old compiler contained one hard-coded house and one hard-coded box. This design replaces both with a few parts that compose.

## Rules

1. **No building lives in Zig.** Zig knows geometry, joins and IFC. Roof forms, stairs, sections, windows and furniture are `.slopifc` libraries that a user can open, copy and change.
2. **One way to do a thing.** A special case earns its place only if the general form is unreadable.
3. **A valid number gives a valid model or an error that names the reason and the line.** Never a silent mismatch.
4. **Keys are identity.** GlobalId comes from the namespace, the key path and the class slot. Never from size, order or position.
5. **The reference documents only what compiles.** Every code block in it runs in the tests.

No compatibility with 0.6 is needed. Remove what this replaces.

## Values

Existing literals, pipes, functions, `do` blocks, records, maps, lists, levels, materials and layers stay. Added:

| Function | Meaning |
|---|---|
| `sin cos tan(angle)`, `atan2(y, x)` | Scalars from angles and back. `atan2` takes two values of one dimension. |
| `sqrt(scalar)`, `abs min max(…)`, `mod(a, b)` | `abs`, `min`, `max`, `mod` keep the dimension. |
| `repeat(n, i -> x)` | Map with keys `"0"` … `"n-1"`. `i` counts from 0. `repeat(0, f)` is empty. |
| `filter(collection, f)` | Keeps order and keys. |
| `runs(range, f, every: n?)` | Unbroken stretches where `f` is true, as a map `text(first)` → `(first, last)`. |
| `layers.thickness` | Readable, like any field. |

A direction is `:x :y :z` (or `:-x` written as `(-1, 0, 0)`) or a triple of scalars. `assemble` accepts a map or named members; empty groups vanish; an empty model is an error.

## Solids and profiles

Lengths, right-handed, +Z up.

| Function | Meaning |
|---|---|
| `box(w, d, h)` | Corner at the origin. |
| `rectangle circle rhs chs profile(ring, holes: [ring or circle])` | Sections, centred except `profile`. |
| `extrude(section, length)` | Along +Z. |
| `sweep(section, path, x:?)` | Line, arc or polyline. Corners mitre. `x:` optional for round sections. |
| `panel(points, thickness, edges: :square or :plumb)` | Flat polygon given by 3D points, thickened away from its counterclockwise face normal's back, so `points` lie on the top face. `:plumb` gives vertical edges (roofs). |
| `subtract(solid, solid)` | Boolean cut inside one body. |
| `move`, `place` | `place(x, (x, y, z), turn: angle?, on: level?)` or `place(x, frame, on: level?)`. Work on solids and components alike. |

A body may be a list of solids.

## Products

`part(code?, kind:, role:?, material:?, body:, name:?)`. `kind` picks the IFC class from one table: `member beam column plate slab roof covering railing furniture footing pile stair_flight ramp_flight chimney door window curtain_wall fastener proxy`. `role` is the class's PredefinedType, or USERDEFINED plus ObjectType if the schema has no such value. Without a code, equal parts share a type and geometry automatically. A code only names the type.

`aggregate(group, kind, role:?)` turns a group into one parent product: `stair roof curtain_wall assembly railing door`. Plain `assemble` only adds keys.

`properties(component, "Pset_X", {…})` attaches a set to the products it names. `cut(component, {key: ring or solid})` makes keyed openings: a ring cuts straight through in plan. On an aggregate it cuts the children it touches.

## Architecture

| Function | Meaning |
|---|---|
| `wall(a, b, thickness or layers, from:, to:, material:?)` | Straight, on its centreline. |
| `walls(plan, thickness or layers, from:, to:, material:?)` | One wall for each side of a `rect` or `ring`, corners joined. Keys `south east north west` for `rect`, `"1"`… for `ring`. |
| `join(group)` | Joins walls of the group whose axes meet: mitred corners, T ends stop at the face. |
| `host(wall or walls, …)` | Doors and windows by key. |
| `slab(plan, thickness or layers, top:, material:?)` | |
| `space(plan, name, from:, to:)` | |

`from:` and `to:` take a level, a level ± length, or **a roof**: any component whose flat `:roof` slabs lie above. The wall is trimmed to the underside (`to:`) or starts on the upper face (`from:`). The roof is read in the wall's own coordinates, so it is a plain reference and draws nothing.

Several storeys, any plan and any number of buildings are normal. There is no shell with a built-in floor and roof.

## Libraries, in slopifc

`std:profiles` (wide flange, channel, angle, tee, zed) · `std:roofs` (flat, shed, gable, hip, butterfly, sawtooth) · `std:stairs` (straight, dog-leg, spiral, railing) · `std:windows` · `std:fittings` · `std:materials` · `std:furniture`.

## Limits and errors

- Limits count finished products (default 1,000,000) and total work, never how the program is written.
- Every record made by a call keeps `at: ?Span` (file, line, column of that call). Every product keeps the span of the call that made it.
- An error has a location, the key path if there is one, the values involved, and what would be accepted:
  `ground/south/kitchen: window head 2.2 m is 100 mm above the wall top 2.1 m`.

## What goes

`std:residential`, `std:schedules`, `house.zig`, `lower.zig`, `design.zig`, `residential_materials.zig`, `shell.zig`, the `floor` and `roof` builtins, mandatory part codes, and every chapter of the reference that describes something the compiler cannot do. Alder Lane is written again in the plain language first. If that is awkward, the language is wrong.

## Target

```slopifc
# A small house. Change any number.
import "std:roofs" as roofs

length = 8m
depth = 5m
pitch = 35deg
ground = level("Ground", 0m)
eaves = ground + 2.6m

plan = rect(length, depth)
cover = roofs.gable(plan, 250mm, from: eaves, pitch: pitch, overhang: 500mm, material: "Slate")

assemble(
  walls: plan |> walls(300mm, from: ground, to: cover, material: "Brick")
    |> host(south: {door: door(1m) |> at(3.5m), kitchen: window(1.6m) |> at(1m)}),
  floor: plan |> slab(200mm, top: ground, material: "Concrete"),
  roof: cover,
  room: plan |> space("Living room", from: ground, to: cover))
```
