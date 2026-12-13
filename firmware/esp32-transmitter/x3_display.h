// x3_display.h - the Xteink X3's 792x528 black-and-white e-paper (MM_X3 builds only).
//
// Two controllers ship in X3s: UC8253 and UC8279. Which one is read from the panel at boot (a
// 3-wire read of register 0x70: UC8279 answers 0x66 in its third byte). The init, the refresh
// sequences and the waveform tables follow Free-Ink's freeink-sdk (MIT, see x3_luts.h), the
// driver CrossPoint uses on the X3.
//
// Refreshes run in steps from loop() (x3dService): the SPI writes go out at once, and the
// controller's BUSY line is waited on without blocking, so Bluetooth sends keep their timing.
// One framebuffer: nothing may draw into it while a refresh runs (x3dBusy()).
//
// Drawing is portrait (528 wide, 792 tall, buttons at the bottom): logical (x, y) is physical
// column y, row 527 - x (CrossPoint's portrait mapping). Text is the sketch's VFD 5x7 face at 3x:
// 29 columns, X3D_ROWS rows of 33 px.
#pragma once

#if MM_X3

#include <SPI.h>
#include "x3_luts.h"
#include "vfd_font_5x7.h"

static const uint8_t X3_EPD_SCLK = 8, X3_EPD_MOSI = 10, X3_EPD_CS = 21, X3_EPD_DC = 4, X3_EPD_RST = 5,
                     X3_EPD_BUSY = 6;
static const uint8_t X3_SD_CS = 12, X3_SD_PWR = 13;

static const uint16_t X3_PW = 792, X3_PH = 528, X3_ROWB = 99;      // physical
static const uint16_t X3D_W = 528, X3D_H = 792;                     // logical (portrait)
static const uint32_t X3_FB_BYTES = (uint32_t)X3_ROWB * X3_PH;      // 52,272
static uint8_t gX3Fb[X3_FB_BYTES];                                  // 1 = white

static const uint8_t X3D_SCALE = 3, X3D_CW = VFD5X7_ADVANCE * X3D_SCALE, X3D_LH = VFD5X7_LINE * X3D_SCALE;
static const uint8_t X3D_COLS = 29, X3D_ROWS = 23;
static const uint16_t X3D_LEFT = 3, X3D_TOP = 16;

enum : uint8_t { X3C_UC8253 = 0, X3C_UC8279 };
static uint8_t gX3Ctl = X3C_UC8253;
static uint8_t gX3Ver[3] = {0, 0, 0};

// ---- bus -------------------------------------------------------------------------------------
static const SPISettings X3_SPI(16000000, MSBFIRST, SPI_MODE0);

static void x3Cmd(uint8_t c) {
  SPI.beginTransaction(X3_SPI);
  digitalWrite(X3_EPD_DC, LOW);
  digitalWrite(X3_EPD_CS, LOW);
  SPI.transfer(c);
  digitalWrite(X3_EPD_CS, HIGH);
  SPI.endTransaction();
}
static void x3Data(const uint8_t* d, uint16_t n) {
  SPI.beginTransaction(X3_SPI);
  digitalWrite(X3_EPD_DC, HIGH);
  digitalWrite(X3_EPD_CS, LOW);
  SPI.writeBytes(d, n);
  digitalWrite(X3_EPD_CS, HIGH);
  SPI.endTransaction();
}
static void x3Data1(uint8_t d) { x3Data(&d, 1); }
static void x3CmdData(uint8_t c, const uint8_t* d, uint16_t n) {
  SPI.beginTransaction(X3_SPI);
  digitalWrite(X3_EPD_CS, LOW);
  digitalWrite(X3_EPD_DC, LOW);
  SPI.transfer(c);
  digitalWrite(X3_EPD_DC, HIGH);
  if (n) SPI.writeBytes(d, n);
  digitalWrite(X3_EPD_CS, HIGH);
  SPI.endTransaction();
}
static void x3CmdData2(uint8_t c, uint8_t d0, uint8_t d1) {
  const uint8_t d[2] = {d0, d1};
  x3CmdData(c, d, 2);
}
// A RAM plane, rows last to first (the panel's scan order for this framebuffer).
static void x3Plane(uint8_t c, const uint8_t* fb) {
  SPI.beginTransaction(X3_SPI);
  digitalWrite(X3_EPD_CS, LOW);
  digitalWrite(X3_EPD_DC, LOW);
  SPI.transfer(c);
  digitalWrite(X3_EPD_DC, HIGH);
  for (int y = X3_PH - 1; y >= 0; y--) SPI.writeBytes(fb + (uint32_t)y * X3_ROWB, X3_ROWB);
  digitalWrite(X3_EPD_CS, HIGH);
  SPI.endTransaction();
}
static void x3Fill(uint8_t c, uint8_t v) {
  uint8_t row[X3_ROWB];
  memset(row, v, sizeof(row));
  SPI.beginTransaction(X3_SPI);
  digitalWrite(X3_EPD_CS, LOW);
  digitalWrite(X3_EPD_DC, LOW);
  SPI.transfer(c);
  digitalWrite(X3_EPD_DC, HIGH);
  for (uint16_t y = 0; y < X3_PH; y++) SPI.writeBytes(row, X3_ROWB);
  digitalWrite(X3_EPD_CS, HIGH);
  SPI.endTransaction();
}
static void x3Reset() {
  digitalWrite(X3_EPD_RST, HIGH); delay(10);
  digitalWrite(X3_EPD_RST, LOW);  delay(10);
  digitalWrite(X3_EPD_RST, HIGH); delay(10);
  delay(50);  // the X3's extra settle
}

