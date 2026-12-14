// Pager 2.7: the Lab's packet maker and the Imagine show's generator, ported from the iOS app
// (Core/BandComposer.swift compose / colourStep / Timing / Reach, Core/BandBlocks.swift built-ins,
// recipes, looks and buzz names, Core/BandShowGenerator.swift, Core/BandShowOptions.swift's
// "no flashing" rules, BandScenes). Pure byte work and the band engine; the screens are in
// tpager_app.h. Not ported: the show's knob-turned built-ins and RGB colours, the app's classic
// show steps (LabPacketBuilder), the step editor, parameters and gradients.
#pragma once
#include <stdint.h>
#include <string.h>
#include <stdio.h>
#include <esp_random.h>
#include "band_engine.h"
#include "band_names.h"

struct TlBuiltIn { uint8_t id; bool colours; bool featured; const char* name; };
struct TlRecipe  { const char* name; uint8_t n; uint8_t b[20]; };

static const TlBuiltIn TL_BUILTINS[] = {
    {0xA2, true, true, "BREATHE"},
    {0x81, true, true, "FADE IN, AGAIN AND AGAIN"},
    {0x8C, true, true, "BLINK"},
    {0x93, true, true, "SLOW FLASH"},
    {0x8F, true, true, "CENTRE AND CORNERS TAKE TURNS"},
    {0x9F, true, true, "CENTRE / CORNERS FLIP"},
    {0xAE, true, true, "SPARKLE"},
    {0xA5, true, true, "RED SPARKS OVER YOUR COLOURS"},
    {0xA8, true, true, "TWINKLE SPARKS"},
    {0xA9, true, false, "TWINKLE SPARKS (VARIANT)"},
    {0xAF, true, true, "SLOW BUILD-UP"},
    {0x97, false, true, "RAINBOW, SMOOTH"},
    {0x85, false, true, "RAINBOW STEPS"},
    {0x84, false, false, "RAINBOW, SLOW"},
    {0x9B, false, true, "RAINBOW WAVE"},
    {0xA6, false, true, "RAINBOW CHASE"},
    {0xB0, false, true, "RAINBOW WHEEL"},
    {0x90, false, true, "YELLOW CHASE"},
    {0x91, false, true, "YELLOW / RED FLASH"},
    {0xAA, false, false, "BLUE-PURPLE-RED DRIFT"},
    {0x80, false, false, "BLUE BLIP, ONE CORNER"},
    {0x88, false, false, "RAINBOW STEPS, THEN FADE"},
    {0x89, false, false, "RAINBOW, SLOW (VARIANT)"},
    {0x96, false, false, "GREEN-TO-RED STEPS"},
    {0x9C, false, false, "RED TO GREEN, SLOWLY"},
    {0xA0, false, false, "RAINBOW STEPS (VARIANT)"},
    {0xA1, false, false, "RAINBOW, SLOW (VARIANT 2)"},
    {0xA7, false, false, "RAINBOW CHASE (VARIANT)"},
    {0xAD, false, false, "RAINBOW STEPS (VARIANT 2)"},
    {0x8D, true, false, "CENTRE AND CORNERS, THEN CENTRE"},
    {0x9E, true, false, "CENTRE AND CORNERS, THEN CORNERS"},
    {0x92, true, false, "FLASH WITH A WHITE CENTRE"},
    {0x98, true, false, "QUICK FLASHES"},
    {0x9D, true, false, "QUICK FLASHES (VARIANT)"},
    {0x82, true, false, "STEADY, CORNERS DIMMED"},
    {0x83, true, false, "STEADY, CENTRE DIMMED"},
    {0x8A, true, false, "STEADY (NEEDS PARAMETERS TO MOVE)"},
    {0x94, true, false, "STEADY (94, NEEDS PARAMETERS)"},
    {0x95, true, false, "STEADY (95, NEEDS PARAMETERS)"},
    {0x9A, true, false, "STEADY (9A, NEEDS PARAMETERS)"},
    {0xA3, true, false, "STEADY (A3, NEEDS PARAMETERS)"},
    {0xA4, true, false, "STEADY (A4, NEEDS PARAMETERS)"},
    {0xAB, true, false, "STEADY (AB, NEEDS PARAMETERS)"},
    {0xAC, false, false, "GREEN-AQUA-BLUE, STEADY"},
    {0xB1, true, false, "CENTRE + BOTTOM-RIGHT TURN RED"},
    {0xB2, true, false, "CENTRE + BOTTOM-RIGHT TURN GREEN"},
    {0xB3, true, false, "CENTRE + BOTTOM-RIGHT TURN BLUE"},
    {0xB4, true, false, "CENTRE + BOTTOM-RIGHT TURN CYAN"},
    {0xB5, true, false, "CENTRE + BOTTOM-RIGHT TURN MAGENTA"},
    {0xB6, true, false, "CENTRE + BOTTOM-RIGHT TURN YELLOW"},
    {0xB7, true, false, "CENTRE + BOTTOM-RIGHT TURN PINK"},
    {0xB8, true, false, "CENTRE + BOTTOM-RIGHT TURN RED (B8)"},
    {0xB9, true, false, "CENTRE + BOTTOM-RIGHT TURN WHITE"},
};
static const TlRecipe TL_RECIPES[] = {
    {"PULSE", 7, {0xD1, 0x3D, 0x02, 0x0A, 0xD0, 0x37, 0xF0}},
    {"PULSE, FAST", 7, {0xD1, 0x3D, 0x02, 0x03, 0xD0, 0x37, 0xF0}},
    {"HEARTBEAT", 7, {0xD1, 0x3D, 0x04, 0x06, 0xD0, 0x37, 0xF0}},
    {"STROBE", 7, {0xD1, 0x3D, 0x07, 0x01, 0xD0, 0x37, 0xF0}},
    {"SLOW BLINK", 7, {0xD1, 0x3D, 0x07, 0x0A, 0xD0, 0x37, 0xF0}},
    {"FADE IN, ONCE", 7, {0xD1, 0x3D, 0x86, 0x14, 0xD0, 0x37, 0xF0}},
    {"FADE OUT, ONCE", 7, {0xD1, 0x3D, 0xC6, 0x14, 0xD0, 0x37, 0xF0}},
    {"FLICKER", 7, {0xD1, 0x3D, 0x0A, 0x02, 0xD0, 0x37, 0xF0}},
    {"RANDOM FLASHES", 7, {0xD1, 0x3D, 0x08, 0x03, 0xD0, 0x37, 0xF0}},
    {"RANDOM BRIGHTNESS", 3, {0xD0, 0x37, 0x84}},
    {"CROSSFADE", 8, {0x58, 0xF4, 0x48, 0x82, 0xD1, 0x46, 0x02, 0x0F}},
    {"CROSSFADE WAVE", 11, {0x58, 0xF4, 0x48, 0x82, 0xD1, 0x46, 0x02, 0x0F, 0xD0, 0x65, 0x0A}},
    {"LEDS TAKE TURNS", 3, {0xD0, 0x31, 0xF0}},
    {"TWINKLE", 5, {0x59, 0x20, 0x60, 0x48, 0xAE}},
    {"TWINKLE, BUSY", 5, {0x59, 0x70, 0x40, 0x48, 0xAE}},
    {"FLASH PATTERN", 7, {0x5B, 0x04, 0x08, 0xAA, 0x00, 0x48, 0x9D}},
    {"YOUR GRADIENT, TRAVELLING", 20, {0x29, 0x05, 0x15, 0x12, 0x19, 0x16, 0x04, 0x48, 0xA1, 0xD0, 0x0E, 0xFF, 0xD1, 0x4D, 0xF4, 0x19, 0xD1, 0x46, 0x06, 0x0F}},
};

