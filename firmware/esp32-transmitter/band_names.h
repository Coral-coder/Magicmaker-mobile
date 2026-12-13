// band_names.h - names for a heard or stored MagicBand packet, for the pager's library search.
//
// A C++ port of the app's packet labels, so that typing RED (or CROSS FADE, or LIGHTNING) on the
// pager finds the same packets the app would call that:
//   bandColorName  the 5-bit palette, PresetCatalog.starlightColorNames (uppercased)
//   bandLabel      MagicClassifier.classify(): label + colours, in the app's own words and case
//   bandDescribe   the label, the colours, every palette colour the effect record carries and the
//                  effect kind (DisneyTlv.effectName), as uppercase ASCII words for searching
//   bandE9Body     the E9 record's value bytes (the band engine's "body"), read as the band reads
//                  the record chain (docs/PACKET_REFERENCE.md: length = low 5 bits of the length
//                  byte; zero-length E0..E3 repeat markers are records like any other)
//
// bandLabel / bandDescribe read the chain as the app does (DisneyTlv.parse: the whole length byte;
// CF 9B takes the rest of the packet; a final record cut short keeps its declared length) and match
// signatures on the hex text, nibble-aligned, as the Swift does. The two readings only differ for a
// length byte of 0x20 or more, which no real effect has.
//
// Ported from ios/MagicMaker/Core/{PresetCatalog,MagicClassifier,DisneyTlv,StarlightColors}.swift.
// Pure functions, no Arduino, C++11: host-tested in test/host/test_band_names.cc against the
// app's parity vectors (ios/ParityCheck/vectors.json).
#pragma once

#include <stdint.h>
#include <stdio.h>
#include <string.h>

// --- palette -----------------------------------------------------------------------------------

// PresetCatalog.starlightColorNames, exactly (the app's case). Index = palette & 0x1F.
static const char* const BN_COLOR_NAMES[32] = {
    "Cyan",          "Purple",     "Blue",       "Midnight Blue", "Blue",       "Bright Purple",
    "Lavender",      "Purple",     "Pink",       "Pink",          "Pink",       "Pink",
    "Pink",          "Pink",       "Pink",       "Yellow Orange", "Off Yellow", "Yellow",
    "Lime",          "Orange",     "Red Orange", "Red",           "Cyan",       "Cyan",
    "Cyan",          "Green",      "Lime Green", "White",         "White",      "Off",
    "Unique",        "Random",
};

static const char* const BN_COLOR_NAMES_UPPER[32] = {
    "CYAN",          "PURPLE",     "BLUE",       "MIDNIGHT BLUE", "BLUE",       "BRIGHT PURPLE",
    "LAVENDER",      "PURPLE",     "PINK",       "PINK",          "PINK",       "PINK",
    "PINK",          "PINK",       "PINK",       "YELLOW ORANGE", "OFF YELLOW", "YELLOW",
    "LIME",          "ORANGE",     "RED ORANGE", "RED",           "CYAN",       "CYAN",
    "CYAN",          "GREEN",      "LIME GREEN", "WHITE",         "WHITE",      "OFF",
    "UNIQUE",        "RANDOM",
};

/// The palette name of a 5-bit colour index (higher bits ignored), uppercase.
static inline const char* bandColorName(uint8_t idx5) { return BN_COLOR_NAMES_UPPER[idx5 & 0x1F]; }

// --- E9 body, the band's way -------------------------------------------------------------------

/// Finds the first E9 record of an 83 01 packet and points *body at its value bytes. Records are
/// <type><len><value>, value length = len & 0x1F (the band's rule); zero-length markers (E0..E3)
/// are stepped over like any record. False when the packet is not 83 01, has no E9 record, or a
/// record before / at the E9 runs past the end. *bodyLen may be 0 (mb::render then refuses it).
static inline bool bandE9Body(const uint8_t* pkt, uint8_t len, const uint8_t** body, uint8_t* bodyLen) {
  if (!pkt || len < 2 || pkt[0] != 0x83 || pkt[1] != 0x01) return false;
  unsigned i = 2;
  while (i + 1 < len) {
    const uint8_t type = pkt[i];
    const unsigned l = pkt[i + 1] & 0x1F;
    const unsigned v = i + 2;
    if (v + l > len) return false;  // truncated record
    if (type == 0xE9) {
      if (body) *body = pkt + v;
      if (bodyLen) *bodyLen = (uint8_t)l;
      return true;
    }
    i = v + l;
  }
  return false;
}

