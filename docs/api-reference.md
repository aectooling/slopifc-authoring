# .slopifc API reference

Generated from the Zig catalog and bundled libraries. Edit their sources to update this reference.

A trailing `:` marks a named argument, `?` means optional and `...` allows more fields. Record fields show their type symbols. A pipeline supplies the first argument.

Import a module with `import "std:windows" as win`, then use its alias, for example `win.unit(win.W18, 900mm)`.

## Built-ins

- `if(condition, yes, no)` — Evaluate only the branch selected by a Boolean condition.
- `record(fields:...)` — Define a record type with named fields and type symbols.
- `count(scalar)` — Require a nonnegative whole number.
- `ceil_count(scalar)` — Round a nonnegative scalar up to a whole number.
- `floor_count(scalar)` — Round a nonnegative scalar down to a whole number.
- `round_to(value, step)` — Round to a positive step with matching units. Ties go to the even multiple.
- `sin(angle)` — Sine of an angle, exact at multiples of 90deg.
- `cos(angle)` — Cosine of an angle, exact at multiples of 90deg.
- `tan(angle)` — Tangent of an angle. Odd multiples of 90deg are undefined.
- `atan2(y, x)` — Angle from +X to (x, y). Use matching dimensions and at least one nonzero coordinate.
- `sqrt(scalar)` — Square root of a nonnegative scalar.
- `abs(value)` — Absolute value with the original units.
- `min(a, b)` — Smaller of two numbers with matching dimensions.
- `max(a, b)` — Larger of two numbers with matching dimensions.
- `mod(a, b)` — Nonnegative remainder with the original units. Use matching dimensions and a nonzero divisor.
- `text(value)` — Format an integer or a length in millimetres as text.
- `repeat(n, fn)` — Call a function for each index from zero to n minus one, keyed by its decimal text. Zero gives an empty map.
  - `n` — Nonnegative whole number of calls.
- `filter(collection, fn)` — Keep list items or map entries whose values satisfy the predicate, preserving order and keys.
- `runs(range, fn, every:?)` — Group consecutive integers satisfying a predicate into inclusive (first, last) pairs keyed by text(first).
  - `every` — Split before every multiple of this positive integer.
- `map(collection, fn)` — Transform each item of a list or each value of a map, preserving keys.
- `merge(a, b)` — Join two maps. Duplicate keys are errors.
- `lookup(map, key)` — Read a map by text key. A missing key is an error.
- `to_map(list)` — Build a map from a list of (text, value) pairs with unique keys.
- `assemble(members)` — Group a keyed map or named members. Empty groups vanish. The model must contain a product.
- `part(code?, kind:, role:?, material:?, body:)` — Make a typed product from one solid or a list. Equal bodies share a representation map.
- `aggregate(group, kind, role:?)` — Create one parent product for the group.
- `cut(component, holes)` — Cut keyed rings vertically through overlapping products.
- `place(component, where?, turn:?, on:?)` — Place at a point or frame, optionally on a level. Turn about +Z before translating.
- `move(body, dx, dy, dz?)` — Translate a plan, solid or component.
- `rect(width, depth)` — A footprint with fields x, y, width and depth.
- `walls(footprint, thickness, from:, to:, material:?)` — Make four counterclockwise joined walls around a rectangle.
  - `thickness` — Positive length or a layers(...) definition.
  - `material` — Assign a single material only when thickness is a length.
- `wall(start, end, thickness, from:, to:, material:?)` — Draw a wall centred on two points between levels or roofs. Layers run right to left.
  - `thickness` — Positive length or a layers(...) definition.
  - `material` — Assign a single material only when thickness is a length.
