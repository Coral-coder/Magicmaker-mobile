#!/usr/bin/env python3
"""Removes the orphaned canned-slot emulator sources from project.pbxproj.

The MagicBand+ emulator renders exactly the last-sent packet, so the old stored-slot machinery is
dead code on the iPhone side:

    Views/BandFaceAnimatorView.swift   ("PLAYS MAP SLOT ..." representative animator)
    Core/BandFaceSequence.swift        (closest-shaped real-capture selector)
    Core/Animagictotl.swift            (animagictotl decoder + RGB8, only used by the above)
    Core/MagicBandSamples.swift        (bundled base64 MAP_ALICE slots)

For each file it drops the PBXFileReference, every PBXBuildFile pointing at it, its group child
entry and its Sources-phase entries. Verifies with the OpenStep parser from add_watch_target.py
that the result parses, that nothing still names a removed id, and that nothing else changed.

    python3 remove_canned_slot_sources.py [path/to/project.pbxproj] [--check]
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from add_watch_target import parse  # noqa: E402

PBX = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else \
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "MagicMaker.xcodeproj", "project.pbxproj")
CHECK_ONLY = "--check" in sys.argv

REMOVE = ["BandFaceAnimatorView.swift", "BandFaceSequence.swift", "Animagictotl.swift", "MagicBandSamples.swift"]


def main():
    original = open(PBX, encoding="utf-8").read()
    objs = parse(original)["objects"]

    filerefs = {k: o["path"] for k, o in objs.items()
                if o.get("isa") == "PBXFileReference" and o.get("path") in REMOVE}
    if sorted(filerefs.values()) != sorted(REMOVE):
        raise SystemExit("expected one fileRef per file, found %s (already removed?)" % sorted(filerefs.values()))
    buildfiles = {k for k, o in objs.items() if o.get("isa") == "PBXBuildFile" and o.get("fileRef") in filerefs}
    if len(buildfiles) != len(REMOVE):
        raise SystemExit("expected %d build files, found %d" % (len(REMOVE), len(buildfiles)))
    removed = set(filerefs) | buildfiles

    # Every line naming a removed id is either its one-line object definition or a list entry
    # (group child / Sources phase); none of these ids appear inside multi-line blocks otherwise.
    kept, dropped = [], []
    for line in original.splitlines(keepends=True):
        (dropped if any(oid in line for oid in removed) else kept).append(line)
    text = "".join(kept)

    verify(original, text, removed, dropped)
    if CHECK_ONLY:
        print("check ok: would remove %d lines" % len(dropped))
        return
    open(PBX, "w", encoding="utf-8").write(text)
    print("removed %d files (%d lines) from %s" % (len(REMOVE), len(dropped), PBX))


def verify(original, text, removed, dropped):
    before = parse(original)["objects"]
    after = parse(text)["objects"]
    if set(before) - set(after) != removed or set(after) - set(before):
        raise SystemExit("object set changed unexpectedly")
    if any(oid in text for oid in removed):
        raise SystemExit("a removed id is still referenced")
    if any(name in text for name in REMOVE):
        raise SystemExit("a removed file name is still mentioned")
    # 4 fileRef defs + 4 buildFile defs + 4 group children + Sources entries (one per build file).
    if len(dropped) != 4 * len(REMOVE):
        raise SystemExit("dropped %d lines, expected %d:\n%s" % (len(dropped), 4 * len(REMOVE), "".join(dropped)))
    for k, o in after.items():
        if o.get("isa") in ("PBXGroup", "PBXSourcesBuildPhase"):
            for child in o.get("children", []) + o.get("files", []):
                if child not in after:
                    raise SystemExit("%s lists missing object %s" % (k, child))


if __name__ == "__main__":
    main()
