# The .slopifc language

Write one expression for the model. The compiler evaluates the source, resolves products and constraints, then writes IFC4. See the [API reference](api-reference.md) for the signatures in this build. The [house](../examples/house.slopifc) combines a joined perimeter, hosted openings, a floor and a room under a gable.

The [fundamentals](../examples/fundamentals) show one piece of the language each, in a few lines that you can change in the [playground](../editors/web/README.md).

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

### Limits for a number

~~~slopifc
storeys = 20 in 4 .. 40
rise = 3.15m in 2.6m .. 4.5m
assemble(tower: part(kind: :column, role: :column, material: "Concrete", body: box(6m, 6m, storeys * rise)))
~~~

A plain number at the top level of a file can have limits, both included. The [playground](../editors/web/README.md) shows them beside the number, and a number outside them is an error everywhere. Write the limits as plain numbers in the same unit. The binding itself is the number, so limits do not change the model. `in` stays free as a name.

### Records and bundled libraries

A record declaration binds a constructor. Give each field a symbol naming its type. Constructors require each named argument exactly once. Access a field through a dot, including on an imported value such as `sections.R80.width`. A field is data. It does not run a method or allow access to arbitrary implementation attributes.

Record field tags are `:text`, `:symbol`, `:bool`, `:integer`, `:scalar`, `:length`, `:area`, `:volume`, `:angle`, `:pressure`, `:density`, `:conductivity`, `:specific_heat`, `:level`, `:point2`, `:point3` and `:points2`. Points are length tuples. The last tag denotes a list of 2D points. Numbers without units cannot stand in for lengths. The Zig evaluator checks the fields on construction and rejects collections mixing distinct record declarations. Define a schema once and import it from each file that creates those rows.

| Import | Exports and working example |
|---|---|
| `std:layout` | [Rows, grids, circles, path stations, posts, catalogues and members](../lib/std/layout.slopifc) |
| `std:solids` | [Rings for lofts, tapers, cones, arches, domes, a thickened outline and a mirror](../lib/std/solids.slopifc), each a few lines over `loft` and `revolve` |
| `std:runs` | [Pipes and ducts](../lib/std/runs.slopifc) along a line, with bends, tees and joined ends, and [a washroom](../examples/pipes.slopifc) that uses them |
| `std:fill` | [Tiles, lines and joists](../lib/std/fill.slopifc) cut to an outline, and [a room](../examples/fill.slopifc) that uses them |
| `std:profiles` | [RectTube, RoundTube and Tee](../lib/std/profiles.slopifc), section constructors and a mullion factory. |
| `std:windows` | [Casement and Station](../lib/std/windows.slopifc), stock sizes and a keyed schedule. [Casements](../examples/components/windows.slopifc) merge custom sizes into the catalogue. |
| `std:fittings` | [Bolt, Washer and Nut](../lib/std/fittings.slopifc). [Fixings](../examples/components/bolts.slopifc) place a bolt and washer assembly and an individual nut. Native bodies are schematic and unthreaded. |
| `std:roofs` | [Seven panel roofs and one over any outline](../lib/std/roofs.slopifc) and [walls following each roof](../examples/roofs.slopifc) |
| `std:stairs` | [Flights and railings](../lib/std/stairs.slopifc) and [four stairs between levels](../examples/stairs.slopifc) |
| `std:materials` | [Sample materials and a layered wall](../lib/std/materials.slopifc) |

### Repeating pieces and framing screens

~~~slopifc
import "std:layout" as layout
import "std:windows" as win

a = (0m, 0m, 0m)
b = (4m, 0m, 0m)
path = [a, b, b + (0m, 3m, 0m)]
foot = part(kind: :footing, role: :pad_footing, body: box(300mm, 300mm, 100mm, centred: true))
screen = win.screen(1.9m, 1m, columns: 4, rows: 2, bar: 35mm, pane: 0mm)
assemble(
  bases: layout.along(path, 1m, (p, d) -> foot |> place(frame(p, z: :z, x: d))),
  posts: layout.row(layout.member(a, (0m, 0m, 1.2m), circle(70mm), "Steel", role: :post), a, b, n: 3),
  screens: layout.row(screen, (50mm, 0m, 150mm), (2050mm, 0m, 150mm), n: 2))
~~~

- `row(piece, a, b)` includes both endpoints and divides the span evenly. Set `spacing:` for a maximum gap (default 1 m) or `n:` for an exact count. One copy goes at a. `grid(columns, rows, dx, dy, piece)` starts at the origin with keys column then row.
- `polar(radius, angle, z)` returns an XYZ point. `around(piece, n, radius: 0m, start: 0deg)` turns each copy to face out along its local X.
- `along(points, spacing, fn)` calls `fn(point, direction)` every spacing from the start, including the last point if reached exactly. Bends use the outgoing tangent. Keys are segment then local station. `posts(piece, width, depth, spacing: 2m)` divides each rectangle side evenly and places one post at each corner.
- `catalogue([("oak", oak), ("steel", steel)], base)` places keyed samples on copies of a plinth. Set `columns:`, `dx:` and `dy:` to change the default three columns and 3 m by 9 m steps. Reordering the list preserves the sample keys.
- `member(a, b, section, material)` sweeps between XYZ points. Choose `role:`, `kind:` and the direction `x:` across the section as needed.
- `win.screen(width, height)` starts at the lower left in XZ, centred in depth. Choose `columns:`, `rows:`, `material:` and `bar:`. Rails default to the same width. Use `rail:` for another height. Set `glass:` for pane material, `pane:` for thickness (zero omits panes) and `pane_y:` for an offset from the centre.
- `win.curtain(points, height)` is a glazed wall along a line of plan points, with one mitred mullion at each corner whatever its angle. Each side is divided evenly into bays of at most `spacing:`. `transoms:` lists the heights of the rails between bottom and top. `closed: true` joins the last point to the first, as for `outline.points`. `pane:` is a function `(width, height, side, bay, row)` that fills a cell: a panel, a door, or `{}` for nothing. The [showroom](../examples/showroom.slopifc) uses it.
- `bow(a, b, c, spacing: 1m)` gives points on the arc from `a` through `b` to `c`. Panes and walls between them stay flat.

### Editing stairs and roofs

In [Stairs](../examples/stairs.slopifc), raising the upper level adds risers as needed to stay within `max_riser`. The next floor supplies the final step. The dog-leg puts an odd extra riser in the lower flight. `going` sets the distance between straight nosings and `step` sets the angle between winding nosings. To draw another flight, supply `flight` with a function `walk(i, x, z)` returning a 3D point. The first nosing is at station 0, the first post at 0.5, and `x` runs from the left edge to the right looking uphill. Give `railing` the list of post feet.

In [Roofs](../examples/roofs.slopifc), the plan goes to the outside of the walls. To use a wall centreline plan instead, allow at least half the wall thickness for the overhang. The hip ridge follows the longer side and becomes a point on a square. The butterfly's `from` sets the valley height. Sawtooth teeth divide the depth of the plan, and a flat eave covers the north overhang. Folds divide the full depth including the overhang.

~~~slopifc
import "std:roofs" as roofs