- `join(group)` — Join wall ends at corners and T junctions.
- `slab(plan, thickness, top:, material:?)` — Build a slab below the top level, with layers bottom to top.
- `space(plan, name, from:, to:)` — Bound a room by a plan and two levels or roofs.
- `host(wall, openings?, walls:...)` — Attach a map of openings to a wall, or supply schedules by wall key.
- `at(opening, station)` — Locate the opening centre along the wall from its start.
- `opening(width, height, sill:?, fill:?)` — Define an opening and an optional single product to fill it.
- `circle(diameter)` — Draw a circular section by diameter.
- `chs(diameter, wall:)` — Define a circular hollow section by diameter and wall thickness.
- `profile(outline, holes:?)` — Draw a section with a counterclockwise ring and optional ring or circle holes.
- `frame(origin, z:, x:)` — Project X perpendicular to Z to form a right-handed frame.
  - `z` — Direction as :x, :y, :z or a triple of scalars.
  - `x` — Direction as :x, :y, :z or a triple of scalars.
- `rectangle(width, depth)` — Draw a centred rectangular section.
- `ring(points)` — Close a simple counterclockwise polygon of 2D points.
- `line(start, end)` — Directed segment between two 3D points.
- `arc(start, through, end)` — Circular bend through three points in order.
- `polyline(points)` — Connect 3D points with straight segments and mitred corners.
- `sweep(section, path, x:?)` — Sweep along a path. Round sections need no X direction. Use the plane normal on an arc.
  - `x` — Direction as :x, :y, :z or a triple of scalars.
- `extrude(section, length)` — Extrude a section along positive Z.
- `panel(points, thickness, edges:?)` — Grow a flat face by its normal thickness, with :square or :plumb edges.
- `box(width, depth, height)` — Fill positive X, Y and Z from the origin.
- `grid(name, x, y, extension:?, elevation:?, frame:?)` — Name orthogonal axes with maps of lengths. Use axes.at(column, row, level) to locate a point.
- `to_survey(survey, point)` — Convert model XYZ to survey easting, northing and height.
- `to_model(survey, point)` — Convert surveyed easting, northing and height to local XYZ.
- `survey_map(anchor, easting, northing, elevation, grid_bearing:?, second:?, crs:?, vertical_datum:?, true_north:?, scale:?, checks:?, tolerance:?)` — Map a local anchor into survey metres. Specify grid_bearing clockwise from grid north to project +Y, or a second control mark.
- `control_mark(name, point, surveyed)` — Check a local XYZ against surveyed easting, northing and height.
- `project(model, grid:?, grids:?, levels:?, survey:?)` — Attach grids, named storeys and one optional survey mapping to a complete model.
- `level(name, elevation)` — Declare a named level at an elevation, or pass the elevation alone.
- `material(name, category:?, density:?, conductivity:?, specific_heat:?, young_modulus:?, poisson_ratio:?, yield_strength:?, appearance:?, properties:?, density_kg_m3:?, conductivity_w_mk:?, specific_heat_j_kgk:?, young_modulus_pa:?, yield_strength_pa:?)` — Define a named material. Physical properties use SI units. Use rgb(...) for appearance and a map of named maps for custom property sets.
  - `name` — Nonblank material name. Reuse the same definition within an assembly.
  - `category` — Nonblank text identifying the material category.
  - `density` — Positive mass density in kg/m³. Write 7850kg/m3 or 7.85g/cm3.
  - `conductivity` — Positive thermal conductivity in W/(m·K). Write 50W/mK.
  - `specific_heat` — Positive specific heat capacity in J/(kg·K). Write 470J/kgK or 0.47kJ/kgK.
  - `young_modulus` — Young's modulus in Pa, kPa, MPa or GPa. Write 210GPa.
  - `poisson_ratio` — Dimensionless Poisson ratio greater than 0 and less than 0.5.
  - `yield_strength` — Yield strength in Pa, kPa, MPa or GPa. Write 355MPa.
  - `appearance` — Surface colour and opacity from rgb(...).
  - `properties` — Named maps of text, Boolean or numeric properties with optional units. Avoid reserved Pset_ names.
  - `density_kg_m3` — Positive mass density in kg/m³.
  - `conductivity_w_mk` — Positive thermal conductivity in W/(m·K).
  - `specific_heat_j_kgk` — Positive specific heat capacity in J/(kg·K).
  - `young_modulus_pa` — Positive Young's modulus in pascals (Pa).
  - `yield_strength_pa` — Positive yield strength in pascals (Pa).