static const uint8_t TL_BUILTIN_N = sizeof(TL_BUILTINS) / sizeof(TL_BUILTINS[0]);
static const uint8_t TL_RECIPE_N = sizeof(TL_RECIPES) / sizeof(TL_RECIPES[0]);
static const uint8_t TL_RECIPE_SHOW_N = 16;  // the last recipe (the gradient) is a Lab look, not a show recipe

static const char* const TL_BUZZ[12] = {"NO BUZZ", "SHORT TAP", "DOUBLE TAP", "TRIPLE TAP", "RISING THREE",
                                        "SIX-TAP BURST", "SHORT-LONG-SHORT", "LONG SWELL", "PULSING SWELL",
                                        "SHORT BUZZ", "MEDIUM BUZZ", "LONG BUZZ"};

// Layouts: how many palette colours the colour step carries.
enum : uint8_t { TL_ALL = 0, TL_RING, TL_FIVE, TL_NONE, TL_LAYOUT_N };
static const char* const TL_LAYOUT_NAME[TL_LAYOUT_N] = {"ALL LEDS ONE COLOUR", "CENTRE + CORNERS", "FIVE COLOURS", "NO COLOUR STEP"};
static inline uint8_t tlColourCount(uint8_t layout) { return layout == TL_ALL ? 1 : layout == TL_RING ? 2 : layout == TL_FIVE ? 5 : 0; }

