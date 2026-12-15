// tpager_hw.h - LilyGO T-LoRa Pager hardware (MM_TPAGER builds only).
//
// Board: ESP32-S3, 16 MB flash, 8 MB PSRAM (LilyGO's spec). Pins and start-up order come from the
// official arduino-esp32 "tlora_pager" variant and LilyGoLib (LilyGo_LoRa_Pager.cpp):
//   I2C SDA 3 / SCL 2: XL9555 expander 0x20, TCA8418 keyboard 0x34, BQ27220 gauge 0x55,
//                      BQ25896 charger 0x6B
//   shared SPI SCK 35 / MISO 33 / MOSI 34: ST7796 display (CS 38, DC 37), SD card (CS 21),
//                      ST25R3916 NFC (CS 39, IRQ 5), SX1262 LoRa (CS 36, RST 47, BUSY 48; unused)
//   backlight AW9364 on GPIO42, keyboard backlight GPIO46, keyboard INT GPIO6
//   wheel A 40 / B 41 / press 7, BOOT button GPIO0
// Everything here runs from loop()'s task, except the input interrupts (which only count and wake
// loop()).
#pragma once

#include <Arduino.h>
#include <Wire.h>
#include <SPI.h>
#include "board.h"
#include "battery_model.h"  // batteryPercentFromMv(): LiPo voltage curve, for the fuel-gauge fallback below

#if MM_TPAGER

// ---- pins ------------------------------------------------------------------------------------
static const uint8_t TP_SDA = 3, TP_SCL = 2;
static const uint8_t TP_SCK = 35, TP_MISO = 33, TP_MOSI = 34;
static const uint8_t TP_SD_CS = 21, TP_NFC_CS = 39, TP_NFC_INT = 5, TP_DISP_CS = 38, TP_DISP_DC = 37;
static const uint8_t TP_DISP_BL = 42, TP_KB_BL = 46, TP_KB_INT = 6;
static const uint8_t TP_LORA_CS = 36, TP_LORA_RST = 47, TP_LORA_BUSY = 48;
static const uint8_t TP_ROT_A = 40, TP_ROT_B = 41, TP_ROT_PRESS = 7, TP_BOOT = 0;
static const uint8_t TP_I2C_XL9555 = 0x20, TP_I2C_KB = 0x34, TP_I2C_GAUGE = 0x55, TP_I2C_PMU = 0x6B;

// XL9555 port pins (the variant's EXPANDS_* indices)
enum : uint8_t {
  TPX_DRV_EN = 0, TPX_AMP_EN = 1, TPX_KB_RST = 2, TPX_LORA_EN = 3, TPX_GPS_EN = 4, TPX_NFC_EN = 5,
  TPX_GPS_RST = 7, TPX_KB_EN = 8, TPX_GPIO_EN = 9, TPX_SD_DET = 10, TPX_SD_PULLEN = 11, TPX_SD_EN = 12
};

// ---- I2C helpers -----------------------------------------------------------------------------
static bool tpI2cWrite(uint8_t addr, uint8_t reg, const uint8_t* data, size_t n) {
  Wire.beginTransmission(addr);
  Wire.write(reg);
  for (size_t i = 0; i < n; i++) Wire.write(data[i]);
  return Wire.endTransmission() == 0;
}
static bool tpI2cWrite8(uint8_t addr, uint8_t reg, uint8_t v) { return tpI2cWrite(addr, reg, &v, 1); }
static bool tpI2cRead(uint8_t addr, uint8_t reg, uint8_t* out, size_t n) {
  Wire.beginTransmission(addr);
  Wire.write(reg);
  if (Wire.endTransmission(false) != 0) return false;
  if (Wire.requestFrom((int)addr, (int)n) != (int)n) return false;
  for (size_t i = 0; i < n; i++) out[i] = (uint8_t)Wire.read();
  return true;
}
static int tpI2cRead8(uint8_t addr, uint8_t reg) {
  uint8_t v;
  return tpI2cRead(addr, reg, &v, 1) ? v : -1;
}
static bool tpI2cPresent(uint8_t addr) {
  Wire.beginTransmission(addr);
  return Wire.endTransmission() == 0;
}