- `physical(material, density:?, density_kg_m3:?)` — Add mass density to a material. The input stays unchanged.
  - `material` — Input material, supplied automatically when piped.
  - `density` — Positive mass density in kg/m³. Write 7850kg/m3 or 7.85g/cm3.
  - `density_kg_m3` — Positive mass density in kg/m³.
- `thermal(material, conductivity:?, specific_heat:?, conductivity_w_mk:?, specific_heat_j_kgk:?)` — Add thermal conductivity, specific heat capacity or both. Supply at least one new field.
  - `material` — Input material, supplied automatically when piped.
  - `conductivity` — Positive thermal conductivity in W/(m·K). Write 50W/mK.
  - `specific_heat` — Positive specific heat capacity in J/(kg·K). Write 470J/kgK or 0.47kJ/kgK.
  - `conductivity_w_mk` — Positive thermal conductivity in W/(m·K).
  - `specific_heat_j_kgk` — Positive specific heat capacity in J/(kg·K).
- `mechanical(material, young_modulus:?, poisson_ratio:?, yield_strength:?, young_modulus_pa:?, yield_strength_pa:?)` — Add one or more mechanical properties to a material. Existing fields cannot be replaced.
  - `material` — Input material, supplied automatically when piped.
  - `young_modulus` — Young's modulus in Pa, kPa, MPa or GPa. Write 210GPa.
  - `poisson_ratio` — Dimensionless Poisson ratio greater than 0 and less than 0.5.
  - `yield_strength` — Yield strength in Pa, kPa, MPa or GPa. Write 355MPa.
  - `young_modulus_pa` — Positive Young's modulus in pascals (Pa).
  - `yield_strength_pa` — Positive yield strength in pascals (Pa).
- `appearance(material, colour)` — Set the surface colour and opacity with rgb(...). Physical properties stay unchanged.
  - `material` — Input material, supplied automatically when piped.
  - `colour` — Surface colour and optional opacity from rgb(...).
- `properties(material, name, fields)` — Add a named property set or extend it with new keys. Duplicate keys are errors.
  - `material` — Input material, supplied automatically when piped.
  - `name` — Property set name. Material sets reserve Pset_ names and Slopifc_Mechanical.
  - `fields` — Nonempty map of new text, Boolean or numeric properties with optional units.
- `material_name(material)` — Read the text name from a material reference or definition.
- `rgb(red, green, blue, opacity:?)` — Use integer red, green and blue channels from 0 to 255. Opacity runs from 0 (transparent) to 1 (opaque, the default).
  - `red` — Integer colour channel from 0 to 255.
  - `green` — Integer colour channel from 0 to 255.
  - `blue` — Integer colour channel from 0 to 255.
  - `opacity` — Opacity from 0 (transparent) to 1 (opaque).
- `layer(material, thickness)` — Pair a material with a positive layer thickness.
  - `thickness` — Positive length of the layer.
- `layers(name, items)` — Build a named stack of ordered layers. Read the total length with .thickness.
  - `items` — Nonempty ordered list of layer(...) values.

## std:residential

- `plot(street, frontage, depth, setback, trees, identity:?, location:?)` — Describe site dimensions, street, planting and optional project metadata.
- `storey_plan(level, partitions, joins, openings)` — Collect partitions, joins and openings at one level.
- `gable(pitch, tile, dormer, chimney)` — Specify a pitched roof with tile, dormer and chimney details.
- `garage(width, start, finish, floor, pitch)` — Describe the garage extents, floor and roof pitch.
- `straight_stair(risers, going, start, well)` — Specify risers, going, start position and stairwell.
- `detached(plot, name, size, hall, foundation, ground, first, loft, brick, roof, garage, stair, rooms, furniture, materials:?, constructions:?)` — Combine site, storeys, roof, rooms and fittings into a detached house.
  - `materials` — Map residential material roles to project material definitions.
  - `constructions` — Map wall, floor and roof roles to ordered layer sets. Keep each role's total thickness.

