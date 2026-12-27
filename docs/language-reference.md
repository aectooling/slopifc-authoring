# The .slopifc language

Write one expression for the model. The compiler evaluates the source, resolves products and constraints, then writes IFC4. See the [API reference](api-reference.md) for the signatures in this build. The [house](../examples/house.slopifc) combines a joined perimeter, hosted openings, a floor and a room under a gable.

## First program

~~~slopifc
import "std:profiles" as sections

post = (height, width: 80mm) -> do
  tube = sections.rhs(width, 120mm, wall: 4mm)
  part(kind: :column, role: :column, material: "Steel", body: extrude(tube, height))
end

assemble(repeat(4, i -> post(3m) |> move(i * 2m, 0m)))
~~~

This writes four columns with one type and one representation map. To move the whole row to another storey, pipe the assembly into `place(on: level("First", 3m))`.

## Names and modules

An entry contains imports, immutable bindings and a final model expression. A library contains imports and bindings. The import `import "./sizes.slopifc" as sizes` makes `sizes.width` available if the library defines `width`. Names beginning with `_` stay private. Relative imports resolve from their own file and must stay inside the entry directory. Absolute paths and import cycles are errors.

### Records and bundled libraries

A record declaration binds a constructor. Give each field a symbol naming its type. Constructors require each named argument exactly once. Access a field through a dot, including on an imported value such as `sections.R80.width`. A field is data. It does not run a method or allow access to arbitrary implementation attributes.

Record field tags are `:text`, `:symbol`, `:bool`, `:integer`, `:scalar`, `:length`, `:angle`, `:level`, `:point2`, `:point3` and `:points2`. Points are length tuples. The last tag denotes a list of 2D points. Numbers without units cannot stand in for lengths. The Zig evaluator checks the fields on construction and rejects collections mixing distinct record declarations. Define a schema once and import it from each file that creates those rows.

| Import | Exports and working example |
|---|---|
| `std:profiles` | [RectTube, RoundTube and Tee](../lib/std/profiles.slopifc), section constructors and a mullion factory. [Mixed sections](../examples/components/sections.slopifc) use a local record for placement. |
| `std:windows` | [Casement and Station](../lib/std/windows.slopifc), stock sizes and a keyed schedule. [Casements](../examples/components/casements.slopifc) merge custom sizes into the catalogue. |
| `std:fittings` | [Bolt, Washer and Nut](../lib/std/fittings.slopifc). [Fixings](../examples/components/fixings.slopifc) place a bolt and washer assembly and an individual nut. Native bodies are schematic and unthreaded. |
| `std:roofs` | [Seven panel roofs](../lib/std/roofs.slopifc) and [walls following each roof](../examples/roofs.slopifc) |
| `std:stairs` | [Flights and railings](../lib/std/stairs.slopifc) and [four stairs between levels](../examples/stairs.slopifc) |
| `std:materials` | [Sample materials and a layered wall](../lib/std/materials.slopifc) |
| `std:schedules` | [Partition, Opening, Room, Placement and Tree](../lib/std/schedules.slopifc) are the residential row schemas. |
| `std:residential` | The built-in [detached-house solver](../zig/house.zig) resolves these rows into a complete building. |

### Editing stairs and roofs

In [Stairs](../examples/stairs.slopifc), raising the upper level adds risers as needed to stay within `max_riser`. The next floor supplies the final step. The dog-leg puts an odd extra riser in the lower flight. `going` sets the distance between straight nosings and `step` sets the angle between winding nosings. To draw another flight, supply `flight` with a function `walk(i, x, z)` returning a 3D point. The first nosing is at station 0, the first post at 0.5, and `x` runs from the left edge to the right looking uphill. Give `railing` the list of post feet.

In [Roofs](../examples/roofs.slopifc), the plan goes to the outside of the walls. To use a wall centreline plan instead, allow at least half the wall thickness for the overhang. The hip ridge follows the longer side and becomes a point on a square. The butterfly's `from` sets the valley height. Sawtooth and folded roofs divide the full depth including the overhang into equal bays.

