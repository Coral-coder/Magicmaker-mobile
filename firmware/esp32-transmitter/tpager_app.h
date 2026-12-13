// tpager_app.h - the LilyGO T-LoRa Pager's own interface (MM_TPAGER builds only).
//
// Included by the sketch after its globals (gEngine, gHub, gDb, gClock, gCmdQueue, gShadow, ...).
// Everything here runs in loop()'s task. What the pager does goes through the same command queue
// as the phone's writes, so the engine, the hub and STATUS see one set of rules.
//
// Pages: HOME (status + menu), LIBRARY (the hub's patterns: send / loop), PROGRAMS (keep-awake,
// TX loop, wand loop), SCANNER (hub scanner switch, SD log, heard list), NFC (band reader),
// DEVICES (hub, phones), SETTINGS, INFO (boot readout: flash, PSRAM, 32 kHz crystal).
//
// Input: wheel = move / change a value; wheel press or Enter = select; BOOT or Backspace = back.
// Letters on LIBRARY filter the list. Any input while the screen is dark only lights it.
#pragma once

#if MM_TPAGER

#include <Preferences.h>
#include <esp_flash.h>
#include <esp_partition.h>
#include <esp_ota_ops.h>
#include <soc/rtc.h>
#include <driver/rtc_io.h>
#include "tpager_hw.h"
#include "tpager_display.h"
#include "tpager_sd.h"
#include "tpager_nfc.h"

// ---- settings (NVS "mmpager") ------------------------------------------------------------------
struct TpSettings {
  uint8_t  bl;         // backlight 1..16
  uint16_t tmoS;       // screen timeout (s), 0 = never
  bool     kbBl;       // keyboard backlight while the screen is lit
  bool     flip;       // screen turned 180 degrees
  bool     revWheel;   // wheel direction
  bool     sdLog;      // heard packets / tags to the SD card
  uint16_t wakeMs, cmdMs, starMs;  // transmit timing at boot (the phone's values replace them on link)
  uint8_t  power;      // beacon power 0..3
  bool     interleave;
  uint32_t loopMs;     // TX / wand loop interval
};
static TpSettings gTp;
static Preferences gTpPrefs;
static bool gTpPrefsOk = false;
static const uint16_t TP_TIMEOUTS[] = {10, 30, 60, 120, 300, 0};

static void tpLoadSettings(RelaySettings& d, uint32_t& loopMs) {
  gTpPrefsOk = gTpPrefs.begin("mmpager", false);
  gTp.bl = 10; gTp.tmoS = 30; gTp.kbBl = false; gTp.flip = false; gTp.revWheel = false; gTp.sdLog = true;
  gTp.wakeMs = d.wakeMs; gTp.cmdMs = d.cmdMs; gTp.starMs = d.starMs; gTp.power = d.powerLevel;
  gTp.interleave = d.interleave; gTp.loopMs = loopMs;
  if (gTpPrefsOk) {
    gTp.bl = gTpPrefs.getUChar("bl", gTp.bl);
    gTp.tmoS = gTpPrefs.getUShort("tmo", gTp.tmoS);
    gTp.kbBl = gTpPrefs.getBool("kbbl", gTp.kbBl);
    gTp.flip = gTpPrefs.getBool("flip", gTp.flip);
    gTp.revWheel = gTpPrefs.getBool("rev", gTp.revWheel);
    gTp.sdLog = gTpPrefs.getBool("sd", gTp.sdLog);
    gTp.wakeMs = gTpPrefs.getUShort("wake", gTp.wakeMs);
    gTp.cmdMs = gTpPrefs.getUShort("cmd", gTp.cmdMs);
    gTp.starMs = gTpPrefs.getUShort("star", gTp.starMs);
    gTp.power = gTpPrefs.getUChar("pwr", gTp.power);
    gTp.interleave = gTpPrefs.getBool("il", gTp.interleave);
    gTp.loopMs = gTpPrefs.getUInt("loop", gTp.loopMs);
  }
  if (gTp.bl < 1 || gTp.bl > 16) gTp.bl = 10;
  if (gTp.power > 3) gTp.power = 3;
  d.wakeMs = gTp.wakeMs; d.cmdMs = gTp.cmdMs; d.starMs = gTp.starMs;
  d.powerLevel = gTp.power; d.interleave = gTp.interleave;
  loopMs = gTp.loopMs;
}

static void tpSaveSettings() {
  if (!gTpPrefsOk) return;
  gTpPrefs.putUChar("bl", gTp.bl);
  gTpPrefs.putUShort("tmo", gTp.tmoS);
  gTpPrefs.putBool("kbbl", gTp.kbBl);
  gTpPrefs.putBool("flip", gTp.flip);
  gTpPrefs.putBool("rev", gTp.revWheel);
  gTpPrefs.putBool("sd", gTp.sdLog);
  gTpPrefs.putUShort("wake", gTp.wakeMs);
  gTpPrefs.putUShort("cmd", gTp.cmdMs);
  gTpPrefs.putUShort("star", gTp.starMs);
  gTpPrefs.putUChar("pwr", gTp.power);
  gTpPrefs.putBool("il", gTp.interleave);
  gTpPrefs.putUInt("loop", gTp.loopMs);
}
static uint32_t gTpSaveAt = 0;  // a change waits this long before the write (0: none pending)
static void tpSaveSoon(uint32_t now) { gTpSaveAt = now + 2000; if (!gTpSaveAt) gTpSaveAt = 1; }

// ---- boot readout -----------------------------------------------------------------------------
struct TpBootInfo {
  uint32_t flashJedec;     // JEDEC id (0: read failed)
  uint32_t flashDetected;  // bytes, from the JEDEC capacity byte
  uint32_t flashConfigured;// the image header's size
  uint32_t psram;          // bytes (0: none found)
  int8_t   xtal32k;        // 1 found, 0 not found
  uint32_t xtalCal;        // rtc_clk_cal() result (period in us, Q13.19), 0: no clock
  char     runPart[17];    // running app partition label
  uint32_t runAddr;
  bool     launcher;       // a "test" app partition (M5 Launcher's own) exists
  bool     otaOk;          // an update slot that is not the running one, same layout as ours
};
static TpBootInfo gTpBoot;

// ---- start trace: which step a reset stopped, kept in RTC memory across resets ----------------
// Every start step writes its number here first. After a reset that was not a power-on (a crash,
// a watchdog, a brownout), the number still there names the step that never finished; the screen
// shows it on the next start. Two such resets in a row: a safe start that skips the charger
// setup, the crystal check, the SD log and the scanner, until a power-on (the step that crashed is
// then shown, so it can be fixed). A start counts as good after 10 s in loop().
enum : uint8_t {
  TPS_NONE = 0, TPS_RAILS, TPS_SCREEN, TPS_RADIO, TPS_KEYS, TPS_CHARGER, TPS_SETTINGS, TPS_CHIPINFO,
  TPS_XTAL, TPS_LIBRARY, TPS_SDLOG, TPS_STORAGE, TPS_BLE, TPS_HUB, TPS_LOOP, TPS_OK, TPS_COUNT
};
static const char* const TPS_NAME[TPS_COUNT] = {
  "NONE", "I2C AND POWER RAILS", "SCREEN", "LORA RADIO SLEEP", "KEYBOARD AND WHEEL",
  "CHARGER AND BATTERY", "SAVED SETTINGS", "FLASH AND PSRAM", "32 KHZ CRYSTAL", "LIBRARY MEMORY",
  "SD CARD", "LIBRARY STORAGE", "BLUETOOTH", "HUB", "FIRST 10 SECONDS", "OK"};
static const uint32_t TPS_MAGIC = 0x4D4D5054;  // "MMPT"
struct TpTrace {
  uint32_t magic;
  uint8_t stage;   // the step running now (TPS_OK once the start counted as good)
  uint8_t fails;   // starts in a row that a reset stopped
  uint8_t safe;    // this start runs safe
  uint8_t spare;
};
static RTC_NOINIT_ATTR TpTrace gTpTrace;
static uint8_t gTpLastStage = TPS_NONE;     // the step the last start stopped at (TPS_NONE: it did not stop)
static esp_reset_reason_t gTpResetReason = ESP_RST_UNKNOWN;
static bool gTpSafe = false;
static bool gTpTraceDone = false;

