#!/usr/bin/env python3
"""Builds docs/Imagineers_Manual.pdf: "The Imagineer's Manual — building MagicBand+ effects in
MagicMaker", the owner's manual for building effects in the app's LAB tab and playing them from
the TX and IMAGINE tabs (iPhone, VFD theme).

Pure reportlab, local fonts only. Fonts, colours, paragraph styles, tables, callouts and the
table of contents come from the ESP32 guide builder next to this file (build_guide.py), so both
documents look alike. The diagrams (band face, packet strips, timelines, palette) are drawn here
as vectors.

The facts are read from the repository at build time, so the manual follows the sources:

    docs/BAND_PARAMETERS.md                  every engine parameter, driver, source, shape, gradient, knob
    docs/BAND_CONTROLS.md                    every instruction, by family
    ios/MagicMaker/Core/BandBlocks.swift     built-in effects, ready-made motions, buzz patterns
    ios/MagicMaker/Core/BandEngine.swift     the 30 palette colours the app draws
    ios/MagicMaker/Core/PresetCatalog.swift  the palette names
    ios/MagicMaker/Core/LabPacketBuilder.swift  the recorded show effects
    ios/MagicMaker/Core/BandComposer.swift   the stored-effect size and the band's program slot
    ios/MagicMaker/Core/BandShowOptions.swift   what TUNE THE SHOW offers
    ios/MagicMaker/Core/EffectPlaylist.swift, EffectLink.swift, MapHeat.swift, BandFaceRender.swift
    ios/MagicMaker/VFD/VFDWidgets.swift      the tab bar
    ios/MagicMaker/Core/LabSummary.swift, TxQuick.swift   the Lab's folded sections and LAST EDITS, the ON AIR bar

The prose follows docs/PACKET_REFERENCE.md, docs/BAND_ENGINE.md, BandComposer.swift and the VFD
screens (VFDLabScreen, VFDTxScreen, VFDOnAirBar, VFDImagineScreen, VFDSettingsScreen, VFDDiagScreen,
VFDMapScreen) and MagicMakerWatch/MagicBandPage.swift. Every packet printed is assembled (or
re-read) by the code below, which checks the record length, the 28-byte program limit, the band's
21-byte program slot and the 27-byte advert limit.

    python3 tools/guide/build_manual.py            # writes docs/Imagineers_Manual.pdf
    python3 tools/guide/build_manual.py out.pdf    # somewhere else
"""

import math
import random
import re
import sys
from urllib.parse import quote
from pathlib import Path
from xml.sax.saxutils import escape

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
_ARGS = sys.argv[1:]
sys.argv = sys.argv[:1]            # build_guide reads argv[1] as its own output path
sys.dont_write_bytecode = True   # leave the committed build_guide bytecode alone
sys.path.insert(0, str(HERE))
import build_guide as G            # noqa: E402  (fonts, styles and table helpers)

from reportlab.lib import colors                                     # noqa: E402
from reportlab.lib.pagesizes import A4                               # noqa: E402
from reportlab.lib.styles import ParagraphStyle                      # noqa: E402
from reportlab.lib.units import mm                                   # noqa: E402
from reportlab.pdfbase import pdfmetrics                             # noqa: E402
from reportlab.platypus import (BaseDocTemplate, CondPageBreak, Flowable, Frame,  # noqa: E402
                                KeepTogether, NextPageTemplate, PageBreak, PageTemplate,
                                Spacer, Table, TableStyle)

OUT = Path(_ARGS[0]) if _ARGS else ROOT / "docs" / "Imagineers_Manual.pdf"
DOC_TITLE = "The Imagineer's Manual — building MagicBand+ effects in MagicMaker"

ST, FW, FH = G.ST, G.FW, G.FH
PAGE_W, PAGE_H, MARGIN_X = G.PAGE_W, G.PAGE_H, G.MARGIN_X
INK, MUTED, ACCENT, TEAL, RULE = G.INK, G.MUTED, G.ACCENT, G.TEAL, G.RULE
P, H1, H2, H3 = G.P, G.H1, G.H2, G.H3
table, callout, bullets, numbered, rule = G.table, G.callout, G.bullets, G.steps, G.rule
Paragraph = G.Paragraph

ST["hexline"] = ParagraphStyle("hexline", parent=ST["body"], fontName="Mono", fontSize=8.6,
                               leading=12.5, textColor=colors.HexColor(G.CODE_INK), spaceAfter=0)
ST["cells"] = ParagraphStyle("cells", parent=ST["cell"], fontSize=7.9, leading=10.4)
ST["toc1"].leading = ST["tocn1"].leading = 10.9      # the contents have to fit one page
ST["tiny"] = ParagraphStyle("tiny", parent=ST["cell"], fontSize=7.4, leading=9.6, textColor=MUTED)


def hx(s, size=7.7):
    """Hex in the monospace face; breaks at its spaces."""
    return f'<font name="Mono" size="{size}" color="{G.CODE_INK}">{escape(s)}</font>'


def hxk(s, size=7.7):
    """Hex that must stay on one line."""
    return f'<font name="Mono" size="{size}" color="{G.CODE_INK}">{escape(s).replace(" ", "&nbsp;")}</font>'


def ui(s):
    """A name exactly as the Lab shows it."""
    return f"<b>{escape(s)}</b>"


def md_inline(s):
    """Markdown `code` spans to monospace; everything else escaped."""
    parts = s.split("`")
    out = []
    for i, part in enumerate(parts):
        out.append(hx(part) if i % 2 else escape(part))
    return "".join(out)


def hexs(bs):
    return " ".join(f"{v:02X}" for v in bs)


def seconds(ms):
    if ms % 1000 == 0:
        return f"{ms // 1000} s"
    return f"{ms / 1000:.1f} s"


# --------------------------------------------------------------------------------------------
# Sources of truth, read from the repository
# --------------------------------------------------------------------------------------------
def read(rel):
    path = ROOT / rel
    if not path.exists():
        raise SystemExit(f"missing source: {rel}")
    return path.read_text(encoding="utf-8")


def need(cond, what):
    if not cond:
        raise SystemExit(f"a source changed ({what}): update tools/guide/build_manual.py")


def md_sections(text):
    secs, cur = {}, None
    for line in text.splitlines():
        if line.startswith("## "):
            cur = line[3:].strip()
            secs[cur] = []
        elif cur is not None:
            secs[cur].append(line)
    return secs


def md_rows(lines):
    rows = []
    for line in lines:
        if line.startswith("| `"):
            rows.append([c.strip() for c in line.strip().strip("|").split("|")])
    return rows


def md_blurb(lines):
    for line in lines:
        if line.strip() and not line.startswith(("|", "-", "#")):
            return line.strip()
    return ""


# ---- docs/BAND_PARAMETERS.md ----
_PARAMS_MD = md_sections(read("docs/BAND_PARAMETERS.md"))
PARAM_GROUPS = ["Brightness", "What each LED shows", "Oscillator 1", "Oscillator 2", "Oscillator 3",
                "Gradients", "Blend, chase, twinkle", "Sequences (patterns)", "Clock & arrangement",
                "Distance & maths", "Colour slots (RGB)", "Engine state"]
GROUP_BLURB, GROUP_ROWS, PARAM_NAME, PARAM_IDLE, PARAM_DOC = {}, {}, {}, {}, {}
for _g in PARAM_GROUPS:
    need(_g in _PARAMS_MD, f"BAND_PARAMETERS.md group {_g}")
    GROUP_BLURB[_g] = md_blurb(_PARAMS_MD[_g])
    GROUP_ROWS[_g] = []
    for _c in md_rows(_PARAMS_MD[_g]):
        _code = int(_c[0].strip("`"), 16)
        _hit = re.match(r"`([0-9A-F]{2})`\s*(.*)", _c[2])
        need(_hit is not None, "BAND_PARAMETERS.md idle column")
        PARAM_NAME[_code] = _c[1]
        PARAM_IDLE[_code] = (int(_hit.group(1), 16), _hit.group(2))
        PARAM_DOC[_code] = _c[3]
        GROUP_ROWS[_g].append(_code)
need(len(PARAM_NAME) == 0x67, "parameter count")


def md_codes(lines):
    out = []
    for line in lines:
        hit = re.match(r"- `([0-9A-F]{2})`\s+(.*)", line)
        if hit:
            out.append((int(hit.group(1), 16), hit.group(2).strip()))
    return out


DRIVERS = md_codes(_PARAMS_MD["Drivers a level can follow"])          # (byte to write, name)
SOURCES = md_codes(_PARAMS_MD["LED sources"])
SHAPES = md_codes(_PARAMS_MD["Oscillator shapes"])
need(len(DRIVERS) == 25 and len(SOURCES) == 20 and len(SHAPES) == 10, "drivers / sources / shapes")
GRADIENTS = []                                                         # (selector, [palette indices])
for _code, _rest in md_codes(_PARAMS_MD["Built-in gradients (palette colours)"]):
    GRADIENTS.append((_code, [int(x, 16) for x in _rest.split(":", 1)[1].split()]))
need(len(GRADIENTS) == 36, "built-in gradients")
KNOBS = {}                                                             # built-in id -> {slot: [param codes]}
for _c in md_rows(_PARAMS_MD["Knobs of the built-in effects"]):
    _slots = {}
    for _part in _c[2].split("<br>"):
        _hit = re.match(r"\s*(\d+)\s*→\s*(.*)", _part)
        need(_hit is not None, "knob table")
        _slots[int(_hit.group(1))] = [int(x, 16) for x in re.findall(r"`([0-9A-F]{2})`", _hit.group(2))]
    KNOBS[int(_c[0].strip("`"), 16)] = _slots

# ---- docs/BAND_CONTROLS.md ----
CONTROL_FAMILIES = []                                                  # (family, blurb, [(name, format, doc, example)])
_fam = None
_lines = read("docs/BAND_CONTROLS.md").splitlines()
for _i, _line in enumerate(_lines):
    if _line.startswith("## "):
        _fam = (_line[3:].strip(), md_blurb(_lines[_i + 1:_i + 4]), [])
        CONTROL_FAMILIES.append(_fam)
    elif _line.startswith("### ") and _fam is not None:
        _hit = re.match(r"### (.*?)\s+·\s+`(.*)`\s*$", _line)
        need(_hit is not None, "BAND_CONTROLS.md heading")
        _doc, _example = "", ""
        for _later in _lines[_i + 1:_i + 8]:
            if _later.startswith(("### ", "## ")):
                break
            if _later.startswith("- Example bytes:"):
                _example = _later.split("`")[1]
            elif _later.strip() and not _later.startswith("-") and not _doc:
                _doc = _later.strip()
        _fam[2].append((_hit.group(1), _hit.group(2), _doc, _example))
need(len(CONTROL_FAMILIES) == 11, "BAND_CONTROLS.md families")

# ---- BandBlocks.swift ----
_BLOCKS = read("ios/MagicMaker/Core/BandBlocks.swift")
RECIPES = []                                                           # (name, note, bytes)
for _hit in re.finditer(r'Recipe\(name: "([^"]+)", note: "([^"]+)", bytes: \[([^\]]+)\]\)', _BLOCKS):
    RECIPES.append((_hit.group(1), _hit.group(2), [int(x, 16) for x in _hit.group(3).split(",")]))
need(len(RECIPES) == 16, "ready-made motions")
RECIPE = {name: bs for name, _, bs in RECIPES}
RECIPE_NOTE = {name: note for name, note, _ in RECIPES}
BUILTINS = []                                                          # (id, name, uses your colours, featured)
for _hit in re.finditer(r'BuiltIn\(id: 0x([0-9A-F]{2}), name: "([^"]+)", usesColours: (true|false), '
                        r'featured: (true|false)\)', _BLOCKS):
    BUILTINS.append((int(_hit.group(1), 16), _hit.group(2), _hit.group(3) == "true", _hit.group(4) == "true"))
need(len(BUILTINS) == 53, "built-in effects")
BUILTIN_NAME = {i: n for i, n, _, _ in BUILTINS}
_buzz_block = _BLOCKS.split("static let buzzPatterns", 1)[1].split("]\n", 1)[0]
BUZZ = [(int(a), b_, c) for a, b_, c in re.findall(r'\((\d+), "([^"]+)", "([^"]+)"\)', _buzz_block)]
need(len(BUZZ) == 12, "buzz patterns")
BUZZ_NAME = {i: n for i, n, _ in BUZZ}