~~~slopifc
import "std:roofs" as roofs

ground = level("Ground", 0m)
eaves = ground + 2.8m
plan = rect(6m, 6m)
cover = roofs.hip(plan, from: eaves, pitch: 30deg)
assemble(roof: cover, walls: walls(plan, 250mm, from: ground, to: cover))
~~~

### Residential kit

[Alder Lane](../examples/scratch/alder/README.md) uses the separate `std:residential` recipe and `std:schedules` records. Its entry ends with `kit.detached` and its plot supplies the identity namespace.

## Values and units

Use `#` for comments, double quotes for text, `true` and `false` for booleans and symbols such as `:roof` for choices. A pair of lengths is a plan point. A triple of lengths is a 3D point. Directions are triples of scalars or `:x`, `:y` and `:z`. Write `(-1, 0, 0)` for negative X.

Lengths take `mm` or `m` and angles take `deg`. Use bare numbers for scalars. Add and subtract compatible quantities, multiply or divide by a scalar, or divide like quantities to get a scalar. Numerical calculations use floating point.

| Function | Meaning |
|---|---|
| `sin cos tan(angle)`, `atan2(y, x)` | Scalars from angles and back. `atan2` takes two values of one dimension. |
| `sqrt(scalar)`, `abs min max(…)`, `mod(a, b)` | `abs`, `min`, `max`, `mod` keep the dimension. |
| `repeat(n, i -> x)` | Map with keys `"0"` … `"n-1"`. `i` counts from 0. `repeat(0, f)` is empty. |
| `filter(collection, f)` | Keeps order and keys. |
| `(a, b, c: 2m) -> …` | A parameter with a default. Pass defaults by name. |
| `runs(range, f, every: n?)` | Unbroken stretches where `f` is true, as a map `text(first)` → `(first, last)`. |
| `layers.thickness` | Readable, like any field. |

## Operators

Tightest first. Binary operators associate left unless marked once. Parentheses override precedence.

| Operators | Meaning |
|---|---|
| Calls, qualified names | Apply a named function or read an export |
| Unary `-` | Numeric negation |
| `* /` then `+ -` | Arithmetic |
| `<>` | Concatenate two text values or two lists of compatible element type. |
| `..` | Inclusive range, once |
| `\|>` | Insert the left value as argument one of the next call |
| `== != < <= > >=` | One comparison. Equality on compatible numbers, text, booleans or symbols only. |
| `not` then `and` then `or` | Boolean operations, short-circuit left to right |
| `->` | Introduce a function. Body extends right to the expression boundary. |

## Functions and collections

A pipe inserts the left value as the first argument, so `a |> f(b) |> g()` expands to `g(f(a, b))`. A function captures the bindings in scope at its definition. A `do` block returns its final expression. Required parameters come first and can be passed by position or name. Default arguments follow, accept overrides by name and may use earlier parameters. `if(test, yes, no)` evaluates only the chosen arm. The compiler checks compatible known dimensions in both arms.

Use lists for order and maps for identity. `map` and `filter` keep the keys of maps. A range includes both endpoints. A callback can unpack a tuple by declaring one parameter per element.

~~~slopifc
bays = runs(0..7, i -> i != 3)
assemble(bays |> map((first, last) ->
  part(kind: :beam, body: box((last - first + 1) * 2m, 150mm, 300mm))
    |> move(first * 2m, 0m)))
~~~

## Native member geometry

Coordinates are right-handed with +Z up. Geometric checks use a tolerance of 0.01 mm. For type sharing, compare lengths rounded to the nearest 0.01 mm so that equality is transitive. The shared geometry keeps the first part's dimensions. A solid has its own frame and is not in the model until a part holds it.

