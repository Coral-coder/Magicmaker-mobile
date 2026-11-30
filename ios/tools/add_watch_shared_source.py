#!/usr/bin/env python3
"""Also compiles an existing iPhone source file into the MagicMakerWatch target (reusing its
fileRef). Idempotent.
    python3 ios/tools/add_watch_shared_source.py BandFaceRender.swift"""
import hashlib, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from add_watch_target import parse, insert_in_list, add_to_section  # noqa: E402
from add_watch_scanner_sources import fileref_of, sources_phase  # noqa: E402
PBX = os.path.join(HERE, "..", "MagicMaker.xcodeproj", "project.pbxproj")
def ruid(k): return hashlib.md5(("MMWatchShared/" + k).encode()).hexdigest()[:24].upper()
text = open(PBX, encoding="utf-8").read()
for name in sys.argv[1:]:
    objs = parse(text)["objects"]
    fr = fileref_of(objs, name)
    watch = sources_phase(objs, "MagicMakerWatch")
    already = [f for f in objs[watch]["files"] if objs.get(f, {}).get("fileRef") == fr]
    if already:
        print("already in the watch target", name); continue
    bf = ruid("bf:" + name)
    text = add_to_section(text, "PBXBuildFile", "\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n" % (bf, name, fr, name))
    text = insert_in_list(text, watch, "files", "%s /* %s in Sources */" % (bf, name))
    o2 = parse(text)["objects"]
    assert bf in o2[watch]["files"], name
    print("added to the watch target", name)
open(PBX, "w", encoding="utf-8").write(text)
