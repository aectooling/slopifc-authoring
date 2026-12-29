# Roadmap

Wishes that were closed as not planned in the [slopifc](https://github.com/aectooling/slopifc) engine, sorted by what this language does with them. The engine edits a finished file. Here the program is the source: change a number, run it again, and everything written in terms of that number follows. Several wishes for tracking changes are solved by that alone.

## Works today

| Wish | How |
|---|---|
| [Walls and stairs follow the storey](https://github.com/aectooling/slopifc/issues/183) | `from:` and `to:` take a level |
| [Wall tops follow the roof](https://github.com/aectooling/slopifc/issues/193) | `to:` takes the roof |
| [A stair from two storeys](https://github.com/aectooling/slopifc/issues/181) | `std:stairs`: straight, dog-leg, spiral, helix |
| [A railing along a line](https://github.com/aectooling/slopifc/issues/182) | `std:stairs.railing` through points in space |
| [Pipe and duct runs](https://github.com/aectooling/slopifc/issues/233) | `std:runs`: legs, bends and tees along a line with a fall, joined end to end |
| [Wall layers and the line they grow from](https://github.com/aectooling/slopifc/issues/192) | `layers(…)` as the thickness and `line:` for the face that stays |
| [Joints of three and more walls](https://github.com/aectooling/slopifc/issues/194) | `join`: any number of walls that end on one point. Curved walls are left out |
| [Curtain walls round corners](https://github.com/aectooling/slopifc/issues/198) | `std:windows.curtain` along any line, with one mullion at each corner. `std:layout.bow` gives an arc as short sides |
| Outlines from outlines ([220](https://github.com/aectooling/slopifc/issues/220), [221](https://github.com/aectooling/slopifc/issues/221)) | `offset(outline, by)`: slab, floor, skirting, ceiling and room from the line the walls use |
| Tiles, ceilings and joists in an outline ([223](https://github.com/aectooling/slopifc/issues/223), [228](https://github.com/aectooling/slopifc/issues/228)) | `std:fill`: tiles, lines and joists cut to any outline with holes, with a frame round each |
| [Several buildings on a site](https://github.com/aectooling/slopifc/issues/263) | `building(component, name)`: its own storeys, counted from where it stands |
| [Roofs from any footprint](https://github.com/aectooling/slopifc/issues/207) | `std:roofs.over`: a pitch or a gable for each edge, and walls that end at it |
| [Solids from a surface and a thickness](https://github.com/aectooling/slopifc/issues/210) | `surface(rows, thickness)` |

## Next, in this order

Each step is one pull request with an example to edit. Prefer the standard library to new words in the compiler.

1. **More for roofs**: falls to outlets ([209](https://github.com/aectooling/slopifc/issues/209)) and layers ([208](https://github.com/aectooling/slopifc/issues/208)).
2. **Leaning walls** ([195](https://github.com/aectooling/slopifc/issues/195)), with openings in their own plane.
3. **A ramp by rule** ([215](https://github.com/aectooling/slopifc/issues/215)) in the standard library.

## In between

**Parameters for people** ([364](https://github.com/aectooling/slopifc/issues/364)). A program with its numbers at the top is already the recipe described there. The playground shows those numbers on editable cards, with limits where the file gives them (`storeys = 20 in 4 .. 40`). Edits by hand that survive a new run come later.

## Later

**IFC4X3**, for roads, railways, bridges and harbours. It waits for a real project that needs it.

## Left to the engine

- [Section drawings](https://github.com/aectooling/slopifc/issues/262) need the finished meshes.
- [Structural analysis tables](https://github.com/aectooling/slopifc/issues/281) are thousands of rows from another program.
- [Tubes that end on tubes](https://github.com/aectooling/slopifc/issues/284): `subtract` cuts the end to shape. The flat pattern for the cutter does not belong here.
- [Reading files with broken relationships](https://github.com/aectooling/slopifc/issues/166).