| Function | Meaning |
|---|---|
| `rectangle(w, d)`, `circle(d)`, `chs(d, wall:)` | Sections in XY, centred on the origin. |
| `profile(ring, holes: [ring or circle]?)` | A section from a counterclockwise 2D `ring([points])`, where it is drawn. Holes lie strictly inside. |
| `extrude(section, length)` | Along +Z from the section. |
| `box(w, d, h)` | One corner on the origin, filling +X +Y +Z. |
| `line(a, b)`, `arc(a, through, b)`, `polyline([points])` | Paths through 3D points. |
| `sweep(section, path, x:?)` | The section's origin follows the path, its Z along the path, its X toward `x:`. Round sections need no `x:`. On an arc `x:` is the normal of the arc's plane. A polyline takes round sections only; corners mitre. |
| `panel(points, thickness, edges: :square)` | A flat plate through 3D points. See below. |
| `frame(origin, z:, x:)` | Axes at a point: Z as given, X is `x:` squared to Z, Y = Z × X. |
| `move(x, dx, dy, dz?)` | Shifts a plan, a solid or a component. |
| `place(x, where?, turn:?, on:?)` | `where` is a point or a frame. `turn:` is about +Z, counterclockwise seen from above, applied before the shift, and only with a point. Placements nest; the inner one applies first. |

**Panel.** `points` are at least three 3D points in one plane, the first not repeated. They are one face. The panel grows by `thickness`, measured square to that face, toward the side from which the points run counterclockwise. A roof lists its underside counterclockwise seen from above and grows upward; a pane lists its inner face counterclockwise seen from outside. `:square` edges are square to the face. `:plumb` edges are vertical in the frame of the points, so sloping panels meet cleanly at ridges, hips and valleys.

## Products

The default identity namespace is the project name. Set `--identity` to keep it stable across project renames. An occurrence GlobalId depends on the namespace, key path and IFC class.

`part(code?, kind:, role:?, material:?, body:)`. `body` is a solid or a list of solids. `kind` picks the class from one table: `member beam column plate slab covering railing furniture stair_flight chimney fastener` (IfcMember … IfcMechanicalFastener). A new class is a new row. `role` is matched, ignoring case and underscores, against the class's PredefinedType (`:roof`, `:base_slab`, `:curtain_panel`). No match gives USERDEFINED with the role as ObjectType; no role gives NOTDEFINED.

Parts are **equal** when kind, role, material and body agree once the body's own pose is taken out: a straight sweep from `a` to `b` is an extrusion placed at `a`; a panel is a polygon placed at its first point. Equal parts share one type and one geometry, and the pose goes to the placement. A code names that type and keys its GlobalId. Without a code the type has no key, so its GlobalId comes from its content: a resize makes a new type while every occurrence keeps its own id.

`assemble` makes a **group**. A group only adds keys; wherever a component is expected a map of components is a group. Keys from `repeat` are positions: adding at the end keeps every id, adding at the start shifts them. Use named keys where position is not identity.

`aggregate(group, kind, role:?)` turns a group into one parent product: `stair roof curtain_wall assembly door window`. The parent has no geometry, sits at the group's origin and owns every product in the group. Aggregates nest. For a door the role fills OperationType (`:rolling_up`), for a window PartitioningType.

`properties(component, "Pset_X", {Field: value})` attaches a set. Text, true or false, a number, a length and an angle are accepted. On a group it reaches every product in it; an aggregate counts as its parent alone, and doors and windows in a wall are not reached, so give them their own. A second call with the same set merges; a repeated field is an error.

`cut(component, {key: ring})` cuts vertically through every product of the component that the ring overlaps in plan, the ring being read in the frame of the call. Each product cut gets its own opening, keyed `<product>/<key>`. A hole that belongs to a section (a tube, a bolt hole) goes in `profile`; a hole in a product (stair well, hatch, chimney) is a `cut`.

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

**Joins.** Two ends on one point make a corner: both walls run to the line through the crossing of their right faces and the crossing of their left faces. Equal walls give a mitre; unequal walls and layered walls use the same line. An end on another wall's centreline makes a T: it stops at that wall's nearer face and the other wall is unchanged. Joins are made in plan and hold over the full height.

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

### Materials and layers

The native Zig compiler accepts a text key, a measured record or a `material(...)` definition. Define the data in a project library, as in the [studio catalog](../examples/components/envelope/catalog.slopifc), and pass it to a constructor. All values in these examples are illustrative. Use verified project data for design.

