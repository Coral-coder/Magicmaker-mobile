// tpager_gps.h - the pager's GPS, for the patron count's position (MM_TPAGER builds only).
//
// The T-LoRa Pager's u-blox GPS (the arduino-esp32 "lilygo_tlora_pager" variant and LilyGoLib):
// UART at 38400 baud, ESP32 RX on GPIO4 (GPS_RX), TX on GPIO12 (GPS_TX); power on the XL9555's
// GPS_EN (4), reset on GPS_RST (7, high = running). Only $..RMC sentences are read: position,
// fix status and UTC time. The GPS is powered only while a patron count wants a position.
#pragma once

#include "tpager_hw.h"

#if MM_TPAGER

static const uint8_t  GPS_PIN_RX = 4, GPS_PIN_TX = 12;
static const uint32_t GPS_BAUD = 38400;

static bool     gGpsOn = false;
static bool     gGpsFix = false;     // the last RMC had status A
static double   gGpsLat = 0, gGpsLon = 0;
static uint32_t gGpsFixAt = 0;       // millis() of the last fix
static int64_t  gGpsUtcMs = -1;      // Unix ms of the last RMC with a date (-1: none)
static uint32_t gGpsUtcAt = 0;
static char     gGpsLine[100];
static uint8_t  gGpsLen = 0;

static void gpsPower(bool on) {
  if (on == gGpsOn) return;
  gGpsOn = on;
  if (on) {
    tpxMode(TPX_GPS_EN, true);
    tpxMode(TPX_GPS_RST, true);
    tpxWrite(TPX_GPS_RST, true);
    tpxWrite(TPX_GPS_EN, true);
    Serial1.setRxBufferSize(2048);
    Serial1.begin(GPS_BAUD, SERIAL_8N1, GPS_PIN_RX, GPS_PIN_TX);
    gGpsLen = 0;
  } else {
    Serial1.end();
    tpxWrite(TPX_GPS_EN, false);
    gGpsFix = false;
  }
}

// ddmm.mmmm + hemisphere to degrees.
static bool gpsDeg(const char* v, const char* hemi, double* out) {
  if (!v[0] || !hemi[0]) return false;
  const double raw = atof(v);
  const int deg = (int)(raw / 100);
  double d = deg + (raw - deg * 100) / 60.0;
  if (hemi[0] == 'S' || hemi[0] == 'W') d = -d;
  *out = d;
  return true;
}

static int64_t gpsDaysFromCivil(int y, unsigned m, unsigned d) {
  y -= m <= 2;
  const int era = (y >= 0 ? y : y - 399) / 400;
  const unsigned yoe = (unsigned)(y - era * 400);
  const unsigned doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
  const unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
  return (int64_t)era * 146097 + (int64_t)doe - 719468;
}

static void gpsSentence(uint32_t now) {
  // $GNRMC,hhmmss.ss,A,llll.ll,a,yyyyy.yy,a,x.x,x.x,ddmmyy,...*hh
  if (gGpsLen < 7 || gGpsLine[0] != '$' || strncmp(gGpsLine + 3, "RMC", 3) != 0) return;
  char* star = strchr(gGpsLine, '*');
  if (!star) return;
  uint8_t sum = 0;
  for (const char* p = gGpsLine + 1; p < star; p++) sum ^= (uint8_t)*p;
  if (strtoul(star + 1, nullptr, 16) != sum) return;
  *star = '\0';
  const char* f[13] = {nullptr};
  uint8_t nf = 0;
  char* p = gGpsLine;
  while (nf < 13) {
    f[nf++] = p;
    char* c = strchr(p, ',');
    if (!c) break;
    *c = '\0';
    p = c + 1;
  }
  if (nf < 10) return;
  const char* tm = f[1];
  const char* dt = f[9];
  if (strlen(tm) >= 6 && strlen(dt) == 6) {
    const int hh = (tm[0] - '0') * 10 + (tm[1] - '0'), mi = (tm[2] - '0') * 10 + (tm[3] - '0');
    const double ss = atof(tm + 4);
    const int dd = (dt[0] - '0') * 10 + (dt[1] - '0'), mo = (dt[2] - '0') * 10 + (dt[3] - '0');
    const int yy = 2000 + (dt[4] - '0') * 10 + (dt[5] - '0');
    if (mo >= 1 && mo <= 12 && dd >= 1 && dd <= 31) {
      gGpsUtcMs = (gpsDaysFromCivil(yy, (unsigned)mo, (unsigned)dd) * 86400LL + hh * 3600LL + mi * 60LL) * 1000LL +
                  (int64_t)(ss * 1000.0);
      gGpsUtcAt = now;
    }
  }
  double lat, lon;
  if (f[2][0] == 'A' && gpsDeg(f[3], f[4], &lat) && gpsDeg(f[5], f[6], &lon)) {
    gGpsFix = true;
    gGpsLat = lat;
    gGpsLon = lon;
    gGpsFixAt = now;
  } else {
    gGpsFix = false;
  }
}

static void gpsService(uint32_t now) {
  if (!gGpsOn) return;
  int budget = 2048;
  while (budget-- > 0 && Serial1.available() > 0) {
    const char c = (char)Serial1.read();
    if (c == '\r') continue;
    if (c == '\n') {
      gGpsLine[gGpsLen] = '\0';
      gpsSentence(now);
      gGpsLen = 0;
      continue;
    }
    if (c == '$') gGpsLen = 0;
    if (gGpsLen < sizeof(gGpsLine) - 1) gGpsLine[gGpsLen++] = c;
  }
}

// A fix no older than maxAgeMs.
static bool gpsFresh(uint32_t now, uint32_t maxAgeMs) { return gGpsOn && gGpsFix && now - gGpsFixAt <= maxAgeMs; }

// Unix ms from the GPS clock (-1: no time yet).
static int64_t gpsUtcMs(uint32_t now) {
  if (gGpsUtcMs < 0 || now - gGpsUtcAt > 3600000UL) return -1;
  return gGpsUtcMs + (int64_t)(now - gGpsUtcAt);
}

#endif  // MM_TPAGER
