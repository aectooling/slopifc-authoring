# .slopifc API reference

Generated from the Zig catalog and bundled libraries. Edit their sources to update this reference.

A trailing `:` marks a named argument, `?` means optional and `...` allows more fields. Record fields show their type symbols. A pipeline supplies the first argument.

Import a module with `import "std:windows" as win`, then use its alias, for example `win.unit(win.W18, 900mm)`.

## Built-ins

- `if(condition, yes, no)` — Evaluate only the branch selected by a Boolean condition.
- `record(fields:...)` — Define a record type with named fields and type symbols.
- `count(scalar)` — Require a nonnegative whole number, or return the size of a list.
- `ceil_count(scalar)` — Round a nonnegative scalar up to a whole number.
- `floor_count(scalar)` — Round a nonnegative scalar down to a whole number.
- `round_to(value, step)` — Round to a positive step with matching units. Ties go to the even multiple.
- `sin(angle)` — Sine of an angle, exact at multiples of 90deg.
- `cos(angle)` — Cosine of an angle, exact at multiples of 90deg.
- `tan(angle)` — Tangent of an angle. Odd multiples of 90deg are undefined.
- `atan2(y, x)` — Angle from +X to (x, y). Use matching dimensions and at least one nonzero coordinate.
- `sqrt(scalar)` — Square root of a nonnegative scalar or area. The square root of an area is a length.
- `abs(value)` — Absolute value or Euclidean vector length with the original units.
- `direction(value)` — Unit vector along a nonzero pair or triple, returned as scalars.
- `lerp(a, b, t)` — Interpolate matching numbers or points at scalar fraction t. Use 0.5 for the midpoint.
- `scan(list, initial, fn)` — Return the initial value followed by each running result of fn(previous, item).
- `min(a, b)` — Smaller of two numbers with matching dimensions.
- `max(a, b)` — Larger of two numbers with matching dimensions.
- `mod(a, b)` — Nonnegative remainder with the original units. Use matching dimensions and a nonzero divisor.
- `text(value)` — Format an integer, a length in mm, an area in m2 or a volume in m3 as text.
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
- `part(code?, kind:, role:?, material:?, body:, nominal_diameter:?, nominal_length:?)` — Make a typed product from one solid or a list. Fasteners and reinforcing bars can declare their nominal diameter and length.
- `aggregate(group, kind, role:?, code:?)` — Create one parent product for the group. For doors and windows, code: names a shared catalogue type.
- `cut(component, holes)` — Cut keyed rings vertically through overlapping products.
- `place(component, where?, from:?, turn:?, about:?, on:?)` — Place a component, solid or frame at a point or frame, optionally on a level. With from:, that point or plane of it lands there. Turn about a direction (default +Z) before translating.
  - `from` — Point or frame in the object's own axes that lands on where.
  - `about` — Right-hand axis for turn: as :x, :y, :z (default) or a nonzero triple of scalars.
- `move(body, dx, dy?, dz?)` — Translate a plan, section, solid, component or frame by dx, dy and dz, or by one pair or triple of lengths.
  - `dx` — Length along X, or the whole shift as a pair or triple of lengths.
- `rect(width, depth)` — A footprint with fields x, y, width and depth.
- `walls(footprint, thickness, from:, to:, material:?, line:?)` — Make one joined wall for each edge of a rect or ring, counterclockwise. line: is the part of the wall on the outline: :outside, :middle (default), :inside or a distance from the outside.
  - `thickness` — Positive length or a layers(...) definition.
  - `material` — Assign a single material only when thickness is a length.
- `wall(start, end, thickness, from:, to:, material:?, line:?)` — Draw a wall through two points between levels or roofs. Layers run right to left and the right side is the outside. line: is the part of the wall on the points: :outside, :middle (default), :inside or a distance from the outside.
  - `thickness` — Positive length or a layers(...) definition.
  - `material` — Assign a single material only when thickness is a length.
- `join(group)` — Join wall ends at corners and T junctions.
- `ref(path)` — Name a product or opening relative to the group. Select a feature as in ref("front/door").right_jamb.
  - `path` — A nonempty path such as "front/door" relative to the group receiving the rule.
- `constrain(group, first, second, distance:?)` — Keep the second reference a signed distance from the first. The default distance is zero. Use fix to hold either element in place.
  - `distance` — Signed length from the first feature to the second, for example 300mm.
- `align(group, first, second, offset:?)` — Align two references, optionally moving the second relative to the first by a signed offset.
  - `offset` — Signed length between references. The default is zero.
- `coincident(group, first, second)` — Bring two reference points together.
- `equal(group, first, second)` — Keep two supported dimensions equal, for example two widths.
- `parallel(group, first, second)` — Keep two axes parallel in plan.
- `perpendicular(group, first, second)` — Keep two axes at right angles in plan.
- `fix(group, element)` — Hold an element or a selected feature at its authored value while solving constraints.
  - `element` — An entire reference or a feature on it.
