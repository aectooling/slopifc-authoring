# Your own .slopifc libraries

Keep a catalogue next to the project that uses it. Library files contain imports and bindings. An entry file ends with a model expression. An underscore prefix keeps a helper private. Project files are loaded on each compile. Only edits to the bundled standard modules require rebuilding the executable.

## A section from the project catalogue

[custom/sections.slopifc](custom/sections.slopifc) reuses a record declared by [std:profiles](../../lib/std/profiles.slopifc).

~~~slopifc
import "std:profiles" as steel

R90 = steel.RectTube(width: 90mm, height: 140mm, wall: 5mm)
post = (code, span) -> steel.mullion(code, R90, span, "Steel")
~~~

[custom/frame.slopifc](custom/frame.slopifc) computes three post positions. Changing the width in the catalogue keeps the gaps at 1.2 m.

~~~slopifc
import "./sections.slopifc" as local

clear = 1.2m
pitch = clear + local.R90.width
stations = {west: 0m, middle: pitch, east: 2 * pitch}
member = local.post("frame-post-3000", 3m)

assemble(stations |> map(x -> member |> place((x, 0m, 0m))))
~~~

The stock R80 is also a DSL value. The library calls the Zig geometry primitive `rhs` to construct the hollow section. [sections.slopifc](sections.slopifc) uses circular hollow sections and tees with a project-defined placement record. Adding a size or combining existing shapes is a library change. A new primitive or an unsupported IFC representation still needs compiler work.

## A studio with layered walls and floors

Open [the studio](envelope/building.slopifc) and [its local catalogue](envelope/catalog.slopifc). The catalogue imports [std:materials](../../lib/std/materials.slopifc). Change the insulation from 90 mm to 140 mm to make the wall 375 mm thick. The centreline stays fixed, so both faces move 25 mm. Each wall remains one product with four styled solids and one layer set usage. The two window openings and the door cut through the entire south wall.

~~~slopifc
import "std:materials" as stock

exterior = stock.insulated_wall("Studio exterior", 90mm)
deck = layers("Studio deck", [
  layer(stock.concrete, 180mm),
  layer(material("Oak", appearance: rgb(190, 143, 89)), 20mm)
])
~~~

In a section view the two floor solids meet at 20 mm below the finished level. On a steel post, follow the member type to its material. Inspect the standard physical properties and the project-defined `StudioFinish` set. Changing a colour affects the surface style. The mechanical values stay as declared. See [materials and layers](../../docs/language-reference.md#materials-and-layers) for units and assignment rules.

## A material shared by different types

[materials/catalog.slopifc](materials/catalog.slopifc) uses ordinary records. The numbers are illustrative examples for testing the exchange, not certified product data.

~~~slopifc
Material = record(
  name: :text, category: :text,
  density_kg_m3: :scalar, conductivity_w_mk: :scalar
)

steel = Material(
  name: "Demo steel", category: "Metal",
  density_kg_m3: 7850, conductivity_w_mk: 50
)
~~~

[materials/frame.slopifc](materials/frame.slopifc) imports the catalogue as `materials` and passes `materials.steel` directly to the member factory. Two types and three posts share one IfcMaterial. A fourth sample member uses a name alone. Compare their material associations and property sets in a viewer.

The native part exporter checks the four field names and their declared types. Name and category must be nonblank and both measurements must be positive and finite. A material name has one definition per assembly. The density and conductivity fields have fixed SI units. Fitting helpers use `material_name` to keep the same product codes for a text key and a structured definition with that name.

For a richer specification see [steel.slopifc](materials/steel.slopifc). It uses pipes to assign measurements and a finish in stages, extending one property set twice. [Alder Lane](../scratch/alder/lib/materials.slopifc) uses the same syntax for a whole house.

## Run these examples

In PowerShell at the repository root, use fresh output directories.

~~~powershell
$cli = ".\zig-out\bin\slopifc-authoring.exe"
& $cli build examples/components/custom/frame.slopifc -o out/custom
& $cli build examples/components/materials/frame.slopifc -o out/materials
& $cli build examples/components/envelope/building.slopifc --identity studio -o out/studio
& $cli build examples/components/casements.slopifc -o out/windows
& $cli build examples/components/fixings.slopifc -o out/joints
~~~

[casements.slopifc](casements.slopifc) adds a local window to the standard catalogue and schedules both types along a wall. [fixings.slopifc](fixings.slopifc) places two sets of bolt, washer and nut, yielding six individually countable fasteners. See the [API index](../../docs/api-reference.md) for the built-in functions, library declarations and stock rows.
