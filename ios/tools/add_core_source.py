#!/usr/bin/env python3
"""Adds Swift files to the MagicMaker (iPhone) target. Idempotent. A plain name goes in Core/, a
name written Views/Name.swift goes in Views/ and one written VFD/Name.swift goes in VFD/.
    python3 ios/tools/add_core_source.py BandComposer.swift Views/LabComposerPanel.swift VFD/VFDImagineScreen.swift"""
import hashlib, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from add_watch_target import parse, insert_in_list, add_to_section  # noqa: E402
from add_watch_scanner_sources import fileref_of, group_containing, sources_phase  # noqa: E402
PBX = os.path.join(HERE, "..", "MagicMaker.xcodeproj", "project.pbxproj")
def ruid(k): return hashlib.md5(("MMCore/" + k).encode()).hexdigest()[:24].upper()
text = open(PBX, encoding="utf-8").read()
for arg in sys.argv[1:]:
    views = arg.startswith("Views/")
    vfd = arg.startswith("VFD/")
    name = arg.split("/")[-1]
    objs = parse(text)["objects"]
    if any(o.get("isa") == "PBXFileReference" and o.get("path") == name for o in objs.values()):
        print("already added", name); continue
    ios = sources_phase(objs, "MagicMaker")
    core = group_containing(objs, fileref_of(objs, "VFDTxScreen.swift" if vfd else "BandPreviewView.swift" if views else "BandEffectModel.swift"))
    fr, bf = ruid("fr:" + name), ruid("bf:" + name)
    text = add_to_section(text, "PBXFileReference", '\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = %s; sourceTree = "<group>"; };\n' % (fr, name, name))
    text = add_to_section(text, "PBXBuildFile", "\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n" % (bf, name, fr, name))
    text = insert_in_list(text, core, "children", "%s /* %s */" % (fr, name))
    text = insert_in_list(text, ios, "files", "%s /* %s in Sources */" % (bf, name))
    o2 = parse(text)["objects"]
    assert fr in o2 and bf in o2[ios]["files"], name
    print("added", name)
open(PBX, "w", encoding="utf-8").write(text)