- `lock(group, follower, face, reference, target, offset:?)` — Keep one element aligned to another. Use :min_x, :centre_x or :max_x (also y and z). A signed offset shifts the follower along that model axis.
- `clearance(group, first, second, axis:, min:)` — Require a minimum gap from the high side of the first element to the low side of the second along :x, :y or :z. Neither element moves.
- `slab(plan, thickness, top:, material:?)` — Build a slab below the top level, with layers bottom to top.
- `space(plan, name, from:, to:, allow_overlap:?)` — Bound a room by a plan and two levels or roofs. Set allow_overlap: true to omit this space from room overlap warnings.
- `host(wall, openings?, walls:...)` — Attach a map of openings to a wall, a list of maps to a group in the order of its walls, or maps by wall key.
- `at(opening, station)` — Locate the opening centre along the wall from its start.
- `opening(width, height?, sill:?, fill:?)` — Define an opening by width and height, or by one section drawn with X along the wall and Y up, and an optional single product to fill it.
- `circle(diameter)` — Draw a circular section by diameter.
- `chs(diameter, wall:)` — Define a circular hollow section by diameter and wall thickness.
- `profile(outline, holes:?)` — Draw a section with a ring and optional ring or circle holes, each moved to its place.
- `named_profile(section, name)` — Name a stock section shared by extrusions and straight sweeps of different lengths. Each name identifies one section.
- `frame(origin, z:, x:)` — Project X perpendicular to Z to form a right-handed frame. Read its origin and its unit directions x, y and z.
  - `z` — Direction as :x, :y, :z or a triple of scalars.
  - `x` — Direction as :x, :y, :z or a triple of scalars.
- `rectangle(width, depth)` — Draw a centred rectangular section.
- `ring(points)` — Close a simple polygon of 2D points.
- `offset(outline, by)` — Move every edge of a rect or ring out by a distance, or in by a negative one. A rect stays a rect.
- `clip(piece, outline, holes:?)` — Keep what lies inside an outline and outside its holes. A rect or ring gives a list of sections, a pair of points a list of pairs.
- `slopes(outline, pitch, overhang:?)` — Raise a plane from every edge of a rect or ring and cut each where it meets the others. Give one pitch or a list with one for each edge, 90deg for a gable. Returns a key, the pitch and the 3D points of each face.
- `line(start, end)` — Directed segment between two 3D points.
- `arc(start, through, end)` — Circular bend through three points in order.
- `polyline(points)` — Connect 3D points with straight segments and mitred corners. Repeat the first point to close the loop.
- `curve(points)` — Pass smoothly through 3D points. Repeat the first point to close the loop.
- `sweep(section, path, x:?)` — Sweep any section along a line, arc, polyline or curve. Round sections need no X direction. Use the plane normal on an arc.
  - `x` — Direction as :x, :y, :z or a triple of scalars.
- `revolve(section, angle:?)` — Turn a section about its own Y axis, which becomes the solid's Z. A full turn unless an angle is given.
- `loft(sections)` — Join rings of 3D points with equal counts, point to point. The first and last are flat ends, or one point.
- `surface(rows, thickness)` — Grow a grid of 3D points into a skin. Rows from south to north, each from west to east, grow upward.
- `subtract(solid, cuts)` — Take one solid or a list of solids out of a solid.
- `extrude(section, length)` — Extrude a section along positive Z.
- `panel(points, thickness, edges:?)` — Grow a flat face by its normal thickness, with :square or :plumb edges.
- `box(width, depth, height, centred:?)` — Fill positive X, Y and Z. Use centred: true to centre the base on the origin.
  - `centred` — True centres the base in XY and keeps its bottom at Z = 0.
- `building(component, name)` — Make the component a building on the site, with a storey for each level used in it. Its levels count from where it stands.
- `feed(group, from, to..., back:?)` — Connect products by their paths in the group, in the direction of flow. One side of each step is one product. `*` stands for any key. With back: true the flow runs from the last to the first.
- `system(component, name, role:?)` — Put every duct, pipe, cable, fitting, terminal and piece of equipment of the component in a named system.
- `stage(name, built:?, removed:?, days:?, start:?, finish:?)` — One step of the works: the paths it builds and removes, its working days and its dates as text such as "2027-03-01".
- `stages(model, steps)` — State the works as a list of stages in order. Paths are read from the model.
- `revision(model, label, reason:?, date:?)` — Name the issue this file is, with the reason and the date as text such as "2027-03-01".
- `fail(message)` — Stop evaluation with a nonempty text message. Use in an if branch to explain an invalid combination of parameters.
- `grid(name, x, y, extension:?, elevation:?, frame:?)` — Name orthogonal axes with maps of lengths. Use axes.at(column, row, level) to locate a point.
- `to_survey(survey, point)` — Convert model XYZ to survey easting, northing and height.
- `to_model(survey, point)` — Convert surveyed easting, northing and height to local XYZ.
- `survey_map(anchor, easting, northing, elevation, grid_bearing:?, second:?, crs:?, vertical_datum:?, true_north:?, scale:?, checks:?, tolerance:?)` — Map a local anchor into survey metres. Specify grid_bearing clockwise from grid north to project +Y, or a second control mark.
- `control_mark(name, point, surveyed)` — Check a local XYZ against surveyed easting, northing and height.
- `project(model, grid:?, grids:?, levels:?, survey:?, identity:?)` — Attach grids, storeys and a survey mapping. Set identity to a stable model key to preserve IFC IDs across file renames.
  - `identity` — Stable text key for this model. Reuse the last export's manifest identity to keep existing IDs.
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
- `quantities(component, name, fields)` — Declare an IFC quantity set. Use lengths, areas, volumes or whole counts.
  - `component` — One product, aggregate or building. Apply per-item amounts to each member individually.
  - `name` — Quantity set name such as Qto_ColumnBaseQuantities.
  - `fields` — Map of lengths, areas, volumes or whole counts. Declared values take precedence over measured values.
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
- `window(width, height, sill: 900mm, panes: 1, bar: 50mm, depth: 70mm, material: _frame, glass: _glass, code: "")` — Public function from std:windows.
  - `sill` — Optional, pass by name. Default is 900mm.
  - `panes` — Optional, pass by name. Default is 1.
  - `bar` — Optional, pass by name. Default is 50mm.
  - `depth` — Optional, pass by name. Default is 70mm.
  - `material` — Optional, pass by name. Default is _frame.
  - `glass` — Optional, pass by name. Default is _glass.
  - `code` — Optional, pass by name. Default is "".