// --- internals ---------------------------------------------------------------------------------

// A bounded text buffer that never overflows and stays NUL-terminated.
struct BnText {
  char* p;
  size_t cap;  // bytes available including the NUL
  size_t n;
  void init(char* buf, size_t size) {
    p = buf;
    cap = size;
    n = 0;
    if (p && cap) p[0] = 0;
  }
  void add(const char* s) {
    if (!p || !cap || !s) return;
    while (*s && n + 1 < cap) p[n++] = *s++;
    p[n] = 0;
  }
  void addHex2(int v) {
    char b[3];
    snprintf(b, sizeof b, "%02X", v & 0xFF);
    add(b);
  }
};

// The packet as uppercase hex, plus the DisneyTlv.parse walk over its bytes.
struct BnPacket {
  char hex[2 * 255 + 5];  // "8301" may be prepended
  int hexLen;
  uint8_t bytes[255 + 2];
  int n;
};

// One DisneyTlv.Record. value points into BnPacket::bytes; length = value bytes present.
struct BnRec {
  int type;
  const uint8_t* value;
  int length;
  int declared;
  bool legacy;
  int valueHexAt;  // offset of the value's first hex char in BnPacket::hex
  int byteAt(int i) const { return (i >= 0 && i < length) ? value[i] : -1; }
};

// DisneyTlv.parse, one record per call. *pos starts at 2; returns false at the end of the chain.
static inline bool bnNextRecord(const BnPacket& pk, int* pos, BnRec* r) {
  const int i = *pos;
  if (i < 2 || i >= pk.n) return false;
  if (i + 1 >= pk.n) {  // trailing byte with no length
    *pos = pk.n;
    return false;
  }
  r->type = pk.bytes[i];
  const int len = pk.bytes[i + 1];
  const int start = i + 2;
  r->valueHexAt = start * 2;
  r->legacy = false;
  if (r->type == 0xCF && len == 0x9B) {  // legacy Starlight: takes the rest, ends the walk
    r->value = pk.bytes + start;
    r->length = pk.n - start;
    r->declared = r->length;
    r->legacy = true;
    *pos = pk.n;
    return true;
  }
  if (start + len > pk.n) {  // cut short: kept only when it has any body
    const int remain = pk.n - start;
    *pos = pk.n;
    if (remain <= 0) return false;
    r->value = pk.bytes + start;
    r->length = remain;
    r->declared = len;
    return true;
  }
  r->value = pk.bytes + start;
  r->length = len;
  r->declared = len;
  *pos = start + len;
  return true;
}

static inline int bnFind(const char* hay, int hayLen, const char* needle) {
  const int m = (int)strlen(needle);
  for (int i = 0; i + m <= hayLen; i++)
    if (memcmp(hay + i, needle, (size_t)m) == 0) return i;
  return -1;
}

static inline int bnHexVal(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return 0;
}

// MagicClassifier.paletteAt: h[from..<to] as hex, & 0x1F; 0 when out of range.
static inline int bnPaletteAt(const char* h, int n, int from, int to) {
  if (from < 0 || from >= to || to > n) return 0;
  int v = 0;
  for (int i = from; i < to; i++) v = (v << 4) | bnHexVal(h[i]);
  return v & 0x1F;
}

static inline int bnLastPalette(const char* h, int n) { return bnPaletteAt(h, n, n - 2 > 0 ? n - 2 : 0, n); }

static inline bool bnEndsB0(const char* h, int n) { return n >= 2 && h[n - 2] == 'B' && h[n - 1] == '0'; }

// MagicClassifier.starlightColorIndex on the (already canonical) hex text.
static inline int bnStarlightColorIndex(const char* h, int n) {
  if (bnFind(h, n, "CC03000100CF9B") >= 0 || bnFind(h, n, "000000000000") >= 0) {
    if (bnEndsB0(h, n) && n >= 4) return bnPaletteAt(h, n, n - 4, n - 2);
    return bnLastPalette(h, n);
  }
  int marker = bnFind(h, n, "CF9B");
  if (marker < 0) marker = bnFind(h, n, "CF0B");
  if (marker >= 0) {
    int pos = marker + 4;
    if (pos + 2 <= n && h[pos] == '0' && h[pos + 1] == '0') pos += 2;
    const int colorPos = pos + 22;  // StarlightSerial.serialHexLen
    if (colorPos + 2 <= n) return bnPaletteAt(h, n, colorPos, colorPos + 2);
    if (n >= pos + 4) return bnLastPalette(h, n);  // truncated ADV
  }
  if (bnEndsB0(h, n) && n >= 4) return bnPaletteAt(h, n, n - 4, n - 2);
  return bnLastPalette(h, n);
}