// BUSY: HIGH = idle. A command that runs takes it LOW, then back HIGH ("two-phase").
static volatile uint32_t gX3BusyEdges = 0;
static TaskHandle_t gX3WakeTask = nullptr;
static void IRAM_ATTR x3BusyIsr() {
  gX3BusyEdges++;
  if (gX3WakeTask) {
    BaseType_t woken = pdFALSE;
    vTaskNotifyGiveFromISR(gX3WakeTask, &woken);
    if (woken) portYIELD_FROM_ISR();
  }
}
// Blocking two-phase wait (boot and power-off only).
static void x3WaitBlock() {
  const uint32_t start = millis();
  while (digitalRead(X3_EPD_BUSY) == HIGH && millis() - start < 1000) delay(1);
  if (digitalRead(X3_EPD_BUSY) == LOW) {
    while (digitalRead(X3_EPD_BUSY) == LOW && millis() - start < 30000) delay(2);
  }
}

// ---- controller probe (before SPI owns the pins) ------------------------------------------------
static void x3BbOut(uint8_t v) {
  for (int b = 7; b >= 0; b--) {
    digitalWrite(X3_EPD_MOSI, (v >> b) & 1);
    delayMicroseconds(1);
    digitalWrite(X3_EPD_SCLK, HIGH);
    delayMicroseconds(1);
    digitalWrite(X3_EPD_SCLK, LOW);
  }
}
static uint8_t x3BbIn() {
  uint8_t v = 0;
  for (int b = 0; b < 8; b++) {
    digitalWrite(X3_EPD_SCLK, LOW);
    delayMicroseconds(1);
    digitalWrite(X3_EPD_SCLK, HIGH);
    delayMicroseconds(1);
    v = (uint8_t)((v << 1) | (digitalRead(X3_EPD_MOSI) ? 1 : 0));
  }
  digitalWrite(X3_EPD_SCLK, LOW);
  delayMicroseconds(1);
  return v;
}
static void x3Probe() {
  pinMode(X3_EPD_SCLK, OUTPUT);
  pinMode(X3_EPD_MOSI, OUTPUT);
  digitalWrite(X3_EPD_SCLK, LOW);
  digitalWrite(X3_EPD_RST, HIGH); delay(10);
  digitalWrite(X3_EPD_RST, LOW);  delay(50);
  digitalWrite(X3_EPD_RST, HIGH); delay(50);
  const uint32_t t0 = millis();
  while (digitalRead(X3_EPD_BUSY) == LOW && millis() - t0 < 300) delay(1);
  digitalWrite(X3_EPD_CS, LOW);
  digitalWrite(X3_EPD_DC, LOW);
  x3BbOut(0x70);
  digitalWrite(X3_EPD_DC, HIGH);
  delayMicroseconds(1);
  pinMode(X3_EPD_MOSI, INPUT);
  delayMicroseconds(2);
  for (int i = 0; i < 3; i++) gX3Ver[i] = x3BbIn();
  digitalWrite(X3_EPD_CS, HIGH);
  pinMode(X3_EPD_MOSI, OUTPUT);
  gX3Ctl = gX3Ver[2] == 0x66 ? X3C_UC8279 : X3C_UC8253;
}

