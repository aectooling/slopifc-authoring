"""Cut an issued IFC at one local X, Y or Z station. Write model-space millimetres."""
import argparse
from collections import defaultdict
from hashlib import sha256
from io import StringIO
import json
from math import isfinite
from pathlib import Path
import re
import sys

import ifcopenshell
import ifcopenshell.geom
from ifcopenshell.util.shape import get_faces, get_shape_vertices
import numpy as np


def cut(vertices, faces, axis, station):
    """Intersect the triangles with a plane, keeping the positive side at ties."""
    horizontal, vertical = [i for i in range(3) if i != axis]
    height = vertices[:, axis] - station
    height[np.abs(height) < 1e-8] = 0
    if height.min() > 0 or height.max() <= 0:
        return []
    # Crossings along shared edges must meet even if two faces wind differently.
    # Output precision of 0.01 mm is for joining, not a tolerance on the IFC.
    edges = set()
    for face in faces:
        points = []
        for i, j in zip(face, (face[1], face[2], face[0])):
            if (height[i] > 0) == (height[j] > 0):
                continue
            t = height[i] / (height[i] - height[j])
            p = vertices[i] + t * (vertices[j] - vertices[i])
            points.append(tuple(round(float(p[k]) * 1000, 2) for k in (horizontal, vertical)))
        if points and points[0] != points[1]:
            edges.add(tuple(sorted(points)))
    return join_edges(edges)


def join_edges(edges):
    """Join triangulation fragments into paths, stopping at any branch."""
    neighbours = defaultdict(set)
    for a, b in edges:
        neighbours[a].add(b)
        neighbours[b].add(a)
    paths = []
    # First trace open chains and branches. The remaining edges form rings.
    for first in sorted(neighbours, key=lambda p: (len(neighbours[p]) == 2, p)):
        for other in sorted(neighbours[first]):
            edge = tuple(sorted((first, other)))
            if edge not in edges:
                continue
            path = [first, other]
            edges.remove(edge)
            while len(neighbours[path[-1]]) == 2:
                a, b = path[-2:]
                c, = neighbours[b] - {a}
                edge = tuple(sorted((b, c)))
                if edge not in edges:
                    break
                edges.remove(edge)
                path.append(c)
            paths.append(path)
    return paths


def section(path, normal, station):
    if not isfinite(station):
        raise ValueError("Station must be a finite distance in metres")
    axis = "xyz".index(normal)
    digest = sha256(path.read_bytes()).hexdigest()
    model = ifcopenshell.open(str(path))
    settings = ifcopenshell.geom.settings()
    settings.set("use-world-coords", True)
    excluded = ["IfcSpace", "IfcOpeningElement", "IfcGrid"]
    # Assemblies such as doors often have geometry only on their components.
    parents = {child.id(): rel.RelatingObject for rel in model.by_type("IfcRelAggregates")
               if rel.RelatingObject.is_a("IfcElement") for child in rel.RelatedObjects}
    # The iterator can skip a failed body without raising an exception. Track
    # representation coverage independently of whether a cut hits the product.
    pending = {p.id(): p for p in model.by_type("IfcProduct")
               if not any(p.is_a(kind) for kind in excluded) and p.Representation
               and any((rep.RepresentationIdentifier or "").lower() == "body"
                       for rep in p.Representation.Representations)}
    iterator = ifcopenshell.geom.iterator(settings, model, 4, exclude=excluded)
    products = []
    for shape in iterator:
        vertices = get_shape_vertices(shape, shape.geometry)
        faces = get_faces(shape.geometry)
        if not len(vertices) or not len(faces) or not np.isfinite(vertices).all():
            continue
        pending.pop(shape.id, None)
        paths = cut(vertices, faces, axis, station)
        if paths:
            product = dict(guid=shape.guid, name=shape.name or "", kind=shape.type, paths=paths)
            parent = parents.get(shape.id)
            if parent is not None:
                product["parent"] = dict(guid=parent.GlobalId, name=parent.Name or "", kind=parent.is_a())
            products.append(product)
    if pending:
        missing = ", ".join(f"{p.GlobalId} ({p.Name or p.is_a()})" for p in pending.values())
        raise ValueError(f"Cannot verify a complete cut. Missing body geometry for {missing}")
    if not products:
        raise ValueError("Plane misses all physical geometry")
    result = dict(ifc_sha256=digest, axis=normal, station_m=station, units="mm",
                  axes="xyz".replace(normal, ""), products=sorted(products, key=lambda p: p["guid"]))
    if model.by_type("IfcTask"):
        result["stages"] = "all"
    return result


def dxf(data):
    import ezdxf
    drawing = ezdxf.new("R2010", units=ezdxf.units.MM)
    if data.get("stages") == "all":
        drawing.header["$PROJECTNAME"] = "ALL STAGES - includes temporary and removed work"
    drawing.appids.add("SLOPIFC")
    space = drawing.modelspace()
    for product in data["products"]:
        layer = re.sub(r"[^A-Za-z0-9_-]", "_", product.get("parent", product)["kind"])
        if layer not in drawing.layers:
            drawing.layers.add(layer)
        for poly in product["paths"]:
            closed = poly[0] == poly[-1]
            line = space.add_lwpolyline(poly[:-1] if closed else poly, close=closed,
                                        dxfattribs={"layer": layer})
            tags = [(1000, product["guid"]), (1000, data["ifc_sha256"])]
            if data.get("stages") == "all":
                tags.append((1000, "ALL_STAGES"))
            if "parent" in product:
                tags.extend([(1000, product["parent"]["guid"]), (1000, product["kind"])])
            line.set_xdata("SLOPIFC", tags)
    drawing.set_modelspace_vport(height=100, center=(0, 0))
    from ezdxf import zoom
    zoom.extents(space)
    buf = StringIO()
    drawing.write(buf)
    return buf.getvalue()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", type=Path)
    parser.add_argument("axis", choices=("x", "y", "z"), help="Plane normal")
    parser.add_argument("station", type=float, help="Station in metres")
    parser.add_argument("output", type=Path, help="New file ending in .dxf or .json")
    args = parser.parse_args()
    ext = args.output.suffix.lower()
    if ext not in (".json", ".dxf"):
        parser.error("Choose a .json or .dxf output")
    try:
        data = section(args.model, args.axis, args.station)
        if data.get("stages") == "all":
            print("Warning: this IFC has tasks. The cut combines all stages, including any "
                  "temporary and removed work.", file=sys.stderr)
        text = dxf(data) if ext == ".dxf" else json.dumps(data, ensure_ascii=False)
        with args.output.open("x", encoding="utf-8") as file:
            file.write(text)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))
    print(f"{len(data['products'])} intersected products on {data['axes'].upper()} in mm")


if __name__ == "__main__":
    main()
