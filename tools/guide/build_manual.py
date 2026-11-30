#!/usr/bin/env python3
"""Builds docs/Imagineers_Manual.pdf: "The Imagineer's Manual — building MagicBand+ effects in
MagicMaker", the owner's manual for the app's LAB tab.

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

The prose follows docs/PACKET_REFERENCE.md, docs/BAND_ENGINE.md, BandComposer.swift and
VFD/VFDLabScreen.swift. Every packet printed is assembled (or re-read) by the code below, which
checks the record length, the 28-byte program limit and the 27-byte advert limit.

    python3 tools/guide/build_manual.py            # writes docs/Imagineers_Manual.pdf
    python3 tools/guide/build_manual.py out.pdf    # somewhere else
"""

import math
import random
import re
import sys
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
MAX_PROGRAM = 28       # BandCheck: "the band takes 28 at most"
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
    ("BAND DISPLAY · TAP BAND TO SEND", "top", "Plays your packet. Tap = send. Press and hold = reset the packet."),
    ("WHAT THE BAND WILL DO", "card", "The verdict on the whole packet, its cautions and its size in bytes."),
    ("1 · START FROM", "sec", "Replaces the whole packet with a ready-made one."),
    ("2 · COLOURS", "sec", "The colour step at the start of the program (and any-colour writes)."),
    ("3 · MOTION", "sec", "The steps between the colours and the buzz; scenes; stored effects."),
    ("4 · TIMING", "sec", "The two timing bytes in front of the program."),
    ("5 · BUZZ", "sec", "The last byte of the program (B0–BB)."),
    ("6 · WHO GETS IT", "sec", "The wake record and the repeat guard in front of the effect."),
    ("7 · EVERY STEP — TAP TO CHANGE", "sec", "The program as the band reads it, one row per step."),
    ("8 · EVERY PARAMETER", "sec", "Adds or changes parameter writes (D0 …) or a built-in's knobs."),
    ("ADD A STEP      UNDO", "btn", "A ready-made step, placed before the buzz. UNDO: back one change."),
    ("HEX OUTPUT  ·  LABEL", "plain", "The packet as hex (type or paste one) and the name it is saved under."),
    ("PACKET INSPECTOR", "plain", "The raw bytes; tap one to edit it."),
    ("SEND      SAVE      TAG", "btn", "SEND transmits. SAVE keeps the packet under MY PRESETS."),
    ("RANDOM LIGHT SHOW", "plain", "A separate toy: surprise packets on a loop until stopped."),
    ("ALL BAND CONTROLS", "plain", "Every instruction, by family. Read one, then ADD TO PACKET."),
    ("MY PRESETS", "plain", "Your saved packets. Tap one to load it into the Lab."),
]