- `door(width, height, bar: 50mm, depth: 80mm, material: _frame, role: :single_swing_left, code: "")` — Public function from std:windows.
  - `bar` — Optional, pass by name. Default is 50mm.
  - `depth` — Optional, pass by name. Default is 80mm.
  - `material` — Optional, pass by name. Default is _frame.
  - `role` — Optional, pass by name. Default is :single_swing_left.
  - `code` — Optional, pass by name. Default is "".
- `unit(spec, sill, code: "")` — Build a casement window at a given sill elevation.
  - `code` — Optional, pass by name. Default is "".
- `at_centre(spec, centre, sill, code: "")` — Place a casement by its centre station measured from the wall start.
  - `code` — Optional, pass by name. Default is "".
- `Station(code: :text, centre: :length, sill: :length)` — Construct a Station record using all named fields.
- `schedule(rows, types)` — Resolve Station rows against a window type map, preserving occurrence marks.
- `screen(width, height, columns: 1, rows: 1, bar: 40mm, depth: bar, material: _frame, glass: _glass, pane: depth / 4, pane_y: 0m, rail: bar)` — Framed grid in XZ with equal clear openings. Set pane: 0mm for bars alone.
  - `columns` — Optional, pass by name. Default is 1.
  - `rows` — Optional, pass by name. Default is 1.
  - `bar` — Optional, pass by name. Default is 40mm.
  - `depth` — Optional, pass by name. Default is bar.
  - `material` — Optional, pass by name. Default is _frame.
  - `glass` — Optional, pass by name. Default is _glass.
  - `pane` — Optional, pass by name. Default is depth / 4.
  - `pane_y` — Optional, pass by name. Default is 0m.
  - `rail` — Optional, pass by name. Default is bar.
- `curtain(points, height, spacing: 1.5m, transoms: [], closed: false, bar: 50mm, depth: 120mm, rail: bar, material: _frame, glass: _glass, pane: (w, h, side, bay, row) -> part(kind: :plate, role: :curtain_panel, material: glass, body: box(w, 28mm, h) |> move(0m, -14mm)))` — Glazed wall along a line of plan points, with one mitred mullion at each corner. pane(width, height, side, bay, row) fills a cell.
  - `spacing` — Optional, pass by name. Default is 1.5m.
  - `transoms` — Optional, pass by name. Default is [].
  - `closed` — Optional, pass by name. Default is false.
  - `bar` — Optional, pass by name. Default is 50mm.
  - `depth` — Optional, pass by name. Default is 120mm.
  - `rail` — Optional, pass by name. Default is bar.
  - `material` — Optional, pass by name. Default is _frame.
  - `glass` — Optional, pass by name. Default is _glass.
  - `pane` — Optional, pass by name. Default is (w, h, side, bay, row) -> part(kind: :plate, role: :curtain_panel, material: glass, body: box(w, 28mm, h) |> move(0m, -14mm)).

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
- `gable(plan, from, pitch, overhang: 400mm, thickness: 180mm, material: "Slate")` — Build a gable roof with a ridge along X and plumb panel edges.
  - `overhang` — Optional, pass by name. Default is 400mm.
  - `thickness` — Optional, pass by name. Default is 180mm.
  - `material` — Optional, pass by name. Default is "Slate".
- `butterfly(plan, from, pitch, overhang: 400mm, thickness: 180mm, material: "Zinc")` — Public function from std:roofs.
  - `overhang` — Optional, pass by name. Default is 400mm.
  - `thickness` — Optional, pass by name. Default is 180mm.
  - `material` — Optional, pass by name. Default is "Zinc".
- `over(outline, from, pitch, overhang: 400mm, thickness: 180mm, material: "Slate")` — Roof any rect or ring. Give one pitch or a list with one for each edge, 90deg for a gable, and the same for the overhang.
  - `overhang` — Optional, pass by name. Default is 400mm.
  - `thickness` — Optional, pass by name. Default is 180mm.
  - `material` — Optional, pass by name. Default is "Slate".
- `hip(plan, from, pitch, overhang: 400mm, thickness: 180mm, material: "Slate")` — Build a roof with a slope from every side.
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

## std:layout

- `row(piece, a, b, spacing: 1m, n: ceil_count(abs(b - a) / spacing) + 1)` — Include both endpoints by maximum spacing, or set n for an exact count. One piece goes at the first point.
  - `spacing` — Optional, pass by name. Default is 1m.
  - `n` — Optional, pass by name. Default is ceil_count(abs(b - a) / spacing) + 1.
- `grid(columns, rows, dx, dy, piece)` — Place a rectangular array from the origin with column and row steps dx and dy.
- `polar(radius, angle, z)` — XYZ point at radius and angle from +X, with height z.
- `around(piece, n, radius: 0m, start: 0deg)` — Turn copies about +Z, with local +X pointing out from the circle.
  - `radius` — Optional, pass by name. Default is 0m.
  - `start` — Optional, pass by name. Default is 0deg.
