# Run after zig build, with a Python that has IfcOpenShell: python tests/information.py
# Builds the models that state constraints, connections, stages and revisions, and reads the answers back from the IFC files:
# every terminal is followed through its ports to its source, the stages are in order with their products,
# and two issues are compared. Then it breaks references and changes counts.
import os
import shutil
import subprocess
import sys

import ifcopenshell
import ifcopenshell.geom
import ifcopenshell.util.element as element
import ifcopenshell.util.sequence as sequence
import ifcopenshell.util.system as system
import ifcopenshell.validate

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
compiler = os.path.join(root, "zig-out", "bin", "slopifc-authoring" + (".exe" if os.name == "nt" else ""))
scratch = os.path.join(root, ".build", "information")
failed = []
count = 0


def check(what, ok, detail=""):
    global count
    count += 1
    if not ok:
        failed.append(what)
        print("FAIL", what, detail)


def source(name, edits):
    text = open(os.path.join(root, "examples", "models", name + ".slopifc"), encoding="utf-8").read()
    for old, new in edits:
        assert text.count(old) == 1, (name, old)
        text = text.replace(old, new)
    return text


def write(name, edits, tag):
    folder = os.path.join(scratch, tag)
    os.makedirs(folder, exist_ok=True)
    path = os.path.join(folder, name + ".slopifc")
    open(path, "w", encoding="utf-8", newline="\n").write(source(name, edits))
    return path


def build(name, edits=(), tag="plain"):
    path = write(name, edits, tag)
    out = os.path.join(scratch, tag, name)
    shutil.rmtree(out, ignore_errors=True)
    run = subprocess.run([compiler, "build", path, "-o", out], capture_output=True, text=True)
    assert run.returncode == 0, (name, edits, run.stderr)
    return os.path.join(out, "model.ifc")


def refused(name, edits, expected):
    run = subprocess.run([compiler, "check", write(name, edits, "refused")], capture_output=True, text=True)
    check(f"{name} refuses: {expected}", run.returncode != 0 and expected in run.stderr, run.stderr.strip()[-300:])


def valid(what, model):
    log = ifcopenshell.validate.json_logger()
    ifcopenshell.validate.validate(model, log, express_rules=True)
    check(what + " validates", not log.statements, str([s["message"][:120] for s in log.statements[:3]]))


def office_openings():
    # Read the actual jambs from the exported solids. The window's starting
    # value in the source stays at 3.7 m while its solved placement moves.
    settings = ifcopenshell.geom.settings()
    settings.set("use-world-coords", True)

    def jambs(opening):
        shape = ifcopenshell.geom.create_shape(settings, opening)
        xs = shape.geometry.verts[::3]
        return min(xs), max(xs)

    original = None
    for tag, edits, centre, gap in [
        ("initial", [], 3.7, 1.1),
        ("moved", [("door_centre = 1.5m", "door_centre = 2m")], 4.2, 1.1),
        ("wider", [("door_width = 1m", "door_width = 1.2m")], 3.8, 1.1),
        ("spacing", [("gap = 1100mm", "gap = 1300mm")], 3.9, 1.3),
    ]:
        model = ifcopenshell.open(build("garden_office", edits, tag))
        openings = {o.Name: o for o in model.by_type("IfcOpeningElement")}
        door, window = openings["walls/south/door"], openings["walls/south/window"]
        ids = (door.GlobalId, window.GlobalId)
        if original is None:
            original = ids
        else:
            check(f"office {tag} keeps both opening IDs", ids == original, ids)
        left, right = jambs(window)
        measured = left - jambs(door)[1]
        check(f"office {tag} gap", abs(measured - gap) < 0.00005, measured)
        check(f"office {tag} window centre", abs((left + right) / 2 - centre) < 0.00005, (left, right))


def before(e):
    return [system.get_port_element(r.RelatingPort) for p in system.get_ports(e, "SINK") for r in p.ConnectedFrom]


def after(e):
    return [system.get_port_element(r.RelatedPort) for p in system.get_ports(e, "SOURCE") for r in p.ConnectedTo]


def reached(start, step, kind):
    seen, queue, found = {start.id()}, [start], []
    while queue:
        e = queue.pop()
        if e.is_a(kind):
            found.append(e)
        for other in step(e):
            if other.id() not in seen:
                seen.add(other.id())
                queue.append(other)
    return found