// Reach: CC 04 00 01 00 80 (every band in range), CC 03 00 01 00 (a band held close), none.
enum : uint8_t { TL_EVERYONE = 0, TL_CLOSE, TL_PLAIN, TL_REACH_N };
static const char* const TL_REACH_NAME[TL_REACH_N] = {"EVERY BAND IN RANGE", "ONLY A BAND HELD CLOSE", "NO WAKE RECORD"};

// Motions, one list: 0 still, 1 rotate, 2 shuffle, then the recipes, then the built-ins.
static const uint8_t TL_MOTION_N = (uint8_t)(3 + TL_RECIPE_N + TL_BUILTIN_N);
static inline const char* tlMotionName(uint8_t m) {
  if (m == 0) return "STILL";
  if (m == 1) return "COLOURS ROTATE";
  if (m == 2) return "COLOURS SHUFFLE";
  m = (uint8_t)(m - 3);
  if (m < TL_RECIPE_N) return TL_RECIPES[m].name;
  m = (uint8_t)(m - TL_RECIPE_N);
  return m < TL_BUILTIN_N ? TL_BUILTINS[m].name : "?";
}
static inline uint8_t tlMotionBytes(uint8_t m, uint8_t* out) {
  if (m == 0) return 0;
  if (m == 1) { out[0] = 0x30; return 1; }
  if (m == 2) { out[0] = 0x31; return 1; }
  m = (uint8_t)(m - 3);
  if (m < TL_RECIPE_N) { memcpy(out, TL_RECIPES[m].b, TL_RECIPES[m].n); return TL_RECIPES[m].n; }
  m = (uint8_t)(m - TL_RECIPE_N);
  if (m >= TL_BUILTIN_N) return 0;
  out[0] = 0x48;
  out[1] = TL_BUILTINS[m].id;
  return 2;
}
static inline uint8_t tlMotionOfBuiltIn(uint8_t id) {
  for (uint8_t i = 0; i < TL_BUILTIN_N; i++) if (TL_BUILTINS[i].id == id) return (uint8_t)(3 + TL_RECIPE_N + i);
  return 0;
}

// Timing as the app offers it: speed 0..3 = 50/100/250/500 ms a frame, fade and hold 0..3 =
// 0/0.5/1/2 s, repeats 1..15, start delay 0..63 x 20 ms.
static const uint16_t TL_SPEED_MS[4] = {50, 100, 250, 500};
static const char* const TL_SECS[4] = {"0 S", "0.5 S", "1 S", "2 S"};

