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

// Fills the attribute colours from a theme. PAGER keeps the original table exactly.
static void tpdLoadTheme(uint8_t i) {
  if (i >= TPD_THEME_N) i = 0;
  gTpdTheme = i;
  const TpdTheme& t = TPD_THEMES[i];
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
  uint8_t  col;                      // first text column
  uint16_t c[TPD_MINI_N][5];         // RGB565 per cell and stripe; 0 = the row's background
};
static TpdMini gTpdMini[TPD_ROWS];
static uint32_t gTpdRowSig[TPD_ROWS];  // what each row on the panel shows (hash), 0 = unknown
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
  for (uint8_t r = 0; r < TPD_ROWS; r++) gTpdRowSig[r] = 0;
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
  static const char kTitle[] = "MAGIC MAKER";
  const int tn = (int)sizeof(kTitle) - 1;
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

// setup(): the boot image up, text flushes held until tpdBootEnd().
static void tpdBootImage(const char* ver) {
  if (!gTpdOk || !gTpdLine) return;
  gTpdBootVer = ver ? ver : "";
  gTpdBootPct = 0;
  gTpdHold = true;
  gTpdCornerOk = false;
  tpdBootRows(0, TPD_H);
}

// The start-up bar (percent of setup done); only the bar's rows are sent.
static void tpdBootBar(uint8_t pct) {
  if (!gTpdHold) return;
  if (pct > 100) pct = 100;
  if (pct == gTpdBootPct) return;
  gTpdBootPct = pct;
  tpdBootRows((uint16_t)(TPD_H - TPD_BOOT_BAR), TPD_H);
}