// ---- controller state -------------------------------------------------------------------------
enum : uint8_t { X3M_FAST = 0, X3M_HALF, X3M_FULL };
static bool    gX3On = false;          // panel rails powered (PON without POF)
static bool    gX3Synced = false;      // UC8253: DTM1 holds the shown frame
static bool    gX3First = true;        // UC8279: first refresh (its own CDI)
static bool    gX3OldValid = false;    // UC8279: DTM1 holds the shown frame
static uint8_t gX3InitFull = 2;        // the first refreshes after boot are full
static uint8_t gX3Pc = 0;              // the running refresh's next step (0: none)
static uint8_t gX3Mode = X3M_FAST;
static bool    gX3DoFull = false, gX3DoHalf = false, gX3UseGc = false;
static uint32_t gX3Refreshes = 0;
static uint32_t gX3LastMs = 0, gX3StartAt = 0;  // the last refresh's length, the running one's start

enum : uint8_t { X3W_NONE = 0, X3W_LOW, X3W_HIGH, X3W_DELAY };
static uint8_t  gX3Wait = X3W_NONE;
static uint32_t gX3WaitAt = 0, gX3WaitMs = 0, gX3WaitEdges = 0;

static void x3BusyCmd(uint8_t c, uint32_t now) {
  gX3WaitEdges = gX3BusyEdges;
  x3Cmd(c);
  gX3Wait = X3W_LOW;
  gX3WaitAt = now;
}
static void x3Delay(uint32_t ms, uint32_t now) {
  gX3Wait = X3W_DELAY;
  gX3WaitAt = now;
  gX3WaitMs = ms;
}
// true once the wait is over.
static bool x3WaitOver(uint32_t now) {
  switch (gX3Wait) {
    case X3W_LOW:
      if (digitalRead(X3_EPD_BUSY) == LOW) { gX3Wait = X3W_HIGH; gX3WaitAt = now; return false; }
      if (gX3BusyEdges != gX3WaitEdges || now - gX3WaitAt >= 1000) { gX3Wait = X3W_NONE; return true; }  // came back already / never went
      return false;
    case X3W_HIGH:
      if (digitalRead(X3_EPD_BUSY) == HIGH || now - gX3WaitAt >= 30000) { gX3Wait = X3W_NONE; return true; }
      return false;
    case X3W_DELAY:
      if (now - gX3WaitAt >= gX3WaitMs) { gX3Wait = X3W_NONE; return true; }
      return false;
    default:
      return true;
  }
}

static const uint8_t X3_PTL[9] = {0x00, 0x00, 0x03, 0x17, 0x00, 0x00, 0x02, 0x0F, 0x01};  // 0..791 x 0..527

static void x3Bank8253(uint8_t cdi0, uint8_t cdi1, const uint8_t* vcom, const uint8_t* ww, const uint8_t* bw,
                       const uint8_t* wb, const uint8_t* bb) {
  x3CmdData2(0x50, cdi0, cdi1);
  x3CmdData(0x20, vcom, 42);
  x3CmdData(0x21, ww, 42);
  x3CmdData(0x22, bw, 42);
  x3CmdData(0x23, wb, 42);
  x3CmdData(0x24, bb, 42);
}
static void x3Bank8279(const uint8_t (*bank)[43]) {
  for (int t = 0; t < 5; t++) x3CmdData(bank[t][0], &bank[t][1], 42);
}

static void x3Init() {
  if (gX3Ctl == X3C_UC8279) {
    uint16_t i = 0;
    while (i < sizeof(X3K_INIT)) {
      const uint8_t c = X3K_INIT[i++], n = X3K_INIT[i++];
      x3CmdData(c, &X3K_INIT[i], n);
      i += n;
    }
    gX3First = true;
    gX3OldValid = false;
  } else {
    static const uint8_t PSR[] = {0x3F, 0x0A}, TRES[] = {0x03, 0x18, 0x02, 0x58}, GSST[] = {0, 0, 0, 0},
                         PWR[] = {0x07, 0x17, 0x3F, 0x3F, 0x17}, BTST[] = {0x25, 0x25, 0x3C, 0x37};
    x3CmdData(0x00, PSR, sizeof(PSR));
    x3CmdData(0x61, TRES, sizeof(TRES));
    x3CmdData(0x65, GSST, sizeof(GSST));
    x3CmdData(0x03, (const uint8_t*)"\x20", 1);
    x3CmdData(0x01, PWR, sizeof(PWR));
    x3CmdData(0x82, (const uint8_t*)"\x24", 1);
    x3CmdData(0x06, BTST, sizeof(BTST));
    x3CmdData(0x30, (const uint8_t*)"\x09", 1);
    x3CmdData(0xE1, (const uint8_t*)"\x02", 1);
    x3Fill(0x10, 0xFF);
    x3Cmd(0x11);
    x3Fill(0x13, 0xFF);
    x3Cmd(0x11);
    gX3Synced = false;
  }
  gX3On = false;
  gX3InitFull = 2;
}

