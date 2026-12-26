"""Report the consequences of changing explicitly related building elements."""

from graphlib import TopologicalSorter


def impact(ties, changes, failures=None):
    """Return one deterministic cause path per affected node, before any writes.

    The caller supplies a complete set of owned nodes and any failures found
    during preflight. Coincident geometry is deliberately absent from ties.
    """
    if failures is None:
        failures = {}
    if not isinstance(ties, dict) or not isinstance(failures, dict):
        raise TypeError("ties and failures must be mappings")
    if isinstance(changes, str) or any(isinstance(parents, str) for parents in ties.values()):
        raise ValueError("changes and parent lists must be collections of keys")
    changes = set(changes)
    graph = {key: sorted(set(ties[key])) for key in sorted(ties)}
    mentioned = changes | set(failures) | set().union(*graph.values())
    if any(not isinstance(k, str) or not k.strip() for k in mentioned | graph.keys()):
        raise ValueError("node keys must be nonempty strings")
    unknown = mentioned - graph.keys()
    if unknown:
        raise ValueError(f"missing keys: {sorted(unknown)}")
    changed, blocked = {}, {}
    for key in TopologicalSorter(graph).static_order():
        parents = graph[key]
        blocked_by = next((p for p in parents if p in blocked), None)
        cause = next((p for p in parents if p in changed), None)
        if blocked_by is not None:
            path, reason = blocked[blocked_by]
            blocked[key] = (path + [key], reason)
        elif key in changes or cause is not None:
            path = [key] if key in changes else changed[cause] + [key]
            if key in failures:
                blocked[key] = (path, failures[key])
            else:
                changed[key] = path
    return changed, blocked
