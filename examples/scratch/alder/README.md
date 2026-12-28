# Alder Lane, plot 1

Build the detached family house from the M01 `house` preset. The entry and its nine local libraries are editable text. No scratch folder, Python sample, existing IFC or network access is needed at build time.

From the repository root with the [native SDK and Zig](../../../README.md#native-zig-compiler), choose a fresh output directory.

~~~powershell
zig build
.\zig-out\bin\slopifc-authoring.exe check examples/scratch/alder/house.slopifc
.\zig-out\bin\slopifc-authoring.exe build examples/scratch/alder/house.slopifc --project "Alder Lane, plot 1" -o out/plot-1
~~~

The portable Windows distribution has a prebuilt executable in its bin directory. Use that path and skip the build of the compiler.

The native build writes IFC4, a resolved design and a manifest with product names, classes, GlobalIds and placement marks.

## Where to change the house

| Source | Responsibility |
|---|---|
| [house.slopifc](house.slopifc) | Assemble the two floor plans, envelope, rooms, fit-out and plot. |
| [materials](lib/materials.slopifc) | Define finishes, material properties and the layers of each wall, floor and roof. |
| [datums](lib/datums.slopifc) | Shared levels, setting-out axes, wall faces, garage dimensions, chimney and stairwell. Coordinates start at the southwest corner of the house. Positive X points right and positive Y points away from the street. |
| [ground](lib/ground.slopifc) and [upper](lib/upper.slopifc) | Partition centrelines, connections, window and door schedules. |
| [openings](lib/openings.slopifc) | Reusable constructors for window and door rows. |
| [envelope](lib/envelope.slopifc) | Gable, dormer, chimney, garage and straight flight. |
| [spaces](lib/spaces.slopifc) | Occupied room outlines, heating membership and garage floor offset. The kit computes the sloping loft volume. |
| [fitout](lib/fitout.slopifc) | Cabinet runs, dining set, living room, study, bedrooms, appliances and sanitary fittings. |
| [site](lib/site.slopifc) | Street, frontage, setback, depth, tree placements, coordinates and identity namespace. |

Start with one edit to `study = 3.1m` in the datums module. Set it to `3.3m` and build again into a new directory. The partition, three room boundaries, bookcase and utility cabinets move together. Changing `storey_height` moves the first floor and loft and recalculates stair rise. Changing `risers` alters the stairwell in the deck and the landing outline. A new build rereads all imports. Each shared file is evaluated once per build.

## How the modules fit

Each module imports only what it needs. A leading underscore makes a helper private. Imports are relative to the importing file and stay inside the entry directory. Keep shared datums independent of the files that use them. This example uses coordinates for layout. It does not add an IFC grid product to the original house.

```text
import "./datums.slopifc" as d
import "./openings.slopifc" as op

openings = {
  W01: op.light("front", :W18, 2.3m, 750mm),
  D01: op.entry("front", :front, d.x1 + 1.4m, :left)
}
```

Window centres and door centres are absolute X or Y coordinates along the corresponding axis, independent of wall direction. `W01` is the occurrence mark. `:W18` selects a 1.8 m three-light type. The other casements are `:W15`, `:W12`, `:WK`, `:W09`, `:W06`, `:WG` and `:WD`. Door types include `:internal`, `:front`, `:double`, `:patio`, `:fire` and `:garage`. Choose `:left` or `:right` handing for single swings. Reordering a schedule preserves its marked openings. Marks use W or D and a number from 01 through 999. The garage, dormer and hatch reserve D10, W13 and D16.

Partition rows give a key, display name, start and end. The two points are wall axes. A join pair connects a partition end to the named host. Rooms give the level, mark, name, outline, heated flag and floor offset. Supply an open list of plan vertices. The closing edge is implicit. Place furnishings by the midpoint of their back edge and a facing direction. The L-shaped worktop instead uses its northeast corner.

## Edit the materials

[house.slopifc](house.slopifc) imports the catalogue as `finishes` and passes `materials: finishes.palette` and `constructions: finishes.constructions` to `kit.detached`. The palette maps 34 roles to materials. Some roles only colour geometry. The model contains 30 IFC materials, 23 of which carry property sets.

Try changing the wool conductivity in [the catalogue](lib/materials.slopifc), then rebuild. The ground floor and exterior wall share the same wool. For a finish, edit `appearance(rgb(...))`. To add project data, append a stage such as `|> properties("AlderFinish", {SupplierCode: "BR01"})` to the brick definition. This extends the existing set. Repeating a property name is an error.

Wall layers run from outside to inside. Floor and roof layers run from bottom to top. Keep the total thickness for each role to match the solver's geometry.

| Total | Construction roles |
|---|---|
| 315 mm | `foundation`, `exterior`, `ground` |
| 250 mm | `first`, `loft`, `roof` |
| 215 mm | `garage_foundation`, `garage_wall` |
| 200 mm | `garage_roof` |
| 150 mm | `dormer`, `garage` |
| 120 mm | `dormer_roof` |
| 100 mm | `stud`, `cheek` |

These stacks describe IFC layers. The solver keeps each joined or clipped solid intact. The 200 mm garage roof previously shared the main roof's 250 mm stack. The catalogue assumes 150 mm of joists and 50 mm of slate for this example. Material values are illustrative. Editing them does not recalculate the sample U-values or fire ratings.

## What the kit supplies

`import "std:residential" as kit` opts into a bundled layout solver and IFC writer adapted from the M01 entity-building sample. The Zig compiler evaluates the modules and resolves the typed schedules directly into the native house design. The plan stores metres and degrees. The writer uses the slopifc native library and reopens the result to check identities. The compiler and writer run without Python.

The kit supplies default assemblies, component catalogues, mitres, roof clipping and openings, stair and rail details, rainwater bends, mapped solids, quantities, classifications and site construction. The roof has slate or clay tile and an optional dormer. Brick colours are red, buff or grey. The main roof pitch range is 30 to 50 degrees, subject to window clearance. The occupied storeys have equal heights of 2.6 to 3.2 m.

This version targets a single two-storey dwelling with an attached garage, chimney and straight stair. Rooms use explicit outlines and are not auto-detected. The checks cover schedule references, wall axes, opening extents, stairwell dimensions and basic limits. They do not establish freedom from clashes, regulatory compliance or suitability for construction. The mirrored preset and estate are outside this example.

The plot's `identity` preserves the original M01 IDs. Change it for an independent project. Changing only the display name preserves identity. If omitted, the street becomes the namespace. Remove or update the sample's optional geographic location for another site. Furniture and trees use explicit keys in maps of typed records. Preserve a key when moving or reordering an item. Renaming a key creates a new IFC identity. The local helpers build Placement, Opening, Tree, Room and Partition records from [std:schedules](../../../lib/std/schedules.slopifc). Rebuilds do not replay manual changes from a previously exported file.
