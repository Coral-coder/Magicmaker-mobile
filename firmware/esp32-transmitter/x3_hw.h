// x3_hw.h - Xteink X3 (ESP32-C3) pins and battery gauge (MM_X3 builds only).
//
// Included by the sketch before its heartbeat code (the battery readings), and by x3_app.h.
//
// Pins (Free-Ink freeink-sdk BoardConfig / InputManager, CrossPoint HalGPIO):
//   e-paper SPI   SCLK 8, MOSI 10, CS 21, DC 4, RST 5, BUSY 6 (BUSY HIGH = idle)
//   SD card       MISO 7, CS 12 (shares SCLK / MOSI), GPIO13 = the card's power, HIGH = on
//   I2C           SDA 20, SCL 0: BQ27220 gauge 0x55 (also DS3231 0x68, QMI8658 0x6B, unused here)
//   buttons       ADC GPIO1: BACK / CONFIRM / LEFT / RIGHT, ADC GPIO2: UP / DOWN (resistor
//                 ladders), GPIO3: POWER (pull-up, LOW = pressed; the deep-sleep wake)
// The X3 has no USB-detect pin: charging is read from the gauge's current.
#pragma once

#if MM_X3

#include <Wire.h>

static const uint8_t X3_I2C_SDA = 20, X3_I2C_SCL = 0;
static const uint8_t X3_I2C_GAUGE = 0x55;

struct X3Power {
  bool    gaugeOk;
  int16_t mv;          // -1 unknown
  int16_t ma;          // signed: positive charging, negative discharging
  int16_t pct;         // -1 unknown
  int32_t toEmptyMin;  // -1 unknown / not discharging
};
static X3Power gX3Power = {false, -1, 0, -1, -1};
static uint32_t gX3PowerAt = 0;

static bool x3GaugeWord(uint8_t reg, uint16_t* v) {
  Wire.beginTransmission(X3_I2C_GAUGE);
  Wire.write(reg);
  if (Wire.endTransmission(false) != 0) return false;
  if (Wire.requestFrom((int)X3_I2C_GAUGE, 2) != 2) return false;
  const uint8_t lo = (uint8_t)Wire.read(), hi = (uint8_t)Wire.read();
  *v = (uint16_t)(lo | (hi << 8));
  return true;
}

// BQ27220 standard commands: Voltage 0x08 (mV), Current 0x0C (mA, signed), TimeToEmpty 0x16 (min,
// 0xFFFF when not discharging), StateOfCharge 0x2C (%).
static void x3PowerRead() {
  if (!gX3Power.gaugeOk) return;
  uint16_t w;
  if (x3GaugeWord(0x08, &w)) gX3Power.mv = (int16_t)w;
  if (x3GaugeWord(0x0C, &w)) gX3Power.ma = (int16_t)w;
  if (x3GaugeWord(0x2C, &w)) gX3Power.pct = (int16_t)(w > 100 ? 100 : w);
  if (x3GaugeWord(0x16, &w)) gX3Power.toEmptyMin = w == 0xFFFF ? -1 : (int32_t)w;
}

static void x3PowerBegin() {
  Wire.beginTransmission(X3_I2C_GAUGE);
  gX3Power.gaugeOk = Wire.endTransmission() == 0;
  x3PowerRead();
  gX3PowerAt = millis();
}
static void x3PowerPoll(uint32_t now) {
  if (now - gX3PowerAt < 10000) return;
  gX3PowerAt = now;
  x3PowerRead();
}
static uint32_t x3PowerNextMs(uint32_t now) {
  const uint32_t d = now - gX3PowerAt;
  return d >= 10000 ? 0 : 10000 - d;
}
static bool x3Charging() { return gX3Power.gaugeOk && gX3Power.ma > 0; }

#endif  // MM_X3