~~~slopifc
import "std:materials" as stock
import "std:profiles" as profiles

steel = material("Studio steel", category: "Steel",
  density: 7850kg/m3, conductivity: 50W/mK, specific_heat: 470J/kgK,
  young_modulus: 210GPa, poisson_ratio: 0.3, yield_strength: 355MPa,
  appearance: rgb(34, 66, 76),
  properties: {StudioFinish: {PowderCoated: true, FilmThickness: 0.08mm}})

post = profiles.mullion("P1", profiles.R80, 3m, steel)
outside = stock.insulated_wall("Exterior", 90mm)
front = wall((0m, 0m), (6m, 0m), outside, from: level("Ground", 0m), to: level("Head", 3m))
assemble(front: front, support: post |> place((1m, 300mm, 0m)))
~~~

The only required argument to `material` is a nonblank text name. Use named arguments for all other fields. Omitted measurements remain absent. The compiler does no engineering analysis or inference from grade names.

#### Material units

Use the short field names with explicit units. Suffixes are case-sensitive and touch the number. Each compound unit is a single token. For example, `50W/mK` means 50 watts per metre kelvin. The slash in `50W/mK / 2` after the unit is ordinary division.

| Native record type | Suffixes | Equivalent expressions |
|---|---|---|
| `:pressure` | `Pa`, `kPa`, `MPa`, `GPa` | `210GPa == 210000MPa` |
| `:density` | `kg/m3`, `g/cm3` | `7.85g/cm3 == 7850kg/m3` |
| `:conductivity` | `W/mK` | `50W/mK / 2 == 25W/mK` |
| `:specific_heat` | `J/kgK`, `kJ/kgK` | `0.47kJ/kgK == 470J/kgK` |

Add, subtract or compare matching dimensions, scale by a scalar, or divide like dimensions to obtain a scalar. For example, `steel.young_modulus / 1GPa` gives `210`. A pressure cannot be assigned to density. `poisson_ratio` stays dimensionless.

The longer SI field names in the table below still accept plain SI numbers or a compatible measurement. Reading `steel.young_modulus_pa` gives the scalar `210000000000`. Reading `steel.young_modulus` gives a pressure. Both names address the same field, so assigning both is an error. IFC values are normalized to SI.

#### Material pipelines

The native compiler also accepts the [pipe form](../examples/components/materials/steel.slopifc). Each stage returns a new material. The input remains unchanged. The pipe supplies the first argument, so `base |> thermal(conductivity: 50W/mK)` is equivalent to `thermal(base, conductivity: 50W/mK)`.

~~~slopifc
base = material("Studio steel", category: "Steel")
  |> physical(density: 7850kg/m3)
  |> thermal(conductivity: 50W/mK, specific_heat: 470J/kgK)
  |> mechanical(young_modulus: 210GPa,
    poisson_ratio: 0.3, yield_strength: 355MPa)
  |> properties("StudioFinish", {PowderCoated: true})

steel = base
  |> appearance(rgb(34, 66, 76))
  |> properties("StudioFinish", {
    FilmThickness: 0.08mm,
    ColourCode: "Teal 04"
  })
part(kind: :plate, material: steel, body: box(1m, 1m, 10mm))
~~~

`physical`, `thermal` and `mechanical` each take at least one new measurement from their group. Use `appearance` once with an RGB colour. `properties(name, fields)` opens a project set or extends it. The example produces one StudioFinish set containing three properties. A duplicate key or measurement is an error, even if both values agree. To reuse a specification across different finishes, give each finished material its own name before using both in the same assembly.

