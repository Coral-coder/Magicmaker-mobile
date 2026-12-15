// tpager_display.h - the T-LoRa Pager's ST7796 panel as a 40 x 11 text console (MM_TPAGER).
//
// Init list, rotation table and offsets from LilyGoLib (LilyGo_LoRa_Pager.cpp st7796_init_list /
// rotation_config): the 222 x 480 panel is used landscape, 480 x 222, MADCTL 0xE8 (or 0x28 when
// flipped), y offset 49. Glyphs are the sketch's VFD 5x7 face (vfd_font_5x7.h) drawn at 2x in
// 11 x 19 cells; the text sits in a 440 x 209 window and the frame around it (20 px left and
// right, 6 px top, 7 px bottom) is the band's four corners (tpdCorners). Colours come from the
// theme (TPD_THEMES). Only rows that changed are sent, through one 480 x 20 line buffer (19 KB);
// no frame buffer, so PSRAM is not needed.
#pragma once

#include "tpager_hw.h"
#include "vfd_font_5x7.h"

#if MM_TPAGER

static const uint16_t TPD_W = 480, TPD_H = 222, TPD_YOFF = 49;
static const uint8_t TPD_CW = 11, TPD_CH = 19;
static const uint8_t TPD_COLS = 40, TPD_ROWS = 11;
static const uint16_t TPD_TX = 20, TPD_TY = 6;                       // text window origin
static const uint16_t TPD_TW = TPD_COLS * TPD_CW, TPD_TH = TPD_ROWS * TPD_CH;  // 440 x 209
static const uint32_t TPD_SPI_HZ = 40000000;

// Colour roles (attributes) of the text cells.
enum : uint8_t { TPC_NORMAL = 0, TPC_DIM, TPC_TITLE, TPC_SEL, TPC_GOOD, TPC_WARN, TPC_BAD, TPC_ACCENT, TPC_COUNT };

// Themes (RGB888). PAGER is this firmware's own original look. The STORY themes are the app's
// MMSkin palettes (ios/MagicMaker/Views/MMSkin.swift, Android MMSkin.kt): bg = navy, text, dim,
// accent (cyan), accentDim, second (amber), error. The VFD themes are the app's VFD base colours
// (VFDCore.swift): bg #000000, highlight = base, text and dim from the app's formula (AMBER is the
// app's spec palette), alarm #FF5028.
struct TpdTheme {
  const char* name;
  uint32_t bg, text, dim, accent, accentDim, second, error;
  bool vfd;
};
static const TpdTheme TPD_THEMES[] = {
    {"PAGER", 0x000000, 0, 0, 0, 0, 0, 0, false},  // colours: tpdLoadTheme's original table
    {"CLASSIC", 0x060D18, 0xE8F4FF, 0x7FA3C4, 0x5CE1E6, 0x2A8FA0, 0xFFB81C, 0xFF6B6B, false},
    {"ENCHANTED ROSE", 0x1C0810, 0xFFF3DF, 0xC9A58F, 0xE9C46A, 0xB8892C, 0xFF5A78, 0xFF7A6B, false},
    {"LAGOON", 0x04202B, 0xEAFFFB, 0x8FC9C9, 0x39D0C8, 0x1F8F8C, 0xFF8F7A, 0xFF6B6B, false},
    {"DESERT PALACE", 0x150F3A, 0xFFF6E0, 0xB9A8E0, 0xFFD166, 0xC29A3A, 0x35D0C0, 0xFF7A8A, false},
    {"MIDNIGHT BALL", 0x0B1433, 0xF2F8FF, 0x93A8D6, 0xBCDCFF, 0x7FA8E8, 0xFFE9A8, 0xFF8A9A, false},
    {"SAVANNA SUNRISE", 0x2A0F06, 0xFFF0D6, 0xD9A57A, 0xFFB347, 0xC97A2A, 0xFFE08A, 0xFF6B5A, false},
    {"ICE PALACE", 0x0D2A47, 0xFFFFFF, 0xA9CFE8, 0xE8F8FF, 0x8FD3FF, 0x6FD0FF, 0xFF8A9A, false},
    {"STORYBOOK", 0xF4EAD2, 0x2B1D10, 0x7A654A, 0xA32A2A, 0x7C1F1F, 0x8A5A00, 0xB3261E, false},
    {"VILLAIN'S LAIR", 0x0A0612, 0xF0E8FF, 0x9A86C0, 0x8DFF4A, 0x5FB52E, 0x8A4DFF, 0xFF5A7A, false},
    {"VFD AMBER", 0x000000, 0xFFE8C4, 0x966428, 0xFFB014, 0xFFB014, 0xFFB014, 0xFF5028, true},
    {"VFD GREEN", 0x000000, 0xCEFFDB, 0x309249, 0x3CFF6E, 0x3CFF6E, 0x3CFF6E, 0xFF5028, true},
    {"VFD CYAN", 0x000000, 0xCBF9FF, 0x298691, 0x30E8FF, 0x30E8FF, 0x30E8FF, 0xFF5028, true},
    {"VFD BLUE", 0x000000, 0xD2E7FF, 0x335D8D, 0x4CA0FF, 0x4CA0FF, 0x4CA0FF, 0xFF5028, true},
    {"VFD RED", 0x000000, 0xFFCFCB, 0x892921, 0xFF4030, 0xFF4030, 0xFF4030, 0xFF5028, true},
    {"VFD WHITE", 0x000000, 0xFBFBFB, 0x8E8E8E, 0xF0F0F0, 0xF0F0F0, 0xF0F0F0, 0xFF5028, true},
};
static const uint8_t TPD_THEME_N = sizeof(TPD_THEMES) / sizeof(TPD_THEMES[0]);