- `along(points, spacing, fn)` — Call fn(point, direction) at exact spacing along a list of points. Use the outgoing tangent at bends.
- `posts(piece, width, depth, spacing: 2m)` — Place posts around a rectangle from the origin at most spacing apart, sharing corners.
  - `spacing` — Optional, pass by name. Default is 2m.
- `catalogue(samples, base, dx: 3m, dy: 9m, columns: 3)` — Display a list of (text key, sample) pairs on copies of a plinth in row order.
  - `dx` — Optional, pass by name. Default is 3m.
  - `dy` — Optional, pass by name. Default is 9m.
  - `columns` — Optional, pass by name. Default is 3.
- `member(a, b, section, material, role: :notdefined, kind: :member, x: if(abs(direction(b - a).x) < 0.9, :x, :y))` — Sweep a section between two XYZ points. For non-round sections, set x: or use upright to avoid changes in roll.
  - `role` — Optional, pass by name. Default is :notdefined.
  - `kind` — Optional, pass by name. Default is :member.
  - `x` — Optional, pass by name. Default is if(abs(direction(b - a).x) < 0.9, :x, :y).
- `upright(a, b, section, material, role: :notdefined, kind: :member, x: _across(b - a))` — Keep section X level and section Y facing upward along a span. Give x: for a vertical member or a custom orientation.
  - `role` — Optional, pass by name. Default is :notdefined.
  - `kind` — Optional, pass by name. Default is :member.
  - `x` — Optional, pass by name. Default is _across(b - a).
- `bow(a, b, c, spacing: 1m)` — Points on the arc through three plan points, at most spacing apart.
  - `spacing` — Optional, pass by name. Default is 1m.

## std:solids

- `rectangle_at(w, d, z)` — Four XYZ points of a rectangle around the Z axis at height z, for loft.
- `circle_at(d, z, sides: _sides(d))` — XYZ points of a circle around the Z axis at height z, for loft.
  - `sides` — Optional, pass by name. Default is _sides(d).
- `taper(w, d, top_w, top_d, h)` — Loft from one rectangle on the ground to another at height h.
- `cone(d, top_d, h, sides: _sides(d))` — Loft from one circle on the ground to another at height h. A top of 0m ends in a tip.
  - `sides` — Optional, pass by name. Default is _sides(d).
- `arch(width, height, rise: width / 2, sides: 16)` — Outline of an opening with a round or flattened head, standing on Y = 0 from X = 0 to width.
  - `rise` — Optional, pass by name. Default is width / 2.
  - `sides` — Optional, pass by name. Default is 16.
- `band(points, thickness)` — Outline of a line of XY points made thick toward its left, for profile and revolve.
- `dome(d, thickness, sides: ceil_count(_sides(d) / 4))` — Hemispherical shell on Z = 0 with outside diameter d.
  - `sides` — Optional, pass by name. Default is ceil_count(_sides(d) / 4).
- `sphere(d, sides: ceil_count(_sides(d) / 2))` — Ball around the origin.
  - `sides` — Optional, pass by name. Default is ceil_count(_sides(d) / 2).
- `mirror(points)` — Mirror XYZ points in the YZ plane.

## std:runs

- `falling(points, fall)` — The points of a line lowered by fall for every metre of plan before them.
- `point(points, at)` — The 3D point at a distance along a line of 3D points.
- `Tee(name: :text, at: :length, d: :length, aim: :point3, reach: :length)` — Construct a Tee record using all named fields.
- `tee(name, at, d: 0m, toward: (0, 0, 1), reach: 0m)` — Branch for tees: at a distance along the line. It leaves toward a direction and ends reach from the centre of the run.
  - `d` — Optional, pass by name. Default is 0m.
  - `toward` — Optional, pass by name. Default is (0, 0, 1).
  - `reach` — Optional, pass by name. Default is 0m.
- `connect(group, pairs, back: false)` — Feed the first path of each (from, to) pair into the second.
  - `back` — Optional, pass by name. Default is false.
- `pipe(points, d, bend: 1.5 * d, fall: 0, tees: [], material: "Steel", fittings: material, back: false)` — Round pipe along a line of plan or 3D points: legs, bends and tees as separate products, joined in the direction of flow.
  - `bend` — Optional, pass by name. Default is 1.5 * d.
  - `fall` — Optional, pass by name. Default is 0.
  - `tees` — Optional, pass by name. Default is [].
  - `material` — Optional, pass by name. Default is "Steel".
  - `fittings` — Optional, pass by name. Default is material.
  - `back` — Optional, pass by name. Default is false.
- `round_duct(points, d, bend: d, fall: 0, tees: [], material: "Steel", fittings: material, back: false)` — Round duct along a line of plan or 3D points, with legs, bends and tees like pipe.
  - `bend` — Optional, pass by name. Default is d.
  - `fall` — Optional, pass by name. Default is 0.
  - `tees` — Optional, pass by name. Default is [].
  - `material` — Optional, pass by name. Default is "Steel".
  - `fittings` — Optional, pass by name. Default is material.
  - `back` — Optional, pass by name. Default is false.
- `duct(points, width, height, bend: max(width, height), fall: 0, across: _level(points), tees: [], material: "Steel", fittings: material, back: false)` — Rectangular duct along a line of plan or 3D points. The width lies level, or along across: when it starts with a riser.
  - `bend` — Optional, pass by name. Default is max(width, height).
  - `fall` — Optional, pass by name. Default is 0.
  - `across` — Optional, pass by name. Default is _level(points).
  - `tees` — Optional, pass by name. Default is [].
  - `material` — Optional, pass by name. Default is "Steel".
  - `fittings` — Optional, pass by name. Default is material.
  - `back` — Optional, pass by name. Default is false.

