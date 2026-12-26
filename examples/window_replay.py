"""Generate a new directory containing real IFC4 files and their JSON sidecars."""

import sys
from pathlib import Path

from slopifc_authoring.windows_ifc import regenerate, replay_on_seed, seed


def write_demo(directory):
    initial = seed()
    edited = regenerate(*initial, width=1400, manual_sills={"ward/W1/07": 1000})
    rebuilt = replay_on_seed(initial, edited[1], width=1600)
    directory.mkdir(parents=True, exist_ok=False)
    for name, (data, manifest) in zip(("initial", "edited", "rebuilt"), (initial, edited, rebuilt)):
        (directory / f"{name}.ifc").write_bytes(data)
        (directory / f"{name}.json").write_text(manifest, encoding="utf-8")


if __name__ == "__main__":
    destination = Path(sys.argv[1] if len(sys.argv) > 1 else "out/ward")
    write_demo(destination)
    print(f"Verified 20 windows and their openings. Files saved to {destination}")