def ports_are_sound(what, model):
    links = model.by_type("IfcRelConnectsPorts")
    ports = model.by_type("IfcDistributionPort")
    check(what + ": two ports for each link", len(ports) == 2 * len(links) and links)
    check(what + ": flow runs from a source to a sink",
          all(r.RelatingPort.FlowDirection == "SOURCE" and r.RelatedPort.FlowDirection == "SINK" for r in links))
    check(what + ": every port hangs on a distribution element",
          all(system.get_port_element(p) and system.get_port_element(p).is_a("IfcDistributionElement") for p in ports))


def air(edits=(), tag="plain"):
    model = ifcopenshell.open(build("air", edits, tag))
    what = "air " + tag
    valid(what, model)
    ports_are_sound(what, model)
    terminals = model.by_type("IfcAirTerminal")
    for t in terminals:
        fresh = t.PredefinedType == "DIFFUSER"
        units = reached(t, before if fresh else after, "IfcUnitaryEquipment")
        own = len(units) == 1 and units[0].PredefinedType == "AIRHANDLER" and units[0].Name.split("/")[0] == t.Name.split("/")[0]
        own = own and units[0].Name.split("/")[1] == ("supply" if fresh else "extract")
        names = {s.Name for s in system.get_element_systems(t)}
        if not own or names != {"Supply air" if fresh else "Return air"}:
            check(f"{what}: {t.Name} reaches its own unit", False, str([u.Name for u in units]) + str(names))
            break
    else:
        check(f"{what}: {len(terminals)} terminals reach their own air handling unit", len(terminals) > 0)
    kinds = {s.Name: s.PredefinedType for s in model.by_type("IfcDistributionSystem")}
    check(what + ": two air systems", kinds == {"Supply air": "AIRCONDITIONING", "Return air": "AIRCONDITIONING"}, str(kinds))
    return len(terminals)


def sprinklers(edits=(), tag="plain"):
    model = ifcopenshell.open(build("sprinklers", edits, tag))
    what = "sprinklers " + tag
    valid(what, model)
    ports_are_sound(what, model)
    heads = model.by_type("IfcFireSuppressionTerminal")
    pumps = len(model.by_type("IfcPump"))
    group = model.by_type("IfcDistributionSystem")
    members = {e.id() for e in system.get_system_elements(group[0])} if len(group) == 1 else set()
    for h in heads:
        if len(reached(h, before, "IfcPump")) != pumps or len(reached(h, before, "IfcTank")) != 1 or h.id() not in members:
            check(f"{what}: {h.Name} reaches the pumps and the tank", False)
            break
    else:
        check(f"{what}: {len(heads)} heads reach both pumps and the tank", len(heads) > 0 and pumps == 2)
    check(what + ": one fire protection system", len(group) == 1 and group[0].PredefinedType == "FIREPROTECTION")
    return len(heads)


def pipes(edits=(), tag="plain"):
    model = ifcopenshell.open(build("../pipes", edits, tag))
    what = "pipes " + tag
    valid(what, model)
    ports_are_sound(what, model)
    fixtures = model.by_type("IfcSanitaryTerminal")
    ends = lambda e: {p.Name for p in reached(e, after, "IfcPipeSegment")}
    check(what + ": every fixture drains to the end of the pipe", len(fixtures) == 3 and all("waste/drain/legs/end" in ends(e) for e in fixtures))
    faces = model.by_type("IfcAirTerminal")
    check(what + ": every diffuser is fed by the unit", faces and all(len(reached(e, before, "IfcUnitaryEquipment")) == 1 for e in faces))
    # The first leg feeds a chain without gaps: each piece but the last feeds exactly one more of the run, and all are reached.
    run = [e for e in model.by_type("IfcFlowSegment") + model.by_type("IfcFlowFitting") if e.Name.startswith("waste/drain/")]
    first = next(e for e in run if e.Name.endswith("legs/start"))
    follow = reached(first, after, "IfcFlowSegment") + reached(first, after, "IfcFlowFitting")
    check(what + ": the drain is one chain", {e.Name for e in follow} == {e.Name for e in run}, str(len(follow)))
    return len(faces)