## std:schedules

- `Placement(storey: :level, kind: :symbol, position: :point2, facing: :symbol)` — Construct a Placement record using all named fields.
- `Tree(species: :symbol, position: :point2, scale: :scalar)` — Construct a Tree record using all named fields.
- `Room(storey: :level, number: :text, title: :text, outline: :points2, heated: :bool, base: :length)` — Construct a Room record using all named fields.
- `Opening(host: :text, kind: :symbol, centre: :length, sill: :length, hand: :symbol)` — Construct a Opening record using all named fields.
- `Partition(mark: :text, title: :text, start: :point2, finish: :point2)` — Construct a Partition record using all named fields.

## std:profiles

- `RectTube(width: :length, height: :length, wall: :length)` — Construct a RectTube record using all named fields.
- `RoundTube(diameter: :length, wall: :length)` — Construct a RoundTube record using all named fields.
- `Tee(width: :length, height: :length, web: :length, flange: :length)` — Construct a Tee record using all named fields.
- `R80` — Stock RectTube with width 80mm, height 120mm, wall 4mm.
- `R100` — Stock RectTube with width 100mm, height 150mm, wall 5mm.
- `C60` — Stock RoundTube with diameter 60mm, wall 3mm.
- `T100` — Stock Tee with width 100mm, height 80mm, web 8mm, flange 10mm.
- `rhs(width, height, wall)` — Public function from std:profiles.
- `tee(width, height, web, flange)` — Public function from std:profiles.
- `wide_flange(width, height, web, flange)` — Public function from std:profiles.
- `channel(width, height, web, flange)` — Public function from std:profiles.
- `angle(width, height, thickness)` — Public function from std:profiles.
- `zed(width, height, web, flange)` — Public function from std:profiles.
- `rectangular(spec)` — Build an RHS section from a RectTube specification.
- `circular(spec)` — Build a CHS section from a RoundTube specification.
- `flanged(spec)` — Build a T section from a Tee specification.
- `mullion(code, spec, span, material)` — Create an unplaced RHS mullion. Use one code per finished length.

## std:fittings

- `Bolt(code: :text, diameter: :length, length: :length, head_diameter: :length, head_height: :length)` — Construct a Bolt record using all named fields.
- `Washer(code: :text, bore: :length, outside: :length, thickness: :length)` — Construct a Washer record using all named fields.
- `Nut(code: :text, bore: :length, flats: :length, thickness: :length)` — Construct a Nut record using all named fields.
- `M12x40` — Stock Bolt with diameter 12mm, length 40mm, head_diameter 20mm, head_height 8mm.
- `W13` — Stock Washer with bore 13mm, outside 24mm, thickness 2mm.
- `N12` — Stock Nut with bore 12mm, flats 18mm, thickness 10mm.
- `bolt(spec, material)` — Make an unthreaded bolt with a head and a shank along local positive Z.
- `washer(spec, material)` — Make a circular washer from its bore, outside diameter and thickness.
- `nut(spec, material)` — Make a hexagonal nut with a circular bore.
- `pair(pin, ring_spec, material)` — Assemble a bolt and washer as separate countable occurrences.

## std:windows

- `Casement(width: :length, height: :length, panes: :integer, frame_width: :length, frame_depth: :length)` — Construct a Casement record using all named fields.
- `W18` — Casement, 1800mm × 1350mm, 3 panes.
- `W15` — Casement, 1500mm × 1200mm, 2 panes.
- `W12` — Casement, 1200mm × 1200mm, 2 panes.
- `WK` — Casement, 1200mm × 1050mm, 2 panes.
- `W09` — Casement, 900mm × 1200mm, 1 pane.
- `W06` — Casement, 600mm × 900mm, 1 pane.
- `WG` — Casement, 900mm × 900mm, 1 pane.
- `WD` — Casement, 1000mm × 1000mm, 2 panes.
- `catalog` — Stock casements keyed by window code.
- `window(width, height, sill: 900mm, panes: 1, bar: 50mm, depth: 70mm, material: _frame, glass: _glass)` — Public function from std:windows.
  - `sill` — Optional, pass by name. Default is 900mm.
  - `panes` — Optional, pass by name. Default is 1.
  - `bar` — Optional, pass by name. Default is 50mm.
  - `depth` — Optional, pass by name. Default is 70mm.
  - `material` — Optional, pass by name. Default is _frame.
  - `glass` — Optional, pass by name. Default is _glass.