// ---- XL9555 expander -------------------------------------------------------------------------
// Registers: input 0x00/01, output 0x02/03, polarity 0x04/05, config 0x06/07 (1 = input).
static uint8_t gTpXOut[2] = {0, 0};
static uint8_t gTpXCfg[2] = {0xFF, 0xFF};
static bool gTpXOk = false;

static void tpxMode(uint8_t pin, bool output) {
  const uint8_t port = pin >> 3, bit = (uint8_t)(1u << (pin & 7));
  if (output) gTpXCfg[port] &= (uint8_t)~bit; else gTpXCfg[port] |= bit;
  tpI2cWrite8(TP_I2C_XL9555, 0x06 + port, gTpXCfg[port]);
}
static void tpxWrite(uint8_t pin, bool high) {
  const uint8_t port = pin >> 3, bit = (uint8_t)(1u << (pin & 7));
  if (high) gTpXOut[port] |= bit; else gTpXOut[port] &= (uint8_t)~bit;
  tpI2cWrite8(TP_I2C_XL9555, 0x02 + port, gTpXOut[port]);
}
static int tpxRead(uint8_t pin) {
  const int v = tpI2cRead8(TP_I2C_XL9555, 0x00 + (pin >> 3));
  if (v < 0) return -1;
  return (v >> (pin & 7)) & 1;
}
static void tpxOut(uint8_t pin, bool high) {
  tpxWrite(pin, high);
  tpxMode(pin, true);
}

// ---- display backlight (AW9364, 16 levels by pulses on GPIO42) --------------------------------
static uint8_t gTpBl = 0;  // 0 = off, 1..16

static void tpBacklight(uint8_t level) {
  if (level > 16) level = 16;
  if (level == gTpBl) return;
  if (level == 0) {
    digitalWrite(TP_DISP_BL, LOW);
    delay(3);  // > 2.5 ms low: the AW9364 shuts down
    gTpBl = 0;
    return;
  }
  if (gTpBl == 0) {
    digitalWrite(TP_DISP_BL, HIGH);  // power-up: full brightness (level 16)
    delayMicroseconds(30);
    gTpBl = 16;
  }
  // each LOW->HIGH pulse steps one level down, wrapping 1 -> 16 (SensorLib's AW9364 driver)
  const uint8_t pulses = (uint8_t)((16 + (16 - level) - (16 - gTpBl)) % 16);
  for (uint8_t i = 0; i < pulses; i++) {
    digitalWrite(TP_DISP_BL, LOW);
    delayMicroseconds(1);
    digitalWrite(TP_DISP_BL, HIGH);
    delayMicroseconds(1);
  }
  gTpBl = level;
}

// ---- SX1262 (unused): asleep, so it stays quiet on the shared SPI bus --------------------------
static void tpLoraSleep() {
  pinMode(TP_LORA_BUSY, INPUT);
  digitalWrite(TP_LORA_RST, LOW);
  delay(2);
  digitalWrite(TP_LORA_RST, HIGH);
  const uint32_t t0 = millis();
  while (digitalRead(TP_LORA_BUSY) == HIGH && millis() - t0 < 20) delay(1);
  SPI.beginTransaction(SPISettings(2000000, MSBFIRST, SPI_MODE0));
  digitalWrite(TP_LORA_CS, LOW);
  SPI.transfer(0x84);  // SetSleep
  SPI.transfer(0x00);  // cold start, RTC off
  digitalWrite(TP_LORA_CS, HIGH);
  SPI.endTransaction();
}

// ---- keyboard (TCA8418, 4 x 10 matrix) ---------------------------------------------------------
static volatile bool gTpKbIrq = false;
static bool gTpKbOk = false;