def refinery(edits=(), tag="plain"):
    model = ifcopenshell.open(build("refinery", edits, tag))
    what = "refinery " + tag
    valid(what, model)
    ports_are_sound(what, model)
    pumps = model.by_type("IfcPump")
    fed = [p for p in pumps if any(t.Name in ("tower/shell", "reflux/drum") for t in reached(p, before, "IfcTank"))]
    check(what + ": the column or the reflux drum feeds every pump", len(pumps) == 5 and len(fed) == 5, str(len(fed)))
    shell = next(t for t in model.by_type("IfcTank") if t.Name == "tower/shell")
    names = {e.Name for e in reached(shell, after, "IfcDistributionElement")}
    check(what + ": vapour condenses and returns to the column",
          {"condenser/levels/1/unit", "tower/reboiler"} <= names)
    loose = [e.Name for e in model.by_type("IfcPipeSegment") + model.by_type("IfcPipeFitting")
             if not system.get_ports(e) and "/services/" not in e.Name]
    check(what + ": no process pipe hangs loose", not loose, str(loose[:5]))


def status(e):
    for values in element.get_psets(e).values():
        if "Status" in values:
            return values["Status"][0]
    return None


def stages(model):
    schedules = model.by_type("IfcWorkSchedule")
    if len(schedules) != 1:
        return []
    tasks = list(sequence.get_work_schedule_tasks(schedules[0]))
    first = [t for t in tasks if not t.IsSuccessorFrom]
    if len(first) != 1:
        return []
    ordered = [first[0]]
    while ordered[-1].IsPredecessorTo:
        ordered.append(ordered[-1].IsPredecessorTo[0].RelatedProcess)
    return ordered if len(ordered) == len(tasks) else []


def statuses_follow_tasks(what, model, tasks):
    built = {o.id() for t in tasks for o in sequence.get_task_outputs(t)}
    gone = {o.id() for t in tasks for o in sequence.get_task_inputs(t)}
    wrong = []
    for e in model.by_type("IfcElement"):
        word = status(e)
        if word is None:
            continue
        expected = ("TEMPORARY" if e.id() in gone else "NEW") if e.id() in built else ("DEMOLISH" if e.id() in gone else "EXISTING")
        if word != expected:
            wrong.append(e.Name)
    check(what + ": every Status follows from the tasks", not wrong, str(wrong[:3]))


def library(storeys=4):
    edits = [("storeys = 4", f"storeys = {storeys}")] if storeys != 4 else []
    model = ifcopenshell.open(build("library", edits, f"storeys{storeys}"))
    what = f"library with {storeys} storeys"
    valid(what, model)
    tasks = stages(model)
    names = [t.Name for t in tasks]
    expected = ["Hoarding"] + [f"Reading house floor {i + 1}" for i in range(storeys)] + [
        "Reading house roof", "Books move", "Old library comes down", "Garden hall", "Square and garden", "Opening"]
    check(what + ": the stages are in order", names == expected, str(names))
    by = {t.Name: t for t in tasks}
    if names != expected:
        return
    outputs = lambda name: {o.Name for o in sequence.get_task_outputs(by[name])}
    inputs = lambda name: {o.Name for o in sequence.get_task_inputs(by[name])}
    solid = [e for e in model.by_type("IfcElement") if not e.is_a("IfcOpeningElement")]
    under = lambda prefix: {e.Name for e in solid if e.Name == prefix or e.Name.startswith(prefix + "/")}
    for i in range(storeys):
        check(f"{what}: floor {i + 1} builds its own storey", outputs(f"Reading house floor {i + 1}") == under(f"reading/floors/{i}") and under(f"reading/floors/{i}"))
    check(what + ": the hall is built whole", outputs("Garden hall") == under("hall"))
    check(what + ": the old library is taken down", inputs("Old library comes down") == {"old"} and not outputs("Old library comes down"))
    check(what + ": the hoarding comes and goes", outputs("Hoarding") == {"hoarding"} and "hoarding" in inputs("Square and garden"))
    check(what + ": moving the books builds nothing", not outputs("Books move") and not inputs("Books move") and not by["Books move"].IsMilestone)
    check(what + ": the opening is a milestone", by["Opening"].IsMilestone and by["Opening"].TaskTime.ScheduleFinish == "2028-09-01T00:00:00")
    check(what + ": durations and dates are kept", by["Hoarding"].TaskTime.ScheduleDuration == "P5D"
          and by["Hoarding"].TaskTime.ScheduleStart == "2027-03-01T00:00:00" and by["Garden hall"].TaskTime.ScheduleDuration == "P80D"
          and model.by_type("IfcWorkSchedule")[0].StartTime == "2027-03-01T00:00:00")
    words = {e.Name: status(e) for e in solid}
    check(what + ": statuses", words["hoarding"] == "TEMPORARY" and words["old"] == "DEMOLISH" and words["houses/0"] == "EXISTING"
          and words["hall/roof/garden"] == "NEW" and words["reading/floors/0/walls/south"] == "NEW")
    statuses_follow_tasks(what, model, tasks)