class LabMap(Flowable):
    """The LAB tab top to bottom (a sketch of the order, not a screenshot)."""

    def __init__(self):
        super().__init__()
        self.rowh = 17.4
        self.panel = 196
        self.width = FW
        self.height = len(LAB_ROWS) * self.rowh + 16

    def wrap(self, aw, ah):
        return self.width, self.height

    def draw(self):
        c = self.canv
        amber, dim = colors.HexColor("#FFB000"), colors.HexColor("#8A5E00")
        c.setFillColor(colors.HexColor("#0B0906"))
        c.roundRect(0, 0, self.panel, self.height, 7, stroke=0, fill=1)
        y = self.height - 8
        for text, kind, note in LAB_ROWS:
            y -= self.rowh
            ty = y + 5
            if kind == "top":
                draw_face(c, 7, y + 0.6, self.rowh - 1.4, [colour_hex(v) for v in (0x1B, 0x15, 0x12, 0x19, 0x04)])
                c.setFillColor(dim)
                c.setFont("Mono-Bold", 6.6)
                c.drawString(28, ty, "TAP BAND TO SEND")
                c.setStrokeColor(dim)
                c.setLineWidth(0.5)
                c.line(7, y - 1.2, self.panel - 7, y - 1.2)
            elif kind in ("card", "btn"):
                c.setStrokeColor(amber if kind == "card" else dim)
                c.setLineWidth(0.6)
                c.rect(7, y + 1.4, self.panel - 14, self.rowh - 3.6, stroke=1, fill=0)
                c.setFillColor(amber)
                c.setFont("Mono-Bold", 6.6)
                c.drawString(12, ty, text)
            else:
                c.setFillColor(amber if kind == "sec" else dim)
                c.setFont("Mono-Bold", 6.8)
                c.drawString(9, ty, text)
                if kind == "sec":
                    c.setStrokeColor(dim)
                    c.setLineWidth(0.5)
                    c.rect(self.panel - 19, y + 2.6, 10, 10, stroke=1, fill=0)
                    c.setFont("Mono", 6.6)
                    c.drawCentredString(self.panel - 14, ty, "?")
            c.setStrokeColor(RULE)
            c.setLineWidth(0.5)
            c.line(self.panel + 4, ty + 2.4, self.panel + 14, ty + 2.4)
            c.setFillColor(INK)
            c.setFont("Sans", 7.9)
            c.drawString(self.panel + 18, ty, note)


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
    return (f"{len(bs)} bytes in all ({len(bs) - 2} after 83 01, of {MAX_ADVERT}) · program {n - 2} bytes · "
            f"lasts {seconds(total_ms(bs))}")


# --------------------------------------------------------------------------------------------
# The document
# --------------------------------------------------------------------------------------------
class ManualDoc(BaseDocTemplate):
    def __init__(self, filename, total_pages=None, **kw):
        super().__init__(filename, pagesize=A4, leftMargin=MARGIN_X, rightMargin=MARGIN_X,
                         topMargin=G.MARGIN_TOP, bottomMargin=G.MARGIN_BOTTOM, title=DOC_TITLE,
                         author="MagicMaker", subject="Building MagicBand+ light effects in the MagicMaker Lab",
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
    c.drawString(MARGIN_X, fy, "MagicMaker · the LAB tab · all numbers in packets are hexadecimal")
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
    c.drawString(x, y, "MAGICMAKER  ·  THE LAB")
    c.setFillColor(colors.white)
    c.setFont("Sans-Bold", 33)
    c.drawString(x, y - 46, "The Imagineer's Manual")
    c.setFont("Sans", 17)
    c.setFillColor(colors.HexColor("#C9D3DF"))
    c.drawString(x, y - 74, "building MagicBand+ effects in MagicMaker")
    c.setFont("Sans", 10.5)
    c.setFillColor(colors.HexColor("#AEB9C6"))
    c.drawString(x, y - 100, "How the band's commands work and stack, what every parameter does,")
    c.drawString(x, y - 114, "and how to make your own presets — with worked examples and recipes.")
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
    rows = [("For", "The LAB tab of the MagicMaker iPhone app (VFD theme)"),
            ("You will learn", "What a packet is made of and how its steps stack"),
            ("", "Every section of the Lab, every built-in effect it offers, every engine parameter"),
            ("", "Timing, scenes, stored effects, buzz patterns, range and the repeat guard"),
            ("And get", f"A cookbook of {len(COOKBOOK)} complete effects, troubleshooting and a cheat sheet")]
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
    c.drawString(x, 24 * mm - 12, "and from the Lab's source. Nothing here needs a computer: every step is done on "
                 "the phone.")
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


def cook(name, sees, origin, bs, motion, look=None, extra=None):
    return {"name": name, "sees": sees, "origin": origin, "bytes": bs, "motion": motion, "look": look,
            "extra": extra or []}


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
]