// DisneyTlv.pingName on the first 6 hex chars of a CC record's value.
static inline const char* bnPingName(const BnPacket& pk, const BnRec& r) {
  const int k = r.length < 3 ? r.length * 2 : 6;
  const char* v = pk.hex + r.valueHexAt;
  if (k == 6) {
    if (memcmp(v, "000000", 6) == 0) return "Signal Beacon";
    if (memcmp(v, "000100", 6) == 0) return "Wake Ping";
    if (memcmp(v, "234100", 6) == 0) return "Show Ping (2341)";
    if (memcmp(v, "203000", 6) == 0) return "Show Ping (2030)";
  }
  return "Interaction Ping";
}

// DisneyTlv.effectName (the app's case).
static inline void bnEffectName(int length, BnText* t) {
  switch (length) {
    case 0x05: t->add("Single colour"); return;
    case 0x06: t->add("Dual colour"); return;
    case 0x09: t->add("5-zone colours"); return;
    case 0x0B: t->add("Circle spin"); return;
    case 0x0C: t->add("Complex animation"); return;
    case 0x08: t->add("Custom RGB colour"); return;
    case 0x0E: t->add("Per-zone twinkle / flash"); return;
    case 0x0F: t->add("Candle flicker / centre pulse"); return;
    case 0x10: t->add("Comet"); return;
    case 0x11: t->add("Two-colour fade / pulse burst"); return;
    case 0x12: t->add("Rotating colours"); return;
    case 0x13: t->add("Corner-pair alternate"); return;
    case 0x14: t->add("Repeating fade"); return;
    default:
      t->add("Show control (E9");
      t->addHex2(length);
      t->add(")");
      return;
  }
}

// DisneyTlv.colorSlotCount: palette colour bytes at value[3...].
static inline int bnColorSlotCount(int length) {
  switch (length) {
    case 0x05: return 1;
    case 0x06: return 2;
    case 0x09: return 5;
    case 0x0B: return 7;
    case 0x0C: return 2;
    case 0x0E: return 5;
    case 0x0F: return 2;
    case 0x11: return 2;
    case 0x12: return 5;
    case 0x13: return 3;
    default: return 0;
  }
}

// What MagicClassifier.classify() decided, plus what bandDescribe needs on top.
struct BnClass {
  bool ok;
  bool hasEffect;   // an E9 record: effectDeclared / effect are valid
  int effectDeclared;
  BnRec effect;
  bool newWand;     // StarlightColors.isNewWandHex
};

static inline bool bnLoad(const uint8_t* pkt, uint8_t len, BnPacket* pk) {
  static const char D[] = "0123456789ABCDEF";
  pk->hexLen = 0;
  pk->n = 0;
  if (!pkt || len == 0) return false;
  // Hex goes in after a 4-char gap, so "8301" can be put in front without a second buffer.
  char* raw = pk->hex + 4;
  for (int i = 0; i < len; i++) {
    raw[2 * i] = D[pkt[i] >> 4];
    raw[2 * i + 1] = D[pkt[i] & 0xF];
  }
  const int rawLen = 2 * len;
  const bool prefixed = len >= 2 && pkt[0] == 0x83 && pkt[1] == 0x01;
  if (!prefixed && bnFind(raw, rawLen, "CF9B") < 0 && bnFind(raw, rawLen, "CF0B") < 0) return false;
  if (prefixed) {
    memmove(pk->hex, raw, (size_t)rawLen);
    pk->hexLen = rawLen;
    memcpy(pk->bytes, pkt, len);
    pk->n = len;
  } else {  // MagicClassifier: a Starlight code without the company id gets 8301 in front
    memcpy(pk->hex, "8301", 4);
    pk->hexLen = 4 + rawLen;
    pk->bytes[0] = 0x83;
    pk->bytes[1] = 0x01;
    memcpy(pk->bytes + 2, pkt, len);
    pk->n = 2 + len;
  }
  pk->hex[pk->hexLen] = 0;
  return pk->hexLen >= 8;
}

