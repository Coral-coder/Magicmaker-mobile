#!/usr/bin/env python3
"""Bundles the MagicBand+ firmware (repo firmware/61.gbl, referenced in place from SOURCE_ROOT) into
the MagicMaker iPhone target's Resources, for the on-phone band firmware runner. Idempotent.
    python3 add_band_firmware_resource.py [project.pbxproj] [--check]"""
import hashlib, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from add_watch_target import parse, insert_in_list, add_to_section  # noqa: E402
PBX = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else \
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "MagicMaker.xcodeproj", "project.pbxproj")
def ruid(k): return hashlib.md5(("MMBandFirmware/" + k).encode()).hexdigest()[:24].upper()
def main():
    text = open(PBX, encoding="utf-8").read(); objs = parse(text)["objects"]
    if any(o.get("isa") == "PBXFileReference" and o.get("name") == "61.gbl" for o in objs.values()):
        raise SystemExit("already added")
    group = next(k for k, o in objs.items() if o.get("isa") == "PBXGroup" and o.get("path") == "Firmware")
    phase = next(k for k, o in objs.items() if o.get("isa") == "PBXResourcesBuildPhase"
                 and any("magicmaker-esp32-app.bin" in objs[objs[f]["fileRef"]].get("path", "") for f in o["files"]))
    fr, bf = ruid("fileref"), ruid("buildfile")
    text = add_to_section(text, "PBXFileReference",
        '\t\t%s /* 61.gbl */ = {isa = PBXFileReference; lastKnownFileType = file; name = 61.gbl; path = ../firmware/61.gbl; sourceTree = SOURCE_ROOT; };\n' % fr)
    text = add_to_section(text, "PBXBuildFile",
        "\t\t%s /* 61.gbl in Resources */ = {isa = PBXBuildFile; fileRef = %s /* 61.gbl */; };\n" % (bf, fr))
    text = insert_in_list(text, group, "children", "%s /* 61.gbl */" % fr)
    text = insert_in_list(text, phase, "files", "%s /* 61.gbl in Resources */" % bf)
    o2 = parse(text)["objects"]
    assert fr in o2 and bf in o2 and bf in o2[phase]["files"] and fr in o2[group]["children"]
    if not set(objs) <= set(o2): raise SystemExit("objects lost")
    if "--check" in sys.argv: print("check ok"); return
    open(PBX, "w", encoding="utf-8").write(text); print("added firmware/61.gbl to MagicMaker Resources")
main()