ground = level("Ground", 0m)
eaves = ground + 2.8m
plan = rect(6m, 6m)
cover = roofs.hip(plan, from: eaves, pitch: 30deg)
assemble(roof: cover, walls: walls(plan, 250mm, from: ground, to: cover))
~~~

`over` takes any outline and works out the ridges, hips and valleys. Give one pitch for all edges, or a list with one for each edge in the order of the corners. `90deg` makes that edge a gable.

~~~slopifc
import "std:roofs" as roofs

eaves = level("Ground", 0m) + 2.8m
plan = ring([(0m, 0m), (10m, 0m), (10m, 5m), (5m, 5m), (5m, 11m), (0m, 11m)])
plan |> roofs.over(eaves, [40deg, 90deg, 40deg, 40deg, 90deg, 40deg], overhang: 500mm)
~~~

- The underside passes over the outline at `from`, so a longer overhang hangs lower and the ridge stays where it is. `overhang:` also takes a list.
- Where pitches differ, equal overhangs end at different heights. For level eaves give the steeper edge `overhang * tan(pitch) / tan(steeper)`, as the [farmhouse](../examples/farmhouse.slopifc) does.
- All slopes are equally deep when measured plumb, so their tops meet. `thickness:` is that of the flattest one.
- Keys are the edges: `"0"`, `"1"` … for a ring, `south east north west` for a rect. A gable has no key. Two edges in one line whose slopes meet become one slab, with the key of the first.
- Two neighbouring edges in one line need the same pitch.

It is built on `slopes(outline, pitch, overhang:)`, which returns a list of `(key, pitch, points)` for your own slabs, linings or rafters. Points are 3D, with z = 0 at the outline.

### A house in several files

[Alder Lane](../examples/alder/house.slopifc) combines ordinary components. Change the dimensions, colours, roof pitch or stair count at the top of [datums.slopifc](../examples/alder/lib/datums.slopifc). For example, set `pitch = 25deg` to lower the ridge. The [roof](../examples/alder/lib/roof.slopifc) adjusts the dormer cheeks and chimney, and the [walls](../examples/alder/lib/walls.slopifc) lower the loft windows to fit. Set `garage = false` to remove the garage, its connecting door and driveway.

## Values and units

Use `#` for comments, double quotes for text, `true` and `false` for booleans and symbols such as `:roof` for choices. A pair of lengths is a plan point. A triple of lengths is a 3D point. Directions are triples of scalars or `:x`, `:y` and `:z`. Write `(-1, 0, 0)` for negative X.

Lengths take `mm` or `m`, areas `mm2` or `m2`, volumes `mm3` or `m3`, and angles `deg`. Use bare numbers for scalars. Add and subtract compatible values, scale by a scalar, or divide like dimensions to get a scalar. Numerical calculations use floating point.

`6m * 3m` gives `18m2`. Multiply by `300mm` on either side to get `5.4m3`. Divide a volume by an area for a length, or by a length for an area. `18m2 / 3m` gives `6m` and `sqrt(9m2)` gives `3m`. Record fields can specify `:area` and `:volume`.

| Function | Meaning |
|---|---|
| `sin cos tan(angle)`, `atan2(y, x)` | Scalars from angles and back. `atan2` takes two values of one dimension. |
| `sqrt(scalar)`, `sqrt(area)`, `abs min max(…)`, `mod(a, b)` | `abs`, `min`, `max`, `mod` keep the dimension. |
| `lerp(a, b, t)` | Interpolate matching numbers or points at scalar fraction t. A midpoint uses 0.5. |
| `abs(v)`, `direction(v)` | Vector length in the original units and unit vector as scalars. Zero has no direction. |
| `count(list)`, `scan(list, initial, fn)` | List length and successive values of `fn(previous, item)`, starting with the initial value. |
| `repeat(n, i -> x)` | Map with keys `"0"` … `"n-1"`. `i` counts from 0. `repeat(0, f)` is empty. |
| `filter(collection, f)` | Keeps order and keys. |
| `(a, b, c: 2m) -> …` | A parameter with a default. Pass defaults by name. |
| `runs(range, f, every: n?)` | Unbroken stretches where `f` is true, as a map `text(first)` → `(first, last)`. |
| `layers.thickness` | Readable, like any field. |

Points add and subtract coordinate by coordinate. Use `p + (0m, 0m, 1m)` to lift a point and `(b - a) * 0.5` for half the displacement. Pairs and triples stay separate. Coordinates must all be lengths or all scalars. Multiply by a scalar on either side, divide lengths by a length to get scalars, or scale a direction by a length. Read coordinates with `.x`, `.y` and in 3D `.z`.

## Operators

Tightest first. Binary operators associate left unless marked once. Parentheses override precedence.

| Operators | Meaning |
|---|---|
| Calls, fields and indexing | Read `size(2).x` or `rows[i][j]` from left to right |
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

Use lists for order and maps for identity. List indices are integers from zero through `count(list) - 1`. Use `lookup(map, key)` for text keys. Ranges can start below zero, as in `-1..1`. Concatenation binds before the pipe, so `[a] <> (1..2) |> map(f)` maps the whole list. Write `[a] <> (1..2 |> map(f))` to transform only the range.

`map` and `filter` keep the keys of maps. A range includes both endpoints. A callback can unpack a tuple by declaring one parameter per element. With a default, as in `points |> map((x, y, z: 0m) -> (x, y, z))`, it takes pairs and triples.

~~~slopifc
bays = runs(0..7, i -> i != 3)
assemble(bays |> map((first, last) ->
  part(kind: :beam, body: box((last - first + 1) * 2m, 150mm, 300mm))
    |> move(first * 2m, 0m)))
~~~

## Native member geometry

For a sloping member with a web, use `layout.upright(a, b, section, "Steel", kind: :beam)` from `std:layout`. Section X is level and points left looking along the span. Section Y points up in the web plane. Pass `x:` for a vertical member or to control roll. Existing `layout.member` keeps its axis rule. The linter flags recognised directional sections without `x:` as `W_MEMBER_AXIS`.

Coordinates are right-handed with +Z up. Geometric checks use a tolerance of 0.01 mm. For type sharing, compare lengths rounded to the nearest 0.01 mm so that equality is transitive. The shared geometry keeps the first part's dimensions. A solid has its own frame and is not in the model until a part holds it.