def renovation():
    model = ifcopenshell.open(build("renovation"))
    valid("renovation", model)
    tasks = stages(model)
    check("renovation: three stages in order", [t.Name for t in tasks] == ["Strip out", "Structure", "Fit out"])
    statuses_follow_tasks("renovation", model, tasks)
    words = {}
    for e in model.by_type("IfcElement"):
        if status(e):
            words.setdefault(status(e), set()).add(e.Name)
    top = lambda word: {n.split("/")[0] for n in words.get(word, ())}
    check("renovation: the annexe goes", top("DEMOLISH") == {"annex"}, str(top("DEMOLISH")))
    check("renovation: the props stand only for a while", top("TEMPORARY") == {"props"} and len(words["TEMPORARY"]) == 2)
    new = words.get("NEW", set())
    check("renovation: baths, balconies, dormer, uprights and the new front are new",
          {"ground/walls/front", "dormer/front", "uprights/0", "first/balcony/deck", "third/rooms/bath/tub"} <= new
          and all(n.split("/")[0] in ("dormer", "uprights") or "/balcony/" in n or "/rooms/bath/" in n or n.startswith("ground/walls/front") for n in new))
    check("renovation: the old fabric is existing", {"cellar/floor", "east", "ground/walls/back", "first/walls/front", "yard"} <= words.get("EXISTING", set()))
    survey = ifcopenshell.open(build("renovation", [("finished = true", "finished = false")], "survey"))
    check("renovation: the survey has no works and no Status",
          not survey.by_type("IfcTask") and not survey.by_type("IfcPropertyEnumeratedValue") and not survey.by_type("IfcWorkSchedule"))


def compare(old, new, identity="clinic"):
    run = subprocess.run([compiler, "compare", old, new, "--identity", identity], capture_output=True, text=True)
    assert run.returncode == 0, run.stderr
    lines = run.stdout.splitlines()
    rows = [line.split("\t") for line in lines if "\t" in line]
    return lines, {word: {r[1]: r for r in rows if r[0] == word} for word in ("added", "removed", "changed")}


def clinic():
    b = build("clinic")
    a = build("clinic", [('issue = "B"', 'issue = "A"')], "issue-a")
    old, new = ifcopenshell.open(a), ifcopenshell.open(b)
    valid("clinic A", old)
    valid("clinic B", new)
    note = new.by_type("IfcDocumentInformation")
    check("clinic: the file says which issue it is", len(note) == 1 and note[0].Revision == "B" and "Brick walls" in note[0].Description
          and note[0].LastRevisionTime == "2026-12-07T00:00:00" and new.by_type("IfcRelAssociatesDocument")[0].RelatedObjects[0].is_a("IfcProject"))
    check("clinic: the earlier issue says A", old.by_type("IfcDocumentInformation")[0].Revision == "A")
    lines, rows = compare(a, b)
    ids = lambda m: {p.GlobalId for p in m.by_type("IfcProduct")}
    check("clinic: compare names both issues", lines[0] == "revision A -> B", lines[0])
    check("clinic: added products are those only issue B has", set(rows["added"]) == ids(new) - ids(old) and len(rows["added"]) > 50)
    check("clinic: removed products are those only issue A has", set(rows["removed"]) == ids(old) - ids(new))
    wall = new.by_guid(next(g for g, r in rows["changed"].items() if r[3] == "clinic/0/exterior/south"))
    check("clinic: the thicker south wall is reported as a changed shape", "representation" in rows["changed"][wall.GlobalId][4])
    names = {r[3] for r in rows["added"].values()}
    check("clinic: the doors, windows and stair of issue B are added",
          {"clinic/0/exterior/west/entrance/fill", "clinic/0/exterior/south/0/fill", "clinic/0/stairs", "site"} <= names, str(sorted(names)[:5]))
    total = len(new.by_type("IfcProduct"))
    check("clinic: the summary adds up", lines[-1] == f"{len(rows['added'])} added, {len(rows['removed'])} removed, {len(rows['changed'])} changed, "
          f"{total - len(rows['added']) - len(rows['changed'])} unchanged", lines[-1])
    same, none = compare(b, b)
    check("clinic: an issue does not differ from itself", not any(none.values()) and same[-1].startswith("0 added, 0 removed, 0 changed"))
    files, again = compare(a, write("clinic", [], "plain"))
    check("clinic: an issued file compares like its program", {k: set(v) for k, v in again.items()} == {k: set(v) for k, v in rows.items()})


