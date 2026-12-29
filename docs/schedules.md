# Schedules and takeoffs

Try the [studio frontage](../examples/components/orders.slopifc). Change `sill = 900mm` to `950mm`. W02 moves up 50 mm. The order still calls for two W18 windows and one D10 door. Select **Rooms** to see the two 12 m² spaces behind the wall.

| Mark | Type | Opening | Original sill | Revised sill |
|---|---|---|---|---|
| W01 | W18 | 1800 × 1350 mm | 750 mm | 750 mm |
| W02 | W18 | 1800 × 1350 mm | 900 mm | 950 mm |
| D01 | D10 | 1000 × 2100 mm | 0 mm | 0 mm |

## Get the reports

`build` and VS Code’s **Export IFC to New Folder** write all three reports alongside the IFC. In the playground, choose one from the arrow beside **Export IFC**. The CLI also writes a single UTF-8 CSV to standard output. Room warnings go to standard error.

~~~sh
slopifc-authoring schedule examples/components/orders.slopifc
slopifc-authoring orders examples/components/orders.slopifc
slopifc-authoring takeoff examples/components/quantities.slopifc
~~~

### Find an installation in schedule.csv

Match `GlobalId` to the IFC occurrence. Its full path identifies the product even when two storeys reuse the same mark. An explicit [model identity](../examples/fundamentals/identity.slopifc) keeps IDs stable across file renames. Set the same identity when building and exporting a separate report.

The schedule lists products, omitting opening voids and the internal components of doors and windows. For a hosted unit, width and height include the frame and the sill is measured from the base of its wall. Dimensional columns ending in `_mm` use millimetres. A blank cell means the value is absent or inapplicable. A room’s footprint is its full drawn area, including any overlap.

For a single solid with a [named profile](../examples/components/stock.slopifc), use `Profile` and `Length_mm` to group cuts. The finished part code stays in `Type`. Nominal bolt and bar dimensions are present when declared. The [reinforcement example](../examples/models/rebar.slopifc) gives diameters for bent bars and leaves their fabrication lengths blank.

### Buy by type in orders.csv

A row represents one catalogue specification. Frames, panes, rails and nested units such as a door’s vision panel contribute no extra orders. With no stages, `OrderCount` includes every independently supplied door and window. In a staged model it counts only units built and retained. Review the other columns separately.

The compiler checks geometry, role and materials. It also checks FireRating, AcousticRating, SecurityRating, ThermalTransmittance, SmokeStop, SelfClosing, GlazingAreaFraction and Infiltration in the door or window’s common property set. A different installation Reference or Status can share the same code.

| Built | Removed | Column |
|---|---|---|
| Yes | No | OrderCount |
| No | No | Existing |
| Yes | Yes | Temporary |
| No | Yes | Demolish |

### Check the basis in takeoff.csv

Filter by building, storey, material, stage, mark and quantity. For layered construction `Material` names the layer set. Each value is in metres (`m`), square metres (`m2`), cubic metres (`m3`) or units (`1`). Sum only comparable fields. Gross and net values cover the same product.

The [concrete example](../examples/components/quantities.slopifc) has a 6 × 3 × 0.30 m wall. A 1 × 2 m opening removes 0.6 m³, taking the wall from 5.4 to 4.8 m³. The 0.27 m³ allowance is declared separately.

Declare a quantity on one product, aggregate or building. A group with multiple recipients is rejected to prevent counting the same allowance several times. For a per-item amount, attach the quantity inside the function that creates each member.

| Basis | How to read it |
|---|---|
| `measured` | Calculated from the resolved geometry using the rules below. |
| `declared` | Supplied through `quantities`. A declaration wins for that set and field. |
| `unavailable` | Read `Note`. The compiler left the value blank. No placeholder quantity goes into IFC. |

The IFC stores each available field in an IfcElementQuantity set and records its basis in the quantity’s Description. Use `quantities("Order", {TestCubes: 3})` in a pipe to add counts. For a field such as NetVolume supply a volume, for example `4.8m3`. Use `quantities` for `Qto_` sets. The compiler checks common field dimensions and duplicate declarations. It does not validate every IFC template or local measurement standard.

| Automatic measurements | Limits |
|---|---|
| Straight walls use joined footprints for volume and the centre plane for length and side areas. Hosted openings are deducted once. | Roof trimming prevents these measurements. Vertical cuts prevent net measurements. |
| Flat slabs use depth and plan area. Disjoint vertical holes wholly inside a slab are deducted. | Complex cuts prevent net measurements. For a straight extrusion along a nonvertical axis, only supported volumes are reported. The section area and sweep length cannot establish slab area or depth. |
| Rooms use their drawn floor area. A constant height also gives a net volume. | Roof-trimmed rooms retain the area alone. |

Other product classes have no automatic takeoff. Declare known quantities explicitly. A missing row conveys no quantity.
