# Reed Bank Data Centre

Reed Bank is a fictional canal-side data centre for studying how a change to the IT brief affects space, services, quantities and drawings. The base building measures 48 m east to west and 32 m north to south. A glazed staff frontage faces south. Deliveries enter from the west and plant sits in a separate yard to the north.

## Explore the project

In the web app open **Worked examples → Reed Bank data centre**. Change the fit-out, then open **Drawings & exports** for a plan, building section, roof framing and chilled-water cut of your current model. The optional P03 reference contains the two A3 registers and 39 A1 drawings for the original 160-cabinet study. It stays fixed when the brief changes.

Find **Reed Bank** in the playground. Start in [brief.slopifc](brief.slopifc). Choose **Options**, select a scenario and use **Try option**. Use **On disk** to return to the original project. In the source, switch `roof_on` off to see the halls and `landscape` off to isolate the building and plant. The roof switch hides the roof assembly including its steelwork.

| Fit-out | Halls fitted | Cabinets per row | Cabinets | IT allowance | Estimated facility input |
| --- | --- | ---: | ---: | ---: | ---: |
| [Opening day](opening.option.json) | A | 20 | 80 | 800 kW | 1,166 kW |
| [Base scheme](centre.slopifc) | A and B | 20 | 160 | 1,600 kW | 2,272 kW |
| [Expansion](expanded.option.json) | A and B | 24 | 192 | 1,920 kW | 2,707 kW |

At the default 10 kW per cabinet, estimate facility kW by multiplying IT kW by `1 + 0.05 + 0.04 + 1.07 / 4`, adding 20 kW per fitted hall and 60 kW for general loads, then rounding up. This assumes 5% UPS losses, 4% fan input and cooling at a coefficient of performance of four. Other heat gains account for a provisional 3% of the IT load. This arithmetic serves the exercise only.

## Build and compare

From the repository root with the native compiler on your path, write to new directories.

~~~sh
slopifc-authoring build examples/reedbank/centre.slopifc -o out/reedbank-base
slopifc-authoring build examples/reedbank/centre.slopifc --option examples/reedbank/opening.option.json -o out/reedbank-opening
slopifc-authoring build examples/reedbank/centre.slopifc --option examples/reedbank/expanded.option.json -o out/reedbank-expanded
slopifc-authoring compare out/reedbank-base/model.ifc out/reedbank-expanded/model.ifc
~~~

Use the project identity `reed-bank-dc01` throughout. Each hall has four rows of 600 mm wide, 1,200 mm deep cabinets. Tags such as `A-01-03` identify the hall, row and permanent bay. The base uses bays 03 to 22. Expansion fills 01, 02, 23 and 24 while retaining existing IDs and positions. Switching between even and odd row counts moves the run by half a pitch. Count only `it_rack` in the schedule or use `ReedBankCount.Cabinets` in the takeoff. Fronts and markers are separate objects.

Allow for overhead rework when expanding. The cooling layout adjusts to the row length and load. The default module length changes from 1,900 mm to about 1,957 mm, and the modules, branch connections and supports move. The Y = 17.05 m collar cut applies to the base scheme only. Use Y = 17.50 m to cut through a module in the expansion.

After `zig build`, run `python tests/reedbank.py` with IfcOpenShell and NumPy installed to check the issued IFCs, equipment tags, cabinet positions and counts against the reports.

- [Architecture](architecture.slopifc) contains the occupied spaces, desks, envelope, frame, slab entries, circulation and roof. The southwest corner is grid A/1. Ground floor level is 0 m.
- [Fit-out](fitout.slopifc) contains cabinets, aisle containment, lane markings and signs.
- [Services](services.slopifc) contains plant and modelled distribution. Each pair of rows shares a 1.8 m aisle. The number of cooling units depends on the cabinet load. Major plant ratings stay fixed and the yard remains when Hall B is unfitted.
- [Site](site.slopifc) contains the surrounding roads, approach, yard, landscape and canal.

## Scope of the exercise

The 160-cabinet base underlies the P02 drawing study. Plot a plan at Z = 1.2 m, cut along the west aisle at X = 10.5 m, or inspect a collar at Y = 17.05 m using the [drawing tools](../../docs/drawings.md). The optional [roof-off view](cutaway.option.json) is for inspection. Keep the roof on for quantities.

The design has no surveyed site, approved brief, design calculations or regulatory assessment. Check frame stability, wall and frame intersections, foundations, delivery clearances, thresholds, roof falls, sleeves, utility entries, cable routes, fire strategy and equipment duties before relying on it. The indicative drainage, power, fire and lighting layouts on the drawings extend beyond the IFC. The extra nominal cooling module per aisle does not establish redundancy. This study is unsuitable for procurement or construction.