## std:fill

- `tiles(outline, width, depth, piece, joint: 0mm, holes: [], turn: 0deg, shift: 0, from: _corner(outline, width, depth, joint, turn))` — Cover an outline with cells and cut them at its edges and holes. piece(section, column, row) makes each one.
  - `joint` — Optional, pass by name. Default is 0mm.
  - `holes` — Optional, pass by name. Default is [].
  - `turn` — Optional, pass by name. Default is 0deg.
  - `shift` — Optional, pass by name. Default is 0.
  - `from` — Optional, pass by name. Default is _corner(outline, width, depth, joint, turn).
- `lines(outline, every, piece, holes: [], turn: 0deg, first: _first(outline, every, turn))` — Parallel lines inside an outline, every apart. piece(a, b) makes each stretch between two XYZ points.
  - `holes` — Optional, pass by name. Default is [].
  - `turn` — Optional, pass by name. Default is 0deg.
  - `first` — Optional, pass by name. Default is _first(outline, every, turn).
- `joists(outline, every, width, piece, holes: [], clear: 0mm, turn: 0deg, first: _first(outline, every, turn))` — Parallel lines with a frame around each hole: a full joist on both sides and a trimmer at both ends.
  - `holes` — Optional, pass by name. Default is [].
  - `clear` — Optional, pass by name. Default is 0mm.
  - `turn` — Optional, pass by name. Default is 0deg.
  - `first` — Optional, pass by name. Default is _first(outline, every, turn).

## IFC4 product classes

Use the symbols in the first column for `kind`. Roles ignore case and underscores. Door and window roles describe operation and partitioning. Civil elements store the role as ObjectType.

