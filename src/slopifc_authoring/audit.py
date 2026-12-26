"""Read-only checks for direct property relationships via slopifc tables."""


def membership(model):
    """Audit direct property memberships only. Never infer a full semantic index."""
    rels = model.table(
        "IfcRelDefinesByProperties", ["RelatedObjects", "RelatingPropertyDefinition"]
    )
    objects = set(model.fast_by_type_ids("IfcObjectDefinition"))
    sets = set(model.fast_by_type_ids("IfcPropertySet"))
    edges, skipped = [], []
    for rel, members, target in zip(
        rels["id"], rels["RelatedObjects"], rels["RelatingPropertyDefinition"], strict=True
    ):
        if type(target) is not int or target not in sets:
            skipped.append((rel, "unsupported or missing property set", target))
            continue
        if not isinstance(members, list) or not members:
            skipped.append((rel, "invalid members", None))
            continue
        for member in members:
            if type(member) is int and member in objects:
                edges.append((rel, member, target))
            else:
                skipped.append((rel, "unresolved object", member))
    return {"memberships": edges, "skipped": skipped}