// Boot: pins, controller, SPI, init. The SD card's chip select is held high (it shares the bus).
static void x3dBegin() {
  gX3WakeTask = xTaskGetCurrentTaskHandle();
  pinMode(X3_SD_CS, OUTPUT);
  digitalWrite(X3_SD_CS, HIGH);
  pinMode(X3_SD_PWR, OUTPUT);
  digitalWrite(X3_SD_PWR, HIGH);  // as the stock firmware runs it
  pinMode(X3_EPD_CS, OUTPUT);
  digitalWrite(X3_EPD_CS, HIGH);
  pinMode(X3_EPD_DC, OUTPUT);
  digitalWrite(X3_EPD_DC, HIGH);
  pinMode(X3_EPD_RST, OUTPUT);
  pinMode(X3_EPD_BUSY, INPUT);
  x3Probe();
  SPI.begin(X3_EPD_SCLK, -1, X3_EPD_MOSI, -1);
  attachInterrupt(digitalPinToInterrupt(X3_EPD_BUSY), x3BusyIsr, CHANGE);
  x3Reset();
  x3Init();
  memset(gX3Fb, 0xFF, sizeof(gX3Fb));
}

static bool x3dBusy() { return gX3Pc != 0; }

// Starts a refresh of the framebuffer (the panel's rails go off again at its end).
static void x3dRefresh(uint8_t mode) {
  if (gX3Pc) return;
  gX3Mode = mode;
  gX3StartAt = millis();
  gX3Pc = 1;
}

// One refresh's steps; returns while the controller works.
static void x3Step8253(uint32_t now) {
  for (;;) {
    switch (gX3Pc) {
      case 1: {
        const bool fast = gX3Mode == X3M_FAST, half = gX3Mode == X3M_HALF;
        gX3DoFull = (!fast && !half) || !gX3Synced || gX3InitFull > 0;
        gX3DoHalf = half && !gX3DoFull;
        if (gX3DoFull) {
          x3Bank8253(0x29, 0x07, X3L_vcom_full, X3L_ww_full, X3L_bw_full, X3L_wb_full, X3L_bb_full);
          x3Fill(0x10, 0xFF);
          x3Cmd(0x11);
        } else if (gX3DoHalf) {
          x3Bank8253(0xA9, 0x07, X3L_vcom_half, X3L_ww_half, X3L_bw_half, X3L_wb_half, X3L_bb_half);
        } else {
          x3Bank8253(0x29, 0x07, X3L_vcom_fast, X3L_ww_fast, X3L_bw_fast, X3L_wb_fast, X3L_bb_fast);
        }
        x3Plane(0x13, gX3Fb);
        gX3Pc = 2;
        if (!gX3On) { gX3On = true; x3BusyCmd(0x04, now); return; }  // PON only when the rails are down
        break;
      }
      case 2: gX3Pc = 3; x3BusyCmd(0x12, now); return;                    // DRF
      case 3: gX3Pc = 4; gX3On = false; x3BusyCmd(0x02, now); return;     // POF
      case 4:
        gX3Pc = 5;
        if (gX3Mode != X3M_FAST || gX3DoFull) { x3Delay(200, now); return; }
        break;
      case 5:
        if (gX3DoFull && gX3InitFull == 1) {  // the post-condition pass of the second boot full
          x3Bank8253(0xA9, 0x07, X3L_vcom_normal, X3L_ww_normal, X3L_bw_normal, X3L_wb_normal, X3L_bb_normal);
          x3Cmd(0x91);
          x3CmdData(0x90, X3_PTL, 9);
          x3Plane(0x13, gX3Fb);
          x3Cmd(0x92);
          gX3Pc = 6;
          if (!gX3On) { gX3On = true; x3BusyCmd(0x04, now); return; }
          break;
        }
        gX3Pc = 7;
        break;
      case 6: gX3Pc = 7; x3BusyCmd(0x12, now); return;                    // DRF, rails stay on
      case 7:
        x3Plane(0x10, gX3Fb);  // DTM1 = the shown frame, for the next fast diff
        x3Cmd(0x11);
        gX3Synced = true;
        if (!gX3DoFull) { gX3Pc = 11; break; }
        x3Bank8253(0x29, 0x07, X3L_vcom_fast, X3L_ww_fast, X3L_bw_fast, X3L_wb_fast, X3L_bb_fast);  // a settle pass
        x3Plane(0x13, gX3Fb);
        gX3Pc = 8;
        if (!gX3On) { gX3On = true; x3BusyCmd(0x04, now); return; }
        break;
      case 8: gX3Pc = 9; x3BusyCmd(0x12, now); return;
      case 9: gX3Pc = 10; gX3On = false; x3BusyCmd(0x02, now); return;
      case 10:
        x3Plane(0x10, gX3Fb);
        x3Cmd(0x11);
        gX3Pc = 11;
        break;
      default:  // 11: done
        if (gX3DoFull && gX3InitFull > 0) gX3InitFull--;
        gX3Pc = 0;
        return;
    }
  }
}