// MagicClassifier.classifyEffect: label + colours for an E9 record.
static inline void bnClassifyEffect(const BnPacket& pk, const BnRec& e, BnText* label, BnText* colors) {
  const char* bodyHex = pk.hex + e.valueHexAt;
  const int bodyHexLen = e.length * 2;
#define BN_PAL(i) ((e.byteAt(i) < 0 ? 0 : e.byteAt(i)) & 0x1F)
#define BN_NAME(i) BN_COLOR_NAMES[BN_PAL(i)]
  switch (e.declared) {
    case 0x05: {
      const char* c = BN_NAME(3);
      label->add("Single Color: ");
      label->add(c);
      colors->add(c);
      break;
    }
    case 0x06:
      label->add("Dual Color: ");
      label->add(BN_NAME(3));
      label->add(" centre / ");
      label->add(BN_NAME(4));
      label->add(" corners");
      colors->add(BN_NAME(3));
      colors->add(" / ");
      colors->add(BN_NAME(4));
      break;
    case 0x0C: {
      const bool lightning = bnFind(bodyHex, bodyHexLen, "5D465BF00532374895") >= 0;
      const bool rainbow = bnFind(bodyHex, bodyHexLen, "5D465BF005323748B0") >= 0;
      if (lightning) label->add("Animation: Lightning Pulse");
      else if (bnFind(bodyHex, bodyHexLen, "B1B9B5B1A2307B7DB0") >= 0) label->add("Animation: 5-Color Cycle");
      else if (rainbow) label->add("Animation: Taste the Rainbow");
      else label->add("Animation (E90C)");
      if (e.length >= 5 && ((e.byteAt(3) < 0 ? 0 : e.byteAt(3)) >> 5) == 2) {
        colors->add(BN_NAME(3));
        colors->add(" / ");
        colors->add(BN_NAME(4));
      }
      break;
    }
    case 0x0F: {
      const int mode = e.byteAt(11);
      if (mode == 0x2A) label->add("Candle Flicker (E90F)");
      else if (mode == 0x02) label->add("Centre Pulse (E90F)");
      else label->add("Animation (E90F)");
      if (e.length >= 5) {
        colors->add(BN_NAME(3));
        colors->add(" centre / ");
        colors->add(BN_NAME(4));
        colors->add(" corners");
      }
      break;
    }
    case 0x0B:
      label->add("Effect: Circle");
      break;
    case 0x09:
    case 0x0E:
    case 0x12:
      if (e.declared == 0x09) label->add("5-Zone Colors");
      else if (e.declared == 0x0E) label->add("Twinkle / Flash (E90E)");
      else if (e.byteAt(2) == 0x0F) label->add("Rotating Colors (E912)");
      else label->add("Two-Color Toggle (E912)");
      if (e.length >= 8) {
        for (int i = 3; i <= 7; i++) {
          if (i > 3) colors->add(" / ");
          colors->add(BN_NAME(i));
        }
      }
      break;
    case 0x11:
      if (bnFind(bodyHex, bodyHexLen, "55515BF00F10374894D13D0508") >= 0) {
        label->add("Show: Pirate Cannon");
      } else {
        label->add("Cross-Fade: ");
        label->add(BN_NAME(3));
        label->add(" / ");
        label->add(BN_NAME(4));
        colors->add(BN_NAME(3));
        colors->add(" / ");
        colors->add(BN_NAME(4));
      }
      break;
    case 0x08:
      label->add("Custom RGB Color");
      break;
    case 0x10:
      label->add("Comet (E910)");
      if (e.length >= 7) colors->add(BN_NAME(6));
      break;
    case 0x13:
      label->add("Corner Alternate (E913)");
      if (e.length >= 6) {
        colors->add(BN_NAME(3));
        colors->add(" centre, ");
        colors->add(BN_NAME(5));
        colors->add(" / ");
        colors->add(BN_NAME(4));
      }
      break;
    case 0x14:
      label->add("Repeating Fade (E914)");
      if (e.length >= 9) colors->add(BN_NAME(8));
      break;
    default:
      label->add("Show Control: E9");
      label->addHex2(e.declared);
      break;
  }
#undef BN_NAME
#undef BN_PAL
}