def buzz_pulses(pattern):
    """BandBlocks.buzzPulses: (milliseconds, strength 0...255) in order; strength 0 is a pause."""
    def taps(on, gap):
        out = []
        for n, d in enumerate(on):
            if n > 0:
                out.append((gap, 0))
            out.append((d, 255))
        return out
    p = pattern & 0x0F
    if p == 1:
        return taps([85], 0)
    if p == 2:
        return taps([85, 85], 250)
    if p == 3:
        return taps([85, 85, 85], 250)
    if p == 4:
        return taps([85, 200, 300], 100)
    if p == 5:
        return taps([85] * 6, 100)
    if p == 6:
        return taps([85] * 3, 85) + [(85, 0)] + taps([170] * 3, 170) + [(170, 0)] + taps([85] * 3, 85)
    if p == 7:
        ramp = [min(246, 1 + k * 245 // 27) for k in range(28)]
        return [(20, v) for v in ramp + ramp[::-1] + ramp]
    if p == 8:
        out = []
        for n, v in enumerate([10, 55, 110, 155, 210, 255, 210, 155, 110, 55]):
            if n > 0:
                out.append((35, 0))
            out.append((85, v))
        return out
    return {9: [(150, 255)], 10: [(350, 255)], 11: [(700, 255)]}.get(p, [])


# ---- palette: the colours the app draws (BandEngine) and their names (PresetCatalog) ----
_hit = re.search(r'static let palette: \[UInt8\] = hex\(\s*"([0-9a-f]+)"\s*\+\s*"([0-9a-f]+)"\)',
                 read("ios/MagicMaker/Core/BandEngine.swift"))
need(_hit is not None, "BandEngine palette")
_pal = _hit.group(1) + _hit.group(2)
need(len(_pal) == 180, "palette length")
PALETTE = ["#" + _pal[i:i + 6].upper() for i in range(0, 180, 6)]      # indices 00...1D
_names = read("ios/MagicMaker/Core/PresetCatalog.swift").split("starlightColorNames", 1)[1].split("]", 2)[1]
COLOUR_NAME = {int(a, 16): n for a, n in re.findall(r'0x([0-9A-F]{2}): "([^"]+)"', _names)}
need(len(COLOUR_NAME) == 32, "palette names")

# ---- recorded show effects ----
SHOWS = dict(re.findall(r'\("([^"]+)", "([0-9A-F]+)"\)', read("ios/MagicMaker/Core/LabPacketBuilder.swift")))
for _n in ("Oct 3 · Pink comet", "Oct 3 · White/cyan twinkle"):
    need(_n in SHOWS, f"show effect {_n}")


# ---- limits the builder states (BandComposer.swift, enum BandStored) ----
_COMPOSER = read("ios/MagicMaker/Core/BandComposer.swift")
_stored = _COMPOSER.split("enum BandStored", 1)[1]
_hit = re.search(r"static let size: Int = (\d+)", _stored)
need(_hit is not None, "BandStored.size")
STORED_SIZE = int(_hit.group(1))
_hit = re.search(r"static let slotBytes: Int = (\d+)", _stored)
need(_hit is not None, "BandStored.slotBytes")
MAX_SLOT = int(_hit.group(1))          # the band's program slot
need("bytes\n    /// past the 21st spill into the engine's clock, so such a program does not play as written."
     in _stored and MAX_SLOT == 21 and STORED_SIZE == 17, "BandStored.slotBytes comment")
need('static let ids: [Int] = [0x60, 0x61, 0x62, 0x63]' in _stored, "BandStored.ids")

# ---- the Lab's quick controls and the ON AIR bar (LabSummary.swift, TxQuick.swift, the VFD screens) ----
_SUMMARY = read("ios/MagicMaker/Core/LabSummary.swift")
LAB_SECTIONS = re.findall(r'case \.(\w+): return "([A-Z ]+)"', _SUMMARY.split("var title: String", 1)[1].split("}", 1)[0])
need([t for _, t in LAB_SECTIONS] == ["START FROM", "COLOURS", "MOTION", "TIMING", "BUZZ", "WHO GETS IT", "EVERY STEP",
                                      "EVERY PARAMETER"], "LabSummary.Section titles")
need("return self == .colours || self == .motion" in _SUMMARY, "LabSummary.openByDefault")
_hit = re.search(r"static let historyLimit: Int = (\d+)", _SUMMARY)
need(_hit is not None, "LabSummary.historyLimit")
LAB_EDITS_LIMIT = int(_hit.group(1))
NUMBER_WORDS = {2: "two", 3: "three", 4: "four", 5: "five", 6: "six", 7: "seven", 8: "eight", 9: "nine", 10: "ten"}
need(LAB_EDITS_LIMIT in NUMBER_WORDS, "LabSummary.historyLimit in words")
_QUICK = read("ios/MagicMaker/Core/TxQuick.swift")
_hit = re.search(r"static let lastSendSeconds: Double = (\d+)", _QUICK)
need(_hit is not None, "TxQuick.lastSendSeconds")
LAST_SEND_S = int(_hit.group(1))
_LABSCREEN = read("ios/MagicMaker/VFD/VFDLabScreen.swift")
for _w in ('["SEND", "UNDO", "SAVE", "COMPARE"]', '"LAST EDITS"', '"KEEP BEFORE"', '"KEEP NOW"', '"SEND BEFORE"',
           '"SEND NOW"', '"< PREV"', '"NEXT >"', '(expanded ? "- " : "+ ")'):
    need(_w in _LABSCREEN, f"VFDLabScreen {_w}")
_TXSCREEN = read("ios/MagicMaker/VFD/VFDTxScreen.swift")
for _w in ('"GRID"', '"LIST"', '"SEARCH…"', "let cols: Int = 3", "NO FAVOURITES YET — IN LIST, HOLD A ROW: ADD TO FAVOURITES",
           "NOTHING FOUND — × CLEARS THE SEARCH"):
    need(_w in _TXSCREEN, f"VFDTxScreen {_w}")
_ONAIR = read("ios/MagicMaker/VFD/VFDOnAirBar.swift")
need('"AGAIN"' in _ONAIR and '"STOP"' in _ONAIR, "VFDOnAirBar buttons")

# ---- the tab bar (VFDW.tabs) ----
_widgets = read("ios/MagicMaker/VFD/VFDWidgets.swift")
_tabs = _widgets.split("static let tabs:", 1)[1].split("]\n", 1)[0]
TABS = re.findall(r'\(key: "([a-z]+)", label: "([A-Z]+)"\)', _tabs)
_short = dict(re.findall(r'"([a-z]+)": "([A-Z]+)"', _widgets.split("static let tabShort", 1)[1].split("\n", 1)[0]))
need([k for k, _ in TABS] == ["scan", "tx", "wand", "auto", "link", "logs", "imagine", "diag", "lab", "settings"],
     "VFDW.tabs")
need(_short.get("settings") == "SETUP", "VFDW.tabShort")
TAB_LABELS = [("SETUP" if k == "settings" else label) for k, label in TABS]

# ---- TUNE THE SHOW (BandShowOptions.swift) ----
_SHOW = read("ios/MagicMaker/Core/BandShowOptions.swift")
SHOW_KINDS = re.findall(r'case \.(\w+): return "([^"]+)"', _SHOW.split("var label: String", 1)[1].split("}", 1)[0])
SHOW_WEIGHT = {k: int(v) for k, v in re.findall(r"case \.(\w+): return (\d+)",
                                                _SHOW.split("var weight: Int", 1)[1].split("}", 1)[0])}
need([k for k, _ in SHOW_KINDS] == ["steady", "arrange", "builtIn", "knob", "recipe", "scenes", "rgb"]
     and sum(SHOW_WEIGHT.values()) == 20, "BandShowOptions kinds")
_hit = re.search(r"static let speedLabels: \[String\] = \[([^\]]+)\]", _SHOW)
need(_hit is not None, "BandShowOptions.speedLabels")
SHOW_SPEEDS = re.findall(r'"([^"]+)"', _hit.group(1))
SHOW_FLASH_BUILTINS = [int(x, 16) for x in re.findall(
    r"0x([0-9A-F]{2}),", _SHOW.split("static let flashingBuiltIns", 1)[1].split("]", 2)[1])]
SHOW_FLASH_RECIPES = re.findall(r'"([^"]+)"', _SHOW.split("static let flashingRecipes", 1)[1].split("]", 2)[1])
need(len(SHOW_FLASH_BUILTINS) == 7 and len(SHOW_FLASH_RECIPES) == 6 and len(SHOW_SPEEDS) == 4, "flashing lists")
need(all(n in RECIPE for n in SHOW_FLASH_RECIPES) and all(i in BUILTIN_NAME for i in SHOW_FLASH_BUILTINS),
     "flashing names")
_hit = re.search(r"static let limit: Int = (\d+)", read("ios/MagicMaker/Core/BandShowGenerator.swift"))
need(_hit is not None, "ShowHistoryLog.limit")
HISTORY_LIMIT = int(_hit.group(1))

# ---- the playlist, the share link, the heatmap, the preview styles ----
_PLAY = read("ios/MagicMaker/Core/EffectPlaylist.swift")


def _int_const(text, name, what):
    hit = re.search(r"static let " + name + r": Int = (\d+)", text)
    need(hit is not None, what)
    return int(hit.group(1))


PLAYLIST_LIMIT = _int_const(_PLAY, "limit", "EffectPlaylist.limit")
PLAYLIST_DEFAULT = _int_const(_PLAY, "defaultSeconds", "EffectPlaylist.defaultSeconds")
PLAYLIST_MAX = _int_const(_PLAY, "maxSeconds", "EffectPlaylist.maxSeconds")
_hit = re.search(r"static let secondChoices: \[Int\] = \[([^\]]+)\]", _PLAY)
need(_hit is not None, "EffectPlaylist.secondChoices")
PLAYLIST_CHOICES = [int(x) for x in _hit.group(1).split(",")]
_hit = re.search(r'static let prefix: String = "([^"]+)"', read("ios/MagicMaker/Core/EffectLink.swift"))
need(_hit is not None and _hit.group(1) == "magicmaker://effect", "EffectLink.prefix")
LINK_PREFIX = _hit.group(1)
_HEAT = read("ios/MagicMaker/Core/MapHeat.swift")
HEAT_RADIUS = [(a.upper(), float(b)) for a, b in re.findall(
    r"case \.(small|medium|large): return (\d+\.\d)", _HEAT.split("var meters: Double", 1)[1].split("}", 1)[0])]
need([a for a, _ in HEAT_RADIUS] == ["SMALL", "MEDIUM", "LARGE"], "MapHeatRadius")
_FACE = read("ios/MagicMaker/Core/BandFaceRender.swift")
FACE_STYLES = dict(re.findall(r'case \.(\w+): return "([^"]+)"', _FACE.split("enum Kind", 1)[1].split("enum Silhouette", 1)[0]))
FACE_SILS = dict(re.findall(r'case \.(\w+): return "([^"]+)"', _FACE.split("enum Silhouette", 1)[1].split("var spread", 1)[0]))
need(FACE_STYLES == {"puck": "Puck (ring + artwork)", "dots": "Five dots", "glow": "Soft glow", "ring": "Edge ring",
                     "frosted": "Frosted face"}, "BandFaceStyle.Kind labels")
need(FACE_SILS == {"rings": "Three rings", "none": "None", "classic": "Three circles", "custom": "My image"},
     "BandFaceStyle.Silhouette labels")


def effect_link(label, bs):
    """EffectLink.encode: the text SHARE AS QR shows."""
    return LINK_PREFIX + "?hex=" + "".join(f"{v:02X}" for v in bs) + "&name=" + quote(label, safe="-._~")


def slot_rgb(text):
    """BandComposer.slotRGB(displayHex:): the three slot bytes the Lab writes for a typed RRGGBB."""
    v = int(text, 16)
    r, g, b = ((v >> 16) & 0xFF) / 255.0, ((v >> 8) & 0xFF) / 255.0, (v & 0xFF) / 255.0
    level = max(r, g, b)
    if level <= 0:
        return [0, 0, 0]
    m = 255.0 * level ** 2.2
    out = [max(0, min(127, int(math.floor(m * (c / level) ** (1.0 / 1.15) / 2.0 + 0.5)))) for c in (r, g, b)]
    if out == [0, 0, 0]:
        out[[r, g, b].index(level)] = 1
    return out


def colour_label(i):
    return f"#{i & 0x1F:02X} {COLOUR_NAME[i & 0x1F]}"


def colour_hex(i):
    """The screen colour of a palette index, or None for off / the band's own / random."""
    i &= 0x1F
    return PALETTE[i] if i < 0x1D else None


# --------------------------------------------------------------------------------------------
# Reading a parameter value in words (the same rules as BandParams.valueText; checked below
# against the idle column of docs/BAND_PARAMETERS.md)
# --------------------------------------------------------------------------------------------
DRIVER_NAME = {code & 0x7F: name for code, name in DRIVERS}
SOURCE_NAME = dict(SOURCES)
SHAPE_NAME = dict(SHAPES)
PERIODS = {0x3E, 0x42, 0x47, 0x51, 0x52, 0x53, 0x54}
KIND_SOURCE = set(range(0x10, 0x1A))
KIND_OSC = {0x3D, 0x41, 0x46}
KIND_SELECTOR = {0x0E, 0x0F}
KIND_SEQ = {0x0A, 0x0B, 0x0C, 0x0D}
KIND_POINTER = {0x06, 0x07, 0x08, 0x09}
KIND_LEVEL = ({0x37, 0x38, 0x39, 0x31, 0x4B, 0x4D, 0x4E, 0x4F, 0x50, 0x64, 0x65, 0x66, 0x36, 0x32, 0x34,
               0x35, 0x3B, 0x3C, 0x4C, 0x3E, 0x3F, 0x40, 0x42, 0x43, 0x44, 0x47, 0x48, 0x49}
              | set(range(0x51, 0x55)) | set(range(0x55, 0x64)))


def pname(i):
    return PARAM_NAME.get(i, f"Parameter {i & 0xFF:02X}")


def driver_name(i):
    if i in DRIVER_NAME:
        return DRIVER_NAME[i]
    if i <= 0x66:
        return pname(i)
    return f"driver {i:02X}"


def level_text(v):
    if v & 0x80:
        return "follows " + driver_name(v & 0x7F)
    if v == 0x7F:
        return "full (7F)"
    return f"{v * 100 // 0x7F} % ({v:02X})"


def osc_text(v):
    s = SHAPE_NAME.get(v & 15, f"shape {v & 15}")
    if v & 0x80:
        s += ", plays once"
    if v & 0x40:
        s += ", inverted"
    if v & 0x10:
        s += ", duty"
    if v & 0x20:
        s += ", period in ms"
    return s


def selector_text(v):
    if v == 0xFF:
        return "Your gradient A"
    if v == 0xFE:
        return "Your gradient B"
    if v == 0x7F:
        return "Your RGB gradient"
    if v & 0x80:
        return f"Built-in gradient {(v & 0x7F) + 1}"
    return "The whole palette"


def value_text(i, v):
    if i in KIND_LEVEL:
        if i in PERIODS:
            if v & 0x80:
                return "follows " + driver_name(v & 0x7F)
            return f"{v * 2} steps ({v:02X})"
        return level_text(v)
    if i in KIND_SOURCE:
        return SOURCE_NAME.get(v, f"source {v:02X}")
    if i in KIND_OSC:
        return osc_text(v)
    if i in KIND_SELECTOR:
        return selector_text(v)
    if i in KIND_SEQ:
        return f"{v & 0x7F} steps" + (", plays once" if v & 0x80 else ", repeats")
    if i in KIND_POINTER:
        return f"parameter {v:02X} ({pname(v)})"
    return f"{v} ({v:02X})"


for _code, (_v, _text) in PARAM_IDLE.items():
    need(value_text(_code, _v) == _text, f"value of parameter {_code:02X}: {value_text(_code, _v)!r} / {_text!r}")


def value_plain(i, v):
    """value_text, with a period also given in seconds."""
    text = value_text(i, v)
    if i in PERIODS and not v & 0x80:
        text += " · " + seconds(v * 200)
    return text


# --------------------------------------------------------------------------------------------
# Packets: assembling them and reading them back, the way the band and the Lab do
# --------------------------------------------------------------------------------------------
SPEED_MS = [50, 100, 250, 500]
HOLD_MS = [0, 500, 1000, 2000]
SPEED_LABEL = ["Fast · 50 ms a frame (1.5 s a pass)", "Medium · 100 ms (3 s a pass)",
               "Slow · 250 ms (7.5 s a pass)", "Very slow · 500 ms (15 s a pass)"]
SPEED_SHORT = ["Fast", "Medium", "Slow", "Very slow"]
FADE_LABEL = ["No fade", "0.5 s fade", "1 s fade", "2 s fade"]
HOLD_LABEL = ["No hold", "Hold 0.5 s", "Hold 1 s", "Hold 2 s"]
RANGES = [(-90, "Every band in range"), (-80, "Most of a room (−80 dBm)"), (-70, "A few metres (−70 dBm)"),
          (-60, "About a metre (−60 dBm)"), (-50, "Arm's length (−50 dBm)"), (-40, "A hand away (−40 dBm)"),
          (-30, "Almost touching (−30 dBm)"), (-20, "Touching (−20 dBm)")]
WAKE_LENGTH = {0: "1.6 s", 1: "80 ms", 2: "160 ms", 4: "8 s", 5: "320 ms", 6: "800 ms"}
WAKE_STAY = {1: "30 s", 2: "1 min", 3: "5 min", 4: "10 min", 5: "15 min", 6: "20 min", 0: "30 min", 7: "30 min"}
WAKE_GAP = {0: "none", 1: "5 min", 2: "10 min", 3: "15 min", 4: "30 min"}
MAX_ADVERT = 27        # bytes after 83 01 (HexUtils.maxMfgPayloadBytes)
MAX_PROGRAM = 28       # BandCheck: "the band takes 28 at most"; MAX_SLOT (21) is what plays as written
MAX_BODY = 31          # BandComposer.maxBody (5-bit record length)
MAX_SCENES = 19        # BandScenes.maxBytes
LOOK_TIMING = (0, 0, 0, 2, 5)   # start, hold, speed, fade, plays: the starting looks' timing


def range_byte(dbm):
    return 0x80 if (dbm <= -90 or dbm > -11) else dbm & 0xFF


def timing_bytes(t):
    start, hold, speed, fade, plays = t
    b0 = ((hold & 3) << 6) | (start & 0x3F)
    b1 = ((speed & 3) << 6) | ((fade & 3) << 4) | max(1, min(15, plays))
    return [b0, b1 or 1]


def compose(steps, timing=LOOK_TIMING, buzz=0, range_dbm=None, guard=1):
    """A whole packet: optional wake record, optional repeat guard, the effect record. steps is
    the program without the trailing buzz byte, one list of bytes per step (BandComposer.compose)."""
    body = timing_bytes(timing)
    for s in steps:
        body += list(s)
    if buzz is not None:
        body.append(0xB0 | (buzz & 0x0F))
    out = [0x83, 0x01]
    if range_dbm is not None:
        out += [0xCC, 0x04, 0x00, 0x01, 0x00, range_byte(range_dbm)]
    if guard:
        out += [0xE0 + (guard & 3), 0x00]
    out += [0xE9, len(body)] + body
    check_packet(out)
    return out


def check_packet(bs):
    need(bs[:2] == [0x83, 0x01], "packet start")
    need(len(bs) - 2 <= MAX_ADVERT, f"packet too long to transmit: {hexs(bs)}")
    i = 2
    seen = False
    while i < len(bs):
        n = bs[i + 1] & 0x1F
        need(i + 2 + n <= len(bs), f"record cut short: {hexs(bs)}")
        if bs[i] == 0xE9:
            seen = True
            need(3 <= n <= MAX_BODY and n - 2 <= MAX_PROGRAM, f"effect length: {hexs(bs)}")
            need(n - 2 <= MAX_SLOT, f"program longer than the band's program slot: {hexs(bs)}")
        i += 2 + n
    need(seen, "no effect record")


def from_hex(text):
    bs = [int(text[i:i + 2], 16) for i in range(0, len(text), 2)]
    check_packet(bs)
    return bs


def led_name(k, count):
    if k == 0:
        return "centre"
    if count == 2:
        return "corners"
    return ["centre", "top-right", "bottom-right", "bottom-left", "top-left"][k]


SOLID_TARGET = {7: "all five LEDs", 0: "all five LEDs", 5: "all five LEDs", 1: "the top-right LED",
                2: "the bottom-right LED", 3: "the bottom-left LED", 4: "the top-left LED"}


def read_program(p):
    """The program as steps: (bytes, kind, short label, plain reading). Raises on a byte this
    manual does not explain, so nothing is printed unread."""
    out, i = [], 0
    while i < len(p):
        op = p[i]
        if op == 0x0E:
            f, c = p[i + 1] >> 5, p[i + 1] & 0x1F
            need(f in SOLID_TARGET, "solid colour target")
            step = (p[i:i + 2], "colour", "colour",
                    f"Colour step: one colour on {SOLID_TARGET[f]} — {colour_label(c)}.")
        elif op == 0x0F:
            f = p[i + 1] >> 5
            cols = [v & 0x1F for v in p[i + 1:i + 1 + f]]
            if f == 2:
                text = f"Colour step, centre + corners: centre {colour_label(cols[0])}, corners {colour_label(cols[1])}."
            else:
                text = (f"Colour step, {f} LED colours: "
                        + ", ".join(f"{led_name(k, f)} {colour_label(c)}" for k, c in enumerate(cols)) + ".")
            step = (p[i:i + 1 + max(1, f)], "colour", "colours", text)
        elif op in (0x30, 0x31):
            step = (p[i:i + 1], "motion", "rotate" if op == 0x30 else "shuffle",
                    "Rotate: the colours circle the band." if op == 0x30 else "Shuffle: the colours swap places.")
        elif op & 0xF8 == 0x58:
            n = (op & 7) + 1
            vals = p[i + 1:i + 1 + n]
            j = i + 1 + n
            need(j + 1 < len(p) and p[j] == 0x48, "hand-over step without a call after it")
            slots = KNOBS.get(p[j + 1], {})
            bits = []
            for k, v in enumerate(vals):
                targets = slots.get(k + 1, [])
                need(bool(targets), f"knob {k + 1} of built-in {p[j + 1]:02X}")
                name = pname(targets[0]) if len(targets) == 1 else " / ".join(pname(t) for t in targets)
                bits.append(f"knob {k + 1} ({name}) = {v:02X}, {value_plain(targets[0], v)}")
            step = (p[i:j], "param", "knobs",
                    f"Hand {n} value{'s' if n > 1 else ''} to the built-in that follows: " + "; ".join(bits) + ".")
        elif op == 0x48:
            ident = p[i + 1]
            if 0x60 <= ident <= 0x7F:
                text = f"Run the effect stored on the band as {ident:02X}."
                label = "stored"
            else:
                need(ident in BUILTIN_NAME, f"built-in {ident:02X}")
                text = f"Call built-in effect {ident:02X}, “{BUILTIN_NAME[ident]}”."
                label = "built-in"
            step = (p[i:i + 2], "motion", label, text)
        elif op & 0xF0 == 0xD0:
            n = (op & 0x0F) + 1
            first, vals = p[i + 1], p[i + 2:i + 2 + n]
            if 0x55 <= first <= 0x63 and n % 3 == 0 and (first - 0x55) % 3 == 0:
                bits = []
                for t in range(n // 3):
                    r, g_, b_ = vals[3 * t:3 * t + 3]
                    bits.append(f"colour slot {(first - 0x55) // 3 + t + 1} = red {r:02X}, green {g_:02X}, blue {b_:02X}")
                step = (p[i:i + 2 + n], "colour", "any colour", "Any colour: " + "; ".join(bits) + ".")
            else:
                bits = [f"{pname(first + k)} ({first + k:02X}) = {value_plain(first + k, v)}"
                        for k, v in enumerate(vals)]
                label = f"set {first:02X}" if n == 1 else f"set {first:02X}–{first + n - 1:02X}"
                step = (p[i:i + 2 + n], "param", label,
                        f"Set {n} parameter{'s' if n > 1 else ''}: " + "; ".join(bits) + ".")
        elif op & 0xF0 == 0xB0:
            k = op & 0x0F
            if k == 0:
                text = "Buzz byte: no buzz (stops the motor)."
            else:
                need(k in BUZZ_NAME, "buzz pattern")
                text = f"Buzz: pattern {k}, “{BUZZ_NAME[k]}”."
            step = (p[i:i + 1], "buzz", "buzz", text)
        elif op & 0xF0 == 0xF0:
            k = op & 0x0F
            need(k > 0, "F0 in an example")
            step = (p[i:i + 1], "wait", "wait", f"Hold what is showing for {seconds(k * 100)}, then carry on.")
        elif op in (0x44, 0x45):
            ms = p[i + 1] * 200
            step = (p[i:i + 2], "wait", "wait" if op == 0x44 else "loop",
                    f"Hold what is showing for {seconds(ms)}, then "
                    + ("carry on." if op == 0x44 else "start the program again."))
        elif op == 0x29:
            n = p[i + 1] & 0x0F
            which = "B" if p[i + 1] & 0x10 else "A"
            cols = p[i + 2:i + 2 + n]
            step = (p[i:i + 2 + n], "colour", "gradient",
                    f"Define your gradient {which} from {n} palette colours: "
                    + ", ".join(colour_label(c) for c in cols) + ".")
        elif op == 0x14:
            step = (p[i:], "store", "store",
                    f"Store the 17 bytes that follow on the band as effect {p[i + 2]:02X} (key {p[i + 1]:02X}). "
                    "Nothing plays.")
            need(len(p) - i == 3 + STORED_SIZE, "store step length")
        else:
            raise SystemExit(f"build_manual: no reading for program byte {op:02X} in {hexs(p)}")
        out.append(step)
        i += len(step[0])
    return out


def read_packet(bs):
    """The whole packet as parts: (bytes, kind, short label, part name, plain reading)."""
    parts = [(bs[:2], "id", "id", "Company id",
              "Every band packet starts with these two bytes. Without them the band ignores it.")]
    i = 2
    while i < len(bs):
        t, n = bs[i], bs[i + 1] & 0x1F
        v = bs[i + 2:i + 2 + n]
        if t == 0xCC:
            nxt = bs[i + 2 + n] if i + 2 + n < len(bs) else 0
            strength = v[3] if n >= 4 else nxt
            signed = strength - 256 if strength >= 0x80 else strength
            dbm = signed if -89 <= signed <= -11 else -90
            stay = "30 min" if v[0] & 0x08 else WAKE_STAY[v[0] & 7]
            text = (f"Wake record ({n} value bytes). Wake length {WAKE_LENGTH.get(v[0] >> 4, '?')}, stays engaged "
                    f"{stay}, repeat gap {WAKE_GAP.get(v[1] >> 4, '?')}, wake channel {v[1] & 0x0F}. ")
            if n >= 4:
                text += (f"Last byte {v[3]:02X}: " + ("every band in range (−90 dBm)." if dbm == -90
                                                       else f"only bands that hear it at −{-dbm} dBm or stronger."))
            else:
                text += (f"No strength byte, so the band reads the next byte ({nxt:02X}) as the strength: "
                         f"about −{-dbm} dBm, close range only.")
            parts.append((bs[i:i + 2 + n], "wake", "wake record", "Wake record", text))
        elif 0xE0 <= t <= 0xE3 and n == 0:
            parts.append((bs[i:i + 2], "guard", "guard", "Repeat guard",
                          f"Marker {t:02X}. A band that takes this packet ignores every packet with the same "
                          "marker for 5 seconds."))
        elif t == 0xE9:
            parts.append((bs[i:i + 2], "e9", "effect", "Effect record",
                          f"E9 starts the effect. {bs[i + 1]:02X} = {n} bytes follow: 2 timing bytes + "
                          f"{n - 2} program bytes."))
            b0, b1 = v[0], v[1]
            start, hold = (b0 & 0x3F) * 20, HOLD_MS[b0 >> 6]
            text0 = ("Starts at once" if start == 0 else f"Starts after {seconds(start)}") + \
                    (", no hold." if hold == 0 else f", holds the last picture {seconds(hold)} before the fade.")
            parts.append((v[0:1], "time", "start/hold", "Start / hold", text0))
            if b1 == 0:
                text1 = "00: the band's defaults — 100 ms a frame, plays once, no fade."
                total = start + 3000
            else:
                speed, fade, plays = b1 >> 6, (b1 >> 4) & 3, max(1, b1 & 0x0F)
                light = SPEED_MS[speed] * 30 * plays
                total = start + light + HOLD_MS[fade]
                text1 = (f"{SPEED_SHORT[speed]} ({SPEED_MS[speed]} ms a frame), "
                         f"{'plays once' if plays == 1 else f'plays {plays} times'}, {FADE_LABEL[fade].lower()}: "
                         f"{seconds(light)} of light" + (f" + {seconds(HOLD_MS[fade])} fade." if fade else "."))
            parts.append((v[1:2], "time", "timing", "Timing", text1))
            for sb, kind, label, text in read_program(v[2:]):
                name = {"colour": "Colours", "motion": "Motion", "param": "Motion", "buzz": "Buzz",
                        "wait": "Scene", "store": "Store"}[kind]
                parts.append((sb, kind, label, name, text))
        else:
            raise SystemExit(f"build_manual: no reading for record {t:02X}")
        i += 2 + n
    return parts


def spaced(bs):
    """The packet as hex, a space between its parts."""
    return " ".join("".join(f"{v:02X}" for v in part[0]) for part in read_packet(bs))


def total_ms(bs):
    i = bs.index(0xE9)
    b0, b1 = bs[i + 2], bs[i + 3]
    if b1 == 0:
        return (b0 & 0x3F) * 20 + 3000
    return (b0 & 0x3F) * 20 + SPEED_MS[b1 >> 6] * 30 * max(1, b1 & 0x0F) + HOLD_MS[(b1 >> 4) & 3]


def face_leds(bs):
    """The five LEDs the leading colour step sets, as screen colours; None = dark, "own" when the
    program has no colour step."""
    for sb, kind, label, _, _ in read_packet(bs):
        if kind == "colour" and sb[0] == 0x0E:
            f, c = sb[1] >> 5, colour_hex(sb[1])
            if f in (0, 5, 7):
                return [c] * 5
            return [c if k == f else None for k in range(5)]
        if kind == "colour" and sb[0] == 0x0F:
            f = sb[1] >> 5
            cols = [colour_hex(v) for v in sb[1:1 + f]]
            if f == 2:
                return [cols[0]] + [cols[1]] * 4
            return (cols + [None] * 5)[:5]
    return "own"


# --------------------------------------------------------------------------------------------
# Drawings
# --------------------------------------------------------------------------------------------
KIND_FILL = {"id": "#DDE1E6", "wake": "#C9E6E9", "guard": "#E3D7F2", "e9": "#C7CFDA", "time": "#FFDDA3",
             "colour": "#CFECC3", "motion": "#CDDFFA", "param": "#F2D4EA", "buzz": "#F8CBC4",
             "wait": "#FFEFA3", "store": "#E2E2E2"}
FACE_BG = colors.HexColor("#141920")
FACE_RING = colors.HexColor("#222A34")
LED_OFF = colors.HexColor("#3A434F")
LED_POS = [(0.5, 0.5), (0.745, 0.745), (0.745, 0.255), (0.255, 0.255), (0.255, 0.745)]   # centre, TR, BR, BL, TL


def draw_face(c, x, y, size, leds):
    """The band face with its bottom-left corner at (x, y). leds: five screen colours (None =
    dark), in the band's order: centre, top-right, bottom-right, bottom-left, top-left."""
    own = leds == "own"
    c.saveState()
    c.setFillColor(FACE_BG)
    c.circle(x + size / 2, y + size / 2, size / 2, stroke=0, fill=1)
    c.setFillColor(FACE_RING)
    c.circle(x + size / 2, y + size / 2, size * 0.43, stroke=0, fill=1)
    for k, (px, py) in enumerate(LED_POS):
        r = size * (0.15 if k == 0 else 0.085)
        col = None if own else leds[k]
        cx, cy = x + px * size, y + py * size
        if col:
            c.setFillColor(colors.HexColor(col))
            c.setFillAlpha(0.28)
            c.circle(cx, cy, r * 1.55, stroke=0, fill=1)
            c.setFillAlpha(1)
            c.circle(cx, cy, r, stroke=0, fill=1)
        else:
            c.setFillColor(LED_OFF)
            c.setStrokeColor(colors.HexColor("#5B6573"))
            c.setLineWidth(0.5)
            if own:
                c.setDash(1.2, 1.2)
            c.circle(cx, cy, r, stroke=1, fill=1)
            c.setDash()
    c.restoreState()


class BandFace(Flowable):
    def __init__(self, leds, size=46):
        super().__init__()
        self.leds, self.size = leds, size
        self.width = self.height = size
        self.hAlign = "CENTER"

    def wrap(self, aw, ah):
        return self.size, self.size

    def draw(self):
        draw_face(self.canv, 0, 0, self.size, self.leds)


class FaceOrder(Flowable):
    """The band face, large, with the five LEDs named in the order the bytes use."""

    def __init__(self):
        super().__init__()
        self.width, self.height = FW, 150

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        size = 132
        x0, y0 = (self.width - size) / 2, 9
        leds = [colour_hex(v) for v in (0x1B, 0x15, 0x12, 0x19, 0x04)]
        draw_face(c, x0, y0, size, leds)
        labels = [("LED 0 · centre", "first colour byte · colour slot 1"),
                  ("LED 1 · top-right", "second colour byte · slot 2"),
                  ("LED 2 · bottom-right", "third colour byte · slot 3"),
                  ("LED 3 · bottom-left", "fourth colour byte · slot 4"),
                  ("LED 4 · top-left", "fifth colour byte · slot 5")]
        spots = [(x0 + size + 34, y0 + size / 2 - 3, "start"), (x0 + size + 34, y0 + size * 0.9, "start"),
                 (x0 + size + 34, y0 + size * 0.08, "start"), (x0 - 34, y0 + size * 0.08, "end"),
                 (x0 - 34, y0 + size * 0.9, "end")]
        c.setLineWidth(0.7)
        for k, ((head, sub), (lx, ly, anchor)) in enumerate(zip(labels, spots)):
            px, py = x0 + LED_POS[k][0] * size, y0 + LED_POS[k][1] * size
            c.setStrokeColor(ACCENT)
            edge = lx - 4 if anchor == "start" else lx + 4
            c.line(px, py, edge, ly + 3)
            c.setFillColor(INK)
            c.setFont("Sans-Bold", 8.6)
            (c.drawString if anchor == "start" else c.drawRightString)(lx, ly + 3, head)
            c.setFillColor(MUTED)
            c.setFont("Sans", 7.6)
            (c.drawString if anchor == "start" else c.drawRightString)(lx, ly - 7, sub)


class ByteStrip(Flowable):
    """A packet as a row of byte boxes, coloured by part, each part named underneath."""

    def __init__(self, bs, width=FW, max_cell=17.2):
        super().__init__()
        self.parts = [(p[0], p[1], p[2]) for p in read_packet(bs)]
        n = sum(len(p[0]) for p in self.parts)
        self.cell = min(max_cell, width / n)
        self.width = width
        self.cellh = 15
        self.labels = []
        edges = [-10.0, -10.0, -10.0, -10.0]
        x = 0.0
        for bytes_, kind, label in self.parts:
            x1 = x + len(bytes_) * self.cell
            lw = pdfmetrics.stringWidth(label, "Sans", 6.9)
            cx = (x + x1) / 2
            lx = max(0.0, min(cx - lw / 2, n * self.cell - lw))
            row = 0
            while row < len(edges) - 1 and lx < edges[row] + 5:
                row += 1
            edges[row] = lx + lw
            self.labels.append((x, x1, cx, lx, row, label))
            x = x1
        self.rows = max(l[4] for l in self.labels) + 1
        self.height = self.cellh + 5 + 9.2 * self.rows + 2
        self.spaceBefore, self.spaceAfter = 3, 7

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        top = self.height
        x = 0.0
        size = min(7.4, self.cell * 0.47)
        for bytes_, kind, _ in self.parts:
            for v in bytes_:
                c.setFillColor(colors.HexColor(KIND_FILL[kind]))
                c.setStrokeColor(colors.white)
                c.setLineWidth(1)
                c.rect(x, top - self.cellh, self.cell, self.cellh, stroke=1, fill=1)
                c.setFillColor(INK)
                c.setFont("Mono-Bold", size)
                c.drawCentredString(x + self.cell / 2, top - self.cellh + 4.6, f"{v:02X}")
                x += self.cell
        c.setLineWidth(0.6)
        for x0, x1, cx, lx, row, label in self.labels:
            y = top - self.cellh - 2.6
            c.setStrokeColor(MUTED)
            c.line(x0 + 1.5, y, x1 - 1.5, y)
            ly = y - 3.2 - 9.2 * (row + 1) + 3.4
            if row > 0:
                c.setStrokeColor(RULE)
                c.line(cx, y, cx, ly + 7)
            c.setFillColor(INK)
            c.setFont("Sans", 6.9)
            c.drawString(lx, ly, label)


class IdeaDiagram(Flowable):
    """One packet: the records on the air, then the effect record opened up."""

    def __init__(self):
        super().__init__()
        self.width, self.height = FW, 178

    def wrap(self, aw, ah):
        return self.width, self.height

    def _box(self, x, y, w, h, fill, head, sub=None, size=8.4):
        c = self.canv
        c.setFillColor(colors.HexColor(fill))
        c.setStrokeColor(colors.white)
        c.setLineWidth(1.2)
        c.rect(x, y, w, h, stroke=1, fill=1)
        c.setFillColor(INK)
        c.setFont("Sans-Bold", size)
        c.drawCentredString(x + w / 2, y + h / 2 + (1.5 if sub else -3), head)
        if sub:
            c.setFont("Mono", 6.8)
            c.setFillColor(colors.HexColor("#3D4652"))
            c.drawCentredString(x + w / 2, y + h / 2 - 8, sub)

    def draw(self):
        c = self.canv
        w = self.width
        y1, h = 122, 30
        segs = [(0, 62, "id", "Company id", "83 01", "always"),
                (62, 128, "wake", "Wake record", "CC 04 00 01 00 80", "optional · who is close enough"),
                (190, 104, "guard", "Repeat guard", "E1 00", "optional · play once"),
                (294, w - 294, "e9", "ONE effect record", "E9 …", "the light show")]
        for x, sw, kind, head, sub, cap in segs:
            self._box(x, y1, sw, h, KIND_FILL[kind], head, sub)
            c.setFillColor(MUTED)
            c.setFont("Sans-Italic", 7.4)
            c.drawCentredString(x + sw / 2, y1 + h + 5, cap)
        c.setFillColor(INK)
        c.setFont("Sans-Bold", 8)
        c.drawString(0, y1 + h + 17, "THE PACKET  (one Bluetooth advertisement)")
        # zoom
        y2, h2 = 52, 30
        c.setStrokeColor(RULE)
        c.setLineWidth(0.8)
        c.setDash(2, 2)
        c.line(294, y1, 0, y2 + h2)
        c.line(w, y1, w, y2 + h2)
        c.setDash()
        c.setFont("Sans-Bold", 8)
        c.setFillColor(INK)
        c.drawString(0, y2 + h2 + 6, "INSIDE THE EFFECT RECORD")
        inner = [(0, 34, "e9", "E9", None), (34, 50, "e9", "length", None),
                 (84, 64, "time", "start / hold", "1 byte"), (148, 64, "time", "timing", "1 byte"),
                 (212, 96, "colour", "colours", "0E … / 0F …"), (308, 118, "motion", "motion", "30 · 48 xx · D0 …"),
                 (426, w - 426, "buzz", "buzz", "B0–BB")]
        for x, sw, kind, head, sub in inner:
            self._box(x, y2, sw, h2, KIND_FILL[kind], head, sub, size=8)
        # braces under the inner bar
        c.setStrokeColor(MUTED)
        c.setLineWidth(0.7)
        for x0, x1, text, sub in [(84, 212, "the header: 2 timing bytes", "when it starts, how fast, how long, the fade"),
                                  (212, w, "the program: steps the band runs top to bottom",
                                   "colours first, then motion, then (optionally) the buzz")]:
            c.line(x0 + 2, y2 - 5, x1 - 2, y2 - 5)
            c.line(x0 + 2, y2 - 5, x0 + 2, y2 - 2)
            c.line(x1 - 2, y2 - 5, x1 - 2, y2 - 2)
            c.setFillColor(INK)
            c.setFont("Sans-Bold", 8)
            c.drawCentredString((x0 + x1) / 2, y2 - 17, text)
            c.setFillColor(MUTED)
            c.setFont("Sans", 7.6)
            c.drawCentredString((x0 + x1) / 2, y2 - 28, sub)
        # reading direction
        c.setStrokeColor(ACCENT)
        c.setFillColor(ACCENT)
        c.setLineWidth(1.2)
        c.line(212, y2 - 38, w - 8, y2 - 38)
        p = c.beginPath()
        p.moveTo(w, y2 - 38)
        p.lineTo(w - 8, y2 - 34.5)
        p.lineTo(w - 8, y2 - 41.5)
        p.close()
        c.drawPath(p, stroke=0, fill=1)
        c.setFont("Sans-Italic", 7.4)
        c.drawString(212, y2 - 49, "read once, in this order, the moment the packet arrives")


LAB_ROWS = [
    ("BAND PLAYS THIS · 8.5 S · MOVES|FIVE LEDS · BREATHE · 20 B", "pin",
     "The pinned bar: a small live face, the verdict, one summary line."),
    ("SEND|UNDO|SAVE|COMPARE", "btns", "Always in reach, wherever the page is scrolled (section 2.2)."),
    ("LAST EDITS", "edits", "Your last packets as live faces. Tap one to go back to it."),
    ("EVERYTHING UNDER THIS LINE SCROLLS", "div", ""),
    ("BAND DISPLAY · TAP BAND TO SEND", "top", "The big preview. Tap = send. Press and hold = reset the packet."),
    ("WHAT THE BAND WILL DO", "card", "The verdict on the whole packet, its cautions and its size in bytes."),
    ("1 START FROM|YOUR OWN PACKET", "fold", "Folded: one row with a summary. Replaces the whole packet."),
    ("2 · COLOURS", "sec", "Open. The colour step at the start of the program (and any-colour writes)."),
    ("3 · MOTION", "sec", "Open. The steps between the colours and the buzz; scenes; stored effects."),
    ("4 TIMING|FAST · 5 PLAYS · 1 S FADE", "fold", "The two timing bytes in front of the program."),
    ("5 BUZZ|NONE", "fold", "The last byte of the program (B0–BB)."),
    ("6 WHO GETS IT|NO WAKE · GUARD ON", "fold", "The wake record and the repeat guard in front of the effect."),
    ("7 EVERY STEP|6 STEPS · 14/31 BYTES", "fold", "The program as the band reads it, one row per step."),
    ("8 EVERY PARAMETER|9 SET", "fold", "Adds or changes parameter writes (D0 …) or a built-in's knobs."),
    ("ADD A STEP      UNDO", "btn", "A ready-made step, placed before the buzz. UNDO: back one change."),
    ("HEX OUTPUT  ·  LABEL", "plain", "The packet as hex (type or paste one) and the name it is saved under."),
    ("PACKET INSPECTOR", "plain", "The raw bytes; tap one to edit it."),
    ("SEND      SAVE      TAG", "btn", "SEND transmits. SAVE keeps the packet under MY PRESETS."),
    ("ALL BAND CONTROLS", "plain", "Every instruction, by family. Read one, then ADD TO PACKET."),
    ("MY PRESETS", "plain", "Your saved packets. Tap one to load it into the Lab."),
]

# Rows that show the Lab's quick controls (section 2.11).
QUICK_ROWS = [
    ("PLAYS: PLAYS 5 TIMES|< PREV  NEXT >", "swipe", "Swipe left: the choice before. Right: the one after."),
    ("SPEED: FAST · 50 MS A FRAME|NEXT >", "swipe", "At the first choice only NEXT > shows."),
    ("KNOB · PER-LED OFFSET / CHANCE: 25 % (20)", "rowsld", "A KNOB row and its bar. Drag, lift: applied."),
    ("OSCILLATOR 1 PERIOD: 20 STEPS (0A)", "rowsld", "A time has a bar too. A tap still opens the picker."),
    ("BRIGHTNESS: FOLLOWS OSCILLATOR 1", "rowplain", "A value that follows a driver has no bar."),
    ("+ OSCILLATOR 2: 9", "pick", "8 · EVERY PARAMETER: + marks a folded group …"),
    ("- OSCILLATOR 1: 2 SET", "pick", "… and - the open one. Tap to fold or open."),
]


def LabMap():
    """The LAB tab top to bottom (a sketch of the order, not a screenshot)."""
    return ScreenSketch(LAB_ROWS)


class Chips(Flowable):
    """A row of palette colour chips."""

    def __init__(self, indices, size=8.6, gap=1.6):
        super().__init__()
        self.indices, self.size, self.gap = indices, size, gap
        self.width = len(indices) * (size + gap)
        self.height = size + 1

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        for k, idx in enumerate(self.indices):
            x = k * (self.size + self.gap)
            col = colour_hex(idx)
            c.setStrokeColor(colors.HexColor("#9AA3AE"))
            c.setLineWidth(0.4)
            if col:
                c.setFillColor(colors.HexColor(col))
                c.rect(x, 0, self.size, self.size, stroke=1, fill=1)
            else:
                c.setFillColor(colors.HexColor("#15191F") if idx == 0x1D else colors.white)
                c.rect(x, 0, self.size, self.size, stroke=1, fill=1)
                if idx >= 0x1E:
                    c.setFillColor(INK)
                    c.setFont("Sans-Bold", 5.2)
                    c.drawCentredString(x + self.size / 2, 2.4, "?" if idx == 0x1F else "•")


class PaletteGrid(Flowable):
    """The Lab's PICK A COLOUR grid: 32 blocks, eight to a row, each with its code."""

    def __init__(self, width=FW):
        super().__init__()
        self.width = width
        self.gap = 5
        self.bw = (width - 7 * self.gap) / 8
        self.bh = 26
        self.height = 4 * (self.bh + 12 + self.gap)

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        for i in range(32):
            x = (i % 8) * (self.bw + self.gap)
            y = self.height - (i // 8 + 1) * (self.bh + 12 + self.gap) + 12 + self.gap
            col = colour_hex(i)
            c.setLineWidth(0.6)
            c.setStrokeColor(colors.HexColor("#9AA3AE"))
            if col:
                c.setFillColor(colors.HexColor(col))
                c.rect(x, y, self.bw, self.bh, stroke=1, fill=1)
            else:
                c.setFillColor(colors.HexColor("#15191F"))
                c.rect(x, y, self.bw, self.bh, stroke=1, fill=1)
                mark = {0x1D: "off", 0x1E: "OWN", 0x1F: "RND"}[i]
                c.setFillColor(colors.HexColor("#FFB000"))
                c.setFont("Mono-Bold", 7.6)
                c.drawCentredString(x + self.bw / 2, y + self.bh / 2 - 2.6, mark)
            c.setFillColor(INK)
            c.setFont("Mono-Bold", 7.6)
            c.drawString(x, y - 9.4, f"{i:02X}")
            c.setFont("Sans", 6.6)
            c.setFillColor(MUTED)
            c.drawString(x + 13, y - 9.4, COLOUR_NAME[i])


class TimingStrip(Flowable):
    """One effect from start to end: the start delay, each pass of 30 frames, the fade."""

    def __init__(self, timing, width=FW * 0.78, show_hold=False):
        super().__init__()
        self.t = timing
        self.width, self.height = width, 40
        self.spaceAfter = 6

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        start, hold, speed, fade, plays = self.t
        d, p, f = start * 20, SPEED_MS[speed] * 30, HOLD_MS[fade]
        total = d + p * plays + f
        scale = self.width / total
        y, h = 17, 15
        x = 0.0
        if d:
            c.setFillColor(colors.HexColor("#E3E6EA"))
            c.rect(x, y, d * scale, h, stroke=0, fill=1)
            x += d * scale
        for k in range(plays):
            c.setFillColor(colors.HexColor("#FFC766" if k % 2 == 0 else "#FFDDA3"))
            c.setStrokeColor(colors.white)
            c.setLineWidth(0.8)
            c.rect(x, y, p * scale, h, stroke=1, fill=1)
            if p * scale > 9:
                c.setFillColor(INK)
                c.setFont("Sans-Bold", 6.8)
                c.drawCentredString(x + p * scale / 2, y + 4.6, str(k + 1))
            x += p * scale
        if f:
            path = c.beginPath()
            path.moveTo(x, y)
            path.lineTo(x, y + h)
            path.lineTo(x + f * scale, y)
            path.close()
            c.setFillColor(colors.HexColor("#F0A93B"))
            c.drawPath(path, stroke=0, fill=1)
        c.setStrokeColor(MUTED)
        c.setLineWidth(0.6)
        c.line(0, y - 2, self.width, y - 2)
        c.setFillColor(MUTED)
        c.setFont("Sans", 7.2)
        c.drawString(0, 4, "0 s")
        c.drawRightString(self.width, 4, seconds(total) + " in all")
        c.setFillColor(INK)
        c.setFont("Sans", 7.2)
        label = (f"{'start delay ' + seconds(d) + '  ·  ' if d else ''}{plays} × {seconds(p)} "
                 f"{'pass' if plays == 1 else 'passes'}{'  ·  fade ' + seconds(f) if f else ''}")
        c.drawCentredString(self.width / 2, 4, label)


class SceneStrip(Flowable):
    """A looping scene sequence: blocks in each scene's colour, as wide as it is long."""

    def __init__(self, scenes, loops=3, width=FW * 0.78):
        super().__init__()
        self.scenes, self.loops = scenes, loops       # [(palette index, tenths of a second)]
        self.width, self.height = width, 38
        self.spaceAfter = 6

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        one = sum(t for _, t in self.scenes)
        scale = (self.width - 26) / (one * self.loops)
        x, y, h = 0.0, 16, 15
        for n in range(self.loops):
            for idx, t in self.scenes:
                c.setFillColor(colors.HexColor(colour_hex(idx) or "#15191F"))
                c.setStrokeColor(colors.white)
                c.setLineWidth(0.8)
                c.rect(x, y, t * scale, h, stroke=1, fill=1)
                if n == 0:
                    c.setFillColor(INK)
                    c.setFont("Sans", 7)
                    c.drawCentredString(x + t * scale / 2, 5, seconds(t * 100))
                x += t * scale
            if n == 0:
                c.setStrokeColor(MUTED)
                c.setLineWidth(0.6)
                c.line(x, y - 4, x, y + h + 4)
        c.setFillColor(MUTED)
        c.setFont("Sans-Bold", 9)
        c.drawString(x + 5, y + 4, "…")
        c.setFont("Sans-Italic", 7.2)
        c.drawString(one * scale + 6, 5, "then round again, for as long as the effect plays")


class BuzzStrip(Flowable):
    """A buzz pattern on a time line: bar height = motor strength."""

    def __init__(self, pulses, span_ms=2100, width=178, height=15):
        super().__init__()
        self.pulses, self.span = pulses, span_ms
        self.width, self.height = width, height

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        scale = self.width / self.span
        c.setStrokeColor(RULE)
        c.setLineWidth(0.5)
        c.line(0, 0.5, self.width, 0.5)
        for ms in range(0, self.span + 1, 500):
            c.line(ms * scale, 0.5, ms * scale, -1.6)
        x = 0.0
        c.setFillColor(colors.HexColor("#C2410C"))
        for ms, strength in self.pulses:
            if strength > 0:
                c.rect(x, 0.8, max(ms * scale, 0.6), (self.height - 1.5) * strength / 255, stroke=0, fill=1)
            x += ms * scale


class OscSketch(Flowable):
    """The oscillator shapes, two cycles each (sketches)."""

    def __init__(self):
        super().__init__()
        self.width, self.height = FW, 104

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        rnd = random.Random(7)
        pulses = [rnd.random() < 0.45 for _ in range(12)]
        knots = [rnd.random() for _ in range(9)]
        walk = [0.5]
        for _ in range(60):
            walk.append(min(1, max(0, walk[-1] + (-0.035 if rnd.random() < 0.7 else 0.08))))

        def frac(x):
            return x - math.floor(x)

        def noise(x):
            k = min(int(x * 4), 7)
            t = x * 4 - k
            t = t * t * (3 - 2 * t)
            return knots[k] * (1 - t) + knots[k + 1] * t

        shapes = [("02", "Sine", lambda x: 0.5 + 0.5 * math.sin(2 * math.pi * x)),
                  ("09", "Triangle", lambda x: 1 - abs(2 * frac(x) - 1)),
                  ("06", "Saw (ramp up)", lambda x: frac(x)),
                  ("07", "Square (on / off)", lambda x: 1.0 if frac(x) < 0.5 else 0.0),
                  ("04", "Half sine (bumps)", lambda x: math.sin(math.pi * frac(x))),
                  ("05", "Cosine", lambda x: 0.5 + 0.5 * math.cos(2 * math.pi * x)),
                  ("08", "Random pulses", lambda x: 1.0 if pulses[min(int(x * 6), 11)] else 0.0),
                  ("0A", "Smooth noise", noise),
                  ("0B", "Random walk", lambda x: walk[min(int(x * 30), 60)])]
        need([n for _, n, _ in shapes] == [SHAPE_NAME[int(cde, 16)] for cde, _, _ in shapes], "oscillator shapes")
        cols, gap = 5, 10
        w = (self.width - (cols - 1) * gap) / cols
        h = 26
        for k, (code, name, fn) in enumerate(shapes):
            x0 = (k % cols) * (w + gap)
            y0 = self.height - (k // cols + 1) * 52 + 18
            c.setFillColor(colors.HexColor("#F5F6F8"))
            c.rect(x0, y0 - 2, w, h + 4, stroke=0, fill=1)
            c.setStrokeColor(TEAL)
            c.setLineWidth(1.1)
            path = c.beginPath()
            n = 120
            for s in range(n + 1):
                x = 2.0 * s / n
                v = fn(min(x, 1.9999))
                px, py = x0 + 3 + (w - 6) * s / n, y0 + v * h
                if s == 0:
                    path.moveTo(px, py)
                else:
                    path.lineTo(px, py)
            c.drawPath(path, stroke=1, fill=0)
            c.setFillColor(INK)
            c.setFont("Mono-Bold", 7.4)
            c.drawString(x0, y0 - 12, code)
            c.setFont("Sans", 7.4)
            c.drawString(x0 + 13, y0 - 12, name)


# --------------------------------------------------------------------------------------------
# The band preview styles: a port of BandFaceRender.build / render (SETTINGS → BAND PREVIEW), so
# the little faces in section 13 are worked out the way the app works them out.
# --------------------------------------------------------------------------------------------
def _clamp(v):
    return 0.0 if v < 0 else (1.0 if v > 1 else v)


def _rgb01(col):
    if not col:
        return (0.0, 0.0, 0.0)
    return tuple(int(col[k:k + 2], 16) / 255.0 for k in (1, 3, 5))


def star_art(u, v):
    """A stand-in for "my image": a soft five-point star, coverage 0...1 (u, v in -1...1)."""
    r = math.hypot(u, v)
    a = (math.atan2(u, -v) % (2 * math.pi / 5)) - math.pi / 5
    edge = 0.36 / math.cos(abs(a) * 1.72)
    return _clamp(1.15 - r / min(0.95, edge)) if r < 1 else 0.0


_FACE_CACHE = {}


def face_cells(leds, n=34, kind="glow", spread=0.5, ring=0.5, gain=0.5, sil="none", sil_opacity=0.6,
               sil_size=0.25, stencil=False, invert=False, cut=0.5, hardness=0.0, backlight=0.6, body=True,
               art=None):
    """n rows of n (r, g, b) bytes for five LED colours (centre, top-right, bottom-right,
    bottom-left, top-left; None = off)."""
    key = (tuple(leds), n, kind, spread, ring, gain, sil, sil_opacity, sil_size, stencil, invert, cut, hardness,
           backlight, body, art)
    if key in _FACE_CACHE:
        return _FACE_CACHE[key]
    lc = [_rgb01(c_) for c_ in leds]
    c = (n - 1) / 2.0
    off = n * 0.264
    centres = [(c, c), (c + off, c - off), (c + off, c + off), (c - off, c + off), (c - off, c - off)]
    half, radius, unit = n * 0.417, n * 0.16, n / 360.0
    spr = 0.45 + 1.1 * _clamp(spread)
    sil_scale = 0.5 + 2.4 * _clamp(sil_size)
    ring_w = (10.0 + 40.0 * _clamp(ring)) * unit
    g_out = 0.7 + 1.8 * _clamp(gain)
    t = _clamp(sil_opacity)

    def gauss(x, y, p, sigma):
        return math.exp(-((x - p[0]) ** 2 + (y - p[1]) ** 2) / (2 * sigma * sigma))

    def classic(x, y, scale, shrink=0.0):
        u = n / 360.0 * scale

        def disc(px, py, r):
            return _clamp(r - math.hypot(x - px, y - py) + 0.5)
        return max(disc(c, c + 10 * u, 34 * u - shrink), disc(c - 32 * u, c - 28 * u, 21 * u - shrink),
                   disc(c + 32 * u, c - 28 * u, 21 * u - shrink))

    rows = []
    for yy in range(n):
        row = []
        for xx in range(n):
            x, y = float(xx), float(yy)
            dx = max(abs(x - c) - (half - radius), 0)
            dy = max(abs(y - c) - (half - radius), 0)
            d = math.hypot(dx, dy) - radius
            inside = _clamp(0.5 - d)
            m = 0.0
            if sil == "classic":
                m = classic(x, y, sil_scale)
            elif sil == "rings":
                m = max(0.0, classic(x, y, sil_scale) - classic(x, y, sil_scale, max(1.6, n * 0.035)))
            elif sil == "custom" and art is not None:
                k = sil_scale * 0.9 * (n / 2.0)
                m = art((x - c) / k, (y - c) / k)
            if sil != "none":
                if hardness > 0:
                    steep = 1 + 40 * hardness * hardness
                    m = _clamp((m - min(0.98, max(0.02, 1 - cut))) * steep + 0.5)
                if invert:
                    m = 1 - m
            inner = _clamp((-d - ring_w) / 1.6) if kind == "puck" else 0.0
            mask = m * inside
            base = inside * 0.035 if body else 0.0
            col = [base, base, base]
            back = [0.0, 0.0, 0.0]
            direct = [0.0, 0.0, 0.0]
            for k in range(5):
                w = 0.0
                if kind == "glow":
                    w = (gauss(x, y, centres[k], 46 * unit * spr) + 0.9 * gauss(x, y, centres[k], 14 * unit)) * inside
                elif kind == "ring":
                    if k == 0:
                        w = 0.55 * gauss(x, y, centres[0], 40 * unit * spr) * inside
                    else:
                        band = _clamp((d + ring_w) / 2.0) * _clamp(0.5 - d)
                        w = 1.7 * band * gauss(x, y, centres[k], 95 * unit * spr)
                elif kind == "puck":
                    if k > 0:
                        band = _clamp((d + ring_w) / 1.6) * _clamp(0.5 - d)
                        w = 1.9 * band * gauss(x, y, centres[k], 105 * unit * spr)
                elif kind == "frosted":
                    w = (0.75 * gauss(x, y, centres[k], 60 * unit * spr) if k == 0
                         else 0.95 * gauss(x, y, centres[k], 80 * unit * spr)) * inside
                bw = 0.0
                if kind == "puck":
                    bw = ((0.35 + 1.25 * backlight) * gauss(x, y, centres[0], 78 * unit * spr) if k == 0
                          else (0.75 - 0.5 * backlight) * gauss(x, y, centres[k], 70 * unit * spr))
                dw = (1.5 * gauss(x, y, centres[k], 17 * unit) + 0.35 * gauss(x, y, centres[k], 46 * unit)) * inside
                for ch in range(3):
                    col[ch] += w * lc[k][ch]
                    back[ch] += bw * lc[k][ch]
                    direct[ch] += dw * lc[k][ch]
            if kind == "puck":
                art_m = 0.0 if sil == "none" else mask
                through = (art_m + (1 - art_m) * (1 - t)) * inner
                col = [col[ch] + back[ch] * through for ch in range(3)]
            elif sil != "none":
                if stencil:
                    through = (1 - t) * (1 - mask)
                    col = [col[ch] * through + mask * (direct[ch] + 0.35 * col[ch]) for ch in range(3)]
                else:
                    mm = mask * t
                    col = [col[ch] * (1 - mm) + mm * lc[0][ch] * 1.1 for ch in range(3)]
            row.append(tuple(max(0, min(255, int(round((1 - math.exp(-v * g_out)) * 255)))) for v in col))
        rows.append(row)
    _FACE_CACHE[key] = rows
    return rows


def draw_cells(c, x, y, w, h, cells, round_=0.0):
    """A face from face_cells in the box (x, y, w, h), on black."""
    n = len(cells)
    c.saveState()
    c.setFillColor(colors.black)
    c.roundRect(x, y, w, h, round_, stroke=0, fill=1)
    if round_:
        clip = c.beginPath()
        clip.roundRect(x, y, w, h, round_)
        c.clipPath(clip, stroke=0, fill=0)
    cw, ch = w / n, h / n
    for yy, row in enumerate(cells):
        for xx, (r, g, b) in enumerate(row):
            if r + g + b < 14:
                continue
            c.setFillColorRGB(r / 255.0, g / 255.0, b / 255.0)
            c.rect(x + xx * cw, y + h - (yy + 1) * ch, cw + 0.25, ch + 0.25, stroke=0, fill=1)
    c.restoreState()


class FaceRow(Flowable):
    """A row of band faces in the BAND PREVIEW styles, each with a title and a line under it.
    items: (title, line, kwargs for face_cells, or "dots")."""

    def __init__(self, items, size=74, leds=None, watch=False):
        super().__init__()
        self.items, self.size, self.leds, self.watch = items, size, leds, watch
        self.width = FW
        self.lines = max(len(i[1].split("\n")) for i in items)
        self.height = size * (1.2 if watch else 1.0) + 13 + 9 * self.lines + 4
        self.spaceBefore, self.spaceAfter = 4, 6

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        n = len(self.items)
        slot = self.width / n
        leds = self.leds or [colour_hex(v) for v in (0x1B, 0x15, 0x12, 0x19, 0x04)]
        fh = self.size * (1.2 if self.watch else 1.0)
        for k, (title, line, kw) in enumerate(self.items):
            x = k * slot + (slot - self.size) / 2
            y = self.height - fh
            if kw == "dots":
                c.setFillColor(colors.black)
                c.roundRect(x, y, self.size, fh, 6, stroke=0, fill=1)
                draw_face(c, x + 3, y + 3, self.size - 6, leds)
            else:
                draw_cells(c, x, y, self.size, fh, face_cells(tuple(leds), **kw), round_=14 if self.watch else 6)
            c.setFillColor(INK)
            c.setFont("Sans-Bold", 7.9)
            c.drawCentredString(k * slot + slot / 2, y - 10, title)
            c.setFillColor(MUTED)
            c.setFont("Sans", 7.1)
            for j, part in enumerate(line.split("\n")):
                c.drawCentredString(k * slot + slot / 2, y - 19.5 - 9 * j, part)


# --------------------------------------------------------------------------------------------
# Sketches of the VFD screens (the order of the rows, not screenshots)
# --------------------------------------------------------------------------------------------
VFD_BG = colors.HexColor("#0B0906")
VFD_AMBER = colors.HexColor("#FFB000")
VFD_DIM = colors.HexColor("#8A5E00")


class ScreenSketch(Flowable):
    """A VFD screen top to bottom, with a note beside each row. rows: (text, kind, note); kind:
    top (the band display) · card · btn · sec (title with a ?) · hi (bright text) · plain (dim
    text) · tog (a switch) · sld (a slider) · face (a list row with a small band face) · pin, btns,
    edits, div (the Lab's pinned bar, its buttons, LAST EDITS, the line the page scrolls under) ·
    fold (a folded section: title|summary) · swipe, pick (a picker row, a hint at its right) ·
    rowsld, rowplain (a setting row with / without its bar) · gls (GRID / LIST / SEARCH)."""

    TALL = {"pin": 1.75, "div": 0.8}       # rows that are not one row high

    def __init__(self, rows, panel=196, rowh=17.4):
        super().__init__()
        self.rows, self.rowh, self.panel = rows, rowh, panel
        self.width = FW
        self.height = sum(self.TALL.get(k, 1.0) for _, k, _ in rows) * rowh + 16

    def _tri(self, x, y, down, colour):
        """A fold mark: a small triangle pointing down (open) or right (folded)."""
        c = self.canv
        c.setFillColor(colour)
        p = c.beginPath()
        if down:
            p.moveTo(x, y + 4.6)
            p.lineTo(x + 5, y + 4.6)
            p.lineTo(x + 2.5, y + 0.6)
        else:
            p.moveTo(x + 0.6, y + 5.2)
            p.lineTo(x + 0.6, y)
            p.lineTo(x + 4.6, y + 2.6)
        p.close()
        c.drawPath(p, stroke=0, fill=1)

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        amber, dim = VFD_AMBER, VFD_DIM
        demo = [colour_hex(v) for v in (0x1B, 0x15, 0x12, 0x19, 0x04)]
        c.setFillColor(VFD_BG)
        c.roundRect(0, 0, self.panel, self.height, 7, stroke=0, fill=1)
        y = self.height - 8
        mid = colors.HexColor("#C98A00")
        for text, kind, note in self.rows:
            rh = self.rowh * self.TALL.get(kind, 1.0)
            y -= rh
            ty = y + 5
            if kind == "pin":
                # the Lab's pinned bar: a small live face, the verdict, one summary line
                size = rh - 5
                draw_face(c, 8, y + 2.5, size, demo)
                head, _, line = text.partition("|")
                c.setFillColor(amber)
                c.setFont("Mono-Bold", 6.6)
                c.drawString(14 + size, y + rh - 12.5, head)
                c.setFillColor(dim)
                c.drawString(14 + size, y + rh - 22, line)
                ty = y + rh - 12.5
            elif kind == "btns":
                x = 8
                for k, label in enumerate(text.split("|")):
                    bw = pdfmetrics.stringWidth(label, "Mono-Bold", 6.6) + 11
                    c.setStrokeColor(amber if k == 0 else dim)
                    c.setFillColor(amber)
                    c.setLineWidth(0.6)
                    c.rect(x, y + 1.8, bw, self.rowh - 4.4, stroke=1, fill=1 if k == 0 else 0)
                    c.setFillColor(VFD_BG if k == 0 else amber)
                    c.setFont("Mono-Bold", 6.6)
                    c.drawCentredString(x + bw / 2, ty, label)
                    x += bw + 4
            elif kind == "edits":
                c.setFillColor(dim)
                c.setFont("Mono-Bold", 6.6)
                c.drawString(9, ty, text)
                x = 15 + pdfmetrics.stringWidth(text, "Mono-Bold", 6.6)
                size = self.rowh - 5
                for k, leds in enumerate(EDIT_FACES):
                    draw_face(c, x, y + 2.5, size, leds)
                    if k == len(EDIT_FACES) - 1:
                        c.setStrokeColor(amber)
                        c.setLineWidth(0.6)
                        c.rect(x - 1.6, y + 0.9, size + 3.2, size + 3.2, stroke=1, fill=0)
                    x += size + 6
            elif kind == "div":
                c.setStrokeColor(dim)
                c.setLineWidth(0.6)
                c.line(7, y + rh - 3, self.panel - 7, y + rh - 3)
                c.setFillColor(dim)
                c.setFont("Mono", 5.4)
                c.drawCentredString(self.panel / 2, y + 2.2, text)
            elif kind == "fold":
                left, _, right = text.partition("|")
                c.setStrokeColor(dim)
                c.setLineWidth(0.5)
                c.rect(7, y + 1.4, self.panel - 14, self.rowh - 3.6, stroke=1, fill=0)
                self._tri(11, ty - 0.2, False, dim)
                c.setFillColor(amber)
                c.setFont("Mono-Bold", 6.6)
                c.drawString(19, ty, left)
                c.setFillColor(mid)
                c.setFont("Mono-Bold", 6.2)
                c.drawRightString(self.panel - 11, ty, right)
            elif kind in ("swipe", "pick"):
                left, _, right = text.partition("|")
                bw = pdfmetrics.stringWidth(left, "Mono-Bold", 6.6) + 20
                c.setStrokeColor(dim)
                c.setLineWidth(0.5)
                c.rect(7, y + 1.4, bw, self.rowh - 3.6, stroke=1, fill=0)
                c.setFillColor(amber)
                c.setFont("Mono-Bold", 6.6)
                c.drawString(12, ty, left)
                c.setFillColor(dim)
                for sign in (1, -1):                      # the picker's up / down mark
                    p = c.beginPath()
                    p.moveTo(bw - 3, ty + 2.6 + sign * 0.9)
                    p.lineTo(bw + 2, ty + 2.6 + sign * 0.9)
                    p.lineTo(bw - 0.5, ty + 2.6 + sign * 3.6)
                    p.close()
                    c.drawPath(p, stroke=0, fill=1)
                if right:
                    c.setFont("Mono-Bold", 6.2)
                    c.drawRightString(self.panel - 9, ty, right)
            elif kind in ("rowsld", "rowplain"):
                c.setStrokeColor(dim)
                c.setLineWidth(0.5)
                c.rect(7, y + 1.4, self.panel - 14, self.rowh - 3.6, stroke=1, fill=0)
                c.setFillColor(amber if text.startswith("KNOB") or kind == "rowsld" else mid)
                c.setFont("Mono-Bold", 6.2)
                c.drawString(12, ty, text)
                if kind == "rowsld":
                    bar = 50
                    x0 = self.panel - 11 - bar
                    c.setFillColor(dim)
                    c.rect(x0, y + 5.4, bar, 3.4, stroke=0, fill=1)
                    c.setFillColor(amber)
                    c.rect(x0, y + 5.4, bar * 0.26, 3.4, stroke=0, fill=1)
                    c.rect(x0 + bar * 0.26 - 1, y + 3.4, 2, 7.4, stroke=0, fill=1)
            elif kind == "gls":
                # the TX library bar: GRID / LIST (the one showing is solid) and the search box
                x = 8
                for k, label in enumerate(("GRID", "LIST")):
                    bw = pdfmetrics.stringWidth(label, "Mono-Bold", 6.6) + 11
                    on = label == text
                    c.setStrokeColor(amber if on else dim)
                    c.setFillColor(amber)
                    c.setLineWidth(0.6)
                    c.rect(x, y + 1.8, bw, self.rowh - 4.4, stroke=1, fill=1 if on else 0)
                    c.setFillColor(VFD_BG if on else amber)
                    c.setFont("Mono-Bold", 6.6)
                    c.drawCentredString(x + bw / 2, ty, label)
                    x += bw + 4
                c.setStrokeColor(dim)
                c.rect(x, y + 1.8, self.panel - 8 - x, self.rowh - 4.4, stroke=1, fill=0)
                c.setFillColor(dim)
                c.setFont("Mono-Bold", 6.6)
                c.drawString(x + 5, ty, "SEARCH…")
            elif kind == "top":
                draw_face(c, 7, y + 0.6, self.rowh - 1.4, demo)
                c.setFillColor(dim)
                c.setFont("Mono-Bold", 6.6)
                c.drawString(28, ty, text)
                c.setStrokeColor(dim)
                c.setLineWidth(0.5)
                c.line(7, y - 1.2, self.panel - 7, y - 1.2)
            elif kind == "face":
                draw_face(c, 8, y + 1.6, self.rowh - 3.4, demo)
                left, _, right = text.partition("|")
                c.setFillColor(amber)
                c.setFont("Mono-Bold", 6.6)
                c.drawString(26, ty, left)
                c.setFillColor(dim)
                c.drawRightString(self.panel - 9, ty, right)
                c.setStrokeColor(dim)
                c.setLineWidth(0.4)
                c.line(7, y + 0.4, self.panel - 7, y + 0.4)
            elif kind in ("card", "btn"):
                c.setStrokeColor(amber if kind == "card" else dim)
                c.setLineWidth(0.6)
                c.rect(7, y + 1.4, self.panel - 14, self.rowh - 3.6, stroke=1, fill=0)
                c.setFillColor(amber)
                c.setFont("Mono-Bold", 6.6)
                c.drawString(12, ty, text)
            elif kind == "tog":
                c.setFillColor(amber)
                c.setFont("Mono-Bold", 6.8)
                c.drawString(9, ty, text)
                c.setStrokeColor(dim)
                c.setLineWidth(0.5)
                c.rect(self.panel - 27, y + 3.2, 18, 9, stroke=1, fill=0)
                c.rect(self.panel - 18, y + 3.2, 9, 9, stroke=0, fill=1)
            elif kind == "sld":
                c.setFillColor(dim)
                c.setFont("Mono-Bold", 6.8)
                c.drawString(9, ty, text)
                x0 = 14 + pdfmetrics.stringWidth(text, "Mono-Bold", 6.8)
                c.setFillColor(dim)
                c.rect(x0, y + 5.6, self.panel - 9 - x0, 3.2, stroke=0, fill=1)
                c.setFillColor(amber)
                c.rect(x0, y + 5.6, (self.panel - 9 - x0) * 0.42, 3.2, stroke=0, fill=1)
            else:
                c.setFillColor(amber if kind in ("sec", "hi") else dim)
                c.setFont("Mono-Bold", 6.8)
                c.drawString(18 if kind == "sec" else 9, ty, text)
                if kind == "sec":
                    self._tri(9, ty, True, dim)
                    c.setStrokeColor(dim)
                    c.setLineWidth(0.5)
                    c.rect(self.panel - 19, y + 2.6, 10, 10, stroke=1, fill=0)
                    c.setFont("Mono", 6.6)
                    c.drawCentredString(self.panel - 14, ty, "?")
            if note:
                c.setStrokeColor(RULE)
                c.setLineWidth(0.5)
                c.line(self.panel + 4, ty + 2.4, self.panel + 14, ty + 2.4)
                c.setFillColor(INK)
                c.setFont("Sans", 7.9)
                c.drawString(self.panel + 18, ty, note)


class TabBar(Flowable):
    """The ten tabs as the VFD theme lays them out: two rows of five."""

    def __init__(self, marked=()):
        super().__init__()
        self.marked = marked
        self.width, self.height = FW, 52
        self.spaceAfter = 4

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        w = FW * 0.74
        x0 = (FW - w) / 2
        c.setFillColor(VFD_BG)
        c.roundRect(x0, 0, w, self.height, 7, stroke=0, fill=1)
        cw, chh = (w - 16) / 5, (self.height - 14) / 2
        for k, label in enumerate(TAB_LABELS):
            x = x0 + 8 + (k % 5) * cw
            y = self.height - 7 - (k // 5 + 1) * chh
            on = label in self.marked
            c.setStrokeColor(VFD_AMBER if on else VFD_DIM)
            c.setLineWidth(0.9 if on else 0.5)
            c.rect(x + 1.5, y + 1.5, cw - 3, chh - 3, stroke=1, fill=0)
            c.setFillColor(VFD_AMBER if on else VFD_DIM)
            c.setFont("Mono-Bold", 8.2)
            c.drawCentredString(x + cw / 2, y + chh / 2 - 3, label)


class LabPictures(Flowable):
    """How 8 · EVERY PARAMETER draws colour slots, gradients and patterns (sketches)."""

    def __init__(self):
        super().__init__()
        self.width, self.height = FW, 112
        self.spaceBefore, self.spaceAfter = 4, 4

    def wrap(self, aw, ah):
        return self.width, self.height

    def _panel(self, x, w):
        c = self.canv
        c.setFillColor(VFD_BG)
        c.roundRect(x, 0, w, self.height, 6, stroke=0, fill=1)

    def _text(self, x, y, s, bright=True, size=6.2):
        c = self.canv
        c.setFillColor(VFD_AMBER if bright else VFD_DIM)
        c.setFont("Mono-Bold", size)
        c.drawString(x, y, s)

    def draw(self):
        c = self.canv
        gap = 8
        w = (self.width - 2 * gap) / 3
        top = self.height - 12
        # colour slots
        self._panel(0, w)
        self._text(7, top, "▾ COLOUR SLOTS (RGB)", False)
        slots = [(0x1B, "CENTRE"), (0x15, "TOP-R"), (0x12, "BOT-R"), (0x19, "BOT-L"), (0x04, "TOP-L")]
        for k, (idx, who) in enumerate(slots):
            y = top - 14 - k * 13
            c.setStrokeColor(VFD_DIM)
            c.setLineWidth(0.4)
            c.rect(9, y - 2.5, w - 16, 11, stroke=1, fill=0)
            c.setFillColor(colors.HexColor(colour_hex(idx)))
            c.rect(11, y - 0.8, 13, 7.6, stroke=0, fill=1)
            self._text(28, y, f"SLOT {k + 1} {colour_hex(idx)} · {who}", True, 5.6)
        y = top - 14 - 5 * 13 - 3
        self._text(9, y, "TOGETHER", False, 5.8)
        bw = (w - 60) / 5
        for k, (idx, _) in enumerate(slots):
            c.setFillColor(colors.HexColor(colour_hex(idx)))
            c.rect(50 + k * bw, y - 1.5, bw, 8, stroke=0, fill=1)
        # gradients
        x0 = w + gap
        self._panel(x0, w)
        self._text(x0 + 7, top, "▾ GRADIENTS", False)
        sel, cols = GRADIENTS[2]
        c.setStrokeColor(VFD_DIM)
        c.rect(x0 + 9, top - 30, w - 16, 21, stroke=1, fill=0)
        self._text(x0 + 13, top - 17, f"GRADIENT 1: BUILT-IN GRADIENT {(sel & 0x7F) + 1}", True, 5.6)
        sw = (w - 24) / len(cols)
        for k, idx in enumerate(cols):
            c.setFillColor(colors.HexColor(colour_hex(idx) or "#15191F"))
            c.rect(x0 + 13 + k * sw, top - 27.5, sw + 0.2, 6, stroke=0, fill=1)
        self._text(x0 + 9, top - 43, "YOUR GRADIENT A · 5 COLOURS", True, 5.6)
        bw = (w - 16 - 4 * 3) / 5
        for k, idx in enumerate(RAINBOW5):
            bx = x0 + 9 + k * (bw + 3)
            c.setFillColor(colors.HexColor(colour_hex(idx)))
            c.rect(bx, top - 60, bw, 12, stroke=0, fill=1)
            c.setFillColor(VFD_AMBER)
            c.setFont("Mono-Bold", 5.6)
            c.drawCentredString(bx + bw / 2, top - 68, f"{idx:02X}")
        for k, label in enumerate(("ADD COLOUR", "REMOVE LAST")):
            bx = x0 + 9 + k * 66
            c.setStrokeColor(VFD_DIM)
            c.rect(bx, top - 86, 60, 11, stroke=1, fill=0)
            self._text(bx + 4, top - 83, label, True, 5.6)
        # patterns
        x0 = 2 * (w + gap)
        self._panel(x0, w)
        self._text(x0 + 7, top, "▾ SEQUENCES (PATTERNS)", False)
        self._text(x0 + 9, top - 15, "BIT PATTERN 1 · 8 STEPS", True, 5.6)
        cw = (w - 16 - 7 * 2) / 8
        for k in range(8):
            bx = x0 + 9 + k * (cw + 2)
            if 0xAA & (0x80 >> k):
                c.setFillColor(VFD_AMBER)
                c.rect(bx, top - 32, cw, 12, stroke=0, fill=1)
            else:
                c.setStrokeColor(VFD_DIM)
                c.rect(bx, top - 32, cw, 12, stroke=1, fill=0)
        self._text(x0 + 9, top - 47, "VALUE LIST 1 · 8 STEPS", True, 5.6)
        for k, level in enumerate((0x20, 0x60, 0xA0, 0xFF, 0xA0, 0x60, 0x20, 0x00)):
            bx = x0 + 9 + k * (cw + 2)
            c.setStrokeColor(VFD_DIM)
            c.rect(bx, top - 64, cw, 12, stroke=1, fill=0)
            if level:
                c.setFillColor(VFD_AMBER)
                c.rect(bx + 0.8, top - 63.2, cw - 1.6, 10.4 * level / 255, stroke=0, fill=1)
        c.setStrokeColor(VFD_DIM)
        c.rect(x0 + 9, top - 86, 96, 11, stroke=1, fill=0)
        self._text(x0 + 13, top - 83, "BRIGHTNESS FOLLOWS IT", True, 5.6)


EDIT_FACES = [[colour_hex(v) for v in row] for row in (
    (0x16, 0x16, 0x16, 0x16, 0x16), (0x1B, 0x15, 0x15, 0x15, 0x15), (0x08, 0x16, 0x08, 0x16, 0x08),
    (0x1B, 0x15, 0x12, 0x19, 0x04))]


def _vfd_button(c, x, y, label, solid=False, w=None, size=6.2, h=11.5):
    """A VFD button with its bottom-left corner at (x, y). Returns its width."""
    bw = w or pdfmetrics.stringWidth(label, "Mono-Bold", size) + 11
    c.setStrokeColor(VFD_AMBER if solid else VFD_DIM)
    c.setFillColor(VFD_AMBER)
    c.setLineWidth(0.6)
    c.rect(x, y, bw, h, stroke=1, fill=1 if solid else 0)
    c.setFillColor(VFD_BG if solid else VFD_AMBER)
    c.setFont("Mono-Bold", size)
    c.drawCentredString(x + bw / 2, y + h / 2 - size * 0.36, label)
    return bw


class PinCompareSketch(Flowable):
    """The Lab's pinned bar with LAST EDITS, and the COMPARE page (sketches)."""

    def __init__(self):
        super().__init__()
        self.width, self.height = FW, 154
        self.spaceBefore, self.spaceAfter = 4, 4

    def wrap(self, aw, ah):
        return self.width, self.height

    def _text(self, x, y, s, colour, size=6.4, centre=False):
        c = self.canv
        c.setFillColor(colour)
        c.setFont("Mono-Bold", size)
        (c.drawCentredString if centre else c.drawString)(x, y, s)

    def draw(self):
        c = self.canv
        H = self.height
        gap = 10
        w = (self.width - gap) / 2
        mid = colors.HexColor("#C98A00")
        five = [colour_hex(v) for v in RAINBOW5]
        # ---- the pinned bar ----
        c.setFillColor(VFD_BG)
        c.roundRect(0, 0, w, H, 6, stroke=0, fill=1)
        size = 38
        draw_face(c, 9, H - 10 - size, size, five)
        tx = 9 + size + 8
        self._text(tx, H - 19, "BAND PLAYS THIS · 8.5 S · MOVES", VFD_AMBER)
        self._text(tx, H - 29, "FIVE LEDS · BREATHE · 20 B", VFD_DIM)
        x = tx
        for k, label in enumerate(("SEND", "UNDO", "SAVE", "COMPARE")):
            x += _vfd_button(c, x, H - 48, label, solid=k == 0) + 4
        y = H - 72
        self._text(9, y + 4, "LAST EDITS", VFD_DIM)
        x = 9 + pdfmetrics.stringWidth("LAST EDITS", "Mono-Bold", 6.4) + 9
        faces = EDIT_FACES[:3] + [five[::-1], five]
        for k, leds in enumerate(faces):
            draw_face(c, x, y, 15, leds)
            if k == len(faces) - 1:
                c.setStrokeColor(VFD_AMBER)
                c.setLineWidth(0.6)
                c.rect(x - 2, y - 2, 19, 19, stroke=1, fill=0)
            x += 22
        self._text(x + 2, y + 4, "NEWEST", VFD_DIM, 5.2)
        c.setStrokeColor(VFD_DIM)
        c.setLineWidth(0.7)
        c.line(7, y - 7, w - 7, y - 7)
        self._text(w / 2, y - 15, "THE PAGE SCROLLS UNDER THE BAR", VFD_DIM, 5.2, centre=True)
        draw_face(c, 9, 9, 40, five)
        self._text(57, 32, "FIVE LEDS · BREATHE", mid, 6)
        self._text(57, 22, "TAP BAND TO SEND", VFD_DIM, 6)
        # ---- COMPARE ----
        x0 = w + gap
        c.setFillColor(VFD_BG)
        c.roundRect(x0, 0, w, H, 6, stroke=0, fill=1)
        bw = _vfd_button(c, x0 + 9, H - 20, "← BACK")
        self._text(x0 + 9 + bw + 7, H - 16.4, "COMPARE", VFD_AMBER)
        cw = (w - 18 - 8) / 2
        sides = [("BEFORE", five, "8.5 S · STEADY", "FIVE LEDS · STEADY · 15 B", mid),
                 ("NOW", five, "8.5 S · MOVES", "FIVE LEDS · BREATHE · 20 B", VFD_AMBER)]
        for k, (title, leds, verdict, line, ink) in enumerate(sides):
            cx = x0 + 9 + k * (cw + 8)
            self._text(cx + cw / 2, H - 32, title, ink, 6.4, centre=True)
            draw_face(c, cx + (cw - 36) / 2, H - 72, 36, leds)
            if k == 1:                       # NOW moves: a hint of the pulse around the face
                c.setStrokeColor(VFD_DIM)
                c.setLineWidth(0.5)
                c.setDash(1.5, 1.5)
                c.circle(cx + cw / 2, H - 54, 21, stroke=1, fill=0)
                c.setDash()
            self._text(cx, H - 83, "BAND PLAYS THIS ·", VFD_AMBER, 5.8)
            self._text(cx, H - 91, verdict, VFD_AMBER, 5.8)
            self._text(cx, H - 100, line, VFD_DIM, 5.4)
            _vfd_button(c, cx, H - 118, "KEEP " + title, solid=k == 1, w=cw)
            _vfd_button(c, cx, H - 134, "SEND " + title, w=cw)
        self._text(x0 + 9, 7, "KEEP BEFORE IS UNDO", VFD_DIM, 5.2)


class SideSketch(Flowable):
    """A VFD panel at the left with plain notes beside it; subclasses draw the panel and return
    the notes as (y, text)."""

    PANEL, HIGH = 196, 100

    def __init__(self):
        super().__init__()
        self.width, self.height, self.panel = FW, self.HIGH, self.PANEL
        self.spaceBefore, self.spaceAfter = 4, 4

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        c.setFillColor(VFD_BG)
        c.roundRect(0, 0, self.panel, self.height, 7, stroke=0, fill=1)
        for y, note in self.panel_notes():
            c.setStrokeColor(RULE)
            c.setLineWidth(0.5)
            c.line(self.panel + 4, y + 2.4, self.panel + 14, y + 2.4)
            c.setFillColor(INK)
            c.setFont("Sans", 7.9)
            c.drawString(self.panel + 18, y, note)


class GridSketch(SideSketch):
    """TX with GRID on: the favourites as tiles three across (a sketch)."""

    PANEL, HIGH = 196, 142

    def __init__(self, tiles):
        super().__init__()
        self.tiles = tiles                 # (name, leds), six of them

    def panel_notes(self):
        c = self.canv
        H = self.height
        y = H - 24
        x = 8
        x += _vfd_button(c, x, y, "GRID", solid=True, size=6.6, h=13) + 4
        x += _vfd_button(c, x, y, "LIST", size=6.6, h=13) + 4
        c.setStrokeColor(VFD_DIM)
        c.setLineWidth(0.6)
        c.rect(x, y, self.panel - 8 - x, 13, stroke=1, fill=0)
        c.setFillColor(VFD_DIM)
        c.setFont("Mono-Bold", 6.6)
        c.drawString(x + 5, y + 4, "SEARCH…")
        notes = [(y + 4, "GRID: your favourites as tiles. LIST: the whole library in rows.")]
        gap = 4
        tw = (self.panel - 16 - 2 * gap) / 3
        th = 50
        for k, (name, leds) in enumerate(self.tiles):
            col, line = k % 3, k // 3
            tx = 8 + col * (tw + gap)
            ty = y - 6 - (line + 1) * th - line * gap
            on = k == 1
            c.setStrokeColor(VFD_AMBER if on else VFD_DIM)
            c.setLineWidth(0.8 if on else 0.5)
            c.rect(tx, ty, tw, th, stroke=1, fill=0)
            draw_face(c, tx + (tw - 30) / 2, ty + 15, 30, leds)
            c.setFillColor(VFD_AMBER if on else colors.HexColor("#C98A00"))
            c.setFont("Mono-Bold", 5.4)
            c.drawCentredString(tx + tw / 2, ty + 5, name)
        top = y - 6
        notes += [(top - 16, "A tile: a live band face over the effect's name. Tap it: sent."),
                  (top - 32, "Press and hold a tile: the same menu as a row in the list."),
                  (top - th - gap - 16, "The selected effect (the one a loop repeats) is outlined brighter."),
                  (top - th - gap - 32, "Three across; the grid scrolls when there are more.")]
        return notes


class OnAirSketch(SideSketch):
    """The bottom of any tab while something is on air: the ON AIR bar above the tab bar."""

    PANEL, HIGH = 250, 104

    def panel_notes(self):
        c = self.canv
        H, pw = self.height, self.panel
        c.setFillColor(VFD_DIM)
        c.setFont("Mono-Bold", 6.2)
        c.drawString(9, H - 16, "…  THE TAB'S OWN SCREEN  …")
        c.setStrokeColor(VFD_DIM)
        c.setLineWidth(0.6)
        c.line(7, H - 26, pw - 7, H - 26)
        y = H - 44
        c.setFillColor(VFD_AMBER)
        c.setFont("Mono-Bold", 6.6)
        c.drawString(9, y + 3.6, "ON AIR: BLUE WAVE · LOOP 3.0 S")
        sw = pdfmetrics.stringWidth("STOP", "Mono-Bold", 6.2) + 11
        aw = pdfmetrics.stringWidth("AGAIN", "Mono-Bold", 6.2) + 11
        _vfd_button(c, pw - 8 - sw, y, "STOP", solid=True)
        _vfd_button(c, pw - 8 - sw - 4 - aw, y, "AGAIN")
        c.setStrokeColor(VFD_DIM)
        c.line(7, y - 7, pw - 7, y - 7)
        cw, chh = (pw - 16) / 5, 20
        for k, label in enumerate(TAB_LABELS):
            x = 8 + (k % 5) * cw
            ty = y - 9 - (k // 5 + 1) * chh
            on = label == "IMAGINE"
            c.setStrokeColor(VFD_AMBER if on else VFD_DIM)
            c.setLineWidth(0.8 if on else 0.5)
            c.rect(x + 1.5, ty + 1.5, cw - 3, chh - 3, stroke=1, fill=0)
            c.setFillColor(VFD_AMBER if on else VFD_DIM)
            c.setFont("Mono-Bold", 6.6)
            c.drawCentredString(x + cw / 2, ty + chh / 2 - 2.4, label)
        return [(H - 18, "The screen gives up a few rows while the bar shows."),
                (y + 9, "What is on air, in one line."),
                (y - 2, "AGAIN and STOP, from any tab."),
                (y - 32, "The tab bar. The ON AIR bar sits just above it.")]


class HeatSketch(Flowable):
    """The DIAG map box with the heatmap on: shaded cells behind the pins (a sketch)."""

    def __init__(self):
        super().__init__()
        self.width, self.height = FW, 92
        self.spaceBefore, self.spaceAfter = 4, 4

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        pw = 210
        c.setFillColor(VFD_BG)
        c.roundRect(0, 0, pw, self.height, 6, stroke=0, fill=1)
        c.setStrokeColor(VFD_DIM)
        c.setLineWidth(0.5)
        c.rect(6, 6, pw - 12, self.height - 12, stroke=1, fill=0)
        cols, rows = 22, 9
        cw, chh = (pw - 16) / cols, (self.height - 16) / rows
        spots = [(6.0, 5.5, 1.0, 3.2), (15.5, 3.0, 0.75, 2.6), (11.0, 7.0, 0.4, 1.8)]
        for yy in range(rows):
            for xx in range(cols):
                v = sum(a * math.exp(-((xx - sx) ** 2 + (yy - sy) ** 2) / (2 * s * s)) for sx, sy, a, s in spots)
                if v < 0.12:
                    continue
                c.setFillColor(VFD_AMBER)
                c.setFillAlpha(min(1.0, v) * 0.85)
                c.rect(8 + xx * cw, 8 + yy * chh, cw - 0.8, chh - 0.8, stroke=0, fill=1)
        c.setFillAlpha(1)
        for px, py in ((6.0, 5.5), (15.5, 3.0), (11.0, 7.0), (4.0, 2.0)):
            x, y = 8 + (px + 0.5) * cw, 8 + (py + 0.5) * chh
            c.setFillColor(colors.white)
            c.setStrokeColor(VFD_BG)
            c.setLineWidth(0.8)
            c.circle(x, y, 2.6, stroke=1, fill=1)
        notes = [("Shaded cells", "the HEATMAP: brighter = more packets heard there,"),
                 ("", "or a stronger best signal (HEAT BY)"),
                 ("White dots", "the PINS: logged packets, estimated transmitters"),
                 ("Tap a pin", "its label and details")]
        for k, (head, text) in enumerate(notes):
            y = self.height - 20 - k * 16
            c.setFillColor(INK)
            c.setFont("Sans-Bold", 7.9)
            c.drawString(pw + 14, y, head)
            c.setFont("Sans", 7.9)
            c.drawString(pw + 66, y, text)


class PlaylistStrip(Flowable):
    """A playlist as a row of band faces with their times, and the loop back to the start."""

    def __init__(self, entries, loop=True, width=FW * 0.8):
        super().__init__()
        self.entries, self.loop = entries, loop      # (leds, label, time text)
        self.width, self.height = width, 58
        self.spaceAfter = 4

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        n = len(self.entries)
        slot = (self.width - 30) / n
        size = 30
        for k, (leds, label, time_) in enumerate(self.entries):
            x = k * slot
            draw_face(c, x, self.height - size, size, leds)
            c.setFillColor(INK)
            c.setFont("Sans-Bold", 7.4)
            c.drawString(x + size + 5, self.height - 13, f"{k + 1} · {label}")
            c.setFillColor(MUTED)
            c.setFont("Sans", 7.4)
            c.drawString(x + size + 5, self.height - 23, time_)
            if k < n - 1:
                c.setFillColor(ACCENT)
                c.setFont("Arrow", 8)
                c.drawString(x + slot - 12, self.height - 19, "▶")
        if self.loop:
            c.setStrokeColor(ACCENT)
            c.setLineWidth(0.9)
            y = self.height - size - 9
            x1 = (n - 1) * slot + size / 2
            c.line(size / 2, y, x1, y)
            c.line(x1, y, x1, y + 6)
            c.line(size / 2, y, size / 2, y + 6)
            c.setFillColor(ACCENT)
            p = c.beginPath()
            p.moveTo(size / 2, y + 8)
            p.lineTo(size / 2 - 3, y + 3)
            p.lineTo(size / 2 + 3, y + 3)
            p.close()
            c.drawPath(p, stroke=0, fill=1)
            c.setFont("Sans-Italic", 7.2)
            c.setFillColor(MUTED)
            c.drawString(size / 2 + 8, y - 9, "LOOP on: after the last entry it starts again")


def flow(rows, left=0.34):
    """A top-to-bottom flow: a coloured box per stage, a note beside it, arrows in between.
    rows: (kind, head, bytes, note)."""
    data, style = [], [("VALIGN", (0, 0), (-1, -1), "MIDDLE"),
                       ("LEFTPADDING", (0, 0), (-1, -1), 8), ("RIGHTPADDING", (0, 0), (-1, -1), 8),
                       ("TOPPADDING", (0, 0), (-1, -1), 4), ("BOTTOMPADDING", (0, 0), (-1, -1), 5)]
    for n, (kind, head, code, note) in enumerate(rows):
        if n:
            data.append([Paragraph('<font name="Arrow" color="#5B6573" size="8">▼</font>',
                                   ParagraphStyle("arr", parent=ST["cell"], alignment=1, leading=8)), ""])
            r = len(data) - 1
            style += [("TOPPADDING", (0, r), (-1, r), 0), ("BOTTOMPADDING", (0, r), (-1, r), 0)]
        box = [Paragraph(f"<b>{escape(head)}</b>", ST["cell"])]
        if code:
            box.append(Paragraph(hx(code, 7.4), ST["cell"]))
        data.append([box, Paragraph(note, ST["cell"])])
        r = len(data) - 1
        style.append(("BACKGROUND", (0, r), (0, r), colors.HexColor(KIND_FILL[kind])))
    t = Table(data, colWidths=[left * FW, (1 - left) * FW], hAlign="LEFT")
    t.setStyle(TableStyle(style))
    t.spaceBefore, t.spaceAfter = 4, 10
    return t


def hexbox(bs, note=None):
    """A packet's hex in a light box, a space between its parts."""
    text = spaced(bs)
    cell = [Paragraph(escape(text), ST["hexline"])]
    if note:
        cell.append(Paragraph(note, ST["tiny"]))
    t = Table([[cell]], colWidths=[FW])
    t.setStyle(TableStyle([("BACKGROUND", (0, 0), (-1, -1), G.ZEBRA), ("BOX", (0, 0), (-1, -1), 0.5, RULE),
                           ("LEFTPADDING", (0, 0), (-1, -1), 9), ("RIGHTPADDING", (0, 0), (-1, -1), 9),
                           ("TOPPADDING", (0, 0), (-1, -1), 5), ("BOTTOMPADDING", (0, 0), (-1, -1), 6)]))
    t.spaceBefore, t.spaceAfter = 2, 5
    return t


def reading(bs, skip_id=False, skip_time=False):
    """The packet read out: one row per part."""
    rows = []
    for part in read_packet(bs):
        if (skip_id and part[1] == "id") or (skip_time and part[1] == "time"):
            continue
        rows.append([hx(hexs(part[0])), escape(part[3]), escape(part[4])])
    return table(["Bytes", "Part", "Plain reading"], rows, [0.24, 0.14, 0.62], font_style="cells")


def size_line(bs):
    i = bs.index(0xE9)
    n = bs[i + 1] & 0x1F
    return (f"{len(bs)} bytes in all ({len(bs) - 2} after 83 01, of {MAX_ADVERT}) · program {n - 2} bytes "
            f"(of {MAX_SLOT}) · "
            f"lasts {seconds(total_ms(bs))}")


# --------------------------------------------------------------------------------------------
# The document
# --------------------------------------------------------------------------------------------
class ManualDoc(BaseDocTemplate):
    def __init__(self, filename, total_pages=None, **kw):
        super().__init__(filename, pagesize=A4, leftMargin=MARGIN_X, rightMargin=MARGIN_X,
                         topMargin=G.MARGIN_TOP, bottomMargin=G.MARGIN_BOTTOM, title=DOC_TITLE,
                         author="MagicMaker", subject="Building and playing MagicBand+ light effects in MagicMaker",
                         creator="tools/guide/build_manual.py", initialFontName="Sans",
                         initialFontSize=9.6, **kw)
        self.total_pages = total_pages
        self.section = ""
        self.toc_entries = []
        cover = Frame(0, 0, PAGE_W, PAGE_H, id="cover", leftPadding=0, rightPadding=0, topPadding=0,
                      bottomPadding=0)
        body = Frame(MARGIN_X, G.MARGIN_BOTTOM, FW, FH, id="body", leftPadding=0, rightPadding=0,
                     topPadding=0, bottomPadding=0)
        self.addPageTemplates([PageTemplate(id="cover", frames=[cover], onPage=draw_cover),
                               PageTemplate(id="body", frames=[body], onPageEnd=draw_header_footer)])

    def afterFlowable(self, f):
        if isinstance(f, G.Heading):
            self.canv.bookmarkPage(f.toc_key)
            self.canv.addOutlineEntry(f.toc_text, f.toc_key, level=f.toc_level, closed=False)
            self.toc_entries.append((f.toc_level, f.toc_text, self.page, f.toc_key))
            if f.toc_level == 0:
                self.section = f.toc_text.split("  ", 1)[-1]
        elif isinstance(f, G.SectionMark):
            self.section = f.name


def draw_header_footer(c, doc):
    c.saveState()
    top = PAGE_H - 14 * mm
    c.setFont("Sans-Bold", 8)
    c.setFillColor(INK)
    c.drawString(MARGIN_X, top, "The Imagineer's Manual")
    c.setFont("Sans", 8)
    c.setFillColor(MUTED)
    c.drawString(MARGIN_X + pdfmetrics.stringWidth("The Imagineer's Manual ", "Sans-Bold", 8), top,
                 "· MagicBand+ effects in MagicMaker")
    c.drawRightString(PAGE_W - MARGIN_X, top, doc.section)
    c.setStrokeColor(RULE)
    c.setLineWidth(0.6)
    c.line(MARGIN_X, top - 4, PAGE_W - MARGIN_X, top - 4)
    c.setFillColor(ACCENT)
    c.rect(MARGIN_X, top - 4.6, 28, 1.6, stroke=0, fill=1)
    fy = 11 * mm
    c.line(MARGIN_X, fy + 9, PAGE_W - MARGIN_X, fy + 9)
    c.setFont("Sans", 7.8)
    c.setFillColor(MUTED)
    c.drawString(MARGIN_X, fy, "MagicMaker · iPhone app, VFD theme · all numbers in packets are hexadecimal")
    total = doc.total_pages
    c.setFont("Sans-Bold", 7.8)
    c.setFillColor(INK)
    c.drawRightString(PAGE_W - MARGIN_X, fy, f"Page {doc.page} of {total}" if total else f"Page {doc.page}")
    c.restoreState()


def draw_cover(c, doc):
    c.saveState()
    c.showOutline()
    c.setFillColor(colors.HexColor("#121821"))
    c.rect(0, PAGE_H * 0.40, PAGE_W, PAGE_H * 0.60, stroke=0, fill=1)
    c.setFillColor(ACCENT)
    c.rect(0, PAGE_H * 0.40 - 5, PAGE_W, 5, stroke=0, fill=1)
    x = 22 * mm
    y = PAGE_H - 34 * mm
    c.setFillColor(colors.HexColor("#E8A23A"))
    c.setFont("Sans-Bold", 10)
    c.drawString(x, y, "MAGICMAKER  ·  LAB  ·  TX  ·  IMAGINE")
    c.setFillColor(colors.white)
    c.setFont("Sans-Bold", 33)
    c.drawString(x, y - 46, "The Imagineer's Manual")
    c.setFont("Sans", 17)
    c.setFillColor(colors.HexColor("#C9D3DF"))
    c.drawString(x, y - 74, "building MagicBand+ effects in MagicMaker")
    c.setFont("Sans", 10.5)
    c.setFillColor(colors.HexColor("#AEB9C6"))
    c.drawString(x, y - 100, "How the band's commands work and stack, what every parameter does, how to make")
    c.drawString(x, y - 114, "your own presets, and how to play them: library, playlists and the random show.")
    # the band face and one packet
    size = 150
    fx = x
    fy = PAGE_H * 0.40 + 26 * mm
    draw_face(c, fx, fy, size, [colour_hex(v) for v in (0x1B, 0x15, 0x12, 0x19, 0x04)])
    example = compose([[0x0F, 0xBB, 0xB5, 0xB2, 0xB9, 0xA4], [0x30]], buzz=1)
    parts = read_packet(example)
    cell, bx, by = 18.5, fx + size + 16 * mm, fy + size / 2 + 22
    c.setFont("Sans-Bold", 8.5)
    c.setFillColor(colors.HexColor("#E8A23A"))
    c.drawString(bx, by + 26, "ONE PACKET")
    px = bx
    per_row = 9
    k = 0
    for bytes_, kind, label, _, _ in parts:
        for v in bytes_:
            cx = bx + (k % per_row) * cell
            cy = by - (k // per_row) * (cell + 3)
            c.setFillColor(colors.HexColor(KIND_FILL[kind]))
            c.rect(cx, cy, cell - 1.5, cell - 1.5, stroke=0, fill=1)
            c.setFillColor(INK)
            c.setFont("Mono-Bold", 8)
            c.drawCentredString(cx + (cell - 1.5) / 2, cy + 5.4, f"{v:02X}")
            k += 1
    legend = [("id", "company id"), ("guard", "repeat guard"), ("e9", "effect record"), ("time", "timing"),
              ("colour", "colours"), ("motion", "motion"), ("buzz", "buzz")]
    ly = by - 2 * (cell + 3) - 6
    lx = bx
    for n, (kind, name) in enumerate(legend):
        if n == 4:
            lx, ly = bx, ly - 13
        c.setFillColor(colors.HexColor(KIND_FILL[kind]))
        c.rect(lx, ly, 7, 7, stroke=0, fill=1)
        c.setFillColor(colors.HexColor("#C9D3DF"))
        c.setFont("Sans", 8)
        c.drawString(lx + 10, ly + 0.6, name)
        lx += 16 + pdfmetrics.stringWidth(name, "Sans", 8) + 8
    # facts block
    by = PAGE_H * 0.40 - 22 * mm
    rows = [("For", "The MagicMaker iPhone app, VFD theme: the LAB, TX, IMAGINE, DIAG and SETUP tabs"),
            ("You will learn", "What a packet is made of and how its steps stack"),
            ("", "Every section of the Lab, every built-in effect it offers, every engine parameter"),
            ("", "Timing, scenes, stored and long effects, buzz patterns, range and the repeat guard"),
            ("", "Favourites, folders, playlists, sharing, the random show and how to tune it"),
            ("", "The band preview styles, the heatmap and the Apple Watch band page"),
            ("And get", f"A cookbook of {len(COOKBOOK)} recipes, troubleshooting and a cheat sheet")]
    for i, (k_, v) in enumerate(rows):
        yy = by - i * 17
        c.setFont("Sans-Bold", 10)
        c.setFillColor(TEAL)
        c.drawString(x, yy, k_)
        c.setFont("Sans", 10.5)
        c.setFillColor(INK)
        c.drawString(x + 34 * mm, yy, v)
    c.setStrokeColor(RULE)
    c.setLineWidth(0.6)
    c.line(x, 30 * mm, PAGE_W - x, 30 * mm)
    c.setFont("Sans", 8.5)
    c.setFillColor(MUTED)
    c.drawString(x, 24 * mm, "Everything in this manual is taken from the app's own packet, controls, parameter and "
                 "engine documents")
    c.drawString(x, 24 * mm - 12, "and from the app's own screens. Nothing here needs a computer: every step is done "
                 "on the phone.")
    c.restoreState()


# --------------------------------------------------------------------------------------------
# The cookbook (section 11). Starting looks are BandBlocks.looks; the rest are a colour step plus
# one ready-made motion from BandBlocks.recipes, or a recorded effect replayed byte for byte.
# --------------------------------------------------------------------------------------------
def all_(c):
    return [0x0E, 0xE0 | c]


def two(c0, c1):
    return [0x0F, 0x40 | c0, 0x40 | c1]


def five(cs):
    return [0x0F] + [0xA0 | c for c in cs]


RAINBOW5 = [0x15, 0x12, 0x19, 0x16, 0x04]
GRADIENT_LOOK = [[0x29, 0x05, 0x15, 0x12, 0x19, 0x16, 0x04], [0x48, 0xA1], [0xD0, 0x0E, 0xFF],
                 [0xD1, 0x4D, 0xF4, 0x19], [0xD1, 0x46, 0x06, 0x0F]]


def split_recipe(name):
    """A ready-made motion as its steps."""
    return [list(s[0]) for s in read_program(RECIPE[name])]


def cook(name, sees, origin, bs, motion, look=None, extra=None, **more):
    """One cookbook entry. more: steps (the taps, instead of reading them back from the bytes), face
    (five screen colours for the card), first (a packet to send before this one, with its caption),
    strip (a drawing under the taps). bs is None for a recipe that is not a packet."""
    entry = {"name": name, "sees": sees, "origin": origin, "bytes": bs, "motion": motion, "look": look,
             "extra": extra or []}
    entry.update(more)
    return entry


# The newer tools. Any colour: the bytes BandComposer.slotRGB writes for a typed RRGGBB.
ANY_ORANGE = "FF8800"
need(slot_rgb(ANY_ORANGE) == [0x7F, 0x4A, 0x00] and slot_rgb("000000") == [0, 0, 0], "any-colour conversion")
KNOB_PERCENT = 50
KNOB_BYTE = (KNOB_PERCENT * 0x7F + 50) // 100          # TYPE A PERCENT… (VFDLabScreen.paramMenu)
need(KNOB_BYTE == 0x40, "typed percent")
# A long effect by hand: the start of the gradient look is kept on the band as Stored 1 ...
LONG_PART1 = sum(GRADIENT_LOOK[:3], [])
need(len(LONG_PART1) <= STORED_SIZE, "long effect part 1")
LONG_STORE = ([0x83, 0x01, 0xE1, 0x00, 0xE9, 5 + STORED_SIZE, 0x00, 0x25, 0x14, 0x01, 0x60]
              + LONG_PART1 + [0x00] * (STORED_SIZE - len(LONG_PART1)))      # BandStored.storePacket
check_packet(LONG_STORE)
# ... and the packet that calls it has room for the rest, a buzz and a wake record.
LONG_CALL = compose([[0x48, 0x60]] + GRADIENT_LOOK[3:], buzz=2, range_dbm=-50)
need(len(compose(GRADIENT_LOOK, guard=1)) - 2 == MAX_ADVERT, "the gradient look fills a broadcast on its own")
TRAFFIC = [(0x19, 10), (0x12, 5), (0x15, 10)]            # palette colour, tenths of a second
CALM = [0x04, 0x17, 0x1B]


COOKBOOK = [
    cook("Cyan glow", "Every LED a steady cyan for 7.5 s, then a 1 s fade.", "A starting look.",
         compose([all_(0x16)]), "Steady", look="One colour"),
    cook("White heart, red corners", "A white centre with four red corners, steady.", "A starting look.",
         compose([two(0x1B, 0x15)]), "Steady", look="Centre + corners"),
    cook("Five-colour carousel", "Five colours (codes 15, 12, 19, 16, 04) circle the band; one short tap.",
         "The starting look “Rotating colours”, with a buzz added.",
         compose([five(RAINBOW5), [0x30]], buzz=1), "Rotate", look="Rotating colours"),
    cook("Pink and cyan shuffle", "Pink, cyan and white swap places at random.", "A starting look.",
         compose([five([0x08, 0x16, 0x08, 0x16, 0x1B]), [0x31]]), "Shuffle", look="Shuffling colours"),
    cook("Pink breathe", "One pink colour run by the built-in effect “Breathe”.", "A starting look.",
         compose([all_(0x08), [0x48, 0xA2]]), "Breathe", look="Breathe"),
    cook("White and cyan sparkle", "White and cyan LEDs run by the built-in effect “Sparkle”.", "A starting look.",
         compose([five([0x1B, 0x16, 0x1B, 0x16, 0x1B]), [0x48, 0xAE]]), "Sparkle", look="Sparkle"),
    cook("Green twinkle sparks", "Green run by the built-in effect “Twinkle sparks”.", "A starting look.",
         compose([all_(0x19), [0x48, 0xA8]]), "Twinkle sparks", look="Twinkle sparks"),
    cook("Rainbow wheel", "The built-in “Rainbow wheel”. It brings its own colours, so there is no colour step.",
         "A starting look.", compose([[0x48, 0xB0]]), "Rainbow wheel (own colours)", look="Rainbow wheel"),
    cook("Your gradient, travelling",
         "A colour ramp you choose (here codes 15, 12, 19, 16, 04) travelling across the LEDs. The fullest "
         "packet in this book: 27 of 27 bytes.",
         "A starting look.", compose(GRADIENT_LOOK), "Custom", look="Your gradient, travelling",
         extra=["To change the ramp: 7 · EVERY STEP → the gradient step → pick each of its five colours."]),
    cook("Red heartbeat", "Red whose brightness follows half-sine bumps; a double tap on the wrist.",
         "Colour step + the ready-made motion “Heartbeat” + buzz.",
         compose([all_(0x15)] + split_recipe("Heartbeat"), timing=(0, 0, 1, 1, 3), buzz=2), "Heartbeat"),
    cook("White strobe", "White, on / off every 0.2 s, for 3 seconds. Short on purpose: flashing light is "
         "unpleasant for some people.",
         "Colour step + the ready-made motion “Strobe”.",
         compose([all_(0x1B)] + split_recipe("Strobe"), timing=(0, 0, 0, 0, 2)), "Strobe"),
    cook("Pink and cyan crossfade", "Centre and corners swap colours smoothly, pink to cyan and back.",
         "Centre + corners + the ready-made motion “Crossfade”.",
         compose([two(0x0D, 0x17)] + split_recipe("Crossfade"), timing=(0, 0, 1, 2, 3)), "Crossfade"),
    cook("Crossfade wave, arm's length",
         "White and red swap, and the swap ripples from LED to LED. Only bands within about arm's length "
         "react, and they feel a double tap. 27 of 27 bytes.",
         "Centre + corners + “Crossfade wave” + buzz + a wake record at −50 dBm (worked example 6).",
         compose([two(0x1B, 0x15)] + split_recipe("Crossfade wave"), buzz=2, range_dbm=-50), "Crossfade wave"),
    cook("Sunrise", "Orange whose brightness ramps up over 4 s and stays, then a 2 s fade.",
         "Colour step + the ready-made motion “Fade in, once”.",
         compose([all_(0x13)] + split_recipe("Fade in, once"), timing=(0, 0, 1, 3, 2)), "Fade in, once"),
    cook("Blue / red beacon", "Blue for 0.5 s, red for 1 s, round again.",
         "The scene sequence from the packet reference.",
         compose([all_(0x04), [0xF5], all_(0x15), [0x45, 0x05]]), "Scene sequence",
         extra=["3 · MOTION → MAKE A SCENE SEQUENCE; SCENE 1 → HOLD 0.5 s; SCENE 2 → All LEDs: #15 Red, "
                "HOLD 1 s"]),
    cook("Candy twinkle", "Cyan and pink LEDs where sparks start at random and fade.",
         "Five colours + the ready-made motion “Twinkle”.",
         compose([five([0x17, 0x08, 0x16, 0x0D, 0x00])] + split_recipe("Twinkle")), "Twinkle"),
    cook("Signal flash", "White whose brightness follows an on/off bit pattern.",
         "Colour step + the ready-made motion “Flash pattern”.",
         compose([all_(0x1B)] + split_recipe("Flash pattern")), "Flash pattern"),
    cook("Take turns", "Five colours; the LED mask follows a ramp, so the LEDs take turns.",
         "Five colours + the ready-made motion “LEDs take turns”.",
         compose([five(RAINBOW5)] + split_recipe("LEDs take turns")), "LEDs take turns"),
    cook("Pink comet (recorded)", "A park effect recorded at a show and replayed byte for byte. It is listed "
         "in START FROM as “Oct 3 · Pink comet”.",
         "A recorded effect: the built-in “Rainbow, smooth” given other gradient colours, then Rotate.",
         from_hex(SHOWS["Oct 3 · Pink comet"]), "Custom", look="Oct 3 · Pink comet"),
    cook("White / cyan twinkle (recorded)", "A park effect recorded at a show and replayed byte for byte. It is "
         "listed in START FROM as “Oct 3 · White/cyan twinkle”.",
         "A recorded effect: five colours and “Sparkle” with the park's own knob values.",
         from_hex(SHOWS["Oct 3 · White/cyan twinkle"]), "Sparkle, adjusted", look="Oct 3 · White/cyan twinkle"),
    cook("Tangerine glow (any colour)",
         f"Every LED an orange that is not in the palette, typed as {ANY_ORANGE}. The band shows the nearest "
         "it can.",
         "Assembled for this manual: the starting look “One colour” and an any-colour write (section 4.3).",
         compose([all_(0x16), [0xD2, 0x55] + slot_rgb(ANY_ORANGE)]), "Steady",
         face=["#" + ANY_ORANGE] * 5,
         steps=["1 · START FROM → LOOK: One colour",
                f"2 · COLOURS → tap the row All LEDs → ANY COLOUR → type {ANY_ORANGE} (or tap the orange quick "
                "colour under it)",
                "The row now reads “RGB #…” and the Lab has added the step D2 55 … behind the colour step."]),
    cook("Traffic lights (a scene sequence)",
         "Green for 1 s, yellow for 0.5 s, red for 1 s, round again for as long as the effect plays.",
         "Assembled for this manual: three one-colour scenes (section 8.1), 10 of the 19 bytes a sequence may "
         "use.",
         compose([all_(TRAFFIC[0][0]), [0xF0 | TRAFFIC[0][1]], all_(TRAFFIC[1][0]), [0xF0 | TRAFFIC[1][1]],
                  all_(TRAFFIC[2][0]), [0x45, TRAFFIC[2][1] // 2]]), "Scene sequence",
         strip=SceneStrip(TRAFFIC, loops=2, width=FW * 0.62),
         steps=["1 · START FROM → LOOK: One colour, then 2 · COLOURS → All LEDs: "
                + escape(colour_label(TRAFFIC[0][0])),
                "3 · MOTION → MAKE A SCENE SEQUENCE",
                "SCENE 1 OF 2 → Hold 1 s · SCENE 2 OF 2 → its row All LEDs: "
                + escape(colour_label(TRAFFIC[1][0])) + " (drawn yellow), Hold 0.5 s",
                "+ ADD SCENE → SCENE 3 OF 3 → All LEDs: " + escape(colour_label(TRAFFIC[2][0])) + ", Hold 1 s",
                "4 · TIMING decides how long the whole effect lasts; leave 5 · BUZZ on No buzz"]),
    cook("Pink sparkle, more sparks (a knob turned)",
         f"Pink and white LEDs under the built-in “Sparkle”, with its first knob — how often a spark starts — "
         f"set to {KNOB_PERCENT} %.",
         "Assembled for this manual: five colours, a hand-over step and the built-in (section 5.4).",
         compose([five([0x08, 0x1B, 0x08, 0x1B, 0x08]), [0x58, KNOB_BYTE], [0x48, 0xAE]]), "Sparkle",
         steps=["1 · START FROM → LOOK: Sparkle",
                "2 · COLOURS → Centre #08, Top-right #1B, Bottom-right #08, Bottom-left #1B, Top-left #08",
                f"3 · MOTION → tap the row KNOB · PER-LED OFFSET / CHANCE → drag SLIDE to {KNOB_PERCENT} %, or "
                f"TYPE A PERCENT… {KNOB_PERCENT}",
                "Press and hold the same row to put the knob back."]),
    cook("Travelling gradient with a tap, at arm's length (STORED ON BAND)",
         "The travelling gradient of recipe 9 — which fills a broadcast by itself — plus a double tap and a "
         "wake record for bands within arm's length. Too much for one packet, so its first steps are kept on "
         "the band as Stored 1.",
         "Assembled for this manual from the stored-effect rules of section 8.2. Send A, then B.",
         LONG_CALL, "Stored 1", face=[colour_hex(v) for v in RAINBOW5],
         first=("A · store (plays nothing)", LONG_STORE),
         steps=["1 · START FROM → LOOK: Your gradient, travelling",
                "7 · EVERY STEP → tap the last step → REMOVE THIS STEP; the same again. 12 program bytes are "
                "left.",
                "3 · MOTION → STORED ON BAND → SEND THIS TO THE BAND AS STORED 1 (packet A goes out)",
                "STORED ON BAND → USE STORED 1 IN THIS PACKET: the program is now the 2-byte call 48 60",
                "Type packet B into HEX OUTPUT — or by hand: ADD A STEP → Set a parameter → TYPE ITS BYTES… "
                "D1 4D F4 19, again with D1 46 06 0F, then 5 · BUZZ → Double tap and 6 · WHO GETS IT → RANGE: "
                "Arm's length (−50 dBm)",
                "Send B. SAVE it. Before a show, or when the band ignores B, send A again.",
                "The automatic way: load the whole effect and use 3 · MOTION → BUILD A LONG EFFECT "
                "(section 8.3), which chooses its own cut."]),
    cook("A three-part show (a playlist)",
         "Sunrise, then the red heartbeat, then a cyan glow and a pause — round and round, without touching "
         "the phone.",
         "Recipes 14, 10 and 1, queued on the PLAYLIST page (section 11.4).",
         None, "Playlist", face=[colour_hex(0x13)] * 5,
         steps=["LAB: load each of the three recipes (type its hex into HEX OUTPUT), set LABEL, SAVE",
                "TX: hold Sunrise → ADD TO PLAYLIST; the same for Red heartbeat, then Cyan glow",
                "TX → PLAYLIST 3 → tap row 1 → SET TIME… → WHEN THE EFFECT ENDS; the same for row 2",
                "Tap row 3 → SET TIME… → 20 s: the glow plays, then the band rests until the 20 s are over",
                "LOOP on → START. The button on TX and IMAGINE reads PLAYLIST 3 · ON. STOP ends it."]),
    cook("A calm blue-and-white show (a tuned show)",
         "The random show, kept to three colours and nothing that flashes, each effect following the last "
         "without a gap and without a buzz.",
         "IMAGINE with TUNE THE SHOW (section 12.3).",
         None, "Show", face=[colour_hex(CALM[2]), colour_hex(CALM[0]), colour_hex(CALM[1]), colour_hex(CALM[0]),
                             colour_hex(CALM[1])],
         steps=["IMAGINE → TUNE THE SHOW",
                "FLASHING → NO FLASHING on",
                "HOW FAST → switch “" + escape(SHOW_SPEEDS[0]) + "” off",
                "ONLY THESE COLOURS → tap " + ", ".join(f"{c_:02X}" for c_ in CALM)
                + " (" + ", ".join(escape(COLOUR_NAME[c_]) for c_ in CALM) + ")",
                "The first line now reads: Now: no flashing · 3 colours · 3 speeds.",
                "← BACK → SHOW BUZZES off, NEXT WHEN EFFECT ENDS on → START SHOW",
                "When one turns up that you like: SAVE on its row, or MENU → MORE LIKE THIS"]),
]
PLAYLIST_DEMO = [(13, "ENDS"), (9, "ENDS"), (0, "20 S")]       # cookbook index, the time its row shows
need([COOKBOOK[i]["name"] for i, _ in PLAYLIST_DEMO] == ["Sunrise", "Red heartbeat", "Cyan glow"], "playlist recipe")
need(COOKBOOK[8]["name"] == "Your gradient, travelling" and COOKBOOK[25]["bytes"] is None and len(COOKBOOK) == 26, "cookbook order")


def lab_steps(entry):
    """How to build a cookbook packet in the Lab, read back from its bytes."""
    if entry.get("steps"):
        return list(entry["steps"])
    bs = entry["bytes"]
    parts = read_packet(bs)
    out = []
    if entry["look"]:
        out.append(f"1 · START FROM → LOOK: {escape(entry['look'])}")
    colour = next((p for p in parts if p[1] == "colour" and p[0][0] in (0x0E, 0x0F)), None)
    built = entry["look"] is None or entry["name"] in ("Five-colour carousel",)
    if entry["look"] is None:
        out.append("1 · START FROM → LOOK: One colour (anything simple will do)")
        if colour is None:
            out.append("2 · COLOURS → LAYOUT: Effect's own colours")
        elif colour[0][0] == 0x0E:
            out.append(f"2 · COLOURS → LAYOUT: One colour → All LEDs: {escape(colour_label(colour[0][1]))}")
        else:
            f = colour[0][1] >> 5
            cols = [v & 0x1F for v in colour[0][1:1 + f]]
            layout = "Centre + corners" if f == 2 else "Five LEDs"
            names = ", ".join(f"{led_name(k, f).capitalize()} #{c_:02X}" for k, c_ in enumerate(cols))
            out.append(f"2 · COLOURS → LAYOUT: {layout} → {names}")
        if entry["motion"] != "Scene sequence":
            out.append(f"3 · MOTION → {escape(entry['motion'])}")
    if built:
        i = bs.index(0xE9)
        b0, b1 = bs[i + 2], bs[i + 3]
        if [b0, b1] != timing_bytes(LOOK_TIMING):
            plays = b1 & 0x0F
            out.append(f"4 · TIMING → SPEED: {SPEED_SHORT[b1 >> 6]} · PLAYS: "
                       f"{'Plays once' if plays == 1 else f'Plays {plays} times'} · FADE: {FADE_LABEL[(b1 >> 4) & 3]}")
        buzz = next((p[0][0] & 0x0F for p in parts if p[1] == "buzz"), 0)
        if buzz:
            out.append(f"5 · BUZZ → {escape(BUZZ_NAME[buzz])}")
        wake = next((p for p in parts if p[1] == "wake"), None)
        if wake:
            dbm = wake[0][5] - 256
            label = next(l for d, l in RANGES if d == dbm)
            out.append(f"6 · WHO GETS IT → RANGE: {escape(label)}")
    out += entry["extra"]
    return out


def cookbook_card(n, entry):
    bs = entry["bytes"]
    face = BandFace(entry.get("face") or (face_leds(bs) if bs else "own"), 48)
    right = [Paragraph(f'<font color="#B86400">{n}</font>&nbsp;&nbsp;<b>{escape(entry["name"])}</b>', ST["h3"]),
             Paragraph(escape(entry["sees"]), ST["cell"]),
             Spacer(1, 2.5)]
    if entry.get("first"):
        caption, first = entry["first"]
        right += [Paragraph(f"<b>{escape(caption)}</b>", ST["tiny"]),
                  Paragraph(escape(spaced(first)), ST["hexline"]),
                  Paragraph(escape(f"{len(first)} bytes in all ({len(first) - 2} after 83 01, of {MAX_ADVERT})"),
                            ST["tiny"]),
                  Spacer(1, 2.5),
                  Paragraph("<b>B · the effect (runs Stored 1, then its own steps)</b>", ST["tiny"])]
    if bs:
        right += [Paragraph(escape(spaced(bs)), ST["hexline"]),
                  Paragraph(escape(size_line(bs)) + " · " + escape(entry["origin"]), ST["tiny"])]
    else:
        right.append(Paragraph("No packet of its own · " + escape(entry["origin"]), ST["tiny"]))
    right.append(Spacer(1, 2))
    for line in lab_steps(entry):
        right.append(Paragraph(line, ParagraphStyle("cb", parent=ST["cells"], leftIndent=9, bulletIndent=1),
                               bulletText="•"))
    if entry.get("strip") is not None:
        right += [Spacer(1, 3), entry["strip"]]
    if entry["motion"] == "Playlist":
        demo = [(face_leds(COOKBOOK[i]["bytes"]), COOKBOOK[i]["name"],
                 (seconds(total_ms(COOKBOOK[i]["bytes"])) if t == "ENDS" else "")
                 + (" · ENDS" if t == "ENDS" else t.lower().replace(" s", " s")))
                for i, t in PLAYLIST_DEMO]
        right += [Spacer(1, 4), PlaylistStrip(demo, width=FW - 80)]
    t = Table([[face, right]], colWidths=[62, FW - 62])
    t.setStyle(TableStyle([("VALIGN", (0, 0), (-1, -1), "TOP"), ("LEFTPADDING", (0, 0), (-1, -1), 0),
                           ("RIGHTPADDING", (0, 0), (-1, -1), 0), ("TOPPADDING", (0, 0), (0, 0), 8),
                           ("TOPPADDING", (1, 0), (1, 0), 0), ("BOTTOMPADDING", (0, 0), (-1, -1), 7),
                           ("LINEBELOW", (0, 0), (-1, -1), 0.5, RULE)]))
    t.spaceAfter = 5
    return KeepTogether([t])


# --------------------------------------------------------------------------------------------
# Content
# --------------------------------------------------------------------------------------------
def param_table(group):
    rows = []
    for code in GROUP_ROWS[group]:
        v, text = PARAM_IDLE[code]
        rows.append([hx(f"{code:02X}"), escape(PARAM_NAME[code]), hx(f"{v:02X}") + " " + escape(text),
                     escape(PARAM_DOC[code])])
    return table(["Code", "Name", "Idle value", "What it does"], rows, [0.07, 0.25, 0.25, 0.43],
                 font_style="cells")


def recipe_rows(names):
    rows = []
    for name in names:
        settings = []
        for sb, kind, label, text in read_program(RECIPE[name]):
            settings.append(escape(text))
        rows.append([f"<b>{escape(name)}</b><br/>{escape(RECIPE_NOTE[name])}", hx(hexs(RECIPE[name])),
                     "<br/>".join(settings)])
    return rows


def recipe_table(names):
    return table(["Recipe · what you see", "Motion bytes", "The same thing as settings"], recipe_rows(names),
                 [0.25, 0.22, 0.53], font_style="cells")


# --------------------------------------------------------------------------------------------
# Sections 11–13: playing effects (TX, IMAGINE) and how the app draws the band
# --------------------------------------------------------------------------------------------
TX_ROWS = [
    ("VIBRATE     INTERROGATE", "btn", "A buzz packet · the wake ping."),
    ("TX LOOP SETTINGS        ON · 3.0S", "hi", "Folds open: the loop and its pace (section 11.3)."),
    ("LOOP", "tog", "Sends the selected effect again and again."),
    ("REPEAT WHEN EFFECT ENDS", "tog", "On: again as soon as the band has played it out."),
    ("3.0S INTERVAL", "sld", "Off: again after this long."),
    ("CLASS 8/8     IMPORT TEXT", "btn", "Which sections the list shows · an effect from another phone."),
    ("PLAYLIST 3", "btn", "Opens the playlist page (section 11.4)."),
    ("TAP TX · HOLD MENU · SWIPE", "plain", "The hint; after an action it says what happened."),
    ("LIST", "gls", "Favourites as tiles, or the whole list · find by name or hex (section 11.6)."),
    ("FAVOURITES            003", "hi", "Your favourites, always on top. Tap a header to fold it."),
    ("FIVE-COLOUR CAROUSEL|FAV", "face", "A row: tap sends, hold opens its menu."),
    ("FOLDER · PARTY        002", "hi", "One group per folder you made, by name."),
    ("…  the sections", "plain", "Everything that is in no folder, by kind."),
]

PLAYLIST_ROWS = [
    ("← BACK     START     CLEAR", "btn", "START becomes STOP while it plays. CLEAR empties the list."),
    ("LOOP", "tog", "On (the default): after the last entry it starts again."),
    ("PLAYING 2/3 · RED HEARTBEAT", "plain", "Or “PLAYLIST · 3 · TAP A ROW FOR ITS MENU”."),
    ("1 · SUNRISE|ENDS", "face", "ENDS: the next one starts when this effect has played out."),
    ("2 · RED HEARTBEAT|ENDS", "face", "Tap a row for its menu."),
    ("3 · CYAN GLOW|20 S", "face", "Each entry has its own time (cookbook 25)."),
]

IMAGINE_ROWS = [
    ("NOW PLAYING", "card", "The effect on air: face, name, “9.5 S · MOVES · NO BUZZ”."),
    ("STOP SHOW    SKIP    SAVE THIS", "btn", "Start / stop · a new effect now · keep this one."),
    ("NEXT WHEN EFFECT ENDS", "tog", "On: the next effect starts when this one has played out."),
    ("SHOW BUZZES", "tog", "Off: every show effect goes out with its buzz removed."),
    ("INTERVAL MS  3000", "sld", "The pace while the switch above is off: 0.5 to 30 s."),
    ("TUNE THE SHOW    PLAYLIST 3", "btn", "What the show may make · the playlist page."),
    ("HISTORY · 42 · TAP SENDS · MENU: MORE", "plain", "Everything the show has made, newest first. CLEAR at the right."),
    ("ROTATE · 15 12 19|MENU SAVE", "face", "Tap: send it again. SAVE: keep it in the library."),
    ("SPARKLE · 08 16 1B|MENU SAVE", "face", "MENU (or press and hold): more, below."),
    ("3 SCENES · 0D 17|MENU SAVE", "face", "The list scrolls; the block above stays put."),
]


def story_tx(S):
    S.append(H1("11", "Playing your effects: the TX tab"))
    S.append(rule())
    S.append(P("SAVE in the Lab puts an effect into the library, and the library lives on the TX tab. TX is "
               "where you send an effect, loop it, group effects, queue them into a playlist and pass them to "
               "another phone. A grid of your favourites, a search box and the ON AIR bar make it quick enough "
               "to play live.", "lede"))
    S.append(ScreenSketch(TX_ROWS))
    S.append(P("The TX tab from top to bottom (a sketch of the order, not a screenshot). The controls stay "
               "put; the list, or the grid, under them scrolls.", "caption"))

    S.append(H2("11.1", "A row and its menu"))
    S.append(table(["Do this", "What happens"], [
        ["Tap a row", "Sends the effect. While LOOP is on it also becomes the effect the loop repeats."],
        ["Press and hold a row", "Its menu: TRANSMIT · ADD TO FAVOURITES (or REMOVE FROM FAVOURITES) · "
         "MOVE TO FOLDER… · ADD TO PLAYLIST · SHARE AS QR · LOAD IN LAB · RENAME · RECATEGORIZE · DELETE."],
        ["Swipe a row left / right", "Left: delete (it asks first; the app's built-in presets stay). "
         "Right: recategorize."],
        ["Tap the star at the right of a row", "Marks it for the Apple Watch's FAVORITES page. This star is "
         "not the same as a favourite in the list below."],
        ["Tap a group header", "Folds the group in or out."],
    ], [0.30, 0.70], first_bold=True, font_style="cells"))
    S.append(P("A row shows the label, the packet's hex and a line with its kind and the colours it names, each "
               "with a small swatch. LOAD IN LAB opens the packet in the Lab, where every byte of "
               "it can be read and changed.", "small"))

    S.append(H2("11.2", "FAVOURITES and FOLDERS"))
    S += bullets([
        "<b>Favourites.</b> Hold a row → ADD TO FAVOURITES. The row gets the tag <b>FAV</b>, and a group "
        "<b>FAVOURITES</b> appears at the top of the list with every favourite in it. The row also stays where "
        "it was. REMOVE FROM FAVOURITES takes it out again.",
        "<b>Folders.</b> Hold a row → <b>MOVE TO FOLDER…</b> → pick a folder, or NEW FOLDER… and type a name. "
        "The folder appears as a group <b>FOLDER · NAME</b> under the favourites, and the row is listed there "
        "instead of in its section. NO FOLDER puts it back. A folder is simply the rows that carry its name: "
        "there is nothing to create or delete separately.",
        "<b>CLASS 8/8</b> chooses which sections are listed. Favourites and folders always show.",
        "<b>GRID</b> shows the favourites alone, as tiles to tap (section 11.6).",
    ])

    S.append(H2("11.3", "TX LOOP SETTINGS: repeat one effect"))
    S.append(P("Tap <b>TX LOOP SETTINGS</b> to fold the block open (the line then reads HIDE TX LOOP). The right "
               "end of the line shows the loop's state, for example “ON · 3.0S · CYAN GLOW”."))
    S.append(table(["Control", "What it does"], [
        [ui("LOOP"), "Sends the selected effect over and over. Tap another row while it runs and the loop "
         "carries on with that one."],
        [ui("REPEAT WHEN EFFECT ENDS"), "On: the loop sends the effect again as soon as the band has played it "
         "out. The app takes the length from its band engine and adds a moment (0.15 s). The interval slider "
         "disappears."],
        ["… S INTERVAL", "Off: the loop sends again after the time on the slider, whatever the effect's "
         "length."],
    ], [0.30, 0.70], font_style="cells"))
    S.append(callout("tip", "Which to use", [
        "<b>REPEAT WHEN EFFECT ENDS</b> gives one effect playing without a gap or an overlap: a steady glow "
        "that never goes dark, a pulse that keeps time. The <b>interval</b> is for a rhythm of your own: a "
        "2-second flash every 10 seconds. Leave SETTINGS → RE-FIRE EVERY SEND on, or the band's repeat guard "
        "swallows sends that come less than 5 seconds apart (section 10.3)."]))

    S.append(H2("11.4", "The PLAYLIST page"))
    S.append(P("A playlist is a list of effects, each with its own time. Open it with <b>PLAYLIST n</b> on the "
               "TX tab or on the IMAGINE tab; the button reads “PLAYLIST 3 · ON” while it plays."))
    S.append(ScreenSketch(PLAYLIST_ROWS))
    S.append(P("The PLAYLIST page (a sketch).", "caption"))
    S.append(table(["To", "Do this"], [
        ["Add an effect", "TX: hold a row → ADD TO PLAYLIST. IMAGINE: a history row's MENU → ADD TO PLAYLIST. "
         f"It goes to the end with {PLAYLIST_DEFAULT} s. The same effect may be in the list more than once; a list "
         f"holds up to {PLAYLIST_LIMIT}."],
        ["Set an entry's time", "Tap the row → <b>SET TIME…</b> → <b>WHEN THE EFFECT ENDS</b>, or "
         + ", ".join(str(v) for v in PLAYLIST_CHOICES) + f" s, or OTHER… for any number from 1 to {PLAYLIST_MAX}."],
        ["Change the order", "Tap the row → MOVE UP / MOVE DOWN."],
        ["Start in the middle", "Tap the row → <b>PLAY FROM HERE</b>."],
        ["Try one entry", "Tap the row → SEND ONCE."],
        ["Take one out", "Tap the row → REMOVE. CLEAR empties the list; the effects stay in the library and "
         "in the history."],
        ["Play it round and round", "<b>LOOP</b> on. Off: it stops after the last entry."],
    ], [0.26, 0.74], first_bold=True, font_style="cells"))
    S += bullets([
        "<b>A time</b> counts from the moment the entry is sent. If it is shorter than the effect, the next "
        "entry cuts in; if it is longer, the band is dark in between.",
        "<b>WHEN THE EFFECT ENDS</b> (the row then shows ENDS) uses the effect's own length from the band "
        "engine, so the entries follow each other without a gap.",
        "The playlist, the TX loop and the show take turns: starting one stops the others.",
        "A playlist entry is a copy of the packet. Changing or deleting the library row later does not change "
        "the playlist.",
    ])

    S.append(H2("11.5", "SHARE AS QR and IMPORT TEXT"))
    example = effect_link("Five-colour carousel", COOKBOOK[2]["bytes"])
    need(len(example) < 120, "share link length")
    S.append(P("An effect travels as one line of text, a link:"))
    box = Table([[Paragraph(escape(example), ST["hexline"])]], colWidths=[FW])
    box.setStyle(TableStyle([("BACKGROUND", (0, 0), (-1, -1), G.ZEBRA), ("BOX", (0, 0), (-1, -1), 0.5, RULE),
                             ("LEFTPADDING", (0, 0), (-1, -1), 9), ("RIGHTPADDING", (0, 0), (-1, -1), 9),
                             ("TOPPADDING", (0, 0), (-1, -1), 5), ("BOTTOMPADDING", (0, 0), (-1, -1), 6)]))
    box.spaceAfter = 6
    S.append(box)
    S.append(numbered([
        "<b>On your phone:</b> hold a library row (or open a history or playlist row's menu) → "
        "<b>SHARE AS QR</b>. A sheet shows the link as a QR code, the link itself as text you can select and "
        "copy, and a Share link button for Messages, Mail and so on.",
        "<b>Get the text to the other phone.</b> Send the link in a message, or let the other phone point its "
        "Camera at the QR code and copy the text the Camera shows.",
        "<b>On the other phone:</b> TX → <b>IMPORT TEXT</b> → paste → done. The app answers IMPORTED TO THE "
        "LIBRARY: and the name.",
    ]))
    S.append(callout("warn", "Scanning the code does not open the app", [
        "The QR code only carries the text of the link. Scanning it with the Camera shows that text; it does "
        "<b>not</b> open MagicMaker and does not import anything. The other phone has to <b>paste the link "
        "text into IMPORT TEXT</b>. The sheet says so too: “On the other phone: TX → IMPORT TEXT, paste the "
        "link.”"]))
    S += bullets([
        "IMPORT TEXT also takes bare packet hex, with or without spaces, colons or dashes between the bytes.",
        "The pasted packet is checked on the band engine first. One the band would not play is only saved "
        "after you confirm “Save it anyway?”.",
        "A link without a name is saved as “Imported effect”. Text that holds neither a link nor hex gets NOT "
        "AN EFFECT LINK OR PACKET HEX.",
    ])

    S.append(H2("11.6", "GRID / LIST and SEARCH"))
    S.append(P("The row between the controls and the library has two buttons and a search box. The button "
               "that is solid is the view you are in; the app remembers which one you left on."))
    S += bullets([
        "<b>GRID</b> shows your <b>favourites</b> and nothing else, as tiles three across: a live band face "
        "over the effect's name (a name too long for its tile runs across it as a ticker). <b>Tap</b> a tile "
        "and the effect is sent, exactly as a tap on its row does; while LOOP is on it becomes the effect the "
        "loop repeats. <b>Press and hold</b> a tile for the row's menu (section 11.1). Tiles do not take a "
        "swipe: delete or recategorize from the menu.",
        "<b>LIST</b> is the whole library in rows, as before.",
        "With no favourite yet, GRID says NO FAVOURITES YET — IN LIST, HOLD A ROW: ADD TO FAVOURITES.",
    ])
    S.append(GridSketch([(COOKBOOK[k]["name"].upper(), face_leds(COOKBOOK[k]["bytes"])) for k in (0, 9, 13, 4, 10, 15)]))
    S.append(P("TX with GRID on (a sketch).", "caption"))
    S.append(table(["SEARCH", "How it works"], [
        ["Start", "Tap <b>SEARCH…</b> and type part of a name, or hex digits."],
        ["By name", "Every word you type has to be in the name, in any order; capitals do not matter. “wave "
         "blue” finds Blue Wave, “wave red” does not."],
        ["By hex", "Two or more hex digits, spaces ignored, found anywhere in the packet's hex: “0F B5”, "
         "“e905”."],
        ["While it is on", "The box shows your text, <b>12 FOUND</b> (or NONE FOUND) and a <b>×</b>. Tap the "
         "text to change it. The count is for the whole library."],
        ["What it looks through", "Everything: folded groups are opened and the CLASS filter is ignored while "
         "you search, so no match stays hidden. In GRID it narrows the favourites."],
        ["Stop", "Tap <b>×</b>. The list is as it was, with its folded groups and its CLASS filter. The search "
         "text is not kept when the app closes."],
    ], [0.24, 0.76], first_bold=True, font_style="cells"))
    S.append(P("When nothing matches, the list says NOTHING FOUND — × CLEARS THE SEARCH and the grid NO "
               "FAVOURITE FOUND — × CLEARS THE SEARCH.", "small"))

    S.append(KeepTogether([
        H2("11.7", "The ON AIR bar"),
        P("Whenever the app is sending something you chose to play — one effect, a loop, the show, a "
          "playlist — one line appears just above the tab bar, on <b>every</b> tab: what is on air, and "
          "two buttons. When nothing is on air the bar is gone and the screen has its rows back."),
        OnAirSketch(),
        P("The bottom of any tab while a loop runs (a sketch).", "caption")]))
    S.append(table(["The bar says", "It means"], [
        ["ON AIR: BLUE WAVE · LOOP 3.0 S", "The TX loop is repeating Blue Wave every 3 seconds. With REPEAT WHEN "
         "EFFECT ENDS on it reads just … · LOOP."],
        ["ON AIR: SPARKLE · SHOW", "The IMAGINE show is running; the name is the effect it has on air now."],
        ["ON AIR: FINALE · PLAYLIST 3/6", "The playlist is playing its third entry of six."],
        ["ON AIR: RED · WAND LOOP 1.5 S", "The WAND tab's loop is repeating a wand code."],
        ["ON AIR: REPLAY 4/20", "A recorded session is being replayed: packet 4 of 20."],
        ["ON AIR: RAINBOW", "A single effect you sent is going out right now."],
        ["SENT: RAINBOW", f"It has gone out. The line stays for about {LAST_SEND_S} seconds after the send."],
        ["NOT SENT: RAINBOW", "It did not go out: no relay is linked, or the relay refused it (LINK tab)."],
    ], [0.36, 0.64], font_style="cells"))
    S += bullets([
        "<b>AGAIN</b> sends the last single effect once more, from whichever tab you are on. It is there as "
        "soon as you have sent one.",
        "<b>STOP</b> shows only while something keeps sending by itself. It ends the TX loop, the wand loop, "
        "the show, the playlist and a replay in one tap and drops whatever was waiting to go out. A packet "
        "already handed to the relay still finishes.",
        "If more than one thing runs, the bar names one: the playlist first, then the show, the TX loop, the "
        "wand loop, a replay, and last a single send.",
        "A long name is shortened with … so the rest of the line stays readable.",
        "<b>Not shown:</b> the automatic replies of the AUTO tab and the <b>VIBRATE</b> button do not raise the "
        "bar. They still go out; the bar is about what you chose to play.",
    ])
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))


def story_imagine(S):
    S.append(H1("12", "IMAGINE: the random light show"))
    S.append(rule())
    S.append(P("IMAGINE makes effects for you. Start the show and the app invents a new effect, sends it, "
               "invents the next one, and keeps every one of them in a history, so a good surprise is never "
               "lost.", "lede"))
    S.append(ScreenSketch(IMAGINE_ROWS))
    S.append(P("The IMAGINE tab from top to bottom (a sketch of the order, not a screenshot).", "caption"))

    S.append(H2("12.1", "Running the show"))
    S.append(table(["Control", "What it does"], [
        [ui("START SHOW") + " / " + ui("STOP SHOW"), "Starts and stops it. The card reads SHOW ON or SHOW OFF; "
         "before the first effect it says ROLLING THE DICE…"],
        [ui("SKIP"), "Makes and sends a new effect now. It also works while the show is off: one effect at a "
         "tap."],
        [ui("SAVE THIS"), "Saves the effect on the card to the library (TX tab)."],
        [ui("NEXT WHEN EFFECT ENDS"), "On: the next effect is sent when the current one has played out — its "
         "length comes from the band engine. No gaps, no cut-off effects."],
        [ui("INTERVAL MS"), "Shown while that switch is off: a new effect every 500 to 30000 ms, in steps of "
         "250. − and + step it; drag the bar."],
        [ui("SHOW BUZZES"), "Off: the show's effects go out with their buzz removed. Lights only."],
        [ui("TUNE THE SHOW"), "What the show may make (section 12.3)."],
        [ui("PLAYLIST n"), "The playlist page of section 11.4. ← BACK returns here."],
    ], [0.30, 0.70], font_style="cells"))
    S.append(P("The show, the TX loop and a playlist take turns: starting one stops the others.", "small"))

    S.append(H2("12.2", "What the show makes"))
    S.append(P("The generator builds each effect out of the same parts as the Lab, then asks the band engine "
               "about it. <b>An effect is only used when the engine says the band plays it and an LED lights.</b> "
               "If luck runs out after 24 tries it falls back to a starting look, or — when you have restricted "
               "it — to your allowed colours, steady."))
    kinds = {"steady": "The colours just glow, then fade.",
             "arrange": "Rotate or Shuffle (section 5.1).",
             "builtIn": "One of the built-in effects the Lab shows first, mostly ones that use your colours.",
             "knob": "A built-in with one of its knobs set to another value (section 5.4). The name ends "
                     "“… turned”.",
             "recipe": "One of the sixteen ready-made motions (section 5.2).",
             "scenes": "A scene sequence: two to four looks in turn (section 8.1).",
             "rgb": "An extra, not a kind of its own: about one effect in five gets one colour replaced by an "
                    "RGB colour from outside the palette. The name ends “+ RGB”."}
    rows = []
    for key, label in SHOW_KINDS:
        share = f"{SHOW_WEIGHT[key]} in 20" if SHOW_WEIGHT[key] else "—"
        rows.append([ui(label.upper()), share, kinds[key]])
    S.append(table(["Kind (its switch in TUNE THE SHOW)", "How often", "What it is"], rows, [0.33, 0.12, 0.55],
                   font_style="cells"))
    S += bullets([
        "<b>Colours:</b> one colour, centre + corners, or five LEDs (five most often), picked from the "
        "29 visible palette colours and different from one another where it can.",
        "<b>Timing:</b> any of the four speeds, 2 to 7 plays, any fade, sometimes a hold. About one effect in "
        "five gets a buzz.",
        "<b>Who gets it:</b> every show effect carries a wake record for every band in range and repeat "
        "guard E1.",
        "<b>The name</b> says what it is and which colours: “ROTATE · 15 12 19 16 04”, “3 SCENES · 0D 17”.",
    ])

    S.append(H2("12.3", "TUNE THE SHOW"))
    S.append(P("One page of switches. The first line sums it up — “What the random light show may make. Now: "
               "Everything.” — or, once you restrict it, something like “4 of 6 kinds · no flashing · 3 colours”. "
               "<b>ALLOW EVERYTHING</b> appears then and undoes it all. The choices are remembered."))
    flash_b = ", ".join(BUILTIN_NAME[i] for i in SHOW_FLASH_BUILTINS)
    flash_r = ", ".join(SHOW_FLASH_RECIPES)
    S.append(table(["Block", "What you set", "Good to know"], [
        [ui("KINDS OF EFFECT"), "One switch per kind in the table above.",
         "With every kind off the show plays steady colours."],
        [ui("FLASHING") + " → " + ui("NO FLASHING"),
         f"Leaves out the built-ins {escape(flash_b)}; the motions {escape(flash_r)}; and anything else the band's "
         "engine shows going on and off twice a second or faster.",
         "The engine checks every effect, so a knob turned too far is caught too. Scenes then stay at least "
         "half a second each."],
        [ui("HOW FAST"), " · ".join(escape(v) for v in SHOW_SPEEDS) + ": one switch each.",
         "The time one frame lasts; a pass is 30 frames. At least one stays on."],
        [ui("ONLY THESE COLOURS"), "A grid of the 29 palette colours. Tap colours to keep the show to them; "
         "<b>EVERY COLOUR</b> clears the choice.",
         "None picked = every colour. With colours picked, effects that bring their own colours, and RGB, are "
         "left out — and the engine checks that no LED shows anything else."],
    ], [0.22, 0.44, 0.34], font_style="cells"))
    S.append(callout("note", "A calm show", [
        "Switch <b>NO FLASHING</b> on whenever someone nearby is sensitive to flashing light, or when the show "
        "should stay in the background. Add two or three colours under ONLY THESE COLOURS and switch Fast off, "
        "and the show keeps to a mood (cookbook 26)."]))

    S.append(H2("12.4", "HISTORY and MORE LIKE THIS"))
    S.append(P(f"Every effect the show makes lands in <b>HISTORY</b>, newest first. It keeps the last "
               f"{HISTORY_LIMIT} and survives closing the app. Each row plays its effect on a small band face."))
    S.append(table(["Do this", "What happens"], [
        ["Tap a row", "Sends that effect again. The line above the list says SENT: and its name."],
        ["Tap SAVE", "Saves it to the library: SAVED TO THE LIBRARY: and its name."],
        ["Tap MENU, or press and hold", "SEND · <b>MORE LIKE THIS</b> · <b>ADD TO PLAYLIST</b> · SAVE TO LIBRARY · "
         "<b>SHARE AS QR</b> · REMOVE FROM HISTORY."],
        ["Tap CLEAR", "CLEAR THE SHOW HISTORY? Saved presets stay in the library."],
    ], [0.30, 0.70], first_bold=True, font_style="cells"))
    S.append(P("<b>MORE LIKE THIS</b> opens a page of twelve live tiles under “LIKE:” and the effect's name. Each "
               "tile keeps most of the original and changes one thing: the colours, the timing, a knob of its "
               "built-in, the layout, or the motion under the same colours. Every one has been checked on the "
               "band engine."))
    S.append(table(["On the MORE LIKE THIS page", "What it does"], [
        ["Tap a tile", "Sends it."],
        ["Press and hold a tile", "SAVE TO LIBRARY · ADD TO PLAYLIST · MORE LIKE THIS (of this variation) · "
         "SHARE AS QR."],
        [ui("NEW SET"), "Twelve other variations of the same effect."],
        [ui("ORIGINAL"), "Sends the effect you started from."],
        [ui("← BACK"), "Back to the history."],
    ], [0.34, 0.66], font_style="cells"))
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))


def story_looks(S):
    S.append(H1("13", "Band preview, map and watch"))
    S.append(rule())
    S.append(P("None of this changes a packet. It changes how the app shows you the band: the face in the "
               "Lab and on every tile and row, the capture map in DIAG, and the band page on the Apple Watch.",
               "lede"))
    S.append(H2("13.1", "The SETTINGS screen at a glance"))
    S.append(P("The tab reads SETUP; the screen is titled SETTINGS. Top to bottom:"))
    S.append(table(["Block", "What is in it", "See"], [
        [ui("APPEARANCE"), "THEME, BASE COLOUR, and under STANDARD LOOK INSIDE VFD two switches: "
         "<b>MAP: STANDARD STREET MAP</b> and <b>BAND PREVIEW: STANDARD</b>.", "below"],
        [ui("BAND PREVIEW"), "How the band's face is drawn everywhere: STYLE, its sliders, SILHOUETTE.",
         "13.2, 13.3"],
        [ui("MAP"), "The heatmap of the capture map: HEATMAP, HEAT BY, RADIUS.", "13.4"],
        [ui("TRANSMISSION SETTINGS"), "TX MODE, <b>KEEP BAND AWAKE</b>, <b>WAKE ALL BANDS</b>, <b>STRIP CC03</b>, "
         "<b>RE-FIRE EVERY SEND</b>, BROADCAST STRENGTH and three timing sliders. Tap the title to fold it.",
         "10.1, 10.3, 10.5"],
        ["SCAN FILTER · BACKGROUND · APPLE WATCH · BOARD FIRMWARE · BOARD POWER · ABOUT",
         "Scanning, running in the background, the watch's favourites, the ESP32 board, the app version.",
         "not covered"],
    ], [0.26, 0.60, 0.14], font_style="cells"))
    S.append(table(["Switch (both off to begin with)", "On"], [
        [ui("MAP: STANDARD STREET MAP"), "The MAP box in DIAG holds the real street map — pan and zoom it — in "
         "place of the dot-matrix plot."],
        [ui("BAND PREVIEW: STANDARD"), "The band face at the top of the Lab is the smooth one the standard "
         "theme shows, in place of the dot-matrix face."],
    ], [0.36, 0.64], font_style="cells"))

    S.append(H2("13.2", "BAND PREVIEW: five styles"))
    S.append(P("A real band does not show five dots: its LEDs sit behind a puck that spreads their light. "
               "<b>STYLE</b> chooses how the app draws that. The block shows a live face playing the rainbow "
               "wheel while you adjust it, and the choice applies to the big face in the Lab, to every picker "
               "tile, to the history and playlist rows, and to the watch."))
    base = dict(n=34)
    S.append(FaceRow([
        (FACE_STYLES["dots"], "each LED as a disc", "dots"),
        (FACE_STYLES["glow"], "each light spreads\nfrom its LED", dict(base, kind="glow")),
        (FACE_STYLES["ring"], "corners light a band\ninside the edge", dict(base, kind="ring")),
        (FACE_STYLES["frosted"], "wide, soft light\nover the whole face", dict(base, kind="frosted")),
        ("Puck", "ring of light,\nblack face, artwork", dict(base, kind="puck", sil="classic", sil_size=0.3,
                                                            sil_opacity=1.0)),
    ]))
    S.append(P("The five styles with the same five colours (white centre; red, yellow, green, blue corners). "
               "Drawn by this manual with the app's own sums at the sliders' middle positions; the phone's "
               "face is finer.", "caption"))
    S.append(table(["STYLE", "What you see", "Its sliders"], [
        [escape(FACE_STYLES["dots"]), "Five discs, as the first versions drew it. No sliders, no silhouette: "
         "“PICK ANOTHER STYLE TO SEE THE LIGHT SPREAD THROUGH THE PUCK.”", "—"],
        [escape(FACE_STYLES["glow"]), "A bright spot at each LED with a soft glow round it.", "SPREAD, BRIGHTNESS"],
        [escape(FACE_STYLES["ring"]), "The corner LEDs feed a band of light just inside the edge; the centre LED "
         "lights the middle.", "SPREAD, BRIGHTNESS, RING WIDTH"],
        [escape(FACE_STYLES["frosted"]), "All five lights spread wide and run into each other.",
         "SPREAD, BRIGHTNESS"],
        [escape(FACE_STYLES["puck"]), "Modelled on a real band: the corner LEDs light a ring round the edge and "
         "their colours run into each other along it. The face is black, except where the artwork lets the "
         "light behind it through.", "SPREAD, BRIGHTNESS, RING WIDTH, CENTRE BACKLIGHT"],
    ], [0.20, 0.52, 0.28], font_style="cells"))
    S.append(table(["Slider", "What it changes"], [
        [ui("SPREAD"), "How far each LED's light reaches."],
        [ui("BRIGHTNESS"), "How bright the whole glow is drawn."],
        [ui("RING WIDTH"), "How wide the band of light at the edge is (Edge ring and Puck)."],
        [ui("CENTRE BACKLIGHT"), "Puck only: how much of the light behind the face comes from the centre LED "
         "and how much from the corners."],
    ], [0.26, 0.74], font_style="cells"))
    S.append(P("Every slider runs from 0 to 100 %: − and + move it by 5, or drag the bar.", "small"))

    S.append(H2("13.3", "SILHOUETTE and your own artwork"))
    S.append(P("<b>SILHOUETTE</b> puts a shape on the face: " + " · ".join(
        ui(FACE_SILS[k].upper()) for k in ("none", "classic", "rings", "custom")) + ". The last one appears once "
        "you have picked a picture with <b>CHOOSE MY IMAGE…</b> (later: CHOOSE ANOTHER IMAGE…)."))
    S.append(FaceRow([
        ("Three circles", "an emblem lit by\nthe centre LED", dict(base, kind="glow", sil="classic", sil_size=0.3,
                                                                  sil_opacity=0.9)),
        ("Three rings", "the outline of\nthe three circles", dict(base, kind="glow", sil="rings", sil_size=0.36,
                                                                 sil_opacity=1.0)),
        ("STENCIL (CARVING)", "the LEDs show\nthrough the cut", dict(base, kind="frosted", sil="classic",
                                                                     sil_size=0.42, stencil=True, sil_opacity=0.9)),
        ("+ INVERT", "cut and layer\nswapped", dict(base, kind="frosted", sil="classic", sil_size=0.42,
                                                    stencil=True, invert=True, sil_opacity=0.9)),
        ("Puck + rings", "the backlight comes\nthrough the artwork", dict(base, kind="puck", sil="rings",
                                                                         sil_size=0.36, sil_opacity=1.0)),
    ]))
    S.append(P("The built-in shapes, as an emblem, as a stencil and as backlit artwork (drawn by this manual "
               "with the app's own sums).", "caption"))
    S.append(table(["Control", "Shown when", "What it does"], [
        [ui("SILHOUETTE STRENGTH"), "Not Puck, STENCIL off", "The shape is an emblem lit by the centre LED. "
         "0 % cannot be seen, 100 % is solid."],
        [ui("LAYER OPACITY"), "Not Puck, STENCIL on", "How much light the layer round the cut still lets "
         "through."],
        [ui("FACE OPACITY"), "Puck", "How much the plain face still glows. 100 % = only the artwork glows."],
        [ui("SILHOUETTE SIZE"), "Any silhouette", "From a small badge up to the whole face."],
        [ui("ARTWORK TINT"), "Puck with MY IMAGE", "How much the picture's own colours tint the light: 0 % "
         "white light, 100 % full colour."],
        [ui("STENCIL (CARVING)"), "Not Puck", "Turns the shape into a cut in a layer over the LEDs — like a "
         "carved pumpkin. Through the cut you see the LEDs themselves."],
        [ui("INVERT (SWAP CUT AND SOLID)"), "Any silhouette", "Swaps which part is shape and which is not."],
        [ui("STENCIL EDGE"), "Any silhouette", "SOFT leaves the picture as it is. Higher makes a soft picture "
         "a hard two-tone shape."],
        [ui("STENCIL CUT"), "STENCIL EDGE above SOFT", "Moves the line between the two tones: more or less of "
         "the picture counts as shape."],
    ], [0.27, 0.23, 0.50], font_style="cells"))
    S.append(KeepTogether([
        H3("Recipe: turn a photo into artwork"),
        P("Any picture works: <b>its bright parts glow, its colours tint the light, and a picture with a clear "
          "background keeps its own shape.</b> A photo is mostly soft greys, so it needs two more steps."),
        numbered([
            "SETTINGS → BAND PREVIEW → <b>STYLE</b> → PUCK (RING + ARTWORK).",
            "<b>SILHOUETTE</b> → CHOOSE MY IMAGE… → CHOOSE A PICTURE, and pick one from Photos. Strong "
            "contrast and a simple subject work best.",
            "<b>SILHOUETTE SIZE</b>: raise it until the picture fills as much of the face as you like.",
            "<b>STENCIL EDGE</b>: raise it from SOFT until the greys turn into clean shapes. Then "
            "<b>STENCIL CUT</b>: slide it until the right amount of the picture glows.",
            "If the background glows and the subject is dark, switch <b>INVERT</b> on.",
            "<b>ARTWORK TINT</b>: down for white light, up for the picture's own colours. "
            "<b>FACE OPACITY</b> 100 % for a black face with only the artwork lit. "
            "<b>CENTRE BACKLIGHT</b> to taste.",
        ]),
        FaceRow([
            ("As picked", "soft: bright parts\nglow a little", dict(base, kind="puck", sil="custom", art=star_art,
                                                                  sil_size=0.36, sil_opacity=0.9)),
            ("STENCIL EDGE up", "clean shape,\nfull glow", dict(base, kind="puck", sil="custom", art=star_art,
                                                              sil_size=0.36, sil_opacity=0.9, hardness=0.7, cut=0.6)),
            ("STENCIL CUT moved", "more of the picture\ncounts as shape", dict(base, kind="puck", sil="custom",
                                                                               art=star_art, sil_size=0.36,
                                                                               sil_opacity=0.9, hardness=0.7,
                                                                               cut=0.85)),
            ("+ INVERT", "the surround glows,\nthe shape is dark", dict(base, kind="puck", sil="custom", art=star_art,
                                                                       sil_size=0.36, sil_opacity=0.9, hardness=0.7,
                                                                       cut=0.6, invert=True)),
        ]),
        P("The recipe on a stand-in picture (a soft star): the picture as picked, after STENCIL EDGE, after "
          "STENCIL CUT, and inverted.", "caption")]))
    S.append(P("If a picture cannot be used the sheet says THAT PICTURE COULD NOT BE READ. The picture is "
               "kept with the style, and the iPhone passes both on to the watch.", "small"))

    S.append(H2("13.4", "The map and its heatmap (DIAG → MAP)"))
    S.append(P("The capture map shows where packets were logged with a position, and where the app estimates "
               "transmitters to be. It is the first section of the DIAG tab; tap the title <b>MAP</b> to fold "
               "it away."))
    S.append(HeatSketch())
    S.append(P("The MAP box with HEATMAP and PINS on (a sketch).", "caption"))
    S.append(table(["Control", "Where", "What it does"], [
        ["CAPTURES · TRANSMITTERS · BOTH", "DIAG → MAP", "What the pins stand for."],
        [ui("REFRESH"), "DIAG → MAP", "Reads the logged positions again."],
        [ui("HEATMAP"), "DIAG → MAP, and SETTINGS → MAP", "Shades the map by what was heard where."],
        [ui("PINS"), "DIAG → MAP", "Shows or hides the pins, so the heat can be seen on its own."],
        [ui("HEAT BY") + " PACKETS / SIGNAL", "DIAG → MAP, and SETTINGS → MAP",
         "PACKETS: how many were heard at a spot. SIGNAL: how strong the best one was."],
        [ui("RADIUS") + " " + " / ".join(a for a, _ in HEAT_RADIUS), "SETTINGS → MAP",
         "How far one heat cell spreads: " + ", ".join(f"{int(b)}" for _, b in HEAT_RADIUS) + " metres."],
    ], [0.32, 0.28, 0.40], font_style="cells"))
    S += bullets([
        "Each heat cell gathers what was logged in a square of about 11 metres.",
        "HEAT BY PACKETS shows where you spent time near a transmitter; HEAT BY SIGNAL shows where you were "
        "closest to one.",
        "Press and hold the plot → OPEN STREET MAP, or switch MAP: STANDARD STREET MAP on to have the street "
        "map in the box all the time. The heatmap is drawn on both.",
        "An empty box says NO GPS-TAGGED CAPTURES YET — RECORD A SESSION WITH LOCATION ON.",
    ])

    S.append(H2("13.5", "Apple Watch: the MAGICBAND+ page"))
    S.append(P("The watch app has four pages; swipe to the last one, <b>MAGICBAND+</b>. There the watch acts "
               "as a band: its own Bluetooth listens for effect broadcasts, and it plays what it hears with "
               "the same frames a band would make — the effect, its fade, a short dark gap, and again, until "
               "a different effect arrives. It listens only while this page is open."))
    S.append(FaceRow([
        ("Wrist up", "the whole screen is the band,\nin your BAND PREVIEW style",
         dict(n=34, kind="puck", sil="classic", sil_size=0.3, sil_opacity=1.0)),
        ("Wrist down", "only the corner and core\nlights, on black",
         dict(n=34, kind="glow", spread=0.12, gain=1.0, body=False)),
    ], size=82, watch=True))
    S.append(P("The MAGICBAND+ page with the wrist up and with the wrist down (drawn by this manual).",
               "caption"))
    S += bullets([
        "<b>The whole screen is the band</b>, edge to edge: no text, no clock bar, no page dots.",
        "<b>It uses your style</b> from SETTINGS → BAND PREVIEW, your picture included; the iPhone sends it "
        "with its regular updates. With Five dots chosen the watch uses the Puck style, so it is always a lit "
        "face.",
        "<b>Wrist down</b>, the page drops the artwork and the face: everything is black except the four "
        "corner lights and the core, drawn as bright as they go.",
        "<b>The dimming is the watch's own.</b> watchOS dims the display when the wrist goes down, and no app "
        "can stop that. The app does not dim anything itself, and it keeps the page in front instead of "
        "letting the watch return to the clock.",
    ])
    S.append(callout("tip", "Two watch settings that help", [
        "On the watch, in Settings → Display &amp; Brightness: switch <b>Always On</b> on, so the lights stay "
        "visible with the wrist down, and set <b>Wake Duration</b> to <b>70 seconds</b>, so the full face "
        "stays up longer after a tap."]))
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))


def build_story():
    S = []
    S.append(NextPageTemplate("body"))
    S.append(PageBreak())

    # ---------------- Contents ----------------
    S.append(G.SectionMark("Contents"))
    S.append(Paragraph("Contents", ST["h1"]))
    S.append(rule())
    toc = G.toc_table()
    toc.spaceAfter = 6
    S.append(toc)
    S.append(PageBreak())
    S.append(callout("tip", "How to read this manual", bullets([
        "<b>Bold capitals</b> such as <b>3 · MOTION</b> or <b>ANY COLOUR</b> are names exactly as the screens "
        "show them (the VFD theme writes everything in capitals).",
        f"{hx('Monospace', 8.6)} is hex, the bytes of a packet: two digits a byte, {hx('00', 8.6)} to "
        f"{hx('FF', 8.6)}, counting 0–9 then A–F ({hx('0A', 8.6)} = 10, {hx('10', 8.6)} = 16, "
        f"{hx('7F', 8.6)} = 127, {hx('FF', 8.6)} = 255). The Lab writes the bytes; the hex is here so you can "
        "read them.",
        "This manual shows the iPhone app in its VFD theme. Android and the standard theme have the same "
        "Lab.",
        "Sections 1–10 are about building an effect in the LAB tab; 11–13 are about playing effects and "
        "about how the app draws the band; 14 is the cookbook.",
    ], "callout_b")))
    S.append(Spacer(1, 6))

    # ---------------- 1 The one-page idea ----------------
    S.append(H1("1", "The one-page idea"))
    S.append(rule())
    S.append(P("A MagicBand+ listens for short Bluetooth broadcasts. One broadcast is one <b>packet</b>. "
               "Everything you build in the Lab is one packet, and a packet is always the same few parts in the "
               "same order.", "lede"))
    S.append(IdeaDiagram())
    S.append(Spacer(1, 9))
    S += bullets([
        f"<b>A packet</b> = the company id {hx('83 01', 8.6)}, then an optional <b>wake record</b>, an "
        "optional <b>repeat guard</b>, and <b>one effect record</b>. The wake record and the guard light "
        "nothing; they decide which bands react and whether a repeat plays again.",
        f"<b>The effect record</b> starts {hx('E9', 8.6)} and a length byte. Inside it: a <b>2-byte header</b> "
        "(the timing) and then a small <b>program</b>: keep it to 21 bytes (the box below says why).",
        "<b>The program</b> is a list of <b>steps</b>. The band runs them once, top to bottom, the moment the "
        "packet arrives: steps that set the <b>colours</b>, then steps that set the <b>motion</b>, then "
        "optionally one <b>buzz</b> byte. Then it plays the result: 30 frames a pass, as many passes as the "
        "timing says, and a fade.",
        "<b>Motion is settings, not film.</b> The band has an engine with about a hundred numbered "
        "<b>parameters</b> (brightness, what each LED shows, three oscillators …). A motion step just sets some "
        "of them. A <b>built-in effect</b> is a ready-made bundle of such settings stored in the band; its "
        "<b>knobs</b> are the few settings it lets you hand over.",
    ])
    S.append(callout("tip", "The numbers to remember", bullets([
        f"<b>27</b> bytes is all one broadcast carries after {hx('83 01', 8.6)}. With a wake record and a "
        "repeat guard that leaves room for a 15-byte program, with only a guard 21, with neither 23.",
        f"<b>{MAX_SLOT}</b> bytes is the program to stay within. The band accepts a program of up to "
        f"<b>{MAX_PROGRAM}</b> bytes, but the app's builder notes that the band keeps a received program in a "
        f"{MAX_SLOT}-byte slot, and that a longer one does not play as written (section 8.3).",
        f"<b>19</b> bytes is the longest scene sequence, <b>{STORED_SIZE}</b> bytes the size of a stored "
        "effect. The Lab counts for you and says so when a change does not fit.",
    ], "callout_b")))

    S.append(H2("1.1", "Where everything is: the ten tabs"))
    S.append(P("The VFD theme shows its tabs as two rows of five. There is no MAP tab any more: the map is a "
               "section of DIAG. The four this manual is about are outlined. While anything is being sent, an "
               "<b>ON AIR</b> bar appears just above the tabs, on every tab (section 11.7)."))
    S.append(TabBar(marked=("TX", "IMAGINE", "LAB", "SETUP")))
    S.append(table(["Tab", "What it is for", "In this manual"], [
        [ui("LAB"), "Build one effect, see what the band will do with it, send it, save it.", "Sections 2–10"],
        [ui("TX"), "Your library of saved effects: send, loop, favourites (as a list or a grid of tiles), folders, "
         "search, the playlist, sharing.",
         "Section 11"],
        [ui("IMAGINE"), "The random light show: it makes new effects on its own and keeps a history of them.",
         "Section 12"],
        [ui("SETUP"), "The SETTINGS screen (the tab reads SETUP where the full word does not fit): "
         "transmission switches, the band preview, the map.", "Sections 10 and 13"],
        [ui("DIAG"), "Status, and the capture map with its heatmap.", "Section 13.4"],
        [ui("LINK"), "Connects the relay that transmits for the iPhone (an Android phone or the ESP32 board). "
         "Without a linked relay nothing goes on air.", "Sections 10.5, 15"],
        [ui("SCAN") + " · " + ui("WAND") + " · " + ui("AUTO") + " · " + ui("LOGS"),
         "Listening for packets, Starlight wand codes, automatic replies and recorded sessions.", "Not covered"],
    ], [0.24, 0.56, 0.20], font_style="cells"))
    S.append(CondPageBreak(FH * 0.5))
    S.append(Spacer(1, 10))

    # ---------------- 2 The LAB screen ----------------
    S.append(H1("2", "A tour of the LAB screen"))
    S.append(rule())
    S.append(P("The Lab is one long page under a bar that never moves. The <b>pinned bar</b> shows a small "
               "live face of your packet, the band's verdict and SEND · UNDO · SAVE · COMPARE. Everything under "
               "it scrolls, the big band display first. The numbered sections follow the packet: each one edits "
               "one part of it, and folds to a single row when you are not using it.", "lede"))
    S.append(LabMap())
    S.append(P("The Lab from top to bottom (a sketch of the order, not a screenshot), and the part of the "
               "packet each row changes. Here sections 2 and 3 are open and the other six are folded. The "
               "random light show is no longer here: it has its own tab, IMAGINE (section 12).", "caption"))
    S.append(H2("2.1", "Gestures"))
    S.append(P("Everything the Lab answers to. The quick ones (the pinned bar, folding, swiping a row, "
               "dragging a row's bar) have their own sections: 2.2, 2.4 and 2.11."))
    S.append(table(["Do this", "Where", "What happens"], [
        ["Tap", "The big band display", "Sends the packet. The line beside it reads TAP BAND TO SEND. SEND in the "
         "pinned bar does the same from anywhere on the page."],
        ["Press and hold", "The big band display",
         "RESET THE PACKET? Back to the first starting look. UNDO brings the old packet back."],
        ["Tap", "SEND · UNDO · SAVE · COMPARE in the pinned bar", "Send the packet · take back the last change · "
         "keep it as a preset · open the BEFORE / NOW page (section 2.2)."],
        ["Tap", "A face under LAST EDITS", "The Lab takes that earlier packet again. UNDO returns."],
        ["Tap", "A section's title, or a folded section's row", "Folds the section to one row with a summary, or "
         "opens it again. The Lab remembers it (section 2.4)."],
        ["Tap", "A row with a value", "Opens its choices (section 2.10)."],
        ["Swipe left / right", "LAYOUT, SPEED, PLAYS, FADE, START, HOLD, BUZZ, a scene's HOLD",
         "Left: the choice before the current one. Right: the one after. No picker opens (section 2.11)."],
        ["Drag", "The bar at the right of a KNOB row or a percent / time row",
         "The value follows your finger and is applied when you lift it (section 2.11)."],
        ["Press and hold", "A KNOB row, a parameter row or a gradient row",
         "RESET …? Puts that one setting back to its idle value (“Back to 25 % (20).”)."],
        ["Drag", "The SLIDE bar on top of a picker", "The value follows your finger and is applied when you "
         "lift it. The picker stays open."],
        ["Tap", "The ? at the right of an open section's title", "Folds a short explanation in or out."],
        ["Tap", "UNDO", "Takes back the last change to the packet. It is in the pinned bar all the time (dim "
         "while there is nothing to take back) and beside ADD A STEP after a change."],
        ["Tap / press and hold", "A row under MY PRESETS",
         "Tap loads it into the Lab. Press and hold offers LOAD IN LAB and DELETE."],
    ], [0.19, 0.31, 0.50], first_bold=True))
    S.append(callout("tip", "Pickers show you the result", [
        "Most choices open as a <b>grid of live band faces</b>, titled … — TAP ONE: each tile plays "
        "<i>your</i> packet with that choice made, so you pick by looking. The tile in use is outlined "
        "brighter, and a name too long for its tile runs across it as a ticker. Choices that would not fit "
        "in the packet are left out of the grid. Colours open as a grid of colour blocks. Only the choices "
        "that cannot be shown as light (BUZZ, RANGE, the wake fields, REPEAT GUARD) open as plain lists."]))

    S.append(KeepTogether([
        H2("2.2", "The pinned bar, LAST EDITS and COMPARE"),
        P("The bar under the header stays where it is while the page scrolls, so the face, the verdict "
          "and four buttons are in reach from every section."),
        PinCompareSketch(),
        P("Left: the pinned bar with LAST EDITS, and the top of the page that scrolls under it. Right: the "
          "COMPARE page. Sketches.", "caption")]))
    S.append(table(["In the bar", "What it shows or does"], [
        ["The small face", "Plays the packet, live, in the style chosen under SETTINGS → BAND PREVIEW. It is "
         "there to watch. Tapping to send and holding to reset stay on the big band display below, unchanged."],
        ["The headline", "The first line of the verdict, the same words as on the card WHAT THE BAND WILL DO: "
         "BAND PLAYS THIS · 8.5 S · MOVES, or BAND IGNORES THIS: … as an alarm."],
        ["The summary line", "The layout, the motion, BUZZ when there is one, and the packet's size: FIVE LEDS · "
         "BREATHE · 20 B. A built-in with its own colours starts OWN COLOURS. After SAVE the line tells you how "
         "the save went, until the packet changes."],
        [ui("SEND"), "Transmits the packet under its LABEL, as a tap on the band display does."],
        [ui("UNDO"), "Takes back the last change. Dim while there is nothing to take back."],
        [ui("SAVE"), "Keeps the packet with its LABEL as a preset, exactly as SAVE further down the page does "
         "(section 2.12). Set the LABEL first."],
        [ui("COMPARE"), "Opens the COMPARE page in place of the scrolling part. Tap it again, or ← BACK, to "
         "close. Dim until you have changed something."],
    ], [0.22, 0.78], font_style="cells"))
    S.append(P(f"<b>LAST EDITS</b> appears once the Lab has held two packets. It keeps the last "
               f"{NUMBER_WORDS[LAB_EDITS_LIMIT]} different packets as small live faces, the oldest at the left, the "
               "newest at the right, the one in the Lab now in a box (a narrow screen shows the newest that "
               "fit). Tap a face and the Lab takes that packet again; the line under the card says BACK TO AN "
               "EARLIER PACKET — UNDO RETURNS, and UNDO does bring back the packet you just left. A packet you "
               "go back to moves to the right end; none is listed twice. The strip is still there after you "
               "close the app."))
    S.append(P("<b>COMPARE</b> puts two packets side by side: <b>BEFORE</b>, the packet as it was before your "
               "last change (the one UNDO would restore), and <b>NOW</b>. Each has a large live face, its "
               "verdict and its summary line."))
    S.append(table(["Button", "What it does"], [
        [ui("KEEP BEFORE"), "Closes the page and takes the last change back. It is UNDO: the packet you leave "
         "stays one UNDO away."],
        [ui("KEEP NOW"), "Closes the page. Nothing changes."],
        [ui("SEND BEFORE") + " · " + ui("SEND NOW"), "Transmits that one and leaves the page open, so you can "
         "judge the two on the band itself, one after the other. The ON AIR bar (section 11.7) names them LAB · "
         "BEFORE and LAB · NOW."],
    ], [0.30, 0.70], font_style="cells"))
    S.append(P("COMPARE looks one change back. To compare with something older, tap its face under LAST EDITS "
               "first: that packet becomes NOW and the one you left becomes BEFORE.", "small"))

    S.append(H2("2.3", "The band display and WHAT THE BAND WILL DO"))
    S.append(P("The big face, the first thing in the part that scrolls, plays the packet exactly as the app's "
               "engine renders it, frame by frame, then loops. It is drawn in the style you chose under SETTINGS → BAND PREVIEW (section 13.2); "
               "every small face in the app follows the same style. Beside it: the verdict, the layout and motion in words, the buzz name, and the "
               "colours used. Under it the card <b>WHAT THE BAND WILL DO</b> gives the full verdict. It is "
               "worked out again after every change, by the same engine that draws the preview — which the "
               "app's documents describe as checked against the band's own firmware. Where this manual says "
               "<i>checked on the band's firmware</i>, it is repeating those documents."))
    S.append(table(["The card says", "It means"], [
        ["BAND PLAYS THIS · 8.5 s · MOVES · BUZZ", "Accepted. How long it lasts, whether anything moves, whether it buzzes."],
        ["BAND PLAYS THIS · … · STEADY", "Accepted; the picture does not change over time."],
        ["BAND IGNORES THIS: …", "The band would drop the whole packet. The reason follows (section 15)."],
        ["BAND PLAYS IT, BUT EVERY LED STAYS DARK", "Accepted, but nothing lights. Add a colour step or pick another built-in."],
        ["TOO LONG TO TRANSMIT", "More than one broadcast can carry. Remove a step or the wake record — or "
         "send it in two parts with BUILD A LONG EFFECT (section 8.3)."],
        ["A plain line under the headline", "A caution: a close-range wake record, no repeat guard, a band-match step."],
        ["22 BYTES", "The size of the whole packet."],
    ], [0.42, 0.58], font_style="cells"))

    S.append(H2("2.4", "Folded sections"))
    S.append(P("Each of the eight numbered sections folds to one boxed row: its number and name at the left, a "
               "summary of what it holds at the right. Tap the row to open the section; tap an open section's "
               "title to fold it again. <b>2 · COLOURS</b> and <b>3 · MOTION</b> start open and the other six "
               "start folded. From then on the Lab remembers what you opened and what you folded, also after "
               "you close the app."))
    S.append(table(["Folded row", "Reads, for example", "The summary tells you"], [
        ["1 START FROM", ui("FIVE COLOURS"), "The starting look the packet still is. YOUR OWN PACKET once you "
         "have changed anything."],
        ["2 COLOURS", ui("5 LEDS · 15 12 19 16 04"), "The layout and the palette codes of its colours. Also ONE "
         "COLOUR · 16, CENTRE + CORNERS …, CUSTOM · 3 COLOURS …, or EFFECT'S OWN COLOURS."],
        ["3 MOTION", ui("BREATHE · 2 KNOBS TURNED"), "The motion's name, and how many knobs of the built-in it "
         "calls have a value of their own."],
        ["4 TIMING", ui("FAST · 5 PLAYS · 1 S FADE"), "Speed, plays and fade (PLAYS ONCE, NO FADE). A hold and a "
         "late start are added when the packet has them: · HOLD 0.5 S · AFTER 1 S."],
        ["5 BUZZ", ui("DOUBLE TAP"), "The pattern's name, or NONE."],
        ["6 WHO GETS IT", ui("EVERY BAND · GUARD ON"), "The range: NO WAKE (no wake record), EVERY BAND, or a "
         "strength such as -60 DBM. Then whether the packet has a repeat guard."],
        ["7 EVERY STEP", ui("6 STEPS · 14/31 BYTES"), "How many steps the program has, and how many of the effect "
         "record's 31 bytes are used."],
        ["8 EVERY PARAMETER", ui("9 SET"), "How many engine parameters the program leaves off their idle value, "
         "or NONE SET."],
    ], [0.21, 0.29, 0.50], first_bold=True, font_style="cells"))
    S += bullets([
        "A folded row is a read-out of the whole packet at a glance: fold everything and the eight rows tell "
        "you what you have built without scrolling.",
        "A summary too long for the row is cut short. The ? of a section shows only while the section is open.",
        "A packet without an effect in it, such as the wake ping, shows only <b>1 START FROM</b>.",
    ])

    S.append(H2("2.5", "1 · START FROM"))
    S.append(table(["Control", "What it does", "In the packet"], [
        [ui("SEE THEM ALL PLAY"), "Opens every starting look as a live band face. Tap one to take it.",
         "Replaces the whole packet."],
        [ui("LOOK"), "The same list by name: twelve simple looks (One colour … Rainbow wheel), then the "
         "recorded park effects, a wake ping, and experiments. Reads “Your own packet” once you change "
         "anything.", "Replaces the whole packet."],
    ], [0.22, 0.50, 0.28], font_style="cells"))
    S.append(P("The twelve simple looks all share one frame: no wake record, repeat guard E1, timing "
               f"{hx('00 25', 8.6)} (fast, plays 5 times, 1 s fade: 7.5 s of light) and no buzz."))

    S.append(H2("2.6", "2 · COLOURS"))
    S.append(table(["Control", "What it does", "In the packet"], [
        [ui("LAYOUT"), "One colour · Centre + corners · Five LEDs · Effect's own colours. Reads "
         "“Custom · n colours” for a colour step of another shape.",
         "Writes the colour step at the start of the program; “Effect's own colours” removes it."],
        ["One row per colour", "All LEDs — or Centre and Corners — or Centre, Top-right, Bottom-right, "
         "Bottom-left, Top-left. Shows the palette code (#16) or RGB #…. Tap to open PICK A COLOUR.",
         "One colour byte of the colour step."],
        [ui("PICK A COLOUR"), "The 32 palette colours as blocks with their codes, eight to a row. 1D is off, "
         "1E (OWN) the band's own colour, 1F (RND) random.", "The low five bits of that colour byte."],
        [ui("ANY COLOUR"), "Under the grid: TYPE RRGGBB (six hex digits, like FF8800), or tap one of sixteen "
         "quick colours. The band shows the nearest it can.",
         "Adds an any-colour write right after the colour step (section 4.3)."],
    ], [0.22, 0.46, 0.32], font_style="cells"))

    S.append(H2("2.7", "3 · MOTION"))
    S.append(table(["Control", "What it does", "In the packet"], [
        [ui("SEE EVERY MOTION PLAY") + " / " + ui("MOTION"),
         "Every motion applied to your packet, as live faces: Steady, Rotate, Shuffle, the sixteen ready-made "
         "motions, then every built-in effect. “(own colours)” marks built-ins that ignore your colours.",
         "Replaces everything between the colours and the buzz."],
        [ui("MAKE A SCENE SEQUENCE"), "Turns the packet into two scenes that take turns. Then one row per "
         "scene (SCENE 1 OF 2 · HOLD 0.5 s) with its colours under it, and + ADD SCENE.",
         "Replaces the program with colour steps and waits (section 8)."],
        [ui("STORED ON BAND"), "Reads NONE YET or “2 KEPT”. SEND THIS TO THE BAND AS STORED 1…4, then USE "
         "STORED n IN THIS PACKET, or FORGET it.",
         "Sends a separate store packet; USE writes a 2-byte call (section 8.2)."],
        [ui("BUILD A LONG EFFECT"), "Cuts a program that is too long into a part kept on the band and a packet "
         "that calls it, and sends the two.", "Two packets (section 8.3)."],
        ["KNOB rows and plain rows", "Under those: one row for every setting the motion made, in words — "
         "“KNOB · PER-LED OFFSET / CHANCE: 25 % (20)” or “BRIGHTNESS: FOLLOWS OSCILLATOR 1”. Tap to change, "
         "press and hold to reset. A percent or a time has a bar at its right to drag (section 2.11).", "A knob changes the hand-over step; a plain row changes a parameter write."],
    ], [0.22, 0.48, 0.30], font_style="cells"))

    S.append(H2("2.8", "4 · TIMING, 5 · BUZZ, 6 · WHO GETS IT"))
    S.append(table(["Control", "What it does", "In the packet"], [
        [ui("SPEED") + ", " + ui("PLAYS") + ", " + ui("FADE"), "How long each frame lasts, how many passes, "
         "the fade-out at the end. A line underneath adds it up: 7.5 S OF LIGHT + 1 S FADE. Swipe any timing "
         "row left or right to step through its choices (section 2.11).",
         "The second timing byte."],
        [ui("START") + ", " + ui("HOLD"), "A delay before the effect starts; how long the last picture is held "
         "before the fade.", "The first timing byte."],
        [ui("BUZZ"), "No buzz or one of eleven patterns. The phone plays the pattern as you pick it.",
         "The last byte of the program, B0–BB."],
        [ui("FEEL THIS BUZZ ON THE PHONE"), "Plays the chosen pattern on the phone again, pulse for pulse.",
         "Nothing."],
        [ui("RANGE"), "No wake record, Every band in range, or a signal strength from “Most of a room” to "
         "“Touching”.", "Adds, changes or removes the wake record's last byte."],
        ["Stays engaged · Wake length · Repeat gap · Wake channel", "Shown once there is a wake record: its "
         "other fields.", "The wake record's first two bytes."],
        [ui("REPEAT GUARD"), "None, Marker E1, E2, E3 or E0.", "The 2-byte marker in front of the effect."],
    ], [0.27, 0.43, 0.30], font_style="cells"))

    S.append(H2("2.9", "7 · EVERY STEP and 8 · EVERY PARAMETER"))
    S.append(P("<b>7 · EVERY STEP — TAP TO CHANGE</b> is the program exactly as the band reads it: one boxed "
               "row per step, with its bytes, its name and what it does. The first two rows are the timing "
               "bytes. Tap a row for its menu: what it is NOW, each part you can change, "
               "<b>TYPE ITS BYTES…</b> (the verdict updates at once) and <b>REMOVE THIS STEP</b> (the timing "
               "rows cannot be removed)."))
    S.append(P("Every instruction is named and read exactly, the park's recorded packets included: nothing in "
               "a packet the band accepts is left as unexplained bytes."))
    S.append(P("<b>8 · EVERY PARAMETER</b> is the engine's whole settings sheet in eleven groups. A group row "
               "starts with <b>+</b> while it is folded and <b>-</b> while it is open, and shows how many "
               "parameters it has, or “2 SET” when the program changed some: + OSCILLATOR 2: 9 · - OSCILLATOR "
               "1: 2 SET. Tap a group to open it; the one that was open folds. Changed rows are "
               "highlighted, and a percent or a time has a bar to drag in its row (section 2.11). Tap a parameter for its choices as live faces, a slider where one makes sense, and "
               "<b>TYPE A BYTE…</b> (section 2.10). Three groups are drawn as pictures instead of rows of "
               "numbers: colour slots, gradients and patterns. What the Lab then writes:"))
    S += bullets([
        "if the program already writes that parameter directly, that byte is changed in place;",
        "if the parameter is a knob of the built-in the program calls, the value goes into the hand-over step "
        "(one byte less);",
        f"otherwise a new step {hx('D0', 8.6)} <i>parameter value</i> is added at the end of the program, "
        "before the buzz. If an in-place change would be overridden later in the program, the Lab also falls "
        "back to this.",
    ])
    S.append(P("Under the two sections: <b>ADD A STEP</b> (One colour, all LEDs · Centre + corners · Five LED "
               "colours · Rotate · Shuffle · Built-in effect · Set a parameter · Vibration), placed before the "
               "buzz, and <b>UNDO</b>."))
    S.append(H2("2.10", "Pickers, sliders and pictures"))
    S.append(table(["You tap", "You get"], [
        ["A choice: LAYOUT, MOTION, a timing row, a scene's HOLD, a parameter, a knob",
         "A page titled … — TAP ONE with every choice as a live band face. ← BACK leaves without a change."],
        ["A percent parameter or knob (a level)",
         "The grid, and on top of it a slider that reads “SLIDE: 50 % (40)”. Drag it and lift: the value is "
         "applied and the picker opens again on the new packet, so you can go on adjusting. Also "
         "<b>TYPE A PERCENT…</b> (0 to 100) and <b>TYPE A BYTE…</b>."],
        ["A timer: an oscillator period or a pattern speed",
         "The slider, <b>TYPE SECONDS…</b> (“Seconds for one cycle, 0.2 to 25.4”) and <b>TYPE A BYTE…</b>."],
        ["Gradient 1 or Gradient 2 (its colours)",
         "The grid plus <b>COMPARE AS COLOUR STRIPS</b>: every choice as a strip of its colours, one under "
         "the other, so the 36 built-in gradients can be compared side by side. Tap a strip to take it."],
        ["A colour slot", "COLOUR SLOT n — TAP ONE: sixteen quick colours and the palette as live tiles, or "
         "<b>TYPE RRGGBB…</b>."],
        [ui("TYPE A BYTE…"), "Two hex digits for anything: “00–7F fixed, 80+ follows a driver” (section 6.3)."],
    ], [0.34, 0.66], font_style="cells"))
    S.append(LabPictures())
    S.append(P("Three groups of 8 · EVERY PARAMETER, drawn as pictures (sketches).", "caption"))
    S += bullets([
        "<b>Colour slots (RGB)</b>: five rows, one per slot — a block of the colour, “SLOT 1 #RRGGBB” and the "
        "LEDs that show it (CENTRE, TOP-R, BOT-R, BOT-L, TOP-L, or NOT SHOWN). Under them <b>TOGETHER</b>: all "
        "five side by side. One colour is one row, not three separate red, green and blue numbers.",
        "<b>Gradients</b>: Gradient 1 and Gradient 2 each show the strip of colours they use. Once the "
        "program defines one, <b>YOUR GRADIENT A</b> / <b>B</b> appear as colour blocks with their codes: tap "
        "a block to pick its colour, <b>ADD COLOUR</b> (up to five), <b>REMOVE LAST</b>, and "
        "<b>USE A AS GRADIENT 1</b> while nothing uses it. The line above says USED BY GRADIENT 1 or NOT USED.",
        "<b>Sequences (patterns)</b>: a bit pattern is a row of on / off cells — tap a cell to flip it. A "
        "value list is a row of level bars — tap a bar to set its level. A pattern no level follows says "
        "NOTHING FOLLOWS IT and offers <b>BRIGHTNESS FOLLOWS IT</b>. The first 48 steps are shown.",
    ])

    S.append(KeepTogether([
        H2("2.11", "Quick changes: swipe a row, drag a bar"),
        P("Two shortcuts change a value without opening its picker, so the pinned face stays in view "
          "while you try things. Tapping a row still works everywhere, as before."),
        ScreenSketch(QUICK_ROWS, panel=236),
        P("Rows with a quick control (a sketch).", "caption")]))
    S += bullets([
        "<b>Swipe a row to step.</b> On <b>LAYOUT</b>, <b>SPEED</b>, <b>PLAYS</b>, <b>FADE</b>, <b>START</b>, "
        "<b>HOLD</b>, <b>BUZZ</b> and a scene's HOLD row (SCENE 1 OF 2), swipe the row to the <b>left</b> for "
        "the choice <b>before</b> the current one in its list, and to the <b>right</b> for the one "
        "<b>after</b>. The dim hint at the row's right end, &lt; PREV  NEXT &gt;, shows which ways are open "
        "(where the row has room for it): at the first choice there is no &lt; PREV, at the last no NEXT &gt;.",
        "BUZZ plays each pattern on the phone as you step to it. A step that would not fit in the packet is "
        "refused: … THAT CHOICE DOES NOT FIT IN THE PACKET. A value that is not in the list (typed bytes) steps "
        "to the nearest listed choice in that direction.",
        "The other rows do not step: a colour, LOOK, MOTION, RANGE, the wake fields and REPEAT GUARD open "
        "their choices on a tap only.",
        "<b>Drag the bar in a row.</b> A KNOB row or a parameter row whose value is a fixed percent or a time "
        "(an oscillator period, a pattern speed) has a slim bar at its right end. Drag along it: the words in "
        "the row follow your finger. Lift: the value is applied, as one change that one UNDO takes back. The "
        "bar runs from 0 to 100 % (00–7F); a time never goes down to 0.",
        "A <b>tap</b> on the bar, or anywhere on the row, still opens the full picker with its SLIDE bar, TYPE "
        "A PERCENT… and TYPE A BYTE… (section 2.10). Press and hold still resets the setting.",
        "<b>No bar</b> on a row whose value <b>FOLLOWS</b> a driver (an oscillator, a pattern, random): there "
        "is no single amount to put on a bar. Tap the row and pick a fixed amount first if you want one. Rows "
        "that are a choice and not an amount (a shape, a source, a gradient) have no bar either.",
    ])

    S.append(H2("2.12", "Under the builder"))
    S.append(table(["Control", "What it is for"], [
        [ui("HEX OUTPUT") + ", " + ui("LABEL"), "The finished packet as hex — type or paste any packet here to "
         "load it — and the name it is sent and saved under."],
        [ui("PACKET INSPECTOR"), "What kind of packet it is, and its raw bytes; tap a byte to edit it."],
        [ui("SEND") + " · " + ui("SAVE") + " · " + ui("TAG"), "SEND transmits (the same as tapping the band). "
         "SAVE stores the packet with its label as a preset. The pinned bar's SEND and SAVE do the same. TAG puts the label on matching raw packets."],
        [ui("ALL BAND CONTROLS"), "A fold-out list of every instruction the band understands, in eleven "
         "families. Tap a control to read what it does and its FORMAT, then ADD TO PACKET (section 5.5)."],
        [ui("MY PRESETS (n)"), "Your saved packets with their hex. Tap to load, the star marks an Apple Watch "
         "favourite, the bin deletes."],
    ], [0.30, 0.70], font_style="cells"))
    S.append(P("The page ends with two unrelated tools (MBLE TAP and HAWKEYE THEMES); they are not part of "
               "building an effect and are not covered here. A saved preset also appears in the library on the "
               "TX tab (section 11).", "small"))
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    # ---------------- 3 How commands stack ----------------
    S.append(H1("3", "How commands stack"))
    S.append(rule())
    S.append(P("The band does not see “a rotating rainbow”. It sees a row of bytes and reads them once, left to "
               "right. Each step changes something; what you see is whatever is left when it reaches the end. "
               "So <b>order matters</b>.", "lede"))
    S.append(flow([
        ("time", "Header: 2 timing bytes", "00 25", "Read first. When to start, how fast, how many passes, the fade."),
        ("colour", "Colour step", "0E …  or  0F …", "Fills the colour slots and says which LED shows which slot. "
         "Put it first: it re-points the LEDs at their own colours."),
        ("colour", "Any colour (optional)", "D2 55 rr gg bb", "Overwrites a colour slot with an RGB colour. "
         "It has to come after the colour step, or the colour step overwrites it again."),
        ("motion", "Motion", "30 · 31 · 48 xx · 58 … 48 xx", "Rotate or Shuffle; or a built-in effect, which "
         "sets many parameters at once. Knob values are handed over directly in front of the call."),
        ("param", "Parameter writes (optional)", "D0 pp vv", "Adjust single settings. They come after the "
         "built-in, so they win over what the built-in set."),
        ("buzz", "Buzz (optional)", "B0 – BB", "One byte, last. B0 means no buzz."),
    ]))
    S.append(H2("3.1", "The rules"))
    S.append(table(["Rule", "Why", "What to do"], [
        ["The program runs once, top to bottom.", "The band reads it when the packet arrives, then plays the "
         "result for as long as the timing says.", "Think of the program as setting the stage, not as a film."],
        ["A later step overrides an earlier one.", "Two steps that write the same setting: the second one is "
         "what the band keeps.", "Put adjustments after the thing they adjust."],
        ["A colour step resets what the LEDs show.", "A per-LED colour step points every LED back at its own "
         "colour slot; the reset-style colour steps clear the colours altogether.",
         "Colours first, then motion. The Lab's COLOURS section always edits the leading colour step."],
        ["A built-in call sets many parameters at once.", "A built-in is a small program stored in the band. "
         "Some move your colours; others bring their own and your colour step makes no difference.",
         "Pick the built-in, then look at the rows under MOTION to see what it set."],
        ["Knobs go in front, tweaks go behind.", "A built-in reads up to eight handed-over values; a slot you "
         f"do not hand over counts as {hx('0C')}. A parameter write after the call changes what it left.",
         "Use the KNOB rows first (cheaper); use 8 · EVERY PARAMETER for anything else."],
        ["Some bytes stop the program.", "A byte that is not an instruction ends the reading there; so does a "
         "failed test or band-match step. A wait pauses it.", "Never leave stray bytes in the middle."],
        ["The buzz goes last.", "The Lab keeps the vibration byte as the final byte and adds new steps in front "
         "of it.", "Use 5 · BUZZ; it is always in the right place."],
        ["A step the band cannot read loses the whole packet.", "A wrong length, or a call to a built-in or "
         "stored effect that does not exist, and the band ignores everything — colours included.",
         "Watch WHAT THE BAND WILL DO after every change."],
    ], [0.25, 0.42, 0.33], font_style="cells"))

    need("`03 04 05 07 08`, `15`–`1F`, `35`–`43`, `49 4B 4D 4F`, `90`–`9F` and `E0`–`EF` are not" in
         read("docs/PACKET_REFERENCE.md"), "PACKET_REFERENCE.md 5.2c")
    S.append(KeepTogether([
        H3("Bytes that are not instructions"),
        P("The packet reference lists what the band does with a first byte that is no instruction: it "
          "<b>stops reading the program</b> there and ignores the rest. What it has set up so far still plays."),
        table(["Byte where a step should start", "What the band does"], [
            [hx("03 04 05 07 08") + " · " + hx("15") + "–" + hx("1F") + " · " + hx("35") + "–" + hx("43") + " · " +
             hx("49 4B 4D 4F") + " · " + hx("90") + "–" + hx("9F") + " · " + hx("E0") + "–" + hx("EF"),
             "Not instructions: the program ends here."],
            [hx("80") + "–" + hx("87"), "A test: the program stops if it is true."],
            [hx("88") + "–" + hx("8F"), "A test: the program carries on only if it is true. (The tests compare two "
             "values: equal, less, a shared bit, either non-zero, in range.)"],
            [hx("00"), "Does nothing; the Lab pads a stored effect with it."],
        ], [0.46, 0.54], font_style="cells")]))

    # worked examples
    S.append(H2("3.2", "Six worked examples, growing one step at a time"))
    S.append(P("Each example shows the packet as the Lab's HEX OUTPUT would, a coloured strip of its bytes, and "
               "a plain reading of every byte. Examples 2 to 5 leave the company id and the two timing bytes "
               "out of the reading: they are the same as in example 1."))
    ex1 = compose([all_(0x16)], guard=0)
    ex2 = compose([five(RAINBOW5)], guard=0)
    ex3 = compose([five(RAINBOW5), [0x30]], guard=0)
    ex4 = compose([two(0x1B, 0x15)] + split_recipe("Crossfade"), guard=0)
    ex5 = compose([two(0x1B, 0x15)] + split_recipe("Crossfade wave"), guard=0)
    ex6 = compose([two(0x1B, 0x15)] + split_recipe("Crossfade wave"), buzz=2, range_dbm=-50, guard=1)
    need(ex6 == COOKBOOK[12]["bytes"], "worked example 6 / cookbook 13")

    def example(n, title, intro, bs, after=None, skip_id=False):
        out = [KeepTogether([H3(f"Example {n} — {title}"), P(intro), hexbox(bs, escape(size_line(bs))),
                             ByteStrip(bs)]),
               reading(bs, skip_id, skip_time=skip_id)]
        if after:
            out.append(after)
        return out

    S += example(1, "one solid colour",
                 "The smallest useful packet: the company id, one effect record, a colour step and the buzz byte.",
                 ex1)
    S += example(2, "five colours",
                 "Swap the colour step for the five-LED form. The record grows by four bytes, and the length byte "
                 "grows with it: the Lab keeps it right for you.", ex2, skip_id=True)
    S += example(3, "+ Rotate",
                 "One more byte after the colours. It sets nothing you can see by itself; it tells the engine to "
                 "move whatever the colour step set.", ex3, skip_id=True,
                 after=callout("note", "Order, shown", [
                     "The rotate byte comes after the colour step because it works on “the current colours”. "
                     "This is the pattern for every motion: colours first, then what happens to them."]))
    S += example(4, "a built-in effect with a knob",
                 "Now a two-colour layout and the ready-made motion “Crossfade”. It is three steps: hand a value "
                 "over, call a built-in, then set the oscillator the handed-over value points at.", ex4, skip_id=True,
                 after=callout("tip", "Read it as a sentence", [
                     f"{hx('58 F4', 8.6)}: “here is one value for the next built-in: F4”. {hx('48 82', 8.6)}: "
                     "“run built-in 82”; its knob 1 is the Blend position, so the Blend position becomes F4, "
                     f"which means <i>follow Oscillator 3</i>. {hx('D1 46 02 0F', 8.6)}: “make Oscillator 3 a "
                     "sine, 3 s long”. Result: the blend between the two colours swings back and forth. "
                     "The Lab expects the hand-over step directly in front of the call."]))
    S += example(5, "+ one parameter tweak",
                 "One more parameter write after the built-in: give each next LED a little more blend than the "
                 "one before. The ready-made motion “Crossfade wave” is exactly this.", ex5, skip_id=True,
                 after=P("The tweak is after the call on purpose. Written before it, the built-in could set the "
                         "same parameter again afterwards and your value would be lost. This is also what the "
                         "Lab does when you change a setting in 8 · EVERY PARAMETER: it writes at the end, just "
                         "before the buzz."))
    S += example(6, "+ buzz, + range, + repeat guard",
                 "The same effect, finished: the buzz byte becomes a double tap, a wake record limits it to "
                 "bands within about arm's length, and a repeat guard makes one broadcast play once. This "
                 "packet is full: 27 of 27 bytes.", ex6)
    S.append(callout("note", "What changed outside the effect record", [
        "The wake record and the repeat guard sit <i>in front of</i> the effect record and are not part of "
        "the program. Nothing inside the effect changed between examples 5 and 6 except the last byte "
        f"({hx('B0', 8.6)} → {hx('B2', 8.6)}). That is why 4 · TIMING, 5 · BUZZ and 6 · WHO GETS IT can be "
        "changed at any time without disturbing the colours or the motion."]))
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    # ---------------- 4 Colours ----------------
    S.append(H1("4", "Colours"))
    S.append(rule())
    S.append(P("The band has five LEDs: a centre and four corners. The bytes always name them in the same "
               "order (confirmed on a real band, says the packet reference).", "lede"))
    S.append(FaceOrder())
    S.append(P("The LED order: centre, then clockwise from top-right.", "caption"))
    S.append(H2("4.1", "The layouts"))
    S.append(table(["LAYOUT", "Colour step", "Bytes", "How to read the bytes"], [
        ["One colour", "Solid colour", hxk("0E E0+colour"), f"{hx('0E F6')} = all five LEDs, colour 16. The top "
         "three bits of the second byte pick the LEDs, the low five bits the colour."],
        ["Centre + corners", "Per-LED colours, 2", hxk("0F 40+c 40+c"), f"{hx('0F 5B 55')} = centre 1B, corners 15."],
        ["Five LEDs", "Per-LED colours, 5", hxk("0F A0+c ×5"), f"{hx('0F B5 B2 B9 B6 A4')} = 15, 12, 19, 16, 04 in LED order."],
        ["Effect's own colours", "none", "—", "No colour step. For built-ins that bring their own colours."],
    ], [0.20, 0.19, 0.20, 0.41], font_style="cells"))
    S.append(P("The Solid colour step can also light a single corner; the Lab offers this when you tap the step "
               "in 7 · EVERY STEP:"))
    S.append(table(["Second byte starts", "LEDs", "Example"], [
        [hx("E0") + " (the Lab) or " + hx("00"), "All five LEDs", hx("0E F6") + " · recorded park packets often use the 00 form, e.g. " + hx("0E 02")],
        [hx("20"), "Top-right only", hx("0E 36")], [hx("40"), "Bottom-right only", hx("0E 56")],
        [hx("60"), "Bottom-left only", hx("0E 76")], [hx("80"), "Top-left only", hx("0E 96")],
    ], [0.26, 0.24, 0.50], font_style="cells"))
    S.append(P("Two more colour instructions exist in ALL BAND CONTROLS: <b>Packed RGB</b> "
               f"({hx('13', 8.6)} + 5 bytes: all five LEDs at once, a coarse colour each, 64 colours) and "
               f"<b>Quick colour</b> ({hx('6x', 8.6)}: one byte that lights the centre or the corners in one of "
               "eight colours)."))

    S.append(H2("4.2", "The 32-colour palette"))
    S.append(P("A colour byte holds a palette code from 00 to 1F, not red-green-blue. The blocks below are the "
               "colours the app draws for each code, with the app's names. The band sends every colour through "
               "its own colour correction, so the LED can look a little different from a screen. The names are the "
               "app's labels and a few are loose (0E is called Pink and drawn red; 12 is called Lime and drawn "
               "yellow): trust the block and the preview, not the name."))
    S.append(PaletteGrid())
    S.append(Spacer(1, 4))
    S.append(table(["Code", "Means"], [
        [hx("00") + "–" + hx("1C"), "Twenty-nine colours. Several codes share a name (seven pinks, four cyans, "
         "two whites, two blues, two purples); they are different shades."],
        [hx("1D"), "<b>Off.</b> The LED stays dark. Useful for a dark centre, or a gap in a gradient."],
        [hx("1E"), "<b>The band's own colour</b> (the grid shows OWN, the list shows “Unique”). Each band has "
         "one; it cannot be known from outside the band, so the preview cannot show it."],
        [hx("1F"), "<b>Random</b> (RND): a palette colour the band picks when the effect starts."],
    ], [0.14, 0.86], font_style="cells"))
    half = 16
    rows = []
    for i in range(half):
        row = []
        for j in (i, i + half):
            row += [Chips([j], 9.5), hx(f"{j:02X}"), escape(COLOUR_NAME[j]), hx(f"{0xE0 | j:02X}"),
                    hx(f"{0x40 | j:02X}"), hx(f"{0xA0 | j:02X}")]
        rows.append(row)
    S.append(KeepTogether([
        H3("The colour byte for every code"),
        P("The same colour is a different byte in each layout, because the top bits say which layout it is. "
          "Use this to read a packet's hex: find the byte, read the code.", "small"),
        table(["", "Code", "Name", "One colour", "Centre + corners", "Five LEDs"] * 2, rows,
              [0.03, 0.066, 0.15, 0.07, 0.105, 0.079] * 2, font_style="cells")]))

    S.append(H2("4.3", "ANY COLOUR (RGB)"))
    S.append(P("The palette is not the limit. Each LED shows a <b>colour slot</b>, and a slot is three engine "
               "parameters: red, green and blue, each 00–7F. The colour step fills the slots from the palette; "
               "a parameter write placed right after it can overwrite a slot with any RGB. Checked on the "
               "band's own firmware, says the controls list."))
    S.append(table(["Slot", "Parameters", "Which LED uses it"], [
        ["Slot 1", hx("55 56 57"), "One colour: all LEDs · Centre + corners: the centre · Five LEDs: centre"],
        ["Slot 2", hx("58 59 5A"), "Centre + corners: the corners · Five LEDs: top-right"],
        ["Slot 3", hx("5B 5C 5D"), "Five LEDs: bottom-right"],
        ["Slot 4", hx("5E 5F 60"), "Five LEDs: bottom-left"],
        ["Slot 5", hx("61 62 63"), "Five LEDs: top-left"],
    ], [0.13, 0.20, 0.67], font_style="cells"))
    S.append(table(["Bytes", "Reading", "Cost"], [
        [hx("0E FB D2 55 7F 20 00"), "One colour, then slot 1 = red 7F, green 20, blue 00: every LED a custom "
         "orange (the packet reference's example).", "5 bytes"],
        [hx("0F 5B 55 D5 55 rr gg bb rr gg bb"), "Centre and corners, then slots 1 and 2 in one step: two "
         "custom colours.", "8 bytes"],
        [hx("0F … D2 5B rr gg bb"), "Five LEDs, one custom colour on slot 3 only.", "5 bytes"],
    ], [0.36, 0.52, 0.12], font_style="cells"))
    S += bullets([
        "<b>Byte cost:</b> 5 bytes for the first custom colour, 3 more for each neighbouring slot written in "
        "the same step; slots that are not neighbours each start a new 5-byte step. Five custom colours do "
        "not fit in one broadcast next to a wake record; three or four do.",
        "<b>In the Lab:</b> tap a colour row → ANY COLOUR → type RRGGBB. The Lab converts the screen colour "
        "to slot values for you and shows the row as “RGB #FF8800”. Picking a palette colour again removes the "
        "custom colour from that LED; changing LAYOUT drops custom colours of LEDs the new layout no longer has.",
        "<b>How the values work:</b> red and blue are linear; green goes through the band's green correction "
        "like every other colour. That is why the bytes are not simply half of the RRGGBB you typed.",
        "ANY COLOUR is offered for the leading colour step (the one 2 · COLOURS edits), not for the colours "
        "of later scenes.",
        "<b>The slots as colours:</b> 8 · EVERY PARAMETER → Colour slots (RGB) lists the five slots as five "
        "colours with the LEDs that show each, and TOGETHER (section 2.10). Tap a slot for quick colours, the "
        "palette as live tiles, or TYPE RRGGBB… — the same any-colour write, made from the other end.",
    ])
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    # ---------------- 5 Motion ----------------
    S.append(H1("5", "Motion"))
    S.append(rule())
    S.append(P("Motion is everything between the colour step and the buzz. The Lab offers it in four strengths: "
               "two one-byte movers, sixteen ready-made motions, the band's built-in effects, and — for "
               "anything else — the parameters themselves (section 6).", "lede"))
    S.append(H2("5.1", "Steady, Rotate and Shuffle"))
    S.append(table(["MOTION", "Bytes", "What the band does"], [
        ["Steady", "none", "The colours just glow, then fade."],
        ["Rotate", hx("30"), "Your colours circle the band: they move one LED round each time the "
         "<i>arrangement hold</i> runs out."],
        ["Shuffle", hx("31"), "Your colours swap places: they jump to random LEDs each time the hold runs out."],
    ], [0.16, 0.12, 0.72], font_style="cells"))
    S.append(P(f"The hold is parameter {hx('36', 8.6)} (Arrangement hold, idle 25 %): how long the colours stay "
               f"put before they move. Set it in 8 · EVERY PARAMETER → Clock &amp; arrangement, or with the step "
               f"{hx('7B', 8.6)} <i>hold</i>. The colours can move at most once per frame, so a slow SPEED also "
               "slows them. Two related steps: <b>LED order</b> "
               f"({hx('10', 8.6)} + 5 bytes) fixes which colour slot each LED reads, and <b>LED mask</b> "
               f"({hx('7A', 8.6)} <i>mask</i>) sets which LEDs are allowed to light."))

    S.append(H2("5.2", "The sixteen ready-made motions"))
    S.append(P("These appear in the MOTION grid right after Shuffle. Each is a few ordinary steps built from "
               "engine parameters — “each checked on the band engine and firmware”, says the app's list — and "
               "every value in them can be changed afterwards from the rows under MOTION. Section 6.11 opens "
               "each one up."))
    S.append(table(["Motion", "What you see", "Bytes", "Size"],
                   [[f"<b>{escape(n)}</b>", escape(note), hx(hexs(bs)), f"{len(bs)}"] for n, note, bs in RECIPES],
                   [0.19, 0.37, 0.36, 0.08], font_style="cells"))

    S.append(H2("5.3", "Built-in effects and their knobs"))
    S.append(P(f"The band stores 58 small effects, numbered {hx('80', 8.6)} to {hx('B9', 8.6)}. The step "
               f"{hx('48', 8.6)} <i>id</i> runs one. The Lab lists the 53 that light up when called on their own "
               "after a colour step; the other five (86, 87, 8B, 8E, 99) stay dark alone — they are parts used "
               "by other built-ins. The names say what the band was seen to do."))
    S += bullets([
        "<b>Uses yours</b>: it animates the colours of the colour step in front of it.",
        "<b>Own colours</b>: it brings its own; the colour step makes no difference, so choose LAYOUT → "
        "Effect's own colours and save the bytes.",
        "<b>Knobs</b>: the settings it accepts. Knob 1 is the first handed-over value, knob 2 the second, and "
        "so on. The number in brackets is the engine parameter the value ends up in (section 6).",
        "“Steady (needs parameters to move)” built-ins set the stage but nothing moves until you set a "
        "parameter or a knob.",
    ])
    rows = []
    for ident, name, uses, featured in sorted(BUILTINS):
        knobs = KNOBS.get(ident, {})
        text = " · ".join(
            f"<b>{slot}</b> " + ", ".join(f"{escape(pname(t))} ({t:02X})" for t in targets)
            for slot, targets in sorted(knobs.items())) or "—"
        rows.append([hx(f"{ident:02X}"), escape(name) + (" *" if featured else ""),
                     "Uses yours" if uses else "Own colours", text])
    S.append(table(["Id", "Name (* = shown first in the grid)", "Colours", "Knobs: slot and the parameter it sets"], rows,
                   [0.06, 0.31, 0.13, 0.50], font_style="cells"))

    S.append(H2("5.4", "What a KNOB row is"))
    S.append(P("When the program calls a built-in, the Lab lists that built-in's knobs under MOTION as "
               "highlighted rows starting <b>KNOB ·</b>, each with its current value in words. Tap one and pick "
               "a value (or TYPE A BYTE…); press and hold to reset it."))
    S.append(flow([
        ("param", "Hand-over step", "58 v1   ·   59 v1 v2   ·   5A v1 v2 v3 …",
         "Carries one to eight values. The first byte says how many: 58 = one, 59 = two … 5F = eight."),
        ("motion", "Built-in call", "48 id", "The built-in copies each value into the parameter that knob "
         "belongs to. A slot that was not handed over counts as 0C."),
    ], left=0.40))
    S += bullets([
        f"Example: {hx('59 20 60 48 AE', 8.6)} is the ready-made motion “Twinkle”. Two values for Sparkle (AE): "
        "knob 1, how often a spark starts = 20; knob 2, how slowly a spark fades = 60. “Twinkle, busy” is the "
        f"same call with {hx('70 40', 8.6)}: more sparks, quicker fade.",
        "To set knob 3 you must also carry knobs 1 and 2. The Lab fills the ones you did not set with 0C.",
        f"A knob costs one byte per value plus one for the hand-over. The same setting as a parameter write "
        f"({hx('D0', 8.6)} <i>parameter value</i>) costs three, so the Lab uses the knob whenever it can.",
        f"The form {hx('4A', 8.6)} <i>id value</i> calls a built-in with exactly one handed-over value in a "
        "single step.",
    ])

    S.append(H2("5.5", "Every other instruction: ALL BAND CONTROLS"))
    S.append(P("The fold-out list near the bottom of the Lab holds every instruction the band understands. "
               "Tap a family, tap a control, read it, then ADD TO PACKET; the new step lands before the buzz "
               "and can be edited in 7 · EVERY STEP. The families, with the instructions this manual uses:"))
    rows = []
    for fam, blurb, controls in CONTROL_FAMILIES:
        names = ", ".join(f"{escape(n)} ({hx(fmt.split()[0])})" for n, fmt, _, _ in controls)
        rows.append([f"<b>{escape(fam)}</b>", escape(blurb), names])
    S.append(table(["Family", "What it is for", "Controls (first byte)"], rows, [0.17, 0.30, 0.53],
                   font_style="cells"))
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    # ---------------- 6 Engine parameters ----------------
    S.append(H1("6", "The engine parameters"))
    S.append(rule())
    S.append(P("Behind every effect is one settings sheet: 103 numbered parameters, 00 to 66. Every motion, the "
               "built-in ones included, works by writing them. This section explains the sheet as a system "
               "first; the full tables follow.", "lede"))
    S.append(H2("6.1", "Writing a parameter"))
    S.append(table(["Step", "Meaning", "Example"], [
        [hx("D0 pp vv"), "Set parameter pp to vv.", hx("D0 37 F0") + " — Brightness follows Oscillator 1."],
        [hx("D1 pp v1 v2"), "Set pp and the next one. The second digit of the first byte is how many "
         "<i>extra</i> values follow (D0 one value, D1 two, D2 three …).",
         hx("D1 3D 02 0A") + " — Oscillator 1 shape = Sine, period = 20 steps."],
        ["8 · EVERY PARAMETER", "The same thing without hex: open the group, tap the parameter, pick a value.",
         "Brightness → Follows Oscillator 1"],
    ], [0.20, 0.44, 0.36], font_style="cells"))
    S.append(P("Other steps change a parameter in gentler ways (ALL BAND CONTROLS → Engine parameters and "
               f"Randomness): copy one into another ({hx('02', 8.6)}), move it halfway toward a value "
               f"({hx('06', 8.6)}), nudge it up or down ({hx('2E', 8.6)}, {hx('2F', 8.6)}), set it at random in a "
               f"range ({hx('22', 8.6)}, {hx('23', 8.6)}) or pick one of up to eight listed values "
               f"({hx('0A', 8.6)})."))

    S.append(H2("6.2", "Each LED shows a source"))
    S.append(P("An LED does not hold a colour. It <b>shows a source</b>, and the source produces the colour, "
               "frame by frame. Idle, every LED shows “Indirect source A”, which is colour slot 1 — that is why "
               "a one-colour step lights all five. The colour steps re-point the LEDs for you:"))
    S.append(flow([
        ("colour", "What each LED shows", "parameters 10–14", "One per LED, in LED order. Its value is a source "
         "from the table below."),
        ("colour", "Indirect sources A–E", "parameters 15–19", "A relay: “A really is colour slot 1”. A is scaled "
         "by the Centre level (38), B–E by the Corner level (39)."),
        ("colour", "Colour slots 1–5", "parameters 55–63", "The actual red, green, blue. Filled by the colour "
         "step or by ANY COLOUR."),
        ("param", "LED mask and Brightness", "parameters 31, 37", "Which LEDs may light, and how bright all of "
         "them are."),
        ("motion", "Rotate / Shuffle", "30 · 31", "Moves the finished colours round the LEDs."),
    ], left=0.36))
    S.append(table(["Value", "Source", "What the LED shows"],
                   [[hx(f"{code:02X}"), escape(name), text] for (code, name), text in zip(SOURCES, [
                       "The colour in slot 1.", "The colour in slot 2.", "The colour in slot 3.",
                       "The colour in slot 4.", "The colour in slot 5.",
                       "Whatever parameter 15 names, scaled by the Centre level.",
                       "Whatever parameter 16 names, scaled by the Corner level.",
                       "Whatever parameter 17 names, scaled by the Corner level.",
                       "Whatever parameter 18 names, scaled by the Corner level.",
                       "Whatever parameter 19 names, scaled by the Corner level.",
                       "A mix of source A and source B, set by the Blend position (64).",
                       "The same mix, the other way round.",
                       "Gradient 1: the nearest colour of the ramp.", "Gradient 1: colours melt into each other.",
                       "Gradient 2, hard steps.", "Gradient 2, smooth.",
                       "A chase: source A when it is this LED's turn, source B otherwise.",
                       "Nothing: the LED stays dark.",
                       "Sparks of the LED's own colour that start at random and fade.",
                       "A level that wanders at random between source B and source A."])],
                   [0.10, 0.30, 0.60], font_style="cells"))

    S.append(H2("6.3", "Levels: a fixed amount, or FOLLOW something"))
    S.append(P("Most parameters are <b>levels</b>. A level byte is read in one of two ways, and this one rule is "
               "the key to all motion:"))
    S.append(table(["Byte", "Meaning", "Examples"], [
        [hx("00") + " – " + hx("7F"), "<b>A fixed amount.</b> 00 is nothing, 7F is full.",
         hx("40") + " = 50 % · " + hx("20") + " = 25 % · " + hx("7F") + " = full"],
        [hx("80") + " – " + hx("FF"), "<b>Follow a driver.</b> The byte is 80 plus the driver's number. The "
         "level is then whatever that driver is at this moment, so it changes over time.",
         hx("F0") + " = follow Oscillator 1 · " + hx("84") + " = a new random value every step"],
    ], [0.16, 0.50, 0.34], font_style="cells"))
    S.append(P("So “Brightness = F0” does not mean a brightness of F0. It means: <i>Brightness, go and read "
               "Oscillator 1</i>. Make Oscillator 1 a slow sine and the band pulses; make it a square and the "
               "band blinks. The drivers a level can follow, with the byte to write:"))
    half = (len(DRIVERS) + 1) // 2
    rows = []
    for i in range(half):
        row = [hx(f"{DRIVERS[i][0]:02X}"), escape(DRIVERS[i][1])]
        if i + half < len(DRIVERS):
            row += [hx(f"{DRIVERS[i + half][0]:02X}"), escape(DRIVERS[i + half][1])]
        else:
            row += ["", ""]
        rows.append(row)
    S.append(table(["Write", "To follow", "Write", "To follow"], rows, [0.09, 0.41, 0.09, 0.41],
                   font_style="cells"))
    S.append(P("A level can also follow any ordinary parameter: 80 plus that parameter's number. In the Lab the "
               "choices for a level are nine fixed amounts (0 % … full) and then “Follows …” for every driver.",
               "small"))

    S.append(H2("6.4", "The three oscillators"))
    S.append(P("An oscillator is a repeating wave. It lights nothing itself; it is something for a level to "
               "follow. There are three, so three things can move at different speeds at once. Each has:"))
    S.append(table(["Setting", "Osc 1", "Osc 2", "Osc 3", "What it is"], [
        ["Shape", hx("3D"), hx("41"), hx("46"), "The wave form (below), plus optional extras."],
        ["Period", hx("3E"), hx("42"), hx("47"), "How long one cycle takes. The value counts double motion "
         "steps: value × 0.2 s. 0A = 2 s, 0F = 3 s, 14 = 4 s."],
        ["Low", hx("3F"), hx("43"), hx("48"), "The value at the bottom of the wave (idle 0 %)."],
        ["High", hx("40"), hx("44"), hx("49"), "The value at the top of the wave (idle full)."],
        ["Phase", "—", hx("45"), hx("4A"), "Where in the cycle it starts, 0–255 = 0–100 %. Oscillator 1 has "
         "none."],
    ], [0.13, 0.09, 0.09, 0.09, 0.60], font_style="cells"))
    S.append(OscSketch())
    S.append(P("The shapes and their codes, two cycles each (sketches; the three random ones differ every "
               "time). Code 00 is flat: off.", "caption"))
    S.append(table(["Add to the shape", "Effect", "Example"], [
        [hx("80"), "Plays once and stays at the end, instead of repeating.", hx("86") + " = saw, once: a single ramp up (“Fade in, once”)"],
        [hx("40"), "Inverted: upside down.", hx("C6") + " = saw, once, inverted: a single ramp down (“Fade out, once”)"],
        [hx("10"), "Duty: the rising part takes the share of the cycle set by Oscillator duty (4B, idle 50 %).",
         hx("17") + " = square with a duty"],
        [hx("20"), "The period counts milliseconds instead of motion steps.", "—"],
    ], [0.18, 0.47, 0.35], font_style="cells"))
    S.append(P("Each oscillator gives two drivers: its <b>value</b> (F0, F2, F4) and its <b>phase</b> (F1, F3, "
               "F5) — its position in the cycle, as a ramp from 0 to full. Idle, Oscillator 1 is a "
               "saw of 2 s, Oscillator 2 a cosine of 4 s, Oscillator 3 a sine of 2 s."))

    S.append(H2("6.5", "Bit patterns and value lists"))
    S.append(P("Where an oscillator is a smooth wave, a <b>pattern</b> is a list of steps you write yourself. "
               "There are four: two <b>bit patterns</b> (each step is on or off) and two <b>value lists</b> "
               "(each step is a byte). Like oscillators they are drivers: a level follows one."))
    S.append(table(["Setting", "Bit 1", "Bit 2", "List 1", "List 2", "What it is"], [
        ["Data at", hx("06"), hx("07"), hx("08"), hx("09"), "Which parameter the pattern's bytes start at "
         "(the ten free “Pattern data” bytes, 24–2D)."],
        ["Length", hx("0A"), hx("0B"), hx("0C"), hx("0D"), "How many steps (1–127). Add 80 to play once and hold."],
        ["Speed", hx("51"), hx("52"), hx("53"), hx("54"), "How long the whole pattern takes, in motion steps."],
        ["Driver, hard", hx("E8"), hx("EA"), hx("EC"), hx("EE"), "Jumps from step to step."],
        ["Driver, smooth", hx("E9"), hx("EB"), hx("ED"), hx("EF"), "Glides from each step to the next."],
    ], [0.17, 0.08, 0.08, 0.08, 0.08, 0.51], font_style="cells"))
    S.append(P(f"A bit pattern reads its data eight steps to a byte, first step = the top bit. So the byte "
               f"{hx('AA', 8.6)} (binary 1010 1010) is on-off-on-off-on-off-on-off, and {hx('F0', 8.6)} "
               "(1111 0000) is four on, four off. The ready-made motion “Flash pattern” hands exactly such a "
               "byte to a built-in that makes Brightness follow Bit pattern 1."))
    S.append(P("You do not have to work the bytes out: 8 · EVERY PARAMETER → Sequences (patterns) draws each "
               "bit pattern as on / off cells and each value list as level bars, and a tap changes a step "
               "(section 2.10). The rows under the pictures still set the length, the speed and where the data "
               "sits."))

    S.append(H2("6.6", "Gradients"))
    S.append(P("A gradient is a ramp of colours that LEDs can be placed along. There are two. To use one, an "
               "LED has to show a gradient source (0C–0F in the sources table); several built-ins set that up "
               "for you and take the gradient as a knob."))
    S.append(table(["Setting", "Grad 1", "Grad 2", "What it is"], [
        ["Colours", hx("0E"), hx("0F"), "Which colour list: 80–A3 = one of the 36 built-in gradients, FF = your "
         "gradient A, FE = your gradient B, 7F = your RGB gradient, 00 = the whole palette."],
        ["Position", hx("4D"), hx("4F"), "Where along the ramp the first LED sits. Idle it follows Oscillator 1; "
         "make it follow an oscillator and the colours travel."],
        ["Spread", hx("4E"), hx("50"), "How much further along each next LED is. 0 = all LEDs the same colour."],
    ], [0.14, 0.09, 0.09, 0.68], font_style="cells"))
    S.append(P(f"Your own gradient: the step {hx('29', 8.6)} <i>count colours…</i> defines gradient A from up to "
               f"five palette colours (add 10 to the count for gradient B); {hx('12', 8.6)} defines a ramp of up "
               f"to three palette colours and {hx('28', 8.6)} one from raw RGB, both read with selector 7F. The "
               "starting look “Your gradient, travelling” is the model to copy (cookbook 9). In the Lab the "
               "group Gradients shows all of this as strips and blocks of colour, and COMPARE AS COLOUR STRIPS "
               "lays the choices out one under the other (section 2.10)."))
    half = len(GRADIENTS) // 2
    rows = []
    for i in range(half):
        row = []
        for sel, cols in (GRADIENTS[i], GRADIENTS[i + half]):
            row += [hx(f"{sel:02X}"), Chips(cols), hx(" ".join(f"{c_:02X}" for c_ in cols), 6.9)]
        rows.append(row)
    S.append(KeepTogether([
        H3("The 36 built-in gradients"),
        table(["Write", "Colours", "Palette codes"] * 2, rows, [0.07, 0.22, 0.21] * 2, font_style="cells")]))

    S.append(H2("6.7", "Blend, chase, twinkle and shimmer"))
    S.append(P("Four sources make colour move between LEDs without a gradient. They share three parameters, "
               "which mean something different for each:"))
    S.append(table(["Source", "Blend position (64)", "Per-LED offset / chance (65)", "Chase groups / decay (66)"], [
        ["Blend (0A, 0B)", "How far from colour A to colour B. Follow an oscillator for a crossfade.",
         "How much further along each next LED is: the wave in “Crossfade wave”.", "—"],
        ["Chase (10)", "—", "The gap between lit LEDs.", "How many positions the chase cycles through."],
        ["Twinkle (12)", "—", "How often a spark starts.", "How slowly a spark fades."],
        ["Shimmer (13)", "—", "How often a spark starts.", "How slowly a spark fades."],
    ], [0.16, 0.28, 0.30, 0.26], font_style="cells"))

    S.append(H2("6.8", "Distance, the calculator and the inverter"))
    S.append(P("Three small helpers for a parameter that should depend on another. Each is a driver:"))
    S.append(table(["Helper", "Its parameters", "Drivers", "What you get"], [
        ["Distance", hx("32") + " position, " + hx("34") + " target, " + hx("35") + " width",
         hx("F7") + " straight, " + hx("FD") + " rounded", "A value that falls off as the position moves away "
         "from the target; the width says how wide the falloff is."],
        ["Calculator", hx("3A") + " operation, " + hx("3B") + " first, " + hx("3C") + " second", hx("F8"),
         "The result of one sum on two values. Operation: 0 ×, 1 ÷, 2 +, 3 −, 4 remainder, 5 ×/256, 6 larger, "
         "7 smaller."],
        ["Inverter", hx("4C") + " input", hx("FA") + " inverse, " + hx("F9") + " is-zero",
         "The opposite of the input, or “full when the input is zero”."],
    ], [0.13, 0.31, 0.19, 0.37], font_style="cells"))
    S.append(P("No ready-made motion uses these, and the sources give no recipe for them. Two built-ins (94 and "
               "95) take the distance settings as knobs. Treat them as advanced: change one value at a time and "
               "watch the preview.", "small"))

    S.append(H2("6.9", "Random"))
    S.append(table(["To get", "Use", "Bytes"], [
        ["A random colour, chosen when the effect starts", "Palette code 1F", hx("0E FF")],
        ["A level that changes at random every motion step", "Follow driver 84", hx("D0 37 84") + " (“Random brightness”)"],
        ["A level that is random every time it is read", "Follow driver F6", hx("D0 37 F6")],
        ["A level that is random but fixed for one play", "Follow driver 83 (the seed byte)", hx("D0 37 83")],
        ["A parameter set once to a random value in a range", "Random parameter", hx("22 37 20 80")],
        ["One of up to eight values you list", "Pick from a list", hx("0A 37 03 14 28 3C")],
        ["A different starting point each play", "Random clock", hx("0D")],
        ["Random waves", "Oscillator shapes 08, 0A, 0B", hx("D1 3D 0A 02") + " (the first step of “Flicker”)"],
    ], [0.42, 0.30, 0.28], font_style="cells"))
    S.append(P(f"<b>Reseed random</b> ({hx('01', 8.6)} <i>seed</i>) decides whether bands agree: 00 = different "
               "every play; FF = seeded from the band's Party ID, so bands of one party make the same choices; "
               "any other value = a fixed seed, every band identical."))

    S.append(H2("6.10", "The full reference, group by group"))
    S.append(P("The groups are the ones 8 · EVERY PARAMETER shows, in the same order. <b>Idle value</b> is what "
               "the parameter is when nothing sets it — and what a press-and-hold reset puts back."))
    for group in PARAM_GROUPS:
        S.append(KeepTogether([H3(group), P(escape(GROUP_BLURB[group]), "small")]))
        S.append(param_table(group))
        if group == "Engine state":
            S.append(P("The Lab leaves Engine state out of 8 · EVERY PARAMETER: these are counters the engine "
                       "keeps for itself.", "small"))

    S.append(H2("6.11", "Recipes to try, group by group"))
    S.append(P("Every recipe here is one of the app's ready-made motions, opened up: the bytes, and the same "
               "thing as settings you could make by hand in 8 · EVERY PARAMETER. Put a colour step in front."))
    S.append(H3("Brightness and Oscillator 1 — pulse, strobe, blink, fade"))
    S.append(P("All of these are the same two moves: shape Oscillator 1, then tell Brightness to follow it. "
               "Only the shape and the period differ."))
    S.append(recipe_table(["Pulse", "Pulse, fast", "Heartbeat", "Strobe", "Slow blink", "Fade in, once",
                           "Fade out, once", "Flicker", "Random flashes", "Random brightness", "LEDs take turns"]))
    S.append(callout("tip", "Make your own from these", bullets([
        "Slower or faster: change Oscillator 1 period (value × 0.2 s).",
        "Never fully dark: raise Oscillator 1 low from 0 % to, say, 25 %.",
        "Pulse only the corners: make Corner level (39) follow the oscillator instead of Brightness (37) — in "
        "a Centre + corners or Five LEDs layout.",
        "Two rhythms at once: Brightness follows Oscillator 1, and something else follows Oscillator 2 or 3.",
    ], "callout_b")))
    S.append(H3("Blend, chase, twinkle and Oscillator 3 — crossfade and sparks"))
    S.append(recipe_table(["Crossfade", "Crossfade wave", "Twinkle", "Twinkle, busy"]))
    S.append(P("The crossfades need a two-colour layout (Centre + corners): the built-in blends the centre "
               "colour and the corner colour, and its one knob is the Blend position."))
    S.append(H3("Sequences — a flash pattern"))
    S.append(recipe_table(["Flash pattern"]))
    S.append(P(f"Change the third value ({hx('AA', 8.6)}) to write your own rhythm, eight steps to the byte: "
               f"{hx('F0', 8.6)} four on, four off; {hx('CC', 8.6)} two on, two off; {hx('80', 8.6)} one short "
               "flash in eight. The fourth value is the second data byte, for patterns longer than eight steps "
               "(raise the length to match)."))
    S.append(H3("Gradients — colours that travel"))
    grad = sum(GRADIENT_LOOK, [])
    S.append(table(["Recipe · what you see", "Motion bytes", "The same thing as settings"], [
        ["<b>Your gradient, travelling</b><br/>A starting look. Your own five colours travel across the LEDs.",
         hx(hexs(grad)), "<br/>".join(escape(t) for _, _, _, t in read_program(grad))],
    ], [0.25, 0.22, 0.53], font_style="cells"))
    S.append(P("To travel through a built-in gradient instead, leave out the first step and set Gradient 1 "
               "colours to 80–A3. More spread puts the LEDs further apart on the ramp; a longer Oscillator 3 "
               "period makes it travel more slowly."))
    S.append(H3("Clock and arrangement, Distance and maths"))
    S.append(P(f"Rotate and Shuffle are the recipes for the arrangement: add {hx('30', 8.6)} or {hx('31', 8.6)} "
               "and adjust the Arrangement hold (36). The sources give no ready-made recipe for the distance "
               "falloff or the calculator."))
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    # ---------------- 7 Timing ----------------
    S.append(H1("7", "Timing"))
    S.append(rule())
    S.append(P("The two bytes in front of the program say when the effect starts, how fast it runs, how long "
               "it lasts and how it ends. They never change what the effect looks like, only its clock.",
               "lede"))
    look = LOOK_TIMING
    S.append(TimingStrip(look))
    S.append(P(f"The starting looks' timing, {hx('00 25', 8.6)}: five passes of 1.5 s and a 1 s fade.", "caption"))
    S.append(H2("7.1", "The five settings"))
    S.append(table(["Row", "Choices", "What it does"], [
        [ui("SPEED"), "<br/>".join(escape(s) for s in SPEED_LABEL), "How long each frame is shown. The band always "
         "draws 30 frames a pass, so a pass is 30 × the frame time."],
        [ui("PLAYS"), "Plays once … Plays 15 times", "How many passes. The frames are the same each pass."],
        [ui("FADE"), " · ".join(FADE_LABEL), "The ramp to black after the last pass. Motion keeps running "
         "through the fade."],
        [ui("START"), "Starts at once · After 0.1 s · 0.2 s · 0.5 s · 1 s · 1.3 s", "A wait before the effect "
         "begins. It does not change the frames. (The byte can hold any delay up to 1.26 s in 20 ms steps.)"],
        [ui("HOLD"), " · ".join(HOLD_LABEL), "How long the final picture is held at the start of the fade-out."],
    ], [0.12, 0.42, 0.46], font_style="cells"))
    S.append(H2("7.2", "How long an effect lasts"))
    S.append(callout("tip", "The sum", [
        "<b>start delay + (30 × frame time × plays) + fade</b>. The Lab shows it under 4 · TIMING "
        "(“7.5 S OF LIGHT + 1 S FADE”) and on the verdict card."]))
    rows = []
    for plays in (1, 2, 3, 5, 10, 15):
        rows.append([f"<b>{plays}</b>"] + [seconds(ms * 30 * plays) for ms in SPEED_MS])
    S.append(table(["PLAYS", "Fast (50 ms)", "Medium (100 ms)", "Slow (250 ms)", "Very slow (500 ms)"], rows,
                   [0.16, 0.21, 0.21, 0.21, 0.21], font_style="cells"))
    S.append(P("So the shortest effect is 1.5 s and the longest 225 s (3 min 45 s), before the fade. "
               "Three more examples:"))
    S.append(KeepTogether([TimingStrip(t) for t in ((0, 0, 1, 1, 3), (0, 0, 0, 0, 2), (50, 0, 2, 3, 1))] + [
        P("Red heartbeat (medium, 3 plays, 0.5 s fade) · White strobe (fast, 2 plays, no fade) · a slow "
          "single pass that starts after 1 s and fades for 2 s.", "caption")]))
    S.append(H2("7.3", "Speed is the frame time, not the rhythm"))
    S += bullets([
        "The engine's own rhythms — oscillator periods, pattern speeds, scene holds — count <b>motion steps of "
        "0.1 s</b>, whatever SPEED is. A “2 s sine” is 2 s at every speed.",
        "SPEED decides how often the band redraws. At Fast it redraws twice per motion step and everything is "
        "smooth; at Very slow it redraws every 0.5 s, so a quick pulse turns into jumps.",
        "Rotate and Shuffle can move at most once per frame.",
        "Rule of thumb: choose SPEED for smoothness (Fast or Medium for anything that moves quickly), then "
        "use PLAYS to reach the length you want.",
    ])
    S.append(H2("7.4", "Reading the two bytes"))
    S.append(table(["Byte", "Add up", "Examples"], [
        ["First: start / hold", "HOLD: No hold 00 · 0.5 s 40 · 1 s 80 · 2 s C0<br/>+ START: the delay ÷ 20 ms "
         "(00–3F)", hx("00") + " at once, no hold · " + hx("32") + " after 1 s · " + hx("72") + " after 1 s, hold 0.5 s"],
        ["Second: timing", "SPEED: Fast 00 · Medium 40 · Slow 80 · Very slow C0<br/>+ FADE: none 00 · 0.5 s 10 "
         "· 1 s 20 · 2 s 30<br/>+ PLAYS: 1–F", hx("25") + " fast, 1 s fade, 5 plays · " + hx("53") +
         " medium, 0.5 s fade, 3 plays · " + hx("8F") + " slow, no fade, 15 plays"],
    ], [0.19, 0.45, 0.36], font_style="cells"))
    S.append(P(f"A second byte of exactly {hx('00', 8.6)} means “the band's defaults” (100 ms a frame, once, no "
               f"fade); the Lab writes {hx('01', 8.6)} instead so that your choice stays explicit.", "small"))
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    # ---------------- 8 Scenes and stored effects ----------------
    S.append(H1("8", "Scenes and stored effects"))
    S.append(rule())
    S.append(P("Two ways to get more out of one small packet: play several looks in turn, or keep part of an "
               "effect on the band and call it later. Both are marked “verified on the firmware” in the packet "
               "reference. The Lab can also cut a long program in two for you (section 8.3).", "lede"))
    S.append(H2("8.1", "Scenes: one packet, several looks in turn"))
    S.append(P("A program can <b>wait</b> and then carry on. Put a colour step, a wait, another colour step, "
               "and a final “wait, then start again”, and the band plays a looping sequence."))
    S.append(table(["Bytes", "Meaning"], [
        [hx("F1") + " – " + hx("FF"), "Hold what is showing for 1–15 ticks, then carry on."],
        [hx("44 n"), "Hold for 2 × n ticks, then carry on (for holds longer than 1.5 s)."],
        [hx("45 n"), "Hold for 2 × n ticks, then start the program again: the last step of a sequence."],
        [hx("F0"), "Hold for good."],
    ], [0.2, 0.8], font_style="cells"))
    S.append(P("A tick is 0.1 s whatever the SPEED setting."))
    beacon = COOKBOOK[14]["bytes"]
    S.append(hexbox(beacon, escape(size_line(beacon))))
    S.append(ByteStrip(beacon))
    S.append(SceneStrip([(0x04, 5), (0x15, 10)]))
    S.append(P("Blue for 0.5 s, red for 1 s, round again (cookbook 15).", "caption"))
    S.append(H3("In the Lab"))
    S.append(numbered([
        "Set the colours of the first scene in 2 · COLOURS.",
        "3 · MOTION → <b>MAKE A SCENE SEQUENCE</b>. The Lab makes two scenes: yours, held 0.5 s, and a "
        "variation of it. (This replaces the motion.)",
        "Each scene has a row <b>SCENE 1 OF 2 · HOLD 0.5 s</b>: tap it to pick the hold — or “Remove this "
        "scene”. Its colours are the rows under it.",
        "<b>+ ADD SCENE</b> adds another, starting as a variation of the last one.",
    ]))
    S.append(callout("warn", "The 19-byte limit", bullets([
        "The band resumes after a wait from a 19-byte copy of the program, so <b>a whole sequence has to fit "
        "in 19 program bytes</b>. Longer, and it sticks on the first scene.",
        "That is six one-colour scenes (3 bytes each, 4 for the last), or two five-colour scenes. The Lab "
        "refuses a scene that would not fit: “No room: a sequence is 19 bytes at most — use one-colour scenes "
        "for up to six”.",
        "Holds: 0.1 s to 1.5 s in tenths cost one byte; longer holds and the last scene count in steps of "
        "0.2 s and cost two.",
        "The sequence runs on the engine's 0.1 s ticks; how long the whole effect lasts is still 4 · TIMING.",
        "Leave 5 · BUZZ on No buzz in a sequence: the sources do not say whether a buzz byte after the loop "
        "step is ever reached.",
    ], "callout_b")))

    S.append(H2("8.2", "Stored effects: longer than one packet"))
    S.append(P(f"The step {hx('14', 8.6)} <i>key id</i> + 17 bytes makes the band <b>keep</b> those 17 program "
               "bytes as a stored effect. That packet plays nothing. Any later packet runs it with "
               f"{hx('48', 8.6)} <i>id</i>, exactly like a built-in — knobs included. The controls list says: "
               "checked on the band's firmware — store, then call seven seconds later, and it plays."))
    S.append(flow([
        ("store", "1 · Build the part to keep", "colours + motion, 17 bytes at most",
         "Build it like any effect. The buzz is not stored."),
        ("store", "2 · STORED ON BAND → SEND THIS TO THE BAND AS STORED 1",
         "8301 E100 E916 0025 14 01 60 + 17 bytes",
         "The Lab sends a store packet (shorter programs are padded with 00, which does nothing). Bands in "
         "range keep it. Nothing lights."),
        ("motion", "3 · STORED ON BAND → USE STORED 1 IN THIS PACKET", "48 60",
         "Your packet's program becomes a 2-byte call. The header, buzz, wake record and guard stay."),
        ("param", "4 · Add more", "… 48 60  D0 pp vv  B1", "Now there is room again: add parameter writes, a "
         "buzz, a wake record. Send as usual."),
    ], left=0.46))
    S.append(table(["Fact", "Detail"], [
        ["Names and ids", "Stored 1, 2, 3, 4 are ids " + hx("60 61 62 63") + ". The band itself keeps up to 15."],
        ["One key", "All of the app's stored effects use key " + hx("01") + ". Storing with a different key "
         "wipes the band's others."],
        ["They do not last", "They live in the band's memory: expect them to be gone after the band sleeps. "
         "Send the store packet again before a show."],
        ["If it is not there", "Calling an id that was never stored makes the band ignore the whole packet."],
        ["The preview", "The app cannot ask a band what it holds. It shows what it last sent as Stored n. "
         "FORGET only clears the app's note; the band keeps the effect until it is overwritten."],
        ["Too long", "“Too long to store: the band keeps 17 program bytes (colours + motion, without the buzz)”."],
    ], [0.2, 0.8], font_style="cells"))
    S.append(callout("tip", "What stored effects are good for", bullets([
        "<b>Room.</b> A wake record and a guard leave 15 program bytes. A stored effect turns up to 17 of "
        "them into 2.",
        "<b>Your own built-in.</b> Store a look once, then trigger it with tiny packets that only differ in "
        "timing, buzz or range.",
        "<b>Two-part effects.</b> Store the colours and the basic motion; let the calling packet add the "
        "parameter tweaks. BUILD A LONG EFFECT does exactly this for you.",
    ], "callout_b")))

    S.append(H2("8.3", "BUILD A LONG EFFECT: two packets"))
    S.append(P("When a program has grown too long, <b>3 · MOTION → BUILD A LONG EFFECT</b> cuts it in two. "
               "Part 1 is kept on the band as Stored 1; part 2 is a packet that runs Stored 1 and then the rest. "
               "When the packet no longer fits one broadcast the Lab points at it: TOO LONG FOR ONE PACKET — "
               "BUILD A LONG EFFECT SENDS IT IN TWO PARTS. The same page opens from the STORED ON BAND menu."))
    S.append(flow([
        ("store", "PART 1 · KEPT ON THE BAND AS STORED 1", f"14 01 60 + {STORED_SIZE} bytes",
         f"The first steps, {STORED_SIZE} bytes at most. The page lists them and says “12 OF {STORED_SIZE} BYTES · … · "
         "PLAYS NOTHING BY ITSELF”."),
        ("motion", "PART 2 · THE PACKET THAT RUNS IT", "48 60 + the remaining steps",
         "The header, the wake record, the guard and the buzz stay. A band face under it plays BOTH PARTS "
         "TOGETHER, AS THE BAND PLAYS THEM."),
        ("guard", "SEND PART 1 (STORE)", "",
         "The band shows nothing for it. The page then reads PART 1 IS ON THE BAND (AS FAR AS THE APP KNOWS). "
         "NOW SEND PART 2."),
        ("e9", "SEND PART 2", "",
         "Wait for the first send to finish, then send. The two packets carry different repeat guards, so the "
         "band takes part 2 right after part 1 (part 1 goes out with E2 when your packet has E1)."),
    ], left=0.42))
    S += bullets([
        "<b>Where it cuts.</b> Between two steps, as late as it can, and only where the app's engine plays the "
        "two parts exactly as it plays the whole program: the same settings afterwards and the same frames.",
        "<b>KEEP PART 2 AS THE LAB'S PACKET</b> (after part 1 was sent) makes part 2 your packet, so you can "
        "SAVE it and send it again later. Send part 1 again if the band has lost it.",
        "<b>It uses Stored 1.</b> Whatever you had stored there is overwritten. The band keeps it until "
        "another effect is stored over it, or until it sleeps.",
    ])
    S.append(table(["The page says", "It means"], [
        ["CANNOT SPLIT THIS ONE · “This program waits (a scene sequence or a wait step) …”",
         "Programs that wait — scene sequences, wait steps (44–47, F1–FF) — are never split: a stored part does "
         "not carry on after a wait the way a packet does."],
        ["“The program is over 28 bytes …”", "The band cannot run it even in two parts. Remove a step."],
        ["“No step boundary gives two parts that play the same as the whole.”",
         "Every possible cut changes the result (or the program is a single step). Rearrange or shorten it."],
        [f"“This program is over {MAX_SLOT} bytes: sent whole it would overflow the band's program slot and not "
         "play as written. In two parts each fits.”", "See the box below."],
    ], [0.50, 0.50], font_style="cells"))
    S.append(callout("warn", f"{MAX_SLOT} bytes, not {MAX_PROGRAM}", [
        f"The band accepts a program of up to {MAX_PROGRAM} bytes, and the verdict card says BAND PLAYS THIS for "
        f"one. But the app's builder states that the band keeps a received program in a <b>{MAX_SLOT}-byte "
        f"slot</b>: bytes past the {MAX_SLOT}st spill into the engine's clock, so a longer program does not play as "
        f"written. One broadcast has room for up to 23 program bytes (no wake record, no guard), so such a "
        f"packet can be built. Keep a program to {MAX_SLOT} bytes or split it; split in two, each part fits its "
        "slot. This is the builder's own note, repeated here; the packet reference does not mention it."]))
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    # ---------------- 9 Buzz ----------------
    S.append(H1("9", "Buzz"))
    S.append(rule())
    S.append(P("Vibration is part of the effect's program — one byte, normally the last — and nothing else in a "
               "packet can buzz the band. The band has eleven patterns stored in it; the timings below are the "
               "firmware's own, as the app lists them.", "lede"))
    rows = []
    for ident, name, detail in BUZZ:
        if ident == 0:
            rows.append([hx("B0"), "<b>No buzz</b>", "Stops the motor: the usual last byte.", ""])
            continue
        rows.append([hx(f"B{ident:X}"), f"<b>{escape(name)}</b>", escape(detail), BuzzStrip(buzz_pulses(ident))])
    S.append(table(["Byte", "BUZZ", "The motor", "Time line (ticks every 0.5 s; height = strength)"], rows,
                   [0.07, 0.18, 0.35, 0.40], font_style="cells"))
    S += bullets([
        f"{hx('BC', 8.6)}–{hx('BF', 8.6)} do nothing.",
        "<b>FEEL THIS BUZZ ON THE PHONE</b> plays the chosen pattern on the phone, pulse for pulse, so you "
        "can choose without a band. The phone also plays each pattern as you pick it from the list.",
        "A packet can buzz with every LED dark; the card then says BAND BUZZES, LEDS STAY DARK.",
        "Vibration is on by default on a band but can be switched off from the park app. Such a band plays "
        "the lights only.",
        f"The step {hx('11', 8.6)} looks similar in old notes but is <b>not</b> a vibration: it sets a "
        "temporary LED brightness level, which the preview does not show.",
    ])
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    # ---------------- 10 Who gets it ----------------
    S.append(H1("10", "Who gets it"))
    S.append(rule())
    S.append(P("A broadcast goes to every band that can hear it. Two small records in front of the effect "
               "narrow that down: the <b>wake record</b> says how close a band must be, and the <b>repeat "
               "guard</b> stops one broadcast from playing over and over.", "lede"))
    S.append(H2("10.1", "RANGE: a dial, not a switch"))
    S.append(P("The wake record's last byte is the weakest signal at which a band still plays the effects that "
               "follow. Signal strength is measured in dBm: always negative, and closer to zero means stronger "
               "— so nearer. The distances are the app's own rough labels; walls, bodies and the transmitter all "
               "change them."))
    rows = [["No wake record", "—", "The band's own setting (normally every band). Saves 6 bytes."]]
    for dbm, label in RANGES:
        rows.append([escape(label), hx(f"CC 04 00 01 00 {range_byte(dbm):02X}"),
                     "Every band that hears it reacts." if dbm == -90 else f"Only bands that hear it at −{-dbm} dBm or stronger."])
    S.append(table(["RANGE", "Wake record", "Who reacts"], rows, [0.33, 0.25, 0.42], font_style="cells"))
    S.append(callout("note", "Why recorded park packets only work up close", [
        f"Packets scanned in a park often start {hx('CC 03 00 01 00', 8.6)}: a wake record with only three "
        "bytes and no strength byte. The band then reads the <i>next record's first byte</i> as the strength: "
        f"{hx('E1', 8.6)} gives about −31 dBm (within a few centimetres), {hx('E9', 8.6)} about −23 dBm "
        "(touching). The app repairs this as it transmits: <b>SETTINGS → TRANSMISSION SETTINGS → WAKE ALL "
        "BANDS</b> (on by default) "
        f"rewrites every such record to {hx('CC 04 00 01 00 80', 8.6)}. <b>STRIP CC03</b> removes it instead. "
        "Choosing a RANGE in the Lab writes a proper four-byte record, which neither setting touches."]))
    S.append(H2("10.2", "The rest of the wake record"))
    S.append(P("Once RANGE has added a wake record, four more rows appear. The record lights nothing and does "
               "not vibrate; these fields are about how the band wakes and how long it stays engaged."))
    S.append(table(["Row", "Choices", "Where it lives"], [
        ["Stays engaged", "30 s · 1 min · 5 min · 10 min · 15 min · 20 min · 30 min",
         "First byte, low digit: 1–6 for 30 s … 20 min, 0 for 30 min."],
        ["Wake length", "80 ms · 160 ms · 320 ms · 800 ms · 1.6 s · 8 s",
         "First byte, high digit: 1, 2, 5, 6, 0, 4 in that order."],
        ["Repeat gap", "None · 5 min · 10 min · 15 min · 30 min", "Second byte, high digit: 0–4."],
        ["Wake channel", "0 · 1 · 2", "Second byte, low digit."],
        ["RANGE", "see above", "Fourth byte: the dBm value as a signed byte; 80 = every band."],
    ], [0.17, 0.43, 0.40], font_style="cells"))
    S.append(P(f"The Lab's record {hx('CC 04 00 01 00 80', 8.6)} therefore reads: wake length 1.6 s, stays "
               "engaged 30 min, no repeat gap, wake channel 1, every band. The third byte is 00 in every record "
               "the Lab writes; the reference does not describe it.", "small"))
    S.append(H2("10.3", "REPEAT GUARD and RE-FIRE EVERY SEND"))
    S.append(P(f"A broadcast is sent over and over while it is on the air. The repeat guard is a "
               f"two-byte marker — {hx('E0 00', 8.6)}, {hx('E1 00', 8.6)}, {hx('E2 00', 8.6)} or "
               f"{hx('E3 00', 8.6)} — in front of the effect:"))
    S += bullets([
        "A band that takes a packet with a marker <b>ignores every packet with the same marker for "
        "5 seconds</b> — the whole packet, effect included. A different marker, or none, plays at once.",
        "<b>Without a guard</b> an effect can restart on every repeat of the broadcast. The Lab warns: “No repeat guard: the effect may restart on every repeat of the "
        "broadcast.” All the starting looks carry marker E1.",
        "<b>The catch:</b> send the same packet twice within 5 seconds and the second one is ignored too.",
        "<b>SETTINGS → TRANSMISSION SETTINGS → RE-FIRE EVERY SEND</b> (on by default) fixes that: it changes "
        "the marker on each send, so sending again always plays — also when the TX loop, a playlist or the "
        "show sends the same packet again. It only rotates a guard that is already in the packet.",
        "The guard does <b>not</b> select a group of bands. Older notes call it a “channel marker”.",
    ])
    S.append(H2("10.4", "Why a broadcast cannot address one band"))
    S.append(P("People often ask for “just my band”. A broadcast cannot do it:"))
    S += bullets([
        "Everything in this manual is a broadcast: every band in range receives the same bytes. The only "
        "filter a broadcast has is signal strength — RANGE.",
        "The band does have record types that address one band, and the program has a <b>band-match</b> step "
        f"(Only this party, {hx('32', 8.6)} / {hx('33', 8.6)}). All of them need an id the band was given over a "
        "direct connection. That id is 0 until then and is never broadcast, so it cannot be read from the air "
        "or set by a packet.",
        "A broadcast also cannot form lasting groups, and cannot vibrate a band from a record of its own.",
        "What you <i>can</i> do: hold the transmitter close and pick “Touching” or “A hand away”, so that only "
        "the nearest band is strong enough.",
        "The band must also be listening at all. It acts on broadcast effects only while its in-park listening "
        "state is on; a wake record is how a packet nudges nearby bands before an effect arrives.",
    ])
    S.append(H2("10.5", "KEEP BAND AWAKE and the relay"))
    S.append(P("The iPhone does not broadcast band packets itself. A <b>relay</b> does it: an Android phone or "
               "the ESP32 board, linked on the LINK tab. <b>SETTINGS → TRANSMISSION SETTINGS → KEEP BAND AWAKE</b> "
               "asks that relay to pause its scanning and stream wake pings between your sends, so a band stays "
               "listening. A send goes out as usual, then the pings resume."))
    S.append(table(["The line under the switch", "What it means"], [
        ["No line", "A relay is linked. The switch does what it says."],
        ["NO RELAY LINKED — KEEP-AWAKE RUNS ON THE RELAY, LINK ONE ON THE LINK TAB",
         "The relay is an Android phone and it is not linked. The switch takes the tap but goes back to off, "
         "because the command has nowhere to go. Link the relay, then switch it on."],
        ["ESP32 NOT LINKED — TURN IT ON AND IT STARTS WHEN THE ESP32 LINKS",
         "The ESP32 board is the relay and is not linked yet. You can switch it on now."],
        ["ESP32 NOT LINKED YET — KEEP-AWAKE STARTS WHEN IT LINKS",
         "It is switched on and waiting for the board."],
    ], [0.52, 0.48], font_style="cells"))
    S += bullets([
        "The switch is never greyed out: it always takes a tap, and the line under it says what is missing.",
        "Switching it on stops a running TX loop and the show: one thing transmits at a time.",
        "The three switches under it — <b>WAKE ALL BANDS</b>, <b>STRIP CC03</b> and <b>RE-FIRE EVERY SEND</b> — "
        "change what goes on air (sections 10.1 and 10.3). WAKE ALL BANDS and RE-FIRE EVERY SEND are on by "
        "default, STRIP CC03 is off.",
    ])
    S.append(H2("10.6", "Linking only to your own Android phone"))
    S.append(P("With several Android phones around, tell the iPhone which one is yours. On the <b>LINK</b> tab, "
               "with <b>ANDROID BLE</b> picked, tap <b>MY ANDROID PHONE</b>."))
    S.append(table(["Pick", "What the iPhone does"], [
        ["ANY PHONE", "Links to any Android phone that is in BLE GATT mode."],
        ["A phone's name", "Links to that phone only. Every other Android phone is ignored. A link to another "
                           "phone is dropped at once."],
        ["TYPE A NAME…", "Enter the phone's Bluetooth name as its Bluetooth settings show it. Use this when the "
                         "phone is not in the list yet."],
    ], [0.30, 0.70], font_style="cells"))
    S += bullets([
        "The list holds the Android phones seen since the app opened, and the ones linked before.",
        "On the Android phone the app starts in <b>STANDALONE</b>: it works by itself, does not advertise, and "
        "no iPhone can see or link to it. Pick <b>BLE GATT / IPHONE</b> on the RELAY tab of the phone you want "
        "to use as the relay.",
        "The Android app never changes the phone's Bluetooth name. It only sends that name along so the "
        "iPhone can show it. A name longer than 29 letters is not sent; type it in instead after linking once "
        "with ANY PHONE.",
        "The ESP32 board is not affected by this setting.",
    ])
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    story_tx(S)
    story_imagine(S)
    story_looks(S)

    # ---------------- 14 Cookbook ----------------
    S.append(H1("14", "The preset cookbook"))
    S.append(rule())
    S.append(P(f"{len(COOKBOOK)} recipes. Each effect gives what you see, the whole packet as hex (type it "
               "into HEX OUTPUT to load it), and the taps that build it. To keep one: set LABEL, tap SAVE, and "
               "it appears under MY PRESETS and in the library on the TX tab. The last recipes use the newer "
               "tools: any colour, scenes, a knob, a stored part, a playlist and a tuned show.", "lede"))
    S.append(callout("note", "Where these come from", bullets([
        "<b>A starting look</b> is one of the Lab's own looks, byte for byte; its list says every one is "
        "accepted and lights up on the band firmware.",
        "<b>Colour step + ready-made motion</b> combines a colour layout with one of the sixteen motions; the "
        "app's builder is documented as checked for every layout and motion on the band firmware.",
        "<b>Recorded</b> effects are park packets replayed byte for byte.",
        "<b>Assembled for this manual</b> (21–24) follows the rules of sections 4.3, 5.4 and 8 and the same "
        "byte checks as every other packet here, but is not one of the app's own lists.",
        "None of this is a claim about a particular band on a particular day. Load the hex and read WHAT THE "
        "BAND WILL DO before you rely on it.",
        "Most carry repeat guard E1 and no wake record; add a RANGE in 6 · WHO GETS IT if you want one "
        "and the packet has 6 bytes to spare.",
    ], "callout_b")))
    for n, entry in enumerate(COOKBOOK, 1):
        S.append(cookbook_card(n, entry))
    for idx in (9, 18):
        entry = COOKBOOK[idx]
        head = [H2("14.1", "Two of them, read byte by byte")] if idx == 9 else []
        S.append(KeepTogether(head + [H3(f"{idx + 1} · {entry['name']}"), ByteStrip(entry["bytes"]),
                                      reading(entry["bytes"], skip_id=True)]))
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    # ---------------- 15 Troubleshooting ----------------
    S.append(H1("15", "Troubleshooting and cheat sheet"))
    S.append(rule())
    S.append(H2("15.1", "When it does not work"))
    S.append(P("Find what you see in the left column. The capitals are the words on the card WHAT THE BAND WILL "
               "DO, or a message the app shows."))
    S.append(table(["What you see", "Likely cause", "What to do"], [
        ["<b>The band ignores it</b> — the card says BAND IGNORES THIS: IT CANNOT READ THE PROGRAM",
         "A step is malformed: a wrong length, a stray byte, a call to a built-in that does not exist.",
         "Check the last step you changed in 7 · EVERY STEP, or UNDO."],
        ["… THE EFFECT HAS NO PROGRAM", "Only the two timing bytes are left.", "Add a colour step."],
        ["… THE PROGRAM IS TOO LONG", "More than 28 program bytes.", "Remove a step."],
        ["… A RECORD IS CUT SHORT", "Hex typed by hand: a length byte promises more bytes than follow.",
         "Fix the length byte, or rebuild the packet in the Lab, which keeps lengths right."],
        ["NOT A BAND PACKET", "The hex does not start 83 01.", "Start it with 83 01."],
        ["<b>Too long</b> — TOO LONG TO TRANSMIT, or “No room …”",
         "Over 27 bytes after 83 01, or over 31 in the effect record.",
         "Remove the wake record (6 bytes); use a knob instead of a parameter write; use Effect's own colours "
         "with own-colour built-ins; fewer custom colours; or 3 · MOTION → BUILD A LONG EFFECT (section 8.3)."],
        [f"A long program plays, but not as the preview shows", f"The program is over {MAX_SLOT} bytes: the app's "
         "builder notes that it overflows the band's program slot.",
         f"Keep the program to {MAX_SLOT} bytes, or BUILD A LONG EFFECT."],
        ["<b>Works only at close range</b>", "A three-byte wake record (CC 03 …), or a RANGE near “Touching”.",
         "Settings → WAKE ALL BANDS on; or set 6 · WHO GETS IT → RANGE: Every band in range."],
        ["<b>Sending again did nothing</b>", "The repeat guard: the same marker within 5 seconds is ignored.",
         "Settings → RE-FIRE EVERY SEND on; or wait 5 seconds; or pick another marker."],
        ["The effect keeps starting over", "No repeat guard, so every repeat of the broadcast can restart "
         "it.", "6 · WHO GETS IT → REPEAT GUARD: Marker E1."],
        ["<b>Wrong colours</b>", "The built-in brings its own colours · a later colour step or built-in replaced "
         "yours · code 1F is random and 1E is the band's own colour · any colour is “the nearest the band can "
         "show”, and screens and LEDs differ.",
         "Check for “(own colours)” in the motion's name; keep the colour step first; avoid 1E and 1F when "
         "the exact colour matters."],
        ["BAND PLAYS IT, BUT EVERY LED STAYS DARK", "No colour step in front of a built-in that needs your "
         "colours; or every colour is 1D (off); or Brightness or the LED mask is at zero.",
         "Add a colour step; reset the parameter (press and hold its row)."],
        ["<b>No buzz on one band</b>", "Vibration is switched off on that band from the park app.",
         "The sources describe no packet that changes it. The lights still play."],
        ["A scene sequence sticks on its first scene", "The sequence is longer than 19 program bytes.",
         "Fewer or simpler scenes."],
        ["<b>A stored effect stopped working</b> — the band ignores the packet", "The band slept and lost it, it "
         "was stored under another key, or BUILD A LONG EFFECT has since stored something else as Stored 1.",
         "Re-send part 1: SEND THIS TO THE BAND AS STORED n (or SEND PART 1 (STORE)) again, then send the "
         "calling packet."],
        ["CANNOT SPLIT THIS ONE", "The program waits (a scene sequence or a wait step), or no cut plays the "
         "same.", "Section 8.3. A scene sequence has to fit one packet: 19 bytes."],
        ["<b>KEEP BAND AWAKE will not switch on</b>", "No relay is linked: the line under the switch says NO RELAY "
         "LINKED — KEEP-AWAKE RUNS ON THE RELAY, LINK ONE ON THE LINK TAB.",
         "Link the relay on the LINK tab, then switch it on (section 10.5)."],
        ["The show or the TX loop stopped by itself", "Something else started: the show, the TX loop and a "
         "playlist take turns, and switching KEEP BAND AWAKE on stops the loop and the show. Or STOP on the ON "
         "AIR bar was tapped: it stops all of them.",
         "Start the one you want again."],
        ["<b>The ON AIR bar says NOT SENT: …</b>", "No relay is linked, or the relay refused the packet.",
         "Link the relay on the LINK tab, then tap AGAIN on the bar (section 11.7)."],
        ["No ON AIR bar after VIBRATE or an automatic reply", "It is not meant to show for those.",
         "Nothing to fix: they still go out (section 11.7)."],
        ["An effect is missing from the TX list", "A search is still on, the list is on GRID (favourites only), "
         "or its group is folded or switched off under CLASS.",
         "Tap × in the search box; tap LIST; tap the group header; CLASS (section 11.6)."],
        ["NOTHING FOUND — × CLEARS THE SEARCH", "No name holds every word you typed, and no packet holds those "
         "hex digits.", "Type less: one word of the name, or tap ×."],
        ["GRID is empty: NO FAVOURITES YET — IN LIST, HOLD A ROW: ADD TO FAVOURITES", "The grid shows favourites "
         "only, and there are none.", "LIST → hold a row → ADD TO FAVOURITES → GRID."],
        ["<b>A Lab section is only one row</b>", "It is folded. The words at its right are its summary.",
         "Tap the row to open it (section 2.4)."],
        ["COMPARE is dim, or says NOTHING TO COMPARE YET", "The packet has not been changed yet, so there is no "
         "BEFORE.", "Change something, then COMPARE (section 2.2)."],
        ["There is no LAST EDITS strip", "The Lab has held only one packet so far.",
         "It appears with your first change."],
        ["Swiping a Lab row does nothing", "The row is not one that steps, or it is already at the first or "
         "last choice: the hint then shows only NEXT &gt; or only &lt; PREV.",
         "Swipe the other way, or tap the row for all its choices (section 2.11)."],
        ["A KNOB or parameter row has no bar to drag", "Its value FOLLOWS a driver, or it is a choice and not a "
         "percent or a time.", "Tap the row; pick a fixed amount if you want a bar (section 2.11)."],
        ["The show keeps making things you do not want", "TUNE THE SHOW allows them.",
         "IMAGINE → TUNE THE SHOW: switch kinds off, NO FLASHING, ONLY THESE COLOURS (section 12.3)."],
        ["A scanned QR code does not open the app", "It is not meant to: the Camera only shows the link text.",
         "Copy the text; in MagicMaker: TX → IMPORT TEXT, paste (section 11.5)."],
        ["NOT AN EFFECT LINK OR PACKET HEX", "The pasted text holds neither a magicmaker://effect link nor "
         "packet hex.", "Copy the whole link, or just the hex."],
        ["<b>The watch dims</b> with the wrist down", "watchOS dims the display itself; no app can stop that. "
         "The page then shows only the lights on black.",
         "On the watch: Always On on and Wake Duration 70 seconds (section 13.5)."],
        ["The watch's band page stays dark", "It plays what the watch's own Bluetooth hears, and only while "
         "the page is open.", "Keep the MAGICBAND+ page open and send an effect nearby."],
        ["The band preview is only five dots", "STYLE is Five dots.",
         "SETTINGS → BAND PREVIEW → STYLE: pick another (section 13.2)."],
        ["My picture is a grey smudge on the face", "A soft photo, used as it is.",
         "STENCIL EDGE up, then STENCIL CUT; INVERT if the wrong part glows (section 13.3)."],
        ["The map is empty: NO GPS-TAGGED CAPTURES YET — RECORD A SESSION WITH LOCATION ON",
         "Nothing was logged with a position.", "Record a session with Location allowed, then DIAG → MAP → REFRESH."],
        ["The preview is right but no band reacts at all", "The band is not in its listening state, or the phone "
         "is not transmitting (LINK NOT READY — CONNECT A RELAY ON THE LINK TAB TO SEND).",
         "Check the status line under SEND; move closer; try a plain starting look first; KEEP BAND AWAKE "
         "(section 10.5)."],
        ["Motion looks jumpy", "SPEED is Slow or Very slow, so the band redraws only every 0.25 s or 0.5 s.",
         "Use Fast or Medium and more PLAYS."],
    ], [0.30, 0.36, 0.34], font_style="cells"))

    # ---------------- work faster ----------------
    S.append(H2("15.2", "Work faster"))
    S.append(P("Nothing here is new: these are the quick controls of sections 2.2, 2.4, 2.11, 11.6 and 11.7, "
               "put together the way they save the most time.", "lede"))
    S.append(H3("In the Lab: tuning one effect"))
    S.append(numbered([
        "<b>Fold everything but the section you are tuning.</b> The page gets short enough to need no "
        "scrolling, and the folded rows still tell you what the rest of the packet holds. The Lab keeps it "
        "that way for next time.",
        "<b>Watch the pinned face, not the picker.</b> Open 4 · TIMING and swipe SPEED, PLAYS and FADE left "
        "and right: the face and the verdict in the bar change with every swipe, and your thumb never leaves "
        "the row.",
        "<b>Drag for the feel, type for the number.</b> Drag a KNOB row's bar until the motion looks right. If "
        "you need an exact value, tap the row and use TYPE A PERCENT….",
        "<b>COMPARE before SAVE.</b> After a change that matters, tap COMPARE, then SEND BEFORE and SEND NOW "
        "to see both on the band. KEEP the better one, then SAVE in the pinned bar: its summary line tells you "
        "how the save went.",
        "<b>Use LAST EDITS as a scratch pad.</b> Try three variants in a row, then tap between their faces to "
        f"pick one. The strip holds {NUMBER_WORDS[LAB_EDITS_LIMIT]} packets and UNDO still takes back the last step, "
        "so nothing you tried a moment ago is lost.",
        "<b>Fold all eight to check your work.</b> Eight rows read the packet back to you: colours, motion, "
        "timing, buzz, who gets it, size.",
    ]))
    S.append(H3("On TX: playing a live set"))
    S.append(numbered([
        "<b>Build a favourites grid.</b> In LIST, hold each effect of the set → ADD TO FAVOURITES. Switch to "
        "GRID: every effect is one large tile with its face on it, and one tap sends it.",
        "<b>Loop from the grid.</b> With TX LOOP SETTINGS → LOOP on, a tap on a tile changes what the loop "
        "repeats. REPEAT WHEN EFFECT ENDS keeps the light on without a gap.",
        "<b>Search instead of scrolling.</b> Tap SEARCH… and type two words of the name, or a few hex digits. "
        "Tap × when you have what you came for.",
        "<b>Let the ON AIR bar be your stage monitor.</b> It follows you to every tab: glance at it to see what "
        "is on air, AGAIN to fire the last effect once more, STOP to end every loop at once.",
        "<b>A fixed running order belongs in the PLAYLIST.</b> The bar then counts for you: PLAYLIST 3/6.",
    ]))
    S.append(callout("tip", "One round, start to finish", [
        "Fold all but <b>3 · MOTION</b> → drag a <b>KNOB</b> bar while you watch the pinned face → open "
        "<b>4 · TIMING</b>, swipe <b>SPEED</b> → <b>COMPARE</b> → <b>SEND BEFORE</b>, <b>SEND NOW</b> → "
        "<b>KEEP NOW</b> → <b>SAVE</b> → on TX, hold the new row → <b>ADD TO FAVOURITES</b> → <b>GRID</b> → tap "
        "its tile."]))
    S.append(PageBreak())

    # ---------------- cheat sheet ----------------
    S.append(H2("15.3", "Cheat sheet"))
    cs = ParagraphStyle("cs", parent=ST["cells"], fontSize=7.5, leading=9.5)
    ST["cs"] = cs
    demo = compose([two(0x1B, 0x15)] + split_recipe("Crossfade"), buzz=2, range_dbm=-50)
    S.append(ByteStrip(demo))

    def mini(header, rows, widths):
        t = table(header, rows, widths, font_style="cs")
        # a little tighter than the other tables: the sheet has to stay one page
        t.setStyle(TableStyle([("TOPPADDING", (0, 1), (-1, -1), 2.9), ("BOTTOMPADDING", (0, 1), (-1, -1), 3.5)]))
        t.spaceAfter = 3.5
        return t

    S.append(mini(["The packet, in order", "Bytes", "Lab section"], [
        ["Company id", hx("83 01"), "always there"],
        ["Wake record (optional)", hx("CC 04 00 01 00 rr") + " — rr: 80 every band · B0 −80 · BA −70 · C4 −60 · "
         "CE −50 · D8 −40 · E2 −30 · EC −20 dBm", "6 · WHO GETS IT → RANGE"],
        ["Repeat guard (optional)", hx("E1 00") + " (or E0, E2, E3): same marker ignored for 5 s", "6 · REPEAT GUARD"],
        ["Effect record", hx("E9 nn") + " — nn = 2 + program bytes (the Lab counts)", "—"],
        ["Start / hold", "HOLD 00 · 40 · 80 · C0  +  START delay ÷ 20 ms", "4 · TIMING → START, HOLD"],
        ["Timing", "SPEED 00 · 40 · 80 · C0  +  FADE 00 · 10 · 20 · 30  +  PLAYS 1–F", "4 · TIMING"],
        ["Colours", hx("0E E0+c") + " all · " + hx("0F 40+c 40+c") + " centre, corners · " + hx("0F A0+c") +
         " ×5 · then " + hx("D2 55 rr gg bb") + " any colour", "2 · COLOURS"],
        ["Motion", hx("30") + " rotate · " + hx("31") + " shuffle · " + hx("48 id") + " built-in · " +
         hx("58 v … 48 id") + " with knobs · " + hx("D0 pp vv") + " set a parameter", "3 · MOTION, 8 · EVERY PARAMETER"],
        ["Buzz", hx("B0") + " none · B1 tap · B2 double · B3 triple · B4 rising · B5 six taps · B6 short-long-short "
         "· B7 long swell · B8 pulsing swell · B9 / BA / BB buzz 150 / 350 / 700 ms", "5 · BUZZ"],
    ], [0.19, 0.57, 0.24]))
    left = mini(["Limit", "Bytes"], [
        ["One broadcast, after 83 01", "27"], ["Program that plays as written (the slot)", f"{MAX_SLOT}"],
        ["Program the band accepts", f"{MAX_PROGRAM}"],
        ["Scene sequence", "19"], ["Stored effect / part 1 of a long effect", f"{STORED_SIZE}"],
        ["Program with wake record + guard", "15"], ["Program with guard only", "21"],
    ], [0.36, 0.10])
    right = mini(["Level byte", "Means"], [
        [hx("00") + "–" + hx("7F"), "a fixed amount; 7F = full"],
        [hx("F0") + " " + hx("F2") + " " + hx("F4"), "follow Oscillator 1 / 2 / 3"],
        [hx("E8") + " " + hx("EA"), "follow Bit pattern 1 / 2"],
        [hx("EC") + " " + hx("EE"), "follow Value list 1 / 2"],
        [hx("84") + " · " + hx("F6"), "random every step · every read"],
        [hx("37") + " " + hx("38") + " " + hx("39") + " " + hx("31"), "Brightness · Centre · Corner level · LED mask"],
        [hx("3D") + " " + hx("3E"), "Oscillator 1 shape · period (× 0.2 s)"],
    ], [0.18, 0.34])
    pair = Table([[left, right]], colWidths=[0.47 * FW, 0.53 * FW])
    pair.setStyle(TableStyle([("VALIGN", (0, 0), (-1, -1), "TOP"), ("LEFTPADDING", (0, 0), (-1, -1), 0),
                              ("RIGHTPADDING", (0, 0), (-1, -1), 0), ("TOPPADDING", (0, 0), (-1, -1), 0),
                              ("BOTTOMPADDING", (0, 0), (-1, -1), 0)]))
    S.append(pair)
    S.append(mini(["Shapes", "Scenes", "Gestures"], [
        ["02 sine · 09 triangle · 06 saw · 07 square · 04 bumps · 05 cosine · 08 random pulses · 0A noise · "
         "0B random walk<br/>+80 once · +40 inverted · +10 duty",
         hx("F1") + "–" + hx("FF") + " hold 0.1–1.5 s<br/>" + hx("44 n") + " hold n × 0.2 s<br/>" + hx("45 n") +
         " hold, then loop<br/>a tick is always 0.1 s",
         "Tap the band: send · hold it: reset the packet<br/>Hold a KNOB / parameter row: reset it<br/>"
         "Drag SLIDE or a row's bar: a percent, a time<br/>Swipe a timing row, LAYOUT, BUZZ: previous / next"
         "<br/>Tap a section's title: fold / open"],
    ], [0.36, 0.22, 0.42]))
    S.append(mini(["Where", "What is there"], [
        [ui("LAB"), "Pinned bar: SEND · UNDO · SAVE · COMPARE (BEFORE / NOW: KEEP, SEND) · LAST EDITS: tap a "
         "face to go back · eight sections, each folds to one row with a summary"],
        [ui("TX"), "Tap sends · hold: ADD TO FAVOURITES, MOVE TO FOLDER…, ADD TO PLAYLIST, SHARE AS QR, LOAD IN "
         "LAB · TX LOOP SETTINGS → REPEAT WHEN EFFECT ENDS · PLAYLIST · IMPORT TEXT · GRID / LIST · SEARCH… · "
         "on every tab, the ON AIR bar: AGAIN · STOP"],
        [ui("IMAGINE"), "START SHOW · SKIP · SAVE THIS · NEXT WHEN EFFECT ENDS · SHOW BUZZES · TUNE THE SHOW · "
         "HISTORY: tap sends, SAVE keeps, MENU: MORE LIKE THIS"],
        [ui("SETUP"), "KEEP BAND AWAKE · WAKE ALL BANDS · STRIP CC03 · RE-FIRE EVERY SEND · BAND PREVIEW: STYLE, "
         "SILHOUETTE · MAP: HEATMAP, HEAT BY, RADIUS"],
        [ui("DIAG"), "MAP: CAPTURES / TRANSMITTERS / BOTH · HEATMAP · PINS · HEAT BY PACKETS / SIGNAL"],
    ], [0.12, 0.88]))
    S.append(callout("tip", "The order that always works", [
        "<b>START FROM</b> a look close to what you want → <b>COLOURS</b> → <b>MOTION</b> → adjust its "
        "<b>KNOB</b> rows → <b>TIMING</b> → <b>BUZZ</b> → <b>WHO GETS IT</b> → read <b>WHAT THE BAND WILL DO</b> "
        "→ tap the band → <b>SAVE</b> → play it from <b>TX</b>. One change at a time; UNDO and COMPARE are "
        "always in the pinned bar."]))
    return S


# --------------------------------------------------------------------------------------------
def build():
    """Build until the page count and the table of contents stop changing: the footer's "of N"
    and the contents page both come from the previous pass."""
    OUT.parent.mkdir(parents=True, exist_ok=True)
    total = None
    for _ in range(6):
        G._KEYS["n"] = 0
        doc = ManualDoc(str(OUT), total_pages=total)
        doc.build(build_story())
        stable = doc.page == total and doc.toc_entries == G.PREV_TOC
        total = doc.page
        G.PREV_TOC[:] = doc.toc_entries
        if stable:
            break
    else:
        raise SystemExit("layout did not settle")
    print(f"wrote {OUT} ({total} pages)")


if __name__ == "__main__":
    build()