| Argument | Constraint and unit | IFC4 property |
|---|---|---|
| `category` | Nonblank text | IfcMaterial.Category |
| `density` or `density_kg_m3` | Positive kg/m³ | Pset_MaterialCommon.MassDensity |
| `conductivity` or `conductivity_w_mk` | Positive W/(m·K) | Pset_MaterialThermal.ThermalConductivity |
| `specific_heat` or `specific_heat_j_kgk` | Positive J/(kg·K) | Pset_MaterialThermal.SpecificHeatCapacity |
| `young_modulus` or `young_modulus_pa` | Positive Pa | Pset_MaterialMechanical.YoungModulus |
| `poisson_ratio` | Dimensionless, strictly between 0 and 0.5 in this exporter | Pset_MaterialMechanical.PoissonRatio |
| `yield_strength` or `yield_strength_pa` | Positive Pa | Pset_MaterialSteel.YieldStress for category Steel, otherwise Slopifc_Mechanical.YieldStress |

`appearance: rgb(red, green, blue, opacity: 1)` accepts integer channels from 0 through 255 and optional opacity from 0 through 1. Zero is transparent. The exporter attaches the style to both the material representation and the solids. Style does not supply any physical measurements.

`properties:` takes a nonempty map of named, nonempty property sets. Nonblank text, Boolean, finite scalar, length and angle values become IfcText, IfcBoolean, IfcReal, IfcLengthMeasure in metres and IfcPlaneAngleMeasure in radians. The four material dimensions above also retain their IFC measure types and explicit SI units. For example, `|> properties("Trial", {Stress: 2MPa})` writes an IfcPressureMeasure of 2000000 Pa. Use project names. The prefix `Pset_` and the name `Slopifc_Mechanical` are reserved regardless of case. These properties describe the material and are shared by its users.

Each material name identifies one definition per assembly. The compiler rejects conflicting values, including a bare name reused with additional properties. Property order has no significance. `material_name(value)` returns the name for keys and schedules. A part has one material. Repeated part types share their IfcMaterial. The native [fittings](../lib/std/fittings.slopifc) and [profiles](../lib/std/profiles.slopifc) accept the same forms.

For a uniform wall or floor, supply a length and an optional `material:`. For a layered one, replace the length with `layers(name, [layer(material, thickness), ...])` and omit the separate material. The list must be nonempty with positive finite lengths. A construction name always refers to the same ordered materials and thicknesses. The sum sets the actual size. See the [complete studio](../examples/components/envelope/building.slopifc).

- `wall` and `walls` use local −Y to +Y, from right to left looking along the wall path. The first layer faces outside a counterclockwise rectangle. Each layer meets its neighbor at a mitre. Hosted openings span the full thickness.
- `slab` builds upward from the underside to the finished floor level. The last layer is on top.
- IFC export uses one styled solid per layer within a single wall or slab. Each occurrence has an IfcMaterialLayerSetUsage referencing a shared IfcMaterialLayerSet. The wall offset is minus half the total thickness on AXIS2. Floors start at zero on AXIS3.