struct TlFields {
  uint8_t layout, col[5], motion;
  uint8_t speed, fade, hold, repeats, delay;
  uint8_t buzz, reach, guard;  // guard 0 none, 1..3 = E1..E3
};

// The Lab's starting looks (BandBlocks.looks, the ones made from fields): timing delay 0, hold 0,
// speed 0, fade 2, repeats 5; no wake record; guard E1.
struct TlLook { const char* name; uint8_t layout; uint8_t col[5]; uint8_t kind; uint8_t arg; };  // kind 0 motion index, 1 built-in id
static const TlLook TL_LOOKS[] = {
    {"ONE COLOUR", TL_ALL, {0x16}, 0, 0},
    {"CENTRE + CORNERS", TL_RING, {0x1B, 0x15}, 0, 0},
    {"FIVE COLOURS", TL_FIVE, {0x15, 0x12, 0x19, 0x16, 0x04}, 0, 0},
    {"ROTATING COLOURS", TL_FIVE, {0x15, 0x12, 0x19, 0x16, 0x04}, 0, 1},
    {"SHUFFLING COLOURS", TL_FIVE, {0x08, 0x16, 0x08, 0x16, 0x1B}, 0, 2},
    {"BREATHE", TL_ALL, {0x08}, 1, 0xA2},
    {"SPARKLE", TL_FIVE, {0x1B, 0x16, 0x1B, 0x16, 0x1B}, 1, 0xAE},
    {"TWINKLE SPARKS", TL_ALL, {0x19}, 1, 0xA8},
    {"YOUR GRADIENT, TRAVELLING", TL_NONE, {0}, 0, (uint8_t)(3 + TL_RECIPE_N - 1)},
    {"RAINBOW", TL_NONE, {0}, 1, 0x97},
    {"RAINBOW CHASE", TL_NONE, {0}, 1, 0xA6},
    {"RAINBOW WHEEL", TL_NONE, {0}, 1, 0xB0},
};
static const uint8_t TL_LOOK_N = sizeof(TL_LOOKS) / sizeof(TL_LOOKS[0]);

static inline void tlApplyLook(uint8_t i, TlFields* f) {
  const TlLook& l = TL_LOOKS[i % TL_LOOK_N];
  f->layout = l.layout;
  const uint8_t n = tlColourCount(l.layout);
  for (uint8_t k = 0; k < 5; k++) f->col[k] = k < n ? l.col[k] : (n ? l.col[n - 1] : 0x16);
  f->motion = l.kind == 1 ? tlMotionOfBuiltIn(l.arg) : l.arg;
  f->speed = 0; f->fade = 2; f->hold = 0; f->repeats = 5; f->delay = 0;
  f->buzz = 0; f->reach = TL_PLAIN; f->guard = 1;
}

// The colour step for a layout (missing colours repeat the last one given).
static inline uint8_t tlColourStep(uint8_t layout, const uint8_t* c, uint8_t nc, uint8_t* out) {
  auto at = [&](uint8_t k) -> uint8_t { return (uint8_t)((k < nc ? c[k] : (nc ? c[nc - 1] : 0x1B)) & 0x1F); };
  switch (layout) {
    case TL_ALL: out[0] = 0x0E; out[1] = (uint8_t)(0xE0 | at(0)); return 2;
    case TL_RING: out[0] = 0x0F; out[1] = (uint8_t)(0x40 | at(0)); out[2] = (uint8_t)(0x40 | at(1)); return 3;
    case TL_FIVE:
      out[0] = 0x0F;
      for (uint8_t k = 0; k < 5; k++) out[1 + k] = (uint8_t)(0xA0 | at(k));
      return 6;
    default: return 0;
  }
}

static inline void tlTiming(const TlFields& f, uint8_t* out) {
  out[0] = (uint8_t)(((f.hold & 3) << 6) | (f.delay & 0x3F));
  const uint8_t rep = f.repeats < 1 ? 1 : (f.repeats > 15 ? 15 : f.repeats);
  out[1] = (uint8_t)(((f.speed & 3) << 6) | ((f.fade & 3) << 4) | rep);
  if (out[1] == 0) out[1] = 1;
}