static void tpKbBegin() {
  gTpKbOk = tpI2cPresent(TP_I2C_KB);
  if (!gTpKbOk) return;
  tpI2cWrite8(TP_I2C_KB, 0x1D, 0x0F);  // KP_GPIO1: rows 0-3 in the matrix
  tpI2cWrite8(TP_I2C_KB, 0x1E, 0xFF);  // KP_GPIO2: cols 0-7
  tpI2cWrite8(TP_I2C_KB, 0x1F, 0x03);  // KP_GPIO3: cols 8-9
  for (int i = 0; i < 16; i++) {       // empty the FIFO
    if (tpI2cRead8(TP_I2C_KB, 0x04) <= 0) break;
  }
  tpI2cWrite8(TP_I2C_KB, 0x02, 0x1F);  // INT_STAT: clear
  tpI2cWrite8(TP_I2C_KB, 0x01, 0x01);  // CFG: key event interrupt on
}

// One key event: >0 = (pressed ? 0x80 : 0) | key number (row * 10 + col + 1); 0 = none.
static uint8_t tpKbEvent() {
  if (!gTpKbOk) return 0;
  const int cnt = tpI2cRead8(TP_I2C_KB, 0x03);
  if (cnt <= 0 || (cnt & 0x0F) == 0) {
    tpI2cWrite8(TP_I2C_KB, 0x02, 0x01);
    return 0;
  }
  const int ev = tpI2cRead8(TP_I2C_KB, 0x04);
  if ((cnt & 0x0F) <= 1) tpI2cWrite8(TP_I2C_KB, 0x02, 0x01);
  return ev < 0 ? 0 : (uint8_t)ev;
}

// ---- wheel + buttons (interrupts count and wake loop()) ---------------------------------------
static volatile int32_t gTpRotCount = 0;  // quarter steps
static volatile uint8_t gTpRotState = 0;
static volatile bool gTpInputIrq = false;
static TaskHandle_t gTpLoopTask = nullptr;  // loop()'s task, woken by the input interrupts

static void IRAM_ATTR tpWakeFromIsr() {
  gTpInputIrq = true;
  if (gTpLoopTask) {
    BaseType_t woken = pdFALSE;
    vTaskNotifyGiveFromISR(gTpLoopTask, &woken);
    if (woken) portYIELD_FROM_ISR();
  }
}
static void IRAM_ATTR tpRotIsr() {
  // Full quadrature table: +1 / -1 per valid transition, 0 for bounces.
  static const int8_t T[16] = {0, -1, 1, 0, 1, 0, 0, -1, -1, 0, 0, 1, 0, 1, -1, 0};
  const uint8_t s = (uint8_t)((digitalRead(TP_ROT_A) ? 2 : 0) | (digitalRead(TP_ROT_B) ? 1 : 0));
  gTpRotCount += T[(gTpRotState << 2) | s];
  gTpRotState = s;
  tpWakeFromIsr();
}
static void IRAM_ATTR tpKbIsr() {
  gTpKbIrq = true;
  tpWakeFromIsr();
}
static void IRAM_ATTR tpBtnIsr() { tpWakeFromIsr(); }

// Wheel steps since the last call (one detent = 4 quarter steps).
static int tpTakeWheelSteps() {
  static int32_t acc = 0;
  noInterrupts();
  const int32_t c = gTpRotCount;
  gTpRotCount = 0;
  interrupts();
  acc += c;
  int steps = 0;
  while (acc >= 4) { steps++; acc -= 4; }
  while (acc <= -4) { steps--; acc += 4; }
  return steps;
}

// ---- battery: BQ27220 gauge + BQ25896 charger --------------------------------------------------
struct TpPower {
  bool gaugeOk;
  bool pmuOk;
  int16_t mv;       // -1 unknown
  int16_t ma;       // signed, discharge negative
  int16_t pct;      // -1 unknown
  int32_t toEmptyMin;  // -1 unknown
  bool vbus;
  uint8_t chg;      // 0 not charging, 1 pre, 2 fast, 3 done
};
static TpPower gTpPower = {false, false, -1, 0, -1, -1, false, 0};
static uint32_t gTpPowerAt = 0;