def lab_steps(entry):
    """How to build a cookbook packet in the Lab, read back from its bytes."""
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
    face = BandFace(face_leds(bs), 48)
    right = [Paragraph(f'<font color="#B86400">{n}</font>&nbsp;&nbsp;<b>{escape(entry["name"])}</b>', ST["h3"]),
             Paragraph(escape(entry["sees"]), ST["cell"]),
             Spacer(1, 2.5),
             Paragraph(escape(spaced(bs)), ST["hexline"]),
             Paragraph(escape(size_line(bs)) + " · " + escape(entry["origin"]), ST["tiny"]),
             Spacer(1, 2)]
    for line in lab_steps(entry):
        right.append(Paragraph(line, ParagraphStyle("cb", parent=ST["cells"], leftIndent=9, bulletIndent=1),
                               bulletText="•"))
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
    S.append(callout("tip", "How to read this manual", bullets([
        "<b>Bold capitals</b> such as <b>3 · MOTION</b> or <b>ANY COLOUR</b> are names exactly as the Lab "
        "shows them.",
        f"{hx('Monospace', 8.6)} is hex, the bytes of a packet: two digits a byte, {hx('00', 8.6)} to "
        f"{hx('FF', 8.6)}, counting 0–9 then A–F ({hx('0A', 8.6)} = 10, {hx('10', 8.6)} = 16, "
        f"{hx('7F', 8.6)} = 127, {hx('FF', 8.6)} = 255). The Lab writes the bytes; the hex is here so you can "
        "read them.",
        "The same Lab exists in the standard theme and in the Android app; this manual shows the iPhone "
        "VFD one.",
    ], "callout_b")))
    S.append(PageBreak())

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
        "(the timing) and then a small <b>program</b> of at most 28 bytes.",
        "<b>The program</b> is a list of <b>steps</b>. The band runs them once, top to bottom, the moment the "
        "packet arrives: steps that set the <b>colours</b>, then steps that set the <b>motion</b>, then "
        "optionally one <b>buzz</b> byte. Then it plays the result: 30 frames a pass, as many passes as the "
        "timing says, and a fade.",
        "<b>Motion is settings, not film.</b> The band has an engine with about a hundred numbered "
        "<b>parameters</b> (brightness, what each LED shows, three oscillators …). A motion step just sets some "
        "of them. A <b>built-in effect</b> is a ready-made bundle of such settings stored in the band; its "
        "<b>knobs</b> are the few settings it lets you hand over.",
    ])
    S.append(callout("tip", "The three numbers to remember", [
        f"<b>27</b> bytes is all one broadcast carries after {hx('83 01', 8.6)}. <b>28</b> bytes is the longest "
        "program the band takes. <b>19</b> bytes is the longest scene sequence. In practice the first limit "
        "bites first: with a wake record and a repeat guard there is room for a 15-byte program, with only a "
        "guard 21, with neither 23. The Lab counts for you and says so when a change does not fit."]))
    S.append(PageBreak())

    # ---------------- 2 The LAB screen ----------------
    S.append(H1("2", "A tour of the LAB screen"))
    S.append(rule())
    S.append(P("The Lab is one long page. The band display stays pinned at the top; everything under it "
               "scrolls. The numbered sections follow the packet: each one edits one part of it.", "lede"))
    S.append(LabMap())
    S.append(P("The Lab from top to bottom (a sketch of the order, not a screenshot), and the part of the "
               "packet each row changes.", "caption"))
    S.append(H2("2.1", "Gestures"))
    S.append(table(["Do this", "Where", "What happens"], [
        ["Tap", "The band display", "Sends the packet. The line beside it reads TAP BAND TO SEND."],
        ["Press and hold", "The band display",
         "RESET THE PACKET? Back to the first starting look. UNDO brings the old packet back."],
        ["Tap", "A row with a value", "Opens its choices."],
        ["Press and hold", "A KNOB row or a parameter row",
         "RESET …? Puts that one setting back to its idle value."],
        ["Tap", "The ? at the right of a section title", "Folds a short explanation in or out."],
        ["Tap", "UNDO (appears after a change)", "Takes back the last change to the packet."],
        ["Tap / press and hold", "A row under MY PRESETS",
         "Tap loads it into the Lab. Press and hold offers LOAD IN LAB and DELETE."],
    ], [0.19, 0.31, 0.50], first_bold=True))
    S.append(callout("tip", "Pickers show you the result", [
        "Most choices open as a <b>grid of live band faces</b>, titled … — TAP ONE: each tile plays "
        "<i>your</i> packet with that choice made, so you pick by looking. Choices that would not fit in the "
        "packet are left out of the grid. Colours open as a grid of colour blocks. Only the choices that "
        "cannot be shown as light (BUZZ, RANGE, the wake fields, REPEAT GUARD) open as plain lists."]))

    S.append(H2("2.2", "The band display and WHAT THE BAND WILL DO"))
    S.append(P("The face at the top plays the packet exactly as the app's engine renders it, frame by frame, "
               "then loops. Beside it: the verdict, the layout and motion in words, the buzz name, and the "
               "colours used. Under it the card <b>WHAT THE BAND WILL DO</b> gives the full verdict. It is "
               "worked out again after every change, by the same engine that draws the preview — which the "
               "app's documents describe as checked against the band's own firmware. Where this manual says "
               "<i>checked on the band's firmware</i>, it is repeating those documents."))
    S.append(table(["The card says", "It means"], [
        ["BAND PLAYS THIS · 8.5 s · MOVES · BUZZ", "Accepted. How long it lasts, whether anything moves, whether it buzzes."],
        ["BAND PLAYS THIS · … · STEADY", "Accepted; the picture does not change over time."],
        ["BAND IGNORES THIS: …", "The band would drop the whole packet. The reason follows (section 12)."],
        ["BAND PLAYS IT, BUT EVERY LED STAYS DARK", "Accepted, but nothing lights. Add a colour step or pick another built-in."],
        ["TOO LONG TO TRANSMIT", "More than one broadcast can carry. Remove a step or the wake record."],
        ["A plain line under the headline", "A caution: a close-range wake record, no repeat guard, a band-match step."],
        ["22 BYTES", "The size of the whole packet."],
    ], [0.42, 0.58], font_style="cells"))

    S.append(H2("2.3", "1 · START FROM"))
    S.append(table(["Control", "What it does", "In the packet"], [
        [ui("SEE THEM ALL PLAY"), "Opens every starting look as a live band face. Tap one to take it.",
         "Replaces the whole packet."],
        [ui("LOOK"), "The same list by name: twelve simple looks (One colour … Rainbow wheel), then the "
         "recorded park effects, a wake ping, and experiments. Reads “Your own packet” once you change "
         "anything.", "Replaces the whole packet."],
    ], [0.22, 0.50, 0.28], font_style="cells"))
    S.append(P("The twelve simple looks all share one frame: no wake record, repeat guard E1, timing "
               f"{hx('00 25', 8.6)} (fast, plays 5 times, 1 s fade: 7.5 s of light) and no buzz."))

    S.append(H2("2.4", "2 · COLOURS"))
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

    S.append(H2("2.5", "3 · MOTION"))
    S.append(table(["Control", "What it does", "In the packet"], [
        [ui("SEE EVERY MOTION PLAY") + " / " + ui("MOTION"),
         "Every motion applied to your packet, as live faces: Steady, Rotate, Shuffle, the sixteen ready-made "
         "motions, then every built-in effect. “(own colours)” marks built-ins that ignore your colours.",
         "Replaces everything between the colours and the buzz."],
        [ui("MAKE A SCENE SEQUENCE"), "Turns the packet into two scenes that take turns. Then one row per "
         "scene (SCENE 1 OF 2 · HOLD 0.5 s) with its colours under it, and + ADD SCENE.",
         "Replaces the program with colour steps and waits (section 8)."],
        [ui("STORED ON BAND"), "SEND THIS TO THE BAND AS STORED 1…4, then USE STORED n IN THIS PACKET, or "
         "FORGET it.", "Sends a separate store packet; USE writes a 2-byte call (section 8)."],
        ["KNOB rows and plain rows", "Under those: one row for every setting the motion made, in words — "
         "“KNOB · PER-LED OFFSET / CHANCE: 25 % (20)” or “BRIGHTNESS: FOLLOWS OSCILLATOR 1”. Tap to change, "
         "press and hold to reset.", "A knob changes the hand-over step; a plain row changes a parameter write."],
    ], [0.22, 0.48, 0.30], font_style="cells"))

    S.append(H2("2.6", "4 · TIMING, 5 · BUZZ, 6 · WHO GETS IT"))
    S.append(table(["Control", "What it does", "In the packet"], [
        [ui("SPEED") + ", " + ui("PLAYS") + ", " + ui("FADE"), "How long each frame lasts, how many passes, "
         "the fade-out at the end. A line underneath adds it up: 7.5 S OF LIGHT + 1 S FADE.",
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

    S.append(H2("2.7", "7 · EVERY STEP and 8 · EVERY PARAMETER"))
    S.append(P("<b>7 · EVERY STEP — TAP TO CHANGE</b> is the program exactly as the band reads it: one boxed "
               "row per step, with its bytes, its name and what it does. The first two rows are the timing "
               "bytes. Tap a row for its menu: what it is NOW, each part you can change, "
               "<b>TYPE ITS BYTES…</b> (the verdict updates at once) and <b>REMOVE THIS STEP</b> (the timing "
               "rows cannot be removed)."))
    S.append(P("<b>8 · EVERY PARAMETER</b> is the engine's whole settings sheet in eleven groups. A group shows "
               "how many parameters it has, or “2 SET” when the program changed some; changed rows are "
               "highlighted. Tap a parameter for its choices as live faces plus <b>TYPE A BYTE…</b>. What the "
               "Lab then writes:"))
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
    S.append(H2("2.8", "Under the builder"))
    S.append(table(["Control", "What it is for"], [
        [ui("HEX OUTPUT") + ", " + ui("LABEL"), "The finished packet as hex — type or paste any packet here to "
         "load it — and the name it is sent and saved under."],
        [ui("PACKET INSPECTOR"), "What kind of packet it is, and its raw bytes; tap a byte to edit it."],
        [ui("SEND") + " · " + ui("SAVE") + " · " + ui("TAG"), "SEND transmits (the same as tapping the band). "
         "SAVE stores the packet with its label as a preset. TAG puts the label on matching raw packets."],
        [ui("ALL BAND CONTROLS"), "A fold-out list of every instruction the band understands, in eleven "
         "families. Tap a control to read what it does and its FORMAT, then ADD TO PACKET (section 5.5)."],
        [ui("MY PRESETS (n)"), "Your saved packets with their hex. Tap to load, the star marks an Apple Watch "
         "favourite, the bin deletes."],
    ], [0.30, 0.70], font_style="cells"))
    S.append(P("The page also holds RANDOM LIGHT SHOW and two unrelated tools; they are not part of building "
               "an effect and are not covered here.", "small"))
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
               "starting look “Your gradient, travelling” is the model to copy (cookbook 9)."))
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
               "reference.", "lede"))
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
        "parameter tweaks.",
    ], "callout_b")))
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
        "(touching). The app repairs this as it transmits: <b>Settings → WAKE ALL BANDS</b> (on by default) "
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
        "<b>Settings → RE-FIRE EVERY SEND</b> (on by default) fixes that: it changes the marker on each send, "
        "so sending again always plays. It only rotates a guard that is already in the packet.",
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
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    # ---------------- 11 Cookbook ----------------
    S.append(H1("11", "The preset cookbook"))
    S.append(rule())
    S.append(P(f"{len(COOKBOOK)} complete effects. Each gives what you see, the whole packet as hex (type it "
               "into HEX OUTPUT to load it), and the taps that build it. To keep one: set LABEL, tap SAVE, and "
               "it appears under MY PRESETS.", "lede"))
    S.append(callout("note", "Where these come from", bullets([
        "<b>A starting look</b> is one of the Lab's own looks, byte for byte; its list says every one is "
        "accepted and lights up on the band firmware.",
        "<b>Colour step + ready-made motion</b> combines a colour layout with one of the sixteen motions; the "
        "app's builder is documented as checked for every layout and motion on the band firmware.",
        "<b>Recorded</b> effects are park packets replayed byte for byte.",
        "None of this is a claim about a particular band on a particular day. Load the hex and read WHAT THE "
        "BAND WILL DO before you rely on it.",
        "All but one carry repeat guard E1 and no wake record; add a RANGE in 6 · WHO GETS IT if you want one "
        "and the packet has 6 bytes to spare.",
    ], "callout_b")))
    for n, entry in enumerate(COOKBOOK, 1):
        S.append(cookbook_card(n, entry))
    S.append(H2("11.1", "Two of them, read byte by byte"))
    for idx in (9, 18):
        entry = COOKBOOK[idx]
        S.append(KeepTogether([H3(f"{idx + 1} · {entry['name']}"), ByteStrip(entry["bytes"]),
                               reading(entry["bytes"], skip_id=True)]))
    S.append(CondPageBreak(FH * 0.42))
    S.append(Spacer(1, 10))

    # ---------------- 12 Troubleshooting ----------------
    S.append(H1("12", "Troubleshooting and cheat sheet"))
    S.append(rule())
    S.append(H2("12.1", "When it does not work"))
    S.append(P("Find what you see in the left column. The capitals are the words on the card WHAT THE BAND WILL "
               "DO, or a message the Lab shows."))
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
         "with own-colour built-ins; fewer custom colours; or store part of it on the band (section 8.2)."],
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
        ["A stored effect stopped working — the band ignores the packet", "The band slept and lost it, or it was "
         "stored under another key.", "SEND THIS TO THE BAND AS STORED n again, then send the calling packet."],
        ["The preview is right but no band reacts at all", "The band is not in its listening state, or the phone "
         "is not transmitting (LINK NOT READY — CONNECT A RELAY ON THE LINK TAB TO SEND).",
         "Check the status line under SEND; move closer; try a plain starting look first."],
        ["Motion looks jumpy", "SPEED is Slow or Very slow, so the band redraws only every 0.25 s or 0.5 s.",
         "Use Fast or Medium and more PLAYS."],
    ], [0.30, 0.36, 0.34], font_style="cells"))
    S.append(PageBreak())

    # ---------------- cheat sheet ----------------
    S.append(H2("12.2", "Cheat sheet"))
    cs = ParagraphStyle("cs", parent=ST["cells"], fontSize=7.5, leading=9.7)
    ST["cs"] = cs
    demo = compose([two(0x1B, 0x15)] + split_recipe("Crossfade"), buzz=2, range_dbm=-50)
    S.append(ByteStrip(demo))

    def mini(header, rows, widths):
        t = table(header, rows, widths, font_style="cs")
        t.spaceAfter = 5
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
        ["One broadcast, after 83 01", "27"], ["Program the band takes", "28"],
        ["Effect record (timing + program)", "31"], ["Scene sequence", "19"], ["Stored effect", "17"],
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
         "Tap the band: send<br/>Hold the band: reset the packet<br/>Hold a KNOB / parameter row: reset it<br/>"
         "UNDO: take back the last change"],
    ], [0.42, 0.26, 0.32]))
    S.append(callout("tip", "The order that always works", [
        "<b>START FROM</b> a look close to what you want → <b>COLOURS</b> → <b>MOTION</b> → adjust its "
        "<b>KNOB</b> rows → <b>TIMING</b> → <b>BUZZ</b> → <b>WHO GETS IT</b> → read <b>WHAT THE BAND WILL DO</b> "
        "→ tap the band → <b>SAVE</b>. One change at a time, and UNDO is always one tap away."]))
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