// 83 01, the reach, the guard, then E9 with the body (cut at 31 bytes, as the app does). Returns
// the packet length; it can be over 29 (tlCheck then says too long). out: at least 44 bytes.
static inline uint8_t tlPack(uint8_t reach, uint8_t guard, const uint8_t* body, uint8_t bodyLen, uint8_t* out) {
  uint8_t n = 0;
  out[n++] = 0x83; out[n++] = 0x01;
  if (reach == TL_EVERYONE) { static const uint8_t r[] = {0xCC, 0x04, 0x00, 0x01, 0x00, 0x80}; memcpy(out + n, r, 6); n += 6; }
  else if (reach == TL_CLOSE) { static const uint8_t r[] = {0xCC, 0x03, 0x00, 0x01, 0x00}; memcpy(out + n, r, 5); n += 5; }
  if (guard >= 1 && guard <= 3) { out[n++] = (uint8_t)(0xE0 + guard); out[n++] = 0x00; }
  const uint8_t bl = bodyLen > 31 ? 31 : bodyLen;
  out[n++] = 0xE9;
  out[n++] = bl;
  memcpy(out + n, body, bl);
  return (uint8_t)(n + bl);
}

// BandComposer.compose: timing, colour step, motion, B0|buzz.
static inline uint8_t tlCompose(const TlFields& f, uint8_t* out) {
  uint8_t body[48];
  uint8_t n = 0;
  tlTiming(f, body);
  n = 2;
  n += tlColourStep(f.layout, f.col, tlColourCount(f.layout), body + n);
  n += tlMotionBytes(f.motion, body + n);
  body[n++] = (uint8_t)(0xB0 | (f.buzz & 0x0F));
  return tlPack(f.reach, f.guard, body, n, out);
}

// ---- the check (BandCheck.check): will the band play it, and does an LED light ----------------
struct TlVerdict {
  bool plays, lit, buzz;
  int  ms;
  const char* bad;  // why the band ignores it (or it stays dark); nullptr when it plays and lights
};
static mb::Timeline gTlTl;  // about 640 bytes, kept off the stack

static inline TlVerdict tlCheck(const uint8_t* p, uint8_t n) {
  TlVerdict v = {false, false, false, 0, nullptr};
  if (n < 2 || p[0] != 0x83 || p[1] != 0x01) { v.bad = "NOT A BAND PACKET"; return v; }
  if (n > 29) { v.bad = "TOO LONG TO SEND"; return v; }
  for (uint8_t i = 2; i < n;) {
    if (i + 1 >= n) { v.bad = "A RECORD IS CUT SHORT"; return v; }
    const uint8_t len = p[i + 1] & 0x1F;
    if (i + 2 + len > n) { v.bad = "A RECORD IS CUT SHORT"; return v; }
    i = (uint8_t)(i + 2 + len);
  }
  const uint8_t* body = nullptr;
  uint8_t bodyLen = 0;
  if (!bandE9Body(p, n, &body, &bodyLen)) { v.bad = "NO LIGHT EFFECT"; return v; }
  if (bodyLen < 3) { v.bad = "THE EFFECT HAS NO PROGRAM"; return v; }
  if (bodyLen - 2 > 28) { v.bad = "THE PROGRAM IS TOO LONG"; return v; }
  if (!mb::render(body, bodyLen, &gTlTl)) { v.bad = "THE BAND CANNOT READ IT"; return v; }
  v.plays = true;
  for (uint8_t f = 0; f < 30 && !v.lit; f++)
    for (uint8_t l = 0; l < 5; l++) { const mb::RGB8& x = gTlTl.main[f].leds[l]; if (x.r | x.g | x.b) { v.lit = true; break; } }
  for (int f = 0; f < gTlTl.fadeCount && f < 10 && !v.lit; f++)
    for (uint8_t l = 0; l < 5; l++) { const mb::RGB8& x = gTlTl.fade[f].leds[l]; if (x.r | x.g | x.b) { v.lit = true; break; } }
  const uint8_t last = body[bodyLen - 1];
  v.buzz = last >= 0xB1 && last <= 0xBB;
  v.ms = gTlTl.totalMs();
  if (!v.lit) v.bad = v.buzz ? "BUZZES, LEDS STAY DARK" : "EVERY LED STAYS DARK";
  return v;
}