static void x3Step8279(uint32_t now) {
  for (;;) {
    switch (gX3Pc) {
      case 1: {
        const bool unknownOld = !gX3OldValid;
        gX3UseGc = gX3Mode != X3M_FAST || unknownOld || gX3InitFull > 0;
        if (unknownOld) {
          x3Cmd(0x91);
          x3CmdData(0x90, X3_PTL, 9);
          x3Plane(0x10, gX3Fb);
          x3Cmd(0x11);
        } else {
          x3Cmd(0x91);
        }
        x3Plane(0x13, gX3Fb);
        x3Cmd(0x11);
        x3CmdData(0x50, gX3First ? &X3K_CDI_FIRST : &X3K_CDI_LATER, 1);
        x3Bank8279(gX3UseGc ? X3K_GC : X3K_DU);
        gX3Pc = 2;
        if (!gX3On) { gX3On = true; x3BusyCmd(0x04, now); return; }
        break;
      }
      case 2: {
        gX3WaitEdges = gX3BusyEdges;
        x3Cmd(0x12);
        const uint32_t t0 = millis();
        while (digitalRead(X3_EPD_BUSY) == HIGH && millis() - t0 < 50) delay(1);  // the waveform started
        gX3Wait = X3W_LOW;
        gX3WaitAt = millis();
        gX3Pc = 3;
        return;
      }
      case 3:
        x3CmdData(0x50, &X3K_CDI_LATER, 1);
        x3Plane(0x10, gX3Fb);
        x3Cmd(0x11);
        x3Cmd(0x92);
        gX3OldValid = true;
        gX3First = false;
        if (gX3UseGc && gX3InitFull > 0) gX3InitFull--;
        gX3Pc = 4;
        gX3On = false;
        x3BusyCmd(0x02, now);
        return;
      default:  // 4: done
        gX3Pc = 0;
        return;
    }
  }
}

// loop(): moves a running refresh on.
static void x3dService(uint32_t now) {
  if (!gX3Pc) return;
  if (gX3Wait != X3W_NONE && !x3WaitOver(now)) return;
  if (gX3Ctl == X3C_UC8279) x3Step8279(now);
  else x3Step8253(now);
  if (!gX3Pc) {
    gX3Refreshes++;
    gX3LastMs = millis() - gX3StartAt;
  }
}
static uint32_t x3dNextMs(uint32_t now) {
  if (!gX3Pc) return 0xFFFFFFFFu;
  if (gX3Wait == X3W_NONE) return 0;
  uint32_t left;
  if (gX3Wait == X3W_DELAY) left = gX3WaitMs - (now - gX3WaitAt);
  else left = 20;  // BUSY edges also wake loop(); this is the fallback poll
  if ((int32_t)left < 0) left = 0;
  return left > 20 ? 20 : left;
}
// Runs a refresh to its end (boot screen, power-off screen).
static void x3dFinish() {
  while (gX3Pc) {
    x3dService(millis());
    if (gX3Pc) delay(2);
  }
}

static void x3dDeepSleep() {
  x3dFinish();
  if (gX3On) {
    x3Cmd(0x02);
    x3WaitBlock();
    gX3On = false;
  }
  x3CmdData(0x07, (const uint8_t*)"\xA5", 1);
}

