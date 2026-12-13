// tpager_display.h - the T-LoRa Pager's ST7796 panel as a 40 x 11 text console (MM_TPAGER).
//
// Init list, rotation table and offsets from LilyGoLib (LilyGo_LoRa_Pager.cpp st7796_init_list /
// rotation_config): the 222 x 480 panel is used landscape, 480 x 222, MADCTL 0xE8 (or 0x28 when
// flipped), y offset 49. Glyphs are the sketch's VFD 5x7 face (vfd_font_5x7.h) drawn at 2x in
// 12 x 20 cells. Only rows that changed are sent, through one 480 x 20 line buffer (19 KB); no
// frame buffer, so PSRAM is not needed.
#pragma once

#include "tpager_hw.h"
#include "vfd_font_5x7.h"

#if MM_TPAGER

static const uint16_t TPD_W = 480, TPD_H = 222, TPD_YOFF = 49;
static const uint8_t TPD_CW = 12, TPD_CH = 20;
static const uint8_t TPD_COLS = 40, TPD_ROWS = 11;
static const uint32_t TPD_SPI_HZ = 40000000;

// Colours (RGB565): a dark background with an amber VFD look, plus accents.
enum : uint8_t { TPC_NORMAL = 0, TPC_DIM, TPC_TITLE, TPC_SEL, TPC_GOOD, TPC_WARN, TPC_BAD, TPC_ACCENT, TPC_COUNT };
static const uint16_t TPD_FG[TPC_COUNT] = {0xFE60, 0x8B20, 0x0000, 0x0000, 0x07E8, 0xFD20, 0xF8A2, 0x4DDF};
static const uint16_t TPD_BG[TPC_COUNT] = {0x0000, 0x0000, 0xFD20, 0xFE60, 0x0000, 0x0000, 0x0000, 0x0000};

static char gTpdText[TPD_ROWS][TPD_COLS];
static uint8_t gTpdAttr[TPD_ROWS][TPD_COLS];
static uint32_t gTpdRowSig[TPD_ROWS];  // what each row on the panel shows (hash), 0 = unknown
static uint16_t* gTpdLine = nullptr;   // 480 x 20 pixels, big-endian RGB565
static bool gTpdOk = false;
static bool gTpdAwake = false;
static bool gTpdFlip = false;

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
}

// Fill a band of the panel (x 0..479, y0..y0+h-1) with one colour.
static void tpdFillBand(uint16_t y0, uint16_t h, uint16_t color) {
  if (!gTpdLine) return;
  const uint16_t be = (uint16_t)((color >> 8) | (color << 8));
  for (uint32_t i = 0; i < (uint32_t)TPD_W * TPD_CH; i++) gTpdLine[i] = be;
  while (h > 0) {
    const uint16_t n = h > TPD_CH ? TPD_CH : h;
    const uint16_t ys = (uint16_t)(y0 + TPD_YOFF), ye = (uint16_t)(y0 + TPD_YOFF + n - 1);
    const uint8_t ca[4] = {0, 0, (uint8_t)((TPD_W - 1) >> 8), (uint8_t)(TPD_W - 1)};
    const uint8_t ra[4] = {(uint8_t)(ys >> 8), (uint8_t)ys, (uint8_t)(ye >> 8), (uint8_t)ye};
    tpdCmd(0x2A, ca, 4);
    tpdCmd(0x2B, ra, 4);
    SPI.beginTransaction(SPISettings(TPD_SPI_HZ, MSBFIRST, SPI_MODE0));
    digitalWrite(TP_DISP_CS, LOW);
    digitalWrite(TP_DISP_DC, LOW);
    SPI.write(0x2C);
    digitalWrite(TP_DISP_DC, HIGH);
    SPI.writeBytes((const uint8_t*)gTpdLine, (uint32_t)TPD_W * n * 2);
    digitalWrite(TP_DISP_CS, HIGH);
    SPI.endTransaction();
    y0 += n;
    h -= n;
  }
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
  tpdFillBand(0, TPD_H, 0x0000);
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
  tpdFillBand(0, TPD_H, 0x0000);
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

static uint32_t tpdRowHash(uint8_t r) {
  uint32_t h = 2166136261u;
  for (uint8_t c = 0; c < TPD_COLS; c++) {
    h = (h ^ (uint8_t)gTpdText[r][c]) * 16777619u;
    h = (h ^ gTpdAttr[r][c]) * 16777619u;
  }
  return h ? h : 1;
}

static void tpdDrawRow(uint8_t r) {
  for (uint8_t c = 0; c < TPD_COLS; c++) {
    const uint8_t a = gTpdAttr[r][c] < TPC_COUNT ? gTpdAttr[r][c] : TPC_NORMAL;
    const uint16_t fg = TPD_FG[a], bg = TPD_BG[a];
    const uint16_t fgb = (uint16_t)((fg >> 8) | (fg << 8)), bgb = (uint16_t)((bg >> 8) | (bg << 8));
    uint8_t ch = (uint8_t)gTpdText[r][c];
    int gi = (ch >= VFD5X7_FIRST && ch <= VFD5X7_LAST) ? ch - VFD5X7_FIRST : VFD5X7_FALLBACK;
    const uint16_t x0 = (uint16_t)c * TPD_CW;
    for (uint8_t y = 0; y < TPD_CH; y++) {
      uint16_t* px = gTpdLine + (uint32_t)y * TPD_W + x0;
      // glyph rows 0..8 at 2x = y 1..18, one blank pixel row above and below
      uint8_t bits = 0;
      if (y >= 1 && y < 19) bits = pgm_read_byte(&VFD5X7_GLYPHS[gi][(y - 1) >> 1]);
      for (uint8_t x = 0; x < TPD_CW; x++) {
        // glyph columns 0..4 at 2x = x 1..10
        const bool on = x >= 1 && x < 11 && (bits >> ((x - 1) >> 1)) & 1;
        px[x] = on ? fgb : bgb;
      }
    }
  }
  const uint16_t y0 = (uint16_t)r * TPD_CH + TPD_YOFF, y1 = (uint16_t)(y0 + TPD_CH - 1);
  const uint8_t ca[4] = {0, 0, (uint8_t)((TPD_W - 1) >> 8), (uint8_t)(TPD_W - 1)};
  const uint8_t ra[4] = {(uint8_t)(y0 >> 8), (uint8_t)y0, (uint8_t)(y1 >> 8), (uint8_t)y1};
  tpdCmd(0x2A, ca, 4);
  tpdCmd(0x2B, ra, 4);
  SPI.beginTransaction(SPISettings(TPD_SPI_HZ, MSBFIRST, SPI_MODE0));
  digitalWrite(TP_DISP_CS, LOW);
  digitalWrite(TP_DISP_DC, LOW);
  SPI.write(0x2C);
  digitalWrite(TP_DISP_DC, HIGH);
  SPI.writeBytes((const uint8_t*)gTpdLine, (uint32_t)TPD_W * TPD_CH * 2);
  digitalWrite(TP_DISP_CS, HIGH);
  SPI.endTransaction();
}

// Sends the rows whose text or colours changed since they were last drawn.
static void tpdFlush() {
  if (!gTpdOk || !gTpdAwake) return;
  for (uint8_t r = 0; r < TPD_ROWS; r++) {
    const uint32_t h = tpdRowHash(r);
    if (h == gTpdRowSig[r]) continue;
    tpdDrawRow(r);
    gTpdRowSig[r] = h;
  }
}

#endif  // MM_TPAGER