// BandShowOptions.flashes: four or more big jumps in brightness within one second (after tlCheck,
// which leaves the timeline in gTlTl).
static inline bool tlFlashes() {
  int sums[30], tops[30], peakSum = 0, peakTop = 0;
  for (uint8_t i = 0; i < 30; i++) {
    int s = 0, t = 0;
    for (uint8_t l = 0; l < 5; l++) {
      const mb::RGB8& x = gTlTl.main[i].leds[l];
      int v = x.r > x.g ? x.r : x.g;
      if (x.b > v) v = x.b;
      s += v;
      if (v > t) t = v;
    }
    sums[i] = s; tops[i] = t;
    if (s > peakSum) peakSum = s;
    if (t > peakTop) peakTop = t;
  }
  if (peakSum <= 0 || peakTop <= 0) return false;
  int jumps[30], nj = 0, at = 0;
  for (uint8_t i = 1; i < 30; i++) {
    at += gTlTl.main[i - 1].durationMs > 0 ? gTlTl.main[i - 1].durationMs : 0;
    const int ds = sums[i] > sums[i - 1] ? sums[i] - sums[i - 1] : sums[i - 1] - sums[i];
    const int dt = tops[i] > tops[i - 1] ? tops[i] - tops[i - 1] : tops[i - 1] - tops[i];
    if (ds * 2 > peakSum && dt * 2 > peakTop) jumps[nj++] = at;
  }
  for (int i = 0; i + 3 < nj; i++) if (jumps[i + 3] - jumps[i] <= 1000) return true;
  return false;
}

// ---- the show generator (BandShowGenerator.next, without knobs and RGB) ---------------------------
static inline uint32_t tlRand(uint32_t n) { return n <= 1 ? 0 : esp_random() % n; }

static inline bool tlFlashingBuiltIn(uint8_t id) {
  return id == 0x8C || id == 0x93 || id == 0x91 || id == 0x92 || id == 0x98 || id == 0x9D || id == 0x80;
}
static inline bool tlFlashingRecipe(uint8_t i) {
  const char* n = TL_RECIPES[i].name;
  return !strcmp(n, "STROBE") || !strcmp(n, "SLOW BLINK") || !strcmp(n, "FLICKER") || !strcmp(n, "RANDOM FLASHES") ||
         !strcmp(n, "RANDOM BRIGHTNESS") || !strcmp(n, "FLASH PATTERN");
}

// n colours from the palette (0x00..0x1C), different from one another.
static inline void tlColours(uint8_t n, uint8_t* out) {
  uint8_t got = 0, guard = 0;
  while (got < n && guard < 60) {
    guard++;
    const uint8_t c = (uint8_t)tlRand(0x1D);
    bool dup = false;
    for (uint8_t k = 0; k < got; k++) if (out[k] == c) dup = true;
    if (!dup || guard > 40) out[got++] = c;
  }
  while (got < n) out[got++] = 0;
}

struct TlShow { uint8_t len; uint8_t pkt[29]; char label[40]; int ms; };

static inline void tlLabelCodes(char* out, size_t cap, const char* name, const uint8_t* cols, uint8_t n) {
  int w = snprintf(out, cap, "%s", name);
  for (uint8_t k = 0; k < n && w > 0 && (size_t)w < cap; k++) w += snprintf(out + w, cap - w, " %02X", cols[k]);
}