// ---- drawing (logical portrait coordinates) ------------------------------------------------------
// Physical row bits from column px0 to px1 (inclusive) set black or white.
static void x3Span(uint8_t* row, int px0, int px1, bool black) {
  for (int px = px0; px <= px1;) {
    const int byte = px >> 3, bit0 = px & 7;
    if (bit0 == 0 && px + 7 <= px1) {
      row[byte] = black ? 0x00 : 0xFF;
      px += 8;
      continue;
    }
    const uint8_t m = (uint8_t)(0x80 >> bit0);
    if (black) row[byte] &= (uint8_t)~m;
    else row[byte] |= m;
    px++;
  }
}
static void x3dRect(int x, int y, int w, int h, bool black) {
  if (x < 0) { w += x; x = 0; }
  if (y < 0) { h += y; y = 0; }
  if (x + w > X3D_W) w = X3D_W - x;
  if (y + h > X3D_H) h = X3D_H - y;
  if (w <= 0 || h <= 0) return;
  for (int lx = x; lx < x + w; lx++) x3Span(gX3Fb + (uint32_t)(X3_PH - 1 - lx) * X3_ROWB, y, y + h - 1, black);
}
static void x3dClear() { memset(gX3Fb, 0xFF, sizeof(gX3Fb)); }

static void x3dChar(int x, int y, char ch, bool black) {
  uint8_t c = (uint8_t)ch;
  const uint8_t gi = (c >= VFD5X7_FIRST && c <= VFD5X7_LAST) ? (uint8_t)(c - VFD5X7_FIRST) : VFD5X7_FALLBACK;
  for (uint8_t gy = 0; gy < VFD5X7_H; gy++) {
    const uint8_t bits = pgm_read_byte(&VFD5X7_GLYPHS[gi][gy]);
    if (!bits) continue;
    for (uint8_t gx = 0; gx < VFD5X7_W; gx++) {
      if ((bits >> gx) & 1) x3dRect(x + gx * X3D_SCALE, y + gy * X3D_SCALE, X3D_SCALE, X3D_SCALE, black);
    }
  }
}
static int x3dRowY(uint8_t row) { return X3D_TOP + row * X3D_LH; }
// Text at a column of a row (cut at the right edge). inv: white on black.
static void x3dPut(uint8_t row, uint8_t col, const char* s, bool inv = false) {
  if (row >= X3D_ROWS) return;
  const int y = x3dRowY(row) + 3;
  for (uint8_t c = col; *s && c < X3D_COLS; c++, s++) x3dChar(X3D_LEFT + c * X3D_CW, y, *s, !inv);
}
// A whole row: background, then the text. inv: a black band with white text.
static void x3dLine(uint8_t row, const char* s, bool inv = false) {
  if (row >= X3D_ROWS) return;
  x3dRect(0, x3dRowY(row), X3D_W, X3D_LH, inv);
  x3dPut(row, 0, s, inv);
}
static void x3dLinef(uint8_t row, bool inv, const char* fmt, ...) {
  char b[64];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(b, sizeof(b), fmt, ap);
  va_end(ap);
  x3dLine(row, b, inv);
}
static void x3dRight(uint8_t row, const char* s, bool inv = false) {
  const size_t n = strlen(s);
  x3dPut(row, (uint8_t)(n >= X3D_COLS ? 0 : X3D_COLS - n), s, inv);
}
// Big text (scale 6) centred on a pixel row.
static void x3dBig(int y, const char* s) {
  const int n = (int)strlen(s), cw = VFD5X7_ADVANCE * 6;
  int x = (X3D_W - n * cw) / 2;
  for (; *s; s++, x += cw) {
    const uint8_t c = (uint8_t)*s;
    const uint8_t gi = (c >= VFD5X7_FIRST && c <= VFD5X7_LAST) ? (uint8_t)(c - VFD5X7_FIRST) : VFD5X7_FALLBACK;
    for (uint8_t gy = 0; gy < VFD5X7_H; gy++) {
      const uint8_t bits = pgm_read_byte(&VFD5X7_GLYPHS[gi][gy]);
      for (uint8_t gx = 0; gx < VFD5X7_W; gx++)
        if ((bits >> gx) & 1) x3dRect(x + gx * 6, y + gy * 6, 6, 6, true);
    }
  }
}

#endif  // MM_X3