// The boot image goes: the theme's background, every text row drawn again at the next flush.
static void tpdBootEnd() {
  if (!gTpdHold) return;
  gTpdHold = false;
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
  gTpdMini[row].col = col;
  memcpy(gTpdMini[row].c, c, sizeof(gTpdMini[row].c));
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

// The band's centre LED: a square in the middle of the screen, under the text. Cells with the
// theme's own background show it; the title bar and the highlighted line stay on top. Text over
// it is drawn black or white, whichever reads on that colour. 0 = no box.
static const uint16_t TPD_BOX = 114;                                  // px, about half the height
static const uint16_t TPD_BX0 = TPD_TW / 2 - TPD_BOX / 2, TPD_BX1 = TPD_BX0 + TPD_BOX;  // text-window x
static const uint16_t TPD_BY0 = TPD_TH / 2 - TPD_BOX / 2, TPD_BY1 = TPD_BY0 + TPD_BOX;  // text-window y
static uint16_t gTpdBox = 0;
static inline bool tpdBoxRow(uint8_t r) {
  return (uint16_t)(r + 1) * TPD_CH > TPD_BY0 && (uint16_t)r * TPD_CH < TPD_BY1;
}

static uint32_t tpdRowHash(uint8_t r) {
  uint32_t h = 2166136261u;
  for (uint8_t c = 0; c < TPD_COLS; c++) {
    h = (h ^ (uint8_t)gTpdText[r][c]) * 16777619u;
    h = (h ^ gTpdAttr[r][c]) * 16777619u;
  }
  if (gTpdMini[r].on) {
    h = (h ^ (uint32_t)(0x100 | gTpdMini[r].col)) * 16777619u;
    const uint8_t* b = (const uint8_t*)gTpdMini[r].c;
    for (size_t i = 0; i < sizeof(gTpdMini[r].c); i++) h = (h ^ b[i]) * 16777619u;
  }
  if (gTpdBox && tpdBoxRow(r)) h = (h ^ (0x10000u | gTpdBox)) * 16777619u;
  return h ? h : 1;
}

// boxOnly: send just the columns under the box (the rest of the row is already on the panel).
static void tpdDrawRow(uint8_t r, bool boxOnly = false) {
  const bool boxRow = gTpdBox && tpdBoxRow(r);
  const uint16_t bxb = (uint16_t)((gTpdBox >> 8) | (gTpdBox << 8));
  uint16_t boxFg = 0xFFFF;
  if (boxRow) {
    const uint32_t lum = ((gTpdBox >> 11) & 31) * 2 * 299u + ((gTpdBox >> 5) & 63) * 587u + (gTpdBox & 31) * 2 * 114u;
    if (lum > 31500u) boxFg = 0x0000;  // light box: black text
  }
  const uint16_t boxFgb = (uint16_t)((boxFg >> 8) | (boxFg << 8));
  for (uint8_t c = 0; c < TPD_COLS; c++) {
    const uint8_t a = gTpdAttr[r][c] < TPC_COUNT ? gTpdAttr[r][c] : TPC_NORMAL;
    const uint16_t fg = TPD_FG[a], bg = TPD_BG[a];
    const uint16_t fgb = (uint16_t)((fg >> 8) | (fg << 8)), bgb = (uint16_t)((bg >> 8) | (bg << 8));
    uint8_t ch = (uint8_t)gTpdText[r][c];
    int gi = (ch >= VFD5X7_FIRST && ch <= VFD5X7_LAST) ? ch - VFD5X7_FIRST : VFD5X7_FALLBACK;
    const uint16_t x0 = (uint16_t)c * TPD_CW;
    const bool cellBox = boxRow && bg == gTpdBg && x0 + TPD_CW > TPD_BX0 && x0 < TPD_BX1;
    for (uint8_t y = 0; y < TPD_CH; y++) {
      uint16_t* px = gTpdLine + (uint32_t)y * TPD_TW + x0;
      // glyph rows 0..8 at 2x = y 0..17, one blank pixel row below
      uint8_t bits = 0;
      if (y < 18) bits = pgm_read_byte(&VFD5X7_GLYPHS[gi][y >> 1]);
      const uint16_t py = (uint16_t)r * TPD_CH + y;
      const bool yIn = cellBox && py >= TPD_BY0 && py < TPD_BY1;
      for (uint8_t x = 0; x < TPD_CW; x++) {
        // glyph columns 0..4 at 2x = x 0..9, one blank pixel column after
        const bool on = x < 10 && (bits >> (x >> 1)) & 1;
        const bool in = yIn && x0 + x >= TPD_BX0 && x0 + x < TPD_BX1;
        px[x] = in ? (on ? boxFgb : bxb) : (on ? fgb : bgb);
      }
    }
  }
  if (gTpdMini[r].on) {
    // Stripes 3 px high with a 1 px gap (5 x 3 + 4 = TPD_CH); a dark LED shows the cell's background.
    const TpdMini& m = gTpdMini[r];
    for (uint8_t k = 0; k < TPD_MINI_N; k++) {
      const uint8_t a = gTpdAttr[r][m.col + k] < TPC_COUNT ? gTpdAttr[r][m.col + k] : TPC_NORMAL;
      const uint16_t bg = TPD_BG[a], bgb = (uint16_t)((bg >> 8) | (bg << 8));
      const uint16_t x0 = (uint16_t)(m.col + k) * TPD_CW;
      for (uint8_t y = 0; y < TPD_CH; y++) {
        const uint8_t s = y / 4;
        const bool gap = (y % 4) == 3 || s >= 5;
        uint16_t c = gap ? 0 : m.c[k][s];
        const uint16_t cb = c ? (uint16_t)((c >> 8) | (c << 8)) : bgb;
        uint16_t* px = gTpdLine + (uint32_t)y * TPD_TW + x0;
        for (uint8_t x = 0; x < TPD_CW; x++) px[x] = cb;
      }
    }
  }
  uint16_t xs = TPD_TX, xe = (uint16_t)(TPD_TX + TPD_TW - 1), w = TPD_TW;
  if (boxOnly) {
    // Pack the box's columns to the front of the line buffer (each line moves left, never overlaps forward).
    w = TPD_BOX;
    for (uint8_t y = 0; y < TPD_CH; y++) memmove(gTpdLine + (uint32_t)y * w, gTpdLine + (uint32_t)y * TPD_TW + TPD_BX0, (size_t)w * 2);
    xs = (uint16_t)(TPD_TX + TPD_BX0);
    xe = (uint16_t)(xs + w - 1);
  }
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

// Sets the centre box's colour (0 = none). draw: repaint just the box now on rows that are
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
  }
}

// Sends the rows whose text or colours changed since they were last drawn.
static void tpdFlush() {
  if (!gTpdOk || !gTpdAwake || gTpdHold) return;
  for (uint8_t r = 0; r < TPD_ROWS; r++) {
    const uint32_t h = tpdRowHash(r);
    if (h == gTpdRowSig[r]) continue;
    tpdDrawRow(r);
    gTpdRowSig[r] = h;
  }
  if (!gTpdCornerOk) tpdCornersRest(true);
}

#endif  // MM_TPAGER