| Kind | Class | Use | Roles |
|---|---|---|---|
| `:actuator` | IfcActuator | both | ELECTRICACTUATOR HANDOPERATEDACTUATOR HYDRAULICACTUATOR PNEUMATICACTUATOR THERMOSTATICACTUATOR |
| `:air_terminal` | IfcAirTerminal | both | DIFFUSER GRILLE LOUVRE REGISTER |
| `:air_terminal_box` | IfcAirTerminalBox | both | CONSTANTFLOW VARIABLEFLOWPRESSUREDEPENDANT VARIABLEFLOWPRESSUREINDEPENDANT |
| `:air_to_air_heat_recovery` | IfcAirToAirHeatRecovery | both | FIXEDPLATECOUNTERFLOWEXCHANGER FIXEDPLATECROSSFLOWEXCHANGER FIXEDPLATEPARALLELFLOWEXCHANGER ROTARYWHEEL RUNAROUNDCOILLOOP HEATPIPE TWINTOWERENTHALPYRECOVERYLOOPS THERMOSIPHONSEALEDTUBEHEATEXCHANGERS THERMOSIPHONCOILTYPEHEATEXCHANGERS |
| `:alarm` | IfcAlarm | both | BELL BREAKGLASSBUTTON LIGHT MANUALPULLBOX SIREN WHISTLE |
| `:assembly` | IfcElementAssembly | aggregate | ACCESSORY_ASSEMBLY ARCH BEAM_GRID BRACED_FRAME GIRDER REINFORCEMENT_UNIT RIGID_FRAME SLAB_FIELD TRUSS |
| `:audio_visual_appliance` | IfcAudioVisualAppliance | both | AMPLIFIER CAMERA DISPLAY MICROPHONE PLAYER PROJECTOR RECEIVER SPEAKER SWITCHER TELEPHONE TUNER |
| `:beam` | IfcBeam | part | BEAM JOIST HOLLOWCORE LINTEL SPANDREL T_BEAM |
| `:boiler` | IfcBoiler | both | WATER STEAM |
| `:building_element_part` | IfcBuildingElementPart | part | INSULATION PRECASTPANEL |
| `:building_element_proxy` | IfcBuildingElementProxy | both | COMPLEX ELEMENT PARTIAL PROVISIONFORVOID PROVISIONFORSPACE |
| `:burner` | IfcBurner | both |  |
| `:cable_carrier_fitting` | IfcCableCarrierFitting | both | BEND CROSS REDUCER TEE |
| `:cable_carrier_segment` | IfcCableCarrierSegment | both | CABLELADDERSEGMENT CABLETRAYSEGMENT CABLETRUNKINGSEGMENT CONDUITSEGMENT |
| `:cable_fitting` | IfcCableFitting | both | CONNECTOR ENTRY EXIT JUNCTION TRANSITION |
| `:cable_segment` | IfcCableSegment | both | BUSBARSEGMENT CABLESEGMENT CONDUCTORSEGMENT CORESEGMENT |
| `:chiller` | IfcChiller | both | AIRCOOLED WATERCOOLED HEATRECOVERY |
| `:chimney` | IfcChimney | part |  |
| `:civil_element` | IfcCivilElement | part |  |
| `:coil` | IfcCoil | both | DXCOOLINGCOIL ELECTRICHEATINGCOIL GASHEATINGCOIL HYDRONICCOIL STEAMHEATINGCOIL WATERCOOLINGCOIL WATERHEATINGCOIL |
| `:column` | IfcColumn | part | COLUMN PILASTER |
| `:communications_appliance` | IfcCommunicationsAppliance | both | ANTENNA COMPUTER FAX GATEWAY MODEM NETWORKAPPLIANCE NETWORKBRIDGE NETWORKHUB PRINTER REPEATER ROUTER SCANNER |
| `:compressor` | IfcCompressor | both | DYNAMIC RECIPROCATING ROTARY SCROLL TROCHOIDAL SINGLESTAGE BOOSTER OPENTYPE HERMETIC SEMIHERMETIC WELDEDSHELLHERMETIC ROLLINGPISTON ROTARYVANE SINGLESCREW TWINSCREW |
| `:condenser` | IfcCondenser | both | AIRCOOLED EVAPORATIVECOOLED WATERCOOLED WATERCOOLEDBRAZEDPLATE WATERCOOLEDSHELLCOIL WATERCOOLEDSHELLTUBE WATERCOOLEDTUBEINTUBE |
| `:controller` | IfcController | both | FLOATING PROGRAMMABLE PROPORTIONAL MULTIPOSITION TWOPOSITION |
| `:cooled_beam` | IfcCooledBeam | both | ACTIVE PASSIVE |
| `:cooling_tower` | IfcCoolingTower | both | NATURALDRAFT MECHANICALINDUCEDDRAFT MECHANICALFORCEDDRAFT |
| `:covering` | IfcCovering | part | CEILING FLOORING CLADDING ROOFING MOLDING SKIRTINGBOARD INSULATION MEMBRANE SLEEVING WRAPPING |
| `:curtain_wall` | IfcCurtainWall | aggregate |  |
| `:damper` | IfcDamper | both | BACKDRAFTDAMPER BALANCINGDAMPER BLASTDAMPER CONTROLDAMPER FIREDAMPER FIRESMOKEDAMPER FUMEHOODEXHAUST GRAVITYDAMPER GRAVITYRELIEFDAMPER RELIEFDAMPER SMOKEDAMPER |
| `:discrete_accessory` | IfcDiscreteAccessory | part | ANCHORPLATE BRACKET SHOE |
| `:distribution_chamber_element` | IfcDistributionChamberElement | both | FORMEDDUCT INSPECTIONCHAMBER INSPECTIONPIT MANHOLE METERCHAMBER SUMP TRENCH VALVECHAMBER |
| `:door` | IfcDoor | aggregate | SINGLE_SWING_LEFT SINGLE_SWING_RIGHT DOUBLE_DOOR_SINGLE_SWING DOUBLE_DOOR_SINGLE_SWING_OPPOSITE_LEFT DOUBLE_DOOR_SINGLE_SWING_OPPOSITE_RIGHT DOUBLE_SWING_LEFT DOUBLE_SWING_RIGHT DOUBLE_DOOR_DOUBLE_SWING SLIDING_TO_LEFT SLIDING_TO_RIGHT DOUBLE_DOOR_SLIDING FOLDING_TO_LEFT FOLDING_TO_RIGHT DOUBLE_DOOR_FOLDING REVOLVING ROLLINGUP SWING_FIXED_LEFT SWING_FIXED_RIGHT |
| `:duct_fitting` | IfcDuctFitting | both | BEND CONNECTOR ENTRY EXIT JUNCTION OBSTRUCTION TRANSITION |
| `:duct_segment` | IfcDuctSegment | both | RIGIDSEGMENT FLEXIBLESEGMENT |
| `:duct_silencer` | IfcDuctSilencer | both | FLATOVAL RECTANGULAR ROUND |
| `:electric_appliance` | IfcElectricAppliance | both | DISHWASHER ELECTRICCOOKER FREESTANDINGELECTRICHEATER FREESTANDINGFAN FREESTANDINGWATERHEATER FREESTANDINGWATERCOOLER FREEZER FRIDGE_FREEZER HANDDRYER KITCHENMACHINE MICROWAVE PHOTOCOPIER REFRIGERATOR TUMBLEDRYER VENDINGMACHINE WASHINGMACHINE |
| `:electric_distribution_board` | IfcElectricDistributionBoard | both | CONSUMERUNIT DISTRIBUTIONBOARD MOTORCONTROLCENTRE SWITCHBOARD |
| `:electric_flow_storage_device` | IfcElectricFlowStorageDevice | both | BATTERY CAPACITORBANK HARMONICFILTER INDUCTORBANK UPS |
| `:electric_generator` | IfcElectricGenerator | both | CHP ENGINEGENERATOR STANDALONE |
| `:electric_motor` | IfcElectricMotor | both | DC INDUCTION POLYPHASE RELUCTANCESYNCHRONOUS SYNCHRONOUS |
| `:electric_time_control` | IfcElectricTimeControl | both | TIMECLOCK TIMEDELAY RELAY |
| `:engine` | IfcEngine | both | EXTERNALCOMBUSTION INTERNALCOMBUSTION |
| `:evaporative_cooler` | IfcEvaporativeCooler | both | DIRECTEVAPORATIVERANDOMMEDIAAIRCOOLER DIRECTEVAPORATIVERIGIDMEDIAAIRCOOLER DIRECTEVAPORATIVESLINGERSPACKAGEDAIRCOOLER DIRECTEVAPORATIVEPACKAGEDROTARYAIRCOOLER DIRECTEVAPORATIVEAIRWASHER INDIRECTEVAPORATIVEPACKAGEAIRCOOLER INDIRECTEVAPORATIVEWETCOIL INDIRECTEVAPORATIVECOOLINGTOWERORCOILCOOLER INDIRECTDIRECTCOMBINATION |
| `:evaporator` | IfcEvaporator | both | DIRECTEXPANSION DIRECTEXPANSIONSHELLANDTUBE DIRECTEXPANSIONTUBEINTUBE DIRECTEXPANSIONBRAZEDPLATE FLOODEDSHELLANDTUBE SHELLANDCOIL |
| `:fan` | IfcFan | both | CENTRIFUGALFORWARDCURVED CENTRIFUGALRADIAL CENTRIFUGALBACKWARDINCLINEDCURVED CENTRIFUGALAIRFOIL TUBEAXIAL VANEAXIAL PROPELLORAXIAL |
| `:fastener` | IfcMechanicalFastener | part | ANCHORBOLT BOLT DOWEL NAIL NAILPLATE RIVET SCREW SHEARCONNECTOR STAPLE STUDSHEARCONNECTOR |
| `:filter` | IfcFilter | both | AIRPARTICLEFILTER COMPRESSEDAIRFILTER ODORFILTER OILFILTER STRAINER WATERFILTER |
| `:fire_suppression_terminal` | IfcFireSuppressionTerminal | both | BREECHINGINLET FIREHYDRANT HOSEREEL SPRINKLER SPRINKLERDEFLECTOR |
| `:flow_instrument` | IfcFlowInstrument | both | PRESSUREGAUGE THERMOMETER AMMETER FREQUENCYMETER POWERFACTORMETER PHASEANGLEMETER VOLTMETER_PEAK VOLTMETER_RMS |
| `:flow_meter` | IfcFlowMeter | both | ENERGYMETER GASMETER OILMETER WATERMETER |
| `:footing` | IfcFooting | part | CAISSON_FOUNDATION FOOTING_BEAM PAD_FOOTING PILE_CAP STRIP_FOOTING |
| `:furniture` | IfcFurniture | both | CHAIR TABLE DESK BED FILECABINET SHELF SOFA |
| `:geographic_element` | IfcGeographicElement | part | TERRAIN |
| `:heat_exchanger` | IfcHeatExchanger | both | PLATE SHELLANDTUBE |
| `:humidifier` | IfcHumidifier | both | STEAMINJECTION ADIABATICAIRWASHER ADIABATICPAN ADIABATICWETTEDELEMENT ADIABATICATOMIZING ADIABATICULTRASONIC ADIABATICRIGIDMEDIA ADIABATICCOMPRESSEDAIRNOZZLE ASSISTEDELECTRIC ASSISTEDNATURALGAS ASSISTEDPROPANE ASSISTEDBUTANE ASSISTEDSTEAM |
| `:interceptor` | IfcInterceptor | both | CYCLONIC GREASE OIL PETROL |
| `:junction_box` | IfcJunctionBox | both | DATA POWER |
| `:lamp` | IfcLamp | both | COMPACTFLUORESCENT FLUORESCENT HALOGEN HIGHPRESSUREMERCURY HIGHPRESSURESODIUM LED METALHALIDE OLED TUNGSTENFILAMENT |
| `:light_fixture` | IfcLightFixture | both | POINTSOURCE DIRECTIONSOURCE SECURITYLIGHTING |
| `:medical_device` | IfcMedicalDevice | both | AIRSTATION FEEDAIRUNIT OXYGENGENERATOR OXYGENPLANT VACUUMSTATION |
| `:member` | IfcMember | part | BRACE CHORD COLLAR MEMBER MULLION PLATE POST PURLIN RAFTER STRINGER STRUT STUD |
| `:motor_connection` | IfcMotorConnection | both | BELTDRIVE COUPLING DIRECTDRIVE |
| `:outlet` | IfcOutlet | both | AUDIOVISUALOUTLET COMMUNICATIONSOUTLET POWEROUTLET DATAOUTLET TELEPHONEOUTLET |
| `:pile` | IfcPile | part | BORED DRIVEN JETGROUTING COHESION FRICTION SUPPORT |
| `:pipe_fitting` | IfcPipeFitting | both | BEND CONNECTOR ENTRY EXIT JUNCTION OBSTRUCTION TRANSITION |
| `:pipe_segment` | IfcPipeSegment | both | CULVERT FLEXIBLESEGMENT RIGIDSEGMENT GUTTER SPOOL |
| `:plate` | IfcPlate | part | CURTAIN_PANEL SHEET |
| `:protective_device` | IfcProtectiveDevice | both | CIRCUITBREAKER EARTHLEAKAGECIRCUITBREAKER EARTHINGSWITCH FUSEDISCONNECTOR RESIDUALCURRENTCIRCUITBREAKER RESIDUALCURRENTSWITCH VARISTOR |
| `:protective_device_tripping_unit` | IfcProtectiveDeviceTrippingUnit | both | ELECTRONIC ELECTROMAGNETIC RESIDUALCURRENT THERMAL |
| `:pump` | IfcPump | both | CIRCULATOR ENDSUCTION SPLITCASE SUBMERSIBLEPUMP SUMPPUMP VERTICALINLINE VERTICALTURBINE |
| `:railing` | IfcRailing | both | HANDRAIL GUARDRAIL BALUSTRADE |
| `:ramp` | IfcRamp | both | STRAIGHT_RUN_RAMP TWO_STRAIGHT_RUN_RAMP QUARTER_TURN_RAMP TWO_QUARTER_TURN_RAMP HALF_TURN_RAMP SPIRAL_RAMP |
| `:ramp_flight` | IfcRampFlight | part | STRAIGHT SPIRAL |
| `:reinforcing_bar` | IfcReinforcingBar | part | ANCHORING EDGE LIGATURE MAIN PUNCHING RING SHEAR STUD |
| `:reinforcing_mesh` | IfcReinforcingMesh | part |  |
| `:roof` | IfcRoof | aggregate | FLAT_ROOF SHED_ROOF GABLE_ROOF HIP_ROOF HIPPED_GABLE_ROOF GAMBREL_ROOF MANSARD_ROOF BARREL_ROOF RAINBOW_ROOF BUTTERFLY_ROOF PAVILION_ROOF DOME_ROOF FREEFORM |
| `:sanitary_terminal` | IfcSanitaryTerminal | both | BATH BIDET CISTERN SHOWER SINK SANITARYFOUNTAIN TOILETPAN URINAL WASHHANDBASIN WCSEAT |
| `:sensor` | IfcSensor | both | COSENSOR CO2SENSOR CONDUCTANCESENSOR CONTACTSENSOR FIRESENSOR FLOWSENSOR FROSTSENSOR GASSENSOR HEATSENSOR HUMIDITYSENSOR IDENTIFIERSENSOR IONCONCENTRATIONSENSOR LEVELSENSOR LIGHTSENSOR MOISTURESENSOR MOVEMENTSENSOR PHSENSOR PRESSURESENSOR RADIATIONSENSOR RADIOACTIVITYSENSOR SMOKESENSOR SOUNDSENSOR TEMPERATURESENSOR WINDSENSOR |
| `:shading_device` | IfcShadingDevice | both | JALOUSIE SHUTTER AWNING |
| `:slab` | IfcSlab | part | FLOOR ROOF LANDING BASESLAB |
| `:solar_device` | IfcSolarDevice | both | SOLARCOLLECTOR SOLARPANEL |
| `:space_heater` | IfcSpaceHeater | both | CONVECTOR RADIATOR |
| `:stack_terminal` | IfcStackTerminal | both | BIRDCAGE COWL RAINWATERHOPPER |
| `:stair` | IfcStair | aggregate | STRAIGHT_RUN_STAIR TWO_STRAIGHT_RUN_STAIR QUARTER_WINDING_STAIR QUARTER_TURN_STAIR HALF_WINDING_STAIR HALF_TURN_STAIR TWO_QUARTER_WINDING_STAIR TWO_QUARTER_TURN_STAIR THREE_QUARTER_WINDING_STAIR THREE_QUARTER_TURN_STAIR SPIRAL_STAIR DOUBLE_RETURN_STAIR CURVED_RUN_STAIR TWO_CURVED_RUN_STAIR |
| `:stair_flight` | IfcStairFlight | part | STRAIGHT WINDER SPIRAL CURVED FREEFORM |
| `:switching_device` | IfcSwitchingDevice | both | CONTACTOR DIMMERSWITCH EMERGENCYSTOP KEYPAD MOMENTARYSWITCH SELECTORSWITCH STARTER SWITCHDISCONNECTOR TOGGLESWITCH |
| `:system_furniture_element` | IfcSystemFurnitureElement | both | PANEL WORKSURFACE |
| `:tank` | IfcTank | both | BASIN BREAKPRESSURE EXPANSION FEEDANDEXPANSION PRESSUREVESSEL STORAGE VESSEL |
| `:tendon` | IfcTendon | part | BAR COATED STRAND WIRE |
| `:tendon_anchor` | IfcTendonAnchor | part | COUPLER FIXED_END TENSIONING_END |
| `:transformer` | IfcTransformer | both | CURRENT FREQUENCY INVERTER RECTIFIER VOLTAGE |
| `:transport_element` | IfcTransportElement | both | ELEVATOR ESCALATOR MOVINGWALKWAY CRANEWAY LIFTINGGEAR |
| `:tube_bundle` | IfcTubeBundle | both | FINNED |
| `:unitary_control_element` | IfcUnitaryControlElement | both | ALARMPANEL CONTROLPANEL GASDETECTIONPANEL INDICATORPANEL MIMICPANEL HUMIDISTAT THERMOSTAT WEATHERSTATION |
| `:unitary_equipment` | IfcUnitaryEquipment | both | AIRHANDLER AIRCONDITIONINGUNIT DEHUMIDIFIER SPLITSYSTEM ROOFTOPUNIT |
| `:valve` | IfcValve | both | AIRRELEASE ANTIVACUUM CHANGEOVER CHECK COMMISSIONING DIVERTING DRAWOFFCOCK DOUBLECHECK DOUBLEREGULATING FAUCET FLUSHING GASCOCK GASTAP ISOLATING MIXING PRESSUREREDUCING PRESSURERELIEF REGULATING SAFETYCUTOFF STEAMTRAP STOPCOCK |
| `:vibration_isolator` | IfcVibrationIsolator | part | COMPRESSION SPRING |
| `:waste_terminal` | IfcWasteTerminal | both | FLOORTRAP FLOORWASTE GULLYSUMP GULLYTRAP ROOFDRAIN WASTEDISPOSALUNIT WASTETRAP |
| `:window` | IfcWindow | aggregate | SINGLE_PANEL DOUBLE_PANEL_VERTICAL DOUBLE_PANEL_HORIZONTAL TRIPLE_PANEL_VERTICAL TRIPLE_PANEL_BOTTOM TRIPLE_PANEL_TOP TRIPLE_PANEL_LEFT TRIPLE_PANEL_RIGHT TRIPLE_PANEL_HORIZONTAL |