static inline bool tlShowOne(bool noFlash, TlShow* s) {
  static const uint8_t layouts[6] = {TL_ALL, TL_RING, TL_RING, TL_FIVE, TL_FIVE, TL_FIVE};
  TlFields f;
  memset(&f, 0, sizeof(f));
  f.layout = layouts[tlRand(6)];
  const uint8_t nc = tlColourCount(f.layout);
  tlColours(nc ? nc : 1, f.col);
  f.delay = 0;
  f.hold = (uint8_t)tlRand(3);
  f.speed = (uint8_t)tlRand(4);
  f.fade = (uint8_t)tlRand(4);
  f.repeats = (uint8_t)(2 + tlRand(6));
  f.buzz = tlRand(5) == 0 ? (uint8_t)(1 + tlRand(11)) : 0;
  f.reach = TL_EVERYONE;
  f.guard = 1;
  f.motion = 0;
  const char* name = "STEADY";
  char sceneName[12];
  uint8_t pkt[48], n = 0;
  // Kinds by weight: steady 2, rotate/shuffle 3, built-in 5, recipe 4, scenes 3.
  uint32_t r = tlRand(17);
  if (r < 2) {
    n = tlCompose(f, pkt);
  } else if ((r -= 2) < 3) {
    f.motion = tlRand(2) == 0 ? 1 : 2;
    name = f.motion == 1 ? "COLOURS ROTATE" : "COLOURS SHUFFLE";
    n = tlCompose(f, pkt);
  } else if ((r -= 3) < 5) {
    uint8_t pool[TL_BUILTIN_N], pn = 0;
    for (uint8_t i = 0; i < TL_BUILTIN_N; i++) {
      const TlBuiltIn& b = TL_BUILTINS[i];
      if (!b.featured || !(b.colours || tlRand(3) == 0)) continue;
      if (noFlash && tlFlashingBuiltIn(b.id)) continue;
      pool[pn++] = i;
    }
    if (!pn) return false;
    const uint8_t i = pool[tlRand(pn)];
    f.motion = (uint8_t)(3 + TL_RECIPE_N + i);
    name = TL_BUILTINS[i].name;
    n = tlCompose(f, pkt);
  } else if ((r -= 5) < 4) {
    uint8_t pool[TL_RECIPE_SHOW_N], pn = 0;
    for (uint8_t i = 0; i < TL_RECIPE_SHOW_N; i++) if (!(noFlash && tlFlashingRecipe(i))) pool[pn++] = i;
    if (!pn) return false;
    const uint8_t i = pool[tlRand(pn)];
    f.motion = (uint8_t)(3 + i);
    name = TL_RECIPES[i].name;
    n = tlCompose(f, pkt);
  } else {
    // Two to four looks in turn (BandScenes): each a colour step and a wait; the last waits and
    // starts over. The band resumes from a 19-byte copy, so the scenes fit in 19 bytes.
    const uint8_t count = (uint8_t)(2 + tlRand(3));
    static const uint8_t holdsAll[7] = {2, 3, 4, 5, 6, 8, 10}, holdsCalm[4] = {5, 6, 8, 10};
    uint8_t body[48], bn = 2;
    tlTiming(f, body);
    for (uint8_t s = 0; s < count; s++) {
      const bool two = count <= 3 && tlRand(2) == 0;
      uint8_t c[2];
      tlColours(2, c);
      bn += tlColourStep(two ? TL_RING : TL_ALL, c, 2, body + bn);
      int h = noFlash ? holdsCalm[tlRand(4)] : holdsAll[tlRand(7)];
      const bool last = s == count - 1;
      if (last || h > 15) h = (h + 1) / 2 * 2 < 2 ? 2 : (h + 1) / 2 * 2;
      if (last) { body[bn++] = 0x45; body[bn++] = (uint8_t)(h / 2); }
      else if (h <= 15) body[bn++] = (uint8_t)(0xF0 | h);
      else { body[bn++] = 0x44; body[bn++] = (uint8_t)(h / 2); }
    }
    if (bn - 2 > 19) return false;
    body[bn++] = (uint8_t)(0xB0 | (f.buzz & 0x0F));
    n = tlPack(f.reach, f.guard, body, bn, pkt);
    snprintf(sceneName, sizeof(sceneName), "%u SCENES", (unsigned)count);
    name = sceneName;
  }
  const TlVerdict v = tlCheck(pkt, n);
  if (!v.plays || !v.lit) return false;
  if (noFlash && tlFlashes()) return false;
  s->len = n;
  memcpy(s->pkt, pkt, n);
  s->ms = v.ms;
  char nm[40];
  snprintf(nm, sizeof(nm), "%s", name);
  tlLabelCodes(s->label, sizeof(s->label), nm, f.col, nc);
  return true;
}