static bool tpGaugeWord(uint8_t reg, uint16_t* v) {
  uint8_t b[2];
  if (!tpI2cRead(TP_I2C_GAUGE, reg, b, 2)) return false;
  *v = (uint16_t)(b[0] | (b[1] << 8));
  return true;
}

static void tpPowerRead() {
  uint16_t w;
  if (gTpPower.gaugeOk) {
    if (tpGaugeWord(0x08, &w)) gTpPower.mv = (int16_t)w;
    if (tpGaugeWord(0x0C, &w)) gTpPower.ma = (int16_t)w;
    if (tpGaugeWord(0x2C, &w)) gTpPower.pct = (int16_t)(w > 100 ? 100 : w);
    if (tpGaugeWord(0x16, &w)) gTpPower.toEmptyMin = w == 0xFFFF ? -1 : (int32_t)w;
    // 3.0.9: a BQ27220 that has not learned the cell (the firmware writes it no design capacity)
    // can report 0% State-of-Charge while its own voltage shows a healthy charge. When the gauge's
    // SoC is contradicted by its voltage, fall back to the single-cell LiPo curve so the pager, the
    // app and the BT-update auto-arm gate don't act on a false 0; the runtime estimate is then
    // unknown rather than a misleading 0. A genuinely near-flat cell (mv < 3300) is left at its low
    // reading, so the low-battery protection still holds.
    if (gTpPower.pct <= 0 && gTpPower.mv >= 3300) {
      gTpPower.pct = (int16_t)(batteryPercentFromMv((float)gTpPower.mv) + 0.5f);
      gTpPower.toEmptyMin = -1;
    }
  }
  if (gTpPower.pmuOk) {
    const int st = tpI2cRead8(TP_I2C_PMU, 0x0B);
    if (st >= 0) gTpPower.chg = (uint8_t)((st >> 3) & 3);
    const int bus = tpI2cRead8(TP_I2C_PMU, 0x11);
    if (bus >= 0) gTpPower.vbus = (bus & 0x80) != 0;
  }
}

// configure = false (safe start): only find the chips and read them, write nothing.
static void tpPowerBegin(bool configure) {
  gTpPower.gaugeOk = tpI2cPresent(TP_I2C_GAUGE);
  gTpPower.pmuOk = tpI2cPresent(TP_I2C_PMU);
  if (gTpPower.pmuOk && configure) {
    // LilyGoLib's initPMU() sets the charge voltage and the fast charge current, and nothing else.
    // 2.1's first pager build also reset the charger's registers (REG14 REG_RST) first; LilyGoLib
    // does not, and a register reset drops the input current limit the charger picked for the USB
    // port back to its default, so it is gone. Watchdog off is kept: with it on, the charger resets
    // its own registers every 40 s.
    int r = tpI2cRead8(TP_I2C_PMU, 0x07);
    if (r >= 0) tpI2cWrite8(TP_I2C_PMU, 0x07, (uint8_t)(r & ~0x30));               // WATCHDOG = off
    r = tpI2cRead8(TP_I2C_PMU, 0x06);
    if (r >= 0) tpI2cWrite8(TP_I2C_PMU, 0x06, (uint8_t)((r & 0x03) | (28 << 2)));   // 3840 + 28 * 16 = 4288 mV
    r = tpI2cRead8(TP_I2C_PMU, 0x04);
    if (r >= 0) tpI2cWrite8(TP_I2C_PMU, 0x04, (uint8_t)((r & 0x80) | 11));          // 11 * 64 = 704 mA
    r = tpI2cRead8(TP_I2C_PMU, 0x02);
    if (r >= 0) tpI2cWrite8(TP_I2C_PMU, 0x02, (uint8_t)(r | 0x40));                 // ADC continuous (VBUS_GD)
  }
  tpPowerRead();
  gTpPowerAt = millis();
}

static void tpPowerPoll(uint32_t now) {
  if (now - gTpPowerAt < 10000) return;
  gTpPowerAt = now;
  tpPowerRead();
}
static uint32_t tpPowerNextMs(uint32_t now) {
  const uint32_t d = now - gTpPowerAt;
  return d >= 10000 ? 0 : 10000 - d;
}
static bool tpOnUsb() { return gTpPower.vbus; }
static bool tpCharging() { return gTpPower.chg == 1 || gTpPower.chg == 2; }

