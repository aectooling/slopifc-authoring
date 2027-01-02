# IFC sections and drawing sets

These optional Python tools work with the native compiler's saved build. Use the [Reed Bank example](../examples/reedbank/README.md) or a project with a stable identity. Commands below run from the repository root. Use a virtual environment and install only the packages you need.

| Tool | Install with pip |
| --- | --- |
| [Cut sections](../scripts/section.py) | `ifcopenshell numpy` and `ezdxf` for DXF |
| [Publish PDFs](../scripts/publish_drawings.py) | `reportlab "pypdf>=5" "pymupdf>=1.24.3"` |
| [Review plotted text](../scripts/check_drawings.py) | `pymupdf>=1.24.3` |

For live review drafts, open [Worked examples](../editors/web/README.md#follow-a-worked-example) in the web playground. It cuts the current preview meshes and exports monochrome PDF sheets directly in the browser. The tools below use a saved IFC and separately drafted sheet bodies for publication.

## Take a cut through a saved IFC

~~~sh
slopifc-authoring build examples/reedbank/centre.slopifc -o out/rb
python scripts/section.py out/rb/model.ifc z 1.2 out/plan.dxf
python scripts/section.py out/rb/model.ifc x 10.5 out/aisle.json
python scripts/section.py out/rb/model.ifc y 17.05 out/collar.dxf
~~~

Supply the plane normal and station in metres in the model coordinate system. The output axes are XY for Z cuts, YZ for X cuts and XZ for Y cuts. All cut coordinates are **millimetres at full size**. For a 1:100 plot, 10,000 drawing units span 100 mm on paper. The command creates a new file and fails if the target exists or the station misses all physical geometry.

The cutter intersects tessellated product geometry, excludes grids, spaces and opening objects and joins edges within each product. It stops and names the affected products if an IFC Body representation yields no usable mesh, even away from the cut. This check cannot detect missing parts of an otherwise usable mesh.

The cutter rounds intersections to 0.01 mm to connect adjacent triangles. It takes the positive side at coincident faces and stops paths at branches. Curves are faceted. Geometry behind the plane, swing symbols, surface patterns, dimensions and annotations require separate drafting. Inspect cuts against the model, especially details lying exactly on the plane.

DXF polylines sit on IFC class layers. Their `SLOPIFC` extended data contains the product GlobalId and the SHA-256 digest of the source IFC, in that order. JSON gives the same references in `products[].guid` and `ifc_sha256`, plus the cut plane, units, product names, classes and paths. Closed JSON paths repeat their first point.

For a component aggregated into an IFC element, the DXF layer uses the immediate parent class. For example, a door leaf appears on `IfcDoor`. Its extended data appends the parent GlobalId and component class after the optional `ALL_STAGES` marker. In JSON, `products[].parent` gives the parent GUID, name and class. The component keeps its own ID and paths, so the cut contains each line only once.

**Cuts combine all construction stages.** On IFCs with tasks the command warns that temporary and removed work may appear alongside the finished design. These JSON cuts contain `"stages": "all"`. DXFs carry a project name warning and a third `ALL_STAGES` extended data value. For a single phase, first export only the products present at that phase.

## Prepare the drawing inputs

For this example create `out/drawing/architecture/pages.pdf` in your drafting program. The default is A1 landscape, 841 by 594 mm. Export each page at its actual paper size with a lower-left origin, no cropping and no PDF rotation. For portrait drawings, use a portrait page in the drafting program. Flatten visible CAD layers and remove review markups and form fields.

Leave 18 mm clear on the left and right, 19 mm at the top and 66 mm at the bottom. On A1 landscape the drawing field runs from (18, 66) to (823, 575) mm. On A4 portrait it runs from (18, 66) to (192, 278) mm. The border sits 12 mm inside each edge. The title block reaches 57 mm above the bottom edge and uses two rows on narrow sheets.

Beside this PDF, save `sheets.json` with one entry per page, in order.

~~~json
[
  {
    "number": "A-101",
    "title": "Ground floor general arrangement",
    "subtitle": "Rooms, circulation and IT fit-out",
    "scale": "1:100"
  }
]
~~~

Save `out/drawing/issue.json` with the issue details and a list of packs. Copy the full `ifc_sha256` from `out/rb/manifest.json` for the model used to prepare the drawings. Replace the placeholder below. Paths are relative to the issue file. A pack can contain several source directories, each with its own PDF and sheet list.

~~~json
{
  "code": "RB-DC01",
  "project": "Reed Bank Data Centre",
  "revision": "P01",
  "date": "01 JAN 2027",
  "status": "FICTIONAL TENDER STUDY / NOT FOR CONSTRUCTION",
  "identity": "reed-bank-dc01",
  "ifc_sha256": "REPLACE_WITH_THE_64_CHARACTER_IFC_DIGEST",
  "build": "../rb",
  "packs": [
    {"code": "A", "discipline": "Architecture", "sources": ["architecture"]}
  ]
}
~~~

## Choose paper sizes

Set `paper` and `orientation` on the issue. Each pack inherits these settings and can override either one. Each entry in `sheets.json` can override the pack in the same way, even within one source PDF. Omit both fields throughout for A1 landscape.

| Family | Accepted paper names |
| --- | --- |
| ISO | `A0`, `A1`, `A2`, `A3`, `A4` |
| US engineering | `ANSI A`, `ANSI B`, `ANSI C`, `ANSI D`, `ANSI E` |
| US architectural | `ARCH A`, `ARCH B`, `ARCH C`, `ARCH D`, `ARCH E`, `ARCH E1` |
| Office | `Letter` (ANSI A), `Tabloid` or `Ledger` (ANSI B), `Legal` |

Paper names are case insensitive. Orientation is `portrait` or `landscape`. For an A3 portrait register with A1 landscape architectural sheets, use these fields in the issue, replacing the example's `packs` list.

~~~json
{
  "paper": "A3",
  "orientation": "portrait",
  "cover_image": "site.png",
  "packs": [
    {
      "code": "A", "discipline": "Architecture", "sources": ["architecture"],
      "paper": "A1", "orientation": "landscape"
    }
  ]
}
~~~

To include a smaller schedule in that pack, add `"paper": "A4", "orientation": "portrait"` to its sheet entry and supply a 210 by 297 mm source page. Each page must match its declared size within 0.2 mm. The publisher never resizes a drawing to fit a different paper size. If the plot size changes, replot from the drafting program and check the scale entry.

For a linked register, add a `cover_image` path or a list of image paths to cycle through on successive register pages. Register pages use the issue paper and start at G-001. Add up to five short strings in `notes`. The register paginates to fit, with P for portrait and L for landscape. Select a row to open its drawing and the drawing number to return. The individual packs keep their own bookmarks and page labels.

The publisher uses black type and rules on white, with grayscale cover images. It preserves the source PDF artwork, including any colour-coded services. For a fully monochrome set, plot the source drawings with a black and white pen table and distinguish systems by line style and label.

Use short, single-line WinAnsi text for title block fields. Keep the revision, pack codes, project code and drawing numbers to letters, digits, underscores and hyphens, starting with a letter or digit. Use a distinct number for every drawing across all packs. A scale entry can describe multiple scales or read NTS for a diagram.

## Publish and review

~~~sh
python scripts/check_drawings.py --source out/drawing/architecture/pages.pdf
python scripts/publish_drawings.py out/drawing/issue.json out/issue-P01
python scripts/check_drawings.py out/issue-P01/RB-DC01-P01.pdf
~~~

The publisher checks the project identity and hashes of the IFC and plan against the saved manifest. Provide the full `ifc_sha256` on the issue or on every sheet. Each supplied hash must match. This catches a different fit-out with the same project identity. A matching hash identifies the chosen build. It cannot establish whether manual drafting reflects that model.

Revision and status apply to the entire set. Publish separate issues if these differ between sheets. Unexpected fields are rejected, as are issue notes without a cover image. The printed fields use WinAnsi. The project identity is compared as an exact Unicode key.

The publisher rejects duplicate numbers, mismatched page counts, invalid page geometry and fields that would need to shrink below 2.5 mm. It writes a new directory with combined and discipline PDFs, a CSV register and `SHA256SUMS.txt`. Each CSV row records the paper, orientation, width and height in mm. The scale column is `Scale` except for sets entirely on A1 landscape, which retain `Scale at A1`. Existing issues remain untouched.

The optional text checker detects the size of every page independently. It reports unsupported page sizes, small labels, possible overlaps and text outside the field. It returns a nonzero status for findings. Coordinates in its report are millimetres from the **top left**. Use `--source` before applying the title block and omit it for finished drawings. Set `--minimum` for another nominal font size in mm. Detection uses approximate letter bounds for horizontal and vertical text. Inspect graphics, lines crossing text, diagonal labels, converted outlines and raster content visually. Select the paper tray by PDF page size, print at 100% and verify a known dimension before measuring from a sheet.

Run `python tests/section.py`, `python tests/drawings.py` and `python tests/check_drawings.py` for the respective regression tests.
