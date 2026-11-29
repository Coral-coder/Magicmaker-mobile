#!/usr/bin/env python3
"""Adds Core/BandFrameGenerator.swift + Core/BandGoldenFrames.swift to BOTH the MagicMaker and the
MagicMakerWatch targets (the Lab preview, VFD theme and the watch's MAGICBAND+ page all play the
band's exact frames). Idempotent; verifies with add_watch_target's parser.
    python3 add_band_frame_sources.py [project.pbxproj] [--check]"""
import hashlib, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from add_watch_target import parse, insert_in_list, add_to_section  # noqa: E402
from add_watch_scanner_sources import fileref_of, group_containing, sources_phase, verify as _unused  # noqa
PBX = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else \
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "MagicMaker.xcodeproj", "project.pbxproj")
NEW = ["BandFrameGenerator.swift", "BandGoldenFrames.swift"]
def ruid(k): return hashlib.md5(("MMBandFrames/" + k).encode()).hexdigest()[:24].upper()
def main():
    text = open(PBX, encoding="utf-8").read(); objs = parse(text)["objects"]
    if any(o.get("isa") == "PBXFileReference" and o.get("path") == NEW[0] for o in objs.values()):
        raise SystemExit("already added")
    ios, watch = sources_phase(objs, "MagicMaker"), sources_phase(objs, "MagicMakerWatch")
    core = group_containing(objs, fileref_of(objs, "BandEffectModel.swift"))
    orig = text; bdefs = []; fdefs = []
    for n in NEW:
        fr = ruid("fileref:" + n)
        fdefs.append('\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = %s; sourceTree = "<group>"; };\n' % (fr, n, n))
        text = insert_in_list(text, core, "children", "%s /* %s */" % (fr, n))
        for tgt, phase in (("ios", ios), ("watch", watch)):
            bf = ruid("buildfile:%s:%s" % (tgt, n))
            bdefs.append("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n" % (bf, n, fr, n))
            text = insert_in_list(text, phase, "files", "%s /* %s in Sources */" % (bf, n))
    text = add_to_section(text, "PBXBuildFile", "".join(bdefs))
    text = add_to_section(text, "PBXFileReference", "".join(fdefs))
    o2 = parse(text)["objects"]
    keys = {"fileRef","children","files","buildPhases","dependencies","target","targetProxy","containerPortal",
            "remoteGlobalIDString","buildConfigurationList","buildConfigurations","productReference","mainGroup","productRefGroup","targets"}
    for oid, o in o2.items():
        for k, v in o.items():
            if k in keys:
                for r in (v if isinstance(v, list) else [v]):
                    if r not in o2: raise SystemExit("%s.%s -> %s unresolved" % (oid, k, r))
    names = lambda ph: [o2[o2[b]["fileRef"]]["path"] for b in o2[ph]["files"]]
    for ph in (ios, watch):
        for n in NEW:
            if names(ph).count(n) != 1: raise SystemExit("%s count wrong in %s" % (n, ph))
    if not set(objs) <= set(o2): raise SystemExit("objects lost")
    if "--check" in sys.argv: print("check ok"); return
    open(PBX, "w", encoding="utf-8").write(text); print("added", NEW, "to MagicMaker + MagicMakerWatch")
main()