// ---- start-up / power-down -------------------------------------------------------------------
// setup() brings the pager up in two parts so the screen can come on between them (tpSetup):
// tpRailsBegin(): backlight off, the SPI chip selects high, I2C, the expander's rails, SPI.
// tpDevicesBegin(): the unused LoRa radio asleep, the keyboard, the wheel, the battery chips.
// Each step reports to `stage` first, so a reset during it is named on the next start.
static void tpRailsBegin() {
  gTpLoopTask = xTaskGetCurrentTaskHandle();
  pinMode(TP_DISP_BL, OUTPUT);
  digitalWrite(TP_DISP_BL, LOW);
  pinMode(TP_KB_BL, OUTPUT);
  digitalWrite(TP_KB_BL, LOW);
  const uint8_t cs[] = {TP_LORA_CS, TP_LORA_RST, TP_NFC_CS, TP_SD_CS, TP_DISP_CS};
  for (uint8_t p : cs) {
    pinMode(p, OUTPUT);
    digitalWrite(p, HIGH);
  }
  pinMode(TP_DISP_DC, OUTPUT);
  Wire.begin(TP_SDA, TP_SCL, 400000);
  gTpXOk = tpI2cPresent(TP_I2C_XL9555);
  if (gTpXOk) {
    // LilyGoLib's order, one pin at a time with 1 ms between: keyboard reset released, LoRa
    // (asleep below), keyboard, GPIO, SD on. Off: GPS, haptics driver, audio amp, NFC (powered only
    // while the reader runs).
    const struct { uint8_t pin; bool on; } rails[] = {
        {TPX_KB_RST, true}, {TPX_LORA_EN, true}, {TPX_GPS_EN, false}, {TPX_DRV_EN, false},
        {TPX_AMP_EN, false}, {TPX_NFC_EN, false}, {TPX_KB_EN, true}, {TPX_GPIO_EN, true},
        {TPX_SD_EN, true}};
    for (const auto& r : rails) {
      tpxOut(r.pin, r.on);
      delay(1);
    }
    tpxMode(TPX_SD_PULLEN, false);
    tpxMode(TPX_SD_DET, false);
  }
  delay(20);
  SPI.begin(TP_SCK, TP_MISO, TP_MOSI);
}

static void tpDevicesBegin(void (*stage)(uint8_t), bool safe) {
  stage(3);  // TPS_RADIO
  tpLoraSleep();
  stage(4);  // TPS_KEYS
  tpKbBegin();
  pinMode(TP_KB_INT, INPUT_PULLUP);
  attachInterrupt(TP_KB_INT, tpKbIsr, FALLING);
  pinMode(TP_ROT_A, INPUT_PULLUP);
  pinMode(TP_ROT_B, INPUT_PULLUP);
  pinMode(TP_ROT_PRESS, INPUT_PULLUP);
  pinMode(TP_BOOT, INPUT_PULLUP);
  gTpRotState = (uint8_t)((digitalRead(TP_ROT_A) ? 2 : 0) | (digitalRead(TP_ROT_B) ? 1 : 0));
  attachInterrupt(TP_ROT_A, tpRotIsr, CHANGE);
  attachInterrupt(TP_ROT_B, tpRotIsr, CHANGE);
  attachInterrupt(TP_ROT_PRESS, tpBtnIsr, CHANGE);
  attachInterrupt(TP_BOOT, tpBtnIsr, CHANGE);
  stage(5);  // TPS_CHARGER
  tpPowerBegin(!safe);
}

static void tpNfcPower(bool on) {
  if (gTpXOk) tpxOut(TPX_NFC_EN, on);
}

static bool tpSdInserted() {
  if (!gTpXOk) return true;  // unknown: try the card
  const int v = tpxRead(TPX_SD_DET);
  return v != 1;             // LilyGoLib treats SD_DET high as "no card"
}

#endif  // MM_TPAGER