// MagicClassifier.classifyEffectFamily: no E9 record, judged by the leading 0xEx record.
static inline bool bnClassifyFamily(const BnPacket& pk, const BnRec& first, BnText* label, BnText* colors) {
  if (first.type < 0xE0 || first.type > 0xEF) return false;
  // EMCOT colour cue: the first EF record with declared length 5 and body 01 A6 <flag> <index>.
  const char* cue = 0;
  {
    int pos = 2;
    BnRec r;
    while (bnNextRecord(pk, &pos, &r)) {
      if (r.type == 0xEF && r.declared == 5 && r.byteAt(0) == 0x01 && r.byteAt(1) == 0xA6) {
        if (r.byteAt(3) >= 0) cue = BN_COLOR_NAMES[r.byteAt(3) & 0x1F];
        break;
      }
    }
  }
  const int d = first.declared & 0xFF;
  if (first.type == 0xEF && d == 0x05) {
    if (cue) {
      label->add("Color Cue: ");
      label->add(cue);
      colors->add(cue);
    } else {
      label->add("Color Cue (EF05)");
    }
  } else if (first.type == 0xEF && d == 0x08) {
    label->add("Scene Cue (EF08)");
  } else if (first.type == 0xE4 && d == 0x09) {
    if (cue) {
      label->add("Show Burst: ");
      label->add(cue);
      colors->add(cue);
    } else {
      label->add("Show Burst (E409)");
    }
  } else if (first.type == 0xE5 && d == 0x01) {
    label->add("Sync Cue (E501)");
  } else if (first.type == 0xEA) {
    label->add("Animation (style ");
    label->addHex2(d);
    label->add(")");
  } else {
    label->add("Effect ");
    label->addHex2(first.type);
    label->addHex2(d);
  }
  return true;
}

static inline BnClass bnClassify(const BnPacket& pk, BnText* label, BnText* colors) {
  BnClass c;
  c.ok = false;
  c.hasEffect = false;
  c.effectDeclared = 0;
  c.newWand = false;
  memset(&c.effect, 0, sizeof c.effect);
  const char* h = pk.hex;
  const int n = pk.hexLen;
  // Starlight / New Wand first.
  if (bnFind(h, n, "CF9B") >= 0 || bnFind(h, n, "CF0B") >= 0) {
    const int idx = bnStarlightColorIndex(h, n);
    label->add("Starlight: ");
    label->add(BN_COLOR_NAMES[idx]);
    label->add(" (#");
    label->addHex2(idx);
    label->add(")");
    colors->add(BN_COLOR_NAMES[idx]);
    c.newWand = bnFind(h, n, "CF0B00C020224EAC7807866") >= 0;
    c.ok = true;
    return c;
  }
  // PresetCatalog.showBlocks: the whole packet.
  if (strcmp(h, "8301CC03000100E100E90C000F0F5D465BF00532374895") == 0) {
    label->add("Lightning");
    c.ok = true;
  } else if (strcmp(h, "8301CC03000100E100E90C000F0F5D465BF005323748B0") == 0) {
    label->add("Rainbow FX");
    c.ok = true;
  }
  int pos = 2;
  BnRec first, r;
  if (!bnNextRecord(pk, &pos, &first)) return c;
  // The effect record, wherever it sits.
  r = first;
  bool more = true;
  while (more) {
    if (r.type == 0xE9) {
      c.hasEffect = true;
      c.effect = r;
      c.effectDeclared = r.declared;
      break;
    }
    more = bnNextRecord(pk, &pos, &r);
  }
  if (c.ok) return c;  // a show block keeps its own label (and still reports its effect kind)
  if (!c.hasEffect) {
    if (first.type == 0xCC) {
      label->add(bnPingName(pk, first));
      c.ok = true;
      return c;
    }
    c.ok = bnClassifyFamily(pk, first, label, colors);
    return c;
  }
  bnClassifyEffect(pk, c.effect, label, colors);
  c.ok = true;
  return c;
}

// --- public: labels ----------------------------------------------------------------------------

/// MagicClassifier.classify(): the app's label (e.g. "Dual Color: Yellow Orange centre / Blue
/// corners") and colours ("Yellow Orange / Blue", may be empty), NUL-terminated and cut to fit.
/// False (both empty) when the app does not classify the packet.
static inline bool bandLabel(const uint8_t* pkt, uint8_t len, char* label, size_t labelSize, char* colors,
                             size_t colorsSize) {
  BnText l, c;
  l.init(label, labelSize);
  c.init(colors, colorsSize);
  BnPacket pk;
  if (!bnLoad(pkt, len, &pk)) return false;
  const BnClass k = bnClassify(pk, &l, &c);
  if (!k.ok) {
    l.init(label, labelSize);
    c.init(colors, colorsSize);
  }
  return k.ok;
}