| Function | Meaning |
|---|---|
| `rectangle(w, d)`, `circle(d)`, `chs(d, wall:)` | Sections in XY, centred on the origin. `move(dx, dy)` shifts any section. |
| `profile(ring, holes: [ring or circle]?)` | A section from a 2D `ring([points])`, where it is drawn. Holes are rings or circles, moved to their place, strictly inside and clear of each other. |
| `extrude(section, length)` | Along +Z from the section. |
| `box(w, d, h, centred: false)` | Fill +X +Y +Z. With `centred: true`, the centre of the bottom face is at the origin. |
| `line(a, b)`, `arc(a, through, b)`, `polyline([points])`, `curve([points])` | Paths through 3D points. A polyline has corners, a curve passes smoothly through its points. Either is a closed loop when its last point repeats its first. |
| `sweep(section, path, x:?)` | The section's origin follows the path, its Z along the path, its X toward `x:`. Round sections need no `x:`. On an arc `x:` is the normal of the arc's plane. See below. |
| `revolve(section, angle: 360deg)` | Turns a section about its own Y axis. The solid has that axis on Z and starts in its XZ plane, turning counterclockwise seen from above. |
| `loft(sections)` | A body through sections of 3D points. See below. |
| `surface(rows, thickness)` | A curved skin through a grid of 3D points. See below. |
| `subtract(solid, cuts)` | The solid without one solid or a list of them. See below. |
| `panel(points, thickness, edges: :square)` | A flat plate through 3D points. See below. |
| `frame(origin, z:, x:)` | A plane, as axes at a point: Z as given, X is `x:` squared to Z, Y = Z × X. Read `plane.origin` as a point and `plane.x`, `plane.y`, `plane.z` as unit directions. |
| `move(x, dx, dy, dz?)`, `move(x, v)` | Shifts a plan, a section, a solid, a component or a frame, by lengths or by one pair or triple of lengths. |
| `place(x, where?, from:?, turn:?, about:?, on:?)` | `where` is a point or a frame. `from:` is the point or frame of `x` that lands there. `turn:` follows the right-hand rule about +Z by default. Set `about: :x`, `about: :y` or another direction to tilt before translating. Without a point it turns about the origin. A frame already specifies the rotation. Placements nest; the inner one applies first. |

**Own axes and surrounding axes.** Every solid and component is drawn in its own axes. `move` and `place` put it into the axes of the group around it. Steps read from left to right, and each one acts in the axes of the group. Before a `place` the two sets of axes still coincide, so `move` before `place` moves along the object's own axes. After it they differ: `move` after `place` moves along the group's.

~~~slopifc
bar = part(kind: :beam, material: "Steel", body: box(2m, 100mm, 100mm))
assemble(
  # 1 m along the bar itself, which then points along the group's Y.
  own: bar |> move(1m, 0m) |> place((0m, 0m, 0m), turn: 90deg),
  # Turned first, then 1 m along the group's X.
  group: bar |> place((0m, 0m, 0m), turn: 90deg) |> move(1m, 0m))
~~~

**Plane to plane.** `place(b, target, from: source)` carries `source`, a frame or a point in `b`'s own axes, onto `target`. A frame lands axis on axis, so the transform of `b` is target × inverse(source). With a point as target the order is: `source` goes to the origin (a frame with its axes on X, Y and Z), then `turn:` turns about the origin, then the shift to the point. Without a target, `source` stays on the origin. With `on:` the target counts from the level, as always.

**Moving a plane.** `move` and `place` take a frame and give a frame, with the meaning they have for a component: `plane |> move(0m, 0m, 3m)` rises along the Z around it, not along its own. A frame belongs to no storey, so it takes no `on:`.

~~~slopifc
steel = "Steel"
plate = part(kind: :plate, material: steel, body: box(200mm, 200mm, 10mm, centred: true))
# The underside of the plate, facing out of it.
under = frame((0m, 0m, 0m), z: (0, 0, -1), x: :x)
wall = frame((0m, 0m, 1m), z: (0, -1, 0), x: :x)
step = (0m, 0m, 3m)
assemble(
  # Face to face: the underside's Z runs against the wall's Z.
  low: plate |> place(frame(wall.origin, z: -wall.z, x: wall.x), from: under),
  high: plate |> place(wall |> move(step)),
  corner: plate |> place((1m, 0m, 0m), from: (100mm, 100mm, 0m), turn: 30deg))
~~~

**Sweep.** On a polyline or a curve the section stands at every point square to the path there, its X toward `x:`, and the faces between two points are straight. A corner mitres: the section there lies in the plane that halves the corner, stretched so each leg keeps its size. On a path in one plane with `x:` square to that plane or in it, every leg is an exact prism. Any section follows any path; holes follow too.

**Loft.** `sections` are two or more rings of 3D points with the same count of at least three. Point k of a ring joins point k of the next, by a flat face or, where the four points are not in one plane, by four triangles around their mean point. The first and the last ring are flat and closed by a face. A ring whose points coincide in one point or on one line needs no face, so a body may end in a tip or an edge; a single point may be written in place of such a ring. When the last ring repeats the first, the body is a closed loop. Rings may run either way round, all the same way.

**Surface.** `rows` are two or more rows of 3D points with the same count of at least two. They are one face of the skin. It grows by `thickness` toward the side from which each row reads from left to right and the rows follow from bottom to top: rows listed from south to north, each from west to east, grow upward. Thickness is measured at each point along the mean normal of the faces around it. A cell of four points in one plane is one face, else four triangles around their mean point. Rows that end on their first point close the skin around; a last row that repeats the first closes it the other way; a row of one repeated point is a pole.

**Subtract.** The cuts are solids in the frame the solid has at that point of the pipe: a move before `subtract` moves the solid alone, a move after it moves both. Cuts may touch or pass through faces. The compiler checks that each cut reaches the solid's box. It does not form the difference; the program that reads the file does.

**Points that coincide** within 0.01 mm are one point. Faces without area vanish. What remains must be closed and enclose a volume.

**Curves.** A curve is drawn with straight segments whose ends lie on it. A segment strays at most 2 mm from the curve and turns at most 22.5°: an arc of radius r and angle a takes ⌈a / min(22.5°, 2·acos(1 − 2 mm / r))⌉ segments. A full circle has 16 sides up to a diameter of 208 mm, 36 at 1 m and 112 at 10 m. The preview draws arcs, round sections and revolved solids by the same rule; the file keeps them exact. `curve` is a centripetal Catmull-Rom spline.

**Panel.** `points` are at least three 3D points in one plane, the first not repeated. The plane is that of the first three points that are not in one line. They are one face. The panel grows by `thickness`, measured square to that face, toward the side from which the points run counterclockwise. A roof lists its underside counterclockwise seen from above and grows upward; a pane lists its inner face counterclockwise seen from outside. `:square` edges are square to the face. `:plumb` edges are vertical in the frame of the points, so sloping panels meet cleanly at ridges, hips and valleys.

### Bodies from points

`loft` joins rings point to point, `surface` grows a grid into a skin, and `sweep` carries any section along corners or a smooth curve. `std:solids` holds the rings and outlines that come up most.

~~~slopifc
import "std:solids" as solids