static const char* tpResetName(esp_reset_reason_t r) {
  switch (r) {
    case ESP_RST_POWERON: return "POWER ON";
    case ESP_RST_SW: return "RESTART";
    case ESP_RST_PANIC: return "CRASH";
    case ESP_RST_INT_WDT: return "INTERRUPT WATCHDOG";
    case ESP_RST_TASK_WDT: return "TASK WATCHDOG";
    case ESP_RST_WDT: return "WATCHDOG";
    case ESP_RST_DEEPSLEEP: return "WAKE";
    case ESP_RST_BROWNOUT: return "LOW VOLTAGE";
    case ESP_RST_EXT: return "RESET PIN";
    default: return "OTHER";
  }
}

static void tpTraceBegin() {
  gTpResetReason = esp_reset_reason();
  const bool kept = gTpTrace.magic == TPS_MAGIC && gTpResetReason != ESP_RST_POWERON &&
                    gTpTrace.stage < TPS_COUNT;
  if (!kept) {
    memset(&gTpTrace, 0, sizeof(gTpTrace));
    gTpTrace.magic = TPS_MAGIC;
  }
  const bool stopped = kept && gTpTrace.stage != TPS_NONE && gTpTrace.stage != TPS_OK;
  gTpLastStage = stopped ? gTpTrace.stage : TPS_NONE;
  if (stopped) {
    if (gTpTrace.fails < 250) gTpTrace.fails++;
  } else if (!(kept && gTpTrace.safe)) {
    gTpTrace.fails = 0;  // a good start, or a power-on; a good safe start stays safe
  }
  gTpSafe = gTpTrace.fails >= 2;
  gTpTrace.safe = gTpSafe ? 1 : 0;
  gTpTrace.stage = TPS_NONE;
  Serial.printf("[pager] start: reset %s, last start %s%s\n", tpResetName(gTpResetReason),
                stopped ? "stopped at " : "ok", stopped ? TPS_NAME[gTpLastStage] : "");
}

static void tpStage(uint8_t st) {
  gTpTrace.stage = st;
  Serial.printf("[pager] step %u %s\n", (unsigned)st, st < TPS_COUNT ? TPS_NAME[st] : "?");
  Serial.flush();
  if (gTpdOk && st < TPS_COUNT) {
    tpdLinef(9, TPC_DIM, "STARTING: %s", TPS_NAME[st]);
    tpdFlush();
  }
}

// loop(): after 10 s the start counts as good.
static void tpTraceService(uint32_t now) {
  if (gTpTraceDone || now < 10000) return;
  gTpTraceDone = true;
  gTpTrace.stage = TPS_OK;
  Serial.println("[pager] start ok");
}

// The 32.768 kHz crystal on XTAL_32K_P/N (GPIO15/16): start it and time it against the main
// crystal. No oscillation: the calibration times out and returns 0. Stopped again afterwards
// (this build keeps the internal RC slow clock; the readout says what the hardware has).
static void tpCheck32k() {
  rtc_clk_32k_enable(true);
  uint32_t cal = 0;
  for (int i = 0; i < 8 && cal == 0; i++) {
    delay(100);
    cal = rtc_clk_cal(RTC_CAL_32K_XTAL, 100);
  }
  rtc_clk_32k_enable(false);
  const float us = cal / 524288.0f;  // Q13.19 microseconds; 30.52 us at 32.768 kHz
  gTpBoot.xtalCal = cal;
  gTpBoot.xtal32k = (cal != 0 && us > 29.0f && us < 32.0f) ? 1 : 0;
  Serial.printf("[pager] 32.768 kHz crystal: %s (cal %lu)\n", gTpBoot.xtal32k ? "found" : "not found",
                (unsigned long)cal);
}

static void tpReadBootInfo() {
  memset(&gTpBoot, 0, sizeof(gTpBoot));
  uint32_t id = 0;
  if (esp_flash_read_id(nullptr, &id) == ESP_OK) {
    gTpBoot.flashJedec = id;
    const uint8_t capByte = (uint8_t)(id & 0xFF);
    if (capByte >= 0x10 && capByte <= 0x20) gTpBoot.flashDetected = 1UL << capByte;
  }
  gTpBoot.flashConfigured = ESP.getFlashChipSize();
  gTpBoot.psram = ESP.getPsramSize();
  const esp_partition_t* run = esp_ota_get_running_partition();
  if (run) {
    strncpy(gTpBoot.runPart, run->label, sizeof(gTpBoot.runPart) - 1);
    gTpBoot.runAddr = run->address;
  }
  gTpBoot.launcher = esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_APP_TEST, nullptr) != nullptr;
  const esp_partition_t* next = esp_ota_get_next_update_partition(nullptr);
  gTpBoot.otaOk = !gTpBoot.launcher && run && next && next != run && next->size == run->size &&
                  (run->subtype == ESP_PARTITION_SUBTYPE_APP_OTA_0 || run->subtype == ESP_PARTITION_SUBTYPE_APP_OTA_1);
  Serial.printf("[pager] flash JEDEC %06lX: %lu MB detected, %lu MB in the image header\n",
                (unsigned long)gTpBoot.flashJedec, (unsigned long)(gTpBoot.flashDetected >> 20),
                (unsigned long)(gTpBoot.flashConfigured >> 20));
  Serial.printf("[pager] PSRAM %lu KB\n", (unsigned long)(gTpBoot.psram >> 10));
  Serial.printf("[pager] running %s at 0x%lX, launcher layout %d, BT update %s\n", gTpBoot.runPart,
                (unsigned long)gTpBoot.runAddr, gTpBoot.launcher ? 1 : 0, gTpBoot.otaOk ? "ok" : "off");
}

// ---- commands (the same parser as the phone's CMD writes) ---------------------------------------
static const char* gTpLastErr = nullptr;
static bool tpCommand(const char* json) {
  RelayShadow sh;
  memset(&sh, 0, sizeof(sh));
  sh.hasBattery = true;
  sh.hasHubScan = true;
  sh.haveTxLoopPacket = gEngine.txLoop.len > 0;
  sh.haveWandLoopPacket = gEngine.wandLoop.len > 0;
  ChipCmd cmd;
  RelayReply reply;
  if (!relayParseCommand(json, strlen(json), sh, cmd, reply)) {
    gTpLastErr = reply.ok ? nullptr : "REFUSED";
    return false;
  }
  cmd.conn = HUB_CONN_NONE;
  if (xQueueSend(gCmdQueue, &cmd, 0) != pdTRUE) {
    gTpLastErr = "BUSY";
    return false;
  }
  if (cmd.flags & RELAY_CMDF_PACKET) {
    if (cmd.type == RELAY_CMD_TX_LOOP) gShadow.haveTxLoopPacket = true;
    if (cmd.type == RELAY_CMD_WAND_LOOP) gShadow.haveWandLoopPacket = true;
  }
  gTpLastErr = nullptr;
  return true;
}

static void tpHex(char* out, const uint8_t* p, uint8_t n) {
  static const char H[] = "0123456789ABCDEF";
  for (uint8_t i = 0; i < n; i++) { out[2 * i] = H[p[i] >> 4]; out[2 * i + 1] = H[p[i] & 15]; }
  out[2 * n] = '\0';
}

// Sends / loops a packet. label may be "".
static void tpSendPacket(const uint8_t* p, uint8_t n) {
  char hex[2 * 31 + 1], json[120];
  tpHex(hex, p, n);
  snprintf(json, sizeof(json), "{\"action\":\"transmit\",\"hex\":\"%s\"}", hex);
  tpCommand(json);
}
static void tpLoopPacket(const uint8_t* p, uint8_t n, const char* label) {
  char hex[2 * 31 + 1], safe[40], json[200];
  tpHex(hex, p, n);
  uint8_t j = 0;
  for (const char* s = label; s && *s && j < sizeof(safe) - 1; s++) {
    const char c = *s;
    if (c >= 32 && c < 127 && c != '"' && c != '\\') safe[j++] = c;
  }
  safe[j] = '\0';
  const bool wand = relayPacketKind(p, n) == RELAY_KIND_WAND;
  snprintf(json, sizeof(json), "{\"action\":\"%s\",\"enabled\":true,\"hex\":\"%s\",\"label\":\"%s\",\"intervalMs\":%lu}",
           wand ? "wand_loop" : "tx_loop", hex, safe, (unsigned long)gTp.loopMs);
  tpCommand(json);
}

// ---- library (the hub's current records, NS_LIB) -----------------------------------------------
struct TpLib {
  uint32_t seq;
  uint8_t  len;
  uint8_t  kind;      // RelayKind
  uint8_t  pkt[29];
  char     label[37];
};
static TpLib*    gTpLib = nullptr;
static uint16_t  gTpLibN = 0, gTpLibCap = 0;
static FeedCursor gTpLibCur;
static bool      gTpLibBusy = false;    // a feed pass is running
static bool      gTpLibFull = false;    // the pass started from 0
static uint32_t  gTpLibSeq = 0;         // lastSeq the list matches
static uint32_t  gTpLibUntil = 0;       // the running pass stops at this seq