static inline uint16_t tpd565(uint32_t c) {
  return (uint16_t)(((c >> 8) & 0xF800) | ((c >> 5) & 0x07E0) | ((c >> 3) & 0x001F));
}
static inline uint16_t tpd565(uint8_t r, uint8_t g, uint8_t b) {
  return (uint16_t)(((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3));
}

static uint16_t TPD_FG[TPC_COUNT], TPD_BG[TPC_COUNT];
static uint16_t gTpdBg = 0x0000;          // the theme's background (screen, frame at rest)
static uint16_t gTpdAccent = 0xFD20, gTpdAccentDim = 0x4DDF, gTpdTextC = 0xFE60, gTpdDimC = 0x8B20;
static uint8_t gTpdTheme = 0;
static bool gTpdDots = false;           // VFD dot look (set by the theme)

// Fills the attribute colours from a theme. PAGER keeps the original table exactly.
static void tpdLoadTheme(uint8_t i) {
  if (i >= TPD_THEME_N) i = 0;
  gTpdTheme = i;
  const TpdTheme& t = TPD_THEMES[i];
  gTpdDots = t.vfd;
  if (i == 0) {
    static const uint16_t FG0[TPC_COUNT] = {0xFE60, 0x8B20, 0x0000, 0x0000, 0x07E8, 0xFD20, 0xF8A2, 0x4DDF};
    static const uint16_t BG0[TPC_COUNT] = {0x0000, 0x0000, 0xFD20, 0xFE60, 0x0000, 0x0000, 0x0000, 0x0000};
    memcpy(TPD_FG, FG0, sizeof(FG0));
    memcpy(TPD_BG, BG0, sizeof(BG0));
  } else {
    const uint16_t bg = tpd565(t.bg);
    for (uint8_t a = 0; a < TPC_COUNT; a++) TPD_BG[a] = bg;
    TPD_FG[TPC_NORMAL] = tpd565(t.text);
    TPD_FG[TPC_DIM] = tpd565(t.dim);
    TPD_FG[TPC_TITLE] = bg;               TPD_BG[TPC_TITLE] = tpd565(t.accent);
    TPD_FG[TPC_SEL] = bg;                 TPD_BG[TPC_SEL] = tpd565(t.vfd ? t.text : t.second);
    TPD_FG[TPC_GOOD] = tpd565(t.accent);
    TPD_FG[TPC_WARN] = tpd565(t.second);
    TPD_FG[TPC_BAD] = tpd565(t.error);
    TPD_FG[TPC_ACCENT] = tpd565(t.accentDim);
  }
  gTpdBg = TPD_BG[TPC_NORMAL];
  if (i == 0) {
    gTpdAccent = 0xFD20; gTpdAccentDim = 0x4DDF; gTpdTextC = 0xFE60; gTpdDimC = 0x8B20;
  } else {
    gTpdAccent = tpd565(t.accent);
    gTpdAccentDim = tpd565(t.accentDim);
    gTpdTextC = tpd565(t.text);
    gTpdDimC = tpd565(t.dim);
  }
}

static char gTpdText[TPD_ROWS][TPD_COLS];
static uint8_t gTpdAttr[TPD_ROWS][TPD_COLS];
// A small picture over the end of a row: TPD_MINI_N text cells, each one moment of a pattern, drawn
// as five stripes (the band's LEDs). The library puts one on each line. tpdLine() takes it off.
static const uint8_t TPD_MINI_N = 10;
struct TpdMini {
  bool     on;
  uint8_t  mode;                     // 0 = filmstrip (cells x stripes); 1 = band face (5 LEDs in c[0])
  uint8_t  col;                      // first text column
  uint16_t c[TPD_MINI_N][5];         // RGB565 per cell and stripe; 0 = the row's background
};
static TpdMini gTpdMini[TPD_ROWS];
static uint32_t gTpdRowSig[TPD_ROWS];  // what each row on the panel shows (hash), 0 = unknown
static uint32_t gTpdRowSigB[TPD_ROWS]; // the same without the mini picture (only the mini changed:
                                       // just its cells are sent)
static uint16_t* gTpdLine = nullptr;   // 480 x 20 pixels, big-endian RGB565
static bool gTpdOk = false;
static bool gTpdAwake = false;
static bool gTpdFlip = false;
static bool gTpdHold = false;           // the boot image is up: tpdFlush() waits (boot image below)
static void tpdBootRows(uint16_t y0, uint16_t y1);

static void tpdCmd(uint8_t cmd, const uint8_t* data, uint8_t n) {
  SPI.beginTransaction(SPISettings(TPD_SPI_HZ, MSBFIRST, SPI_MODE0));
  digitalWrite(TP_DISP_CS, LOW);
  digitalWrite(TP_DISP_DC, LOW);
  SPI.write(cmd);
  digitalWrite(TP_DISP_DC, HIGH);
  for (uint8_t i = 0; i < n; i++) SPI.write(data[i]);
  digitalWrite(TP_DISP_CS, HIGH);
  SPI.endTransaction();
}

static void tpdMadctl() {
  const uint8_t m = gTpdFlip ? 0x28 : 0xE8;
  tpdCmd(0x36, &m, 1);
}

static void tpdInvalidate() {
  for (uint8_t r = 0; r < TPD_ROWS; r++) gTpdRowSig[r] = gTpdRowSigB[r] = 0;
}

static void tpdClear() {
  memset(gTpdText, ' ', sizeof(gTpdText));
  memset(gTpdAttr, TPC_NORMAL, sizeof(gTpdAttr));
  memset(gTpdMini, 0, sizeof(gTpdMini));
}

// Fill a rectangle of the panel (screen coordinates, 480 x 222) with one colour.
static void tpdFillRect(uint16_t x0, uint16_t y0, uint16_t w, uint16_t h, uint16_t color) {
  if (!gTpdLine || !w || !h) return;
  const uint16_t be = (uint16_t)((color >> 8) | (color << 8));
  const uint32_t per = (uint32_t)w * TPD_CH;
  for (uint32_t i = 0; i < per; i++) gTpdLine[i] = be;
  while (h > 0) {
    const uint16_t n = h > TPD_CH ? TPD_CH : h;
    const uint16_t xe = (uint16_t)(x0 + w - 1);
    const uint16_t ys = (uint16_t)(y0 + TPD_YOFF), ye = (uint16_t)(y0 + TPD_YOFF + n - 1);
    const uint8_t ca[4] = {(uint8_t)(x0 >> 8), (uint8_t)x0, (uint8_t)(xe >> 8), (uint8_t)xe};
    const uint8_t ra[4] = {(uint8_t)(ys >> 8), (uint8_t)ys, (uint8_t)(ye >> 8), (uint8_t)ye};
    tpdCmd(0x2A, ca, 4);
    tpdCmd(0x2B, ra, 4);
    SPI.beginTransaction(SPISettings(TPD_SPI_HZ, MSBFIRST, SPI_MODE0));
    digitalWrite(TP_DISP_CS, LOW);
    digitalWrite(TP_DISP_DC, LOW);
    SPI.write(0x2C);
    digitalWrite(TP_DISP_DC, HIGH);
    SPI.writeBytes((const uint8_t*)gTpdLine, (uint32_t)w * n * 2);
    digitalWrite(TP_DISP_CS, HIGH);
    SPI.endTransaction();
    y0 += n;
    h -= n;
  }
}
static void tpdFillBand(uint16_t y0, uint16_t h, uint16_t color) { tpdFillRect(0, y0, TPD_W, h, color); }

// The frame around the text: the band's four corners. c[0..3] = top-right, bottom-right,
// bottom-left, top-left (the band's LED1..LED4, clockwise from top-right). Each corner is an L:
// half the top or bottom strip plus half the side strip. Only corners whose colour changed are sent.
static uint16_t gTpdCorner[4] = {0, 0, 0, 0};
static bool gTpdCornerOk = false;
static void tpdCorners(const uint16_t c[4], bool force = false) {
  if (!gTpdLine) return;
  const uint16_t hw = TPD_W / 2, sideTop = TPD_TY, sideH = TPD_TH, sh2 = sideH / 2;
  const uint16_t botY = TPD_TY + TPD_TH, botH = TPD_H - botY, rx = TPD_TX + TPD_TW;
  for (uint8_t i = 0; i < 4; i++) {
    if (!force && gTpdCornerOk && gTpdCorner[i] == c[i]) continue;
    gTpdCorner[i] = c[i];
    switch (i) {
      case 0: tpdFillRect(hw, 0, hw, TPD_TY, c[i]); tpdFillRect(rx, sideTop, TPD_W - rx, sh2, c[i]); break;
      case 1: tpdFillRect(hw, botY, hw, botH, c[i]); tpdFillRect(rx, sideTop + sh2, TPD_W - rx, sideH - sh2, c[i]); break;
      case 2: tpdFillRect(0, botY, hw, botH, c[i]); tpdFillRect(0, sideTop + sh2, TPD_TX, sideH - sh2, c[i]); break;
      default: tpdFillRect(0, 0, hw, TPD_TY, c[i]); tpdFillRect(0, sideTop, TPD_TX, sh2, c[i]); break;
    }
  }
  gTpdCornerOk = true;
}
static void tpdCornersRest(bool force = false) {
  const uint16_t c[4] = {gTpdBg, gTpdBg, gTpdBg, gTpdBg};
  tpdCorners(c, force);
}

static bool tpdBegin(bool flip) {
  gTpdFlip = flip;
  if (!gTpdLine) gTpdLine = (uint16_t*)malloc((size_t)TPD_W * TPD_CH * 2);
  if (!gTpdLine) return false;
  static const uint8_t f0a[] = {0xC3}, f0b[] = {0x96}, c36[] = {0x48}, c3a[] = {0x55}, cb4[] = {0x01},
                       cb6[] = {0x80, 0x02, 0x3B}, ce8[] = {0x40, 0x8A, 0x00, 0x00, 0x29, 0x19, 0xA5, 0x33},
                       cc1[] = {0x06}, cc2[] = {0xA7}, cc5[] = {0x18},
                       ce0[] = {0xF0, 0x09, 0x0b, 0x06, 0x04, 0x15, 0x2F, 0x54, 0x42, 0x3C, 0x17, 0x14, 0x18, 0x1B},
                       ce1[] = {0xE0, 0x09, 0x0b, 0x06, 0x04, 0x03, 0x2B, 0x43, 0x42, 0x3B, 0x16, 0x14, 0x17, 0x1B},
                       f0c[] = {0x3c}, f0d[] = {0x69};
  tpdCmd(0x01, nullptr, 0); delay(120);
  tpdCmd(0x11, nullptr, 0); delay(120);
  tpdCmd(0xF0, f0a, 1);
  tpdCmd(0xF0, f0a, 1);
  tpdCmd(0xF0, f0b, 1);
  tpdCmd(0x36, c36, 1);
  tpdCmd(0x3A, c3a, 1);
  tpdCmd(0xB4, cb4, 1);
  tpdCmd(0xB6, cb6, 3);
  tpdCmd(0xE8, ce8, 8);
  tpdCmd(0xC1, cc1, 1);
  tpdCmd(0xC2, cc2, 1);
  tpdCmd(0xC5, cc5, 1); delay(120);
  tpdCmd(0xE0, ce0, 14);
  tpdCmd(0xE1, ce1, 14); delay(120);
  tpdCmd(0xF0, f0c, 1);
  tpdCmd(0xF0, f0d, 1); delay(120);
  tpdCmd(0x21, nullptr, 0);  // inversion on (the panel's own polarity)
  tpdMadctl();
  tpdFillBand(0, TPD_H, gTpdBg);
  gTpdCornerOk = false;
  tpdCmd(0x29, nullptr, 0);
  tpdClear();
  tpdInvalidate();
  gTpdOk = true;
  gTpdAwake = true;
  return true;
}

static void tpdSetFlip(bool flip) {
  if (flip == gTpdFlip) return;
  gTpdFlip = flip;
  if (!gTpdOk) return;
  tpdMadctl();
  if (gTpdHold) tpdBootRows(0, TPD_H);
  else tpdFillBand(0, TPD_H, gTpdBg);
  gTpdCornerOk = false;
  tpdInvalidate();
}

// A new theme: colours, the whole panel repainted at the next flush.
static void tpdSetTheme(uint8_t i) {
  tpdLoadTheme(i);
  if (!gTpdOk) return;
  if (gTpdAwake) {
    if (gTpdHold) tpdBootRows(0, TPD_H);
    else tpdFillBand(0, TPD_H, gTpdBg);
  }
  gTpdCornerOk = false;
  tpdInvalidate();
}

static void tpdSleep() {
  if (!gTpdOk || !gTpdAwake) return;
  tpdCmd(0x28, nullptr, 0);
  tpdCmd(0x10, nullptr, 0);
  gTpdAwake = false;
}
static void tpdWake() {
  if (!gTpdOk || gTpdAwake) return;
  tpdCmd(0x11, nullptr, 0);
  delay(120);
  tpdCmd(0x29, nullptr, 0);
  gTpdAwake = true;
  tpdInvalidate();
}

// ---- boot image --------------------------------------------------------------------------------
// The app's icon art cropped to fill the whole screen (tpager_boot_image.h, made by
// tools/make_pager_boot_image.py), with a big "MAGIC MAKER" over it in the theme's accent (a
// shadow in its second accent and a black outline, so it reads on any part of the picture), the
// version in the top-right corner and a start-up bar along the bottom. It stays up while setup()
// runs (gTpdHold: text flushes wait) and goes at tpdBootEnd().
#include "tpager_boot_image.h"

static const char* gTpdBootVer = "";
static const char* gTpdLoadTitle = "MAGIC MAKER";  // the big words over the picture
static uint8_t gTpdBootPct = 0;         // the bar, 0..100
static const uint8_t TPD_BOOT_K = 5;    // title scale (30 px per character)
static const uint16_t TPD_BOOT_TY = 158, TPD_BOOT_BAR = 5;

static void tpdSendRect(uint16_t x0, uint16_t y0, uint16_t w, uint16_t h) {
  const uint16_t xe = (uint16_t)(x0 + w - 1), ys = (uint16_t)(y0 + TPD_YOFF), ye = (uint16_t)(ys + h - 1);
  const uint8_t ca[4] = {(uint8_t)(x0 >> 8), (uint8_t)x0, (uint8_t)(xe >> 8), (uint8_t)xe};
  const uint8_t ra[4] = {(uint8_t)(ys >> 8), (uint8_t)ys, (uint8_t)(ye >> 8), (uint8_t)ye};
  tpdCmd(0x2A, ca, 4);
  tpdCmd(0x2B, ra, 4);
  SPI.beginTransaction(SPISettings(TPD_SPI_HZ, MSBFIRST, SPI_MODE0));
  digitalWrite(TP_DISP_CS, LOW);
  digitalWrite(TP_DISP_DC, LOW);
  SPI.write(0x2C);
  digitalWrite(TP_DISP_DC, HIGH);
  SPI.writeBytes((const uint8_t*)gTpdLine, (uint32_t)w * h * 2);
  digitalWrite(TP_DISP_CS, HIGH);
  SPI.endTransaction();
}

static bool tpdGlyphOn(char ch, int gx, int gy) {
  if (gx < 0 || gx >= 5 || gy < 0 || gy >= VFD5X7_H) return false;
  const uint8_t c = (uint8_t)ch;
  const int gi = (c >= VFD5X7_FIRST && c <= VFD5X7_LAST) ? c - VFD5X7_FIRST : VFD5X7_FALLBACK;
  return (pgm_read_byte(&VFD5X7_GLYPHS[gi][gy]) >> gx) & 1;
}

// A pixel of text at scale k whose top-left is (0, 0).
static bool tpdTextOn(const char* s, int n, uint8_t k, int px, int py) {
  if (px < 0 || py < 0) return false;
  const int ci = px / (6 * k);
  if (ci >= n) return false;
  return tpdGlyphOn(s[ci], (px % (6 * k)) / k, py / k);
}

// What text placed at (tx, ty) puts on pixel (x, y): 0 nothing, 1 outline, 2 shadow, 3 the letter.
static uint8_t tpdTextHit(const char* s, int n, int tx, int ty, uint8_t k, uint8_t off, uint8_t o, int x, int y) {
  const int px = x - tx, py = y - ty;
  const int w = n * 6 * k + off, h = VFD5X7_H * k + off;
  if (px < -o || py < -o || px >= w + o || py >= h + o) return 0;
  if (tpdTextOn(s, n, k, px, py)) return 3;
  if (off && tpdTextOn(s, n, k, px - off, py - off)) return 2;
  for (int dy = -o; dy <= o; dy++)
    for (int dx = -o; dx <= o; dx++)
      if (tpdTextOn(s, n, k, px + dx, py + dy) || (off && tpdTextOn(s, n, k, px + dx - off, py + dy - off))) return 1;
  return 0;
}

static inline uint16_t tpdSwap(uint16_t c) { return (uint16_t)((c >> 8) | (c << 8)); }

// Rows y0..y1-1 of the boot image, with what sits over them, sent to the panel.
static void tpdBootRows(uint16_t y0, uint16_t y1) {
  if (!gTpdOk || !gTpdLine || !gTpdAwake) return;
  const char* kTitle = gTpdLoadTitle;
  const int tn = (int)strlen(kTitle);
  const int tx = (TPD_W - (tn * 6 * TPD_BOOT_K - TPD_BOOT_K)) / 2;
  const int vn = (int)strlen(gTpdBootVer), vx = TPD_W - vn * 12 - 8, vy = 6;
  const uint16_t fill = tpdSwap(gTpdAccent), shade = tpdSwap(gTpdAccentDim), ink = tpdSwap(gTpdTextC);
  const uint16_t black = 0x0000, track = tpdSwap(0x2104);
  const uint16_t barY = (uint16_t)(TPD_H - TPD_BOOT_BAR);
  const int barX = (int)((uint32_t)TPD_W * gTpdBootPct / 100);
  for (uint16_t ys = y0; ys < y1; ys += TPD_CH) {
    const uint16_t hh = (uint16_t)((y1 - ys) < TPD_CH ? (y1 - ys) : TPD_CH);
    for (uint16_t r = 0; r < hh; r++) {
      const uint16_t y = (uint16_t)(ys + r);
      uint16_t* line = gTpdLine + (uint32_t)r * TPD_W;
      const uint16_t* src = TP_BOOT_IMG + (uint32_t)y * TP_BOOT_IMG_W;
      for (uint16_t x = 0; x < TPD_W; x++) line[x] = pgm_read_word(&src[x]);
      if (y >= barY) {  // the start-up bar
        for (uint16_t x = 0; x < TPD_W; x++) line[x] = (y == barY) ? black : ((int)x < barX ? fill : track);
        continue;
      }
      if (y + 4 >= TPD_BOOT_TY && y < TPD_BOOT_TY + VFD5X7_H * TPD_BOOT_K + 6) {
        for (uint16_t x = 0; x < TPD_W; x++) {
          const uint8_t h = tpdTextHit(kTitle, tn, tx, TPD_BOOT_TY, TPD_BOOT_K, 3, 2, x, y);
          if (h) line[x] = h == 3 ? fill : (h == 2 ? shade : black);
        }
      }
      if (vn && y + 2 >= vy && y < vy + VFD5X7_H * 2 + 2) {
        for (uint16_t x = (uint16_t)(vx > 2 ? vx - 2 : 0); x < TPD_W; x++) {
          const uint8_t h = tpdTextHit(gTpdBootVer, vn, vx, vy, 2, 0, 1, x, y);
          if (h) line[x] = h == 3 ? ink : black;
        }
      }
    }
    tpdSendRect(0, ys, TPD_W, hh);
  }
}

// Start-up's loading screen (the loader below).
static void tpdLoadStart(const char* title, const char* corner);
static void tpdLoadProgress(uint8_t pct);
static void tpdLoadEnd();
static void tpdBootImage(const char* ver) { tpdLoadStart("MAGIC MAKER", ver); }
static void tpdBootBar(uint8_t pct) { tpdLoadProgress(pct); }
static void tpdBootEnd() { tpdLoadEnd(); }

// ---- loading screen: the boot picture with a wand of stars sweeping across it -------------------
// tpdLoadStart(title, corner) puts it up (text flushes held), tpdLoadProgress(pct) moves the bar,
// tpdLoadTick(now) animates (call it often; it draws at most every TPD_LOAD_FRAME_MS) and
// tpdLoadEnd() takes it down. Start-up uses it through tpdBootImage/Bar/End; anything slow later
// (loading from SD) can put it up the same way with its own title.
static const uint8_t TPD_STAR_N = 40, TPD_STAR_R = 4;  // stars in flight; sprite radius (9 x 9 px)
static const uint32_t TPD_LOAD_FRAME_MS = 30, TPD_SWEEP_MS = 2200;
struct TpdStar { float x, y, vx, vy; uint32_t born; uint16_t life; uint8_t kind; bool on; };
static TpdStar gTpdStar[TPD_STAR_N];
struct TpdSprite { int16_t x, y; uint8_t size; uint16_t c; };
static TpdSprite gTpdSpr[TPD_STAR_N + 1], gTpdSprOld[TPD_STAR_N + 1];
static uint8_t gTpdSprN = 0, gTpdSprOldN = 0;
static uint32_t gTpdLoadAt = 0, gTpdLoadDrawAt = 0, gTpdRand = 0x2545F491u;

static uint32_t tpdRand() { gTpdRand ^= gTpdRand << 13; gTpdRand ^= gTpdRand >> 17; gTpdRand ^= gTpdRand << 5; return gTpdRand; }
static float tpdRandF(float a, float b) { return a + (b - a) * (float)(tpdRand() & 0xFFFF) / 65535.0f; }

// The loading screen's own pixel (picture, title, corner text, bar) at (x, y), big-endian.
static uint16_t tpdLoadPixel(int x, int y) {
  if (x < 0 || y < 0 || x >= TPD_W || y >= TPD_H) return 0;
  const uint16_t barY = (uint16_t)(TPD_H - TPD_BOOT_BAR);
  if (y >= barY) {
    const int barX = (int)((uint32_t)TPD_W * gTpdBootPct / 100);
    return y == barY ? 0x0000 : (x < barX ? tpdSwap(gTpdAccent) : tpdSwap(0x2104));
  }
  uint16_t px = pgm_read_word(&TP_BOOT_IMG[(uint32_t)y * TP_BOOT_IMG_W + x]);
  const int tn = (int)strlen(gTpdLoadTitle);
  const int tx = (TPD_W - (tn * 6 * TPD_BOOT_K - TPD_BOOT_K)) / 2;
  if (y + 4 >= TPD_BOOT_TY && y < TPD_BOOT_TY + VFD5X7_H * TPD_BOOT_K + 6) {
    const uint8_t h = tpdTextHit(gTpdLoadTitle, tn, tx, TPD_BOOT_TY, TPD_BOOT_K, 3, 2, x, y);
    if (h) px = h == 3 ? tpdSwap(gTpdAccent) : (h == 2 ? tpdSwap(gTpdAccentDim) : 0x0000);
  }
  const int vn = (int)strlen(gTpdBootVer), vx = TPD_W - vn * 12 - 8, vy = 6;
  if (vn && y + 2 >= vy && y < vy + VFD5X7_H * 2 + 2 && x + 2 >= vx) {
    const uint8_t h = tpdTextHit(gTpdBootVer, vn, vx, vy, 2, 0, 1, x, y);
    if (h) px = h == 3 ? tpdSwap(gTpdTextC) : 0x0000;
  }
  return px;
}

// a over b (both normal RGB565), alpha 0..256.
static uint16_t tpdMix(uint16_t a, uint16_t b, uint16_t al) {
  const uint16_t ia = (uint16_t)(256 - al);
  const uint16_t r = (uint16_t)((((a >> 11) & 31) * al + ((b >> 11) & 31) * ia) >> 8);
  const uint16_t g = (uint16_t)((((a >> 5) & 63) * al + ((b >> 5) & 63) * ia) >> 8);
  const uint16_t bl = (uint16_t)(((a & 31) * al + (b & 31) * ia) >> 8);
  return (uint16_t)(r << 11 | g << 5 | bl);
}

// A star sprite's light at offset (dx, dy) from its centre: 0..256.
static uint16_t tpdStarAlpha(const TpdSprite& s, int dx, int dy) {
  const int ax = dx < 0 ? -dx : dx, ay = dy < 0 ? -dy : dy;
  if (ax == 0 && ay == 0) return 256;
  if (ay == 0 || ax == 0) {  // the four long arms
    const int k = ax + ay;
    return k <= s.size ? (uint16_t)(256 - 256 * k / (s.size + 1)) : 0;
  }
  if (ax == 1 && ay == 1 && s.size >= 2) return s.size >= 4 ? 200 : 110;  // the short diagonals
  if (ax == 2 && ay == 2 && s.size >= 4) return 60;
  return 0;
}

// One 9 x 9 cell around (cx, cy): the screen under it plus every new star that touches it.
static void tpdLoadCell(int cx, int cy) {
  const int R = TPD_STAR_R, W = 2 * R + 1;
  int x0 = cx - R, y0 = cy - R;
  if (x0 < 0) x0 = 0;
  if (y0 < 0) y0 = 0;
  if (x0 > TPD_W - W) x0 = TPD_W - W;
  if (y0 > TPD_H - W) y0 = TPD_H - W;
  uint8_t hit[TPD_STAR_N + 1], hn = 0;
  for (uint8_t i = 0; i < gTpdSprN; i++) {
    const TpdSprite& s = gTpdSpr[i];
    if (s.x + R >= x0 && s.x - R < x0 + W && s.y + R >= y0 && s.y - R < y0 + W) hit[hn++] = i;
  }
  for (int y = 0; y < W; y++)
    for (int x = 0; x < W; x++) {
      uint16_t px = tpdLoadPixel(x0 + x, y0 + y);
      for (uint8_t h = 0; h < hn; h++) {
        const TpdSprite& s = gTpdSpr[hit[h]];
        const uint16_t al = tpdStarAlpha(s, x0 + x - s.x, y0 + y - s.y);
        if (al) px = tpdSwap(tpdMix(s.c, tpdSwap(px), al));
      }
      gTpdLine[y * W + x] = px;
    }
  tpdSendRect((uint16_t)x0, (uint16_t)y0, (uint16_t)W, (uint16_t)W);
}

static void tpdLoadStart(const char* title, const char* corner) {
  if (!gTpdOk || !gTpdLine) return;
  gTpdLoadTitle = title && *title ? title : "MAGIC MAKER";
  gTpdBootVer = corner ? corner : "";
  gTpdBootPct = 0;
  gTpdHold = true;
  gTpdCornerOk = false;
  memset(gTpdStar, 0, sizeof(gTpdStar));
  gTpdSprN = gTpdSprOldN = 0;
  gTpdLoadAt = millis();
  gTpdLoadDrawAt = 0;
  gTpdRand ^= gTpdLoadAt * 2654435761u;
  if (!gTpdRand) gTpdRand = 0x2545F491u;
  tpdBootRows(0, TPD_H);
}

static void tpdLoadProgress(uint8_t pct) {
  if (!gTpdHold) return;
  if (pct > 100) pct = 100;
  if (pct == gTpdBootPct) return;
  gTpdBootPct = pct;
  tpdBootRows((uint16_t)(TPD_H - TPD_BOOT_BAR), TPD_H);
}

// The wand: a bright star on a wave left to right every TPD_SWEEP_MS, dropping sparkles that
// drift down, twinkle and fade.
static void tpdLoadTick(uint32_t now) {
  if (!gTpdHold || !gTpdOk || !gTpdAwake || !gTpdLine) return;
  if (gTpdLoadDrawAt && now - gTpdLoadDrawAt < TPD_LOAD_FRAME_MS) return;
  const float dt = gTpdLoadDrawAt ? (float)(now - gTpdLoadDrawAt) / TPD_LOAD_FRAME_MS : 1.0f;
  gTpdLoadDrawAt = now;
  const uint32_t t = now - gTpdLoadAt;
  const uint32_t sweep = t / TPD_SWEEP_MS;
  const float u = (float)(t % TPD_SWEEP_MS) / TPD_SWEEP_MS;  // 0..1 across
  const float hx = -20.0f + u * (TPD_W + 40);
  const float wave = (sweep & 1) ? -1.0f : 1.0f;
  const float hy = 80.0f + wave * 42.0f * sinf(u * 2.0f * 3.14159265f) - 18.0f * sinf(u * 3.14159265f);
  // sparkles from the wand
  for (uint8_t n = 0; n < 2; n++) {
    for (uint8_t i = 0; i < TPD_STAR_N; i++) {
      TpdStar& s = gTpdStar[i];
      if (s.on) continue;
      s.on = true;
      s.x = hx + tpdRandF(-6, 6);
      s.y = hy + tpdRandF(-6, 6);
      s.vx = tpdRandF(-0.6f, 0.2f);
      s.vy = tpdRandF(0.1f, 0.9f);
      s.born = now;
      s.life = (uint16_t)(450 + (tpdRand() % 650));
      s.kind = (uint8_t)(tpdRand() % 3);
      break;
    }
  }
  // this frame's sprites
  memcpy(gTpdSprOld, gTpdSpr, sizeof(gTpdSpr));
  gTpdSprOldN = gTpdSprN;
  gTpdSprN = 0;
  static const uint16_t kTint[3] = {0xFFFF, 0xFF33, 0xC67F};  // white, pale gold, pale blue
  for (uint8_t i = 0; i < TPD_STAR_N; i++) {
    TpdStar& s = gTpdStar[i];
    if (!s.on) continue;
    const uint32_t age = now - s.born;
    if (age >= s.life) { s.on = false; continue; }
    s.x += s.vx * dt;
    s.y += s.vy * dt;
    s.vy += 0.02f * dt;
    const float k = (float)age / s.life;                 // 0..1
    int size = (int)(3.4f * sinf(k * 3.14159265f));      // grows then shrinks
    if ((tpdRand() & 7) == 0) size += 1;                 // twinkle
    if (size < 1) continue;
    if (size > 3) size = 3;
    TpdSprite& p = gTpdSpr[gTpdSprN++];
    p.x = (int16_t)s.x;
    p.y = (int16_t)s.y;
    p.size = (uint8_t)size;
    p.c = kTint[s.kind];
  }
  if (hx > -TPD_STAR_R && hx < TPD_W + TPD_STAR_R) {
    TpdSprite& p = gTpdSpr[gTpdSprN++];
    p.x = (int16_t)hx;
    p.y = (int16_t)hy;
    p.size = (uint8_t)((t / 90) % 3 == 0 ? 4 : 3);
    p.c = 0xFFFF;
  }
  // put back where stars were, then draw where they are
  for (uint8_t i = 0; i < gTpdSprOldN; i++) {
    const TpdSprite& o = gTpdSprOld[i];
    bool same = false;
    for (uint8_t j = 0; j < gTpdSprN && !same; j++) same = gTpdSpr[j].x == o.x && gTpdSpr[j].y == o.y;
    if (!same) tpdLoadCell(o.x, o.y);
  }
  for (uint8_t i = 0; i < gTpdSprN; i++) tpdLoadCell(gTpdSpr[i].x, gTpdSpr[i].y);
}

static void tpdLoadEnd() {
  if (!gTpdHold) return;
  gTpdHold = false;
  gTpdSprN = gTpdSprOldN = 0;
  if (gTpdOk && gTpdAwake) tpdFillBand(0, TPD_H, gTpdBg);
  gTpdCornerOk = false;
  tpdInvalidate();
}

// ---- text ------------------------------------------------------------------------------------
static void tpdPut(uint8_t row, uint8_t col, const char* s, uint8_t attr = TPC_NORMAL) {
  if (row >= TPD_ROWS) return;
  for (; *s && col < TPD_COLS; s++, col++) {
    gTpdText[row][col] = *s;
    gTpdAttr[row][col] = attr;
  }
}
// A whole row: text padded with spaces to the width.
static void tpdLine(uint8_t row, const char* s, uint8_t attr = TPC_NORMAL) {
  if (row >= TPD_ROWS) return;
  uint8_t col = 0;
  for (; s && *s && col < TPD_COLS; s++, col++) gTpdText[row][col] = *s;
  for (; col < TPD_COLS; col++) gTpdText[row][col] = ' ';
  memset(gTpdAttr[row], attr, TPD_COLS);
  gTpdMini[row].on = false;
}
// Puts a mini picture on a row from text column col (TPD_MINI_N cells; the text under it is hidden).
static void tpdMini(uint8_t row, uint8_t col, const uint16_t c[TPD_MINI_N][5]) {
  if (row >= TPD_ROWS || col + TPD_MINI_N > TPD_COLS) return;
  gTpdMini[row].on = true;
  gTpdMini[row].mode = 0;
  gTpdMini[row].col = col;
  memcpy(gTpdMini[row].c, c, sizeof(gTpdMini[row].c));
}
// A band-face mini over a row's end: the five LEDs in their real band positions (one frame), for the
// animated preview. leds[]: 0=top-left, 1=top-right, 2=centre, 3=bottom-right, 4=bottom-left; 0 = off.
static void tpdMiniBand(uint8_t row, uint8_t col, const uint16_t leds[5]) {
  if (row >= TPD_ROWS || col + TPD_MINI_N > TPD_COLS) return;
  gTpdMini[row].on = true;
  gTpdMini[row].mode = 1;
  gTpdMini[row].col = col;
  memset(gTpdMini[row].c, 0, sizeof(gTpdMini[row].c));
  for (uint8_t s = 0; s < 5; s++) gTpdMini[row].c[0][s] = leds[s];
}
static void tpdLinef(uint8_t row, uint8_t attr, const char* fmt, ...) {
  char buf[TPD_COLS + 1];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  tpdLine(row, buf, attr);
}
// Right-aligned text on a row, keeping the row's attribute for those cells.
static void tpdRight(uint8_t row, const char* s, uint8_t attr) {
  const size_t n = strlen(s);
  if (row >= TPD_ROWS || n > TPD_COLS) return;
  tpdPut(row, (uint8_t)(TPD_COLS - n), s, attr);
}

// The band's centre LED: an oval in the middle of the screen, under the text, its edge fading
// into the background (a vignette). Size (TPD_OVAL_SIZES) and edge softness are settings. Cells
// with the theme's own background show it; the title bar and the highlighted line stay on top.
// Text over it is drawn black or white, whichever reads on that colour. 0 = no oval.
struct TpdOvalSize { uint16_t w, h; };
static const TpdOvalSize TPD_OVAL_SIZES[] = {{96, 74}, {124, 100}, {156, 128}, {196, 156}, {240, 190}};
static const uint8_t TPD_OVAL_SIZE_N = sizeof(TPD_OVAL_SIZES) / sizeof(TPD_OVAL_SIZES[0]);
static const uint8_t TPD_OVAL_SOFT_N = 5;  // 0 hard edge .. 4 soft glow
static uint16_t gTpdBW = 124, gTpdBH = 100;     // px
static uint16_t gTpdBX0 = 0, gTpdBX1 = 0, gTpdBY0 = 0, gTpdBY1 = 0;  // text-window coordinates
static uint8_t* gTpdBA = nullptr;               // gTpdBW x gTpdBH coverage 0..255 (the oval's alpha)
static uint16_t gTpdBox = 0;

// Sets the oval's size and edge (0..TPD_OVAL_SIZE_N-1, 0..TPD_OVAL_SOFT_N-1) and builds its alpha.
static void tpdOvalShape(uint8_t size, uint8_t soft) {
  if (size >= TPD_OVAL_SIZE_N) size = 1;
  if (soft >= TPD_OVAL_SOFT_N) soft = 2;
  gTpdBW = TPD_OVAL_SIZES[size].w;
  gTpdBH = TPD_OVAL_SIZES[size].h;
  gTpdBX0 = (uint16_t)(TPD_TW / 2 - gTpdBW / 2);
  gTpdBX1 = (uint16_t)(gTpdBX0 + gTpdBW);
  gTpdBY0 = (uint16_t)(TPD_TH / 2 - gTpdBH / 2);
  gTpdBY1 = (uint16_t)(gTpdBY0 + gTpdBH);
  if (gTpdBA) free(gTpdBA);
  const size_t n = (size_t)gTpdBW * gTpdBH;
  gTpdBA = (uint8_t*)heap_caps_malloc(n, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
  if (!gTpdBA) gTpdBA = (uint8_t*)malloc(n);
  if (!gTpdBA) return;
  // Full colour inside the core, then a smooth fade (smoothstep) to nothing at the oval's rim.
  const float core = 1.0f - 0.16f * soft;  // radius fraction where the fade starts
  const float rx = gTpdBW / 2.0f, ry = gTpdBH / 2.0f;
  for (uint16_t y = 0; y < gTpdBH; y++) {
    const float dy = (y + 0.5f - ry) / ry;
    for (uint16_t x = 0; x < gTpdBW; x++) {
      const float dx = (x + 0.5f - rx) / rx;
      const float d = sqrtf(dx * dx + dy * dy);
      float a;
      if (d >= 1.0f) a = 0.0f;
      else if (d <= core) a = 1.0f;
      else {
        float t = (1.0f - d) / (1.0f - core);
        a = t * t * (3.0f - 2.0f * t);
      }
      gTpdBA[(size_t)y * gTpdBW + x] = (uint8_t)(a * 255.0f + 0.5f);
    }
  }
}
static inline bool tpdBoxRow(uint8_t r) {
  return (uint16_t)(r + 1) * TPD_CH > gTpdBY0 && (uint16_t)r * TPD_CH < gTpdBY1;
}
static inline uint16_t tpdBlend(uint16_t a, uint16_t b, uint8_t t) {  // t 0 = a, 255 = b (RGB565)
  const uint32_t r = ((a >> 11) * (255 - t) + (b >> 11) * t) / 255;
  const uint32_t g = (((a >> 5) & 63) * (255 - t) + ((b >> 5) & 63) * t) / 255;
  const uint32_t bl = ((a & 31) * (255 - t) + (b & 31) * t) / 255;
  return (uint16_t)((r << 11) | (g << 5) | bl);
}

static uint32_t tpdRowHashBase(uint8_t r) {
  uint32_t h = 2166136261u;
  for (uint8_t c = 0; c < TPD_COLS; c++) {
    h = (h ^ (uint8_t)gTpdText[r][c]) * 16777619u;
    h = (h ^ gTpdAttr[r][c]) * 16777619u;
  }
  if (gTpdMini[r].on) h = (h ^ (uint32_t)(0x100 | gTpdMini[r].col | (gTpdMini[r].mode << 9))) * 16777619u;
  if (gTpdBox && tpdBoxRow(r)) h = (h ^ (0x10000u | gTpdBox)) * 16777619u;
  return h ? h : 1;
}
static uint32_t tpdRowHash(uint8_t r) {
  uint32_t h = tpdRowHashBase(r);
  if (gTpdMini[r].on) {
    const uint8_t* b = (const uint8_t*)gTpdMini[r].c;
    for (size_t i = 0; i < sizeof(gTpdMini[r].c); i++) h = (h ^ b[i]) * 16777619u;
  }
  return h ? h : 1;
}

// The VFD themes draw like the app's VFD screen: every glyph pixel is one dot of a dot matrix,
// with a darker seam between dots (the app blacks out the right column and bottom row of each
// cell; at two panel pixels per dot the seam is shaded instead), and the unlit dots glow faintly
// on the black glass (#090909, the app's unlit ink).
static const uint16_t TPD_UNLIT = 0x0841;

// Draws one row into the line buffer and sends the columns xa..xb-1 (text-window x).
static void tpdDrawSpan(uint8_t r, uint16_t xa, uint16_t xb) {
  const bool boxRow = gTpdBox && gTpdBA && tpdBoxRow(r);
  uint16_t boxFg = 0xFFFF;
  if (boxRow) {
    const uint32_t lum = ((gTpdBox >> 11) & 31) * 2 * 299u + ((gTpdBox >> 5) & 63) * 587u + (gTpdBox & 31) * 2 * 114u;
    if (lum > 31500u) boxFg = 0x0000;  // light oval: black text
  }
  const uint8_t c0 = (uint8_t)(xa / TPD_CW), c1 = (uint8_t)((xb + TPD_CW - 1) / TPD_CW);
  for (uint8_t c = c0; c < c1 && c < TPD_COLS; c++) {
    const uint8_t a = gTpdAttr[r][c] < TPC_COUNT ? gTpdAttr[r][c] : TPC_NORMAL;
    const uint16_t fg = TPD_FG[a], bg = TPD_BG[a];
    // Dot shading (VFD): [0] the dot, [1] its seam, [2] the seam corner.
    uint16_t fgS[3] = {fg, fg, fg}, bgS[3] = {bg, bg, bg};
    if (gTpdDots) {
      fgS[1] = tpdBlend(fg, 0, 110); fgS[2] = tpdBlend(fg, 0, 175);
      if (bg == 0) { bgS[0] = TPD_UNLIT; bgS[1] = bgS[2] = 0; }
      else { bgS[1] = tpdBlend(bg, 0, 110); bgS[2] = tpdBlend(bg, 0, 175); }
    }
    const uint8_t ch = (uint8_t)gTpdText[r][c];
    const int gi = (ch >= VFD5X7_FIRST && ch <= VFD5X7_LAST) ? ch - VFD5X7_FIRST : VFD5X7_FALLBACK;
    const uint16_t x0 = (uint16_t)c * TPD_CW;
    const bool cellBox = boxRow && bg == gTpdBg && x0 + TPD_CW > gTpdBX0 && x0 < gTpdBX1;
    for (uint8_t y = 0; y < TPD_CH; y++) {
      uint16_t* px = gTpdLine + (uint32_t)y * TPD_TW + x0;
      // glyph rows 0..8 at 2x = y 0..17, one blank pixel row below
      const uint8_t bits = y < 18 ? pgm_read_byte(&VFD5X7_GLYPHS[gi][y >> 1]) : 0;
      const uint16_t py = (uint16_t)r * TPD_CH + y;
      const bool yIn = cellBox && py >= gTpdBY0 && py < gTpdBY1;
      for (uint8_t x = 0; x < TPD_CW; x++) {
        // glyph columns 0..4 at 2x = x 0..9, one blank pixel column after
        const bool on = x < 10 && (bits >> (x >> 1)) & 1;
        const uint8_t seam = gTpdDots ? (uint8_t)((x & 1) + (y & 1)) : 0;
        uint16_t col = on ? fgS[seam] : bgS[seam];
        if (yIn) {
          const uint16_t bx = (uint16_t)(x0 + x);
          if (bx >= gTpdBX0 && bx < gTpdBX1) {
            const uint8_t al = gTpdBA[(size_t)(py - gTpdBY0) * gTpdBW + (bx - gTpdBX0)];
            if (al) {
              if (on) col = al > 140 ? boxFg : col;
              else col = tpdBlend(col, gTpdBox, al);
            }
          }
        }
        px[x] = tpdSwap(col);
      }
    }
  }
  if (gTpdMini[r].on && gTpdMini[r].mode == 1) {
    // Band face: the five LEDs as one compact cluster hugging the far right of the mini area,
    // animated in place. Slots: 0 top-left, 1 top-right, 2 centre, 3 bottom-right, 4 bottom-left.
    // Off LEDs show a dim dot so the band's shape stays readable; a lit LED shows its colour.
    const TpdMini& m = gTpdMini[r];
    const uint8_t a = gTpdAttr[r][m.col] < TPC_COUNT ? gTpdAttr[r][m.col] : TPC_NORMAL;
    const uint16_t bg = TPD_BG[a], bgb = tpdSwap(bg), dim = tpdBlend(bg, 0x8410, 40);  // bg nudged toward grey
    const int16_t aw = (int16_t)(TPD_MINI_N * TPD_CW);
    const int16_t rad = 3, r2 = rad * rad;
    const int16_t sp = 4, cy = TPD_CH / 2, cx = aw - 1 - (sp + rad);  // tight diamond at the right edge
    const int16_t px5[5] = {(int16_t)(cx - sp), (int16_t)(cx + sp), cx, (int16_t)(cx + sp), (int16_t)(cx - sp)};
    const int16_t py5[5] = {(int16_t)(cy - sp), (int16_t)(cy - sp), cy, (int16_t)(cy + sp), (int16_t)(cy + sp)};
    const uint16_t x0 = (uint16_t)m.col * TPD_CW;
    for (uint8_t y = 0; y < TPD_CH; y++) {
      uint16_t* px = gTpdLine + (uint32_t)y * TPD_TW + x0;
      for (int16_t x = 0; x < aw; x++) {
        uint16_t out = bgb;
        for (uint8_t s = 0; s < 5; s++) {
          const int16_t dx = x - px5[s], dy = (int16_t)y - py5[s];
          if (dx * dx + dy * dy <= r2) { out = tpdSwap(m.c[0][s] ? m.c[0][s] : dim); break; }
        }
        px[x] = out;
      }
    }
  } else if (gTpdMini[r].on) {
    // Stripes 3 px high with a 1 px gap (5 x 3 + 4 = TPD_CH); a dark LED shows the cell's background.
    const TpdMini& m = gTpdMini[r];
    for (uint8_t k = 0; k < TPD_MINI_N; k++) {
      const uint8_t a = gTpdAttr[r][m.col + k] < TPC_COUNT ? gTpdAttr[r][m.col + k] : TPC_NORMAL;
      const uint16_t bgb = tpdSwap(TPD_BG[a]);
      const uint16_t x0 = (uint16_t)(m.col + k) * TPD_CW;
      for (uint8_t y = 0; y < TPD_CH; y++) {
        const uint8_t st = y / 4;
        const bool gap = (y % 4) == 3 || st >= 5;
        const uint16_t c = gap ? 0 : m.c[k][st];
        const uint16_t cb = c ? tpdSwap(c) : bgb;
        uint16_t* px = gTpdLine + (uint32_t)y * TPD_TW + x0;
        for (uint8_t x = 0; x < TPD_CW; x++) px[x] = (gTpdDots && c && (x & 1)) ? tpdSwap(tpdBlend(c, 0, 90)) : cb;
      }
    }
  }
  uint16_t w = (uint16_t)(xb - xa);
  if (xa != 0 || xb != TPD_TW) {
    // Pack the span's columns to the front of the line buffer (each line moves left, never overlaps forward).
    for (uint8_t y = 0; y < TPD_CH; y++) memmove(gTpdLine + (uint32_t)y * w, gTpdLine + (uint32_t)y * TPD_TW + xa, (size_t)w * 2);
  }
  const uint16_t xs = (uint16_t)(TPD_TX + xa), xe = (uint16_t)(xs + w - 1);
  const uint16_t y0 = (uint16_t)(TPD_TY + (uint16_t)r * TPD_CH + TPD_YOFF), y1 = (uint16_t)(y0 + TPD_CH - 1);
  const uint8_t ca[4] = {(uint8_t)(xs >> 8), (uint8_t)xs, (uint8_t)(xe >> 8), (uint8_t)xe};
  const uint8_t ra[4] = {(uint8_t)(y0 >> 8), (uint8_t)y0, (uint8_t)(y1 >> 8), (uint8_t)y1};
  tpdCmd(0x2A, ca, 4);
  tpdCmd(0x2B, ra, 4);
  SPI.beginTransaction(SPISettings(TPD_SPI_HZ, MSBFIRST, SPI_MODE0));
  digitalWrite(TP_DISP_CS, LOW);
  digitalWrite(TP_DISP_DC, LOW);
  SPI.write(0x2C);
  digitalWrite(TP_DISP_DC, HIGH);
  SPI.writeBytes((const uint8_t*)gTpdLine, (uint32_t)w * TPD_CH * 2);
  digitalWrite(TP_DISP_CS, HIGH);
  SPI.endTransaction();
}
// boxOnly: send just the columns under the oval (the rest of the row is already on the panel).
static void tpdDrawRow(uint8_t r, bool boxOnly = false) {
  if (boxOnly) tpdDrawSpan(r, gTpdBX0 - gTpdBX0 % TPD_CW, gTpdBX1);
  else tpdDrawSpan(r, 0, TPD_TW);
}

// Sets the oval's colour (0 = none). draw: repaint just the oval now on rows that are
// otherwise current; a row that changed anyway is drawn whole by tpdFlush().
static void tpdBox(uint16_t c, bool draw) {
  if (c == gTpdBox) return;
  bool cur[TPD_ROWS];
  for (uint8_t r = 0; r < TPD_ROWS; r++) cur[r] = tpdBoxRow(r) && gTpdRowSig[r] && gTpdRowSig[r] == tpdRowHash(r);
  gTpdBox = c;
  if (!draw || !gTpdOk || !gTpdAwake || gTpdHold) return;
  for (uint8_t r = 0; r < TPD_ROWS; r++) {
    if (!cur[r]) continue;
    tpdDrawRow(r, true);
    gTpdRowSig[r] = tpdRowHash(r);
    gTpdRowSigB[r] = tpdRowHashBase(r);
  }
}

// Sends the rows whose text or colours changed since they were last drawn.
static void tpdFlush() {
  if (!gTpdOk || !gTpdAwake || gTpdHold) return;
  for (uint8_t r = 0; r < TPD_ROWS; r++) {
    const uint32_t h = tpdRowHash(r);
    if (h == gTpdRowSig[r]) continue;
    const uint32_t hb = tpdRowHashBase(r);
    if (gTpdRowSig[r] && hb == gTpdRowSigB[r] && gTpdMini[r].on) {
      // Only the mini picture moved (an animated preview): send its cells alone.
      const uint16_t x0 = (uint16_t)gTpdMini[r].col * TPD_CW;
      tpdDrawSpan(r, x0, (uint16_t)(x0 + TPD_MINI_N * TPD_CW));
    } else {
      tpdDrawRow(r);
    }
    gTpdRowSig[r] = h;
    gTpdRowSigB[r] = hb;
  }
  if (!gTpdCornerOk) tpdCornersRest(true);
}

#endif  // MM_TPAGER
