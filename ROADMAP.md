# Authoring roadmap

The links below give the original design discussions in the engine repository. They are background for this independent project. [The synthesis](https://github.com/aectooling/slopifc/issues/234) explains why many requests share a dependency graph.

## 1. Identity and change reporting

- **Available** — keyed [window recipes](https://github.com/aectooling/slopifc/issues/364), override conflict detection, explicit dependency traversal and a narrow [property audit](https://github.com/aectooling/slopifc/issues/166).
- **Next** — project-scoped keys, explicit field ownership, migrations and a safe way to publish an IFC and its sidecar as one generation. Compare incremental edits with replay from a known baseline.
- Add a schema-aware [spatial tree](https://github.com/aectooling/slopifc/issues/263), then show gaps after [storey changes](https://github.com/aectooling/slopifc/issues/183) and lost [wall and room contacts](https://github.com/aectooling/slopifc/issues/220). Keep inferred contacts advisory. Only explicit ties should trigger regeneration.

## 2. Envelope and interiors

- Anchor [wall layers](https://github.com/aectooling/slopifc/issues/192) to a reference face and retain [roof attachments](https://github.com/aectooling/slopifc/issues/193). Test world-space opening positions after thickness changes.
- Share path geometry across [curved walls and junctions](https://github.com/aectooling/slopifc/issues/194), [lean and taper](https://github.com/aectooling/slopifc/issues/195) and [curtain walls](https://github.com/aectooling/slopifc/issues/198). Require deterministic intersections.
- Separate [roof face layout](https://github.com/aectooling/slopifc/issues/207), [layer offsets](https://github.com/aectooling/slopifc/issues/208) and [outlet falls](https://github.com/aectooling/slopifc/issues/209). Verify footprint coverage and drainage paths.
- Derive [finishes and skirting](https://github.com/aectooling/slopifc/issues/221) from a verified space loop and subtract door intervals once.

## 3. Layout and access

- **Available** — [panel grids](https://github.com/aectooling/slopifc/issues/223), [joist centrelines](https://github.com/aectooling/slopifc/issues/228), straight [stairs](https://github.com/aectooling/slopifc/issues/181) and [ramps](https://github.com/aectooling/slopifc/issues/215) as pure layout queries.
- **Next** — preserve exceptions on surviving cells, add physical clearances and trimmers, then add turns, well outlines and [hosted rails](https://github.com/aectooling/slopifc/issues/182). Verify support and end elevations before generating IFC.
- Start [pipe runs](https://github.com/aectooling/slopifc/issues/233) with joint diagnostics before grade, bend and tee rules.

## 4. Specialist tools

- Validate [thickened surfaces](https://github.com/aectooling/slopifc/issues/210) and [tube coping](https://github.com/aectooling/slopifc/issues/284) on analytic fixtures with known section and volume.
- Round-trip [structural model columns](https://github.com/aectooling/slopifc/issues/281) with explicit units, axes and load cases.
- Test [section drawings](https://github.com/aectooling/slopifc/issues/262) against a slow visibility reference, including hidden edges that reappear behind an opening.