shutil.rmtree(scratch, ignore_errors=True)
try:
    office_openings()
    base = air()
    more = air([("stations = 3", "stations = 4")], "stations4")
    check("air: more stations give more terminals, all connected", more > base)
    base = sprinklers()
    fewer = sprinklers([("heads = 5", "heads = 3"), ("bays = 17", "bays = 9")], "smaller")
    check("sprinklers: fewer heads and bays give fewer heads, all connected", 0 < fewer < base)
    base = pipes()
    more = pipes([("heads = 3", "heads = 2"), ("fall = 0.02", "fall = 0.05"), ("\nbend = 300mm", "\nbend = 600mm")], "steeper")
    check("pipes: fewer heads leave fewer diffusers, all connected", 0 < more < base)
    refinery()
    refinery([("bays = 17", "bays = 20"), ("landings = 5", "landings = 4")], "longer")
    library()
    library(2)
    renovation()
    clinic()

    refused("sprinklers", [('"storage/header/legs/start")', '"storage/header/legs/9")')], "feed: nothing is called storage/header/legs/9")
    refused("sprinklers", [('feed("tank/shell"', 'feed("tank"')], "feed: tank is a group of 8 products. Name one, such as tank/base")
    refused("sprinklers", [('"storage/header/legs/start")', '"posts/0/0")')], "feed: posts/0/0 is an IfcColumn. Only ducts, pipes, cables")
    refused("sprinklers", [("(500mm, 100mm, axis)\n", "(500mm, 50mm, axis)\n")], "feed: plant/riser/legs/end stops 50 mm short of cross/legs/start")
    refused("sprinklers", [('feed("tank/shell", "pumps/*/suction/legs/start")', 'feed("pumps/*/set", "pumps/*/suction/legs/start")')], "One side of a connection is one product")
    refused("sprinklers", [('|> feed("tank/shell", "pumps/*/suction/legs/start")', '|> feed("tank/shell", "pumps/*/suction/legs/start") |> feed("tank/shell", "pumps/*/suction/legs/start")')], "already feeds")
    refused("air", [('|> feed("supply/main", "*/supply/*/*/control")', '|> feed("flow/legs/start", "supply/main")')], "is a pipe and east/supply/main is a duct")
    refused("air", [("hand * 575mm", "hand * 900mm")], "mm short of")
    refused("library", [('built: "hall"', 'built: "hal"')], 'stages: "Garden hall" builds hal, which names nothing')
    refused("library", [('built: "reading/roof"', 'built: "reading"')], "already builds")
    refused("library", [('removed: "old"', 'removed: "hall"')], 'stages: "Old library comes down" removes hall')
    refused("library", [('finish: "2028-09-01"', 'finish: "2028-13-01"')], "is a date as text")
    refused("library", [("|> stages(works)", "|> stages(works) |> stages(works)")], "a model has one list of stages")
    refused("clinic", [("revision(\n    issue,", 'revision(\n    "",')], "revision: the label is nonempty text")
    # A reference that holds with four storeys must not survive silently with two.
    stale = ('removed: "old"', 'removed: ["old", "reading/floors/3/posts"]')
    build("library", [stale], "stale")
    refused("library", [stale, ("storeys = 4", "storeys = 2")], "removes reading/floors/3/posts, which names nothing")
finally:
    shutil.rmtree(scratch, ignore_errors=True)
print(f"{count - len(failed)} of {count} passed")
sys.exit(1 if failed else 0)