// The allowed colours, steady (BandShowGenerator.steady), for when luck runs out.
static inline void tlShowSteady(TlShow* s) {
  static const uint8_t layouts[3] = {TL_ALL, TL_RING, TL_FIVE};
  static const uint8_t fallback[] = {0x83, 0x01, 0xCC, 0x04, 0x00, 0x01, 0x00, 0x80, 0xE1, 0x00, 0xE9, 0x05, 0x00, 0x25, 0x0E, 0xFB, 0xB0};
  s->len = sizeof(fallback);
  memcpy(s->pkt, fallback, sizeof(fallback));
  snprintf(s->label, sizeof(s->label), "STEADY");
  s->ms = 0;
  for (uint8_t t = 0; t < 12; t++) {
    TlFields f;
    memset(&f, 0, sizeof(f));
    f.layout = layouts[tlRand(3)];
    tlColours(tlColourCount(f.layout), f.col);
    f.speed = (uint8_t)tlRand(4);
    f.fade = (uint8_t)(1 + tlRand(3));
    f.repeats = (uint8_t)(2 + tlRand(4));
    f.reach = TL_EVERYONE;
    f.guard = 1;
    uint8_t pkt[48];
    const uint8_t n = tlCompose(f, pkt);
    const TlVerdict v = tlCheck(pkt, n);
    if (n > 29) continue;
    s->len = n;
    memcpy(s->pkt, pkt, n);
    s->ms = v.ms;
    tlLabelCodes(s->label, sizeof(s->label), "STEADY", f.col, tlColourCount(f.layout));
    if (v.plays && v.lit) return;
  }
}

// A new effect the band plays and lights: up to 24 tries, then a starting look (or, with no
// flashing, steady colours). buzz false: the effect's buzz byte is set to B0.
static inline void tlShowNext(bool noFlash, bool buzz, TlShow* s) {
  bool made = false;
  for (uint8_t t = 0; t < 24 && !made; t++) made = tlShowOne(noFlash, s);
  if (!made && !noFlash) {
    TlFields f;
    const uint8_t i = (uint8_t)tlRand(TL_LOOK_N);
    tlApplyLook(i, &f);
    uint8_t pkt[48];
    const uint8_t n = tlCompose(f, pkt);
    const TlVerdict v = tlCheck(pkt, n);
    if (n <= 29) {
      s->len = n;
      memcpy(s->pkt, pkt, n);
      s->ms = v.ms;
      snprintf(s->label, sizeof(s->label), "%s", TL_LOOKS[i].name);
      made = true;
    }
  }
  if (!made) tlShowSteady(s);
  if (!buzz) {
    const uint8_t* body = nullptr;
    uint8_t bl = 0;
    if (bandE9Body(s->pkt, s->len, &body, &bl) && bl >= 3) {
      uint8_t* last = s->pkt + (body - s->pkt) + bl - 1;
      if (*last >= 0xB1 && *last <= 0xBB) *last = 0xB0;
    }
  }
}