steel = material("Steel", appearance: rgb(92, 104, 112))
# A hopper narrows from a square mouth to a round spout: both rings have sixteen points.
mouth = (0 .. 15) |> map(i -> do
  side = floor_count(i / 4)
  t = mod(i, 4) / 4
  corners = [(-600mm, -600mm), (600mm, -600mm), (600mm, 600mm), (-600mm, 600mm), (-600mm, -600mm)]
  p = lerp(corners[side], corners[side + 1], t)
  (p.x, p.y, 900mm)
end)
spout = (0 .. 15) |> map(i -> (150mm * cos(i * 22.5deg - 135deg), 150mm * sin(i * 22.5deg - 135deg), 0m))
# A fin turns a quarter on its way up.
fin = (0 .. 24) |> map(i -> do
  a = i * 90deg / 24
  corner = (x, y) -> (x * cos(a) - y * sin(a), x * sin(a) + y * cos(a), i * 125mm)
  [corner(-300mm, -40mm), corner(300mm, -40mm), corner(300mm, 40mm), corner(-300mm, 40mm)]
end)
# A shell sags between its corners. Rows run south to north, each west to east, so it grows upward.
shell = (0 .. 12) |> map(j -> (0 .. 12) |> map(i -> do
  x = i / 6 - 1
  y = j / 6 - 1
  (x * 3m, y * 3m, 2.4m + 600mm * (x * x - 1) * (y * y - 1))
end))
grip = (0 .. 8) |> map(i -> (1.2m * cos(i * 45deg), 1.2m * sin(i * 45deg), 900mm + i * 350mm))
assemble(
  hopper: part(kind: :member, role: :hopper, material: steel, body: loft([spout, mouth])),
  column: part(kind: :column, material: "Concrete", body: solids.taper(600mm, 600mm, 300mm, 300mm, 3m)) |> move(3m, 0m),
  spire: part(kind: :member, material: steel, body: solids.cone(800mm, 0m, 2.4m)) |> move(5m, 0m),
  fin: part(kind: :member, material: steel, body: loft(fin)) |> move(7m, 0m),
  roof: part(kind: :slab, role: :roof, material: "Concrete", body: surface(shell, 80mm)) |> move(3m, 6m),
  handrail: part(kind: :railing, role: :handrail, material: "Oak",
    body: sweep(rectangle(60mm, 40mm), curve(grip), x: :z)) |> move(9m, 0m),
  kerb: part(kind: :member, role: :kerb, material: "Concrete", body: sweep(rectangle(150mm, 300mm),
    polyline([(0m, 0m, 0m), (4m, 0m, 0m), (4m, 3m, 0m), (0m, 3m, 0m), (0m, 0m, 0m)]), x: :z)) |> move(11m, 0m))
~~~

A polyline or curve whose last point repeats its first is a closed loop, as the kerb is. On a path that leaves its plane, a leg whose two ends disagree about `x:` twists between them. Give such a leg its own sweep to keep it a prism.

### Turned and cut solids

`revolve` turns a section about its own Y axis. `subtract` takes solids out of a solid. A shaped opening takes one section in place of a width and a height.

~~~slopifc
import "std:solids" as solids

oak = material("Oak", appearance: rgb(150, 110, 70))
# Draw half the baluster with X as its radius and Y as its height.
turned = profile(ring([(0mm, 0mm), (40mm, 0mm), (40mm, 60mm), (18mm, 120mm), (30mm, 420mm),
  (16mm, 760mm), (36mm, 840mm), (36mm, 900mm), (0mm, 900mm)]))
# A mortise, a recess that touches two faces and a bore through the whole beam.
beam = box(2.4m, 140mm, 240mm) |> subtract([
  box(120mm, 50mm, 150mm) |> move(600mm, 45mm, 90mm),
  box(200mm, 140mm, 60mm) |> move(2.2m, 0m, 180mm),
  sweep(circle(30mm), line((1.5m, -10mm, 120mm), (1.5m, 150mm, 120mm)))])
plate = profile(ring([(0mm, 0mm), (300mm, 0mm), (300mm, 200mm), (0mm, 200mm)]),
  holes: [circle(22mm) |> move(50mm, 50mm), circle(22mm) |> move(250mm, 50mm),
    circle(22mm) |> move(50mm, 150mm), circle(22mm) |> move(250mm, 150mm)])
ground = level("Ground", 0m)
head = solids.arch(1m, 2.2m)
leaf = part(kind: :plate, role: :leaf, material: oak,
  body: extrude(profile(ring(head)), 44mm) |> place(frame((0m, 22mm, 0m), z: (0, -1, 0), x: :x)))
  |> aggregate(:door)
assemble(
  baluster: part(kind: :member, role: :baluster, material: oak, body: revolve(turned)),
  bowl: part(kind: :furniture, role: :bowl, material: oak, body: solids.dome(400mm, 12mm)
    |> place(frame((1m, 0m, 200mm), z: (0, 0, -1), x: :x))),
  beam: part(kind: :beam, material: oak, body: beam) |> move(0m, 1m),
  plate: part(kind: :plate, material: "Steel", body: extrude(plate, 12mm)) |> move(0m, 2m),
  front: wall((0m, 4m), (5m, 4m), 300mm, from: ground, to: ground + 3m, material: "Brick")
    |> host({door: opening(profile(ring(head)), fill: leaf) |> at(1.5m),
      eye: opening(circle(700mm), sill: 1.6m) |> at(3.6m)}))
~~~

The cuts stand in the frame the solid has where `subtract` is written, so the beam above moves with its mortise. The compiler checks only that each cut reaches the solid. Mirroring is not a word: mirror the points with `solids.mirror` or `map((x, y) -> (-x, y))`, since rings and lofts take either winding.

## Products

An occurrence GlobalId depends on its namespace, key path and IFC class. Set `project(identity: "quay-structure")` on the entry to keep IDs stable through file renames and title edits. Give independent models different keys. An explicit `--identity` takes precedence. Without either, `build` warns and uses the `--project` title or, by default, the entry filename without its extension. If you have already issued a model, copy the `identity` from its `manifest.json` into the project declaration to preserve those IDs. See the [identity example](../examples/fundamentals/identity.slopifc).