// Uppercase A-Z / 0-9 words of s, single spaces, no leading/trailing space.
static inline void bnWords(const char* s, char* out, size_t size) {
  size_t n = 0;
  bool space = false;
  if (!size) return;
  for (; *s; s++) {
    char ch = *s;
    if (ch >= 'a' && ch <= 'z') ch = (char)(ch - 'a' + 'A');
    const bool word = (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9');
    if (!word) {
      space = n > 0;
      continue;
    }
    if (space) {
      if (n + 1 >= size) break;
      out[n++] = ' ';
      space = false;
    }
    if (n + 1 >= size) break;
    out[n++] = ch;
  }
  out[n] = 0;
}

// Whole-word phrase already in the text?
static inline bool bnHasPhrase(const char* text, const char* phrase) {
  const size_t m = strlen(phrase);
  if (!m) return true;
  for (const char* p = strstr(text, phrase); p; p = strstr(p + 1, phrase)) {
    const bool startOk = p == text || p[-1] == ' ';
    const bool endOk = p[m] == 0 || p[m] == ' ';
    if (startOk && endOk) return true;
  }
  return false;
}

// Appends the words of `phrase` (already uppercase words) unless the phrase is already there.
// Stops at the first word that does not fit, so the text never ends in half a word.
static inline void bnAppendPhrase(BnText* t, const char* phrase) {
  if (!phrase[0] || bnHasPhrase(t->p, phrase)) return;
  const char* w = phrase;
  while (*w) {
    const char* e = strchr(w, ' ');
    const size_t wl = e ? (size_t)(e - w) : strlen(w);
    const size_t need = wl + (t->n ? 1 : 0);
    if (t->n + need + 1 > t->cap) return;
    if (t->n) t->p[t->n++] = ' ';
    memcpy(t->p + t->n, w, wl);
    t->n += wl;
    t->p[t->n] = 0;
    w += wl;
    if (*w == ' ') w++;
  }
}

/// Uppercase words to search a packet by: the app's label, its colours, every palette colour in the
/// effect record's colour slots, NEW WAND for a New Wand code, and the effect kind from the E9
/// length. Phrases already present are not repeated. E.g. 83 01 E9 05 00 2E 0E F5 B0 ->
/// "SINGLE COLOR RED SINGLE COLOUR". Empty when the app does not classify the packet. Always
/// NUL-terminated (n > 0), cut at a word boundary.
static inline void bandDescribe(const uint8_t* pkt, uint8_t len, char* out, size_t n) {
  BnText t;
  t.init(out, n);
  if (!out || !n) return;
  char label[96], colors[96];
  BnText l, c;
  l.init(label, sizeof label);
  c.init(colors, sizeof colors);
  BnPacket pk;
  if (!bnLoad(pkt, len, &pk)) return;
  const BnClass k = bnClassify(pk, &l, &c);
  if (!k.ok) return;
  char words[96];
  bnWords(label, words, sizeof words);
  bnAppendPhrase(&t, words);
  // The colour list, one phrase per "/" or "," separated part ("Red centre / Blue corners").
  {
    char part[96];
    const char* s = colors;
    while (*s) {
      size_t m = 0;
      while (s[m] && s[m] != '/' && s[m] != ',') m++;
      const size_t cp = m < sizeof part - 1 ? m : sizeof part - 1;
      memcpy(part, s, cp);
      part[cp] = 0;
      bnWords(part, words, sizeof words);
      bnAppendPhrase(&t, words);
      s += m;
      if (*s) s++;
    }
  }
  if (k.hasEffect) {
    // Every palette colour slot the record carries (DisneyTlv.anatomy's colour segments).
    const int slots = bnColorSlotCount(k.effect.declared);
    if (slots > 0 && k.effect.length >= 3 + slots)
      for (int i = 0; i < slots; i++) bnAppendPhrase(&t, bandColorName((uint8_t)k.effect.value[3 + i]));
  }
  if (k.newWand) bnAppendPhrase(&t, "NEW WAND");
  if (k.hasEffect) {
    char kind[64];
    BnText kt;
    kt.init(kind, sizeof kind);
    bnEffectName(k.effectDeclared, &kt);
    bnWords(kind, words, sizeof words);
    bnAppendPhrase(&t, words);
  }
}
