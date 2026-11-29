#!/usr/bin/env python3
"""Adds the on-phone band firmware runner to the MagicMaker iPhone target: the CortexM interpreter,
the GBL loader and the runner (Core group) plus the Lab's BAND FIRMWARE panel (Views group).
Idempotent; verifies with add_watch_target's parser.
    python3 add_band_firmware_sources.py [project.pbxproj] [--check]"""
import hashlib, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from add_watch_target import parse, insert_in_list, add_to_section  # noqa: E402
from add_watch_scanner_sources import fileref_of, group_containing, sources_phase  # noqa: E402
PBX = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else \
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "MagicMaker.xcodeproj", "project.pbxproj")
CORE = ["CortexM.swift", "CortexMDecoder.swift", "CortexMExecute.swift", "CortexMMemory.swift",
        "CortexMSoftFloat.swift", "CortexMVFP.swift", "BandFirmwareImage.swift", "BandFirmwareRunner.swift"]
VIEWS = ["BandFirmwareCheckView.swift"]
def ruid(k): return hashlib.md5(("MMBandFirmwareSrc/" + k).encode()).hexdigest()[:24].upper()
def main():
    text = open(PBX, encoding="utf-8").read(); objs = parse(text)["objects"]
    if any(o.get("isa") == "PBXFileReference" and o.get("path") == CORE[0] for o in objs.values()):
        raise SystemExit("already added")
    ios = sources_phase(objs, "MagicMaker")
    core = group_containing(objs, fileref_of(objs, "BandEffectModel.swift"))
    views = group_containing(objs, fileref_of(objs, "BandPreviewView.swift"))
    bdefs = []; fdefs = []
    for grp, names in ((core, CORE), (views, VIEWS)):
        for n in names:
            fr = ruid("fileref:" + n); bf = ruid("buildfile:" + n)
            fdefs.append('\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = %s; sourceTree = "<group>"; };\n' % (fr, n, n))
            bdefs.append("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n" % (bf, n, fr, n))
            text = insert_in_list(text, grp, "children", "%s /* %s */" % (fr, n))
            text = insert_in_list(text, ios, "files", "%s /* %s in Sources */" % (bf, n))
    text = add_to_section(text, "PBXBuildFile", "".join(bdefs))
    text = add_to_section(text, "PBXFileReference", "".join(fdefs))
    o2 = parse(text)["objects"]
    names = [o2[o2[b]["fileRef"]]["path"] for b in o2[ios]["files"]]
    for n in CORE + VIEWS:
        if names.count(n) != 1: raise SystemExit("%s count wrong" % n)
    if not set(objs) <= set(o2): raise SystemExit("objects lost")
    if "--check" in sys.argv: print("check ok"); return
    open(PBX, "w", encoding="utf-8").write(text); print("added", len(CORE + VIEWS), "files to MagicMaker")
main()
