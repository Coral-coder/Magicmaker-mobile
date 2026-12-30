// tpager_app.h - the LilyGO T-LoRa Pager's own interface (MM_TPAGER builds only).
//
// Included by the sketch after its globals (gEngine, gHub, gDb, gClock, gCmdQueue, gShadow, ...).
// Everything here runs in loop()'s task. What the pager does goes through the same command queue
// as the phone's writes, so the engine, the hub and STATUS see one set of rules.
//
// Pages: HOME (status + menu), LIBRARY (the hub's patterns: send / loop), PROGRAMS (keep-awake,
// TX loop, wand loop), SCANNER (hub scanner switch, SD log, heard list), NFC (band reader),
// DROID (Galaxy's Edge droid beacons: broadcast location/droid beacons, hear nearby droids,
// connect and play sounds; see tpager_droid.h), DEVICES (hub, phones), SETTINGS, INFO (boot
// readout: flash, PSRAM, 32 kHz crystal).
//
// Input: wheel = move / change a value; wheel press or Enter = select; BOOT or Backspace = back.
// Letters on LIBRARY filter the list (by name, hex, and the colour and effect names the packet
// carries). Holding a letter (TP_HOLD_MS) sends the pattern saved on it (ACTION > HOLD KEY).
// Any input while the screen is dark only lights it.
//
// The frame around the text plays the band's four corners for every pattern the pager sends or
// hears (band_engine.h, the app's band engine); the rest of the screen keeps the theme's colours.
// Updates: Bluetooth from the app (ota.h, SETTINGS > BT UPDATE) or Wi-Fi from a browser
// (SETTINGS > WIFI UPDATE: the pager's own access point and upload page). A new image must start
// and reach loop() before it is kept; one that stops in its start is rolled back by the bootloader.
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
#include "tpager_gps.h"    // 3.0: position for the patron count
#include "tpager_music.h"  // music player: MP3, FLAC, WAV (SD card /music and its subfolders)
#include "tpager_jpeg.h"   // 3.0.6: album art (cover.jpg) for the now-playing screen
#include "tpager_sdbak.h"  // 2.8: library, settings and Imagine patterns on the SD card
#include "tpager_nfc.h"
#include <WiFi.h>
#include <WebServer.h>
#include <Update.h>
#pragma GCC push_options
#include "tpager_lab.h"   // 2.7: the Lab's packet maker and the Imagine show's generator
#include "band_engine.h"  // the app's band engine (bit-exact port): the corners' preview
#pragma GCC pop_options
#include "band_names.h"   // colour and effect names of a packet, for the library search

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
  uint8_t  theme;      // TPD_THEMES index
  bool     vibe;       // the pager's own motor plays a pattern's buzz
  bool     centre;     // 2.9: the centre LED oval
  uint8_t  ovalSize;   // 0..TPD_OVAL_SIZE_N-1
  uint8_t  ovalSoft;   // 0..TPD_OVAL_SOFT_N-1
  bool     preview;    // the mini pictures on library / imagine lines
  bool     previewSlide;// off (default): the band face, five LEDs in place; on: colours slide across
  bool     fx;         // sparkles and other animation
  bool     autoUpd;    // look for updates over saved Wi-Fi
  uint8_t  scanRest;   // hub scanner rest: TP_SCAN_RESTS index (0 = always listening)
  bool     wakeCount;  // 3.0: patron count (wake ping + count) each time the screen wakes
  uint8_t  musVol;     // 3.0: music volume 0..10
  bool     txCount;    // 3.0.5: interrogate before transmit (pop up the band count, count down, then send)
  uint8_t  txCountSec; // 3.0.5: that countdown, 0..5 s (0 = send at once, pop-up still shown)
  bool     autoOta;    // 3.0.5: install an app-initiated BT update by itself (no pager button) at a safe moment
};
static TpSettings gTp;
static Preferences gTpPrefs;
static bool gTpPrefsOk = false;
static const uint16_t TP_TIMEOUTS[] = {10, 30, 60, 120, 300, 0};

static void tpLoadSettings(RelaySettings& d, uint32_t& loopMs) {
  gTpPrefsOk = gTpPrefs.begin("mmpager", false);
  gTp.bl = 10; gTp.tmoS = 30; gTp.kbBl = false; gTp.flip = false; gTp.revWheel = true; gTp.sdLog = true;
  gTp.theme = 0;
  gTp.vibe = true;
  gTp.centre = true; gTp.ovalSize = 1; gTp.ovalSoft = 2;
  gTp.preview = true; gTp.previewSlide = false; gTp.fx = true; gTp.autoUpd = true; gTp.scanRest = 0;
  gTp.wakeCount = true; gTp.musVol = 6;
  gTp.txCount = false; gTp.txCountSec = 5; gTp.autoOta = true;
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
    gTp.theme = gTpPrefs.getUChar("theme", gTp.theme);
    gTp.vibe = gTpPrefs.getBool("vibe", gTp.vibe);
    gTp.centre = gTpPrefs.getBool("ctr", gTp.centre);
    gTp.ovalSize = gTpPrefs.getUChar("ovs", gTp.ovalSize);
    gTp.ovalSoft = gTpPrefs.getUChar("ovf", gTp.ovalSoft);
    gTp.preview = gTpPrefs.getBool("prv", gTp.preview);
    gTp.previewSlide = gTpPrefs.getBool("psld", gTp.previewSlide);
    gTp.fx = gTpPrefs.getBool("fx", gTp.fx);
    gTp.autoUpd = gTpPrefs.getBool("aup", gTp.autoUpd);
    gTp.scanRest = gTpPrefs.getUChar("srs", gTp.scanRest);
    gTp.wakeCount = gTpPrefs.getBool("wct", gTp.wakeCount);
    gTp.musVol = gTpPrefs.getUChar("mvol", gTp.musVol);
    gTp.txCount = gTpPrefs.getBool("txc", gTp.txCount);
    gTp.txCountSec = gTpPrefs.getUChar("txcs", gTp.txCountSec);
    gTp.autoOta = gTpPrefs.getBool("aota", gTp.autoOta);
  }
  if (gTp.txCountSec > 5) gTp.txCountSec = 5;
  if (gTp.musVol > 10) gTp.musVol = 6;
  if (gTp.ovalSize >= TPD_OVAL_SIZE_N) gTp.ovalSize = 1;
  if (gTp.ovalSoft >= TPD_OVAL_SOFT_N) gTp.ovalSoft = 2;
  if (gTp.theme >= TPD_THEME_N) gTp.theme = 0;
  if (gTp.bl < 1 || gTp.bl > 16) gTp.bl = 10;
  if (gTp.power > 3) gTp.power = 3;
  d.wakeMs = gTp.wakeMs; d.cmdMs = gTp.cmdMs; d.starMs = gTp.starMs;
  d.powerLevel = gTp.power; d.interleave = gTp.interleave;
  loopMs = gTp.loopMs;
}

static void tpSaveSettings() {
  if (!gTpPrefsOk) return;
  gSdbSetDirty = true;  // the card's settings.txt follows
  gTpPrefs.putUChar("sdRest", 1);  // settings were made here: a card restore never runs over them
  gTpPrefs.putUChar("bl", gTp.bl);
  gTpPrefs.putUShort("tmo", gTp.tmoS);
  gTpPrefs.putBool("kbbl", gTp.kbBl);
  gTpPrefs.putBool("flip", gTp.flip);
  gTpPrefs.putBool("rev", gTp.revWheel);
  gTpPrefs.putBool("vibe", gTp.vibe);
  gTpPrefs.putBool("sd", gTp.sdLog);
  gTpPrefs.putUShort("wake", gTp.wakeMs);
  gTpPrefs.putUShort("cmd", gTp.cmdMs);
  gTpPrefs.putUShort("star", gTp.starMs);
  gTpPrefs.putUChar("pwr", gTp.power);
  gTpPrefs.putBool("il", gTp.interleave);
  gTpPrefs.putUInt("loop", gTp.loopMs);
  gTpPrefs.putUChar("theme", gTp.theme);
  gTpPrefs.putBool("ctr", gTp.centre);
  gTpPrefs.putUChar("ovs", gTp.ovalSize);
  gTpPrefs.putUChar("ovf", gTp.ovalSoft);
  gTpPrefs.putBool("prv", gTp.preview);
  gTpPrefs.putBool("psld", gTp.previewSlide);
  gTpPrefs.putBool("fx", gTp.fx);
  gTpPrefs.putBool("aup", gTp.autoUpd);
  gTpPrefs.putUChar("srs", gTp.scanRest);
  gTpPrefs.putBool("wct", gTp.wakeCount);
  gTpPrefs.putUChar("mvol", gTp.musVol);
  gTpPrefs.putBool("txc", gTp.txCount);
  gTpPrefs.putUChar("txcs", gTp.txCountSec);
  gTpPrefs.putBool("aota", gTp.autoOta);
}
// The saved theme, read before the screen starts (the rest of the settings load later).
static uint8_t tpEarlyTheme(bool* flip) {
  Preferences p;
  *flip = false;
  if (!p.begin("mmpager", true)) return 0;
  const uint8_t t = p.getUChar("theme", 0);
  *flip = p.getBool("flip", false);
  p.end();
  return t < TPD_THEME_N ? t : 0;
}