Generic component assemblies generate separate layer solids. The [residential kit](#residential-kit) preserves its joined and clipped solids, assigns IFC layer sets and styles the visible face. Generic hip roofs, opening frames and glazing do not accept custom layer stacks.

**Compatibility with measured records.** The [catalog](../examples/components/materials/catalog.slopifc) and [frame](../examples/components/materials/frame.slopifc) show two member types sharing one material. This earlier form accepts exactly four fields by name and declared type, independent of declaration order and the name of the record constructor.

| Field | Type | Meaning |
|---|---|---|
| `name` | `:text` | Nonblank material identity within the assembly |
| `category` | `:text` | Nonblank IFC material category |
| `density_kg_m3` | `:scalar` | Positive finite mass density in kg/m³ |
| `conductivity_w_mk` | `:scalar` | Positive finite thermal conductivity in W/(m·K) |

The scalar units are part of the field contract. There is no implicit unit conversion. IfcRelAssociatesMaterial links the part types to this material.

## Project coordinates

The native compiler uses one fixed, right-handed model space. Every imported file shares the entry's origin. X and Y span the horizontal plane and +Z points up. Authored lengths have units. The native plan, IFC geometry, survey distances and preview readouts use metres. Coordinate alignment with another file requires the same origin, units and axis directions.

The [survey frame](../examples/components/survey-frame.slopifc) is a complete working example. This smaller project shows how the pieces fit together.

~~~slopifc
ground = level("Ground", 0m)
first = level("First", 3m)
axes = grid("Main", x: {A: 0m, B: 4m}, y: {"1": 0m, "2": 6m})
front = wall(axes.at("A", "1"), axes.at("B", "1"), 200mm,
  from: ground, to: first)
tie = control_mark("B1", axes.at("B", "1", ground), (1004m, 2000m, 12.5m))
site = survey_map(anchor: axes.at("A", "1", ground),
  easting: 1000m, northing: 2000m, elevation: 12.5m,
  grid_bearing: 0deg, crs: "Example site grid", checks: [tie])
assemble(front: front)
  |> project(grid: axes, levels: [ground, first], survey: site)
~~~

### Grids and local origins

- A grid has two orthogonal families of straight axes. Each family takes 2 to 512 distinct named offsets, sorted numerically. X offsets locate lines parallel to local Y. Y offsets locate lines parallel to local X. The optional `extension:` beyond the outer axes defaults to 600 mm. Use `grids: [a, b]` for multiple uniquely named grids, up to 64 per project.
- `axes.at("B", "1")` returns model XY. Supply a named level or an offset such as `first - 50mm` as a third argument for model XYZ. This is an absolute point. Use `place((x, y, 0m), on: first)` for a relative placement and explicit IFC storey membership. Avoid applying the same elevation twice.
- An optional `frame:` establishes a translated and rotated horizontal grid. For example, use `wing = frame((10m, 20m, 0m), z: (0, 0, 1), x: (0, 1, 0))` then pass `frame: wing` to the grid. Local X then points along model +Y. The frame must keep +Z upright. The grid drawing height comes from the frame origin or the optional `elevation:` length or level. It does not add to an intersection's level.
- The IFC4 writer emits an `IfcGrid` with `IfcGridAxis` polylines, a footprint and a building-relative placement. Members use resolved local placements. Changing a grid moves dependent geometry on rebuild. External IFC tools receive no live constraint or `IfcGridPlacement`. Radial and curved grids are outside this release.

### Storeys

Use `project(..., levels: [...])` to include reference storeys even when they have no products. Each level name has a single base elevation. The [storey rules](#levels-and-storeys) also apply to models without a project wrapper.

### Survey alignment

Attach one `survey_map` to an entry with `project(..., survey: site)`. The anchor can be any model XYZ point. Its corresponding surveyed point is given as easting, northing and height. The local model stays near zero. Use `to_survey(site, xyz)` and `to_model(site, enh)` to convert in either direction.

- Supply either `grid_bearing:`, measured clockwise from grid north to project +Y, or `second:` with a second control mark. Zero aligns +X with east and +Y with north. A positive 90° bearing maps +Y east and +X south. A second point determines heading only.
- `scale:` defaults to 1 and must be positive. IFC4 applies it equally on all three axes. For bearing θ, model X maps along (cos θ, −sin θ) and model Y along (sin θ, cos θ). Subtract the anchor, scale and rotate the difference, then add the surveyed position. The exported origin is the mapped position of model zero.
- `checks:` is a list of independent control marks. A mark takes a name, local XYZ and surveyed ENH. The second mark and all checks must agree within a 3D distance of `tolerance:` (default 1 mm). A failure stops export. The native plan and manifest record the signed residuals in metres. The solver never fits a scale or tilts Z.
- Optional `true_north:` measures the true north direction clockwise from model +Y. It is independent of the projected grid bearing. Optional `vertical_datum:` and `crs:` identify the survey reference. Without a CRS name the export uses the descriptive name “Local survey grid”. No authority code is inferred. Use surveyor-supplied projected coordinates. This release performs no latitude/longitude projection, datum conversion or CRS database lookup.
- IFC4 stores the mapping once with `IfcProjectedCRS` and `IfcMapConversion`. The site and geometry stay local. A residential plot's geographic elevation, if present, must agree with the survey height at local zero. Receiving software must support map conversion to display surveyed coordinates.
