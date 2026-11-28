#!/usr/bin/env python3
"""Wires the MAGICBAND+ render sources into the MagicMakerWatch target in project.pbxproj.

The watch's MAGICBAND+ page decodes and animates the iPhone's last-sent packet with the very same
code the iPhone uses, so these files are compiled into BOTH targets:

  shared, reusing the existing iPhone fileRef (added to the watch Sources phase only):
    Core/HexUtils.swift, Core/DisneyTlv.swift, Core/BandEffectModel.swift
  new files (added to the iPhone Sources phase and the watch Sources phase):
    Views/BandLedAnimation.swift, Views/StarlightPalette.swift

It also removes the two files the old stored-slot emulator used (deleted from disk):
    MagicMakerWatch/Animagictotl.swift, MagicMakerWatch/MagicBandSamples.swift

Idempotent: it refuses to run twice (detects BandLedAnimation.swift already in the watch Sources).
Run after add_watch_target.py (which creates the watch target). Verifies with the same OpenStep
parser add_watch_target.py uses, then writes back.

    python3 add_watch_render_sources.py [path/to/project.pbxproj] [--check]
"""
import hashlib
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from add_watch_target import parse, insert_in_list, add_to_section, uid  # noqa: E402

PBX = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else \
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "MagicMaker.xcodeproj", "project.pbxproj")
CHECK_ONLY = "--check" in sys.argv

# Existing iPhone Core files to also compile into the watch (reuse their fileRef).
SHARED_EXISTING = ["HexUtils.swift", "DisneyTlv.swift", "BandEffectModel.swift"]
# New files (in the Views group) compiled into BOTH targets.
NEW_FILES = ["BandLedAnimation.swift", "StarlightPalette.swift"]
# Watch-only files the old stored-slot emulator used; now deleted.
REMOVE_WATCH = ["Animagictotl.swift", "MagicBandSamples.swift"]
# A file whose group is the Views group (so new files join the right group).
GROUP_ANCHOR = "BandPreviewView.swift"


def ruid(key):
    """A distinct id for this script's objects (never collides with add_watch_target's)."""
    return hashlib.md5(("MMWatchRender/" + key).encode()).hexdigest()[:24].upper()


def fileref_of(objs, path):
    hits = [k for k, o in objs.items() if o.get("isa") == "PBXFileReference" and o.get("path") == path]
    if len(hits) != 1:
        raise SystemExit("expected exactly one fileRef for %s, found %d" % (path, len(hits)))
    return hits[0]


def group_containing(objs, fileref):
    hits = [k for k, o in objs.items()
            if o.get("isa") in ("PBXGroup", "PBXVariantGroup") and fileref in o.get("children", [])]
    if len(hits) != 1:
        raise SystemExit("expected one group for anchor, found %d" % len(hits))
    return hits[0]


def sources_phase(objs, target_name):
    tgt = next((o for o in objs.values()
                if o.get("isa") == "PBXNativeTarget" and o.get("name") == target_name), None)
    if not tgt:
        raise SystemExit("target %s not found" % target_name)
    for k in tgt["buildPhases"]:
        if objs[k]["isa"] == "PBXSourcesBuildPhase":
            return k
    raise SystemExit("no Sources phase for %s" % target_name)


def drop_lines_with(text, needle):
    """Remove every full line that contains `needle` (one of this id's entries)."""
    return "".join(l for l in text.splitlines(keepends=True) if needle not in l)


def main():
    with open(PBX, "r", encoding="utf-8") as f:
        original = f.read()
    objs = parse(original)["objects"]

    watch_src = sources_phase(objs, "MagicMakerWatch")
    ios_src = sources_phase(objs, "MagicMaker")
    views_group = group_containing(objs, fileref_of(objs, GROUP_ANCHOR))

    # Idempotency: already wired?
    if any(o.get("isa") == "PBXFileReference" and o.get("path") == "BandLedAnimation.swift"
           for o in objs.values()):
        raise SystemExit("BandLedAnimation.swift already in the project; nothing to do")

    text = original

    # ---- remove the old stored-slot emulator files (WATCH copies only) -------------------------
    # The project disambiguates the iPhone Core/ copies as "... (App)"; those stay (they are in the
    # parity module). Target only the build files in the WATCH Sources phase whose fileRef path is
    # one of REMOVE_WATCH, and their fileRefs (the MagicMakerWatch group copies).
    removed_ids = set()
    for bf in list(objs[watch_src]["files"]):
        fr = objs[bf]["fileRef"]
        if objs[fr].get("path") in REMOVE_WATCH:
            removed_ids.add(bf)
            removed_ids.add(fr)
    got = {objs[i].get("path") for i in removed_ids if objs[i].get("isa") == "PBXFileReference"}
    if got != set(REMOVE_WATCH):
        raise SystemExit("watch Sources copies to remove = %s, expected %s" % (got, set(REMOVE_WATCH)))
    for bf in [i for i in removed_ids if objs[i].get("isa") == "PBXBuildFile"]:
        text = drop_lines_with(text, bf)     # build-file def + its Sources entry
    for fr in [i for i in removed_ids if objs[i].get("isa") == "PBXFileReference"]:
        text = drop_lines_with(text, fr)     # fileRef def + its watch-group child entry

    # ---- shared existing Core files: add a watch build file referencing the existing fileRef ---
    build_defs = []
    for name in SHARED_EXISTING:
        fref = fileref_of(objs, name)
        bf = ruid("buildfile:watch:" + name)
        build_defs.append("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n"
                          % (bf, name, fref, name))
        text = insert_in_list(text, watch_src, "files", "%s /* %s in Sources */" % (bf, name))

    # ---- new files: fileRef (Views group) + iPhone build file + watch build file --------------
    fileref_defs = []
    for name in NEW_FILES:
        fref = ruid("fileref:" + name)
        fileref_defs.append('\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = %s; sourceTree = "<group>"; };\n'
                            % (fref, name, name))
        text = insert_in_list(text, views_group, "children", "%s /* %s */" % (fref, name))
        bf_ios = ruid("buildfile:ios:" + name)
        bf_watch = ruid("buildfile:watch:" + name)
        build_defs.append("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n"
                          % (bf_ios, name, fref, name))
        build_defs.append("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n"
                          % (bf_watch, name, fref, name))
        text = insert_in_list(text, ios_src, "files", "%s /* %s in Sources */" % (bf_ios, name))
        text = insert_in_list(text, watch_src, "files", "%s /* %s in Sources */" % (bf_watch, name))

    text = add_to_section(text, "PBXBuildFile", "".join(build_defs))
    text = add_to_section(text, "PBXFileReference", "".join(fileref_defs))

    verify(original, text, watch_src, ios_src, removed_ids)

    if CHECK_ONLY:
        print("check only: verified, nothing written")
        return
    with open(PBX, "r", encoding="utf-8") as f:
        if f.read() != original:
            raise SystemExit("project.pbxproj changed while this ran; run again")
    tmp = PBX + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, PBX)
    print("wired MAGICBAND+ render sources into MagicMakerWatch")


REF_KEYS = {"fileRef", "children", "files", "buildPhases", "dependencies", "target", "targetProxy",
            "containerPortal", "remoteGlobalIDString", "buildConfigurationList", "buildConfigurations",
            "productReference", "mainGroup", "productRefGroup", "targets"}


def verify(original, text, watch_src, ios_src, removed_ids):
    objs = parse(text)["objects"]
    old = parse(original)["objects"]
    # Every reference resolves.
    for oid, o in objs.items():
        for k, v in o.items():
            if k in REF_KEYS:
                for r in (v if isinstance(v, list) else [v]):
                    if r not in objs:
                        raise SystemExit("%s.%s -> %s does not resolve" % (oid, k, r))
    # Each file reference in exactly one group.
    owner = {}
    for oid, o in objs.items():
        if o.get("isa") in ("PBXGroup", "PBXVariantGroup"):
            for c in o["children"]:
                owner.setdefault(c, []).append(oid)
    for oid, o in objs.items():
        if o.get("isa") == "PBXFileReference" and len(owner.get(oid, [])) != 1:
            raise SystemExit("file %s (%s) is in %d groups" % (oid, o.get("path"), len(owner.get(oid, []))))
    # No file twice in one phase; every build file in exactly one phase.
    phase_of = {}
    for oid, o in objs.items():
        if "files" in o and o.get("isa", "").endswith("BuildPhase"):
            seen = set()
            for bf in o["files"]:
                phase_of.setdefault(bf, []).append(oid)
                fr = objs[bf]["fileRef"]
                if fr in seen:
                    raise SystemExit("%s twice in phase %s" % (fr, oid))
                seen.add(fr)
    for oid, o in objs.items():
        if o.get("isa") == "PBXBuildFile" and len(phase_of.get(oid, [])) != 1:
            raise SystemExit("build file %s is in %d phases" % (oid, len(phase_of.get(oid, []))))

    def names(phase):
        return sorted(objs[objs[bf]["fileRef"]]["path"] for bf in objs[phase]["files"])
    w = names(watch_src)
    for name in SHARED_EXISTING + NEW_FILES:
        if w.count(name) != 1:
            raise SystemExit("watch Sources has %s %d times" % (name, w.count(name)))
    for name in REMOVE_WATCH:
        if name in w:
            raise SystemExit("watch Sources still has removed file %s" % name)
    # The removed watch fileRefs/build files are gone (the iPhone Core/ "(App)" copies, which share
    # the basename and stay in the parity module, are intentionally not checked here).
    for rid in removed_ids:
        if rid in objs:
            raise SystemExit("removed watch object %s still present" % rid)
    i = names(ios_src)
    for name in NEW_FILES:
        if i.count(name) != 1:
            raise SystemExit("iPhone Sources has %s %d times" % (name, i.count(name)))
    for name in SHARED_EXISTING:
        if i.count(name) != 1:
            raise SystemExit("iPhone Sources has shared %s %d times (should stay 1)" % (name, i.count(name)))
    # Only the watch copies were removed; nothing else lost.
    if (set(old) - set(objs)) != set(removed_ids):
        raise SystemExit("unexpected object removals: %s" % ((set(old) - set(objs)) ^ set(removed_ids)))
    print("verified: watch Sources +%d, iPhone Sources +%d, removed %d, every reference resolves"
          % (len(SHARED_EXISTING) + len(NEW_FILES), len(NEW_FILES), len(REMOVE_WATCH)))


if __name__ == "__main__":
    main()
