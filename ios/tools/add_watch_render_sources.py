#!/usr/bin/env python3
"""Wires the MAGICBAND+ render sources into the MagicMakerWatch target in project.pbxproj.

The watch's MAGICBAND+ page animates the iPhone's last-sent packet. The iPhone decodes it with the
full Core decoder (BandEffectModel.from, which drags in HexUtils/DisneyTlv/Starlight*) and ships the
resulting BandEffectModel; the watch only needs the pure value type and the renderer. So the files
shared into the WATCH target are deliberately minimal:

  shared, reusing the existing iPhone fileRef (added to the watch Sources phase only):
    Core/BandEffectModel.swift          (pure value type; the parser lives in BandEffectModelDecode.swift)
  new files added to BOTH targets (Views group):
    Views/BandLedAnimation.swift, Views/StarlightPalette.swift
  new file added to the iPhone target only (Core group):
    Core/BandEffectModelDecode.swift    (the decoder; kept OFF the watch)

It also removes the two files the old stored-slot emulator used (deleted from disk):
    MagicMakerWatch/Animagictotl.swift, MagicMakerWatch/MagicBandSamples.swift

Idempotent: refuses to run twice (detects BandLedAnimation.swift already present). Run after
add_watch_target.py. Verifies with the same OpenStep parser, then writes back.

    python3 add_watch_render_sources.py [path/to/project.pbxproj] [--check]
"""
import hashlib
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from add_watch_target import parse, insert_in_list, add_to_section  # noqa: E402

PBX = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else \
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "MagicMaker.xcodeproj", "project.pbxproj")
CHECK_ONLY = "--check" in sys.argv

# Existing iPhone file to also compile into the watch (reuse its fileRef, watch Sources only).
SHARED_EXISTING = ["BandEffectModel.swift"]
# New files compiled into BOTH targets (live in the Views group).
NEW_SHARED = ["BandLedAnimation.swift", "StarlightPalette.swift"]
# New file compiled into the iPhone target ONLY (lives in the Core group).
NEW_IOS_ONLY = ["BandEffectModelDecode.swift"]
# Watch-only files the old stored-slot emulator used; now deleted.
REMOVE_WATCH = ["Animagictotl.swift", "MagicBandSamples.swift"]
# Anchors whose group the new files join.
VIEWS_ANCHOR = "BandPreviewView.swift"
CORE_ANCHOR = "BandEffectModel.swift"


def ruid(key):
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
    return "".join(l for l in text.splitlines(keepends=True) if needle not in l)


def main():
    with open(PBX, "r", encoding="utf-8") as f:
        original = f.read()
    objs = parse(original)["objects"]

    watch_src = sources_phase(objs, "MagicMakerWatch")
    ios_src = sources_phase(objs, "MagicMaker")
    views_group = group_containing(objs, fileref_of(objs, VIEWS_ANCHOR))
    core_group = group_containing(objs, fileref_of(objs, CORE_ANCHOR))

    if any(o.get("isa") == "PBXFileReference" and o.get("path") == "BandLedAnimation.swift"
           for o in objs.values()):
        raise SystemExit("BandLedAnimation.swift already in the project; nothing to do")

    text = original

    # ---- remove the old stored-slot emulator files (WATCH copies only) -------------------------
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
        text = drop_lines_with(text, bf)
    for fr in [i for i in removed_ids if objs[i].get("isa") == "PBXFileReference"]:
        text = drop_lines_with(text, fr)

    build_defs = []
    fileref_defs = []

    # ---- shared existing file: a watch build file referencing the existing fileRef -------------
    for name in SHARED_EXISTING:
        fref = fileref_of(objs, name)
        bf = ruid("buildfile:watch:" + name)
        build_defs.append("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n"
                          % (bf, name, fref, name))
        text = insert_in_list(text, watch_src, "files", "%s /* %s in Sources */" % (bf, name))

    # ---- new shared files: fileRef (Views group) + iPhone build file + watch build file --------
    for name in NEW_SHARED:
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

    # ---- new iPhone-only files: fileRef (Core group) + iPhone build file ------------------------
    for name in NEW_IOS_ONLY:
        fref = ruid("fileref:" + name)
        fileref_defs.append('\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = %s; sourceTree = "<group>"; };\n'
                            % (fref, name, name))
        text = insert_in_list(text, core_group, "children", "%s /* %s */" % (fref, name))
        bf_ios = ruid("buildfile:ios:" + name)
        build_defs.append("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n"
                          % (bf_ios, name, fref, name))
        text = insert_in_list(text, ios_src, "files", "%s /* %s in Sources */" % (bf_ios, name))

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
    for oid, o in objs.items():
        for k, v in o.items():
            if k in REF_KEYS:
                for r in (v if isinstance(v, list) else [v]):
                    if r not in objs:
                        raise SystemExit("%s.%s -> %s does not resolve" % (oid, k, r))
    owner = {}
    for oid, o in objs.items():
        if o.get("isa") in ("PBXGroup", "PBXVariantGroup"):
            for c in o["children"]:
                owner.setdefault(c, []).append(oid)
    for oid, o in objs.items():
        if o.get("isa") == "PBXFileReference" and len(owner.get(oid, [])) != 1:
            raise SystemExit("file %s (%s) is in %d groups" % (oid, o.get("path"), len(owner.get(oid, []))))
    for oid, o in objs.items():
        if "files" in o and o.get("isa", "").endswith("BuildPhase"):
            seen = set()
            for bf in o["files"]:
                fr = objs[bf]["fileRef"]
                if fr in seen:
                    raise SystemExit("%s twice in phase %s" % (fr, oid))
                seen.add(fr)

    def names(phase):
        return sorted(objs[objs[bf]["fileRef"]]["path"] for bf in objs[phase]["files"])
    w = names(watch_src)
    for name in SHARED_EXISTING + NEW_SHARED:
        if w.count(name) != 1:
            raise SystemExit("watch Sources has %s %d times (want 1)" % (name, w.count(name)))
    for name in NEW_IOS_ONLY + REMOVE_WATCH + ["HexUtils.swift", "DisneyTlv.swift"]:
        if name in w:
            raise SystemExit("watch Sources must NOT contain %s" % name)
    i = names(ios_src)
    for name in NEW_SHARED + NEW_IOS_ONLY:
        if i.count(name) != 1:
            raise SystemExit("iPhone Sources has %s %d times (want 1)" % (name, i.count(name)))
    for rid in removed_ids:
        if rid in objs:
            raise SystemExit("removed watch object %s still present" % rid)
    if (set(old) - set(objs)) != set(removed_ids):
        raise SystemExit("unexpected object removals: %s" % ((set(old) - set(objs)) ^ set(removed_ids)))
    print("verified: watch Sources +%d (struct+renderer, no decoder), iPhone Sources +%d, removed %d"
          % (len(SHARED_EXISTING) + len(NEW_SHARED), len(NEW_SHARED) + len(NEW_IOS_ONLY), len(REMOVE_WATCH)))


if __name__ == "__main__":
    main()