- `door(width, height, bar: 50mm, depth: 80mm, material: _frame, role: :single_swing_left)` — Public function from std:windows.
  - `bar` — Optional, pass by name. Default is 50mm.
  - `depth` — Optional, pass by name. Default is 80mm.
  - `material` — Optional, pass by name. Default is _frame.
  - `role` — Optional, pass by name. Default is :single_swing_left.
- `unit(spec, sill)` — Build a casement window at a given sill elevation.
- `at_centre(spec, centre, sill)` — Place a casement by its centre station measured from the wall start.
- `Station(code: :text, centre: :length, sill: :length)` — Construct a Station record using all named fields.
- `schedule(rows, types)` — Resolve Station rows against a window type map, preserving occurrence marks.

## std:materials

- `brick` — Demo facing brick (illustrative values) with density 1800kg/m3, conductivity 0.75W/mK, specific_heat 840J/kgK.
- `wool` — Demo mineral wool (illustrative values) with density 45kg/m3, conductivity 0.037W/mK, specific_heat 840J/kgK.
- `concrete` — Demo concrete (illustrative values) with density 2400kg/m3, conductivity 1.8W/mK, specific_heat 900J/kgK.
- `board` — Demo plasterboard (illustrative values) with density 800kg/m3, conductivity 0.25W/mK, specific_heat 1090J/kgK.
- `insulated_wall(name, insulation)` — Build a demonstration wall with facing brick, mineral wool, concrete and plasterboard. Pass the insulation thickness as a length.

## std:roofs

- `flat(plan, from, overhang: 400mm, thickness: 180mm, material: "Zinc")` — Public function from std:roofs.
  - `overhang` — Optional, pass by name. Default is 400mm.
  - `thickness` — Optional, pass by name. Default is 180mm.
  - `material` — Optional, pass by name. Default is "Zinc".
- `shed(plan, from, pitch, overhang: 400mm, thickness: 180mm, material: "Zinc")` — Public function from std:roofs.
  - `overhang` — Optional, pass by name. Default is 400mm.
  - `thickness` — Optional, pass by name. Default is 180mm.
  - `material` — Optional, pass by name. Default is "Zinc".
- `gable(plan, from, pitch, overhang: 400mm, thickness: 180mm, material: "Slate")` — Specify a pitched roof with tile, dormer and chimney details.
  - `overhang` — Optional, pass by name. Default is 400mm.
  - `thickness` — Optional, pass by name. Default is 180mm.
  - `material` — Optional, pass by name. Default is "Slate".
- `butterfly(plan, from, pitch, overhang: 400mm, thickness: 180mm, material: "Zinc")` — Public function from std:roofs.
  - `overhang` — Optional, pass by name. Default is 400mm.
  - `thickness` — Optional, pass by name. Default is 180mm.
  - `material` — Optional, pass by name. Default is "Zinc".
- `hip(plan, from, pitch, overhang: 400mm, thickness: 180mm, material: "Slate")` — Public function from std:roofs.
  - `overhang` — Optional, pass by name. Default is 400mm.
  - `thickness` — Optional, pass by name. Default is 180mm.
  - `material` — Optional, pass by name. Default is "Slate".
- `sawtooth(plan, from, pitch, teeth: 3, overhang: 400mm, thickness: 180mm, material: "Zinc", light: _north_light)` — Public function from std:roofs.
  - `teeth` — Optional, pass by name. Default is 3.
  - `overhang` — Optional, pass by name. Default is 400mm.
  - `thickness` — Optional, pass by name. Default is 180mm.
  - `material` — Optional, pass by name. Default is "Zinc".
  - `light` — Optional, pass by name. Default is _north_light.
