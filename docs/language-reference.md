# slopifc language reference

**Edition 0.1 · revised design specification · source suffix `.slopifc`**

A slopifc program describes a building or a collection of parts. A drawing of a cross-section can become a reusable profile. A profile swept along an axis becomes a solid. A part gives solids a meaning, a material and a local coordinate system. Placing that part gives it an occurrence that can survive the next revision.

The [Zig compiler](../README.md#native-zig-compiler) implements the native path for Alder Lane, rectangular shells and the component examples. It reads the DSL directly, embeds the standard libraries, checks known types in both branches and evaluates only the selected branch, and uses binary floating-point arithmetic. Its slopifc-native/1 plan uses metres and degrees. Residential coordinates are rounded to micrometres at the geometry boundary. See [records and bundled libraries](#records-and-bundled-libraries).

This document also describes the wider language design. References to a Python prototype describe separate work outside this native implementation. **Plan support is broader than IFC export.** A building export can combine vertical walls, hosted openings, doors, windows, floors, slabs, spaces and flat, gabled or hipped roofs across multiple storeys. Upright point-placed RHS mullions export separately. Managed updates remain future work.

The Python alpha compiler accepts a named assembly root for general building plans and a detached house root for the opt-in [residential kit](#residential-kit). It recompiles from source each time. Incremental invalidation, general sidecar replay, a geometry kernel for pending checks and project-configurable tolerances remain design requirements. The initial simple solid contact checks use exact endpoints. A successful compile can still have pending checks. Use `slopifc-authoring check` to inspect them.

Use `house.slopifc` for an entry file, `sections.slopifc` for a library and `house.ifc` for the exchange model. The driver selects the entry. The suffix keeps source distinct from [dotbim](https://github.com/paireks/dotbim). There is no `.bim` alias.

Use the [native API index](api-reference.md) for current call signatures and stock sizes. The [editor guide](editor-tooling.md) explains completion and project navigation.

## Contents

1. [First program](#first-program) · [Reading examples](#reading-examples)
2. [Source text](#source-text) · [Names and modules](#names-and-modules) · [Shared levels and axes](#shared-levels-and-axes) · [Residential kit](#residential-kit)
3. [Values and units](#values-and-units) · [Operators](#operators)
4. [Calls and functions](#calls-and-functions) · [Collections](#collections)
5. [Frames](#frames) · [Working planes](#working-planes) · [Profiles](#profiles) · [Custom sections](#custom-sections)
6. [Extrusions and sweeps](#extrusions-and-sweeps) · [Parts and occurrences](#parts-and-occurrences)
7. [Catalogs](#catalogs) · [Fasteners and holes](#fasteners-and-holes)
8. [Building elements](#building-elements) · [Identity and edits](#identity-and-edits)
9. [Compilation and IFC](#compilation-and-ifc) · [Diagnostics](#diagnostics)
10. [Conformance](#conformance) · [Grammar](#grammar) · [Library index](#library-index) · [Design boundaries](#design-boundaries)

## First program

**Entry · `facade.slopifc`**

```slopifc
section = rhs(80mm, 120mm, wall: 4mm)
post = part("demo/post-3m",
  kind: :member, role: :mullion, material: "demo/steel",
  body: section |> extrude(3m)
)

assemble(
  left: post |> place((0m, 0m, 0m)),
  right: post |> place((2m, 0m, 0m))
)
```

Expect one reusable definition and two vertical members. The left member runs up the Z axis. Its outer X limits are −40 and +40 mm. The right member starts 2 m away. With sharp corners each section occupies 1,536 mm² and each solid occupies 4,608,000 mm³. Changing the height in the definition changes both members. Renaming the variable `post` changes neither occurrence key.

**Entry · `house.slopifc`**

```slopifc
ground = level("ground", 0m)
first  = level("first", 3m)

house =
  rect(8m, 6m)
  |> walls(200mm, from: ground, to: first)
  |> host(south: {
    entrance: door(900mm) |> at(1m),
    living: window(1500mm) |> at(4m)
  })
  |> floor(200mm)
  |> roof(:hip, pitch: 30deg)

assemble(house: house)
```

Expect four 3 m walls and a floor reference area of 48 m². The window occupies stations 4–5.5 m on the south wall. The rectangular hip roof rises from 3 m at the eaves to a 2 m ridge at approximately 4.732 m. It exports as a closed `IfcRoof` mass with a flat underside. The eaves follow the wall centrelines. No roof layers or overhangs are implied. A square footprint produces a single apex. Other polygonal roofs retain a pending solver check and block IFC output.

### Reading examples

- **Entry** is a complete file with one result. **Library** is an importable file of definitions. **Fragment** shows a local rule or a continuation with named prerequisites. **Reject** illustrates a diagnostic.
- Code fences tagged `slopifc` are source. The notation `List<T>`, `Map<T>` and `A → B` in prose describes signatures. There are no type annotations in this edition. A parameter written with a colon in a built-in signature is named-only. Defaults are stated where they exist.
- **Must** establishes conformance. **Reserved for later** excludes a feature from this edition. A valid program can still request an unavailable export. All example product codes and dimensions are illustrative, with no claim of standard sizes, load capacity, fabrication suitability or compliance.

## Source text

Source is UTF-8 without a byte order mark. Accept LF and CRLF. Reject malformed text, lone CR and literal NUL. Spaces and tabs separate tokens. `#` outside a string begins a comment through the physical line end. Indentation is conventional. A formatter preserves comments and never sorts vertices or layers.

Identifiers match `[A-Za-z_][A-Za-z0-9_]*` and are case sensitive. Keywords are `import as true false if do end and or not`. A keyword cannot be an identifier. Use a quoted key for `"end"`. Text literals use JSON double quotes and escapes, reject unpaired surrogates and forbid physical line breaks. A symbol such as `:hip` is a literal choice checked against its expected set. Use text for open-ended keys such as storey names and polygon edge labels, including computed names. No contextual conversion between text and symbols. `hip` looks up a binding. `"hip"` is text.

A logical end of line separates forms. Suppress it inside `()`, `[]` and `{}`, before a leading `|>`, and after any of `=`, `->`, `not`, `-`, `+`, `*`, `/`, `<>`, `..`, `|>`, `==`, `!=`, `<`, `<=`, `>`, `>=`, `and` and `or`. Ignore blank and comment-only lines. Only a function body can start with `do`. The block starts a new line-sensitive region even inside a call. For example, `map(xs, x -> do` can open a block. A bare `x = do` cannot. Only delimiters opened inside that region suppress its newlines. `end` restores the enclosing region. An unfinished form at EOF fails. A final physical newline is optional. Do not continue a call by putting the opening parenthesis on the next logical line.

## Names and modules

An entry contains imports, then immutable bindings, then one building expression. Finish a general building with `assemble` or a [residential kit](#residential-kit) model with `kit.detached`. A library contains only imports and bindings. Check a part independently by importing it into a small entry.

**Library · `lib/windows.slopifc`**

```slopifc
_sill = 900mm
light = w -> window(w, height: 1.4m, sill: _sill)
```

**Entry · `room.slopifc`**

```slopifc
import "./lib/windows.slopifc" as kit

unit = rect(5m, 4m)
  |> walls(180mm, height: 3m)
  |> host(south: {study: kit.light(1.5m) |> at(1m)})
assemble(studio: unit)
```

Bindings must precede use. No assignment, duplicate definitions, shadowing an enclosing name or redefining a built-in. Labels and named argument slots are separate from bindings. Reject discarded building results. Warn about other unused entry definitions. Export library bindings except names starting with `_`. Import aliases are private. A dot selects an exported binding or record field. A second dot accesses a field on an exported record.

Resolve relative `.slopifc` paths from the importing file. The entry file's directory is the project root. After following links, every file must still lie inside it. Absolute paths, network imports and cycles fail. A relative import needs a file location, so use a file entry when working with local libraries. The compiler evaluates library bindings when it loads the library, including bindings the entry never uses. Only values selected by the final expression contribute occurrences.

### Shared levels and axes

Put the dimensions that several disciplines share in one library. Let each discipline import it directly. This small example uses the same measurements for a façade wall and a room.

**Fragment · `lib/datums.slopifc`**

```slopifc
ground = level("G", 0m)
first = level("F", 2.7m)
width = 11m
depth = 9m
_x = {A: 0m, D: width}
_y = {"1": 0m, "2": depth}
pt = (col, row) -> (lookup(_x, col), lookup(_y, row))
```

**Fragment · `lib/envelope.slopifc`**

```slopifc
import "./datums.slopifc" as d
parts = {front: wall(d.pt("A", "1"), d.pt("D", "1"), 200mm, from: d.ground, to: d.first)}
```

**Fragment · `lib/interior.slopifc`**

```slopifc
import "./datums.slopifc" as d
parts = {study: rect(d.width, d.depth)
  |> space("Study", height: d.first - d.ground)
  |> place((0m, 0m, 0m), on: d.ground)}
```

Save these three lines in `house.slopifc` alongside the `lib` directory.

    import "./lib/envelope.slopifc" as facade
    import "./lib/interior.slopifc" as rooms
    assemble(merge(facade.parts, rooms.parts))

This forms a diamond dependency. Both branches resolve the same canonical path, so the compiler reads and evaluates `datums.slopifc` once per compilation. Changing `first` to `level("F", 3m)` makes both the wall and the space 3 m tall. The private maps are visible inside `pt`. Calling `d.pt("Z", "1")` fails with `E_KEY`. These axis names resolve to XY coordinates only. They do not emit an `IfcGrid`.

Use `merge` to keep the original plan paths `objects/front` and `objects/study` when splitting files. Duplicate marks fail with `E_KEY`. To introduce a new group deliberately, use a named child such as `assemble(exterior: assemble(facade.parts), interior: assemble(rooms.parts))`. File names and aliases do not enter the paths. Keep the identity namespace stable across builds as well.

### Records and bundled libraries

A record declaration binds a constructor. Give each field a symbol naming its type. Constructors require each named argument exactly once. Access a field through a dot, including on an imported value such as `sections.R80.width`. A field is data. It does not run a method or allow access to arbitrary implementation attributes.

**Fragment · Typed setting-out rows**

```slopifc
Post = record(code: :text, span: :length, foot: :point3)
west = Post(code: "C60-3", span: 3m, foot: (0m, 0m, 0m))
head_height = west.span
```

Record field tags are `:text`, `:symbol`, `:bool`, `:integer`, `:scalar`, `:length`, `:angle`, `:level`, `:point2`, `:point3` and `:points2`. Points are length tuples. The last tag denotes a list of 2D points. Numbers without units cannot stand in for lengths. The Zig evaluator checks the fields on construction and rejects collections mixing distinct record declarations. Define a schema once and import it from each file that creates those rows.

| Import | Exports and working example |
|---|---|
| `std:profiles` | [RectTube, RoundTube and Tee](../lib/std/profiles.slopifc), section constructors and a mullion factory. [Mixed sections](../examples/components/sections.slopifc) use a local record for placement. |
| `std:windows` | [Casement and Station](../lib/std/windows.slopifc), stock sizes and a keyed schedule. [Casements](../examples/components/casements.slopifc) merge custom sizes into the catalogue. |
| `std:fittings` | [Bolt, Washer and Nut](../lib/std/fittings.slopifc). [Fixings](../examples/components/fixings.slopifc) place a bolt and washer assembly and an individual nut. Native bodies are schematic and unthreaded. |
| `std:schedules` | [Partition, Opening, Room, Placement and Tree](../lib/std/schedules.slopifc) are the residential row schemas. |
| `std:residential` | The built-in [detached-house solver](../zig/house.zig) resolves these rows into a complete building. |

**Fragment · A keyed fit-out**

```slopifc
import "std:schedules" as rows
ground = level("Ground floor", 0m)
chairs = {
  west: rows.Placement(storey: ground, kind: :chair, position: (2m, 1m), facing: :east),
  east: rows.Placement(storey: ground, kind: :chair, position: (4m, 1m), facing: :west)
}
```

Use the same mark to move an existing item. A new mark denotes a new occurrence. Renaming a binding such as `chairs` keeps these identities. Renaming the map key `west` changes that occurrence. Neither row order nor a change of position renumbers the other rows. Merging maps with a duplicate mark fails.

For general native assemblies, the identity namespace defaults to the project name. Set `--identity` explicitly to preserve it across project name or entry filename changes. General product IDs depend on the namespace, semantic slot and occurrence path. A filling and its opening can therefore share a path. In the residential kit set `identity` on the plot instead. The kit keeps the original M01 seed convention. Reuse its identity only for revisions of the same project. Stable IDs support comparisons. They do not merge edits made directly to a prior IFC.

### Residential kit

`import "std:residential" as kit` enables the bundled two-storey house recipe in the current file. The alias is local and can be renamed. Each library that calls the kit imports it directly. The five standard module names above are reserved import paths. The compiler ships its implementation, with no network lookup or loading of user Python. Pin the compiler version to pin the kit.

**Fragment · joining the two storey schedules in the [Alder Lane entry](../examples/scratch/alder/house.slopifc)**

```slopifc
import "std:residential" as kit
import "./lib/datums.slopifc" as d
import "./lib/ground.slopifc" as lower
import "./lib/upper.slopifc" as upper

ground_plan = kit.storey_plan(d.ground, lower.partitions, lower.joins, lower.openings)
first_plan = kit.storey_plan(d.first, upper.partitions, upper.joins, upper.openings)
```

In the complete entry, `site.plot |> kit.detached("Alder", …)` passes the plot as the first argument. The ellipsis here stands for the remaining required arguments. The [Alder Lane guide](../examples/scratch/alder/README.md) describes the editable schedules. The kit accepts ordinary language values such as lengths, angles, keyed levels, symbols and lists of tuples.

| Function and required parameters in order | Purpose |
|---|---|
| `plot(street, frontage, depth, setback, trees)` | Set out the site and planting. Optional named arguments include `identity` for the project namespace and `location` for signed latitude and longitude triples in degrees, minutes and seconds plus elevation. |
| `storey_plan(level, partitions, joins, openings)` | Connect wall axes by mark. Supply openings as a map keyed by mark, such as `W01`. Opening centres use house X or Y coordinates. |
| `gable(pitch, tile, dormer, chimney)` | Select the main roof and its penetrations. |
| `garage(width, start, finish, floor, pitch)` | Set out the attached garage. |
| `straight_stair(risers, going, start, well)` | Match a flight to the deck opening. |
| `detached(plot, name, size, hall, foundation, ground, first, loft, brick, roof, garage, stair, rooms, furniture)` | Validate the complete recipe and produce the root. Native builds also accept optional `materials:` and `constructions:` maps. |

Qualify these names with the chosen alias. Use positional arguments or exact parameter names. The kit requires unoffset levels named `Foundations`, `Ground floor`, `First floor` and `Loft`. Ground is at zero. Both occupied storeys have equal heights from 2.6 m to 3.2 m. Changing the first floor therefore requires a matching loft elevation. The kit uses a fixed family of layouts.

The native kit reads [material roles and named constructions](../examples/scratch/alder/lib/materials.slopifc) from ordinary project modules. Pass `materials: finishes.palette, constructions: finishes.constructions` to `kit.detached`. The first map supplies materials for roles such as `glass`, `painted_steel` and `oak`. The second assigns ordered `layers(...)` values to parts of the building. Each supplied map must be nonempty. Both are optional. An explicit construction takes precedence over the preset for that role. Materials with matching names share definitions. Unassigned roles fall back to the preset. See [Alder Lane](../examples/scratch/alder/README.md) for required thicknesses and examples.

In the Python reference implementation the general `assemble` root produces an `authoring/1` plan. The kit produces a separate `residential/2` plan for keyed schedules and accepts legacy `residential/1` lists. The reference kit produces a plan containing the recipe, levels and product paths with IFC classes. Kit values cannot be inserted into an `assemble` tree. Use ordinary libraries and `assemble` for independently placed parts, other storey arrangements or custom building assemblies.

## Values and units

| Kind | Literal or expression | Rule |
|---|---|---|
| Integer | `42` | Exact count. No fractional spelling for counts. |
| Scalar | `0.06`, `1 / 3` | Exact dimensionless rational. Integers widen to scalars. |
| Length | `1500mm`, `1.5m` | Exact millimetres internally. Even zero must carry a unit. |
| Angle | `90deg` | Exact degrees. Positive is right-handed about the stated axis. |
| Area, volume | `2m * 3m`, `2m * 3m * 4m` | Derived dimensions. There are no squared literal suffixes. |
| Bool | `true`, `false` | No implicit truth values. |
| Text, symbol | `"A-17"`, `:bolt` | Different types. A choice is checked by its consumer. |
| Tuple | `("south", (0m, 0m))` | Fixed arity, possibly different element types. |
| Collection | `[1m, 2m]`, `{left: 1m}` | Ordered sequence or unique keyed values. |
| Domain value | `level("l1", 3m)` | Carries its checked kind and references. |

Numbers are unsigned digit sequences with an optional decimal point between digits. The minus sign is an operator. No exponent, separator or whitespace before a unit. Scan `..` before treating a dot as a decimal point. Reject unknown suffixes. The common literal units are `mm`, `m` and `deg`. The native Zig compiler also supports [material units](#material-units).

Track powers of length 1 through 3. Adding, subtracting or ordering numbers requires matching dimensions. Integer addition, subtraction and multiplication preserve integers. Division always yields a scalar or a dimensioned value. A scalar scales any dimension. Multiplying or dividing lengths and their powers adds or subtracts exponents within 0–3, with 0 yielding a scalar. Angles allow scalar scaling and angle/angle division. Reject other products, division by zero and overflow. A level plus or minus a length retains its reference. Subtracting two level targets returns the signed difference of their elevations, including offsets, as a length. Both dependencies remain live. Adding two levels is invalid.

`count(scalar)` converts an exact nonnegative whole scalar to an integer. `count(6m / 1.5m)` yields 4. Reject `count(5m / 1.5m)`. For a nonnegative scalar, `floor_count` chooses the greatest integer at or below it and `ceil_count` the least integer at or above it. For a 5 m run with a maximum pitch of 1.5 m, `ceil_count(5m / 1.5m)` gives four bays. Equal spacing is 1.25 m.

`text(integer)` produces base-ten digits. `text(length)` produces decimal millimetres with the suffix, so `text(1.50m)` yields `"1500mm"`. Use a minus sign only for negative values and drop redundant fractional zeros. Reject angles and non-integer-typed scalars with `E_TYPE`. Reject a repeating decimal length with `E_PRECISION`. Use `round_to` to choose precision explicitly.

`round_to(value, step)` requires a positive step of the same dimension. Round to the nearest multiple, ties to even, symmetrically for negatives. Keep exact intermediates. At a decimal-only plan field, reject a repeating fraction unless the user has rounded it. Geometry predicates and calculated curved areas may need numerical evaluation. They cannot silently replace exact design inputs.

**Fragment · numeric checks**

```slopifc
same = 1.2m == 1200mm
third = round_to(1m / 3, 0.1mm)
even = round_to(2.5mm, 1mm)
```

Expect `true`, `333.3mm` and `2mm`. Reject `1m + 2deg` and `rhs(80, 120mm, wall: 4mm)`.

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

`shell |> area() > 20m * 1m` compares the returned reference area with 20 m². To add to a pipeline result, group it first. `a |> f(b) |> g()` expands to `g(f(a, b))`. Evaluate each input once. The right side must be a call, even when it has no explicit arguments.

## Calls and functions

Positional arguments fill slots from the left. Named arguments follow, filling unbound slots exactly once. Use identifiers for declared parameter names. A quoted argument label is legal only for open keys in `assemble` and `host`. Reject unknown, missing or duplicate arguments, including a repeated piped argument. Evaluate ordinary arguments in written order. A user function declares at least one parameter. Pass required parameters by position or by name. Parameters with defaults come last and accept only named arguments. For `(width, height, sill: 900mm) -> height + sill`, omit `sill` or supply `sill: 1m`. Omitted defaults are evaluated in declaration order in the defining scope of the function, with access to earlier parameters. Built-ins may have documented optional slots. No implicit invocation, variadic user functions, recursion or mutation.

**Fragment · a component**

```slopifc
light = (width, height) -> do
  broad = width > 2m and height > 1m
  panes = if(broad, 3, 2)
  window(width, height: height, panes: panes)
end

study = light(1.5m, height: 1.4m) |> at(4m)
```

`study` has two panes. Functions capture lexical values. A `do` body returns its last expression. A local cannot escape except through the result. A component is just a function returning a building value. Check names and arity at definition time where known. Infer parameter types at each call, then check the entire instantiated body, including skipped branches. Reject unresolved types in reachable expressions. An unused generic function may remain unspecialized.

**Native inference in 0.5.0.** The compiler and editor follow scalar and measured expressions through lexical bindings, blocks, function calls, pipes, imported records and field access. They check compatible known branch results without running the skipped arm. Unknown types remain unresolved until evaluation. The native subset does not infer every callback signature, collection element or derived power of length. It uses floating-point SI values for material properties.

`if` is a reserved special form. Neither `x |> if(y, z)` nor `if(x, y, z,)` is valid. `if(test, yes, no)` requires a Bool and compatible result types. Evaluate only the chosen arm. Thus `if(true, 1m, 1m / 0)` succeeds, but `if(true, 1m, 1deg)` fails type checking. Likewise `false and (1 / 0 > 1)` returns false. Domain checks that depend on values run when evaluated.

## Collections

Use `[]` for order and `{}` for identity. Keep polygon vertices and material layers in lists. Keep window stations and part instances in maps. Empty collections require a type context. Map keys are identifier labels or quoted text. Compare decoded key strings exactly, case sensitively, without Unicode folding. Reject duplicates including `{a: 1, "a": 2}`. A tuple has two or more elements. Lists and maps each have a common element type. Placed doors and windows share the opening kind.

The common kind `Building` includes occurrences, assemblies, walls and shells. When combining different members of that set, infer `Building` for the result of `if`, list and map elements, and values in `merge`. Preserve the more specific type if they are the same. Thus a fixing function may return a placed bolt or a named assembly containing a bolt and washer. Both work in `assemble(map)`. A raw solid, an unplaced part or slab, and an opening awaiting a host are outside this set. Membership never grants permission to rotate or place a value.

**Fragment · repetition**

```slopifc
stations = {west: 1m, middle: 3m, east: 5m}
lights = stations |> map(s -> window(1.2m) |> at(s))
marks = n -> (1..n) |> map(i -> i * 200mm)
```

Expect `marks(3)` to yield `[200mm, 400mm, 600mm]`. Range bounds must be nonnegative integers. `1..0` is empty. Other descending ranges fail. `0..0` contains zero. Count expansions before allocation. `map(collection, fn)` preserves shape and keys, never flattens or supplies an index. A function with one required parameter receives the whole value. With two or more required parameters, each value must be a tuple of that arity. Its fields supply those parameters in order. Trailing parameters keep their defaults. Unpack only one layer. Keys are never extra arguments. Visit lists in source order and maps in ascending UTF-8 key order. `to_map(list)` consumes ordered pairs of text and value and rejects repeated keys. The compiler never supplies an array offset as a durable key. Authors should choose permanent marks. Computed text can encode a position, so the compiler cannot prove that a mark survives reordering.

`merge(a, b)` combines two maps of compatible element type. A key present in both fails with `E_KEY`, even when the values agree. List concatenation `a <> b` preserves both orders and does not flatten elements. For example, `profile(outline, holes: left_group <> right_group)` checks the combined set of holes, including collisions between groups.

## Native member geometry

The Windows 0.5.0 Zig build supports the following subset of the design below. Work in metres or millimetres, with angles in degrees. IFC uses metres and radians.

- Place a part or a group of parts at a 3D point, a right-handed `frame`, a named `plane` or a plane through three points. Compose placements from the inside out. Rotate a frame about a parent axis. Use `move` on a frame, a solid, a placed part or a group. Use `orient` on a member solid before placing its part. Wall and shell orientations remain upright with the original axes. A level-constrained shell cannot be translated vertically.
- A `:member` uses a code, material and one body. The default role is `:member`. Other supported member roles are `:brace`, `:post`, `:rafter` and `:mullion`. The writer shares one representation map per definition and writes an IfcLocalPlacement per occurrence. Distinct resolved sections, lengths, axes or bend parameters require distinct codes.
- Sections include centred rectangle, circle by diameter, sharp RHS, CHS, tee and `profile(ring(points))`. A member ring needs 3–512 counterclockwise vertices, no repeated closing point, crossings, holes or collinear consecutive triples. Existing fastener and hex nut rules remain separate.
- A positive `extrude` follows local +Z. A `sweep` accepts one 3D line, a path of 1–1024 forward collinear lines, or a single three-point circular arc, optionally wrapped in a path. Supply an X reference. Straight runs project it off the tangent and produce IfcExtrudedAreaSolid. Positions and unit tangents at line joins must match within 1e-10 m and 1e-10 respectively.
- A circular bend accepts either normal to its plane as the fixed X axis. The writer constructs an exact IfcRevolvedAreaSolid with its axis in section coordinates. It rejects sections reaching the axis, singular references including interior tangencies, and degenerate arcs. Other reference directions, mixed line/arc routes, corners, twist, general voids in custom rings and `:project_z` extrusions are unsupported. No faceted substitute is written.

Try [slanted.slopifc](../examples/components/slanted.slopifc) for a 3–4–5 brace with an asymmetric reusable section. The [quarter bend](../examples/components/bend.slopifc) has a radial extent of 990–1010 mm and Z limits of ±20 mm.

## Project coordinates

The native compiler uses one fixed, right-handed model space. Every imported file shares the entry's origin. X and Y span the horizontal plane and +Z points up. Authored lengths have units. The native plan, IFC geometry, survey distances and preview readouts use metres. Coordinate alignment with another file requires the same origin, units and axis directions.

The [survey frame](../examples/components/survey-frame.slopifc) is a complete working example. This smaller project shows how the pieces fit together.

```slopifc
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
```

### Grids and local origins

- A grid has two orthogonal families of straight axes. Each family takes 2 to 512 distinct named offsets, sorted numerically. X offsets locate lines parallel to local Y. Y offsets locate lines parallel to local X. The optional `extension:` beyond the outer axes defaults to 600 mm. Use `grids: [a, b]` for multiple uniquely named grids, up to 64 per project.
- `axes.at("B", "1")` returns model XY. Supply a named level or an offset such as `first - 50mm` as a third argument for model XYZ. This is an absolute point. Use `place((x, y, 0m), on: first)` for a relative placement and explicit IFC storey membership. Avoid applying the same elevation twice.
- An optional `frame:` establishes a translated and rotated horizontal grid. For example, use `wing = frame((10m, 20m, 0m), z: (0, 0, 1), x: (0, 1, 0))` then pass `frame: wing` to the grid. Local X then points along model +Y. The frame must keep +Z upright. The grid drawing height comes from the frame origin or the optional `elevation:` length or level. It does not add to an intersection's level.
- The IFC4 writer emits an `IfcGrid` with `IfcGridAxis` polylines, a footprint and a building-relative placement. Members use resolved local placements. Changing a grid moves dependent geometry on rebuild. External IFC tools receive no live constraint or `IfcGridPlacement`. Radial and curved grids are outside this release.

### Storeys

Declare a list of named levels on the project to export reference storeys, even when no geometry uses them. The compiler also collects shell levels, standalone wall constraints and explicit placement levels. Each name must have one elevation. Different names may share a height. A level offset changes the target height while retaining the original storey. A standalone wall accepts a base `from:` and either `height:` or `to:`. Its filling shares its storey. The shell writer still requires a common lower and upper pair for shells in the same assembly. Without explicit membership, components use the shell base or the lowest declared storey, falling back to Ground at zero.

### Survey alignment

Attach one `survey_map` to an entry with `project(..., survey: site)`. The anchor can be any model XYZ point. Its corresponding surveyed point is given as easting, northing and height. The local model stays near zero. Use `to_survey(site, xyz)` and `to_model(site, enh)` to convert in either direction.

- Supply either `grid_bearing:`, measured clockwise from grid north to project +Y, or `second:` with a second control mark. Zero aligns +X with east and +Y with north. A positive 90° bearing maps +Y east and +X south. A second point determines heading only.
- `scale:` defaults to 1 and must be positive. IFC4 applies it equally on all three axes. For bearing θ, model X maps along (cos θ, −sin θ) and model Y along (sin θ, cos θ). Subtract the anchor, scale and rotate the difference, then add the surveyed position. The exported origin is the mapped position of model zero.
- `checks:` is a list of independent control marks. A mark takes a name, local XYZ and surveyed ENH. The second mark and all checks must agree within a 3D distance of `tolerance:` (default 1 mm). A failure stops export. The native plan and manifest record the signed residuals in metres. The solver never fits a scale or tilts Z.
- Optional `true_north:` measures the true north direction clockwise from model +Y. It is independent of the projected grid bearing. Optional `vertical_datum:` and `crs:` identify the survey reference. Without a CRS name the export uses the descriptive name “Local survey grid”. No authority code is inferred. Use surveyor-supplied projected coordinates. This release performs no latitude/longitude projection, datum conversion or CRS database lookup.
- IFC4 stores the mapping once with `IfcProjectedCRS` and `IfcMapConversion`. The site and geometry stay local. A residential plot's geographic elevation, if present, must agree with the survey height at local zero. Receiving software must support map conversion to display surveyed coordinates.

## Frames

All geometry is local until placed. Use right-handed Cartesian coordinates. Project XY is horizontal and project +Z is vertical. Local XY is the drawing plane and local +Z is its normal. A parent can itself be tilted. A project-to-survey transform belongs at the exchange boundary. Never bake survey coordinates into reusable geometry. Use two lengths for section coordinates, ring and boundary points, polygon vertices and wall endpoints. Use three lengths for the origin of a frame, a placement or a 3D line or arc point. A direction has three dimensionless components and is normalized for geometric evaluation. Reject zero directions and mixed dimensions. The point `(1m, 500mm, 0m)` is valid.

`frame(origin, z: direction, x: reference)` normalizes Z, projects the reference perpendicular to Z and normalizes that projection as X. Set Y = Z × X. Reject a parallel reference. `place(part, origin)` uses parent axes. `place(part, frame)` uses that basis. Local point `(u,v,w)` becomes `origin + uX + vY + wZ`. Compose inner transforms first. `move(value, dx, dy)` or `move(value, dx, dy, dz)` translates a frame, solid, placed occurrence, assembly, wall or shell in the parent frame. Moving an assembly moves every child once. A two-coordinate move has zero Z displacement. Reject a nonzero project Z move if the value or any descendant is a wall or shell constrained by a base or top level (`E_CONSTRAINT`). Reject the entire operation before moving any child. This includes nested naming groups. Change their level offsets instead. There is no active work plane or implicit reflection.

`rotate(frame, axis: direction, angle: angle)` rotates the basis about an axis through the frame origin expressed in parent coordinates. The origin stays fixed. Positive rotation follows the right-hand rule. Retain the exact angle and axis as a construction until geometry evaluation. The shorthands `:x`, `:y` and `:z` mean the positive unit axes of the parent for this call.

### Working planes

A plane is a frame with a useful constructor. A two-coordinate drawing always uses its own X and Y. Draw once, then place it. All constructors return the same `Frame` type.

| Constructor | Origin and positive local axes in the parent |
|---|---|
| `plane(:xy)` | Parent origin, X, Y, Z |
| `plane(:yz)` | Parent origin, Y, Z, X |
| `plane(:zx)` | Parent origin, Z, X, Y |
| `plane(a, b, c)` | Three 3D points. Origin a. X points from a to b. Z follows (b − a) × (c − a). Y = Z × X after normalization, toward the side containing c. |
| `frame(origin, z: normal, x: reference)` | Use when a normal and an in-plane reference are already known. |

Reject coincident or collinear defining points with `E_FRAME`. Reversing b and c reverses the normal and changes the reference direction. `move` on a frame translates the origin without rotating its axes. Neither operation changes a global work plane.

**Entry · `canopy.slopifc`**

```slopifc
deck = level("deck", 3m)
slope = plane(:xy)
  |> rotate(axis: :x, angle: 30deg)

canopy = rect(2m, 4m)
  |> slab(120mm)
  |> place(slope, on: deck)

assemble(canopy: canopy)
```

`slab(outline, thickness, material: key)` takes a `rect` or `polygon` and a positive length. It makes an unplaced slab with its underside on local XY, growing through its thickness along local +Z. `place` gives it a single occurrence with slot `slab`. It needs no catalog code. The optional `material:` takes a nonempty material key. Omission leaves the material unspecified. A target requiring one must reject that export until a material is supplied. A shell's `floor` has a different reference surface and extends down from its base.

This edition supports a continuous slab of constant normal thickness. Slab voids and plumb edge cuts are reserved for a later slab operation. Reject `holes:` or `along:` on `slab` with `E_ARGUMENT`. A custom profile with voids can be extruded as a part, but a plate or component retains its declared product class. Never silently export one as a slab.

The canopy starts at (0, 0, 3) m. Its 4 m side along local Y has a horizontal run of 2√3 m and rises 2 m. The far underside reaches elevation 5 m. The thickness vector in project millimetres is (0, −60, 60√3). Raising the deck moves the whole slab once. The plate thickness and pitch stay fixed.

**Fragment · pick three points instead of specifying a pitch**

```slopifc
picked = plane((0m, 0m, 3m), (5m, 0m, 3m), (0m, 4m, 5m))
panel = rect(5m, 4m) |> slab(120mm) |> place(picked)
```

This defines a different slope with rise/run = 1/2. The third point determines orientation, never the panel length. Its distance from the origin is √20 m. The panel still measures 4 m along the slope. Here the origin already includes the elevation. Adding `on: deck` as well would raise it another 3 m.

### Solid orientation


`orient(solid, frame)` transforms a solid within its part. It leaves the result a solid and creates no occurrence or storey binding. Multiple calls compose in written order.

**Fragment · one bracket with a flat foot and an upright fin**

```slopifc
foot = rectangle(100mm, 80mm) |> extrude(8mm)
upright = frame((0mm, -3mm, 38mm), z: (0, 1, 0), x: (1, 0, 0))
fin = rectangle(80mm, 60mm) |> extrude(6mm) |> orient(upright)
bracket = part("demo/B1", kind: :component, role: "bracket",
  material: "demo/steel", bodies: {base: foot, rib: fin})
angled = frame((0m, 0m, 0m), z: (0, 0, 1), x: (1, 0, 0))
  |> rotate(axis: (0, 0, 1), angle: 30deg)
```

The foot ends at Z = 8 mm. The fin spans Y = −3 to +3 mm and Z = 8 to 68 mm. They touch without overlapping. `bracket |> place(angled)` turns the whole product through 30° while keeping the two solids in one occurrence.

**Fragment · turn a local vertical member into a beam**

```slopifc
beam_frame = frame((0m, 0m, 3m), z: (1, 0, 0), x: (0, 1, 0))
```

Local X points north, local Y points up and local Z points east. A 2 m extrusion ends at (2, 0, 3) m. A tee flange on local +Y faces up.

### Assemblies on levels

`place(value, origin_or_frame, on: level)` accepts an unplaced part, an unplaced slab or an unplaced assembly whose leaves are already placed part or slab occurrences. The `on:` slot is optional. Compose a parent frame with all child placements. Reject `kit |> place(f1) |> place(f2)` with `E_ARGUMENT`. Wrapping the first placement in a new assembly is valid. In `assemble(child: kit |> place(f1)) |> place(f2)`, apply f1 first and then f2. To reuse a kit, retain the original unplaced assembly.

Walls and shells use project-vertical heights, sill distances and storey targets in this edition. Reject `place` applied to either, directly or through any assembly, even without level ties (`E_CONSTRAINT`). Their 2D endpoints can have any plan direction. Use a placed slab or part for a tilted surface. A future leaning wall constructor must define how to measure its height and cut its openings.

Optional `on: level` on `place` binds the origin to a storey. Only the top placement of each independent tree may set it. An assembly used solely for naming does not count as a placement. Add the level elevation to the origin's project Z coordinate once, then apply the local basis. Descendants inherit that storey. Reject a new outer placement over any level-bound descendant with `E_CONSTRAINT`, even if the new placement has no level. Moving a naming group does not create a placement. An offset target such as `on: deck + 200mm` retains the storey key and adds its offset to the elevation. A subsequent `move` changes only the parent-relative displacement and preserves the binding. Without a binding, coordinates use the parent frame and no storey is inferred.

**Entry · `beams.slopifc`**

```slopifc
deck = level("deck", 3m)
stock = part("demo/T2", kind: :beam, material: "demo/steel",
  body: tee(100mm, 80mm, web: 8mm, flange: 10mm) |> extrude(2m))
kit = assemble(
  near: stock |> place((0m, 0m, 0m)),
  far: stock |> place((1m, 0m, 0m))
)
east = frame((0m, 0m, 200mm), z: (1, 0, 0), x: (0, 1, 0))
assemble(pair: kit |> place(east, on: deck))
```

The axes start at (0, 0, 3.2) and (0, 1, 3.2) m and run east. Raising the deck by 300 mm raises both to 3.5 m. Paths and definition stay unchanged.

## Profiles

A `Profile` is a closed planar material region in local XY. It has one outer boundary, zero or more voids and a datum at local (0, 0). The datum may lie in a hole. It has no length along Z, material, product class, occurrence key or IFC GlobalId. An open polyline is a path and cannot be extruded as an area. A thin sheet needs a real section thickness.

### Standard sections

The following are library calls. Dimensions are overall external dimensions unless stated otherwise. Positive lengths are required except radii, which may be zero. The standard datum is the bounding-box centre. Width is along X, depth along Y. It is never automatically shifted to a centroid or shear centre.

| Constructor | Geometry and constraints |
|---|---|
| `rectangle(b, h)` | Solid rectangle. Distinct from the southwest-based building outline `rect`. |
| `circle(d)` | Solid disk of **diameter** d. |
| `rhs(b, h, wall: t)` | Rectangular hollow section. Inner size (b − 2t) × (h − 2t), both positive. Equal sides give a square hollow section. |
| `chs(d, wall: t)` | Circular hollow section. Outer radius d/2, inner radius d/2 − t > 0. |
| `tee(b, h, web: w, flange: f)` | Centred web of width w < b below full-width top flange of thickness f < h. |
| `i_section(b, h, web: w, flange: f)` | Equal top and bottom flanges, w < b and 2f < h. |
| `channel(b, h, web: w, flange: f)` | Web against −X, opening toward +X. Same dimension bounds as the I section. |
| `angle(b, h, wall: t)` | Legs along bottom and left edges, t < min(b, h). |

`rhs` accepts optional `outer_radius:` and `inner_radius:`, both default zero. Each rounds all four corners of its rectangle with tangent quarter circles. Require twice each radius to be strictly smaller than its rectangle's smaller dimension. Require strict containment after rounding. For a uniform offset with outer radius greater than t, use inner radius equal to outer radius minus t. Never infer production radii from a trade name. The other rectilinear constructors have sharp corners in this edition.

**Library · `lib/sections.slopifc`**

```slopifc
post80 = rhs(80mm, 120mm, wall: 4mm)
rail = chs(60mm, wall: 3mm)
cap = tee(100mm, 80mm, web: 8mm, flange: 10mm)
rounded = rhs(80mm, 120mm, wall: 4mm,
  outer_radius: 8mm, inner_radius: 4mm)
```

Check the sharp post by subtracting 72 × 112 from 80 × 120. The rail area is 171π mm². The tee area is 1,000 + 8 × 70 = 1,560 mm², with flange spanning Y = 30 to 40 mm. Count the web below the flange only. The rounded post loses (4 − π) × (8² − 4²) mm² relative to the sharp one.

### Datum and rotation

`align(profile, point)` subtracts the supplied point in the current section coordinates from every boundary. `turn(profile, angle)` rotates counterclockwise about the current origin as seen from +Z looking toward the origin. Both return profiles and preserve holes. Apply in written order. To place the top centre of the tee on an axis, use `cap |> align((0mm, 40mm))`. Its top then has Y = 0 and its bottom Y = −80 mm. A subsequent `turn(90deg)` makes the flange face −X. It spans X = 0 to 10 mm and the web reaches X = 80 mm. Reversing an axis can change the apparent handedness. Check the resulting frame before placing asymmetric sections.

## Custom sections

`ring(points)` closes a list of at least three distinct 2D points once. Omit a repeated final start. `boundary(start, segments)` accepts an ordered list of `line_to(to)` and `arc_to(through, to)` segments. The last segment must return to the start. Three distinct non-collinear points determine the circular arc through the middle point. Keep the directed arc, including a major arc. Use two arcs for a full circle.

`profile(outer, holes: list)` constructs a region, with holes defaulting to an empty list. Use counterclockwise outer and clockwise inner loops in local XY. Each hole, including its entire boundary, must lie strictly inside the outer loop. Holes must be mutually disjoint, including their boundaries. Positive net area alone is insufficient. Reject reversed winding, self-intersection, zero-length segments, tangency between distinct loops, nesting of holes and nonpositive net area. No implicit repair or union. The supplied coordinate origin remains the datum. For disjoint regions use separate bodies.

`hole(center, diameter)` returns a clockwise circular loop with positive diameter for `holes:`. A disk from `circle` is a material region and cannot be passed as a loop. `regular_polygon(n, across_flats: d)` returns a counterclockwise outer loop centred at the origin with its first flat on +X, traversed toward +Y. Require even integer n ≥ 4 and positive d. Its apothem is d/2. Store both constructors parametrically and compute irrational coordinates only during geometry evaluation.

**Fragment · hex nut blank with an unthreaded bore**

```slopifc
hexagon = regular_polygon(6, across_flats: 18mm)
blank = profile(hexagon, holes: [hole((0mm, 0mm), 10mm)]) |> extrude(8mm)
```

Material area is (162√3 − 25π) mm². The flat-to-flat dimension stays 18 mm without handwritten approximations.

**Library · `lib/facade.slopifc`**

```slopifc
_perimeter = ring([
  (-30mm, -50mm), (30mm, -50mm),
  (30mm, 50mm), (-30mm, 50mm)
])
_cell = (lo, hi) -> ring([
  (-27mm, lo), (-27mm, hi), (27mm, hi), (27mm, lo)
])
twin = profile(_perimeter, holes: [
  _cell(-47mm, -2mm), _cell(2mm, 47mm)
])

mullion = (code, span) -> part(code,
  kind: :member, role: :mullion, material: "demo/aluminium",
  body: twin |> extrude(span)
)
```

Pass a length such as `3m` for `span`. Keep the product code separate from the unit spelling. The outer section is 60 × 100 mm, its two 54 × 45 mm chambers leave a 4 mm web. Net material area is 1,140 mm². A 3,000 mm member occupies 3,420,000 mm³. A gasket of a second material belongs in a separate part. An air chamber is a void in the same profile.

**Fragment · curved cap with a flat underside**

```slopifc
half_round = boundary((-10mm, 0mm), [
  line_to((10mm, 0mm)),
  arc_to((0mm, 10mm), (-10mm, 0mm))
]) |> profile()
```

Its area is 50π mm². Keep the arc in the plan even if a viewer tessellates it.

## Extrusions and sweeps

`extrude(profile, depth, along: :local_z)` produces a capped solid of positive depth. The default `:local_z` follows the section normal. `:project_z` follows the project vertical, measured along that direction. The base stays in its authored plane. Holes pass all the way through along the chosen direction.

**Fragment · two meanings of depth**

```slopifc
section = rectangle(1m, 1m)
normal = section |> extrude(1m, along: :local_z)
vertical = section |> extrude(1m, along: :project_z)
```

If placed with the 30° canopy frame, the two top datums move by (0, −0.5, √3/2) m and (0, 0, 1) m respectively. The second solid is oblique.

**Entry · `upright.slopifc`**

To keep a post vertical with a horizontal base, locate it on the inclined plane and undo the pitch in its own basis. Use one angle binding so the rotations stay paired when the pitch changes.

```slopifc
pitch = 30deg
slope = plane(:xy) |> rotate(axis: :x, angle: pitch)
seat = plane(:xy)
  |> move(0m, 2m, 0m)
  |> rotate(axis: :x, angle: -pitch)

post = part("demo/upright", kind: :column, material: "demo/steel",
  body: rhs(80mm, 120mm, wall: 4mm) |> extrude(3m))
kit = assemble(post: post |> place(seat))
assemble(row: kit |> place(slope, on: level("deck", 3m)))
```

`rotate` keeps the seat origin fixed 2 m along the slope. The outer rotation carries that origin to (0, √3, 4) m in the project. The two rotations cancel for the basis, so the top centre is (0, √3, 7) m. Both frames retain their exact authored inputs. This example locates a post axis. A bearing detail or a cut to fit an inclined surface requires its own geometry.

Keep `:project_z` as a direction rule in the definition. Resolve it for each occurrence after composing all transforms, including `orient`. In section coordinates, apply the inverse rotation to project +Z. Let c be the dot product of the section's unit normal with project +Z. If the extrusion lies in the section plane or within the angular tolerance of that plane, reject it with `E_FRAME`. Otherwise allow either sign of c. For c < 0 the extrusion advances toward local −Z while still going up in the project. Keep the depth positive and preserve the authored winding.

For a profile with net area A and project-vertical depth d, volume is A × d × |c|. With area 1 m² and depth 1 m, a horizontal profile gives 1 m³. A 30° tilt gives √3/2 m³. Reversing the plane normal changes the sign of c and preserves that volume. A shared definition can therefore require different geometry at different rotations. Share mapped geometry only for equivalent resolved solids. If the target cannot preserve the direction and shape, report `E_CAPABILITY`.

`sweep(profile, path, x: reference)` takes a directed 3D path and an explicit fixed X reference. A straight sweep uses the frame at its start and extrudes by the endpoint distance. Neither operation places an IFC occurrence.

**Fragment · one horizontal rail**

```slopifc
axis = line((0m, 0m, 1m), (2m, 0m, 1m))
bar = chs(60mm, wall: 3mm) |> sweep(axis, x: (0, 1, 0))
```

The end caps are at X = 0 and 2 m. Material volume is 342,000π mm³. The reference is mandatory even for circular sections so changing to an asymmetric section retains an orientation.

### Curved paths

`line(a,b)` requires distinct 3D endpoints. `arc(a,through,b)` uses three non-collinear 3D points and follows their order. A single line or arc is a valid path. `path([segments])` joins a nonempty list of these in order. Require coincident ends and matching forward unit tangents at joins. No automatic corner mitres, elbows or fillets. Reject closed paths in this edition.

At each arc-length station use the position as origin and the forward unit tangent as Z. Project the **same** reference into that station's normal plane to obtain X as in [Frames](#frames). Y follows by cross product. The profile datum travels on the path. This defines fixed-reference orientation throughout, including between sampled stations. Fail if the projection vanishes anywhere or the body folds, overlaps itself or cannot be verified before export. Checking endpoints alone is insufficient.

**Fragment · quarter turn**

```slopifc
bend = arc((1m, 0m, 0m), (0.8m, 0.6m, 0m), (0m, 1m, 0m))
curved = rectangle(40mm, 20mm) |> sweep(bend, x: (0, 0, 1))
```

Expect centreline length π/2 m. The 40 mm dimension stays vertical. The other dimension runs radially from 990 to 1,010 mm. A reference of `(-1, 1, 0)` becomes parallel to the tangent inside this arc and must fail. A backend supporting only straight extrusions reports a capability error. Variable sections, lofts, twist laws, copes and general Boolean operations are reserved for later.

## Parts and occurrences

| Value | What it owns | How to reuse it |
|---|---|---|
| Profile | Cross-section and datum | Extrude it at multiple lengths. |
| Solid | Local geometry | Include it in a part body. |
| Part | Definition key, kind, optional role, material, geometry and optional properties | Place repeatedly in different frames. |
| Occurrence | Placement and an eventual path in the assembly | Assign a unique assembly label. |
| Assembly | Named children and their transforms | Return it from a function and embed it under different labels. |

`part(code, kind: k, material: m, body: solid)` requires a nonempty text catalog code and a material. The portable form uses a nonempty text material reference. Alternatively supply `bodies: {name: solid, ...}` for one product made from multiple disjoint or face-touching solids of the same material. Exactly one body form is allowed. Reject overlapping interiors, empty bodies and a body's use as an assembly child. `role:` refines the kind. Optional `properties:` holds a map of text metadata such as manufacturer and finish. Dimensional product data belongs in typed fields or geometry.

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
front = wall((0m, 0m), (6m, 0m), outside, height: 3m)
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

- `wall` and `walls` use local −Y to +Y, from right to left looking along the wall path. The first layer faces outside a counterclockwise rectangular shell. Each layer meets its neighbor at a mitre. Hosted openings span the full thickness.
- `floor` builds upward from the underside to the finished floor level. The last layer is on top.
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

### Part placement and assembly

The edition's kinds are `:member` (optional `:mullion` or `:brace`), `:beam`, `:column`, `:plate`, `:component` and `:fastener`. Beams, columns and plates accept no role. Select the intended product class explicitly. Rotating a member never reclassifies it. A component requires an open text role such as `role: "gasket"` and an explicit target mapping before IFC export. For a fastener supply a role from `:bolt`, `:screw`, `:rivet`, `:anchorbolt`, `:nut` or `:washer`. A local product role need not have an IFC enumeration with the same name. The exporter must check the mapping.

The named slots `diameter:` and `length:` are required positive lengths for `:bolt`, `:anchorbolt`, `:screw` and `:rivet`. Reject them for nuts, washers and non-fastener kinds. These are nominal attributes. A generic solid cannot prove them. Build the attributes and geometry from the same inputs as in [Fasteners and holes](#fasteners-and-holes). A family validation rule is needed to claim dimensional verification.

`assemble(label: value, ...)` takes at least one named building value. `assemble(map)` accepts a nonempty map of building values instead. Nested assembly labels create nested paths. A bare part requires `place` first. Reusing an occurrence value at two paths records two placements. A common part code shares a definition only when all evaluated definition fields agree. Conflicting uses in a generation are errors even across libraries. A material key must resolve in the project material table before IFC export.

## Catalogs

A catalog is an ordinary library of bindings and functions. Pin its revision with the project. Use text codes as durable product references. A slash in a code is data, never an occurrence path separator. A definition can represent a supplier item or an in-house family. Give distinct sizes distinct codes when both occur in the same project. Keep source dimensions and revision provenance with the definition.

**Entry · `screen.slopifc`, importing the twin-cell section above**

```slopifc
import "./lib/facade.slopifc" as facade

standard = facade.mullion("demo/twin-3000", span: 3m)
bays = {a: 0m, b: 1.5m, c: 3m}
screen = bays |> map(x -> standard |> place((x, 0m, 0m)))
assemble(screen: assemble(screen))
```

Expect one part definition, three occurrences and 9 m of stock before allowances. Changing `b` to 1.6 m moves only `objects/screen/b`. Reordering the map has no effect. To add another family, export a new function from the library. The grammar needs no clause for a manufacturer, a profile series or a bolt size.

### Turning rows into a catalog

**Library · `lib/tubes.slopifc`**

```slopifc
_rows = [
  ("R80", 80mm, 120mm, 4mm),
  ("R100", 100mm, 150mm, 5mm)
]
sections = _rows
  |> map((mark, b, h, t) -> (mark, rhs(b, h, wall: t)))
  |> to_map()

tube = (mark, span) -> part("demo/" <> mark <> "-" <> text(span),
  kind: :member, material: "demo/steel",
  body: lookup(sections, mark) |> extrude(span))
```

An importer can call `kit.tube("R80", 3m)` with the alias `kit`. Adding a size requires one data row. Equal lengths written in different units produce the same definition code `demo/R80-3000mm`. Duplicate marks fail at `to_map`. Unknown marks fail at `lookup`.

### Selecting stock and building kits

Use `lookup(map, key)` to select one catalog value by exact text key. The key is local to the map. Report `E_KEY` with the requested key if it is absent. Never select a near match. A map of parts can mix sizes and roles. A list of profile dimensions cannot stand in for a part.

**Entry · `sets.slopifc`, using the hardware library below**

```slopifc
import "./lib/hardware.slopifc" as hw

stock = {
  "D12-L40": hw.pin12,
  "D12-L60": hw.bolt("demo/d12-l60", 12mm, 60mm, 20mm, 8mm)
}

set_at = (size, point) -> assemble(
  bolt: lookup(stock, size) |> place(point),
  washer: hw.ring12 |> place(point)
)

locations = {a: (0mm, 0mm, 0mm), b: (100mm, 0mm, 0mm)}
pairs = locations |> map(p -> set_at("D12-L40", p))
assemble(fixings: assemble(pairs))
```

Expected schedule for this entry alone

| Definition | Pieces | Example occurrence |
|---|---:|---|
| `demo/d12-l40` | 2 | `objects/fixings/a/bolt` |
| `demo/w13` | 2 | `objects/fixings/a/washer` |
| `demo/d12-l60` | 0 | Catalog entry only, omitted from output |

Use the same pattern for brackets, gaskets, hangers and other families within the supported product kinds. Attaching a kit to a member, creating cuts and asserting compatibility are separate operations. A size selector alone proves none of them.

## Fasteners and holes

Use a profile void for a constant through-hole. A fastener is a placed part with its own identity. It does not drill an adjacent body. A contact between solids creates neither a fastening relationship nor an engineering check.

**Library · `lib/hardware.slopifc`**

```slopifc
bolt = (code, diameter, length, head_d, head_h) -> do
  shank = circle(diameter) |> extrude(length)
  head = circle(head_d) |> extrude(head_h) |> move(0mm, 0mm, -head_h)
  part(code, kind: :fastener, role: :bolt,
    material: "demo/steel", diameter: diameter, length: length,
    bodies: {shank: shank, head: head})
end

washer = (code, bore, outside, depth) -> part(code,
  kind: :fastener, role: :washer, material: "demo/steel",
  body: chs(outside, wall: (outside - bore) / 2) |> extrude(depth)
)

pin12 = bolt("demo/d12-l40", 12mm, 40mm, 20mm, 8mm)
ring12 = washer("demo/w13", 13mm, 24mm, 2mm)
```

The bolt's local origin is its under-head bearing centre. +Z runs down the shank in the part's own frame. The simplified head occupies [−8, 0] mm, the shank [0, 40] mm. For bolts require positive nominal `diameter:` and `length:`, measuring length from bearing face to tip. This example omits threads and drive detail. The washer's bore is 13 mm. It remains a separately countable item. For a hex nut, use `regular_polygon` and `hole` as in [Custom sections](#custom-sections). Use another library function for its dimensions.

**Entry · `connection.slopifc`**

```slopifc
import "./lib/hardware.slopifc" as hw

outline = ring([
  (-40mm, -30mm), (40mm, -30mm), (40mm, 30mm), (-40mm, 30mm)
])
bore = hole((0mm, 0mm), 14mm)
plate_body = profile(outline, holes: [bore]) |> extrude(10mm)
base = part("demo/p80", kind: :plate, material: "demo/steel",
  body: plate_body)

assemble(
  bolt: hw.pin12 |> place((0mm, 0mm, 0mm)),
  washer: hw.ring12 |> place((0mm, 0mm, 0mm)),
  plate: base |> place((0mm, 0mm, 2mm))
)
```

Expect three occurrences. The washer spans Z = 0–2 mm and the plate 2–12 mm. The plate's 14 mm hole leaves 1 mm radial clearance to the nominal shank. The washer leaves 0.5 mm. The shank projects 28 mm beyond the plate. The plate volume is (4,800 − 49π) × 10 mm³. Replacing the bolt changes no hole dimensions. To coordinate them parametrically, derive both from a shared dimension and explicit allowances.

A parts schedule groups placed catalog parts by definition code and counts each occurrence path once. An inline slab, wall or floor has no definition code and stays out of this schedule. Count such building elements separately by path. Bodies, chambers, assembly containers and unplaced catalog entries contribute no additional pieces.

Two occurrences of one code still share one schedule line when `:project_z` produces different bevels. Calculate material quantities from each resolved solid before summing. For one horizontal and one 30° placement in the [extrusion example](#extrusions-and-sweeps), report two pieces and a total volume of 1 + √3/2 m³. Use distinct codes when fabrication must distinguish the cuts. Use separate children when replacement, material, ownership or counting must differ. A single-product kit cannot also count its internal bodies as independent products.

## Building elements

`level(z)` creates an anonymous preview level. `level(key, z)` creates a shared keyed level in project coordinates. Its key is nonempty text, for example `level("deck", 3m)`. Only keyed levels may be referenced by managed output. Two definitions with the same level key must agree. Do not merge differently keyed levels at equal elevations. A level plus or minus a length creates an offset target with a live reference. Use `first - ground` for a span that depends on both levels. Omitted `from:` is valid even in managed output. Local zero creates no level reference. IFC builds must resolve an explicit [spatial container](#mapping-guide).

`rect(width, depth)` starts at the southwest corner (0, 0), proceeds east along the south edge, then north, west and south. `polygon(pairs)` takes a counterclockwise ordered list. Each text key labels the outgoing edge. Close once, rejecting duplicate labels, crossing edges and zero length. `area(shell)` returns its reference loop area before offsets.

**Fragment · explicit outline**

```slopifc
plan = polygon([
  ("south", (0m, 0m)), ("east", (8m, 0m)),
  ("north", (8m, 6m)), ("west", (0m, 6m))
])
```

| Call | Result and requirements |
|---|---|
| `walls(plan, thickness, from: base, to: top)` | Shell with a centred wall per edge. Positive positional thickness. Replace `to:` with positive `height:` for fixed height. Base defaults to local zero. A bound top must be higher than the base. |
| `wall(a, b, thickness, height: h)` | One oriented wall between distinct 2D points. Positive positional thickness. Optional `from:` sets the base. Supply exactly one of `to:` and `height:` as for `walls`. |
| `door(width)` | Unplaced door. Optional `height:` defaults to 2.1 m, sill fixed at zero. |
| `opening(width, height: h, sill: s)` | Rectangular through-opening without a filling. Height is required. The sill defaults to zero. Its body carries `unfilled: true` and occupies only the opening slot. |
| `window(width)` | Unplaced window. Optional `height:` 1.4 m, `sill:` 900 mm and `panes:` 1. Positive dimensions and integer pane count, nonnegative sill. |
| `with(item, field: value)` | Copy a door, window or empty opening, replacing declared dimensions before placement. Only windows accept `panes:`. Recheck every constraint. |
| `at(item, station)` | Place its near jamb at the distance along the authored edge. Reject repeated placement. |
| `host(shell, south: items, ...)` | Add maps of placed openings by edge and return the complete shell. `host(shell, edge_map)` accepts a map from edge keys to those same opening maps. `host(wall, items)` needs no selector. |
| `floor(shell, thickness)` | Add one floor below the base, positive thickness, reference loop as footprint. |
| `roof(shell, :hip, pitch: angle)` | Add one roof with eaves on the top loop and pitch strictly between 0 and 90 degrees. Solver support required. |
| `space(outline, name, height: h)` | Name a room with a rectangular or polygonal footprint, extruded upward by a positive height. Place it on an explicit level. It becomes an IfcSpace aggregated under the storey. |
| `flat_roof(outline, thickness)` | Place a horizontal roof with positive thickness on an explicit level. Its XY footprint can be rectangular or polygonal. Placement sets the underside. |
| `gable_roof(rectangle, thickness, pitch: angle)` | Two roof slabs with equal normal thickness, plumb ends, and pitch strictly between 0 and 90 degrees. The ridge runs along project X, halfway across the Y span. Use a project-aligned placement on an explicit level at the low corner of the underside. |
| `clip_to(value, roof)` | Trim a wall or shell to the underside of a placed gable. Supply sufficient stock with `height:` and include the roof separately in the assembled result to export it. Reject a second cut, a bound wall top, insufficient roof coverage, an opening through the slope or a cut through the base. |

An independent roof takes an optional `material:` key. Author the full roof footprint including overhangs. The gable roof exports one IfcRoof and two aggregated IfcSlab children with manifest slot `roof_slope`. The cut belongs to the wall value. Moving an already clipped wall translates the cut with it. For a different intersection, move the wall before calling `clip_to`. The window study varies the eave elevation and reuses one roof to cut all four walls.

A placed slab can take `role: :floor`, `:base_slab` or `:roof` to specify its IfcSlab classification. Omit the role for NOTDEFINED. A roof slab stays a single IfcSlab. The `flat_roof` constructor creates an IfcRoof. Spaces and independent roofs share the corner and level conventions of placed slabs. Room boundaries are explicit geometry. The compiler does not infer them from walls.

Both `wall` and `walls` accept optional `external:` (boolean) and `fire_rating:` (nonempty text) values for Pset_WallCommon. Equal sets are shared. The exporter does not infer or certify a rating.

Doors and windows accept positive `frame_width:` and `frame_depth:` lengths, including via `with`. The first sets the face width of each rail, jamb and mullion. The second sets the depth centred on the wall. A frame must leave clear panel space. Omitted dimensions use up to 50 mm face width and 80 mm depth, scaled down for small openings or thin walls. The schematic glazing depth is a quarter of the frame depth and a door leaf is half. Frame dimensions apply only to the filling.

Stations use the untrimmed directed centreline. Require 0 ≤ station and station + width ≤ edge length. Require 0 ≤ sill and sill + height ≤ wall height. Equality is allowed. Reject overlapping opening interiors in the wall plane, missing sides and reused keys even across separate host calls. For equal-thickness shell walls, mitre each corner along the angle bisector by intersecting adjacent inner offset lines and adjacent outer offset lines, then joining those intersections. Reject collinear vertices, collapsed offsets and crossing wall faces. Require the full opening width on both wall faces after trimming. For a 200 mm wall at a square convex corner, the inner face starts 100 mm from the vertex. A jamb at 50 mm fails and one at 100 mm passes that corner check. Standalone walls have square ends. Geometry validation after edits uses the same rules. A floor or roof cannot be attached twice.

## Identity and edits

The project manifest supplies a project ID. Within it, use a typed path and an identity slot for each durable occurrence. Keep path segments as an array. Display them separated by `/`, escaping `~` as `~0` then `/` as `~1` within a segment. Reject empty segments and control characters. The same rules apply to generated keys. Never use source position, map traversal index or geometric closeness as identity.

| Target | Display path | Slot |
|---|---|---|
| First storey | `levels/first` | level |
| South wall | `objects/house/walls/south` | wall |
| Living window | `objects/house/walls/south/living` | filling |
| Its void | `objects/house/walls/south/living` | opening |
| Right post | `objects/right` | member |
| Shared post definition | `definitions/demo~1post-3m` | part_type |
| Standalone wall named east | `objects/east` | wall |
| Its window named w1 | `objects/east/w1` | filling and opening, separately |

A part definition has its own key `["definitions", code]` within the project. When the adapter creates an IFC type object, persist its GlobalId separately from all occurrences. Preserve it across compatible definition changes and verify the type links on reopen. Renaming the code requires explicit migration to keep that identity. Changing just one occurrence to another type leaves the other instances linked to the original definition.

Shell children reserve `walls`, `floor` and `roof` below that shell. Assembly children occupy their own named paths. Copying an assembly rebinds internal occurrences to the new prefix, retaining references to shared project levels and part definitions. Changing a label retires and creates unless an explicit one-to-one migration is checked against both generations. The identity slot is the part kind for part occurrences. A product role refines that kind. Changing `:mullion` to `:brace` within the same member slot keeps identity when the target permits an in-place update. A different slot means retirement and creation. Block an incompatible IFC class change until explicitly reconciled. Persist distinct GlobalIds for filling and opening. A preview can contain anonymous building values. Publishing or retaining a hand edit requires durable identity.

Source defines the baseline, including `with`. Keep hand edits in a versioned data-only sidecar, keyed by project, path, slot and owned field, with both expected baseline and desired value. Bind it to the previous generation, model digest, IFC schema, compiler and library versions and actual identity table. Verify the pair and compare live owned fields before replay. Unknown versions, duplicate IDs, missing edited targets and unrecorded changes block publication.

- Replay only when the edited field's baseline still matches, even if a changed baseline would equal the edit. A different field may change independently.
- Revalidate the entire affected result. A sill override from 900 to 1,000 mm and a new 1,900 mm height exceed a 2,800 mm wall by 100 mm. Report the conflict and keep the last good generation.
- Preserve unowned properties and relationships or refuse the write. A part definition change affects all its uses. Never implement an occurrence edit by mutating the shared type. Unsupported edits require a new source variant or explicit reconciliation.

Collect dependencies from actual references. Moving a level invalidates tied walls and derived objects. Matching elevations are advisory. Reject dependency cycles with a path. Recompute each affected node once after its prerequisites. Report blocked descendants separately from unaffected preview results.

For `extrude(first - ground)` the semantic plan contains the evaluated depth, for example `"depth_mm": "3000"`. Keep both level reads in separate invalidation metadata. Track reads through calls, arithmetic and branch selection. The dependencies do not participate in definition equality. A source change recomputes the affected expressions. An attempted sidecar change to a level must trigger re-evaluation from source with the reconciled level inputs, or block with `E_CONFLICT` if that is unavailable. Never patch only the level row and leave derived depths stale.

## Compilation and IFC

1. Decode, lex and parse with file spans. Resolve imports and names. Type-check and evaluate the pure reachable program under a shared budget.
2. Instantiate occurrences, references and definitions. Validate profiles, hosting, identity and simple solids. Produce a versioned intent plan with separate source map, dependency data and verification report.
3. Compare the plan against the prior generation. Replay eligible edits and validate again. Report create, update, retire, unchanged, conflict, blocked and advisory results.
4. For a build, check the requested schema, exchange requirements and adapter capabilities before writes. Resolve all pending geometry checks as specified below. Generate on a private copy through slopifc. Reopen to verify dimensions, transforms, references, IDs, unowned data and counts.
5. Publish the verified IFC and manifest in a new generation directory by switching one current-generation pointer. A failure before the switch keeps the old pair usable. Never overwrite two live files independently or publish a valid subset of a failed model.

### Geometry checks

Validate dimensions, planar loops and simple parallel extrusions in the planner. Check a solid in its final occurrence frame when placement affects it. For general solid intersections and curved sweep validity, a preview may report a **pending check** with the occurrence path and required operation. A pending check is neither success nor proof of invalidity. Keep this report outside semantic JSON. Every build must run the checks for the current inputs and pinned tolerances before IFC writes. Missing verification capability blocks the build (`E_CAPABILITY`). A proven overlap or invalid sweep fails with `E_BODY` or `E_PATH`.

For two bodies in one part, face contact is allowed. With the project's length tolerance ε, classify signed separation within [−ε, ε] as contact, larger positive values as a gap and deeper penetration as overlap. Use minimum separating translation for penetration depth. If the measured interval straddles classifications, require a more precise check or block. Never use this rule to repair an invalid profile void, change dimensions or merge identities.

### Plan representation

The intent plan depends only on the entry, its imports and pinned language and library versions. Keep GlobalId history, material resolution and project settings in the manifest. Store material keys in the plan. Keep source locations, dependency metadata, validation results and generation information separate so a clean compile matches an incremental one.

Canonical semantic JSON uses UTF-8, object keys sorted by unsigned UTF-8 bytes, ordered arrays, normalized decimal strings for measured inputs and no timestamps. Strip redundant fractional zeros and negative zero. Use millimetres, degrees and derived millimetre powers. Preserve analytical construction parameters, frames and directed paths. Serialize direction components as the exact supplied decimal strings before projection or normalization. A component equal to `1 / 3` needs explicit rounding or a rescaled input direction such as `(1, 3, 0)` instead of `(1 / 3, 1, 0)`. Normalize only in geometry evaluation. Equivalent scaled inputs can therefore differ in the intent plan. Keep generated meshes and source locations outside semantic comparison. Cache inputs include compiler and library versions, transitive module contents, pinned catalog revisions, target, tolerances and limits. Never execute data in a manifest or imported IFC.

Canonical bytes have no BOM, trailing newline or insignificant whitespace. Use literal Unicode except for double quotes and backslashes (escape each with a backslash) and U+0000 through U+001F (lowercase `\u00xx` escapes). Omit absent and empty optional sections and options equal to declared defaults, including zero RHS radii and `along: :local_z`. Keep required fields, including the basis of identity frames. Distinguish semantic definition equality from geometric equivalence. Compare normalized definitions by these bytes.

A placement carries a `frames` array, applied from innermost to outermost. Each record stores the authored origin and unnormalized X reference and Z direction. For a bare point use the identity basis. For named planes use the unit axes in the working plane table. For a three-point plane use b − a as X and (b − a) × (c − a) as Z, using numerical coordinates in millimetres before normalization. Serialize axis symbols as their unit vectors. Optional `rotations` stores a list of `{"angle_deg":"30","axis":["0","0","1"]}` operations in application order. Apply them to the basis about the frame origin. Fold a parent-relative move into the placement origin. For a naming-only assembly, descend recursively to each placed child and update its outermost origin. Stop at each placement and translate it exactly once. Do not append a translation frame. Keep `on` on the outermost frame only. Do not flatten compositions into rounded world directions. Order occurrences lexicographically by path segments and then slot, using the same byte ordering as object keys. Examples add whitespace for legibility.

A solid with local transforms has a `transforms` array on its own construction record. Append one entry per call in evaluation order. Encode `orient` as `{"frame": F, "op": "orient"}` where F is a frame record without `on`. Encode `move` as `{"delta_mm": ["0","0","-8"], "op": "move"}` for the example bolt head. Supply all three components, including zero for omitted Z. Omit the array when there are no calls. Never combine or reorder these operations. In particular, moving a solid before orienting it also rotates its displacement. Occurrence placement happens after these solid-local operations. For a project-vertical extrusion include `"along": "project_z"` on the extrusion record.

**Complete plan · `facade.slopifc`**

This fixture has exactly the three top-level keys below. Its definition and both placements are complete. The next beam fragment illustrates a separate, later milestone.

```json
{
  "definitions": {
    "demo/post-3m": {
      "body": {
        "depth_mm": "3000",
        "op": "extrude",
        "profile": {"b_mm": "80", "h_mm": "120", "op": "rhs", "wall_mm": "4"}
      },
      "kind": "member",
      "material": "demo/steel",
      "role": "mullion"
    }
  },
  "format": "authoring/1",
  "occurrences": [
    {
      "definition": "demo/post-3m",
      "frames": [
        {"origin_mm": ["0", "0", "0"], "x": ["1", "0", "0"], "z": ["0", "0", "1"]}
      ],
      "path": ["objects", "left"],
      "slot": "member"
    },
    {
      "definition": "demo/post-3m",
      "frames": [
        {"origin_mm": ["2000", "0", "0"], "x": ["1", "0", "0"], "z": ["0", "0", "1"]}
      ],
      "path": ["objects", "right"],
      "slot": "member"
    }
  ]
}
```

**Partial plan · far beam in [Assemblies on levels](#assemblies-on-levels)**

```json
{
  "levels": {"deck": {"elevation_mm": "3000"}},
  "occurrences": [
    {
      "definition": "demo/T2",
      "frames": [
        {"origin_mm": ["1000", "0", "0"], "x": ["1", "0", "0"], "z": ["0", "0", "1"]},
        {
          "on": {"key": "deck", "offset_mm": "0"},
          "origin_mm": ["0", "0", "200"],
          "x": ["0", "1", "0"],
          "z": ["1", "0", "0"]
        }
      ],
      "path": ["objects", "pair", "far"],
      "slot": "beam"
    }
  ]
}
```

The inner 1,000 mm along X becomes a 1,000 mm displacement along project Y. Changing only `levels.deck.elevation_mm` to `"3300"` leaves the frame records untouched and raises the start from 3,200 to 3,500 mm.

**Complete plan · [`canopy.slopifc`](#working-planes)**

The slab occurrence carries `body` directly instead of a `definition` reference. The local outline and thickness describe its solid. Optional `material` belongs on the occurrence. For a polygon use `{"op":"polygon","vertices":[["south","0","0"],…]}` with each outgoing edge label followed by X and Y in millimetres. Preserve traversal order. Omit the empty definitions table.

```json
{
  "format": "authoring/1",
  "levels": {"deck": {"elevation_mm": "3000"}},
  "occurrences": [
    {
      "body": {
        "op": "slab",
        "outline": {"depth_mm": "4000", "op": "rect", "width_mm": "2000"},
        "thickness_mm": "120"
      },
      "frames": [
        {
          "on": {"key": "deck", "offset_mm": "0"},
          "origin_mm": ["0", "0", "0"],
          "rotations": [{"angle_deg": "30", "axis": ["1", "0", "0"]}],
          "x": ["1", "0", "0"],
          "z": ["0", "0", "1"]
        }
      ],
      "path": ["objects", "canopy"],
      "slot": "slab"
    }
  ]
}
```

### Mapping guide

These are candidate representations checked against buildingSMART's IFC 4.3 documentation. A schema entity alone does not establish support in slopifc, IFC4 or a recipient's exchange view. Test the actual target before enabling each mapping. Preserve the authoring definition and its placement even when a representation is shared.

| Intent | Candidate IFC representation and check |
|---|---|
| Part definition | Choose a concrete [IfcTypeProduct][type] subtype such as IfcMemberType. Use [IfcRelDefinesByType][typed] for occurrence links. A shared representation map may supply [IfcMappedItem][mapped] geometry. Apply occurrence placement once. |
| Material and metadata | Resolve the material key to IfcMaterial and associate via [IfcRelAssociatesMaterial][material]. Put declared text properties in an agreed type property set with names and value types preserved. Reject unmapped metadata. |
| Solid and open structural shapes | Map disks and rectangles to IfcCircleProfileDef and IfcRectangleProfileDef. Check the axes and radii of IfcIShapeProfileDef, IfcUShapeProfileDef and IfcLShapeProfileDef for I, channel and angle sections. These are closed material regions even when the section has an open side. |
| Datum and turn | Use [profile position][position] when available. For `align((dx, dy))` translate by (−dx, −dy) in the current section coordinates. Rotate both that translation and the basis for a subsequent turn. Transform arbitrary curves directly when needed. |
| RHS, CHS, tee | [IfcRectangleHollowProfileDef][rhs], [IfcCircleHollowProfileDef][chs], [IfcTShapeProfileDef][tee]. Map diameter to radius exactly once. Check profile origin, flange direction and radii. |
| Custom material region | [IfcArbitraryProfileDefWithVoids][voids] for the twin-cell mullion. A simple closed section needs no void list. Holes in a profile are distinct from hosted wall openings. |
| Straight or curved body | For normal and oblique straight extrusions, use [IfcExtrudedAreaSolid][extrusion] with positive depth and the resolved direction in solid coordinates. Verify target support for oblique directions and negative local Z components. Reject unsupported cases with `E_CAPABILITY`. Consider [IfcFixedReferenceSweptAreaSolid][sweep] only when path, orientation and target agree. |
| Product classes | For a placed slab, check that IfcSlab and the proposed placement suit the exchange target. Use IfcBeam, IfcColumn or IfcPlate for the corresponding explicit kinds, and IfcMember with [BRACE][member] for bracing. A component needs a mapping for its text role. |
| Multiple bodies | Use multiple compatible items in one [IfcShapeRepresentation][shape] for a single product. If the target cannot preserve that structure, report the missing capability. Do not multiply the part count. |
| Mullion | IfcMember with the [MULLION designation][member] for a curtain wall member. An assembly label does not create a curtain-wall relationship. Physical parent assignment requires a future relationship API or an explicit adapter policy. |
| Fastener | Use [IfcMechanicalFastener][fastener] with [BOLT, ANCHORBOLT, SCREW or RIVET][roles] as applicable. Check nominal diameter and length on [IfcMechanicalFastenerType][hardware] for IFC 4.3 and verify field placement for other targets. |
| Nut and washer | No dedicated NUT or WASHER value in that [enumeration][roles]. Require an agreed user-defined mapping with a meaningful type label or report unsupported. |
| Assembly | An authoring namespace alone implies no IFC aggregation. Require a declared export policy for physical assemblies, type links, containment and connections. |

For spatial containment, resolve the base level or `on:` to a storey. Offsets do not change the storey. For unbound products the export configuration must name a valid default container. Fail with `E_CAPABILITY` if none is available. Assign each top-level physical product once using [IfcRelContainedInSpatialStructure][contains]. A physical aggregate carries containment for its children under this policy. A naming group leaves containment to its physical children. Never guess the storey from the nearest elevation.

Never silently replace a missing exact mapping with a proxy, triangulation, filled void or dropped child. A receiver-specific representation strategy requires a separately declared policy. Preserve intervals and placement relative to the original host on reopen.

## Diagnostics

Use a stable code, file and 1-based line and Unicode scalar column, offending span, expected and actual value, occurrence path when known, and related definition or call sites. Sort by path, source location and code. A capability failure must identify the missing operation and target.

When a callback fails while evaluating `map` over a keyed map, the JSON diagnostic includes `map_keys` from the outermost map to the failing entry. For example, `"map_keys": ["ground", "W/02"]` identifies a window schedule row. The slash stays inside the mark. The original error code, location and `calls` remain available. Lists contribute no keys. A static error found before iteration has no row context.

**Reject · `bad.slopifc`**

```slopifc
tube = chs(40mm, wall: 20mm)
p = part("bad", kind: :member, material: "demo/steel", body: tube |> extrude(1m))
assemble(sample: p |> place((0m, 0m, 0m)))
```

```text
bad.slopifc:1:24 E_PROFILE_VOID
  wall is 20 mm. A 40 mm outside diameter requires a wall below 20 mm.
  Inner radius would be 0 mm.
```

| Code | Minimal trigger |
|---|---|
| `E_SYNTAX` | Invalid token, malformed call or broken expression |
| `E_TYPE` | Incompatible branches or tuple arity mismatch |
| `E_ROOT` | Managed output without a named root assembly |
| `E_PROFILE` | Reversed winding or self-intersection |
| `E_BODY` | Empty body or overlapping solid interiors |
| `E_NAME` | Reference before definition or import cycle |
| `E_ARGUMENT` | Duplicate parameter or second placement |
| `E_DIMENSION` | Unit dimension mismatch such as `1m + 2deg` |
| `E_VALUE` | Correctly typed value outside its domain, such as `extrude(0m)` after a profile, `1m / 0`, `4..2`, `count(5m / 1.5m)` or zero panes |
| `E_CONSTRAINT` | Placement violates an object or storey constraint |
| `E_PRECISION` | Repeating decimal in a decimal-only field or length converted to text |
| `E_KEY` | Repeated map label or conflicting part code |
| `E_PROFILE_VOID` | Collapsed bore or hole touching the outside |
| `E_FRAME` | Zero direction or parallel sweep reference |
| `E_PATH` | Sharp turn without a tangent transition |
| `E_HOST` | Opening outside its wall |
| `E_LIMIT` | Nested expansion above the project budget |
| `E_CONFLICT` | Edit baseline diverged or identity missing |
| `E_CAPABILITY` | Target cannot preserve the requested geometry or semantics |

Use the most specific code available. A collapsed RHS void is `E_PROFILE_VOID` even though a parameter caused the collapse. Use `E_VALUE` when no more specific value diagnostic applies.

Pin source byte, module count, call depth, arithmetic size, generated node and geometric complexity limits per compiler profile. Count aggregate work, including nested maps and imported modules, before oversized allocation. Pin length and angle tolerances for geometric tests, separately from exact arithmetic. A tolerance may classify a geometric ambiguity as an error. It never merges identities or silently snaps a gap.

## Conformance

Examples serve as executable documentation tests. Extract each entry with its named libraries, compare the normalized result or diagnostic, and repeat after whitespace changes. An unavailable adapter is a capability result, never a passing geometry test.

### First milestone

**Planner harness only · no building root or IFC required**

```slopifc
["lounge", "study", "kitchen"]
|> map(room -> "south/" <> room)
|> windows(width: 1.2m, height: 1.4m)
|> override("south/study", sill: 750mm)
|> preview(width: 1.6m)
```

Only in the harness, the final expression returns a W1 preview. A recipe represents one baseline with keyed edits. A preview returns changed records, conflicts and a candidate successor. Keys here are opaque text, including any slash.

| Harness call | Contract |
|---|---|
| `windows(keys, …)` | A list of unique, nonblank text keys creates a W1/1 recipe. Apply optional named fields over the W1 defaults below. |
| `override(recipe, key, …)` | Supply at least one named field to edit a known key. Record its current baseline and the desired value. Setting the field back to baseline clears the edit. |
| `preview(recipe, …)` | Optional `keys:` replaces the full key list. Omission preserves the keys. Optional named fields replace common defaults for this preview. Omitted fields retain the input baseline. |

The ellipsis denotes only the following named fields. These are the [Python planner's W1/1 defaults](../src/slopifc_authoring/recipes.py), independent of the general `window` constructor.

| Field | Default | Inclusive range |
|---|---|---|
| `width:` | 1200 mm | 600–3000 mm |
| `height:` | 1400 mm | 400–2400 mm |
| `panes:` | 2 | 1–4, integer |
| `frame:` | 60 mm | 40–120 mm |
| `sill:` | 900 mm | 0–1200 mm |

Expect six changed records (three openings and three fillings), the study sill retained at 750 mm and no conflicts. Reorder the inputs and compare by key. To test replay, change **only the final call** in the example, keeping the existing edit.

| Replacement final call | Expected outcome |
|---|---|
| `preview(sill: 800mm)` | `E_CONFLICT`, parameter drift from 900 to 800 mm |
| `preview(keys: ["south/lounge", "south/kitchen"])` | `E_CONFLICT`, edited key removed |
| `preview(width: 599mm)` | `E_VALUE`, width below the W1 range |

A replay conflict is a completed preview. Emit `E_CONFLICT` alongside the result, with `changed` equal to `[]`, a nonempty `conflicts` array and `next` equal to `null`. Preserve the original recipe. Invalid input such as `preview(width: 599mm)` instead stops evaluation with a diagnostic and no preview payload.

Changing `windows` to start at `sill: 800mm` before the edit records an 800 mm baseline and allows the width preview. Omitting the study before `override` gives an immediate `E_KEY`, as do blank or duplicate input keys. An unknown field is `E_ARGUMENT`.

The Python W1 boundary requires integer millimetres, shared defaults and no station field. Report `E_CAPABILITY` for fractional millimetres, per-bay generated widths or nonzero station requirements at that boundary. Check types and dimensions before conversion, then representability before inclusive limits. Never label generated variation as a hand edit. Keep placement in the full plan.

### First building plan

After the W1 harness, compile [`facade.slopifc`](#first-program) to plan JSON without IFC. Compare the entire [complete plan](#plan-representation) after canonical serialization. Require two member slots, one shared definition and no backend calls. Replacing `3m` with `3000mm` or adding explicit `outer_radius: 0mm` must leave the plan unchanged. Changing `wall: 4mm` to `wall: 40mm` must fail with `E_PROFILE_VOID` and emit no plan.

The first building milestone requires the grammar, names, exact units and the calls in that fixture only. Support sharp `rhs`, local `extrude`, single-body `part` of kind `:member` with role `:mullion`, point `place` and named `assemble`. Report `E_CAPABILITY` for recognized features outside the milestone. The W1 harness has its own entry contract. Working planes, general solid verification, hosted walls, edit replay for buildings and IFC writes follow separately.

### Subsequent test groups

| Group | Positive result | Failure or change test |
|---|---|---|
| Lexical and typing | Leading pipe across a comment, lambda with a local block inside a call, named arguments and exact units | Reject duplicate arguments, unknown units and a type error in a skipped branch. |
| Collections | Preserve polygon winding. Canonicalize map order. | Reject duplicate decoded keys, descending `4..2` and unbounded expansion. |
| Profiles | Check the post, rail, tee, twin-cell, rounded RHS and semicircle against the areas above. | Reverse a hole, collapse a web, move a hole outside the profile, overlap two holes and touch an edge. |
| Working planes | Check the canopy run, rise and thickness. Compare normal and vertical depth. | Reject three collinear points and a project-vertical extrusion in a vertical plane. |
| Project-vertical depth | Reverse the plane normal. Verify that positive depth still goes up and volume is unchanged. | Block export if the target cannot preserve the negative local Z component. |
| Part counts | Place one code flat and at 30° with project-vertical depth. Check one schedule line, two pieces and the sum of their actual volumes. | Adding an inline slab must leave catalog counts unchanged. |
| Nested movement | Moving a group of placed posts preserves their storey keys and adds no frame. | Block a vertical group move containing a level-tied wall, including one nested twice. |
| Level reads | A level difference and a literal can give equal depth fields. | Moving the upper level recomputes the derived depth only. |
| Frames and sweeps | Check both end frames and interior orientation on the bend. | Detect the interior singularity and a zero-length path. |
| Catalog | Count three identical mullions. Move one without changing its key. | Reject a conflicting definition and preserve the other occurrences on edit. |
| Hardware | Check radial clearances, bearing planes, plate net volume and three counted leaves. | Verify the bolt creates no hole by itself. Reject unavailable washer mapping. |
| Hosted IFC | Move a level by 300 mm. Resize 20 keyed windows and reopen with all 40 opening and filling IDs. | Keep an unrelated property and the previous pair after a failed late operation. |
| Determinism | Compare clean and incremental plans after equivalent unit spelling and local renames. | Invalidate a transitive library edit even when the caller text is unchanged. |

## Grammar

EBNF uses quotes for terminals, brackets for optional syntax, braces for repetition and `|` for alternatives. `EOL` means a logical separator. Collapse consecutive separators and insert a final separator after a nonempty complete form at EOF if needed. The parser distinguishes a binding by the following single equals token, a lambda by the arrow after its parameter list and a named slot by a label followed by a colon.

```ebnf
entry     = { import EOL } { binding EOL } expr EOL EOF ;
library   = { import EOL } { binding EOL } EOF ;
import    = "import" STRING "as" ID ;
binding   = ID "=" expr ;
expr      = lambda | disj ;
lambda    = ( ID | "(" ID { "," ID } ")" ) "->" ( expr | block ) ;
block     = "do" EOL { binding EOL } expr [ EOL ] "end" ;
disj      = conj { "or" conj } ;
conj      = negation { "and" negation } ;
negation  = "not" negation | compare ;
compare   = pipe [ ("==" | "!=" | "<" | "<=" | ">" | ">=") pipe ] ;
pipe      = range { "|>" call } ;
range     = concat [ ".." concat ] ;
concat    = sum { "<>" sum } ;
sum       = product { ("+" | "-") product } ;
product   = unary { ("*" | "/") unary } ;
unary     = "-" unary | primary ;
primary   = NUMBER | MEASURE | STRING | ":" ID | "true" | "false"
          | name | call | list | mapValue | tuple | "(" expr ")"
          | "if" "(" expr "," expr "," expr ")" ;
name      = ID [ "." ID [ "." ID ] ] ;
call      = name "(" [ arg { "," arg } [ "," ] ] ")" ;
arg       = label ":" expr | expr ;
label     = ID | STRING ;
list      = "[" [ expr { "," expr } [ "," ] ] "]" ;
mapValue  = "{" [ pair { "," pair } [ "," ] ] "}" ;
pair      = label ":" expr ;
tuple     = "(" expr "," expr { "," expr } ")" ;
```

Scan the longest valid token. `NUMBER` uses decimal digits as specified above. `MEASURE` joins a number to one literal unit with no whitespace. `ID` excludes keywords. Trailing commas are allowed only in nonempty ordinary calls, lists and maps. The grammar checks form. Arity, types, reachability and geometric constraints are semantic checks.

## Library index

Names below are unqualified built-ins. Imported names use the local module alias. See the [residential kit](#residential-kit) for its six qualified functions. The three planner harness functions have no meaning in building files.

| Task | Names |
|---|---|
| [Calculate](#values-and-units) and [branch](#calls-and-functions) | `round_to`, `count`, `floor_count`, `ceil_count`, `text`, `if` (special form) |
| [Generate](#collections) and [select](#selecting-stock-and-building-kits) | `map`, `to_map`, `merge`, `lookup` |
| [Set axes and placement](#frames) | `plane`, `frame`, `rotate`, `orient`, `place`, `move` |
| [Choose a section](#standard-sections) | `rectangle`, `circle`, `rhs`, `chs`, `tee`, `i_section`, `channel`, `angle` |
| [Change a datum](#datum-and-rotation) | `align`, `turn` |
| [Draw a section](#custom-sections) | `ring`, `boundary`, `line_to`, `arc_to`, `hole`, `regular_polygon`, `profile` |
| [Create a body](#extrusions-and-sweeps) | `line`, `arc`, `path`, `extrude`, `sweep` |
| [Define and group products](#parts-and-occurrences) | `part`, `assemble` |
| [Build a shell](#building-elements) | `level`, `rect`, `polygon`, `area`, `slab`, `wall`, `walls`, `floor`, `space`, `roof`, `flat_roof`, `gable_roof`, `clip_to` |
| [Add openings](#building-elements) | `opening`, `door`, `window`, `with`, `at`, `host` |
| [Planner harness](#first-milestone) | `windows`, `override`, `preview` |

## Design boundaries

This reference adopts the syntax decisions in the original design review with separate maps and lists, keyed levels, expression bounds, local blocks, short-circuit logic and named user parameters. It supersedes the draft examples wherever they differ. The [Zig language reference](https://ziglang.org/documentation/master/) informed the organization around examples, operator precedence, diagnostics, tests and a complete grammar. Pure bounded evaluation supplies the useful part of compile-time construction here. The language has no pointers, allocator API, arbitrary host execution, macros, implicit global model or general-purpose build scripts.

New AEC content should first use ordinary libraries. A new contour needs a profile, a new size needs data, a new fitting needs solids and placement, and a new exchange mapping needs an adapter contract. Add a primitive only when the underlying operation is missing. Future work includes typed catalog tables with revision migrations, ports and mating constraints, explicit cut features, multi-material part bodies, variable sections and curved host solvers. None is implicit in a catalog code.

[rhs]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcRectangleHollowProfileDef.htm
[chs]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcCircleHollowProfileDef.htm
[tee]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcTShapeProfileDef.htm
[voids]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcArbitraryProfileDefWithVoids.htm
[extrusion]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcExtrudedAreaSolid.htm
[sweep]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcFixedReferenceSweptAreaSolid.htm
[member]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcMemberTypeEnum.htm
[fastener]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcMechanicalFastener.htm
[roles]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcMechanicalFastenerTypeEnum.htm
[type]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcTypeProduct.htm
[typed]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcRelDefinesByType.htm
[mapped]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcMappedItem.htm
[material]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcRelAssociatesMaterial.htm
[position]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcParameterizedProfileDef.htm
[shape]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcShapeRepresentation.htm
[hardware]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcMechanicalFastenerType.htm
[contains]: https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcRelContainedInSpatialStructure.htm
