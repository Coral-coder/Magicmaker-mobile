#!/usr/bin/env python3
"""Adds Views/BandFaceView.swift (iPhone + watch), Core/PacketFilters.swift (iPhone) and
MagicMakerWatch/WatchAwakeSession.swift (watch). Idempotent.
    python3 add_band_face_sources.py [project.pbxproj] [--check]"""
import hashlib, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from add_watch_target import parse, insert_in_list, add_to_section  # noqa: E402
from add_watch_scanner_sources import fileref_of, group_containing, sources_phase  # noqa: E402
PBX = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else \
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "MagicMaker.xcodeproj", "project.pbxproj")
def ruid(k): return hashlib.md5(("MMBandFace/" + k).encode()).hexdigest()[:24].upper()
def main():
    text = open(PBX, encoding="utf-8").read(); objs = parse(text)["objects"]
    if any(o.get("isa") == "PBXFileReference" and o.get("path") == "BandFaceView.swift" for o in objs.values()):
        raise SystemExit("already added")
    ios, watch = sources_phase(objs, "MagicMaker"), sources_phase(objs, "MagicMakerWatch")
    views = group_containing(objs, fileref_of(objs, "BandPreviewView.swift"))
    core = group_containing(objs, fileref_of(objs, "BandEffectModel.swift"))
    wgrp = group_containing(objs, fileref_of(objs, "WatchBandScanner.swift"))
    plan = [("BandFaceView.swift", views, [("ios", ios), ("watch", watch)]),
            ("PacketFilters.swift", core, [("ios", ios)]),
            ("WatchAwakeSession.swift", wgrp, [("watch", watch)])]
    bdefs = []; fdefs = []
    for n, grp, phases in plan:
        fr = ruid("fileref:" + n)
        fdefs.append('\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = %s; sourceTree = "<group>"; };\n' % (fr, n, n))
        text = insert_in_list(text, grp, "children", "%s /* %s */" % (fr, n))
        for tag, ph in phases:
            bf = ruid("buildfile:%s:%s" % (tag, n))
            bdefs.append("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n" % (bf, n, fr, n))
            text = insert_in_list(text, ph, "files", "%s /* %s in Sources */" % (bf, n))
    text = add_to_section(text, "PBXBuildFile", "".join(bdefs))
    text = add_to_section(text, "PBXFileReference", "".join(fdefs))
    o2 = parse(text)["objects"]
    names = lambda ph: [o2[o2[b]["fileRef"]]["path"] for b in o2[ph]["files"]]
    for n, _, phases in plan:
        for _, ph in phases:
            if names(ph).count(n) != 1: raise SystemExit("%s count wrong" % n)
    if not set(objs) <= set(o2): raise SystemExit("objects lost")
    if "--check" in sys.argv: print("check ok"); return
    open(PBX, "w", encoding="utf-8").write(text); print("added BandFaceView, PacketFilters, WatchAwakeSession")
main()