- `folded_plate(plan, from, pitch, folds: 4, overhang: 400mm, thickness: 180mm, material: "Zinc")` — Public function from std:roofs.
  - `folds` — Optional, pass by name. Default is 4.
  - `overhang` — Optional, pass by name. Default is 400mm.
  - `thickness` — Optional, pass by name. Default is 180mm.
  - `material` — Optional, pass by name. Default is "Zinc".

## std:stairs

- `flight(walk, risers, rise, width, going, tread: 45mm, material: _oak, role: :straight, segments: 1)` — Public function from std:stairs.
  - `tread` — Optional, pass by name. Default is 45mm.
  - `material` — Optional, pass by name. Default is _oak.
  - `role` — Optional, pass by name. Default is :straight.
  - `segments` — Optional, pass by name. Default is 1.
- `railing(feet, height: 900mm, material: _iron)` — Public function from std:stairs.
  - `height` — Optional, pass by name. Default is 900mm.
  - `material` — Optional, pass by name. Default is _iron.
- `straight(from, to, width: 1m, going: 280mm, max_riser: 180mm, tread: 45mm, material: _oak, rail: _iron, rail_height: 900mm)` — Public function from std:stairs.
  - `width` — Optional, pass by name. Default is 1m.
  - `going` — Optional, pass by name. Default is 280mm.
  - `max_riser` — Optional, pass by name. Default is 180mm.
  - `tread` — Optional, pass by name. Default is 45mm.
  - `material` — Optional, pass by name. Default is _oak.
  - `rail` — Optional, pass by name. Default is _iron.
  - `rail_height` — Optional, pass by name. Default is 900mm.
- `dogleg(from, to, width: 1m, going: 280mm, max_riser: 180mm, landing: width, well: 160mm, tread: 45mm, material: _oak, rail: _iron, rail_height: 900mm)` — Public function from std:stairs.
  - `width` — Optional, pass by name. Default is 1m.
  - `going` — Optional, pass by name. Default is 280mm.
  - `max_riser` — Optional, pass by name. Default is 180mm.
  - `landing` — Optional, pass by name. Default is width.
  - `well` — Optional, pass by name. Default is 160mm.
  - `tread` — Optional, pass by name. Default is 45mm.
  - `material` — Optional, pass by name. Default is _oak.
  - `rail` — Optional, pass by name. Default is _iron.
  - `rail_height` — Optional, pass by name. Default is 900mm.
- `spiral(from, to, width: 1m, step: 22.5deg, core: 90mm, max_riser: 180mm, tread: 45mm, material: _oak, rail: _iron, rail_height: 900mm)` — Public function from std:stairs.
  - `width` — Optional, pass by name. Default is 1m.
  - `step` — Optional, pass by name. Default is 22.5deg.
  - `core` — Optional, pass by name. Default is 90mm.
  - `max_riser` — Optional, pass by name. Default is 180mm.
  - `tread` — Optional, pass by name. Default is 45mm.
  - `material` — Optional, pass by name. Default is _oak.
  - `rail` — Optional, pass by name. Default is _iron.
  - `rail_height` — Optional, pass by name. Default is 900mm.
- `helix(from, to, width: 1m, step: 12deg, eye: 850mm, max_riser: 180mm, tread: 45mm, material: _oak, rail: _iron, rail_height: 900mm)` — Public function from std:stairs.
  - `width` — Optional, pass by name. Default is 1m.
  - `step` — Optional, pass by name. Default is 12deg.
  - `eye` — Optional, pass by name. Default is 850mm.
  - `max_riser` — Optional, pass by name. Default is 180mm.
  - `tread` — Optional, pass by name. Default is 45mm.
  - `material` — Optional, pass by name. Default is _oak.
  - `rail` — Optional, pass by name. Default is _iron.
  - `rail_height` — Optional, pass by name. Default is 900mm.