`part(code?, kind:, role:?, material:?, body:, nominal_diameter:?, nominal_length:?)`. `body` is a solid or a list of solids. `kind` picks a class from the [IFC4 table of kinds and roles](api-reference.md#ifc4-product-classes). `role` is matched, ignoring case and underscores, against the class's PredefinedType (`:roof`, `:base_slab`, `:curtain_panel`). No match gives USERDEFINED with the role as ObjectType; no role gives NOTDEFINED. IfcCivilElement has only ObjectType for a role.

Parts are **equal** when kind, role, material, nominal dimensions and body agree once the body's own pose is taken out: a straight sweep from `a` to `b` is an extrusion placed at `a`; a panel is a polygon placed at its first point. Equal parts share one type and one geometry, and the pose goes to the placement. A code names that type and keys its GlobalId. Without a code the type has no key, so its GlobalId comes from its content: a resize makes a new type while every occurrence keeps its own id.

`named_profile(section, "WF500")` shares one named section across extrusions and straight sweeps of [different cut lengths](../examples/components/stock.slopifc). A profile name must always refer to the same section. Different finished lengths need distinct part codes if you supply them. For `:fastener` and `:reinforcing_bar`, `nominal_diameter:` and `nominal_length:` take positive lengths. Omit unknown values.

`assemble` makes a **group**. A group only adds keys; wherever a component is expected a map of components is a group. Keys from `repeat` are positions: adding at the end keeps every id, adding at the start shifts them. Use named keys where position is not identity.

`aggregate(group, kind, role:?, code:?)` turns a group into one parent product. Use it for stairs, roofs, curtain walls, assemblies, doors and windows. Ramps, transport elements and distribution equipment can be parts or parents. The parent has no geometry, sits at the group's origin and owns every product in the group. Aggregates nest. Give nested aggregates of the same kind distinct keys. Spaces belong to the spatial structure and cannot be aggregate children or opening fills. For a door the role fills OperationType (`:rolling_up`), for a window PartitioningType.

A door or window can take `code:` on its aggregate or through the `std:windows` helpers. The `schedule` helper in `std:windows` carries each station’s catalogue code through to its type. Identical anonymous specifications share a generated type. Reusing one code for different specifications is an error. The opening key supplies the mark in IFC Tag. A sill or placement edit leaves the catalogue type alone. See [window orders](../examples/components/orders.slopifc).

`properties(component, "Pset_X", {Field: value})` attaches text, booleans, numbers, lengths, areas, volumes and angles. On a group it reaches each product. An aggregate counts as its parent alone. Give doors and windows their own sets. A second call with the same set merges fields. A repeated field is an error.

`quantities(component, "Order", {Spare: 0.27m3, TestCubes: 3})` writes an IfcElementQuantity on one product, aggregate or building. Applying a single declaration to multiple recipients is an error. Use nonnegative lengths, areas, volumes or whole counts. A declaration overrides a measurement with the same set and field. Use `quantities` for names starting with `Qto_`. See [schedules and takeoffs](schedules.md) for supported measurements and limitations.

`cut(component, {key: ring})` cuts vertically through every product of the component that the ring overlaps in plan, the ring being read in the frame of the call. A cut reaches existing opening fills. A space cannot be cut. Each product cut gets its own opening, keyed `<product>/<key>`. A hole that belongs to a section (a tube, a bolt hole) goes in `profile`; a hole in a product (stair well, hatch, chimney) is a `cut`.

## Connections, stages and revisions

Geometry says where a product is. Three more facts are stated about products that already exist: what feeds what, when it is built or taken away, and which issue of the design the file is. None of them draws anything, and a model that uses none of them is written as before.

A product is named from outside by its **path**: its keys joined with `/`, as errors and the Name in the file show it. A path is text and is read from the component that the call wraps. `*` stands for any one key, so `heads/*` names every head, however many there are. A path that names nothing is an error.

| Function | Meaning |
|---|---|
| `feed(group, a, b, …, back: false)` | The product at path `a` feeds the one at `b`, `b` feeds the next. One side of each step is one product, the other may be many. With `back: true` the flow runs from the last to the first. |
| `system(component, name, role:?)` | Every duct, pipe, cable, fitting, terminal and piece of equipment in the component belongs to the named system. `role` is matched like a part's role against IfcDistributionSystemEnum (`:fireprotection`, `:heating`). |
| `stage(name, built:?, removed:?, days:?, start:?, finish:?)` | One step of the works. `built:` and `removed:` take a path or a list of paths, `days:` a whole number, `start:` and `finish:` a date as text. |
| `stages(model, [stage, …])` | The steps in order. Once in a model. |
| `revision(model, label, reason:?, date:?)` | The issue this file is. Once in a model. |

### What feeds what

~~~slopifc
pipe = (a, b) -> part(kind: :pipe_segment, role: :rigid_segment, material: "Steel",
  body: sweep(circle(100mm), line(a, b)))
head = part(kind: :fire_suppression_terminal, role: :sprinkler, material: "Brass",
  body: extrude(circle(40mm), 100mm))
heads = 3
assemble(
  pump: part(kind: :pump, role: :end_suction, material: "Steel", body: box(1m, 1m, 1m, centred: true))
    |> move(-500mm, 0m, -500mm),
  main: pipe((0m, 0m, 0m), (heads * 2m, 0m, 0m)),
  heads: repeat(heads, i -> head |> move(1m + i * 2m, 0m, 50mm)))
  |> feed("pump", "main", "heads/*")
  |> system("Sprinklers", role: :fireprotection)
~~~

The pump feeds the main and the main feeds every head. A return or waste run is laid out like its supply while the flow comes the other way: write it in the same order with `back: true`, as `feed("run", "taps/*/neck", back: not fresh)` does for both in one function. Both ends are distribution elements, one product each. An aggregate counts as its parent, and a group is refused with the name of a product in it. A duct, a pipe, a cable and a cable carrier connect to their own kind or to equipment. The boxes around the two products must touch within 1 mm, so a `main` that is 2 m shorter is reported as `feed: main stops 980 mm short of heads/2`. A `feed` written inside a function connects every copy of it, so a branch states its own taps and the floor states only which main the branches hang on.

### Pipes and ducts

~~~slopifc
import "std:runs" as runs

line = [(0m, 0m), (3m, 0m), (3m, 2m), (5m, 2m)]
clay = material("Clay", appearance: rgb(178, 124, 96))
drain = runs.pipe(line, 110mm, bend: 400mm, fall: 0.02, material: clay,
  tees: [runs.tee("basin", 1.2m, d: 50mm)])
air = runs.duct([(0m, 0m, 0m), (0m, 0m, 2m), (4m, 0m, 2m)], 300mm, 200mm, across: (0, 1, 0))
basin = part(kind: :sanitary_terminal, role: :wash_hand_basin, material: "Ceramic",
  body: box(500mm, 400mm, 150mm, centred: true))
assemble(drain: drain, air: air |> move(0m, 4m),
  basin: basin |> move(runs.point(runs.falling(line, 0.02), 1.2m)) |> move(0m, 0m, 80mm))
  |> feed("basin", "drain/tees/basin")
~~~

Give the corners as if the legs met in a point. `runs.pipe(points, d)`, `runs.round_duct(points, d)` and `runs.duct(points, width, height)` cut the corners back and return the straight pieces, bends and tees as separate products that feed each other from the first point to the last, or the other way with `back: true`.

- Points are 3D. Plan points start at Z = 0. `fall: 0.02` lowers the line by 20 mm for each metre of plan. Risers keep their height.
- `bend:` is the radius of the centre line. It defaults to 1.5 times a pipe's diameter, to the diameter of a round duct and to the larger side of a duct. In the example the drain takes a bend of up to 1 m. With 1.3 m and no fall the message is `pipe: the leg from corner 2 to 3 is 2000 mm long, but its bends need 2600 mm. Move a corner, or use a bend of at most 1000 mm`.
- `tees:` is a list of `runs.tee(name, at)`, `at` being the distance along the line from the first point. `d:` is the diameter of the branch, `toward:` its direction as a triple (up unless given, at least 30° away from the run) and `reach:` its end, measured from the centre of the run. Without `reach:` the branch ends half its width outside the run.
- A path to a piece reads `drain/legs/start`, `drain/legs/end`, `drain/bends/2` for corner 2 and `drain/tees/basin`. The leg after a fitting is named after it: `legs/bend2`, `legs/basin`. So a new tee leaves the names of the other pieces, and with them their GlobalIds, as they were. A run of a single piece is `legs/start`. A leg that its bends use up entirely has no piece.
- The width of a duct lies level on the first leg and turns with the bends. A duct that starts with a riser has it along X, or along `across:`. A duct bends flat or on edge. A bend that would twist it, such as a corner on a falling duct, is an error.
- `runs.falling(points, fall)` gives the lowered points and `runs.point(points, at)` the point at a distance along them, to place what the run serves. `runs.connect(group, [(from, to), …])` feeds many single pairs, such as a tee into each head.
- `fittings:` gives bends and tees their own material. Pipes and ducts are drawn solid. Nothing is routed round obstacles, and no size or flow is calculated.

### What is built when

~~~slopifc
ground = level("Ground", 0m)
storeys = 2
floor = i -> walls(rect(6m, 4m), 200mm, from: ground + i * 3m, to: ground + i * 3m + 2.8m, material: "Brick")
rising = (0 .. storeys - 1) |> map(i -> stage("Floor " <> text(i + 1), built: "house/" <> text(i), days: 20))
works = [stage("Fence", built: "fence", days: 2, start: "2027-03-01"),
  stage("Shed comes down", removed: "shed", days: 3)] <> rising <> [
    stage("Handover", removed: "fence", finish: "2027-06-30")]
assemble(
  house: repeat(storeys, floor),
  shed: part(kind: :building_element_proxy, material: "Timber", body: box(3m, 2m, 2.2m)) |> move(8m, 0m),
  fence: part(kind: :railing, role: :guardrail, material: "Steel", body: box(12m, 40mm, 2m)) |> move(-1m, -2m),
  path: part(kind: :civil_element, role: :paving, material: "Stone", body: box(12m, 1m, 100mm)) |> move(-1m, -4m))
  |> stages(works)
~~~

The list is the order: each stage follows the one before. For a stage a path that ends on a group names every product in it, with the doors and windows of its walls. A product is built by at most one stage and removed by at most one, after it was built. From this each product but an opening has one status: the house is new, the shed is to be demolished, the fence is temporary, and the path, which no stage builds, was there before and is existing. A stage with neither products nor days is a milestone. Days and dates are recorded as given. Nothing is worked out from them. The preview and the playground show the stages with a slider. Changing `storeys` changes the stages with the floors, and a stage that still names `house/3` stops the build.

### Which issue this is

~~~slopifc
issue = "B"
width = if(issue == "A", 4m, 5m)
assemble(floor: part(kind: :slab, role: :floor, material: "Concrete", body: box(width, 3m, 200mm)))
  |> revision(issue, reason: "Bay widened to 5 m", date: "2027-02-10")
~~~

A program does not know its past, so the language records only which issue a file is. What changed between two issues is a comparison of the two, product by product, by GlobalId:

~~~text
slopifc-authoring compare issue-a.slopifc issue-b.slopifc
revision A -> B
changed	0mIT3gVZnE99EfMtRls1bM	IFCSLAB	floor	relationships, representation, placement
comparison complete (IFC4 -> IFC4)
0 added, 0 removed, 1 changed, 2 unchanged
~~~

Each side can be a program or an issued `.ifc` file. When neither program declares an identity, `compare` uses the second filename’s stem for both. It warns if the stems differ. For example, identical copies named `issue-a.slopifc` and `issue-b.slopifc` compare as unchanged, but building them separately with default settings gives every product a different GlobalId. For revisions of one model, declare the same stable identity in both programs or pass the same `--identity KEY` to both builds.

When comparing an unnamed program to an IFC or a program with a declared identity, the unnamed program uses its own filename stem. `--identity` overrides source identities only. Issued files always keep their recorded IDs. If a complete comparison finds products on both sides and no shared product GlobalIds, it warns that every product appears added or removed. Check the export identities before treating this as a design change.

`compare` reports changes to placement, representation, properties, attributes and relationships, including task assignments and affected occurrences of a changed type material. `detail` rows cover material values and changes without product attribution. `survey` rows identify changes to map alignment. The unchanged total includes spatial products. A schema mismatch or incomplete comparison exits with a nonzero status and omits that total. Unresolved products and gaps in coverage are reported separately. Multiple source contexts, multiple map operations or an unsupported operation leave the survey unchecked.

`compare OLD NEW --json` writes one JSON object to stdout. `revisions` holds the two issue labels in order, with an empty string for a missing label. `evidence` includes the product changes, unchanged count and detail text. On a partial result or schema mismatch, `incomplete` gives the reason and `evidence.unchanged` is null. Identity warnings go to stderr in both formats and do not change the exit status.

## Levels and storeys

`level("Name", z)` is an absolute height. `level ± length` is a height in the same storey; `level - level` is a length. Each named level the model uses is one storey.

`place(x, where?, on: level)`: z in `where` counts from the level, and everything in `x` belongs to its storey unless it names a level itself. An inner `on:` wins. A product's storey is the level of its own `from:` or `top:` (its `to:` if `from:` is a roof), else the nearest `on:` around it. With neither it is contained in the building, or in the site if it stands in none.

Use `place(turn: 30deg, about: :x) |> place(on: ground)` to orient a free part before anchoring it. A level fixes height. A group that holds anything fixed to a level (`on:`, `from:`, `to:`, `top:`) can be moved and turned in plan, never lifted or tilted.

### Several buildings

`building(component, "Office")` makes the component a building of its own on the site. Without it the whole model is one building, named after the project.

~~~slopifc
ground = level("Ground", 0m)
first = level("First", 3m)
house = walls(rect(8m, 6m), 300mm, from: ground, to: first)
assemble(
  low: house |> building("House 1"),
  high: house |> building("House 2") |> place((12m, 0m, 1.5m), turn: 20deg),
  tree: part(kind: :geographic_element, role: :tree, body: extrude(circle(300mm), 5m)) |> move(10m, -4m))
~~~

- Each building has a storey for each level used in it. Levels count from where the building stands, so a `move` or `place` around it can lift it, unlike a group outside a building. Here "First" of House 2 is 4.5 m up. A building turns about the vertical only.
- What stands in no building belongs to the site: ground, roads, trees, a bridge between two buildings. A level there is only a height, and `on:` around a building sets the height it stands on.
- `properties` around a building describes the building, as `"Pset_BuildingCommon"` does. The products in it are not reached.
- Keys are identity as everywhere. Naming a building changes no key, so its products keep their GlobalIds. The name is a label, and two buildings can share it.
- Buildings stand side by side. One cannot be inside another, in an aggregate or in an opening.
- With `project`, grids belong to the site once a building is named, and `levels:` is refused, because every building has its own storeys. Grids, `grid.at` and `survey_map` keep model heights: `grid.at` with a level inside a lifted building does not count from its base.

[A street up a hill](../examples/street.slopifc) puts six houses and a hall on one site.

## Element constraints

A reference names an element relative to the assembly that receives the rule. Select a feature with a dot. For example, `ref("front/door").end_jamb` means the edge of the door opening toward the end of its wall. The name survives changes to the triangles in the preview.

This complete example keeps a 300 mm pier between the door and window, even when the wall turns. The door sill stays at ground level. Change `fix(door.end_jamb)` to `fix(window.start_jamb)` to hold the opposite side of the pier.

~~~slopifc
ground = level("Ground", 0m)
door = ref("front/door")
window = ref("front/window")
front = wall((0m, 0m), (7m, 0m), 250mm, from: ground, to: ground + 3m)
  |> host({
    door: opening(1m, 2.1m) |> at(1.5m),
    window: opening(1.2m, 1.2m, sill: 700mm) |> at(4.7m)
  })
assemble(front: front)
  |> place(turn: 30deg)
  |> fix(door.sill)
  |> fix(door.end_jamb)
  |> constrain(door.end_jamb, window.start_jamb, distance: 300mm)
  |> align(door.head, window.head)
~~~

### Choosing a feature

| Subject | References | What they measure |
| --- | --- | --- |
| Opening | `.start_jamb`, `.end_jamb`, `.sill`, `.head` | The side planes follow the authored start-to-end direction of the wall. The sill and head give the bottom and top heights. `.left_jamb` and `.right_jamb` are aliases for the start and end jambs. |
| Opening corners | `.start_sill`, `.end_sill`, `.start_head`, `.end_head` | Points on the wall's reference line at the given height. The viewer can pick the corresponding edge from either face. |
| Wall | `.start`, `.end`, `.axis`, `.exterior`, `.interior` | The two base points, the authored line in plan and the outside and inside planes. The positive transverse direction runs from exterior to interior. |
| Upright part | `.axis` | The local X axis through its placement, viewed in plan. |
| Element | `.centre`, `.base`, `.top` | A centre point and the bottom and top planes. Wall and opening centres use the wall's reference line. |
| Model bounds | `.min_x`, `.centre_x`, `.max_x`, likewise for Y and Z | Planes perpendicular to a model axis. A curved or rotated section can give conservative bounds. Cutouts do not reduce them. |
| Dimension | `.width`, `.depth`, `.height` | Local box sizes, or the width and height of an opening. |

### Relationships and pins

Pipe an assembly or project into each rule. A rule prefers to move the second reference. A pin or another constraint can make the first reference move instead. Unconstrained directions retain their authored placement. The solver first resolves sizes and orientations, then positions, then checks clearance and the usual opening fit and overlap rules.

- `constrain(a, b, distance: 300mm)` and `align(a, b, offset: 300mm)` set the signed gap from the first plane to the second along the first plane's positive axis. Omit the length for zero. For a point and a plane, use the plane's direction. Two planes must be parallel.
- `coincident(a, b)` puts two points together, a point on a plane, or two parallel planes together. To specify a nonzero distance, choose a plane to give it a direction.
- `fix(a)` holds an entire element. `fix(a.sill)` holds only the sill height, so the opening can still slide. Use the **pin_window** switch in [Jambs on a rotated wall](../examples/components/jambs.slopifc) to try both directions.
- `parallel(a.axis, b.axis)` and `perpendicular(a.axis, b.axis)` turn free straight walls about their starts and upright parts about their placements in plan. Use `coincident(a.end, b.start)` to bring two wall ends together. Joining their solids is a separate operation.
- `equal(a.width, b.width)` matches dimensions on single uncoded boxes or unfilled rectangular openings. A prescribed profile, catalogue code or supplied fill can provide a fixed size. The compiler will not distort that geometry. [Wall returns](../examples/components/returns.slopifc) combines angles, end points and equal openings.

A level still controls height. Joined walls, roof-trimmed products, cut groups and connected parts can restrict motion. A hosted opening moves along its wall and vertically. Its frame, glass and other fill parts follow. A contradictory set of rules reports the conflict. The IFC and reports use the solved geometry. The editable rules stay in the `.slopifc` source.

### Directional locks and minimum clearance

The original model-axis rules remain available. In [Linked windows](../examples/components/constraints.slopifc) the upstairs window stays above the front door, and the window beside it stays 300 mm away.

- `lock("upper/above", :centre_x, "front/door", :centre_x)` moves the **first** element. Each axis allows one such driver. A signed `offset` shifts the follower. The two selections must use the same model axis. For a jamb on an angled wall, use `constrain` with a named jamb.
- `clearance("front/near", "front/far", axis: :x, min: 600mm)` checks the gap from the first element's high edge to the second element's low edge along positive X. This checks one axis and leaves both positions alone. A door centre of 2.5 m leaves 400 mm of wall, or 200 mm too little. At 2.3 m the gap is exactly 600 mm.

## Walls, floors, rooms

`rect(w, d)` has its south-west corner on the origin and fields `x y width depth`. `ring([points])` is any counterclockwise outline.

`offset(outline, by)` moves every edge of an outline by the same distance: out with `150mm`, in with `-150mm`. Edges stay parallel, corners stay sharp, and a `rect` stays a `rect`, so its fields and `walls` still work. One outline then gives all the others:

~~~slopifc
ground = level("Ground", 0m)
plan = rect(8m, 5m)
inside = plan |> offset(-150mm)
assemble(
  walls: plan |> walls(300mm, from: ground, to: ground + 2.6m, material: "Brick"),
  base: plan |> offset(250mm) |> slab(200mm, top: ground, material: "Concrete"),
  skirting: part(kind: :covering, role: :skirtingboard, material: "Oak",
    body: extrude(profile(inside, holes: [inside |> offset(-15mm)]), 100mm)) |> place(on: ground),
  room: inside |> space("Room", from: ground, to: ground + 2.6m))
~~~

A distance that closes an edge up, or makes the outline meet itself, is an error that states the furthest it can move. [One line](../examples/outline.slopifc) gives a studio its slab, floor, skirting, ceiling, roof and room.

`outline.points` lists the corners of a `rect` or `ring`, counterclockwise.

### Filling an outline

~~~slopifc
import "std:fill" as fill
import "std:layout" as layout

room = ring([(0m, 0m), (6m, 0m), (6m, 3m), (3m, 3m), (3m, 5m), (0m, 5m)])
flue = rect(600mm, 500mm) |> move(2m, 1m)
tile = (section, column, row) -> part(kind: :covering, role: :flooring, material: "Stone", body: extrude(section, 10mm))
joist = (a, b) -> layout.member(a, b, circle(80mm), "Pine", kind: :beam, role: :joist)
assemble(
  tiles: room |> fill.tiles(600mm, 300mm, tile, joint: 4mm, holes: [flue], turn: 45deg, shift: 0.5),
  joists: room |> fill.joists(500mm, 80mm, joist, holes: [flue], clear: 50mm) |> move(0m, 0m, -50mm))
~~~

- `fill.tiles(outline, width, depth, piece)` calls `piece(section, column, row)` for each cell and cuts the section at the edges and holes. Without `from:`, a corner of any tile, opposite edges of the outline's box are cut alike and to at least half a tile. `shift:` moves each row by part of a tile. A cell that falls apart gives several pieces.
- `fill.lines(outline, every, piece)` calls `piece(a, b)` for each stretch of a line inside the outline: battens, bars, rafters in plan. `first:` is the distance of the first line from the edge.
- `fill.joists(outline, every, width, piece, holes:, clear:)` also frames each hole, `clear` away from it: a full joist on both sides and a trimmer at both ends. The joists between stop at the trimmers. Holes count as the rectangle around them.
- All three take `holes:`, a list of rects or rings, and `turn:`. Rows run along X before the turn. Equal pieces share one type.

They are built on `clip(piece, outline, holes:)`, which also works by itself. A `rect` or `ring` gives the list of sections that are left of it, a pair of points the list of pairs.

Several storeys and several separate volumes are normal. There is no shell with a built-in floor and roof.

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
| `space(plan, name, from:, to:, allow_overlap: false)` | A room. Its plan is drawn, never guessed from walls. |

**The line of a wall.** The two points say where one part of the wall lies: `line: :outside` puts its right face there, `:inside` its left face, `:middle` the middle, and a length counts from the outside, so `line: 102.5mm` is the back of a facing brick. That part stays where it is when the thickness changes. Corners are cut again, and openings keep their places. The file records it as the offset of the layers from the wall's axis.

**Joins.** Walls that end on one point are cut together, two or more. Neighbours part along the line from that point to where their faces meet, so equal walls give a mitre and equal layers run on. Among three or more, two walls in one line run through and the others stop at their face. A branch that spans a step between unequal faces meets both walls in a mitre. If an edge crosses the step into the thicker wall, align the faces with `line:` or change the angle. Where two pairs cross, the thicker one runs through. An end on another wall's line makes a T: it stops at that wall's nearer face and the other wall is unchanged. Joins are made in plan and hold over the full height. Walls with disjoint height ranges are left alone. The [honeycomb](../examples/honeycomb.slopifc) has three at every corner. Two walls that cross midway, parallel overlaps and angled ends that overlap a face are errors.

**Openings.** `sill` counts from the wall's `from:` level. The fill is one product, placed with its origin at the foot of the opening's first jamb on the centreline, X along the wall, Y to the wall's left, Z up. A door or window takes its overall size from the opening. An opening must clear both faces of the wall after joins. The overlap check compares the actual outlines of circular and polygonal holes when their bounding boxes meet.

**Room review.** Use **Rooms** in the preview to see names and drawn plan areas. Select a room or click through an overlap warning to inspect its source. `check`, `build` and CSV commands warn on stderr when rooms in the same building and storey share area and height. Touching edges are fine. A replacement built in the stage that removes the old room causes no warning. `allow_overlap: true` exempts the space from this check. Each area still counts its entire drawn footprint.

**Trimming to a roof.** `from:` and `to:` take a level, or a component. The component's `:slab` parts with `panel` bodies are the roof; its other parts and its cuts are ignored. Over each point of the wall's plan, `to:` stops the wall at the first panel underside above its base and `from:` starts it on the highest panel top. The whole thickness and every layer are cut, so a wall under a slope has a sloping top and a wall under a ridge, hip or valley has one cut for each panel. The top may meet the base at an end, as a dormer cheek does, but not cross it. Openings stay below the cut across the whole thickness. The roof must cover the wall's whole plan, both faces included. `space` is trimmed the same way.

The roof is read as a value. Its own `place` and `move` apply, and the result is taken to share the frame of the wall's points. Write both in one group and move the group. Naming a roof draws nothing; add it to the model yourself.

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
| `quantities` | IfcElementQuantity with an IfcQuantityLength, IfcQuantityArea, IfcQuantityVolume or IfcQuantityCount per field |
| `named_profile` | One IfcProfileDef with ProfileName per stock section |
| Door and window aggregates | IfcDoorType or IfcWindowType linked by IfcRelDefinesByType, with the mark on each occurrence |
| `feed` | an IfcDistributionPort on each end (SOURCE then SINK; DUCT, PIPE, CABLE or CABLECARRIER), nested in its product by IfcRelNests, and IfcRelConnectsPorts from the source to the sink |
| `system` | IfcDistributionSystem and IfcRelAssignsToGroup |
| `stages` | IfcWorkSchedule declared in the project, an IfcTask and IfcTaskTime for each stage under IfcRelAssignsToControl, IfcRelSequence FINISH_START between neighbours |
| `built:`, `removed:` | IfcRelAssignsToProduct from the task to each product built, IfcRelAssignsToProcess for those removed, and `Status` (NEW, EXISTING, DEMOLISH, TEMPORARY) in the product's `Pset_…Common` |
| `revision` | IfcDocumentInformation (Revision, Description, LastRevisionTime) associated with the project |
| group | nothing |

### Materials and layers

The native Zig compiler accepts a text key, a measured record or a `material(...)` definition. Define the data in a project library, as in the [studio catalog](../examples/components/materials.slopifc), and pass it to a constructor. All values in these examples are illustrative. Use verified project data for design.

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

The native compiler also accepts the pipe form. Each stage returns a new material. The input remains unchanged. The pipe supplies the first argument, so `base |> thermal(conductivity: 50W/mK)` is equivalent to `thermal(base, conductivity: 50W/mK)`.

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

`properties:` takes a nonempty map of named, nonempty property sets. Text, Boolean and scalar values become IfcText, IfcBoolean and IfcReal. Length, area, volume and angle values become IfcLengthMeasure, IfcAreaMeasure, IfcVolumeMeasure and IfcPlaneAngleMeasure in metres, square metres, cubic metres and radians. The four material dimensions above also retain their IFC measure types and explicit SI units. For example, `|> properties("Trial", {Stress: 2MPa})` writes an IfcPressureMeasure of 2000000 Pa. Use project names. The prefix `Pset_` and the name `Slopifc_Mechanical` are reserved regardless of case. These properties describe the material and are shared by its users.

Each material name identifies one definition per assembly. The compiler rejects conflicting values, including a bare name reused with additional properties. Property order has no significance. `material_name(value)` returns the name for keys and schedules. A part has one material. Repeated part types share their IfcMaterial. The native [fittings](../lib/std/fittings.slopifc) and [profiles](../lib/std/profiles.slopifc) accept the same forms.

For a uniform wall or floor, supply a length and an optional `material:`. For a layered one, replace the length with `layers(name, [layer(material, thickness), ...])` and omit the separate material. The list must be nonempty with positive finite lengths. A construction name always refers to the same ordered materials and thicknesses. The sum sets the actual size. See the [complete studio](../examples/components/studio.slopifc).

- `wall` and `walls` use local −Y to +Y, from right to left looking along the wall path. The first layer faces outside a counterclockwise rectangle. Each layer meets its neighbor at a mitre. Hosted openings span the full thickness.
- `slab` builds upward from the underside to the finished floor level. The last layer is on top.
- IFC export uses one styled solid per layer within a single wall or slab. Each occurrence has an IfcMaterialLayerSetUsage referencing a shared IfcMaterialLayerSet. On AXIS2, a wall’s `OffsetFromReferenceLine` is minus the distance from the outside face to the chosen `line`. It is zero for `:outside`, minus half the thickness for `:middle` (the default) and minus the full thickness for `:inside`. Floors start at zero on AXIS3.

**Compatibility with measured records.** This earlier form accepts exactly four fields by name and declared type, independent of declaration order and the name of the record constructor.

| Field | Type | Meaning |
|---|---|---|
| `name` | `:text` | Nonblank material identity within the assembly |
| `category` | `:text` | Nonblank IFC material category |
| `density_kg_m3` | `:scalar` | Positive finite mass density in kg/m³ |
| `conductivity_w_mk` | `:scalar` | Positive finite thermal conductivity in W/(m·K) |

The scalar units are part of the field contract. There is no implicit unit conversion. IfcRelAssociatesMaterial links the part types to this material.

## Project coordinates

The native compiler uses one fixed, right-handed model space. Every imported file shares the entry's origin. X and Y span the horizontal plane and +Z points up. Authored lengths have units. The native plan, IFC geometry, survey distances and preview readouts use metres. Coordinate alignment with another file requires the same origin, units and axis directions.

The [survey frame](../examples/components/survey.slopifc) is a complete working example. This smaller project shows how the pieces fit together.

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
- IFC4 stores the mapping once with `IfcProjectedCRS` and `IfcMapConversion`. The site and geometry stay local. Receiving software must support map conversion to display surveyed coordinates.