static void tpLibAlloc() {
  if (gTpLib) return;
  gTpLibCap = 8192;
  gTpLib = (TpLib*)heap_caps_malloc((size_t)gTpLibCap * sizeof(TpLib), MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
  if (!gTpLib) {
    gTpLibCap = 512;
    gTpLib = (TpLib*)malloc((size_t)gTpLibCap * sizeof(TpLib));
  }
  if (!gTpLib) gTpLibCap = 0;
}

static int tpLibFind(const uint8_t* p, uint8_t n) {
  for (uint16_t i = 0; i < gTpLibN; i++) {
    if (gTpLib[i].len == n && memcmp(gTpLib[i].pkt, p, n) == 0) return i;
  }
  return -1;
}

static void tpLibTake(const DbEntry& e) {
  Body b;
  RecordClass cls;
  if (!decodeBody(e.body, e.bodyLen, &b, &cls).ok()) return;
  if (b.key.ns != NS_LIB) return;
  int at = gTpLibFull ? -1 : tpLibFind(b.key.packet, b.key.len);
  if (cls == CLS_TOMBSTONE) {
    if (at >= 0) {
      memmove(&gTpLib[at], &gTpLib[at + 1], (size_t)(gTpLibN - at - 1) * sizeof(TpLib));
      gTpLibN--;
    }
    return;
  }
  if (at < 0) {
    if (gTpLibN >= gTpLibCap) return;
    at = gTpLibN++;
  }
  TpLib& t = gTpLib[at];
  t.seq = e.seq;
  t.len = b.key.len;
  memcpy(t.pkt, b.key.packet, b.key.len);
  t.kind = relayPacketKind(t.pkt, t.len);
  uint8_t j = 0;
  for (uint8_t i = 0; i < b.labelLen && j < sizeof(t.label) - 1; i++) {
    const uint8_t c = b.label[i];
    if (c >= 32 && c < 127) t.label[j++] = (char)c;
    else if (c >= 0xC0 && j > 0 && t.label[j - 1] != '?') t.label[j++] = '?';  // a non-ASCII letter
  }
  t.label[j] = '\0';
}

// A few entries per loop pass while the list is behind the DB.
static void tpLibService() {
  if (!gTpLib || gDb.state() != DB_READY) return;
  if (!gTpLibBusy) {
    const uint32_t last = gDb.lastSeq();
    if (last == gTpLibSeq) return;
    gTpLibFull = gTpLibSeq == 0 || last < gTpLibSeq;  // first pass, or the DB was reset
    if (gTpLibFull) gTpLibN = 0;
    gDb.feedBegin(&gTpLibCur, gTpLibFull ? 0 : gTpLibSeq, last);
    gTpLibUntil = last;
    gTpLibBusy = true;
  }
  FeedBudget bud = {48, 12000};
  for (;;) {
    DbEntry e;
    const uint8_t st = gDb.feedNext(&gTpLibCur, &bud, &e);
    if (st == DB_FEED_ENTRY) { tpLibTake(e); continue; }
    if (st == DB_FEED_YIELD) return;
    gTpLibBusy = false;
    if (st == DB_FEED_END) gTpLibSeq = gTpLibUntil;
    return;
  }
}

// ---- heard list (hub scanner) and NFC hooks ------------------------------------------------------
struct TpHeard {
  uint32_t at;
  int8_t   rssi;
  uint8_t  len;
  uint8_t  bytes[29];
  bool     show;
  bool     learned;
  uint16_t count;
};
static const uint8_t TP_HEARD = 24;
static TpHeard gTpHeard[TP_HEARD];  // newest first
static uint8_t gTpHeardN = 0;
static bool gTpDirty = true;        // redraw wanted

static int64_t tpWall(uint32_t now) {
  int64_t w;
  return gClock.wallMs(now, &w) ? w : -1;
}

static void tpOnHeard(const HsHeard& h, bool show, bool learned) {
  const uint32_t now = millis();
  int at = -1;
  for (uint8_t i = 0; i < gTpHeardN; i++) {
    if (gTpHeard[i].len == h.len && memcmp(gTpHeard[i].bytes, h.bytes, h.len) == 0) { at = i; break; }
  }
  TpHeard t;
  if (at >= 0) {
    t = gTpHeard[at];
    memmove(&gTpHeard[1], &gTpHeard[0], (size_t)at * sizeof(TpHeard));
    if (t.count < 0xFFFF) t.count++;
  } else {
    memset(&t, 0, sizeof(t));
    t.len = h.len;
    memcpy(t.bytes, h.bytes, h.len);
    t.count = 1;
    if (gTpHeardN < TP_HEARD) gTpHeardN++;
    memmove(&gTpHeard[1], &gTpHeard[0], (size_t)(gTpHeardN - 1) * sizeof(TpHeard));
  }
  t.at = now;
  t.rssi = h.rssi;
  t.show = show;
  t.learned = t.learned || learned;
  gTpHeard[0] = t;
  gTpDirty = true;
  sdlLog(now, tpWall(now), "ble", h.rssi, h.bytes, h.len, show, learned);
}
#undef MM_HEARD_HOOK
#define MM_HEARD_HOOK tpOnHeard

static void tpOnTag(const TpTag& t, bool isNew) {
  const uint32_t now = millis();
  sdlLog(now, tpWall(now), "nfc", 0, t.uid, t.uidLen, false, isNew);
  gTpDirty = true;
}

// ---- UI state ------------------------------------------------------------------------------------
enum TpPage : uint8_t { TP_HOME = 0, TP_LIBRARY, TP_PROGRAMS, TP_SCANNER, TP_NFC, TP_DEVICES, TP_SETTINGS, TP_INFO,
                        TP_ACTION };
static const char* const TP_MENU[] = {"LIBRARY", "PROGRAMS", "SCANNER", "NFC READER", "DEVICES", "SETTINGS", "INFO"};
static const uint8_t TP_MENU_N = 7;

static uint8_t  gTpPage = TP_HOME;
static uint8_t  gTpBack = TP_HOME;      // ACTION returns here
static int16_t  gTpSel = 0, gTpTop = 0;
static int16_t  gTpHomeSel = 0;
static char     gTpFilter[17] = "";
static bool     gTpLit = true;
static uint32_t gTpLastInput = 0;
static bool     gTpEditing = false;     // SETTINGS: the wheel changes the value
static bool     gTpOffArmed = false;    // SETTINGS: POWER OFF pressed once
static uint32_t gTpOffArmedAt = 0;
static bool     gTpOffRequest = false;  // the sketch turns the board off
static uint32_t gTpDrawAt = 0;
static char     gTpToast[41] = "";
static uint32_t gTpToastAt = 0;

// ACTION's packet (from LIBRARY or the heard list).
static uint8_t gTpActLen = 0;
static uint8_t gTpActPkt[29];
static char    gTpActLabel[37];

// Buttons (polled; the interrupts only wake loop()).
static bool gTpPressDown = false, gTpBootDown = false;
static uint32_t gTpPressAt = 0, gTpBootAt = 0;

static void tpToast(const char* s) {
  strncpy(gTpToast, s, sizeof(gTpToast) - 1);
  gTpToastAt = millis();
  gTpDirty = true;
}

static void tpLight(bool on) {
  if (on == gTpLit) return;
  gTpLit = on;
  if (on) {
    tpdWake();
    tpBacklight(gTp.bl);
    if (gTp.kbBl) digitalWrite(TP_KB_BL, HIGH);
    gTpDirty = true;
  } else {
    tpBacklight(0);
    digitalWrite(TP_KB_BL, LOW);
    tpdSleep();
  }
}

// ---- filtered library view ---------------------------------------------------------------------
static bool tpMatch(const TpLib& t) {
  if (!gTpFilter[0]) return true;
  char hay[2 * 29 + 40];
  char hex[2 * 29 + 1];
  tpHex(hex, t.pkt, t.len);
  snprintf(hay, sizeof(hay), "%s %s", t.label, hex);
  for (char* p = hay; *p; p++) *p = (char)toupper((unsigned char)*p);
  return strstr(hay, gTpFilter) != nullptr;
}
// The i-th entry of the filtered list, newest first; -1 when out of range. count: the total.
static int tpLibView(int16_t i, int* count) {
  int n = 0, found = -1;
  for (int k = (int)gTpLibN - 1; k >= 0; k--) {
    if (!tpMatch(gTpLib[k])) continue;
    if (n == i) found = k;
    n++;
  }
  if (count) *count = n;
  return found;
}

static const char* tpKindName(uint8_t k) {
  switch (k) {
    case RELAY_KIND_BAND: return "B";
    case RELAY_KIND_WAND: return "W";
    case RELAY_KIND_PING: return "P";
    default: return "?";
  }
}

static void tpListRow(uint8_t row, bool sel, const char* text) {
  char buf[TPD_COLS + 1];
  snprintf(buf, sizeof(buf), "%c%s", sel ? '>' : ' ', text);
  tpdLine(row, buf, sel ? TPC_SEL : TPC_NORMAL);
}

static void tpScrollTo(int16_t sel, int16_t rows) {
  if (sel < gTpTop) gTpTop = sel;
  if (sel >= gTpTop + rows) gTpTop = (int16_t)(sel - rows + 1);
  if (gTpTop < 0) gTpTop = 0;
}

static void tpTitle(const char* title) {
  tpdLine(0, title, TPC_TITLE);
  char b[16];
  if (gTpPower.pct >= 0) snprintf(b, sizeof(b), "%s%d%% ", tpCharging() ? "+" : "", gTpPower.pct);
  else snprintf(b, sizeof(b), "%s ", tpOnUsb() ? "USB" : "--");
  tpdRight(0, b, TPC_TITLE);
}

static void tpFooter() {
  if (gTpToast[0] && millis() - gTpToastAt < 3000) {
    tpdLine(10, gTpToast, TPC_ACCENT);
    return;
  }
  gTpToast[0] = '\0';
  const RelayStarted& st = gEngine.started;
  if (gEngine.sent == 0) {
    tpdLinef(10, TPC_DIM, "SENT 0");
    return;
  }
  char hex[2 * 29 + 1];
  tpHex(hex, st.bytes, st.len > 29 ? 29 : st.len);
  tpdLinef(10, TPC_DIM, "SENT %lu LAST %s", (unsigned long)gEngine.sent, hex);
}

static const char* tpProgName() {
  switch (gEngine.program) {
    case RELAY_PROG_KEEP_AWAKE: return "KEEP AWAKE";
    case RELAY_PROG_TX_LOOP: return "TX LOOP";
    case RELAY_PROG_WAND_LOOP: return "WAND LOOP";
    default: return "";
  }
}

// ---- pages ----------------------------------------------------------------------------------------
static void tpDrawHome() {
  tpTitle("MAGIC MAKER " MM_FW_VERSION " PAGER");
  const int linked = gLinked;
  tpdLinef(1, linked > 0 ? TPC_GOOD : TPC_DIM, "PHONE %s", linked > 0 ? "LINKED" : "NONE");
  tpdRight(1, tpProgName(), TPC_ACCENT);
  if (gDb.state() == DB_READY) tpdLinef(2, TPC_NORMAL, "HUB %lu PATTERNS", (unsigned long)gTpLibN);
  else tpdLine(2, gDb.state() == DB_FAILED ? "HUB STORAGE FAILED" : "HUB LOADING", TPC_WARN);
  uint32_t heard = 0, show = 0;
  hubScanCounts(&heard, &show, nullptr);
  if (hubScanEnabled()) tpdLinef(3, TPC_NORMAL, "SCAN ON  HEARD %lu  NEW %lu", (unsigned long)show, (unsigned long)hubScanLearned());
  else tpdLine(3, "SCAN OFF", TPC_DIM);
  for (uint8_t i = 0; i < TP_MENU_N && 4 + i < 10; i++) tpListRow((uint8_t)(4 + i), gTpHomeSel == i, TP_MENU[i]);
  for (uint8_t r = 4 + TP_MENU_N; r < 10; r++) tpdLine(r, "");
  tpFooter();
}

static void tpDrawLibrary() {
  int count = 0;
  tpLibView(-1, &count);
  char t[TPD_COLS + 1];
  snprintf(t, sizeof(t), "LIBRARY %d%s", count, gTpLibBusy ? " ..." : "");
  tpTitle(t);
  if (gTpFilter[0]) { char f[20]; snprintf(f, sizeof(f), " /%s ", gTpFilter); tpdPut(0, 18, f, TPC_TITLE); }
  if (gTpSel >= count) gTpSel = (int16_t)(count > 0 ? count - 1 : 0);
  tpScrollTo(gTpSel, 9);
  for (uint8_t r = 0; r < 9; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    const int k = i < count ? tpLibView(i, nullptr) : -1;
    if (k < 0) { tpdLine((uint8_t)(1 + r), ""); continue; }
    const TpLib& e = gTpLib[k];
    char text[TPD_COLS + 1], hex[2 * 29 + 1];
    tpHex(hex, e.pkt, e.len);
    snprintf(text, sizeof(text), "%s %s", tpKindName(e.kind), e.label[0] ? e.label : hex);
    tpListRow((uint8_t)(1 + r), i == gTpSel, text);
  }
  if (count == 0) tpdLine(1, gTpLibN ? " NOTHING MATCHES" : " NO PATTERNS YET", TPC_DIM);
  const int k = count > 0 ? tpLibView(gTpSel, nullptr) : -1;
  if (k >= 0) {
    char hex[2 * 29 + 1];
    tpHex(hex, gTpLib[k].pkt, gTpLib[k].len);
    tpdLine(10, hex, TPC_DIM);
  } else {
    tpFooter();
  }
}

// PROGRAMS rows
enum : uint8_t { PG_STOP = 0, PG_KEEP, PG_TX, PG_WAND, PG_INTERVAL, PG_PING, PG_VIBRATE, PG_N };
static void tpDrawPrograms() {
  tpTitle("PROGRAMS");
  char b[TPD_COLS + 1];
  tpListRow(1, gTpSel == PG_STOP, "STOP ALL");
  snprintf(b, sizeof(b), "KEEP AWAKE      %s", gEngine.program == RELAY_PROG_KEEP_AWAKE ? "ON" : "OFF");
  tpListRow(2, gTpSel == PG_KEEP, b);
  snprintf(b, sizeof(b), "TX LOOP   %-5s %.20s", gEngine.program == RELAY_PROG_TX_LOOP ? "ON" : "OFF",
           gEngine.txLoop.len ? (gEngine.txLoop.label[0] ? gEngine.txLoop.label : "(PACKET)") : "(NONE)");
  tpListRow(3, gTpSel == PG_TX, b);
  snprintf(b, sizeof(b), "WAND LOOP %-5s %.20s", gEngine.program == RELAY_PROG_WAND_LOOP ? "ON" : "OFF",
           gEngine.wandLoop.len ? (gEngine.wandLoop.label[0] ? gEngine.wandLoop.label : "(PACKET)") : "(NONE)");
  tpListRow(4, gTpSel == PG_WAND, b);
  snprintf(b, sizeof(b), "LOOP INTERVAL   %lu MS%s", (unsigned long)gTp.loopMs,
           gTpEditing && gTpSel == PG_INTERVAL ? " <>" : "");
  tpListRow(5, gTpSel == PG_INTERVAL, b);
  tpListRow(6, gTpSel == PG_PING, "SEND WAKE PING");
  tpListRow(7, gTpSel == PG_VIBRATE, "SEND VIBRATE");
  tpdLine(8, "");
  tpdLine(9, "");
  tpFooter();
}

enum : uint8_t { SC_SCAN = 0, SC_SD, SC_LIST };
static void tpDrawScanner() {
  tpTitle("SCANNER");
  char b[TPD_COLS + 1];
  snprintf(b, sizeof(b), "HUB SCANNER     %s", hubScanEnabled() ? (hubScanRunning() ? "ON" : "ON (PAUSED)") : "OFF");
  tpListRow(1, gTpSel == SC_SCAN, b);
  if (!gTp.sdLog) snprintf(b, sizeof(b), "SD LOG          OFF");
  else if (!gSdlMounted) snprintf(b, sizeof(b), "SD LOG          ON  NO CARD");
  else snprintf(b, sizeof(b), "SD LOG          ON  %lu LINES", (unsigned long)gSdlLines);
  tpListRow(2, gTpSel == SC_SD, b);
  uint32_t heard = 0, show = 0, dropped = 0;
  hubScanCounts(&heard, &show, &dropped);
  tpdLinef(3, TPC_DIM, "HEARD %lu  SHOW %lu  NEW %lu  LOST %lu", (unsigned long)heard, (unsigned long)show,
           (unsigned long)hubScanLearned(), (unsigned long)dropped);
  const int16_t listSel = (int16_t)(gTpSel - SC_LIST);
  if (listSel >= 0) tpScrollTo(listSel, 6); else gTpTop = 0;
  const uint32_t now = millis();
  for (uint8_t r = 0; r < 6; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    if (i >= gTpHeardN) { tpdLine((uint8_t)(4 + r), r == 0 && gTpHeardN == 0 ? " NOTHING HEARD YET" : "", TPC_DIM); continue; }
    const TpHeard& h = gTpHeard[i];
    char hex[2 * 29 + 1];
    tpHex(hex, h.bytes, h.len);
    const uint32_t age = (now - h.at) / 1000;
    snprintf(b, sizeof(b), "%s%4d %3lus %s", h.learned ? "NEW" : (h.show ? "SHW" : "   "), h.rssi,
             (unsigned long)(age > 999 ? 999 : age), hex);
    tpListRow((uint8_t)(4 + r), i == listSel, b);
  }
  tpFooter();
}

static void tpDrawNfc() {
  tpTitle("NFC READER");
  char b[TPD_COLS + 1];
  snprintf(b, sizeof(b), "READER          %s", gTpNfcFailed ? "NO CHIP" : (tpNfcOn() ? "ON" : "OFF"));
  tpListRow(1, true, b);
  tpdLinef(2, TPC_DIM, "READS %lu  TAGS %u", (unsigned long)gTpTagReads, (unsigned)gTpTagCount);
  const uint32_t now = millis();
  for (uint8_t r = 0; r < 7; r++) {
    if (r >= gTpTagCount) { tpdLine((uint8_t)(3 + r), r == 0 && gTpTagCount == 0 ? " HOLD A BAND TO THE BACK" : "", TPC_DIM); continue; }
    const TpTag& t = gTpTags[r];
    char hex[21];
    tpHex(hex, t.uid, t.uidLen > 10 ? 10 : t.uidLen);
    const uint32_t age = (now - t.at) / 1000;
    tpdLinef((uint8_t)(3 + r), TPC_NORMAL, " %-6.6s %s x%u %lus", tpNfcTypeName(t.type), hex, (unsigned)t.reads,
             (unsigned long)(age > 9999 ? 9999 : age));
  }
  tpFooter();
}

static void tpDrawDevices() {
  tpTitle("DEVICES");
  const HubStatus& s = gSyncSnap;
  if (!gSyncSnapValid) { for (uint8_t r = 1; r < 10; r++) tpdLine(r, ""); tpFooter(); return; }
  tpdLinef(1, TPC_NORMAL, "GROUP %s  RECORDS %lu/%lu", s.grouped ? "YES" : "NO", (unsigned long)s.records,
           (unsigned long)s.cap);
  tpdLinef(2, TPC_DIM, "SEQ %lu  FLASH %lu/%lu KB  CLOCK %s", (unsigned long)s.lastSeq, (unsigned long)s.fsUsedKB,
           (unsigned long)s.fsTotalKB, s.clockKnown ? "SET" : "UNSET");
  for (uint8_t r = 0; r < 7; r++) {
    if (r >= s.nPhones) { tpdLine((uint8_t)(3 + r), r == 0 ? " NO PHONES SEEN" : "", TPC_DIM); continue; }
    const HubPhoneRow& p = s.phones[r];
    char batt[8] = "--";
    if (p.battPct >= 0) snprintf(batt, sizeof(batt), "%d%%", p.battPct);
    char seen[12] = "";
    if (p.agoS != 0xFFFFFFFFu) snprintf(seen, sizeof(seen), "%lus", (unsigned long)(p.agoS > 99999 ? 99999 : p.agoS));
    tpdLinef((uint8_t)(3 + r), p.conn != HUB_CONN_NONE ? TPC_GOOD : TPC_NORMAL, " %-7s %-6s %4s %s",
             p.kind == KIND_ANDROID ? "ANDROID" : (p.kind == KIND_IOS ? "IPHONE" : "DEVICE"),
             p.conn != HUB_CONN_NONE ? "LINKED" : "", batt, seen);
  }
  tpFooter();
}

// SETTINGS rows
enum : uint8_t { ST_BL = 0, ST_TMO, ST_KBBL, ST_FLIP, ST_REV, ST_SCAN, ST_SD, ST_WAKE, ST_CMD, ST_STAR, ST_PWR, ST_IL,
                 ST_LOOP, ST_OTA, ST_OFF, ST_N };
static void tpSettingText(uint8_t i, char* b, size_t n) {
  static const char* const PWR[4] = {"-12 DBM", "-6 DBM", "0 DBM", "+9 DBM"};
  switch (i) {
    case ST_BL: snprintf(b, n, "BRIGHTNESS      %u", gTp.bl); break;
    case ST_TMO:
      if (gTp.tmoS) snprintf(b, n, "SCREEN TIMEOUT  %u S", gTp.tmoS);
      else snprintf(b, n, "SCREEN TIMEOUT  NEVER");
      break;
    case ST_KBBL: snprintf(b, n, "KEY LIGHT       %s", gTp.kbBl ? "ON" : "OFF"); break;
    case ST_FLIP: snprintf(b, n, "FLIP SCREEN     %s", gTp.flip ? "ON" : "OFF"); break;
    case ST_REV: snprintf(b, n, "REVERSE WHEEL   %s", gTp.revWheel ? "ON" : "OFF"); break;
    case ST_SCAN: snprintf(b, n, "HUB SCANNER     %s", hubScanEnabled() ? "ON" : "OFF"); break;
    case ST_SD: snprintf(b, n, "SD LOG          %s", gTp.sdLog ? "ON" : "OFF"); break;
    case ST_WAKE: snprintf(b, n, "WAKE PING       %u MS", gEngine.set.wakeMs); break;
    case ST_CMD: snprintf(b, n, "COMMAND STREAM  %u MS", gEngine.set.cmdMs); break;
    case ST_STAR: snprintf(b, n, "WAND BURST      %u MS", gEngine.set.starMs); break;
    case ST_PWR: snprintf(b, n, "TX POWER        %s", PWR[gEngine.set.powerLevel & 3]); break;
    case ST_IL: snprintf(b, n, "INTERLEAVE      %s", gEngine.set.interleave ? "ON" : "OFF"); break;
    case ST_LOOP: snprintf(b, n, "LOOP INTERVAL   %lu MS", (unsigned long)gTp.loopMs); break;
    case ST_OTA:
      if (!gTpBoot.otaOk) snprintf(b, n, "BT UPDATE       OFF (LAUNCHER)");
      else if (otaArmedNow(millis())) snprintf(b, n, "BT UPDATE       READY %lus",
                                                (unsigned long)((OTA_ARM_MS - (millis() - gOtaArmedAt)) / 1000));
      else snprintf(b, n, "BT UPDATE       ALLOW 2 MIN");
      break;
    case ST_OFF: snprintf(b, n, gTpOffArmed ? "POWER OFF       PRESS AGAIN" : "POWER OFF"); break;
    default: b[0] = '\0';
  }
}
static bool tpSettingEditable(uint8_t i) {
  return i == ST_BL || i == ST_TMO || i == ST_WAKE || i == ST_CMD || i == ST_STAR || i == ST_PWR || i == ST_LOOP;
}
static void tpDrawSettings() {
  tpTitle(gTpEditing ? "SETTINGS (TURN TO CHANGE)" : "SETTINGS");
  tpScrollTo(gTpSel, 9);
  for (uint8_t r = 0; r < 9; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    if (i >= ST_N) { tpdLine((uint8_t)(1 + r), ""); continue; }
    char b[TPD_COLS + 1];
    tpSettingText((uint8_t)i, b, sizeof(b));
    if (gTpEditing && i == gTpSel) {
      char e[TPD_COLS + 1];
      snprintf(e, sizeof(e), "%s <>", b);
      tpdLine((uint8_t)(1 + r), e, TPC_ACCENT);
    } else {
      tpListRow((uint8_t)(1 + r), i == gTpSel, b);
    }
  }
  tpFooter();
}

static void tpDrawInfo() {
  tpTitle("INFO");
  if (gTpLastStage != TPS_NONE)
    tpdLinef(1, TPC_BAD, "%sLAST START STOPPED: %s", gTpSafe ? "SAFE. " : "", TPS_NAME[gTpLastStage]);
  else
    tpdLinef(1, TPC_NORMAL, "FIRMWARE %s %s", MM_FW_VERSION, MM_SYNC_BOARD);
  tpdLinef(2, TPC_NORMAL, "FLASH %lu MB (JEDEC %06lX) IMAGE %lu MB", (unsigned long)(gTpBoot.flashDetected >> 20),
           (unsigned long)gTpBoot.flashJedec, (unsigned long)(gTpBoot.flashConfigured >> 20));
  tpdLinef(3, TPC_NORMAL, "PSRAM %lu KB  FREE %lu KB", (unsigned long)(gTpBoot.psram >> 10),
           (unsigned long)(ESP.getFreePsram() >> 10));
  if (gTpSafe) tpdLine(4, "32.768 KHZ CRYSTAL NOT CHECKED (SAFE)", TPC_DIM);
  else tpdLinef(4, gTpBoot.xtal32k ? TPC_GOOD : TPC_WARN, "32.768 KHZ CRYSTAL %s", gTpBoot.xtal32k ? "FOUND" : "NOT FOUND");
  tpdLinef(5, TPC_NORMAL, "APP %s 0x%lX%s", gTpBoot.runPart, (unsigned long)gTpBoot.runAddr,
           gTpBoot.launcher ? " LAUNCHER" : "");
  const uint8_t* a = NimBLEDevice::getAddress().getNative();
  tpdLinef(6, TPC_NORMAL, "BT %s %02X:%02X:%02X:%02X:%02X:%02X", DEVICE_NAME, a[5], a[4], a[3], a[2], a[1], a[0]);
  tpdLinef(7, TPC_NORMAL, "HEAP %lu KB  MIN %lu KB", (unsigned long)(ESP.getFreeHeap() >> 10),
           (unsigned long)(ESP.getMinFreeHeap() >> 10));
  const uint32_t up = (uint32_t)(esp_timer_get_time() / 1000000LL);
  tpdLinef(8, TPC_NORMAL, "UP %luH %02luM  BATT %d MV %d MA", (unsigned long)(up / 3600), (unsigned long)(up / 60 % 60),
           gTpPower.mv, gTpPower.ma);
  tpdLinef(9, TPC_DIM, "SD %s  %llu/%llu MB", gSdlMounted ? gSdlPath : "NOT MOUNTED", (unsigned long long)gSdlUsedMb,
           (unsigned long long)gSdlCardMb);
  tpFooter();
}

enum : uint8_t { AC_SEND = 0, AC_LOOP, AC_KEEP, AC_N };
static void tpDrawAction() {
  tpTitle(gTpActLabel[0] ? gTpActLabel : "PACKET");
  char hex[2 * 29 + 1];
  tpHex(hex, gTpActPkt, gTpActLen);
  tpdLine(1, hex, TPC_DIM);
  const uint8_t kind = relayPacketKind(gTpActPkt, gTpActLen);
  tpListRow(3, gTpSel == AC_SEND, "SEND NOW");
  char b[TPD_COLS + 1];
  snprintf(b, sizeof(b), "%s EVERY %lu MS", kind == RELAY_KIND_WAND ? "WAND LOOP" : "TX LOOP", (unsigned long)gTp.loopMs);
  tpListRow(4, gTpSel == AC_LOOP, b);
  if (gTpActLen >= RELAY_KEEP_MIN) tpListRow(5, gTpSel == AC_KEEP, "KEEP AWAKE WITH THIS");
  else tpdLine(5, "");
  for (uint8_t r = 6; r < 10; r++) tpdLine(r, "");
  tpdLine(2, "");
  tpFooter();
}

static void tpDraw() {
  switch (gTpPage) {
    case TP_LIBRARY: tpDrawLibrary(); break;
    case TP_PROGRAMS: tpDrawPrograms(); break;
    case TP_SCANNER: tpDrawScanner(); break;
    case TP_NFC: tpDrawNfc(); break;
    case TP_DEVICES: tpDrawDevices(); break;
    case TP_SETTINGS: tpDrawSettings(); break;
    case TP_INFO: tpDrawInfo(); break;
    case TP_ACTION: tpDrawAction(); break;
    default: tpDrawHome(); break;
  }
  tpdFlush();
}

// ---- actions ------------------------------------------------------------------------------------
static void tpGo(uint8_t page) {
  gTpPage = page;
  gTpSel = 0;
  gTpTop = 0;
  gTpEditing = false;
  gTpOffArmed = false;
  gTpDirty = true;
}

static void tpOpenAction(const uint8_t* p, uint8_t n, const char* label) {
  gTpBack = gTpPage;
  gTpActLen = n > 29 ? 29 : n;
  memcpy(gTpActPkt, p, gTpActLen);
  strncpy(gTpActLabel, label ? label : "", sizeof(gTpActLabel) - 1);
  gTpActLabel[sizeof(gTpActLabel) - 1] = '\0';
  gTpPage = TP_ACTION;
  gTpSel = 0;
  gTpDirty = true;
}

static void tpSetHubScan(bool on) {
  char j[64];
  snprintf(j, sizeof(j), "{\"action\":\"set_hub_scan\",\"enabled\":%s}", on ? "true" : "false");
  tpCommand(j);
}

static void tpSettingStep(uint8_t i, int d, uint32_t now) {
  char j[80];
  switch (i) {
    case ST_BL: {
      int v = gTp.bl + d;
      gTp.bl = (uint8_t)(v < 1 ? 1 : (v > 16 ? 16 : v));
      tpBacklight(gTp.bl);
      break;
    }
    case ST_TMO: {
      int k = 0;
      for (int q = 0; q < 6; q++) if (TP_TIMEOUTS[q] == gTp.tmoS) k = q;
      k += d;
      gTp.tmoS = TP_TIMEOUTS[k < 0 ? 0 : (k > 5 ? 5 : k)];
      break;
    }
    case ST_WAKE: {
      int v = (int)gEngine.set.wakeMs + d * 20;
      v = v < (int)RELAY_WAKE_MIN_MS ? RELAY_WAKE_MIN_MS : (v > (int)RELAY_WAKE_MAX_MS ? RELAY_WAKE_MAX_MS : v);
      gTp.wakeMs = (uint16_t)v;
      snprintf(j, sizeof(j), "{\"action\":\"set_wakeup_preamble\",\"ms\":%d}", v);
      tpCommand(j);
      break;
    }
    case ST_CMD: {
      int v = (int)gEngine.set.cmdMs + d * 100;
      v = v < (int)RELAY_CMD_MIN_MS ? RELAY_CMD_MIN_MS : (v > (int)RELAY_CMD_MAX_MS ? RELAY_CMD_MAX_MS : v);
      gTp.cmdMs = (uint16_t)v;
      snprintf(j, sizeof(j), "{\"action\":\"set_command_burst\",\"ms\":%d}", v);
      tpCommand(j);
      break;
    }
    case ST_STAR: {
      int v = (int)gEngine.set.starMs + d * 50;
      v = v < (int)RELAY_STAR_MIN_MS ? RELAY_STAR_MIN_MS : (v > (int)RELAY_STAR_MAX_MS ? RELAY_STAR_MAX_MS : v);
      gTp.starMs = (uint16_t)v;
      snprintf(j, sizeof(j), "{\"action\":\"set_starlight_burst\",\"ms\":%d}", v);
      tpCommand(j);
      break;
    }
    case ST_PWR: {
      int v = (int)gEngine.set.powerLevel + d;
      v = v < 0 ? 0 : (v > 3 ? 3 : v);
      gTp.power = (uint8_t)v;
      snprintf(j, sizeof(j), "{\"action\":\"set_tx_power\",\"level\":%d}", v);
      tpCommand(j);
      break;
    }
    case ST_LOOP: {
      long v = (long)gTp.loopMs + d * 250;
      v = v < (long)RELAY_LOOP_MIN_MS ? RELAY_LOOP_MIN_MS : (v > (long)RELAY_LOOP_MAX_MS ? RELAY_LOOP_MAX_MS : v);
      gTp.loopMs = (uint32_t)v;
      break;
    }
    default: break;
  }
  tpSaveSoon(now);
}

static void tpSettingPress(uint8_t i, uint32_t now) {
  if (tpSettingEditable(i)) { gTpEditing = !gTpEditing; return; }
  char j[64];
  switch (i) {
    case ST_KBBL: gTp.kbBl = !gTp.kbBl; digitalWrite(TP_KB_BL, gTp.kbBl ? HIGH : LOW); break;
    case ST_FLIP: gTp.flip = !gTp.flip; tpdSetFlip(gTp.flip); break;
    case ST_REV: gTp.revWheel = !gTp.revWheel; break;
    case ST_SCAN: tpSetHubScan(!hubScanEnabled()); break;
    case ST_SD: gTp.sdLog = !gTp.sdLog; sdlSetEnabled(gTp.sdLog, now); break;
    case ST_IL:
      gTp.interleave = !gEngine.set.interleave;
      snprintf(j, sizeof(j), "{\"action\":\"set_tx_interleave\",\"enabled\":%s}", gTp.interleave ? "true" : "false");
      tpCommand(j);
      break;
    case ST_OTA:
      if (gTpBoot.otaOk) { otaArm(now); tpToast("BT UPDATE ALLOWED FOR 2 MIN"); }
      else tpToast("BT UPDATE OFF UNDER LAUNCHER");
      return;
    case ST_OFF:
      if (gTpOffArmed && now - gTpOffArmedAt < 5000) {
        gTpOffRequest = true;
      } else {
        gTpOffArmed = true;
        gTpOffArmedAt = now;
      }
      return;
    default: return;
  }
  tpSaveSoon(now);
}

static void tpSelect(uint32_t now) {
  switch (gTpPage) {
    case TP_HOME: tpGo((uint8_t)(TP_LIBRARY + gTpHomeSel)); break;
    case TP_LIBRARY: {
      const int k = tpLibView(gTpSel, nullptr);
      if (k >= 0) {
        tpOpenAction(gTpLib[k].pkt, gTpLib[k].len, gTpLib[k].label[0] ? gTpLib[k].label : "");
      }
      break;
    }
    case TP_PROGRAMS:
      switch (gTpSel) {
        case PG_STOP:
          tpCommand("{\"action\":\"keep_awake\",\"enabled\":false}");
          tpCommand("{\"action\":\"set_tx_loop\",\"enabled\":false}");
          tpCommand("{\"action\":\"set_starlight_loop\",\"enabled\":false}");
          tpToast("STOPPED");
          break;
        case PG_KEEP:
          tpCommand(gEngine.program == RELAY_PROG_KEEP_AWAKE ? "{\"action\":\"keep_awake\",\"enabled\":false}"
                                                              : "{\"action\":\"keep_awake\",\"enabled\":true}");
          break;
        case PG_TX:
          if (gEngine.program == RELAY_PROG_TX_LOOP) tpCommand("{\"action\":\"set_tx_loop\",\"enabled\":false}");
          else if (gEngine.txLoop.len) tpCommand("{\"action\":\"set_tx_loop\",\"enabled\":true}");
          else tpToast("PICK A PATTERN IN THE LIBRARY");
          break;
        case PG_WAND:
          if (gEngine.program == RELAY_PROG_WAND_LOOP) tpCommand("{\"action\":\"set_starlight_loop\",\"enabled\":false}");
          else if (gEngine.wandLoop.len) tpCommand("{\"action\":\"set_starlight_loop\",\"enabled\":true}");
          else tpToast("PICK A WAND PATTERN IN THE LIBRARY");
          break;
        case PG_INTERVAL: gTpEditing = !gTpEditing; break;
        case PG_PING: tpCommand("{\"action\":\"interrogate\"}"); break;
        case PG_VIBRATE: tpCommand("{\"action\":\"vibrate\"}"); break;
      }
      break;
    case TP_SCANNER:
      if (gTpSel == SC_SCAN) tpSetHubScan(!hubScanEnabled());
      else if (gTpSel == SC_SD) { gTp.sdLog = !gTp.sdLog; sdlSetEnabled(gTp.sdLog, now); tpSaveSoon(now); }
      else {
        const int16_t i = (int16_t)(gTpSel - SC_LIST);
        if (i >= 0 && i < gTpHeardN) tpOpenAction(gTpHeard[i].bytes, gTpHeard[i].len, "HEARD");
      }
      break;
    case TP_NFC:
      if (tpNfcOn()) tpNfcStop();
      else if (!tpNfcStart()) tpToast("NFC CHIP DID NOT ANSWER");
      break;
    case TP_SETTINGS: tpSettingPress((uint8_t)gTpSel, now); break;
    case TP_ACTION:
      if (gTpSel == AC_SEND) { tpSendPacket(gTpActPkt, gTpActLen); if (!gTpLastErr) tpToast("SENDING"); }
      else if (gTpSel == AC_LOOP) { tpLoopPacket(gTpActPkt, gTpActLen, gTpActLabel); if (!gTpLastErr) tpToast("LOOP ON"); }
      else if (gTpSel == AC_KEEP) {
        char hex[2 * 29 + 1], j[110];
        tpHex(hex, gTpActPkt, gTpActLen);
        snprintf(j, sizeof(j), "{\"action\":\"keep_awake\",\"enabled\":true,\"hex\":\"%s\"}", hex);
        tpCommand(j);
        if (!gTpLastErr) tpToast("KEEP AWAKE ON");
      }
      if (gTpLastErr) tpToast(gTpLastErr);
      break;
    default: break;
  }
  gTpDirty = true;
}

static void tpBackKey() {
  if (gTpEditing) { gTpEditing = false; gTpDirty = true; return; }
  if (gTpPage == TP_LIBRARY && gTpFilter[0]) { gTpFilter[0] = '\0'; gTpSel = 0; gTpDirty = true; return; }
  if (gTpPage == TP_ACTION) { const uint8_t back = gTpBack; gTpPage = back; gTpSel = 0; gTpDirty = true; return; }
  if (gTpPage != TP_HOME) tpGo(TP_HOME);
}

static int tpItemCount() {
  switch (gTpPage) {
    case TP_HOME: return TP_MENU_N;
    case TP_LIBRARY: { int c = 0; tpLibView(-1, &c); return c; }
    case TP_PROGRAMS: return PG_N;
    case TP_SCANNER: return SC_LIST + gTpHeardN;
    case TP_SETTINGS: return ST_N;
    case TP_ACTION: return gTpActLen >= RELAY_KEEP_MIN ? AC_N : AC_N - 1;
    default: return 1;
  }
}

static void tpWheel(int steps, uint32_t now) {
  if (gTp.revWheel) steps = -steps;
  if (gTpEditing) {
    if (gTpPage == TP_SETTINGS) tpSettingStep((uint8_t)gTpSel, steps, now);
    else if (gTpPage == TP_PROGRAMS && gTpSel == PG_INTERVAL) tpSettingStep(ST_LOOP, steps, now);
    gTpDirty = true;
    return;
  }
  const int n = tpItemCount();
  if (n <= 0) return;
  int16_t& sel = gTpPage == TP_HOME ? gTpHomeSel : gTpSel;
  int v = sel + steps;
  sel = (int16_t)(v < 0 ? 0 : (v >= n ? n - 1 : v));
  gTpOffArmed = false;
  gTpDirty = true;
}

// Keyboard: TCA8418 event -> row * 10 + col (LilyGoLib's map for this board).
static const char TP_KEYS[4][10] = {
    {'q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p'},
    {'a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l', '\n'},
    {0, 'z', 'x', 'c', 'v', 'b', 'n', 'm', 0, 0},
    {' ', 0, 0, 0, 0, 0, 0, 0, 0, 0}};
static const uint8_t TP_KEY_BACKSPACE = 29;  // row 2, col 9

static void tpKey(uint8_t k, uint32_t now) {
  if (k == TP_KEY_BACKSPACE) {
    const size_t n = strlen(gTpFilter);
    if (gTpPage == TP_LIBRARY && n > 0) { gTpFilter[n - 1] = '\0'; gTpSel = 0; gTpDirty = true; }
    else tpBackKey();
    return;
  }
  const uint8_t row = k / 10, col = k % 10;
  if (row >= 4) return;
  const char c = TP_KEYS[row][col];
  if (c == '\n') { tpSelect(now); return; }
  if (gTpPage == TP_LIBRARY && c >= 'a' && c <= 'z') {
    const size_t n = strlen(gTpFilter);
    if (n < sizeof(gTpFilter) - 1) { gTpFilter[n] = (char)toupper(c); gTpFilter[n + 1] = '\0'; }
    gTpSel = 0;
    gTpDirty = true;
    return;
  }
  if (gTpPage == TP_LIBRARY && c == ' ') {
    const size_t n = strlen(gTpFilter);
    if (n > 0 && n < sizeof(gTpFilter) - 1) { gTpFilter[n] = ' '; gTpFilter[n + 1] = '\0'; gTpDirty = true; }
  }
}

// ---- sketch hooks --------------------------------------------------------------------------------
// setup(), first: hardware, settings, screen, boot readout.
static void tpSetup(RelaySettings& defaults, uint32_t& loopMs) {
  Serial.begin(115200);
  tpTraceBegin();
  // The rails first (LilyGoLib's order: the expander before the panel), then the screen, so every
  // later step is named on it while it runs.
  tpStage(TPS_RAILS);
  tpRailsBegin();
  tpStage(TPS_SCREEN);
  tpdBegin(false);
  tpBacklight(10);
  tpdLine(0, "MAGIC MAKER " MM_FW_VERSION " PAGER", TPC_TITLE);
  if (gTpLastStage != TPS_NONE) {
    tpdLinef(1, TPC_BAD, "LAST START STOPPED: %s", TPS_NAME[gTpLastStage]);
    tpdLinef(2, TPC_BAD, "RESET: %s", tpResetName(gTpResetReason));
  }
  if (gTpSafe) {
    tpdLine(3, "SAFE START: CHARGER SETUP, CRYSTAL", TPC_WARN);
    tpdLine(4, "CHECK, SD LOG AND SCANNER SKIPPED", TPC_WARN);
  }
  tpdFlush();
  tpDevicesBegin(tpStage, gTpSafe);
  tpStage(TPS_SETTINGS);
  tpLoadSettings(defaults, loopMs);
  if (gTp.flip) {
    tpdSetFlip(true);
    tpdInvalidate();
  }
  tpBacklight(gTp.bl);
  tpdFlush();
  tpStage(TPS_CHIPINFO);
  tpReadBootInfo();
  if (!gTpSafe) {
    tpStage(TPS_XTAL);
    tpCheck32k();
  }
  tpdLinef(5, TPC_NORMAL, "FLASH %lu MB  PSRAM %lu MB", (unsigned long)(gTpBoot.flashDetected >> 20),
           (unsigned long)(gTpBoot.psram >> 20));
  if (gTpSafe) tpdLine(6, "32.768 KHZ CRYSTAL NOT CHECKED", TPC_DIM);
  else tpdLinef(6, gTpBoot.xtal32k ? TPC_GOOD : TPC_WARN, "32.768 KHZ CRYSTAL %s", gTpBoot.xtal32k ? "FOUND" : "NOT FOUND");
  tpdLine(7, gTpBoot.launcher ? "RUNNING UNDER LAUNCHER" : "", TPC_DIM);
  tpdFlush();
  if (gTpLastStage != TPS_NONE) delay(3000);  // time to read why the last start stopped
  tpStage(TPS_LIBRARY);
  tpLibAlloc();
  if (!gTpSafe) {
    tpStage(TPS_SDLOG);
    sdlBegin(gTp.sdLog);
  }
  gTpNfcHook = tpOnTag;
  gTpLastInput = millis();
  gTpPressDown = digitalRead(TP_ROT_PRESS) == LOW;
  gTpBootDown = digitalRead(TP_BOOT) == LOW;
}

// loop(): input, the library list, the screen. Returns true when the board should turn off.
static bool tpLoop(uint32_t now) {
  tpTraceService(now);
  bool input = false;
  int steps = tpTakeWheelSteps();
  const bool press = digitalRead(TP_ROT_PRESS) == LOW;
  const bool boot = digitalRead(TP_BOOT) == LOW;
  bool pressEdge = false, bootEdge = false;
  if (press != gTpPressDown && now - gTpPressAt > 30) {
    gTpPressDown = press; gTpPressAt = now;
    if (press) pressEdge = true;
    input = true;
  }
  if (boot != gTpBootDown && now - gTpBootAt > 30) {
    gTpBootDown = boot; gTpBootAt = now;
    if (boot) bootEdge = true;
    input = true;
  }
  uint8_t keys[8];
  uint8_t nk = 0;
  if (gTpKbIrq) {
    gTpKbIrq = false;
    for (int i = 0; i < 8; i++) {
      const uint8_t ev = tpKbEvent();
      if (!ev) break;
      input = true;
      if (ev & 0x80) {  // pressed
        const uint8_t k = (uint8_t)((ev & 0x7F) - 1);
        if (k < 40 && nk < sizeof(keys)) keys[nk++] = k;
      }
    }
  }
  if (steps) input = true;

  if (input) {
    gTpLastInput = now;
    if (!gTpLit) {  // the first touch only lights the screen
      tpLight(true);
      steps = 0; pressEdge = false; bootEdge = false; nk = 0;
    }
  }
  if (steps) tpWheel(steps, now);
  if (pressEdge) tpSelect(now);
  if (bootEdge) tpBackKey();
  for (uint8_t i = 0; i < nk; i++) tpKey(keys[i], now);

  if (gTpOffArmed && now - gTpOffArmedAt >= 5000) { gTpOffArmed = false; gTpDirty = true; }
  if (gTpLit && gTp.tmoS && now - gTpLastInput >= (uint32_t)gTp.tmoS * 1000) tpLight(false);
  if (gTpSaveAt && (int32_t)(now - gTpSaveAt) >= 0) { gTpSaveAt = 0; tpSaveSettings(); }

  tpLibService();
  tpPowerPoll(now);
  tpNfcService(now);
  sdlService(now, gEngine.timedJob());

  if (gTpLit && (gTpDirty || now - gTpDrawAt >= 1000)) {
    gTpDirty = false;
    gTpDrawAt = now;
    tpDraw();
  }
  if (gTpOffRequest) {
    gTpOffRequest = false;
    tpLight(true);
    tpdClear();
    tpdLine(5, "          TURNING OFF", TPC_WARN);
    tpdLine(6, "   BOOT OR WHEEL PRESS TURNS IT ON", TPC_DIM);
    tpdFlush();
    return true;
  }
  return false;
}

// loop()'s sleep.
static uint32_t tpNextMs(uint32_t now) {
  uint32_t d = tpPowerNextMs(now);
  if (gTpLit) {
    const uint32_t draw = now - gTpDrawAt >= 1000 ? 0 : 1000 - (now - gTpDrawAt);
    if (draw < d) d = draw;
    if (gTp.tmoS) {
      const uint32_t off = (uint32_t)gTp.tmoS * 1000, since = now - gTpLastInput;
      const uint32_t left = since >= off ? 0 : off - since;
      if (left < d) d = left;
    }
  }
  if (gTpLibBusy || (gTpLib && gDb.state() == DB_READY && gDb.lastSeq() != gTpLibSeq)) d = 0;
  if (gTpSaveAt) { const int32_t s = (int32_t)(gTpSaveAt - now); const uint32_t u = s > 0 ? (uint32_t)s : 0; if (u < d) d = u; }
  const uint32_t sd = sdlNextMs(now);
  if (sd < d) d = sd;
  if (tpNfcOn() && d > 50) d = 50;
  if (gTpPressDown || gTpBootDown) { if (d > 50) d = 50; }  // debounce the release
  return d;
}

// Power-off / restart: the SD buffer, the pager settings.
static void tpBeforeOff() {
  gTpTrace.stage = TPS_OK;  // turning off or restarting on purpose is not a stopped start
  sdlFlush(millis(), true);
  if (gTpSaveAt) { gTpSaveAt = 0; tpSaveSettings(); }
}

// The pager's off: screen and rails down, then deep sleep until the BOOT button or the wheel press.
[[noreturn]] static void tpDeepSleep() {
  tpBeforeOff();
  if (tpNfcOn()) tpNfcStop();
  tpBacklight(0);
  digitalWrite(TP_KB_BL, LOW);
  tpdSleep();
  tpLoraSleep();
  if (gTpXOk) {
    tpxOut(TPX_KB_EN, false);
    tpxOut(TPX_SD_EN, false);
    tpxOut(TPX_NFC_EN, false);
    tpxOut(TPX_GPS_EN, false);
  }
  // Wait for the button that chose POWER OFF to be let go, or it wakes the board at once.
  const uint32_t start = millis();
  while ((digitalRead(TP_BOOT) == LOW || digitalRead(TP_ROT_PRESS) == LOW) && millis() - start < 5000) delay(10);
  esp_sleep_disable_wakeup_source(ESP_SLEEP_WAKEUP_ALL);
  rtc_gpio_pullup_en(GPIO_NUM_0);
  rtc_gpio_pulldown_dis(GPIO_NUM_0);
  rtc_gpio_pullup_en(GPIO_NUM_7);
  rtc_gpio_pulldown_dis(GPIO_NUM_7);
  esp_sleep_enable_ext1_wakeup((1ULL << 0) | (1ULL << 7), ESP_EXT1_WAKEUP_ANY_LOW);
  esp_sleep_pd_config(ESP_PD_DOMAIN_RTC_PERIPH, ESP_PD_OPTION_ON);  // the pull-ups
  esp_deep_sleep_start();
  for (;;) {}
}

#endif  // MM_TPAGER