// ---- favourites: a pattern on each letter, sent by holding the letter -----------------------------
// NVS "mmpager" keys "fa".."fz": the packet bytes (3..29). Kept in RAM as well.
static const uint32_t TP_HOLD_MS = 600;
static int16_t gTpKeyLast = -1;    // the last key number pressed (INFO), raw event below
static uint8_t gTpKeyLastRaw = 0;
struct TpFav { uint8_t len; uint8_t pkt[29]; };
static TpFav gTpFav[26];
static void tpFavLoad() {
  memset(gTpFav, 0, sizeof(gTpFav));
  if (!gTpPrefsOk) return;
  char k[3] = {'f', 'a', 0};
  for (uint8_t i = 0; i < 26; i++) {
    k[1] = (char)('a' + i);
    if (!gTpPrefs.isKey(k)) continue;
    const size_t n = gTpPrefs.getBytes(k, gTpFav[i].pkt, sizeof(gTpFav[i].pkt));
    gTpFav[i].len = (n >= 3 && n <= 29) ? (uint8_t)n : 0;
  }
}
static void tpFavSet(uint8_t i, const uint8_t* p, uint8_t n) {
  if (i >= 26) return;
  char k[3] = {'f', (char)('a' + i), 0};
  if (n >= 3 && n <= 29) {
    memcpy(gTpFav[i].pkt, p, n);
    gTpFav[i].len = n;
    if (gTpPrefsOk) gTpPrefs.putBytes(k, p, n);
  } else {
    gTpFav[i].len = 0;
    if (gTpPrefsOk && gTpPrefs.isKey(k)) gTpPrefs.remove(k);
  }
  gSdbSetDirty = true;
  if (gTpPrefsOk) gTpPrefs.putUChar("sdRest", 1);
}
// The letter a packet is saved on, or -1.
static int tpFavOf(const uint8_t* p, uint8_t n) {
  for (uint8_t i = 0; i < 26; i++)
    if (gTpFav[i].len == n && memcmp(gTpFav[i].pkt, p, n) == 0) return i;
  return -1;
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

static uint32_t gTpBootShownAt = 0;  // when the boot image went up
static const uint32_t TP_BOOT_MIN_MS = 4500;  // the loading screen stays at least this long

static void tpStage(uint8_t st) {
  gTpTrace.stage = st;
  Serial.printf("[pager] step %u %s\n", (unsigned)st, st < TPS_COUNT ? TPS_NAME[st] : "?");
  Serial.flush();
  if (gTpdHold) {  // the loading screen is up: stars move, the bar follows time and steps; at the loop it goes
    const uint32_t stepPct = (uint32_t)(st >= TPS_LOOP ? TPS_LOOP : st) * 100 / TPS_LOOP;
    auto bar = [&]() {
      const uint32_t timePct = (millis() - gTpBootShownAt) * 100 / TP_BOOT_MIN_MS;
      tpdBootBar((uint8_t)(timePct < stepPct ? timePct : stepPct));
    };
    bar();
    tpdLoadTick(millis());
    if (st >= TPS_LOOP) {
      while (millis() - gTpBootShownAt < TP_BOOT_MIN_MS) {
        bar();
        tpdLoadTick(millis());
        delay(5);
      }
      tpdBootBar(100);
      tpdBootEnd();
      tpdFlush();
    }
    return;
  }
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

// ---- rollback: an update is kept only once it has run ------------------------------------------
// The 2.0.17 core's bootloader has app rollback on (CONFIG_BOOTLOADER_APP_ROLLBACK_ENABLE). A new
// image from the Bluetooth or Wi-Fi update starts as "pending verify"; the core would mark it good
// at once in initArduino(). Returning true here leaves that to tpValidService(): the image is kept
// as soon as its start is done and loop() runs (screen, radio, Bluetooth and hub all started). A
// start that resets before that goes back to the previous image. (2.4 waited 20 s: a RST press in
// those 20 s rolled a good update back.) Under the M5 Launcher (a "test" app partition) the
// core's own behaviour is kept, so the Launcher's layout is never rolled back by us.
extern "C" bool verifyRollbackLater() {
  return esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_APP_TEST, nullptr) == nullptr;
}
static bool gTpValidDone = false;
static bool tpPendingVerify() {
  const esp_partition_t* run = esp_ota_get_running_partition();
  esp_ota_img_states_t st;
  return run && esp_ota_get_state_partition(run, &st) == ESP_OK && st == ESP_OTA_IMG_PENDING_VERIFY;
}
static void tpMarkValid() {
  if (gTpValidDone) return;
  gTpValidDone = true;
  if (tpPendingVerify()) {
    const esp_err_t e = esp_ota_mark_app_valid_cancel_rollback();
    Serial.printf("[pager] update kept (%d)\n", (int)e);
  }
}
static void tpValidService(uint32_t now) {
  (void)now;
  if (!gTpValidDone) tpMarkValid();
}

// ---- commands (the same parser as the phone's CMD writes) ---------------------------------------
static const char* gTpLastErr = nullptr;
// ---- the band's corners on the screen frame -------------------------------------------------------
// A pattern the pager sends or hears plays on the frame: the band's E9 effect through the app's
// band engine (corners LED1..4 on the frame; the centre LED0 as a box in the middle, under the menus), a
// wand code as its palette colour on all four corners. A corner that is dark shows the theme.
static mb::Timeline gTpGlowTl;
static bool     gTpGlowOn = false, gTpGlowWand = false;
static uint32_t gTpGlowAt = 0, gTpGlowWandMs = 0, gTpGlowDrawAt = 0;
static uint16_t gTpGlowWandC = 0;
static uint8_t  gTpGlowPend[29], gTpGlowPendLen = 0;
static uint8_t  gTpGlowCur[29], gTpGlowCurLen = 0;
static const uint32_t TP_GLOW_FRAME_MS = 33;

static void tpGlowQueue(const uint8_t* p, uint8_t n) {
  if (n < 3 || n > 29) return;
  // The same pattern again while it still plays (a heard band repeats its packet) is not restarted.
  if (gTpGlowOn && n == gTpGlowCurLen && memcmp(p, gTpGlowCur, n) == 0) return;
  memcpy(gTpGlowPend, p, n);
  gTpGlowPendLen = n;
}

static uint8_t tpHexNib(char c) { return (uint8_t)(c <= '9' ? c - '0' : (c | 0x20) - 'a' + 10); }

// ---- the pager's vibration motor (TI DRV2605 at 0x5A, powered by the expander's DRV_EN) -----------
// LilyGoLib's pager setup (LilyGo_LoRa_Pager.cpp initDrv, SensorLib HapticDriver_DRV2605 initImpl):
// ERM motor, open loop. A pattern's buzz plays as the band's own pulses (BandBlocks.buzzPulses in
// the app: milliseconds and strength 0..255) in real-time playback, strength straight into RTP_INPUT
// (unsigned). The chip is powered only while a buzz plays.
static const uint8_t TP_I2C_DRV = 0x5A;
struct TpPulse { uint16_t ms; uint8_t strength; };
static TpPulse  gTpVib[90];
static uint8_t  gTpVibN = 0, gTpVibI = 0;
static uint32_t gTpVibAt = 0;      // when pulse gTpVibI started
static bool     gTpVibOn = false;  // the chip is powered and playing

static uint8_t tpBuzzPulses(uint8_t pattern, TpPulse* out, uint8_t cap) {
  uint8_t n = 0;
  auto add = [&](uint16_t ms, uint8_t v) { if (n < cap) out[n++] = {ms, v}; };
  auto taps = [&](const uint16_t* on, uint8_t k, uint16_t gap) {
    for (uint8_t i = 0; i < k; i++) { if (i) add(gap, 0); add(on[i], 255); }
  };
  switch (pattern & 0x0F) {
    case 1: { static const uint16_t a[] = {85}; taps(a, 1, 0); break; }
    case 2: { static const uint16_t a[] = {85, 85}; taps(a, 2, 250); break; }
    case 3: { static const uint16_t a[] = {85, 85, 85}; taps(a, 3, 250); break; }
    case 4: { static const uint16_t a[] = {85, 200, 300}; taps(a, 3, 100); break; }
    case 5: { static const uint16_t a[] = {85, 85, 85, 85, 85, 85}; taps(a, 6, 100); break; }
    case 6: {
      static const uint16_t s3[] = {85, 85, 85}, l3[] = {170, 170, 170};
      taps(s3, 3, 85); add(85, 0); taps(l3, 3, 170); add(170, 0); taps(s3, 3, 85);
      break;
    }
    case 7: {  // strength climbs, falls and climbs again in 20 ms steps
      uint8_t ramp[28];
      for (uint8_t k = 0; k < 28; k++) { const int v = 1 + k * 245 / 27; ramp[k] = (uint8_t)(v > 246 ? 246 : v); }
      for (uint8_t k = 0; k < 28; k++) add(20, ramp[k]);
      for (int k = 27; k >= 0; k--) add(20, ramp[k]);
      for (uint8_t k = 0; k < 28; k++) add(20, ramp[k]);
      break;
    }
    case 8: {
      static const uint8_t v[] = {10, 55, 110, 155, 210, 255, 210, 155, 110, 55};
      for (uint8_t i = 0; i < 10; i++) { if (i) add(35, 0); add(85, v[i]); }
      break;
    }
    case 9: add(150, 255); break;
    case 10: add(350, 255); break;
    case 11: add(700, 255); break;
    default: break;
  }
  return n;
}

static void tpVibStop() {
  if (!gTpVibOn) { gTpVibN = 0; return; }
  tpI2cWrite8(TP_I2C_DRV, 0x02, 0x00);  // RTP_INPUT 0
  tpI2cWrite8(TP_I2C_DRV, 0x01, 0x40);  // MODE: standby
  if (gTpXOk) tpxOut(TPX_DRV_EN, false);
  gTpVibOn = false;
  gTpVibN = 0;
}

// Powers the chip and sets it up as LilyGoLib does; false when it does not answer.
static bool tpVibChipOn() {
  if (!gTpXOk) return false;
  tpxOut(TPX_DRV_EN, true);
  delay(2);  // the DRV2605 takes I2C 250 us after EN goes high
  const int st = tpI2cRead8(TP_I2C_DRV, 0x00);
  const int id = st < 0 ? -1 : (st >> 5);
  if (id != 3 && id != 4 && id != 5 && id != 6 && id != 7) { tpxOut(TPX_DRV_EN, false); return false; }
  tpI2cWrite8(TP_I2C_DRV, 0x01, 0x00);  // MODE: internal trigger, out of standby
  tpI2cWrite8(TP_I2C_DRV, 0x02, 0x00);  // RTP_INPUT
  tpI2cWrite8(TP_I2C_DRV, 0x0D, 0x00);  // overdrive time offset
  tpI2cWrite8(TP_I2C_DRV, 0x0E, 0x00);  // sustain +
  tpI2cWrite8(TP_I2C_DRV, 0x0F, 0x00);  // sustain -
  tpI2cWrite8(TP_I2C_DRV, 0x10, 0x00);  // brake
  tpI2cWrite8(TP_I2C_DRV, 0x13, 0x64);  // audio max
  const int fb = tpI2cRead8(TP_I2C_DRV, 0x1A);
  if (fb >= 0) tpI2cWrite8(TP_I2C_DRV, 0x1A, (uint8_t)(fb & 0x7F));  // FEEDBACK: ERM
  const int c3 = tpI2cRead8(TP_I2C_DRV, 0x1D);
  if (c3 >= 0) tpI2cWrite8(TP_I2C_DRV, 0x1D, (uint8_t)(c3 | 0x20 | 0x08));  // CONTROL3: ERM open loop, RTP unsigned
  tpI2cWrite8(TP_I2C_DRV, 0x03, 0x01);  // LIBRARY 1 (ERM), as LilyGoLib selects
  tpI2cWrite8(TP_I2C_DRV, 0x01, 0x05);  // MODE: real-time playback
  return true;
}

// The buzz at the end of a band pattern's program (B1..BB), if any and if the setting is on.
static void tpVibStartPacket(const uint8_t* p, uint8_t n, uint32_t now) {
  if (!gTp.vibe) return;
  const uint8_t* body = nullptr;
  uint8_t bodyLen = 0;
  if (!bandE9Body(p, n, &body, &bodyLen) || bodyLen < 3) return;
  const uint8_t last = body[bodyLen - 1];
  if (last < 0xB1 || last > 0xBB) return;
  const uint8_t k = tpBuzzPulses(last & 0x0F, gTpVib, (uint8_t)(sizeof(gTpVib) / sizeof(gTpVib[0])));
  if (!k) return;
  if (!gTpVibOn && !tpVibChipOn()) return;
  gTpVibOn = true;
  gTpVibN = k;
  gTpVibI = 0;
  gTpVibAt = now;
  tpI2cWrite8(TP_I2C_DRV, 0x02, gTpVib[0].strength);
}

static void tpVibService(uint32_t now) {
  if (!gTpVibOn) return;
  bool changed = false;
  while (gTpVibI < gTpVibN && now - gTpVibAt >= gTpVib[gTpVibI].ms) {
    gTpVibAt += gTpVib[gTpVibI].ms;
    gTpVibI++;
    changed = true;
  }
  if (gTpVibI >= gTpVibN) { tpVibStop(); return; }
  if (changed) tpI2cWrite8(TP_I2C_DRV, 0x02, gTpVib[gTpVibI].strength);
}

static uint32_t tpVibNextMs(uint32_t now) {
  if (!gTpVibOn || gTpVibI >= gTpVibN) return 0xFFFFFFFFu;
  const uint32_t since = now - gTpVibAt, d = gTpVib[gTpVibI].ms;
  return since >= d ? 0 : d - since;
}

static void tpGlowStart(uint32_t now) {
  const uint8_t n = gTpGlowPendLen;
  gTpGlowPendLen = 0;
  const uint8_t* p = gTpGlowPend;
  const uint8_t* body = nullptr;
  uint8_t bodyLen = 0;
  if (relayPacketKind(p, n) == RELAY_KIND_WAND) {
    const uint8_t idx = p[n - 1] & 0x1F;
    if (idx >= 30) return;  // off / unique / random: no single colour to show
    const char* h = mb::detail::kPaletteHex + idx * 6;
    gTpGlowWandC = tpd565((uint8_t)(tpHexNib(h[0]) << 4 | tpHexNib(h[1])), (uint8_t)(tpHexNib(h[2]) << 4 | tpHexNib(h[3])),
                          (uint8_t)(tpHexNib(h[4]) << 4 | tpHexNib(h[5])));
    gTpGlowWand = true;
    gTpGlowWandMs = gEngine.set.starMs ? gEngine.set.starMs : 1000;
  } else if (bandE9Body(p, n, &body, &bodyLen) && bodyLen > 0 && mb::render(body, bodyLen, &gTpGlowTl)) {
    gTpGlowWand = false;
    tpVibStartPacket(p, n, now);  // the band plays this program: its buzz on the pager's motor
  } else {
    return;
  }
  memcpy(gTpGlowCur, p, n);
  gTpGlowCurLen = n;
  gTpGlowOn = true;
  gTpGlowAt = now;
  gTpGlowDrawAt = 0;
}

// Settings: the oval shows in the accent colour for a moment while its size / softness turn.
static uint32_t gTpOvalShowUntil = 0;
static bool     gTpOvalShown = false;
static void tpGlowPreview(uint32_t now) {
  gTpOvalShowUntil = now + 1500;
  if (gTpOvalShowUntil == 0) gTpOvalShowUntil = 1;
  gTpOvalShown = false;
  tpdInvalidate();  // the old oval's rows are drawn again
}

static void tpGlowService(uint32_t now, bool lit) {
  if (gTpGlowPendLen) tpGlowStart(now);
  if (!gTpGlowOn && gTpOvalShowUntil) {
    if (!lit || (int32_t)(now - gTpOvalShowUntil) >= 0) {
      gTpOvalShowUntil = 0;
      gTpOvalShown = false;
      tpdBox(0, lit);
    } else if (!gTpOvalShown) {
      gTpOvalShown = true;
      tpdBox(gTpdAccent, true);
    }
  }
  if (!gTpGlowOn) return;
  const uint32_t t = now - gTpGlowAt;
  bool ended = false;
  uint16_t c[4], centre = 0;
  if (gTpGlowWand) {
    ended = t >= gTpGlowWandMs;
    for (uint8_t i = 0; i < 4; i++) c[i] = gTpGlowWandC;
    centre = gTpGlowWandC;
  } else {
    mb::RGB8 leds[5];
    gTpGlowTl.ledsAt((int)t, leds, &ended);
    for (uint8_t i = 0; i < 4; i++) {
      const mb::RGB8& l = leds[1 + i];
      c[i] = (l.r | l.g | l.b) ? tpd565(l.r, l.g, l.b) : gTpdBg;
    }
    const mb::RGB8& l0 = leds[0];
    centre = (l0.r | l0.g | l0.b) ? tpd565(l0.r, l0.g, l0.b) : 0;
    if (centre == 0 && (l0.r | l0.g | l0.b)) centre = 0x0001;  // a very dim LED is still a box
  }
  if (ended) {
    gTpGlowOn = false;
    gTpGlowCurLen = 0;
    if (lit) tpdCornersRest();
    else gTpdCornerOk = false;  // put back at the next draw
    tpdBox(0, lit);
    return;
  }
  if (!lit || now - gTpGlowDrawAt < TP_GLOW_FRAME_MS) return;
  gTpGlowDrawAt = now;
  tpdCorners(c);
  tpdBox(gTp.centre ? centre : 0, true);
}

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

// Transmits a packet now, with no gate. The interrogate-before-transmit countdown and (later) the
// music sync call this directly so they never pop up a countdown on themselves.
static void tpTransmitNow(const uint8_t* p, uint8_t n) {
  char hex[2 * 31 + 1], json[120];
  tpHex(hex, p, n);
  snprintf(json, sizeof(json), "{\"action\":\"transmit\",\"hex\":\"%s\"}", hex);
  if (tpCommand(json)) tpGlowQueue(p, n);
}

// ---- interrogate before transmit (3.0.5) -------------------------------------------------------
// With gTp.txCount on, a user send first wakes the bands and counts how many are near (hub_scan's
// telemetry scan after the same wake ping interrogate sends: no separate packet exists), shows the
// number in a pop-up with a countdown the user can cancel, then transmits. The pop-up stays up
// through the send and lingers a moment so the count can be read. txCountSec 0: send at once, still
// showing the pop-up. The state machine runs in tpTxCountService() (defined lower, where the draw
// helpers and gTpDirty are in scope).
static const uint32_t TP_TXC_COUNT_MS  = 1500;  // listen window for the band count
static const uint32_t TP_TXC_LINGER_MS = 1500;  // pop-up stays this long after the send
static uint8_t  gTxcPkt[29];
static uint8_t  gTxcLen = 0;
static uint8_t  gTxcPhase = 0;    // 0 off, 1 counting, 2 counting down, 3 sent (lingering)
static uint32_t gTxcUntil = 0;
static int32_t  gTxcCount = -1;
static bool tpTxCountActive() { return gTxcPhase != 0; }
static void tpTxCountBegin(const uint8_t* p, uint8_t n) {
  if (n == 0 || n > sizeof(gTxcPkt)) return;
  memcpy(gTxcPkt, p, n);
  gTxcLen = n;
  gTxcCount = -1;
  gTxcPhase = 1;
  const uint32_t now = millis();
  gTxcUntil = now + TP_TXC_COUNT_MS;
  tpCommand("{\"action\":\"interrogate\"}");   // the wake ping the count listens after
  hubScanCountStart(now, TP_TXC_COUNT_MS);     // false if a count already runs: phase 1 waits for it
  gTpLastErr = nullptr;
}
// The gate every user send goes through.
static void tpSendPacket(const uint8_t* p, uint8_t n) {
  if (gTp.txCount) { tpTxCountBegin(p, n); return; }
  tpTransmitNow(p, n);
}
static void tpToast(const char* s);
// Space / SEND on a page: the packet goes out and the footer says so (silent when the pop-up runs).
static void tpSendShow(const uint8_t* p, uint8_t n) {
  tpSendPacket(p, n);
  if (!gTp.txCount) tpToast(gTpLastErr ? gTpLastErr : "SENDING");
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
  if (tpCommand(json)) tpGlowQueue(p, n);
}

// ---- library (the hub's current records, NS_LIB) -----------------------------------------------
struct TpLib {
  uint32_t seq;
  uint8_t  len;
  uint8_t  kind;      // RelayKind
  uint8_t  pkt[29];
  char     label[37];
  char     desc[64];  // bandDescribe(): the app's name, colours and effect, uppercase, for search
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

// Undo the CC04 "wake all" widening: a wake record broadened from CC 03 00 01 00 to
// CC 04 00 01 00 80 is put back to CC 03 00 01 00. Two effects: the stored packet transmits the
// original wake ping that woke the bands 100%, and a re-heard widened copy normalises to the same
// bytes as its CC03 original, so the library shows one entry, not two. 'out' needs room for n bytes
// (the result is never longer than the input). Returns the normalised length.
static uint8_t tpDewiden(const uint8_t* p, uint8_t n, uint8_t* out) {
  uint8_t j = 0;
  for (uint8_t i = 0; i < n; ) {
    if (i + 6 <= n && p[i] == 0xCC && p[i + 1] == 0x04 &&
        p[i + 2] == 0x00 && p[i + 3] == 0x01 && p[i + 4] == 0x00 && p[i + 5] == 0x80) {
      out[j++] = 0xCC; out[j++] = 0x03; out[j++] = 0x00; out[j++] = 0x01; out[j++] = 0x00;
      i += 6;
    } else {
      out[j++] = p[i++];
    }
  }
  return j;
}

// The canonical form by which two library entries are "the same packet": de-widened (above), then
// with the zero-length E0..E3 repeat/channel markers dropped. Those markers never change the light
// the band plays (docs/PACKET_REFERENCE.md sections 2-3): they are a 5 s repeat guard, and RE-FIRE
// EVERY SEND rotates the marker on each send, so one pattern is heard as E1 00 ..., E2 00 ...,
// E3 00 ..., byte-different copies of the same look. Matching on the canonical form collapses those
// to one entry while leaving genuinely different effects (different E9 body, colour or params)
// distinct. 'out' needs room for n bytes (never longer than the input). Returns the canonical length.
static uint8_t tpCanon(const uint8_t* p, uint8_t n, uint8_t* out) {
  uint8_t tmp[sizeof(gTpLib[0].pkt)];
  const uint8_t m = tpDewiden(p, n, tmp);
  if (m < 2 || tmp[0] != 0x83 || tmp[1] != 0x01) { memcpy(out, tmp, m); return m; }
  uint8_t j = 0;
  out[j++] = tmp[0];
  out[j++] = tmp[1];
  uint8_t i = 2;
  while (i < m) {
    const uint8_t type = tmp[i];
    if (i + 1 >= m) { out[j++] = tmp[i++]; break; }   // trailing byte with no length: keep it
    const uint8_t lenb = tmp[i + 1];
    if (type == 0xCF && lenb == 0x9B) {               // legacy Starlight record takes the rest
      while (i < m) out[j++] = tmp[i++];
      break;
    }
    const uint8_t vlen = (uint8_t)(lenb & 0x1F);
    uint8_t rec = (uint8_t)(2 + vlen);
    if ((uint16_t)i + rec > m) rec = (uint8_t)(m - i);                       // truncated: keep rest
    if (type >= 0xE0 && type <= 0xE3 && vlen == 0) { i = (uint8_t)(i + rec); continue; }  // drop marker
    for (uint8_t k = 0; k < rec; k++) out[j++] = tmp[i + k];
    i = (uint8_t)(i + rec);
  }
  return j;
}

// Finds a stored entry that is the same packet as p (length n), comparing the canonical form so a
// re-heard copy that differs only by the CC04 widening or a rotated E0..E3 marker matches the one
// already shown. p is the de-widened packet from tpLibTake; tpCanon's de-widening is idempotent.
static int tpLibFind(const uint8_t* p, uint8_t n) {
  uint8_t qc[sizeof(gTpLib[0].pkt)];
  const uint8_t qn = tpCanon(p, n, qc);
  for (uint16_t i = 0; i < gTpLibN; i++) {
    uint8_t ec[sizeof(gTpLib[0].pkt)];
    const uint8_t en = tpCanon(gTpLib[i].pkt, gTpLib[i].len, ec);
    if (en == qn && memcmp(ec, qc, qn) == 0) return (int)i;
  }
  return -1;
}

static void tpLibTake(const DbEntry& e) {
  Body b;
  RecordClass cls;
  if (!decodeBody(e.body, e.bodyLen, &b, &cls).ok()) return;
  if (b.key.ns != NS_LIB) return;
  // Normalise the CC04 "wake all" widening back to the original CC03 wake ping before storing or
  // matching, so re-heard widened copies collapse onto their CC03 original (one row, not two) and
  // the stored packet transmits the wake that worked. Find always runs, on a full rebuild too, so
  // duplicates collapse there as well.
  uint8_t pkt[sizeof(gTpLib[0].pkt)];
  uint8_t plen = b.key.len;
  if (plen > sizeof(pkt)) plen = sizeof(pkt);
  plen = tpDewiden(b.key.packet, plen, pkt);
  int at = tpLibFind(pkt, plen);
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
  } else if (e.seq < gTpLib[at].seq) {
    return;  // a duplicate copy that is older than the one already shown; keep the newer
  }
  TpLib& t = gTpLib[at];
  t.seq = e.seq;
  t.len = plen;
  memcpy(t.pkt, pkt, plen);
  t.kind = relayPacketKind(t.pkt, t.len);
  uint8_t j = 0;
  for (uint8_t i = 0; i < b.labelLen && j < sizeof(t.label) - 1; i++) {
    const uint8_t c = b.label[i];
    if (c >= 32 && c < 127) t.label[j++] = (char)c;
    else if (c >= 0xC0 && j > 0 && t.label[j - 1] != '?') t.label[j++] = '?';  // a non-ASCII letter
  }
  t.label[j] = '\0';
  bandDescribe(t.pkt, t.len, t.desc, sizeof(t.desc));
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

static void droidOnHeard(const uint8_t* b, uint8_t n, int8_t rssi, const uint8_t* addr);  // tpager_droid.h

static void tpOnHeard(const HsHeard& h, bool show, bool learned) {
  const uint32_t now = millis();
  droidOnHeard(h.bytes, h.len, h.rssi, h.addr);  // picks droid beacons into the nearby-droids list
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
  tpGlowQueue(h.bytes, h.len);
  sdlLog(now, tpWall(now), "ble", h.rssi, h.bytes, h.len, show, learned);
}
#undef MM_HEARD_HOOK
#define MM_HEARD_HOOK tpOnHeard

static void tpOnTag(const TpTag& t, bool isNew) {
  const uint32_t now = millis();
  sdlLog(now, tpWall(now), "nfc", 0, t.uid, t.uidLen, false, isNew);
  gTpDirty = true;
}

static bool     gTpLit = true;  // the screen is on

// ---- patron count (3.0) -----------------------------------------------------------------------------
// Each time the screen wakes (and once after boot): the wake ping (RELAY_WAKE_PING_HEX, no light or
// buzz), then the guest MagicBands heard for TP_COUNT_MS (hub_scan.h: only a hash of each sender,
// dropped when the count ends). The number shows in the title bar. With a GPS fix (or after
// TP_COUNT_GPS_WAIT_MS without one) a line goes to /magicmaker/patrons.csv:
//   wall_ms,lat,lon,count   (wall_ms: the hub clock, else the GPS clock; lat/lon empty without a fix)
static const uint32_t TP_COUNT_MS = 10000;
static const uint32_t TP_COUNT_GPS_WAIT_MS = 90000;
static const uint32_t TP_COUNT_FIX_AGE_MS = 120000;
static bool     gTpCountWant = false;     // the screen woke: count at the next loop
static bool     gTpCountPend = false;     // a finished count waits for its line in the file
static int32_t  gTpCountN = -1;
static uint32_t gTpCountAt = 0;
static int64_t  gTpCountWall = -1;
static bool tpUpdBusyNow();
static void tpCountFire(uint32_t now) {
  gTpCountWant = false;
  if (!gTp.wakeCount || tpUpdBusyNow()) return;
  if (!hubScanCountStart(now, TP_COUNT_MS + gEngine.set.pingMs)) return;
  tpCommand("{\"action\":\"interrogate\"}");
  gpsPower(true);
  gTpCountAt = now;
  gTpCountWall = tpWall(now);
}
static void tpCountWrite(uint32_t now) {
  if (gTpSafe || gEngine.timedJob() || !sdlMount(now)) return;  // tried again next loop
  int64_t wall = gTpCountWall;
  if (wall < 0) {
    const int64_t g = gpsUtcMs(now);
    if (g >= 0) wall = g - (int64_t)(now - gTpCountAt);
  }
  char line[96], wt[24] = "", la[16] = "", lo[16] = "";
  if (wall >= 0) snprintf(wt, sizeof(wt), "%lld", (long long)wall);
  if (gpsFresh(now, TP_COUNT_FIX_AGE_MS)) {
    snprintf(la, sizeof(la), "%.6f", gGpsLat);
    snprintf(lo, sizeof(lo), "%.6f", gGpsLon);
  }
  const int n = snprintf(line, sizeof(line), "%s,%s,%s,%ld\n", wt, la, lo, (long)gTpCountN);
  File f = SD.open("/magicmaker/patrons.csv", FILE_APPEND);
  if (!f) { gTpCountPend = false; return; }
  if (f.size() == 0) f.print("wall_ms,lat,lon,count\n");
  f.write((const uint8_t*)line, (size_t)n);
  f.close();
  gTpCountPend = false;
}
static void tpCountService(uint32_t now) {
  gpsService(now);
  // The transmit pop-up owns the band count while it runs: don't start a wake count
  // or take a finished one out from under it (both share the one-shot hubScanCount).
  if (gTxcPhase == 1) return;
  if (gTpCountWant && now > 3000) tpCountFire(now);
  int32_t n;
  if (hubScanCountTake(&n)) {
    gTpCountN = n;
    gTpCountPend = true;
    gTpDirty = true;
  }
  if (gTpCountPend && (gpsFresh(now, TP_COUNT_FIX_AGE_MS) || now - gTpCountAt >= TP_COUNT_GPS_WAIT_MS)) tpCountWrite(now);
  // The GPS stays on while the screen is lit (a quicker fix next time), off once nothing waits on it.
  if (gGpsOn && !gTpCountPend && !hubScanCounting() && (!gTpLit || !gTp.wakeCount)) gpsPower(false);
}

// ---- UI state ------------------------------------------------------------------------------------
enum TpPage : uint8_t { TP_HOME = 0, TP_LIBRARY, TP_LAB, TP_IMAGINE, TP_PROGRAMS, TP_SCANNER, TP_NFC, TP_DEVICES, TP_SETTINGS, TP_INFO,
                        TP_ACTION, TP_WIFI, TP_NETS, TP_NETSCAN, TP_TEXT, TP_UPDASK, TP_MUSIC, TP_DROID };
// HOME's lines and the page each opens (2.9 order: library, imagine, lab, devices, settings first).
static const char* const TP_MENU[] = {"LIBRARY", "IMAGINE", "LAB", "DROID", "DEVICES", "SETTINGS", "MUSIC", "PROGRAMS", "SCANNER", "NFC READER", "INFO"};
static const uint8_t TP_MENU_PAGE[] = {TP_LIBRARY, TP_IMAGINE, TP_LAB, TP_DROID, TP_DEVICES, TP_SETTINGS, TP_MUSIC, TP_PROGRAMS, TP_SCANNER, TP_NFC, TP_INFO};
static const uint8_t TP_MENU_N = 11;

static uint8_t  gTpPage = TP_HOME;
static uint8_t  gTpBack = TP_HOME;      // ACTION returns here
static int16_t  gTpBackSel = 0, gTpBackTop = 0;  // the list position ACTION returns to
static int16_t  gTpSel = 0, gTpTop = 0;
static int16_t  gTpHomeSel = 0;
static char     gTpFilter[17] = "";
// LIBRARY keeps its line by the packet, not the index: new patterns arrive at the top (newest first),
// a refresh rebuilds the list, a filter changes it. gTpLibKeyOff: the line's place on the screen.
static uint8_t  gTpLibKeyLen = 0;
static uint8_t  gTpLibKey[29];
static int16_t  gTpLibKeyOff = 0;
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
    gTpCountWant = true;  // 3.0: patron count on every wake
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
  char hay[37 + 64 + 2 * 29 + 4];
  char hex[2 * 29 + 1];
  tpHex(hex, t.pkt, t.len);
  snprintf(hay, sizeof(hay), "%s %s %s", t.label, t.desc, hex);
  char* w = hay;  // upper case, spaces dropped (the filter has none)
  for (const char* p = hay; *p; p++)
    if (*p != ' ') *w++ = (char)toupper((unsigned char)*p);
  *w = '\0';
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

// The filtered-view index of the entry with these bytes; -1 when it is not in the view.
static int tpLibViewOf(const uint8_t* p, uint8_t len) {
  int n = 0;
  for (int k = (int)gTpLibN - 1; k >= 0; k--) {
    if (!tpMatch(gTpLib[k])) continue;
    if (gTpLib[k].len == len && memcmp(gTpLib[k].pkt, p, len) == 0) return n;
    n++;
  }
  return -1;
}
static void tpLibKeySet(int k, int16_t off) {
  if (k < 0) { gTpLibKeyLen = 0; return; }
  gTpLibKeyLen = gTpLib[k].len;
  memcpy(gTpLibKey, gTpLib[k].pkt, gTpLibKeyLen);
  gTpLibKeyOff = off;
}

static const char* tpKindName(uint8_t k) {
  switch (k) {
    case RELAY_KIND_BAND: return "B";
    case RELAY_KIND_WAND: return "W";
    case RELAY_KIND_PING: return "P";
    default: return "?";
  }
}

// ---- what each library line plays: a mini picture and the vibrate-only mark ---------------------
// TPD_MINI_N moments of the band's main loop (each the brightest of its three frames), five LEDs
// each; a wand code is its palette colour. vib: the program ends in a buzz (B1..BB, the band's
// vibration patterns, the same last-byte rule as the app's Lab); dark: no LED ever lights.
struct TpMiniCache {
  uint8_t  len;
  uint8_t  pkt[29];
  bool     vib, dark;
  uint16_t c[TPD_MINI_N][5];
  uint16_t f[30][5];  // every frame of the main loop, for the animated picture
};
static const uint8_t TP_MINI_SLOTS = 24;
static TpMiniCache gTpMini[TP_MINI_SLOTS];
static uint8_t gTpMiniNext = 0;
static mb::Timeline gTpMiniTl;  // about 640 bytes: kept off the stack

static const TpMiniCache& tpMiniOf(const uint8_t* p, uint8_t n) {
  for (uint8_t i = 0; i < TP_MINI_SLOTS; i++) {
    if (gTpMini[i].len == n && memcmp(gTpMini[i].pkt, p, n) == 0) return gTpMini[i];
  }
  TpMiniCache& m = gTpMini[gTpMiniNext];
  gTpMiniNext = (uint8_t)((gTpMiniNext + 1) % TP_MINI_SLOTS);
  memset(&m, 0, sizeof(m));
  m.len = n;
  memcpy(m.pkt, p, n);
  m.dark = true;
  // Stripes top to bottom: top-left, top-right, centre, bottom-right, bottom-left (LED4, 1, 0, 2, 3).
  static const uint8_t order[5] = {4, 1, 0, 2, 3};
  const uint8_t* body = nullptr;
  uint8_t bodyLen = 0;
  if (relayPacketKind(p, n) == RELAY_KIND_WAND) {
    const uint8_t idx = p[n - 1] & 0x1F;
    if (idx < 30) {
      const char* h = mb::detail::kPaletteHex + idx * 6;
      const uint16_t c = tpd565((uint8_t)(tpHexNib(h[0]) << 4 | tpHexNib(h[1])), (uint8_t)(tpHexNib(h[2]) << 4 | tpHexNib(h[3])),
                                (uint8_t)(tpHexNib(h[4]) << 4 | tpHexNib(h[5])));
      for (uint8_t k = 0; k < TPD_MINI_N; k++)
        for (uint8_t s = 0; s < 5; s++) m.c[k][s] = c;
      for (uint8_t f = 0; f < 30; f++)
        for (uint8_t s = 0; s < 5; s++) m.f[f][s] = c;
      m.dark = false;
    }
  } else if (bandE9Body(p, n, &body, &bodyLen) && bodyLen > 2) {
    const uint8_t last = body[bodyLen - 1];
    m.vib = last >= 0xB1 && last <= 0xBB;
    if (mb::render(body, bodyLen, &gTpMiniTl)) {
      for (uint8_t k = 0; k < TPD_MINI_N; k++) {
        int best = -1, bestSum = -1;
        for (uint8_t f = (uint8_t)(k * 3); f < (uint8_t)(k * 3 + 3) && f < 30; f++) {
          int sum = 0;
          for (uint8_t l = 0; l < 5; l++) sum += gTpMiniTl.main[f].leds[l].r + gTpMiniTl.main[f].leds[l].g + gTpMiniTl.main[f].leds[l].b;
          if (sum > bestSum) { bestSum = sum; best = f; }
        }
        for (uint8_t s = 0; s < 5; s++) {
          const mb::RGB8& l = gTpMiniTl.main[best].leds[order[s]];
          m.c[k][s] = (l.r | l.g | l.b) ? tpd565(l.r, l.g, l.b) : 0;
        }
      }
      for (uint8_t f = 0; f < 30; f++)
        for (uint8_t s = 0; s < 5; s++) {
          const mb::RGB8& l = gTpMiniTl.main[f].leds[order[s]];
          m.f[f][s] = (l.r | l.g | l.b) ? tpd565(l.r, l.g, l.b) : 0;
        }
      // Dark only when no frame of the whole effect (main loop and fade) lights an LED.
      for (uint8_t f = 0; f < 30 && m.dark; f++)
        for (uint8_t l = 0; l < 5; l++) {
          const mb::RGB8& x = gTpMiniTl.main[f].leds[l];
          if (x.r | x.g | x.b) { m.dark = false; break; }
        }
      for (int f = 0; f < gTpMiniTl.fadeCount && m.dark; f++)
        for (uint8_t l = 0; l < 5; l++) {
          const mb::RGB8& x = gTpMiniTl.fade[f].leds[l];
          if (x.r | x.g | x.b) { m.dark = false; break; }
        }
    } else {
      m.vib = false;  // the band ignores this program: no V
    }
  }
  return m;
}

static uint32_t gTpFxTick = 0, gTpFxAt = 0;  // sparkle / animated-preview step
struct TpScanRest { uint16_t onS, offS; };
static const TpScanRest TP_SCAN_RESTS[] = {{0, 0}, {5, 5}, {5, 15}, {5, 55}};
static const uint8_t TP_SCAN_REST_N = sizeof(TP_SCAN_RESTS) / sizeof(TP_SCAN_RESTS[0]);
// A line's mini picture at the end of a row: off with PREVIEWS off; with ANIMATED PREVIEW on, the
// pattern's 30 frames scroll through its cells (cell k shows frame tick + 3k), like the band playing.
static void tpMiniShow(uint8_t row, const TpMiniCache& m) {
  if (!gTp.preview || m.dark) return;
  const uint8_t col = (uint8_t)(TPD_COLS - TPD_MINI_N);
  if (gTp.previewSlide) {  // the old look: the pattern's frames slide across the cells
    static uint16_t buf[TPD_MINI_N][5];
    for (uint8_t k = 0; k < TPD_MINI_N; k++) memcpy(buf[k], m.f[(gTpFxTick + k * 3u) % 30u], sizeof(buf[k]));
    tpdMini(row, col, buf);
    return;
  }
  // Default: the band's five LEDs in their real positions, the pattern playing in place as on the band.
  // m.f[f] stores the frame's LEDs in band-face order (0 top-left, 1 top-right, 2 centre, 3 bot-right, 4 bot-left).
  tpdMiniBand(row, col, m.f[gTpFxTick % 30u]);
}

// ---- sparkle (2.9): twinkling stars, a wand-tip cursor, a comet on each send ------------------
// Everything here only runs while the screen is lit; SPARKLE & MAGIC off draws the plain screen.
static const uint32_t TP_FX_MS = 120;    // one animation step
static uint32_t gTpFxSent = 0, gTpCometAt = 0;
static bool     gTpComet = false;
static const char TP_TWINKLE[] = "  .+*+.  ";  // one star's life, a char per step
static char tpTwinkle(uint8_t phase) { return TP_TWINKLE[(gTpFxTick + phase) % (sizeof(TP_TWINKLE) - 1)]; }
static void tpStar(uint8_t row, uint8_t col, uint8_t phase) {
  const char c[2] = {tpTwinkle(phase), 0};
  if (c[0] != ' ') tpdPut(row, col, c, TPC_ACCENT);
}

static void tpListRow(uint8_t row, bool sel, const char* text, bool miniGap = false) {
  char buf[TPD_COLS + 1];
  const char cur = !sel ? ' ' : (gTp.fx ? ((gTpFxTick >> 1) & 1 ? '+' : '*') : '>');  // the wand's tip
  snprintf(buf, sizeof(buf), "%c%s", cur, text);
  tpdLine(row, buf, sel ? TPC_SEL : TPC_NORMAL);
  // Library rows carry a mini pattern picture in the last TPD_MINI_N cells. Stop the selection bar
  // one cell short of it so the highlight never sits behind the band animation and a blank gap cell
  // keeps the two apart; the mini's own dark cells then show the plain row background, not the
  // highlight colour.
  if (miniGap && sel && row < TPD_ROWS)
    for (uint8_t c = (uint8_t)(TPD_COLS - TPD_MINI_N - 1); c < TPD_COLS; c++) gTpdAttr[row][c] = TPC_NORMAL;
}

static void tpScrollTo(int16_t sel, int16_t rows) {
  if (sel < gTpTop) gTpTop = sel;
  if (sel >= gTpTop + rows) gTpTop = (int16_t)(sel - rows + 1);
  if (gTpTop < 0) gTpTop = 0;
}

static void tpTitle(const char* title) {
  tpdLine(0, title, TPC_TITLE);
  char b[24], cnt[10] = "";
  // 3.0: the last patron count ("..": the first one is running)
  if (gTp.wakeCount) {
    if (gTpCountN >= 0) snprintf(cnt, sizeof(cnt), "%ld ", (long)gTpCountN);
    else if (hubScanCounting()) snprintf(cnt, sizeof(cnt), ".. ");
  }
  if (gTpPower.pct >= 0) snprintf(b, sizeof(b), "%s%s%d%% ", cnt, tpCharging() ? "+" : "", gTpPower.pct);
  else snprintf(b, sizeof(b), "%s%s ", cnt, tpOnUsb() ? "USB" : "--");
  tpdRight(0, b, TPC_TITLE);
  if (gTp.fx) {  // three stars twinkle between the title and the battery
    const size_t t = strlen(title), right = TPD_COLS - strlen(b);
    for (uint8_t i = 0; i < 3; i++) {
      const size_t col = t + 2 + i * 3;
      if (col + 1 < right) {
        const char c[2] = {tpTwinkle((uint8_t)(i * 3)), 0};
        if (c[0] != ' ') tpdPut(0, (uint8_t)col, c, TPC_TITLE);
      }
    }
  }
}

static const uint32_t TP_COMET_MS = 900;
static void tpFooter() {
  if (gTpToast[0] && millis() - gTpToastAt < 3000) {
    if (gTp.fx) tpdLinef(10, TPC_ACCENT, "%c %s %c", tpTwinkle(0) == ' ' ? '*' : tpTwinkle(0), gTpToast,
                         tpTwinkle(4) == ' ' ? '*' : tpTwinkle(4));
    else tpdLine(10, gTpToast, TPC_ACCENT);
    return;
  }
  gTpToast[0] = '\0';
  const RelayStarted& st = gEngine.started;
  if (gEngine.sent == 0) {
    tpdLinef(10, TPC_DIM, "SENT 0");
  } else {
    char hex[2 * 29 + 1];
    tpHex(hex, st.bytes, st.len > 29 ? 29 : st.len);
    tpdLinef(10, TPC_DIM, "SENT %lu LAST %s", (unsigned long)gEngine.sent, hex);
  }
  if (gTp.fx && gTpComet) {  // a comet crosses the footer after each send
    const uint32_t t = millis() - gTpCometAt;
    if (t >= TP_COMET_MS) { gTpComet = false; return; }
    const int head = (int)(t * (TPD_COLS + 3) / TP_COMET_MS);
    static const char tail[4] = {'*', '+', '.', '.'};
    for (int k = 0; k < 4; k++) {
      const int col = head - k;
      if (col >= 0 && col < TPD_COLS) {
        const char c[2] = {tail[k], 0};
        tpdPut(10, (uint8_t)col, c, TPC_ACCENT);
      }
    }
  }
}

// loop(): one animation step every TP_FX_MS while lit and something animates.
static bool tpFxWanted() {
  if (gTp.fx) return true;
  if (gTpPage == TP_TEXT) return true;  // the cursor blinks
  return gTp.preview && (gTpPage == TP_LIBRARY || gTpPage == TP_IMAGINE);
}
static void tpFxService(uint32_t now) {
  if (gEngine.sent != gTpFxSent) {
    gTpFxSent = gEngine.sent;
    gTpCometAt = now;
    gTpComet = true;
  }
  if (!gTpLit || !tpFxWanted()) return;
  if (now - gTpFxAt >= TP_FX_MS) {
    gTpFxAt = now;
    gTpFxTick++;
    gTpDirty = true;
  }
}
static uint32_t tpFxNextMs(uint32_t now) {
  if (!gTpLit || !tpFxWanted()) return 0xFFFFFFFFu;
  const uint32_t since = now - gTpFxAt;
  return since >= TP_FX_MS ? 0 : TP_FX_MS - since;
}

static const char* tpProgName() {
  switch (gEngine.program) {
    case RELAY_PROG_KEEP_AWAKE: return "KEEP AWAKE";
    case RELAY_PROG_TX_LOOP: return "TX LOOP";
    case RELAY_PROG_WAND_LOOP: return "WAND LOOP";
    default: return "";
  }
}

// ---- Wi-Fi update (SETTINGS > WIFI UPDATE) ------------------------------------------------------
// The pager opens its own access point (WPA2, a new random password each time, shown on the screen
// so only someone holding the pager can join) and serves one upload page at http://192.168.4.1/.
// It takes the app image (magicmaker-tpager-app.bin, the one the app's Bluetooth update sends) or
// the full image (magicmaker-tpager.bin; its app part from 0x10000 is used). The image must carry
// this board's "MMFW:<version>:tpager" marker; Update checks the image format and esp_ota_end()
// its appended SHA-256 and chip. Then the pager restarts into it, and the new image has to run
// as far as loop() before it is kept (otherwise the bootloader goes back to this one).
static WebServer* gTpWeb = nullptr;
static bool       gTpWifiOn = false;
static uint32_t   gTpWifiAt = 0;          // last activity (start, a request, upload progress)
static const uint32_t TP_WIFI_IDLE_MS = 600000;
static char       gTpWifiSsid[24] = "", gTpWifiPass[12] = "";
static uint8_t    gTpWifiMode = 0;        // upload: 0 not started, 1 app image, 2 full image, 3 refused
static uint32_t   gTpWifiOff = 0;         // upload: bytes of the file seen
static uint32_t   gTpWifiWritten = 0;     // upload: bytes given to Update
static bool       gTpWifiTag = false;     // upload: this board's marker seen
static const char* gTpWifiErr = nullptr;  // last upload's error (nullptr: none)
static uint8_t    gTpWifiDone = 0;        // 1 ok (restarting), 2 failed
static uint8_t    gTpWifiCarry[48 + 1460];
static uint16_t   gTpWifiCarryN = 0;
static const uint32_t TP_APP_BASE = 0x10000;  // the app's place in the full image

static bool       gTpWifiRx = false;      // upload: an update is being received (START to END)
static bool tpWifiOn() { return gTpWifiOn; }
// A Wi-Fi update is being written (the sketch's updateBusy()).
static bool       gTpSdInstall = false;   // an update cached on the SD card is being installed (tpager_net.h)
static bool tpWifiUpdating() { return gTpWifiRx || gTpSdInstall; }
static void tpUpdDraw(uint32_t now);  // the update screen (below)
static uint32_t gTpUpdDrawAt = 0;

// The marker search runs over the data given to Update, carried across upload chunks.
static void tpWifiScanTag(const uint8_t* d, size_t n) {
  if (gTpWifiTag) return;
  static const char tail[] = ":tpager";
  while (n) {
    size_t take = n;
    if (gTpWifiCarryN + take > sizeof(gTpWifiCarry)) take = sizeof(gTpWifiCarry) - gTpWifiCarryN;
    memcpy(gTpWifiCarry + gTpWifiCarryN, d, take);
    gTpWifiCarryN = (uint16_t)(gTpWifiCarryN + take);
    d += take;
    n -= take;
    for (uint16_t i = 0; i + 5 <= gTpWifiCarryN; i++) {
      if (memcmp(gTpWifiCarry + i, "MMFW:", 5) != 0) continue;
      // "MMFW:" <version, no ':' > ":tpager" NUL
      uint16_t j = (uint16_t)(i + 5);
      while (j < gTpWifiCarryN && j - i < 40 && gTpWifiCarry[j] != ':' && gTpWifiCarry[j] != 0) j++;
      if (j + sizeof(tail) > gTpWifiCarryN) break;  // may finish in the next chunk
      if (memcmp(gTpWifiCarry + j, tail, sizeof(tail)) == 0) { gTpWifiTag = true; return; }
    }
    if (gTpWifiCarryN > 48) {  // keep the last 48 bytes for a marker split across chunks
      memmove(gTpWifiCarry, gTpWifiCarry + gTpWifiCarryN - 48, 48);
      gTpWifiCarryN = 48;
    }
  }
}

static void tpWifiFail(const char* why) {
  if (Update.isRunning()) Update.abort();
  gTpWifiMode = 3;
  if (!gTpWifiErr) gTpWifiErr = why;
}

static void tpWifiWrite(const uint8_t* d, size_t n) {
  if (!n || gTpWifiMode == 3) return;
  if (Update.write((uint8_t*)d, n) != n) { tpWifiFail("WRITE FAILED"); return; }
  gTpWifiWritten += (uint32_t)n;
  tpWifiScanTag(d, n);
}

static void tpWifiUpload() {
  HTTPUpload& up = gTpWeb->upload();
  gTpWifiAt = millis();
  gTpDirty = true;
  if (up.status == UPLOAD_FILE_START) {
    gTpWifiMode = 0; gTpWifiOff = 0; gTpWifiWritten = 0; gTpWifiTag = false; gTpWifiErr = nullptr;
    gTpWifiDone = 0; gTpWifiCarryN = 0;
    if (otaBusy()) { tpWifiFail("BT UPDATE RUNNING"); return; }
    gTpWifiRx = true;
    updatePause();  // everything else stops; the update screen goes up
    return;
  }
  if (up.status == UPLOAD_FILE_WRITE) {
    const uint8_t* d = up.buf;
    size_t n = up.currentSize;
    const uint32_t at = gTpWifiOff;
    gTpWifiOff += (uint32_t)n;
    if (gTpWifiMode == 3) return;
    if (gTpWifiMode == 0) {
      // The first chunk decides the layout: an app image has its app description (magic
      // 0xABCD5432) at 0x20; anything else is taken as the full image and checked at 0x10000.
      if (at != 0 || n < 0x24 || d[0] != 0xE9) { tpWifiFail("NOT A FIRMWARE IMAGE"); return; }
      const bool app = d[0x20] == 0x32 && d[0x21] == 0x54 && d[0x22] == 0xCD && d[0x23] == 0xAB;
      if (!Update.begin(UPDATE_SIZE_UNKNOWN, U_FLASH)) { tpWifiFail("NO UPDATE SLOT"); return; }
      gTpWifiMode = app ? 1 : 2;
    }
    if (gTpWifiMode == 2) {  // skip the bootloader and partition table
      if (gTpWifiOff <= TP_APP_BASE) return;
      const uint32_t skip = at < TP_APP_BASE ? TP_APP_BASE - at : 0;
      d += skip;
      n -= skip;
    }
    tpWifiWrite(d, n);
    // The upload runs inside handleClient(), so loop() is not running: the screen is drawn here.
    if (millis() - gTpUpdDrawAt >= 250) tpUpdDraw(millis());
    return;
  }
  if (up.status == UPLOAD_FILE_END) {
    if (gTpWifiMode == 1 || gTpWifiMode == 2) {
      if (!gTpWifiTag) tpWifiFail("NOT A PAGER IMAGE");
      else if (!Update.end(true)) tpWifiFail("IMAGE CHECK FAILED");
      else gTpWifiDone = 1;
    } else if (gTpWifiMode == 0) {
      tpWifiFail("EMPTY FILE");
    }
    if (gTpWifiDone != 1) gTpWifiDone = 2;
    gTpWifiRx = false;
    return;
  }
  if (up.status == UPLOAD_FILE_ABORTED) { tpWifiFail("UPLOAD STOPPED"); gTpWifiDone = 2; gTpWifiRx = false; }
}

static const char TP_WIFI_PAGE[] PROGMEM =
    "<!doctype html><meta name=viewport content='width=device-width'><title>Magic Maker pager</title>"
    "<body style='font-family:sans-serif;background:#111;color:#eee;padding:16px'>"
    "<h3>Magic Maker pager " MM_FW_VERSION "</h3>"
    "<form method=POST action=/update enctype=multipart/form-data>"
    "<input type=file name=fw accept=.bin> <input type=submit value=Update></form></body>";

static void tpWifiStop() {
  if (!gTpWifiOn) return;
  if (Update.isRunning() && gTpWifiDone == 0) Update.abort();
  gTpWifiRx = false;
  if (gTpWeb) { gTpWeb->stop(); delete gTpWeb; gTpWeb = nullptr; }
  WiFi.softAPdisconnect(true);
  WiFi.mode(WIFI_OFF);
  gTpWifiOn = false;
  gTpDirty = true;
}

static bool tpWifiStart(uint32_t now) {
  if (gTpWifiOn) { gTpWifiAt = now; return true; }
  const uint8_t* a = NimBLEDevice::getAddress().getNative();
  snprintf(gTpWifiSsid, sizeof(gTpWifiSsid), "MagicMaker-%02X%02X", a[1], a[0]);
  static const char abc[] = "abcdefghjkmnpqrstuvwxyz23456789";
  for (uint8_t i = 0; i < 10; i++) gTpWifiPass[i] = abc[esp_random() % (sizeof(abc) - 1)];
  gTpWifiPass[10] = '\0';
  WiFi.mode(WIFI_AP);
  if (!WiFi.softAP(gTpWifiSsid, gTpWifiPass, 6, 0, 1)) { WiFi.mode(WIFI_OFF); return false; }
  gTpWeb = new WebServer(80);
  gTpWeb->on("/", HTTP_GET, []() { gTpWifiAt = millis(); gTpWeb->send_P(200, "text/html", TP_WIFI_PAGE); });
  gTpWeb->on(
      "/update", HTTP_POST,
      []() {
        gTpWeb->sendHeader("Connection", "close");
        if (gTpWifiDone == 1) {
          gTpWeb->send(200, "text/plain", "OK. The pager is restarting into the new firmware.");
          gOtaRebootAt = millis() + 1500;
          if (gOtaRebootAt == 0) gOtaRebootAt = 1;
        } else {
          gTpWeb->send(400, "text/plain", gTpWifiErr ? gTpWifiErr : "UPDATE FAILED");
        }
      },
      tpWifiUpload);
  gTpWeb->begin();
  gTpWifiOn = true;
  gTpWifiAt = now;
  gTpWifiDone = 0;
  gTpWifiErr = nullptr;
  gTpWifiMode = 0;
  gTpWifiOff = 0;
  return true;
}

static void tpWifiService(uint32_t now) {
  if (!gTpWifiOn) return;
  gTpWeb->handleClient();
  if (gOtaRebootAt == 0 && now - gTpWifiAt >= TP_WIFI_IDLE_MS && !Update.isRunning()) tpWifiStop();
}

static void tpDrawWifi() {
  tpTitle("WIFI UPDATE");
  if (!gTpWifiOn) {
    tpdLine(1, "WIFI OFF", TPC_DIM);
    for (uint8_t r = 2; r < 10; r++) tpdLine(r, "");
    tpFooter();
    return;
  }
  tpdLinef(1, TPC_NORMAL, "WIFI      %s", gTpWifiSsid);
  tpdLinef(2, TPC_NORMAL, "PASSWORD  %s", gTpWifiPass);
  tpdLine(3, "OPEN      192.168.4.1", TPC_NORMAL);
  tpdLinef(4, TPC_DIM, "JOINED %u", (unsigned)WiFi.softAPgetStationNum());
  if (gTpWifiDone == 1) tpdLinef(6, TPC_GOOD, "DONE %lu KB  RESTARTING", (unsigned long)(gTpWifiWritten >> 10));
  else if (gTpWifiDone == 2 || gTpWifiMode == 3) tpdLinef(6, TPC_BAD, "FAILED: %s", gTpWifiErr ? gTpWifiErr : "?");
  else if (gTpWifiMode == 1 || gTpWifiMode == 2)
    tpdLinef(6, TPC_ACCENT, "RECEIVING %lu KB", (unsigned long)(gTpWifiOff >> 10));
  else tpdLine(6, "");
  tpdLine(5, "");
  for (uint8_t r = 7; r < 10; r++) tpdLine(r, "");
  tpdLine(9, "BACK TURNS WIFI OFF", TPC_DIM);
  tpFooter();
}

// Keyboard: TCA8418 event -> row * 10 + col (LilyGoLib's map for this board).
static const char TP_KEYS[4][10] = {
    {'q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p'},
    {'a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l', '\n'},
    {0, 'z', 'x', 'c', 'v', 'b', 'n', 'm', 0, 0},
    {' ', 0, 0, 0, 0, 0, 0, 0, 0, 0}};
static const uint8_t TP_KEY_BACKSPACE = 29;  // row 2, col 9

#include "tpager_net.h"  // 2.9: saved Wi-Fi networks, the update check, the SD update cache

// ---- pages ----------------------------------------------------------------------------------------
// ---- firmware update screen ----------------------------------------------------------------------
// From the moment an update starts (Bluetooth BEGIN from the app, or a Wi-Fi upload's first
// bytes) the sketch's updatePause() stops everything else: the program on air (keep awake, TX
// and wand loops), the hub scanner, the sync hub's work, the NFC reader, the SD log (flushed) and
// the edge glow; the keys and the wheel do nothing. This screen shows the progress until the
// restart, or why it stopped (for 4 s; the stopped program stays off, the scanner resumes).
enum : uint8_t { TPU_NONE = 0, TPU_RX, TPU_DONE, TPU_FAIL };
static uint8_t  gTpKeyDown = 0xFF;   // the letter key held now (0xFF: none)
static uint32_t gTpKeyDownAt = 0;
static bool     gTpKeyFired = false; // its hold already sent the favourite
static uint32_t gTpKbPollAt = 0;     // missed-interrupt poll (LilyGoLib polls the TCA8418 too)

static uint8_t     gTpUpd = TPU_NONE;
static bool        gTpUpdWifi = false;
static bool        gTpUpdSd = false;       // the update comes from the SD card
static uint32_t    gTpUpdAt = 0;           // the last state change
static const char* gTpUpdWhy = nullptr;    // TPU_FAIL: why
static bool tpUpdBusyNow() { return gTpUpd != TPU_NONE || otaBusy() || tpWifiOn(); }

static void tpUpdBar(uint8_t pct) {
  const uint16_t x = TPD_TX, y = (uint16_t)(TPD_TY + 6 * TPD_CH + 2), w = TPD_TW, h = 15;
  tpdFillRect(x, y, w, 2, gTpdDimC);
  tpdFillRect(x, (uint16_t)(y + h - 2), w, 2, gTpdDimC);
  tpdFillRect(x, (uint16_t)(y + 2), 2, (uint16_t)(h - 4), gTpdDimC);
  tpdFillRect((uint16_t)(x + w - 2), (uint16_t)(y + 2), 2, (uint16_t)(h - 4), gTpdDimC);
  const uint16_t iw = (uint16_t)(w - 6), f = (uint16_t)((uint32_t)iw * pct / 100);
  if (f) tpdFillRect((uint16_t)(x + 3), (uint16_t)(y + 3), f, (uint16_t)(h - 6), gTpdAccent);
  if (f < iw) tpdFillRect((uint16_t)(x + 3 + f), (uint16_t)(y + 3), (uint16_t)(iw - f), (uint16_t)(h - 6), gTpdBg);
}

static void tpUpdDraw(uint32_t now) {
  gTpUpdDrawAt = now;
  if (!gTpLit) tpLight(true);
  uint32_t done = 0, total = 0;
  if (gTpUpdSd) {
    done = gNetInstDone;
    total = gNetInstTotal;
  } else if (gTpUpdWifi) {
    done = gTpWifiOff;
    const int cl = gTpWeb ? gTpWeb->clientContentLength() : 0;  // the request body: the file plus a few hundred bytes
    total = cl > 0 ? (uint32_t)cl : 0;
  } else {
    otaProgress(&done, &total);
  }
  uint8_t pct = total ? (uint8_t)((uint64_t)(done > total ? total : done) * 100 / total) : 0;
  if (gTpUpd == TPU_RX && pct > 99) pct = 99;
  if (gTpUpd == TPU_DONE) pct = 100;
  tpdClear();
  tpTitle("FIRMWARE UPDATE");
  tpdLine(2, gTpUpdSd ? "INSTALLING FROM THE SD CARD" : (gTpUpdWifi ? "RECEIVING OVER WIFI" : "RECEIVING OVER BLUETOOTH"));
  tpdLine(3, "EVERYTHING ELSE IS STOPPED", TPC_DIM);
  if (gTpUpd == TPU_DONE) {
    tpdLine(5, "UPDATE CHECKED. RESTARTING", TPC_GOOD);
  } else if (gTpUpd == TPU_FAIL) {
    tpdLinef(5, TPC_BAD, "STOPPED: %s", gTpUpdWhy ? gTpUpdWhy : "UNKNOWN");
    tpdLine(8, "THE PAGER KEEPS ITS FIRMWARE", TPC_DIM);
  } else {
    if (total) tpdLinef(5, TPC_ACCENT, "%u%%   %lu OF %lu KB", (unsigned)pct, (unsigned long)(done >> 10),
                        (unsigned long)(total >> 10));
    else tpdLinef(5, TPC_ACCENT, "%lu KB", (unsigned long)(done >> 10));
    tpdLine(8, "KEEP THE PAGER ON", TPC_WARN);
    if (!gTpUpdSd && !gTpUpdWifi && otaPaused()) {
      tpdLine(6, "LINK LOST. KEEPING WHAT ARRIVED", TPC_WARN);
      tpdLinef(7, TPC_DIM, "THE APP RESUMES IT (%lus LEFT)", (unsigned long)otaPausedSecondsLeft(now));
    }
  }
  tpdFlush();
  tpUpdBar(pct);
}

// The sketch's updatePause(), once per update, on the loop task.
static void tpUpdPause() {
  musStop();
  gTpUpd = TPU_RX;
  gTpUpdWifi = gTpWifiRx;
  gTpUpdSd = gTpSdInstall;
  gTpUpdAt = millis();
  gTpUpdWhy = nullptr;
  if (tpNfcOn()) tpNfcStop();
  tpVibStop();
  gTpGlowOn = false;
  gTpGlowPendLen = 0;
  gTpdCornerOk = false;  // the frame back to the theme's colour
  tpdBox(0, false);
  sdlFlush(millis(), true);
  gTpOffArmed = false;
  gTpEditing = false;
  gTpKeyFired = true;    // a key held now does not fire its favourite
  tpUpdDraw(millis());
}

// loop() while an update runs: the screen, and the end of it.
static void tpUpdService(uint32_t now) {
  tpWifiService(now);  // the Wi-Fi upload's reply (and the restart it sets)
  tpValidService(now);
  if (gTpUpdSd) netInstallStep(now);
  if (gTpUpd == TPU_RX) {
    if (gTpUpdSd) {
      if (gNetInstRes == 1) { gTpUpd = TPU_DONE; gTpUpdAt = now; gTpUpdDrawAt = 0; }
      else if (gNetInstRes == 2) { gTpUpd = TPU_FAIL; gTpUpdWhy = gNetInstErr ? gNetInstErr : "INSTALL STOPPED"; gTpUpdAt = now; gTpUpdDrawAt = 0; }
    } else if (gTpUpdWifi) {
      if (gTpWifiDone == 1 || gOtaRebootAt != 0) { gTpUpd = TPU_DONE; gTpUpdAt = now; gTpUpdDrawAt = 0; }
      else if (gTpWifiDone == 2 || !gTpWifiOn) { gTpUpd = TPU_FAIL; gTpUpdWhy = gTpWifiErr ? gTpWifiErr : "UPLOAD STOPPED"; gTpUpdAt = now; gTpUpdDrawAt = 0; }
    } else if (otaFinished()) {
      gTpUpd = TPU_DONE; gTpUpdAt = now; gTpUpdDrawAt = 0;
    } else if (!otaBusy()) {
      gTpUpd = TPU_FAIL; gTpUpdWhy = otaStopText(); gTpUpdAt = now; gTpUpdDrawAt = 0;
    }
  }
  if (gTpUpd == TPU_FAIL && now - gTpUpdAt >= 4000) {
    gTpUpd = TPU_NONE;
    for (int i = 0; i < 64 && tpKbEvent(); i++) {}  // keys pressed meanwhile are dropped
    gTpKbIrq = false;
    gTpLastInput = now;
    tpdClear();
    gTpDirty = true;
    return;
  }
  if (gTpUpdDrawAt == 0 || now - gTpUpdDrawAt >= 250) tpUpdDraw(now);
}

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
  // The DROID page's continuous beacon keeps going off-page, so show it here too.
  if (advDroidBeaconOn()) tpdRight(2, advDroidBeaconOnAir() ? "DROID ON AIR" : "DROID NO AIR",
                                   advDroidBeaconOnAir() ? TPC_GOOD : TPC_WARN);
  // Rows 4..9 show six of the menu's entries; the window follows the selection.
  static const int16_t kRows = 6;
  static int16_t top = 0;
  if (gTpHomeSel < top) top = gTpHomeSel;
  if (gTpHomeSel >= top + kRows) top = (int16_t)(gTpHomeSel - kRows + 1);
  if (top > TP_MENU_N - kRows) top = TP_MENU_N > kRows ? (int16_t)(TP_MENU_N - kRows) : 0;
  if (top < 0) top = 0;
  for (int16_t r = 0; r < kRows; r++) {
    const int16_t i = (int16_t)(top + r);
    if (i < TP_MENU_N) tpListRow((uint8_t)(4 + r), gTpHomeSel == i, TP_MENU[i]);
    else tpdLine((uint8_t)(4 + r), "");
  }
  if (gTp.fx) {  // a little sky beside the menu
    static const uint8_t SKY[][2] = {{4, 27}, {5, 34}, {6, 24}, {6, 38}, {7, 31}, {8, 26}, {8, 36}, {9, 33}};
    for (uint8_t i = 0; i < sizeof(SKY) / sizeof(SKY[0]); i++) tpStar(SKY[i][0], SKY[i][1], (uint8_t)(i * 5));
  }
  tpFooter();
}

static void tpDrawLibrary() {
  int count = 0;
  tpLibView(-1, &count);
  char t[TPD_COLS + 1];
  snprintf(t, sizeof(t), "LIBRARY %d%s", count, gTpLibBusy ? " ..." : "");
  tpTitle(t);
  if (gTpFilter[0]) { char f[20]; snprintf(f, sizeof(f), " /%s ", gTpFilter); tpdPut(0, 18, f, TPC_TITLE); }
  // Back on the line it was on, wherever that line is now. While a refresh is still reading the
  // list in, a line not found yet keeps its key (the index is only a stand-in).
  bool hold = false;
  if (gTpLibKeyLen) {
    const int v = tpLibViewOf(gTpLibKey, gTpLibKeyLen);
    if (v >= 0) {
      gTpSel = (int16_t)v;
      gTpTop = (int16_t)(v - gTpLibKeyOff);
    } else if (gTpLibBusy) {
      hold = true;
    }
  }
  if (gTpSel >= count) gTpSel = (int16_t)(count > 0 ? count - 1 : 0);
  if (gTpTop > count - 9) gTpTop = (int16_t)(count - 9);
  if (gTpTop < 0) gTpTop = 0;
  tpScrollTo(gTpSel, 9);
  for (uint8_t r = 0; r < 9; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    const int k = i < count ? tpLibView(i, nullptr) : -1;
    if (k < 0) { tpdLine((uint8_t)(1 + r), ""); continue; }
    const TpLib& e = gTpLib[k];
    const bool sel = i == gTpSel;
    const TpMiniCache& m = tpMiniOf(e.pkt, e.len);
    const bool vOnly = m.vib && m.dark;
    char text[TPD_COLS + 1], hex[2 * 29 + 1];
    tpHex(hex, e.pkt, e.len);
    // ">K V LABEL" in 29 columns, one blank, then the mini picture in the last TPD_MINI_N.
    snprintf(text, sizeof(text), "%s %c %-.25s", tpKindName(e.kind), vOnly ? 'V' : ' ',
             e.label[0] ? e.label : (e.desc[0] ? e.desc : hex));
    tpListRow((uint8_t)(1 + r), sel, text, true);  // keep the selection bar clear of the mini picture
    if (vOnly && !sel) tpdPut((uint8_t)(1 + r), 3, "V", TPC_WARN);
    tpMiniShow((uint8_t)(1 + r), m);
  }
  if (count == 0) tpdLine(1, gTpLibN ? " NOTHING MATCHES" : " NO PATTERNS YET", TPC_DIM);
  const int k = count > 0 ? tpLibView(gTpSel, nullptr) : -1;
  if (k >= 0) {
    if (!hold) tpLibKeySet(k, (int16_t)(gTpSel - gTpTop));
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
enum : uint8_t { ST_THEME = 0, ST_FX, ST_CENTRE, ST_OVSIZE, ST_OVSOFT, ST_PREV, ST_PANIM, ST_BL, ST_TMO, ST_KBBL, ST_FLIP,
                 ST_REV, ST_VIBE, ST_SCAN, ST_SREST, ST_WCOUNT, ST_TXCOUNT, ST_TXCOUNTSEC, ST_MUSVOL, ST_BTSLEEP, ST_SD, ST_WAKE, ST_CMD, ST_STAR, ST_PWR, ST_IL, ST_LOOP,
                 ST_LIBSAVE, ST_LIBLOAD, ST_NETS, ST_AUTOUPD, ST_AUTOOTA, ST_UPDNOW, ST_OTA, ST_WIFI, ST_OFF, ST_N };
static void tpSettingText(uint8_t i, char* b, size_t n) {
  // Named levels, weakest to strongest. The radio's BEACON_POWER[4] maps these to -12, -6, 0, +9 dBm.
  static const char* const PWR[4] = {"LOW", "MEDIUM", "HIGH", "EXTREME"};
  switch (i) {
    case ST_THEME: snprintf(b, n, "THEME           %s", TPD_THEMES[gTp.theme].name); break;
    case ST_FX: snprintf(b, n, "SPARKLE & MAGIC %s", gTp.fx ? "ON" : "OFF"); break;
    case ST_CENTRE: snprintf(b, n, "CENTRE LED      %s", gTp.centre ? "ON" : "OFF"); break;
    case ST_OVSIZE: snprintf(b, n, "OVAL SIZE       %u OF %u", gTp.ovalSize + 1, (unsigned)TPD_OVAL_SIZE_N); break;
    case ST_OVSOFT: snprintf(b, n, "OVAL SOFTNESS   %u OF %u", gTp.ovalSoft + 1, (unsigned)TPD_OVAL_SOFT_N); break;
    case ST_PREV: snprintf(b, n, "PREVIEWS        %s", gTp.preview ? "ON" : "OFF"); break;
    case ST_PANIM: snprintf(b, n, "SLIDING PREVIEW %s", gTp.previewSlide ? "ON" : "OFF"); break;
    case ST_BL: snprintf(b, n, "BRIGHTNESS      %u", gTp.bl); break;
    case ST_TMO:
      if (gTp.tmoS) snprintf(b, n, "SCREEN TIMEOUT  %u S", gTp.tmoS);
      else snprintf(b, n, "SCREEN TIMEOUT  NEVER");
      break;
    case ST_KBBL: snprintf(b, n, "KEY LIGHT       %s", gTp.kbBl ? "ON" : "OFF"); break;
    case ST_FLIP: snprintf(b, n, "FLIP SCREEN     %s", gTp.flip ? "ON" : "OFF"); break;
    case ST_REV: snprintf(b, n, "REVERSE WHEEL   %s", gTp.revWheel ? "ON" : "OFF"); break;
    case ST_VIBE: snprintf(b, n, "VIBRATION       %s", gTp.vibe ? "ON" : "OFF"); break;
    case ST_SCAN: snprintf(b, n, "HUB SCANNER     %s", hubScanEnabled() ? "ON" : "OFF"); break;
    case ST_SREST: {
      const TpScanRest& q = TP_SCAN_RESTS[gTp.scanRest < TP_SCAN_REST_N ? gTp.scanRest : 0];
      if (!q.offS) snprintf(b, n, "SCANNER REST    NONE");
      else snprintf(b, n, "SCANNER REST    %uS ON %uS OFF", q.onS, q.offS);
      break;
    }
    case ST_BTSLEEP:
      if (!mmBtSleepAvailable()) snprintf(b, n, "BT MODEM SLEEP  N/A");
      else snprintf(b, n, "BT MODEM SLEEP  %s%s", gBtSleepCfg == BTS_CFG_ON ? "ON" : (gBtSleepCfg == BTS_CFG_OFF_AUTO ? "OFF (BOARD)" : "OFF"),
                    (gBtSleepCfg == BTS_CFG_ON) != (bool)mmBtModemSleep() ? " RESTART" : "");
      break;
    case ST_WCOUNT: snprintf(b, n, "PATRON COUNT    %s", gTp.wakeCount ? "ON WAKE" : "OFF"); break;
    case ST_TXCOUNT: snprintf(b, n, "COUNT B4 SEND   %s", gTp.txCount ? "ON" : "OFF"); break;
    case ST_TXCOUNTSEC:
      if (gTp.txCountSec) snprintf(b, n, "SEND COUNTDOWN  %u S", gTp.txCountSec);
      else snprintf(b, n, "SEND COUNTDOWN  NONE");
      break;
    case ST_MUSVOL: snprintf(b, n, "MUSIC VOLUME    %u", gTp.musVol); break;
    case ST_SD: snprintf(b, n, "SD LOG          %s", gTp.sdLog ? "ON" : "OFF"); break;
    case ST_WAKE: snprintf(b, n, "WAKE PING       %u MS", gEngine.set.wakeMs); break;
    case ST_CMD: snprintf(b, n, "COMMAND STREAM  %u MS", gEngine.set.cmdMs); break;
    case ST_STAR: snprintf(b, n, "WAND BURST      %u MS", gEngine.set.starMs); break;
    case ST_PWR: snprintf(b, n, "TX POWER        %s", PWR[gEngine.set.powerLevel & 3]); break;
    case ST_IL: snprintf(b, n, "INTERLEAVE      %s", gEngine.set.interleave ? "ON" : "OFF"); break;
    case ST_LOOP: snprintf(b, n, "LOOP INTERVAL   %lu MS", (unsigned long)gTp.loopMs); break;
    case ST_LIBSAVE:
      if (sdbSaving()) snprintf(b, n, "LIBRARY TO SD   SAVING %lu", (unsigned long)gSdbRecs);
      else snprintf(b, n, "LIBRARY TO SD   %s", gSdbLibNote[0] ? gSdbLibNote : "SAVE NOW");
      break;
    case ST_LIBLOAD:
      if (sdbLoading()) snprintf(b, n, "LOAD LIBRARY    FROM SD %lu", (unsigned long)gSdbLoaded);
      else snprintf(b, n, "LOAD LIBRARY    FROM SD");
      break;
    case ST_NETS: snprintf(b, n, "WIFI NETWORKS   %u SAVED", (unsigned)gNetN); break;
    case ST_AUTOUPD: snprintf(b, n, "AUTO UPDATES    %s", gTp.autoUpd ? "ON" : "OFF"); break;
    case ST_AUTOOTA: snprintf(b, n, "APP UPDATES     %s", gTp.autoOta ? "AUTO INSTALL" : "ASK BUTTON"); break;
    case ST_UPDNOW: snprintf(b, n, "CHECK FOR UPDATE %s", gNetNote); break;
    case ST_OTA:
      if (!gTpBoot.otaOk) snprintf(b, n, "BT UPDATE       OFF (LAUNCHER)");
      else if (otaArmedNow(millis())) snprintf(b, n, "BT UPDATE       READY %lus",
                                                (unsigned long)((OTA_ARM_MS - (millis() - gOtaArmedAt)) / 1000));
      else snprintf(b, n, "BT UPDATE       ALLOW 2 MIN");
      break;
    case ST_WIFI:
      if (!gTpBoot.otaOk) snprintf(b, n, "WIFI UPDATE     OFF (LAUNCHER)");
      else snprintf(b, n, "WIFI UPDATE     %s", tpWifiOn() ? "ON" : "OPEN");
      break;
    case ST_OFF: snprintf(b, n, gTpOffArmed ? "POWER OFF       PRESS AGAIN" : "POWER OFF"); break;
    default: b[0] = '\0';
  }
}
static bool tpSettingEditable(uint8_t i) {
  return i == ST_MUSVOL || i == ST_THEME || i == ST_OVSIZE || i == ST_OVSOFT || i == ST_SREST || i == ST_BL || i == ST_TMO || i == ST_WAKE || i == ST_CMD || i == ST_STAR || i == ST_PWR || i == ST_LOOP || i == ST_TXCOUNTSEC;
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
  const bool undone = esp_ota_get_last_invalid_partition() != nullptr;
  tpdLinef(5, undone ? TPC_WARN : TPC_NORMAL, "APP %s 0x%lX%s%s", gTpBoot.runPart, (unsigned long)gTpBoot.runAddr,
           gTpBoot.launcher ? " LAUNCHER" : "", tpPendingVerify() ? " NEW" : (undone ? " UPDATE UNDONE" : ""));
  const uint8_t* a = NimBLEDevice::getAddress().getNative();
  tpdLinef(6, TPC_NORMAL, "BT %s %02X:%02X:%02X:%02X:%02X:%02X", DEVICE_NAME, a[5], a[4], a[3], a[2], a[1], a[0]);
  char key[16] = "-";
  if (gTpKeyLast >= 0) snprintf(key, sizeof(key), "%d (%02X)", gTpKeyLast, gTpKeyLastRaw);
  tpdLinef(7, TPC_NORMAL, "HEAP %lu KB MIN %lu KB  KEY %s", (unsigned long)(ESP.getFreeHeap() >> 10),
           (unsigned long)(ESP.getMinFreeHeap() >> 10), key);
  const uint32_t up = (uint32_t)(esp_timer_get_time() / 1000000LL);
  tpdLinef(8, TPC_NORMAL, "UP %luH %02luM  BATT %d MV %d MA", (unsigned long)(up / 3600), (unsigned long)(up / 60 % 60),
           gTpPower.mv, gTpPower.ma);
  tpdLinef(9, TPC_DIM, "SD %s  %llu/%llu MB", gSdlMounted ? gSdlPath : "NOT MOUNTED", (unsigned long long)gSdlUsedMb,
           (unsigned long long)gSdlCardMb);
  tpFooter();
}

enum : uint8_t { AC_SEND = 0, AC_LOOP, AC_FAV, AC_SAVE, AC_KEEP, AC_N };
static bool gTpFavAssign = false;  // ACTION > HOLD KEY: the next letter takes this pattern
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
  const int fav = tpFavOf(gTpActPkt, gTpActLen);
  if (gTpFavAssign) snprintf(b, sizeof(b), "HOLD KEY: PRESS A LETTER (DEL CLEARS)");
  else if (fav >= 0) snprintf(b, sizeof(b), "HOLD KEY: %c", (char)('A' + fav));
  else snprintf(b, sizeof(b), "HOLD KEY: SET");
  if (gTpFavAssign) tpdLine(5, b, TPC_ACCENT);
  else tpListRow(5, gTpSel == AC_FAV, b);
  tpListRow(6, gTpSel == AC_SAVE, "SAVE TO LIBRARY");
  if (gTpActLen >= RELAY_KEEP_MIN) tpListRow(7, gTpSel == AC_KEEP, "KEEP AWAKE WITH THIS");
  else tpdLine(7, "");
  if (gTpActLen >= 3) {
    char d[64];
    bandDescribe(gTpActPkt, gTpActLen, d, sizeof(d));
    tpdLine(2, d, TPC_ACCENT);
  } else {
    tpdLine(2, "");
  }
  for (uint8_t r = 8; r < 10; r++) tpdLine(r, "");
  tpFooter();
}

// ---- LAB: build a band effect from fields (the app's Lab), and IMAGINE: the random show -----------
// Both preview on the frame (corners), the centre box and the motor as they change.
static void tpOpenAction(const uint8_t* p, uint8_t n, const char* label);

static TlFields gTpLab;
static uint8_t  gTpLabLook = 0;
static bool     gTpLabInit = false;
static uint8_t  gTpLabPkt[48], gTpLabLen = 0;
static TlVerdict gTpLabV;

enum : uint8_t { LR_LOOK = 0, LR_LAYOUT, LR_COL, LR_MOTION, LR_SPEED, LR_FADE, LR_HOLD, LR_REPEATS, LR_DELAY, LR_BUZZ,
                 LR_REACH, LR_GUARD, LR_PLAY, LR_SEND, LR_SAVE, LR_MORE };
// The rows as shown (the colour rows follow the layout). arg: the colour's number.
static uint8_t tpLabRows(uint8_t* kind, uint8_t* arg) {
  uint8_t n = 0;
  auto add = [&](uint8_t k, uint8_t a) { kind[n] = k; arg[n] = a; n++; };
  add(LR_LOOK, 0);
  add(LR_LAYOUT, 0);
  for (uint8_t c = 0; c < tlColourCount(gTpLab.layout); c++) add(LR_COL, c);
  add(LR_MOTION, 0); add(LR_SPEED, 0); add(LR_FADE, 0); add(LR_HOLD, 0); add(LR_REPEATS, 0); add(LR_DELAY, 0);
  add(LR_BUZZ, 0); add(LR_REACH, 0); add(LR_GUARD, 0);
  add(LR_PLAY, 0); add(LR_SEND, 0); add(LR_SAVE, 0); add(LR_MORE, 0);
  return n;
}
static uint8_t tpLabRowKind(int16_t i, uint8_t* arg) {
  uint8_t k[24], a[24];
  const uint8_t n = tpLabRows(k, a);
  if (i < 0 || i >= n) return 0xFF;
  if (arg) *arg = a[i];
  return k[i];
}
static bool tpLabEditable(uint8_t k) { return k <= LR_GUARD; }

// Rebuilds the packet; preview: play it on the frame now (a fresh start even when unchanged).
static void tpLabBuild(bool preview) {
  if (!gTpLabInit) { tlApplyLook(0, &gTpLab); gTpLabInit = true; }
  gTpLabLen = tlCompose(gTpLab, gTpLabPkt);
  gTpLabV = tlCheck(gTpLabPkt, gTpLabLen);
  if (preview && gTpLabV.plays && gTpLabLen <= 29) {
    gTpGlowOn = false;
    gTpGlowCurLen = 0;
    tpGlowQueue(gTpLabPkt, gTpLabLen);
  }
}

static int tpWrap(int v, int n) { v %= n; return v < 0 ? v + n : v; }
static int tpClamp(int v, int lo, int hi) { return v < lo ? lo : (v > hi ? hi : v); }

static void tpLabStep(uint8_t k, uint8_t arg, int d) {
  TlFields& f = gTpLab;
  switch (k) {
    case LR_LOOK: gTpLabLook = (uint8_t)tpWrap(gTpLabLook + d, TL_LOOK_N); tlApplyLook(gTpLabLook, &f); break;
    case LR_LAYOUT: f.layout = (uint8_t)tpWrap(f.layout + d, TL_LAYOUT_N); break;
    case LR_COL: f.col[arg] = (uint8_t)tpWrap(f.col[arg] + d, 32); break;
    case LR_MOTION: f.motion = (uint8_t)tpWrap(f.motion + d, TL_MOTION_N); break;
    case LR_SPEED: f.speed = (uint8_t)tpClamp(f.speed + d, 0, 3); break;
    case LR_FADE: f.fade = (uint8_t)tpClamp(f.fade + d, 0, 3); break;
    case LR_HOLD: f.hold = (uint8_t)tpClamp(f.hold + d, 0, 3); break;
    case LR_REPEATS: f.repeats = (uint8_t)tpClamp(f.repeats + d, 1, 15); break;
    case LR_DELAY: f.delay = (uint8_t)tpClamp(f.delay + d, 0, 63); break;
    case LR_BUZZ: f.buzz = (uint8_t)tpClamp(f.buzz + d, 0, 11); break;
    case LR_REACH: f.reach = (uint8_t)tpWrap(f.reach + d, TL_REACH_N); break;
    case LR_GUARD: f.guard = (uint8_t)tpWrap(f.guard + d, 4); break;
    default: return;
  }
  tpLabBuild(true);
}

static void tpLabRowText(uint8_t k, uint8_t arg, char* b, size_t n) {
  const TlFields& f = gTpLab;
  switch (k) {
    case LR_LOOK: snprintf(b, n, "LOOK     %s", TL_LOOKS[gTpLabLook].name); break;
    case LR_LAYOUT: snprintf(b, n, "LAYOUT   %s", TL_LAYOUT_NAME[f.layout]); break;
    case LR_COL: {
      static const char* const slot1[1] = {"ALL"};
      static const char* const slot2[2] = {"CENTRE", "CORNERS"};
      static const char* const slot5[5] = {"CENTRE", "LED 1", "LED 2", "LED 3", "LED 4"};
      const char* s = f.layout == TL_ALL ? slot1[0] : f.layout == TL_RING ? slot2[arg & 1] : slot5[arg % 5];
      snprintf(b, n, "%-8s %02X %s", s, f.col[arg] & 0x1F, bandColorName(f.col[arg]));
      break;
    }
    case LR_MOTION: snprintf(b, n, "MOTION   %s", tlMotionName(f.motion)); break;
    case LR_SPEED: snprintf(b, n, "SPEED    %u MS A FRAME", (unsigned)TL_SPEED_MS[f.speed & 3]); break;
    case LR_FADE: snprintf(b, n, "FADE     %s", TL_SECS[f.fade & 3]); break;
    case LR_HOLD: snprintf(b, n, "HOLD     %s", TL_SECS[f.hold & 3]); break;
    case LR_REPEATS: snprintf(b, n, "REPEATS  %u", (unsigned)f.repeats); break;
    case LR_DELAY: snprintf(b, n, "DELAY    %u.%02u S", (unsigned)(f.delay * 20 / 1000), (unsigned)(f.delay * 20 % 1000 / 10)); break;
    case LR_BUZZ: snprintf(b, n, "BUZZ     %s", TL_BUZZ[f.buzz % 12]); break;
    case LR_REACH: snprintf(b, n, "REACH    %s", TL_REACH_NAME[f.reach % TL_REACH_N]); break;
    case LR_GUARD: if (f.guard) snprintf(b, n, "GUARD    E%u", (unsigned)f.guard); else snprintf(b, n, "GUARD    NONE"); break;
    case LR_PLAY: snprintf(b, n, "PLAY IT HERE AGAIN"); break;
    case LR_SEND: snprintf(b, n, "SEND (SPACE)"); break;
    case LR_SAVE: snprintf(b, n, "SAVE TO LIBRARY"); break;
    case LR_MORE: snprintf(b, n, "MORE: LOOP, HOLD KEY, KEEP AWAKE"); break;
    default: b[0] = '\0';
  }
}

// The verdict line: how long the band plays it and how many bytes, or why it would not.
static void tpVerdictLine(uint8_t row, const TlVerdict& v, uint8_t len) {
  if (v.bad && !v.plays) { tpdLinef(row, TPC_BAD, "%s (%u BYTES)", v.bad, (unsigned)len); return; }
  if (v.bad) { tpdLinef(row, TPC_WARN, "%s (%u BYTES)", v.bad, (unsigned)len); return; }
  tpdLinef(row, TPC_DIM, "PLAYS %d.%d S%s, %u BYTES", v.ms / 1000, v.ms % 1000 / 100, v.buzz ? ", BUZZES" : "", (unsigned)len);
}

static void tpDrawLab() {
  if (!gTpLabInit) tpLabBuild(false);
  tpTitle(gTpEditing ? "LAB (TURN TO CHANGE)" : "LAB");
  uint8_t k[24], a[24];
  const uint8_t n = tpLabRows(k, a);
  if (gTpSel >= n) gTpSel = (int16_t)(n - 1);
  tpScrollTo(gTpSel, 8);
  for (uint8_t r = 0; r < 8; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    if (i >= n) { tpdLine((uint8_t)(1 + r), ""); continue; }
    char b[TPD_COLS + 1];
    tpLabRowText(k[i], a[i], b, sizeof(b));
    if (gTpEditing && i == gTpSel) {
      char e[TPD_COLS + 4];
      snprintf(e, sizeof(e), " %s <>", b);
      tpdLine((uint8_t)(1 + r), e, TPC_ACCENT);
    } else {
      tpListRow((uint8_t)(1 + r), i == gTpSel, b);
    }
  }
  tpVerdictLine(9, gTpLabV, gTpLabLen);
  tpFooter();
}

// Saves a packet to the hub library (as a heard packet: no name; it shows by what it plays).
static void tpSaveToLibrary(const uint8_t* p, uint8_t n) {
  if (!gHsHub) { tpToast("LIBRARY NOT READY"); return; }
  const uint8_t r = gHsHub->learnHeard(p, n, millis());
  if (r == mmsync::DBR_ACCEPT) tpToast("SAVED TO LIBRARY");
  else if (r == mmsync::DBR_DUPLICATE) tpToast("ALREADY IN THE LIBRARY");
  else tpToast("NOT SAVED");
}

static void tpLabSend() {
  if (!gTpLabV.plays || gTpLabLen > 29) { tpToast(gTpLabV.bad ? gTpLabV.bad : "NOT SENT"); return; }
  tpSendShow(gTpLabPkt, gTpLabLen);
}

static void tpLabPress() {
  uint8_t arg = 0;
  const uint8_t k = tpLabRowKind(gTpSel, &arg);
  if (tpLabEditable(k)) { gTpEditing = !gTpEditing; return; }
  const bool ok = gTpLabV.plays && gTpLabLen <= 29;
  switch (k) {
    case LR_PLAY: if (ok) tpLabBuild(true); else tpToast(gTpLabV.bad ? gTpLabV.bad : "NOTHING TO PLAY"); break;
    case LR_SEND: tpLabSend(); break;
    case LR_SAVE: if (ok) tpSaveToLibrary(gTpLabPkt, gTpLabLen); else tpToast(gTpLabV.bad ? gTpLabV.bad : "NOT SAVED"); break;
    case LR_MORE: if (ok) tpOpenAction(gTpLabPkt, gTpLabLen, "LAB"); else tpToast(gTpLabV.bad ? gTpLabV.bad : "NOTHING TO SEND"); break;
    default: break;
  }
}

// IMAGINE: a new effect every interval (or when the last one ends), previewed here and, when
// SEND TO BANDS is on, sent as the app's random show sends them.
static const uint8_t TP_SHOW_HIST = 20;
static TlShow   gTpShowHist[TP_SHOW_HIST];
static uint8_t  gTpShowHistN = 0;
static TlShow   gTpShowCur;
static bool     gTpShowHave = false;
static bool     gTpShowOn = false;
static bool     gTpShowSend = true, gTpShowEnds = false, gTpShowBuzz = true, gTpShowNoFlash = false;
static uint32_t gTpShowGapMs = 3000;
static uint32_t gTpShowNextAt = 0;

enum : uint8_t { IM_RUN = 0, IM_SKIP, IM_SEND, IM_ENDS, IM_GAP, IM_BUZZ, IM_FLASH, IM_SAVE, IM_MORE, IM_HIST };

static void tpShowStep(uint32_t now) {
  tlShowNext(gTpShowNoFlash, gTpShowBuzz, &gTpShowCur);
  gTpShowHave = true;
  // The history, newest first; the same packet again moves to the front.
  int at = -1;
  for (uint8_t i = 0; i < gTpShowHistN; i++)
    if (gTpShowHist[i].len == gTpShowCur.len && memcmp(gTpShowHist[i].pkt, gTpShowCur.pkt, gTpShowCur.len) == 0) at = i;
  const uint8_t shift = at >= 0 ? (uint8_t)at : (gTpShowHistN < TP_SHOW_HIST ? gTpShowHistN++ : (uint8_t)(TP_SHOW_HIST - 1));
  memmove(&gTpShowHist[1], &gTpShowHist[0], (size_t)shift * sizeof(TlShow));
  gTpShowHist[0] = gTpShowCur;
  sdbImagineNote(now, tpWall(now), gTpShowCur.label, gTpShowCur.pkt, gTpShowCur.len, gTpShowCur.ms);
  uint32_t busy = 0;
  if (gTpShowSend) {
    tpTransmitNow(gTpShowCur.pkt, gTpShowCur.len);  // an auto-show is a continuous stream she already started: no per-step count pop-up
    if (gTpLastErr) tpToast(gTpLastErr);
    busy = gEngine.set.cmdMs;  // the send's own burst comes before the pause
  } else {
    gTpGlowOn = false;
    gTpGlowCurLen = 0;
    tpGlowQueue(gTpShowCur.pkt, gTpShowCur.len);
  }
  uint32_t gap = gTpShowGapMs;
  if (gTpShowEnds && gTpShowCur.ms > 0) gap = (uint32_t)tpClamp(gTpShowCur.ms + 150, 500, 30000);
  gTpShowNextAt = now + busy + gap;
  gTpDirty = true;
}

static void tpShowService(uint32_t now) {
  if (gTpShowOn && (int32_t)(now - gTpShowNextAt) >= 0) tpShowStep(now);
}
static uint32_t tpShowNextMs(uint32_t now) {
  if (!gTpShowOn) return 0xFFFFFFFFu;
  const int32_t s = (int32_t)(gTpShowNextAt - now);
  return s > 0 ? (uint32_t)s : 0;
}

static void tpImagineRowText(uint8_t i, char* b, size_t n) {
  switch (i) {
    case IM_RUN: snprintf(b, n, gTpShowOn ? "STOP THE SHOW" : "START THE SHOW"); break;
    case IM_SKIP: snprintf(b, n, "NEXT EFFECT NOW"); break;
    case IM_SEND: snprintf(b, n, "SEND TO BANDS          %s", gTpShowSend ? "ON" : "OFF (PREVIEW ONLY)"); break;
    case IM_ENDS: snprintf(b, n, "NEXT WHEN EFFECT ENDS  %s", gTpShowEnds ? "ON" : "OFF"); break;
    case IM_GAP:
      if (gTpShowEnds) snprintf(b, n, "INTERVAL               EFFECT LENGTH");
      else snprintf(b, n, "INTERVAL               %lu.%02lu S", (unsigned long)(gTpShowGapMs / 1000), (unsigned long)(gTpShowGapMs % 1000 / 10));
      break;
    case IM_BUZZ: snprintf(b, n, "SHOW BUZZES            %s", gTpShowBuzz ? "ON" : "OFF"); break;
    case IM_FLASH: snprintf(b, n, "NO FLASHING            %s", gTpShowNoFlash ? "ON" : "OFF"); break;
    case IM_SAVE: snprintf(b, n, "SAVE THIS TO LIBRARY"); break;
    case IM_MORE: snprintf(b, n, "MORE: LOOP, HOLD KEY, KEEP AWAKE"); break;
    default: b[0] = '\0';
  }
}

static void tpDrawImagine() {
  tpTitle(gTpEditing ? "IMAGINE (TURN TO CHANGE)" : (gTpShowOn ? "IMAGINE (RUNNING)" : "IMAGINE"));
  if (gTpShowHave) {
    tpdLinef(1, TPC_ACCENT, "%s", gTpShowCur.label);
    const TpMiniCache& m = tpMiniOf(gTpShowCur.pkt, gTpShowCur.len);
    tpMiniShow(1, m);
  } else {
    tpdLine(1, "PRESS START: A NEW EFFECT EACH TIME", TPC_DIM);
  }
  const int16_t n = (int16_t)(IM_HIST + gTpShowHistN);
  if (gTpSel >= n) gTpSel = (int16_t)(n - 1);
  tpScrollTo(gTpSel, 8);
  for (uint8_t r = 0; r < 8; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    const uint8_t row = (uint8_t)(2 + r);
    if (i >= n) { tpdLine(row, i == IM_HIST && gTpShowHistN == 0 ? " HISTORY: NOTHING YET" : "", TPC_DIM); continue; }
    char b[TPD_COLS + 4];
    if (i < IM_HIST) {
      tpImagineRowText((uint8_t)i, b, sizeof(b));
      if (gTpEditing && i == gTpSel) {
        char e[TPD_COLS + 8];
        snprintf(e, sizeof(e), " %s <>", b);
        tpdLine(row, e, TPC_ACCENT);
      } else {
        tpListRow(row, i == gTpSel, b);
      }
      continue;
    }
    const TlShow& h = gTpShowHist[i - IM_HIST];
    snprintf(b, sizeof(b), "%2d %s", (int)(i - IM_HIST + 1), h.label);
    tpListRow(row, i == gTpSel, b);
    const TpMiniCache& m = tpMiniOf(h.pkt, h.len);
    tpMiniShow(row, m);
  }
  tpFooter();
}

static void tpImaginePress(uint32_t now) {
  if (gTpSel >= IM_HIST) {
    const int16_t i = (int16_t)(gTpSel - IM_HIST);
    if (i < gTpShowHistN) tpOpenAction(gTpShowHist[i].pkt, gTpShowHist[i].len, gTpShowHist[i].label);
    return;
  }
  switch (gTpSel) {
    case IM_RUN:
      gTpShowOn = !gTpShowOn;
      if (gTpShowOn) tpShowStep(now);
      else tpToast("SHOW STOPPED");
      break;
    case IM_SKIP: tpShowStep(now); break;
    case IM_SEND: gTpShowSend = !gTpShowSend; break;
    case IM_ENDS: gTpShowEnds = !gTpShowEnds; break;
    case IM_GAP: if (!gTpShowEnds) gTpEditing = !gTpEditing; break;
    case IM_BUZZ: gTpShowBuzz = !gTpShowBuzz; break;
    case IM_FLASH: gTpShowNoFlash = !gTpShowNoFlash; break;
    case IM_SAVE: if (gTpShowHave) tpSaveToLibrary(gTpShowCur.pkt, gTpShowCur.len); else tpToast("START THE SHOW FIRST"); break;
    case IM_MORE: if (gTpShowHave) tpOpenAction(gTpShowCur.pkt, gTpShowCur.len, gTpShowCur.label); else tpToast("START THE SHOW FIRST"); break;
    default: break;
  }
}

static void tpImagineGapStep(int d) {
  gTpShowGapMs = (uint32_t)tpClamp((int)gTpShowGapMs + d * 250, 500, 30000);
  if (gTpShowOn) {  // the new pace from now
    const uint32_t now = millis();
    if ((int32_t)(gTpShowNextAt - now) > (int32_t)gTpShowGapMs) gTpShowNextAt = now + gTpShowGapMs;
  }
}

// MUSIC: MP3, FLAC and WAV in /music and its subfolders (or the whole card). Press plays the line (the
// playing line: pause / play); SPACE pauses; N / P next and previous track.
// A text bar of `fill` of `cells` cells, e.g. "[####------]".
static void tpBarStr(char* out, size_t cap, int fill, int cells) {
  if (cap < 3) { if (cap) out[0] = '\0'; return; }
  if (fill < 0) fill = 0;
  if (fill > cells) fill = cells;
  size_t k = 0;
  out[k++] = '[';
  for (int i = 0; i < cells && k + 2 < cap; i++) out[k++] = i < fill ? '#' : '-';
  out[k++] = ']';
  out[k] = '\0';
}

// The album-art box sits at the right of rows 1..6 (static rows, so it is never cleared by the
// per-second redraws of the lines below it). These are its panel coordinates.
static const uint16_t TP_ART_X = (uint16_t)(TPD_TX + TPD_TW - TPJ_ART);  // 20 + 440 - 114 = 346
static const uint16_t TP_ART_Y = (uint16_t)(TPD_TY + TPD_CH);            // top of row 1
static const uint8_t  TP_ART_LCOL = 28;  // left text keeps clear of the art box on the art rows

// The now-playing screen (something is loaded): title, album and cover art, then the live state,
// time, volume and shuffle/repeat below, with the controls on the footer. The track list is the
// browse view (musStopped), shown when nothing is playing.
static void tpDrawMusicPlaying() {
  tpdClear();
  tpTitle("NOW PLAYING");
  const int16_t cur = musCurrent();
  char b[TPD_COLS + 1];

  // Track and album, kept left of the art box.
  const char* nm = musName((uint16_t)cur);          // "Album/Track"
  const char* track = nm;
  const char* slash = strrchr(nm, '/');
  char album[TP_ART_LCOL + 1];
  album[0] = '\0';
  if (slash) {
    track = slash + 1;
    size_t al = (size_t)(slash - nm);
    if (al > TP_ART_LCOL) al = TP_ART_LCOL;
    memcpy(album, nm, al);
    album[al] = '\0';
  }
  snprintf(b, sizeof(b), "%.*s", (int)TP_ART_LCOL, track);
  tpdLine(1, b, TPC_TITLE);
  if (album[0]) { snprintf(b, sizeof(b), "%.*s", (int)TP_ART_LCOL, album); tpdLine(2, b, TPC_DIM); }

  // State + elapsed time (rows 7..9 are clear of the art box, so they resend freely).
  const uint32_t p = musPosS();
  snprintf(b, sizeof(b), "%s %-8s %lu:%02lu", musPaused() ? "||" : ">", musPaused() ? "PAUSED" : "PLAYING",
           (unsigned long)(p / 60), (unsigned long)(p % 60));
  tpdLine(7, b, musPaused() ? TPC_WARN : TPC_ACCENT);

  char bar[16];
  tpBarStr(bar, sizeof(bar), gTp.musVol, 10);
  snprintf(b, sizeof(b), "VOL %s %u", bar, gTp.musVol);
  tpdLine(8, b, TPC_NORMAL);

  snprintf(b, sizeof(b), "SHUFFLE %-3s   REPEAT %s", musShuffle() ? "ON" : "OFF",
           musRepeat() == 2 ? "ONE" : (musRepeat() == 1 ? "ALL" : "OFF"));
  tpdLine(9, b, TPC_DIM);

  tpdLine(10, "WHEEL VOL  OK PAUSE  N/P SKIP  S STOP", TPC_DIM);
}

// The browse view (nothing playing): the track list, the wheel scrolls it, OK plays the highlight.
static void tpDrawMusicList() {
  const int n = musCount();
  char b[TPD_COLS + 1];
  if (n == 0) {
    tpTitle("MUSIC");
    tpdLine(1, musError() && musError()[0] ? musError() : "NO MUSIC FILES", TPC_DIM);
    for (uint8_t r = 2; r < 10; r++) tpdLine(r, "");
    tpdLine(10, "ADD FILES TO /MUSIC ON THE SD CARD", TPC_DIM);
    return;
  }
  snprintf(b, sizeof(b), "MUSIC  %d TRACKS", n);
  tpTitle(b);
  if (gTpSel >= n) gTpSel = (int16_t)(n - 1);
  tpScrollTo(gTpSel, 9);
  for (uint8_t r = 0; r < 9; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    if (i >= n) { tpdLine((uint8_t)(1 + r), ""); continue; }
    snprintf(b, sizeof(b), "  %s", musName((uint16_t)i));
    tpListRow((uint8_t)(1 + r), i == gTpSel, b);
  }
  snprintf(b, sizeof(b), "OK PLAY  H SHUF %-3s  R RPT %s", musShuffle() ? "ON" : "OFF",
           musRepeat() == 2 ? "ONE" : (musRepeat() == 1 ? "ALL" : "OFF"));
  tpdLine(10, b, TPC_DIM);
}

static void tpDrawMusic() {
  if (musPlaying()) tpDrawMusicPlaying();
  else tpDrawMusicList();
}

// After tpDraw's flush, paint the album art (or a framed placeholder) over the static art rows of
// the now-playing screen. Done here, not in tpDrawMusic, because it blits straight to the panel.
static void tpMusicPostFlush() {
  if (gTpPage != TP_MUSIC || !musPlaying() || gTpSafe) return;
  const int16_t cur = musCurrent();
  if (cur != gTpArtTrack) tpArtLoad(cur);   // decode once per track
  if (tpArtHave()) { tpArtBlit(TP_ART_X, TP_ART_Y); return; }
  // No cover: a framed placeholder box in the same spot, so the layout still reads as now-playing.
  tpdFillRect(TP_ART_X, TP_ART_Y, TPJ_ART, TPJ_ART, TPD_FG[TPC_ACCENT]);
  const uint16_t in = 3;
  tpdFillRect((uint16_t)(TP_ART_X + in), (uint16_t)(TP_ART_Y + in), (uint16_t)(TPJ_ART - 2 * in),
              (uint16_t)(TPJ_ART - 2 * in), gTpdBg);
}

// ---- interrogate-before-transmit: the running state machine and its pop-up -----------------------
static void tpTxCountToSend(uint32_t now) {
  if (gTp.txCountSec == 0) { tpTransmitNow(gTxcPkt, gTxcLen); gTxcPhase = 3; gTxcUntil = now + TP_TXC_LINGER_MS; }
  else { gTxcPhase = 2; gTxcUntil = now + (uint32_t)gTp.txCountSec * 1000u; }
}
static void tpTxCountService(uint32_t now) {
  if (gTxcPhase == 0) return;
  gTpDirty = true;  // keep the count-down ticking on screen
  if (gTxcPhase == 1) {  // waiting for the count to finish
    int32_t c;
    if (hubScanCountTake(&c)) { gTxcCount = c; tpTxCountToSend(now); }
    else if ((int32_t)(now - gTxcUntil) >= 0 && !hubScanCounting()) { gTxcCount = hubScanCountLast(); tpTxCountToSend(now); }
    return;
  }
  if (gTxcPhase == 2) {  // counting down, then send
    if ((int32_t)(now - gTxcUntil) >= 0) { tpTransmitNow(gTxcPkt, gTxcLen); gTxcPhase = 3; gTxcUntil = now + TP_TXC_LINGER_MS; }
    return;
  }
  if ((int32_t)(now - gTxcUntil) >= 0) gTxcPhase = 0;  // phase 3: linger done, close
}
static void tpTxCountCancel() {
  if (gTxcPhase == 1 || gTxcPhase == 2) { gTxcPhase = 0; gTxcLen = 0; gTpDirty = true; }
}
static void tpTxCountDraw() {
  tpdClear();
  tpTitle("TRANSMIT");
  char b[TPD_COLS + 1];
  if (gTxcPhase == 1) {
    tpdLine(3, "   COUNTING BANDS NEARBY...", TPC_ACCENT);
  } else {
    if (gTxcCount < 0) snprintf(b, sizeof(b), "   BANDS NEAR: --");
    else snprintf(b, sizeof(b), "   BANDS NEAR: %ld", (long)gTxcCount);
    tpdLine(3, b, TPC_ACCENT);
    if (gTxcPhase == 2) {
      const uint32_t now = millis();
      const uint32_t left = (int32_t)(gTxcUntil - now) > 0 ? (gTxcUntil - now + 999) / 1000 : 0;
      snprintf(b, sizeof(b), "   SENDING IN %lus", (unsigned long)left);
      tpdLine(5, b, TPC_TITLE);
    } else {
      tpdLine(5, "   SENT", TPC_TITLE);
    }
  }
  if (gTxcPhase == 1 || gTxcPhase == 2) tpdLine(8, "   BOOT OR BACKSPACE = CANCEL", TPC_DIM);
}

static void tpSetHubScan(bool on);          // defined below; the DROID page turns the scanner on
#include "tpager_droid.h"

static void tpDraw() {
  if (tpTxCountActive()) { tpTxCountDraw(); tpdFlush(); return; }
  switch (gTpPage) {
    case TP_DROID: droidDraw(); break;
    case TP_MUSIC: tpDrawMusic(); break;
    case TP_LIBRARY: tpDrawLibrary(); break;
    case TP_LAB: tpDrawLab(); break;
    case TP_IMAGINE: tpDrawImagine(); break;
    case TP_PROGRAMS: tpDrawPrograms(); break;
    case TP_SCANNER: tpDrawScanner(); break;
    case TP_NFC: tpDrawNfc(); break;
    case TP_DEVICES: tpDrawDevices(); break;
    case TP_SETTINGS: tpDrawSettings(); break;
    case TP_INFO: tpDrawInfo(); break;
    case TP_ACTION: tpDrawAction(); break;
    case TP_WIFI: tpDrawWifi(); break;
    case TP_NETS: tpDrawNets(); break;
    case TP_NETSCAN: tpDrawNetScan(); break;
    case TP_TEXT: tpDrawText(); break;
    case TP_UPDASK: tpDrawUpdAsk(); break;
    default: tpDrawHome(); break;
  }
  tpdFlush();
  if (gTpPage == TP_MUSIC) tpMusicPostFlush();  // album art is blitted after the text flush
}

// ---- actions ------------------------------------------------------------------------------------
static void tpGo(uint8_t page) {
  gTpPage = page;
  gTpSel = 0;
  gTpTop = 0;
  if (page == TP_DROID) gDroidView = DV_MENU;
  if (page == TP_MUSIC) {
    if (gTpSafe) tpToast("SAFE START: SD OFF");
    else { musScan(); if (musCurrent() >= 0) gTpSel = musCurrent(); }
  }
  gTpEditing = false;
  gTpOffArmed = false;
  gTpFavAssign = false;
  gTpDirty = true;
}

static void tpOpenAction(const uint8_t* p, uint8_t n, const char* label) {
  gTpBack = gTpPage;
  gTpBackSel = gTpSel;
  gTpBackTop = gTpTop;
  gTpActLen = n > 29 ? 29 : n;
  memcpy(gTpActPkt, p, gTpActLen);
  strncpy(gTpActLabel, label ? label : "", sizeof(gTpActLabel) - 1);
  gTpActLabel[sizeof(gTpActLabel) - 1] = '\0';
  gTpPage = TP_ACTION;
  gTpSel = 0;
  gTpFavAssign = false;
  gTpDirty = true;
}

// Scanner rest: listen ON ms, then rest OFF ms (0 OFF: always listening while the scanner is on).
static void tpApplyScanRest() {
  if (gTp.scanRest >= TP_SCAN_REST_N) gTp.scanRest = 0;
  const TpScanRest& r = TP_SCAN_RESTS[gTp.scanRest];
  hubScanSetWindows((uint32_t)r.onS * 1000u, (uint32_t)r.offS * 1000u);
}

static void tpSetHubScan(bool on) {
  char j[64];
  snprintf(j, sizeof(j), "{\"action\":\"set_hub_scan\",\"enabled\":%s}", on ? "true" : "false");
  tpCommand(j);
}

static void tpSettingStep(uint8_t i, int d, uint32_t now) {
  char j[80];
  switch (i) {
    case ST_THEME: {
      int v = ((int)gTp.theme + d) % (int)TPD_THEME_N;
      if (v < 0) v += TPD_THEME_N;
      gTp.theme = (uint8_t)v;
      tpdSetTheme(gTp.theme);
      break;
    }
    case ST_OVSIZE: {
      gTp.ovalSize = (uint8_t)tpClamp((int)gTp.ovalSize + d, 0, TPD_OVAL_SIZE_N - 1);
      tpdOvalShape(gTp.ovalSize, gTp.ovalSoft);
      tpGlowPreview(now);
      break;
    }
    case ST_OVSOFT: {
      gTp.ovalSoft = (uint8_t)tpClamp((int)gTp.ovalSoft + d, 0, TPD_OVAL_SOFT_N - 1);
      tpdOvalShape(gTp.ovalSize, gTp.ovalSoft);
      tpGlowPreview(now);
      break;
    }
    case ST_SREST: {
      gTp.scanRest = (uint8_t)tpClamp((int)gTp.scanRest + d, 0, TP_SCAN_REST_N - 1);
      tpApplyScanRest();
      break;
    }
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
    case ST_MUSVOL:
      gTp.musVol = (uint8_t)tpClamp((int)gTp.musVol + d, 0, 10);
      musSetVolume(gTp.musVol);
      break;
    case ST_TXCOUNTSEC:
      gTp.txCountSec = (uint8_t)tpClamp((int)gTp.txCountSec + d, 0, 5);
      break;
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
    case ST_FX: gTp.fx = !gTp.fx; tpdInvalidate(); break;
    case ST_CENTRE: gTp.centre = !gTp.centre; if (!gTp.centre) tpdBox(0, true); break;
    case ST_PREV: gTp.preview = !gTp.preview; break;
    case ST_PANIM: gTp.previewSlide = !gTp.previewSlide; break;
    case ST_BTSLEEP:
      if (!mmBtSleepAvailable()) { tpToast("NOT IN THIS IMAGE"); return; }
      btSleepSet(gBtSleepCfg != BTS_CFG_ON);
      tpToast("TAKES EFFECT AT NEXT RESTART");
      return;
    case ST_NETS: tpGo(TP_NETS); return;
    case ST_AUTOUPD: gTp.autoUpd = !gTp.autoUpd; break;
    case ST_UPDNOW: netCheckNow(now); return;
    case ST_KBBL: gTp.kbBl = !gTp.kbBl; digitalWrite(TP_KB_BL, gTp.kbBl ? HIGH : LOW); break;
    case ST_FLIP: gTp.flip = !gTp.flip; tpdSetFlip(gTp.flip); break;
    case ST_REV: gTp.revWheel = !gTp.revWheel; break;
    case ST_VIBE: gTp.vibe = !gTp.vibe; if (!gTp.vibe) tpVibStop(); break;
    case ST_SCAN: tpSetHubScan(!hubScanEnabled()); break;
    case ST_WCOUNT: gTp.wakeCount = !gTp.wakeCount; break;
    case ST_TXCOUNT: gTp.txCount = !gTp.txCount; break;
    case ST_AUTOOTA: gTp.autoOta = !gTp.autoOta; break;
    case ST_SD: gTp.sdLog = !gTp.sdLog; sdlSetEnabled(gTp.sdLog, now); break;
    case ST_IL:
      gTp.interleave = !gEngine.set.interleave;
      snprintf(j, sizeof(j), "{\"action\":\"set_tx_interleave\",\"enabled\":%s}", gTp.interleave ? "true" : "false");
      tpCommand(j);
      break;
    case ST_LIBSAVE:
      if (gTpSafe) { tpToast("SAFE START: SD OFF"); return; }
      if (sdbSaving() || sdbLoading()) { tpToast("SD BUSY"); return; }
      gSdbSaveNow = true;
      tpToast("SAVING LIBRARY TO SD");
      return;
    case ST_LIBLOAD:
      if (gTpSafe) { tpToast("SAFE START: SD OFF"); return; }
      if (sdbSaving() || sdbLoading()) { tpToast("SD BUSY"); return; }
      gSdbLoadNow = true;
      tpToast("LOADING LIBRARY FROM SD");
      return;
    case ST_OTA:
      if (gTpBoot.otaOk && tpWifiOn()) tpToast("WIFI UPDATE IS ON");
      else if (gTpBoot.otaOk) { otaArm(now); tpToast("BT UPDATE ALLOWED FOR 2 MIN"); }
      else tpToast("BT UPDATE OFF UNDER LAUNCHER");
      return;
    case ST_WIFI:
      if (!gTpBoot.otaOk) { tpToast("WIFI UPDATE OFF UNDER LAUNCHER"); return; }
      if (otaBusy()) { tpToast("BT UPDATE RUNNING"); return; }
      if (tpWifiStart(now)) tpGo(TP_WIFI);
      else tpToast("WIFI DID NOT START");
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
    case TP_DROID: droidPress(now); break;
    case TP_NETS:
      if (gTpSel == NW_ADD) { gNetForgetArm = -1; tpGo(TP_NETSCAN); netScanStart(); }
      else if (gTpSel == NW_CHECK) netCheckNow(now);
      else {
        const int8_t i = (int8_t)(gTpSel - NW_LIST);
        if (gNetForgetArm == i) { netForget((uint8_t)i); gNetForgetArm = -1; tpToast("NETWORK FORGOTTEN"); }
        else gNetForgetArm = i;
      }
      break;
    case TP_NETSCAN:
      if (gTpSel == 0) netTextOpen(0, nullptr);
      else if (gNetScanN > 0 && gTpSel - 1 < gNetScanN) {
        const int k = gTpSel - 1;
        const String ssid = WiFi.SSID(k);
        if (WiFi.encryptionType(k) == WIFI_AUTH_OPEN) { netAdd(ssid.c_str(), ""); netScanEnd(); tpGo(TP_NETS); tpToast("NETWORK SAVED"); }
        else netTextOpen(1, ssid.c_str());
      }
      break;
    case TP_TEXT: netTextDone(); break;
    case TP_UPDASK: if (netInstallBegin()) gNetAskPending = false; break;
    case TP_HOME: tpGo(TP_MENU_PAGE[gTpHomeSel < TP_MENU_N ? gTpHomeSel : 0]); break;
    case TP_MUSIC:
      if (musCount() == 0) break;
      if (musPlaying()) musPause(!musPaused());                 // now-playing: OK pauses/resumes
      else if (!musPlay((uint16_t)gTpSel)) tpToast(musError() && musError()[0] ? musError() : "DID NOT PLAY");
      gTpDirty = true;
      break;
    case TP_LIBRARY: {
      const int k = tpLibView(gTpSel, nullptr);
      if (k >= 0) {
        tpLibKeySet(k, (int16_t)(gTpSel - gTpTop));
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
    case TP_LAB: tpLabPress(); break;
    case TP_IMAGINE: tpImaginePress(now); break;
    case TP_ACTION:
      if (gTpSel == AC_SEND) { tpSendPacket(gTpActPkt, gTpActLen); if (!gTp.txCount && !gTpLastErr) tpToast("SENDING"); }
      else if (gTpSel == AC_LOOP) { tpLoopPacket(gTpActPkt, gTpActLen, gTpActLabel); if (!gTpLastErr) tpToast("LOOP ON"); }
      else if (gTpSel == AC_FAV) { gTpFavAssign = !gTpFavAssign; gTpLastErr = nullptr; }
      else if (gTpSel == AC_SAVE) { tpSaveToLibrary(gTpActPkt, gTpActLen); gTpLastErr = nullptr; }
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
  if (gTpFavAssign) { gTpFavAssign = false; gTpDirty = true; return; }
  if (gTpPage == TP_DROID) { if (droidBack()) return; tpGo(TP_HOME); return; }
  if (gTpPage == TP_WIFI) { tpWifiStop(); tpGo(TP_SETTINGS); gTpSel = ST_WIFI; return; }
  if (gTpPage == TP_TEXT) { memset(gNetTxt, 0, sizeof(gNetTxt)); netScanEnd(); tpGo(TP_NETSCAN); netScanStart(); return; }
  if (gTpPage == TP_NETSCAN) { netScanEnd(); tpGo(TP_NETS); return; }
  if (gTpPage == TP_NETS) { gNetForgetArm = -1; tpGo(TP_SETTINGS); gTpSel = ST_NETS; return; }
  // Clearing the search keeps the line that was picked (LIBRARY's draw finds it in the whole list).
  if (gTpPage == TP_LIBRARY && gTpFilter[0]) { gTpFilter[0] = '\0'; gTpDirty = true; return; }
  if (gTpPage == TP_ACTION) {
    gTpPage = gTpBack;
    gTpSel = gTpBackSel;  // back to the same row (each page's draw clamps it if the list shrank)
    gTpTop = gTpBackTop;
    // LIBRARY finds its line by the packet in its draw. The heard list moves a packet to the top
    // each time it is heard again: find it there the same way, at the same place on the screen.
    if (gTpBack == TP_SCANNER && gTpBackSel >= SC_LIST) {
      for (uint8_t i = 0; i < gTpHeardN; i++) {
        if (gTpHeard[i].len == gTpActLen && memcmp(gTpHeard[i].bytes, gTpActPkt, gTpActLen) == 0) {
          const int16_t off = (int16_t)(gTpBackSel - SC_LIST - gTpBackTop);
          gTpSel = (int16_t)(SC_LIST + i);
          gTpTop = (int16_t)(i - off < 0 ? 0 : i - off);
          break;
        }
      }
    }
    gTpDirty = true;
    return;
  }
  if (gTpPage != TP_HOME) tpGo(TP_HOME);
}

static int tpItemCount() {
  switch (gTpPage) {
    case TP_DROID: return droidCount();
    case TP_HOME: return TP_MENU_N;
    case TP_MUSIC: return musCount();
    case TP_LIBRARY: { int c = 0; tpLibView(-1, &c); return c; }
    case TP_PROGRAMS: return PG_N;
    case TP_SCANNER: return SC_LIST + gTpHeardN;
    case TP_SETTINGS: return ST_N;
    case TP_LAB: { uint8_t k[24], a[24]; return tpLabRows(k, a); }
    case TP_IMAGINE: return IM_HIST + gTpShowHistN;
    case TP_ACTION: return gTpActLen >= RELAY_KEEP_MIN ? AC_N : AC_N - 1;
    case TP_NETS: return NW_LIST + gNetN;
    case TP_NETSCAN: return 1 + (gNetScanN > 0 ? gNetScanN : 0);
    default: return 1;
  }
}

static void tpWheel(int steps, uint32_t now) {
  if (gTp.revWheel) steps = -steps;
  if (gTpEditing) {
    if (gTpPage == TP_SETTINGS) tpSettingStep((uint8_t)gTpSel, steps, now);
    else if (gTpPage == TP_PROGRAMS && gTpSel == PG_INTERVAL) tpSettingStep(ST_LOOP, steps, now);
    else if (gTpPage == TP_LAB) { uint8_t arg = 0; const uint8_t k = tpLabRowKind(gTpSel, &arg); tpLabStep(k, arg, steps); }
    else if (gTpPage == TP_IMAGINE && gTpSel == IM_GAP) tpImagineGapStep(steps);
    gTpDirty = true;
    return;
  }
  if (gTpPage == TP_MUSIC && musPlaying()) {  // now-playing: the wheel is the volume
    gTp.musVol = (uint8_t)tpClamp((int)gTp.musVol + steps, 0, 10);
    musSetVolume(gTp.musVol);
    gTpDirty = true;
    return;
  }
  const int n = tpItemCount();
  if (n <= 0) return;
  int16_t& sel = gTpPage == TP_HOME ? gTpHomeSel : gTpSel;
  int v = sel + steps;
  sel = (int16_t)(v < 0 ? 0 : (v >= n ? n - 1 : v));
  if (gTpPage == TP_LIBRARY) gTpLibKeyLen = 0;  // the draw keys the new line
  gTpOffArmed = false;
  gTpDirty = true;
}


static void tpKey(uint8_t k, uint32_t now) {
  if (k == TP_KEY_BACKSPACE) {
    if (gTpPage == TP_ACTION && gTpFavAssign) {
      const int fav = tpFavOf(gTpActPkt, gTpActLen);
      if (fav >= 0) tpFavSet((uint8_t)fav, nullptr, 0);
      gTpFavAssign = false;
      tpToast("HOLD KEY CLEARED");
      gTpDirty = true;
      return;
    }
    const size_t n = strlen(gTpFilter);
    if (gTpPage == TP_LIBRARY && n > 0) { gTpFilter[n - 1] = '\0'; gTpDirty = true; }  // keeps the line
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
    gTpTop = 0;
    gTpLibKeyLen = 0;  // a new search starts at its first match
    gTpDirty = true;
    return;
  }
  if (gTpPage == TP_LIBRARY && c == ' ') {
    // Space sends the highlighted pattern. The search takes no spaces; it matches ignoring them.
    const int k = tpLibView(gTpSel, nullptr);
    if (k < 0) return;
    tpSendShow(gTpLib[k].pkt, gTpLib[k].len);
  }
  if (gTpPage == TP_LAB && c == ' ') { tpLabSend(); gTpDirty = true; }
  if (gTpPage == TP_MUSIC) {
    if (c == ' ' && musPlaying()) musPause(!musPaused());
    else if (c == 'n' && musPlaying()) { musNext(); if (musCurrent() >= 0) gTpSel = musCurrent(); }
    else if (c == 'p' && musPlaying()) { musPrev(); if (musCurrent() >= 0) gTpSel = musCurrent(); }
    else if (c == 's' && musPlaying()) { const int16_t was = musCurrent(); musStop(); if (was >= 0) gTpSel = was; }  // stop -> browse
    else if (c == 'h') musSetShuffle(!musShuffle());   // shown live on the SHUFFLE line
    else if (c == 'r') musCycleRepeat();                // shown live on the REPEAT line
    gTpDirty = true;
    return;
  }
  if (gTpPage == TP_IMAGINE && c == ' ') {
    // Space sends the highlighted history pattern, or (on the menu rows) the one showing now.
    const TlShow* sh = nullptr;
    if (gTpSel >= IM_HIST && gTpSel - IM_HIST < gTpShowHistN) sh = &gTpShowHist[gTpSel - IM_HIST];
    else if (gTpShowHave) sh = &gTpShowCur;
    if (!sh) { tpToast("NOTHING MADE YET"); gTpDirty = true; return; }
    tpSendShow(sh->pkt, sh->len);
  }
}

// Letters act on release (a tap types the letter, as before) so that a hold can mean the favourite
// instead; every other key acts on press.
// (gTpKeyDown, gTpKeyDownAt, gTpKeyFired, gTpKbPollAt: declared with the update screen's state)

static char tpKeyChar(uint8_t k) {
  const uint8_t row = k / 10, col = k % 10;
  return row < 4 ? TP_KEYS[row][col] : 0;
}

static void tpFavFire(uint8_t i) {
  char t[TPD_COLS + 1];
  if (i == (uint8_t)('r' - 'a') && !gTpFav[i].len) {  // 3.0: hold R is the rainbow until R holds a pattern
    tpCommand("{\"action\":\"rainbow\"}");
    tpToast("SENDING RAINBOW");
    return;
  }
  if (i >= 26 || !gTpFav[i].len) {
    snprintf(t, sizeof(t), "NOTHING ON HOLD %c", (char)('A' + i));
    tpToast(t);
    return;
  }
  tpSendPacket(gTpFav[i].pkt, gTpFav[i].len);
  if (gTpLastErr) { tpToast(gTpLastErr); return; }
  snprintf(t, sizeof(t), "SENDING HOLD %c", (char)('A' + i));
  tpToast(t);
}

static void tpKeyEdge(uint8_t k, bool pressed, uint32_t now) {
  if (gTpPage == TP_TEXT) {  // typing: every key on press, no hold keys
    if (pressed) { gTpKeyDown = 0xFF; netTextKey(k); }
    return;
  }
  const char c = tpKeyChar(k);
  const bool letter = c >= 'a' && c <= 'z';
  if (!letter) {
    if (pressed) tpKey(k, now);
    return;
  }
  if (pressed) {
    if (gTpPage == TP_ACTION && gTpFavAssign) {
      const int was = tpFavOf(gTpActPkt, gTpActLen);
      if (was >= 0) tpFavSet((uint8_t)was, nullptr, 0);
      tpFavSet((uint8_t)(c - 'a'), gTpActPkt, gTpActLen);
      gTpFavAssign = false;
      char t[TPD_COLS + 1];
      snprintf(t, sizeof(t), "HOLD %c SAVED", (char)toupper(c));
      tpToast(t);
      gTpKeyDown = 0xFF;
      gTpDirty = true;
      return;
    }
    if (gTpKeyDown != 0xFF && !gTpKeyFired) tpKey(gTpKeyDown, now);  // fast typing: the earlier key first
    gTpKeyDown = k;
    gTpKeyDownAt = now;
    gTpKeyFired = false;
    return;
  }
  if (k != gTpKeyDown) return;
  if (!gTpKeyFired) tpKey(k, now);
  gTpKeyDown = 0xFF;
}

static void tpKeyHoldService(uint32_t now) {
  if (gTpKeyDown == 0xFF || gTpKeyFired || now - gTpKeyDownAt < TP_HOLD_MS) return;
  gTpKeyFired = true;
  const char c = tpKeyChar(gTpKeyDown);
  if (c >= 'a' && c <= 'z') tpFavFire((uint8_t)(c - 'a'));
  gTpDirty = true;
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
  bool earlyFlip = false;
  tpdLoadTheme(tpEarlyTheme(&earlyFlip));
  tpdBegin(earlyFlip);
  tpBacklight(10);
  if (gTpLastStage == TPS_NONE && !gTpSafe) {  // the boot image; skipped when the last start stopped, to show why
    tpdBootImage("PAGER " MM_FW_VERSION);
    gTpBootShownAt = millis();
  }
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
  if (!gTpSafe) sdbStartRestore();  // a full erase: settings, theme and favourites back from the card
  tpLoadSettings(defaults, loopMs);
  tpdOvalShape(gTp.ovalSize, gTp.ovalSoft);
  tpApplyScanRest();
  tpFavLoad();
  if (gTp.theme != gTpdTheme) tpdSetTheme(gTp.theme);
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
    musInit();
    musSetVolume(gTp.musVol);
    sdbBegin();
  }
  gTpCountWant = true;  // 3.0: a patron count after boot as well
  netLoad();
  gTpNfcHook = tpOnTag;
  gTpLastInput = millis();
  gTpPressDown = digitalRead(TP_ROT_PRESS) == LOW;
  gTpBootDown = digitalRead(TP_BOOT) == LOW;
}

// loop(): input, the library list, the screen. Returns true when the board should turn off.
static bool tpLoop(uint32_t now) {
  tpTraceService(now);
  if (gTpUpd != TPU_NONE) {  // a firmware update: only its screen runs
    tpUpdService(now);
    return false;
  }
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
  uint8_t keys[16];
  bool keyDown[16];
  uint8_t nk = 0;
  // The interrupt, or the poll: an event the interrupt edge missed would otherwise sit in the
  // TCA8418's FIFO (its INT stays low, so no new edge) until another key is pressed.
  const uint32_t pollMs = gTpLit ? 100 : 500;
  if (gTpKbIrq || now - gTpKbPollAt >= pollMs) {
    gTpKbIrq = false;
    gTpKbPollAt = now;
    for (int i = 0; i < 16; i++) {
      const uint8_t ev = tpKbEvent();
      if (!ev) break;
      input = true;
      const uint8_t k = (uint8_t)((ev & 0x7F) - 1);
      if (k >= 40) continue;
      if (ev & 0x80) { gTpKeyLast = k; gTpKeyLastRaw = ev; }
      if (nk < sizeof(keys)) { keys[nk] = k; keyDown[nk] = (ev & 0x80) != 0; nk++; }
    }
  }
  if (steps) input = true;

  bool realInput = steps || pressEdge || bootEdge;
  for (uint8_t i = 0; i < nk; i++) if (keyDown[i]) realInput = true;
  if (input && !realInput && gTpLit) gTpLastInput = now;  // a release keeps the screen on
  if (realInput) {
    gTpLastInput = now;
    if (!gTpLit) {  // the first touch only lights the screen
      tpLight(true);
      steps = 0; pressEdge = false; bootEdge = false; nk = 0;
    }
  }
  if (tpTxCountActive()) {  // the interrogate pop-up owns the screen: BOOT or Backspace cancels, nothing else acts
    bool cancel = bootEdge;
    for (uint8_t i = 0; i < nk; i++) if (keyDown[i] && keys[i] == TP_KEY_BACKSPACE) cancel = true;
    if (cancel) tpTxCountCancel();
    steps = 0; pressEdge = false; bootEdge = false; nk = 0;
    gTpDirty = true;
  }
  if (steps) tpWheel(steps, now);
  if (pressEdge) tpSelect(now);
  if (bootEdge) tpBackKey();
  for (uint8_t i = 0; i < nk; i++) tpKeyEdge(keys[i], keyDown[i], now);
  tpKeyHoldService(now);
  tpWifiService(now);
  netService(now);
  tpShowService(now);
  tpGlowService(now, gTpLit);
  tpFxService(now);
  tpVibService(now);
  tpValidService(now);

  if (gTpOffArmed && now - gTpOffArmedAt >= 5000) { gTpOffArmed = false; gTpDirty = true; }
  if (gTpLit && gTp.tmoS && now - gTpLastInput >= (uint32_t)gTp.tmoS * 1000) tpLight(false);
  if (gTpSaveAt && (int32_t)(now - gTpSaveAt) >= 0) { gTpSaveAt = 0; tpSaveSettings(); }

  tpLibService();
  tpPowerPoll(now);
  tpNfcService(now);
  sdlService(now, gEngine.timedJob());
  tpCountService(now);
  tpTxCountService(now);
  droidService(now);
  musService(now);
  sdbService(now, gEngine.timedJob(), gTpSafe);

  // 3.0.5: let the Magic Maker app install an update with no pager button, but only at a safe moment
  // so a mid-flight band transmit or a near-flat battery can't be cut off by the reboot the update ends with.
  {
    const bool txBusy = gEngine.timedJob() || gEngine.program == RELAY_PROG_TX_LOOP || gEngine.program == RELAY_PROG_WAND_LOOP;
    const bool battOk = gTpPower.pct < 0 || gTpPower.pct >= 15 || tpOnUsb();  // unknown, >=15%, or on USB
    gOtaAutoArm = gTp.autoOta && gTpBoot.otaOk && !txBusy && battOk && !tpTxCountActive();
  }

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
  if (gTpUpd != TPU_NONE) return 100;  // the update screen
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
  if (!gTpSafe) { const uint32_t sb = sdbNextMs(now); if (sb < d) d = sb; }
  if (tpNfcOn() && d > 50) d = 50;
  if ((gGpsOn || gTpCountWant || hubScanCounting()) && d > 200) d = 200;  // 3.0: GPS bytes, the count
  if (tpTxCountActive() && d > 200) d = 200;  // the interrogate-before-transmit pop-up ticks and counts
  if (musPlaying() && gTpLit && gTpPage == TP_MUSIC && d > 1000) d = 1000;
  { const uint32_t sh = tpShowNextMs(now); if (sh < d) d = sh; }
  if (gTpPressDown || gTpBootDown) { if (d > 50) d = 50; }  // debounce the release
  {  // the keyboard poll
    const uint32_t poll = gTpLit ? 100 : 500, since = now - gTpKbPollAt;
    const uint32_t left = since >= poll ? 0 : poll - since;
    if (left < d) d = left;
  }
  if (gTpKeyDown != 0xFF && !gTpKeyFired) {
    const uint32_t since = now - gTpKeyDownAt, left = since >= TP_HOLD_MS ? 0 : TP_HOLD_MS - since;
    if (left < d) d = left;
  }
  if ((gTpGlowOn || gTpGlowPendLen) && gTpLit && d > 15) d = 15;
  if (gTpOvalShowUntil && d > 50) d = 50;
  { const uint32_t fx = tpFxNextMs(now); if (fx < d) d = fx; }
  { const uint32_t nt = netNextMs(now); if (nt < d) d = nt; }
  { const uint32_t v = tpVibNextMs(now); if (v < d) d = v; }
  if (gTpWifiOn && d > 10) d = 10;
  return d;
}

// Power-off / restart: the SD buffer, the pager settings.
static void tpBeforeOff() {
  gTpTrace.stage = TPS_OK;  // turning off or restarting on purpose is not a stopped start
  tpMarkValid();            // a deliberate off or restart keeps a new image (see verifyRollbackLater)
  tpWifiStop();
  if (gNetState != NET_IDLE) netStop(millis(), false);
  tpVibStop();
  musStop();
  sdlFlush(millis(), true);
  if (gTpSaveAt) { gTpSaveAt = 0; tpSaveSettings(); }
  if (!gTpSafe) sdbBeforeOff(millis());  // Imagine patterns and settings to the card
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
