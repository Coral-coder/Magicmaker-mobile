#!/usr/bin/env python3
"""Wires the watch-side BLE scanner + the on-device decoder into the MagicMakerWatch target.

The MAGICBAND+ page scans for Disney effect broadcasts on the watch's own radio and decodes them
on-device, so the full decoder closure (computed from BandEffectModel.from) compiles into the watch:

  shared, reusing the existing iPhone fileRef (added to the watch Sources phase only):
    Core/HexUtils.swift, Core/DisneyTlv.swift, Core/MagicClassifier.swift, Core/MagicModels.swift,
    Core/PacketBuilder.swift, Core/PresetCatalog.swift, Core/StarlightColors.swift,
    Core/StarlightSerial.swift, Core/BandEffectModelDecode.swift
  new watch-only file (MagicMakerWatch group, watch Sources only):
    MagicMakerWatch/WatchBandScanner.swift

(BandEffectModel.swift / BandLedAnimation.swift / StarlightPalette.swift are already on the watch
from add_watch_render_sources.py.) Idempotent: refuses if WatchBandScanner.swift is already present.

    python3 add_watch_scanner_sources.py [path/to/project.pbxproj] [--check]
"""
import hashlib
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from add_watch_target import parse, insert_in_list, add_to_section  # noqa: E402

PBX = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else \
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "MagicMaker.xcodeproj", "project.pbxproj")
CHECK_ONLY = "--check" in sys.argv

SHARED_EXISTING = ["HexUtils.swift", "DisneyTlv.swift", "MagicClassifier.swift", "MagicModels.swift",
                   "PacketBuilder.swift", "PresetCatalog.swift", "StarlightColors.swift",
                   "StarlightSerial.swift", "BandEffectModelDecode.swift"]
NEW_WATCH_ONLY = ["WatchBandScanner.swift"]
WATCH_GROUP_ANCHOR = "MagicMakerWatchApp.swift"


def ruid(key):
    return hashlib.md5(("MMWatchScanner/" + key).encode()).hexdigest()[:24].upper()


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


def main():
    with open(PBX, "r", encoding="utf-8") as f:
        original = f.read()
    objs = parse(original)["objects"]
    watch_src = sources_phase(objs, "MagicMakerWatch")
    watch_group = group_containing(objs, fileref_of(objs, WATCH_GROUP_ANCHOR))

    if any(o.get("isa") == "PBXFileReference" and o.get("path") == "WatchBandScanner.swift"
           for o in objs.values()):
        raise SystemExit("WatchBandScanner.swift already in the project; nothing to do")

    text = original
    build_defs = []
    fileref_defs = []

    for name in SHARED_EXISTING:
        fref = fileref_of(objs, name)
        bf = ruid("buildfile:watch:" + name)
        build_defs.append("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n"
                          % (bf, name, fref, name))
        text = insert_in_list(text, watch_src, "files", "%s /* %s in Sources */" % (bf, name))

    for name in NEW_WATCH_ONLY:
        fref = ruid("fileref:" + name)
        fileref_defs.append('\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = %s; sourceTree = "<group>"; };\n'
                            % (fref, name, name))
        text = insert_in_list(text, watch_group, "children", "%s /* %s */" % (fref, name))
        bf = ruid("buildfile:watch:" + name)
        build_defs.append("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n"
                          % (bf, name, fref, name))
        text = insert_in_list(text, watch_src, "files", "%s /* %s in Sources */" % (bf, name))

    text = add_to_section(text, "PBXBuildFile", "".join(build_defs))
    text = add_to_section(text, "PBXFileReference", "".join(fileref_defs))

    verify(original, text, watch_src)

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
    print("wired watch scanner + decoder into MagicMakerWatch")


REF_KEYS = {"fileRef", "children", "files", "buildPhases", "dependencies", "target", "targetProxy",
            "containerPortal", "remoteGlobalIDString", "buildConfigurationList", "buildConfigurations",
            "productReference", "mainGroup", "productRefGroup", "targets"}


def verify(original, text, watch_src):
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
    for name in SHARED_EXISTING + NEW_WATCH_ONLY:
        if w.count(name) != 1:
            raise SystemExit("watch Sources has %s %d times (want 1)" % (name, w.count(name)))
    if set(objs) - set(old) == set() or not set(old) <= set(objs):
        raise SystemExit("objects lost or none added")
    print("verified: watch Sources +%d (decoder closure + scanner), every reference resolves"
          % (len(SHARED_EXISTING) + len(NEW_WATCH_ONLY)))


if __name__ == "__main__":
    main()
