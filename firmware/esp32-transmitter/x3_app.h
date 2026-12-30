// x3_app.h - the Xteink X3's own interface (MM_X3 builds only).
//
// Included by the sketch after its globals (gEngine, gHub, gDb, gCmdQueue, gShadow, ...).
// Everything here runs in loop()'s task. What the X3 does goes through the same command queue as
// the phone's writes, so the engine, the hub and STATUS see one set of rules.
//
// Black and white, portrait, text only. Pages: HOME (status + menu), LIBRARY (the hub's patterns:
// send / loop), PROGRAMS, SCANNER (hub scanner switch, heard list), DEVICES, SETTINGS, INFO.
//
// Buttons: UP / DOWN (side) move, LEFT / RIGHT page through a list or change a setting,
// CONFIRM selects, BACK goes back. POWER: a press redraws the screen in full (clears ghosting),
// held 2 s turns the X3 off (deep sleep; POWER starts it again).
//
// Updates: Bluetooth from the app (ota.h, SETTINGS > BT UPDATE), only when this image runs from
// an OTA slot of our own layout; under Launcher the X3 is updated from the SD card.
#pragma once

#if MM_X3

#include <Preferences.h>
#include <esp_flash.h>
#include <esp_partition.h>
#include <esp_ota_ops.h>
#include <esp_sleep.h>
#include "x3_hw.h"
#include "x3_display.h"
#include "band_names.h"  // the colour and effect names of a packet (ACTION)

// ---- settings (NVS "mmx3") -----------------------------------------------------------------------
struct X3Settings {
  uint16_t wakeMs, cmdMs, starMs;  // transmit timing at boot (the phone's values replace them on link)
  uint8_t  power;                  // beacon power 0..3
  bool     interleave;
  uint32_t loopMs;                 // TX / wand loop interval
};
static X3Settings gX3;
static Preferences gX3Prefs;
static bool gX3PrefsOk = false;
static uint32_t gX3SaveAt = 0;

static void x3LoadSettings(RelaySettings& d, uint32_t& loopMs) {
  gX3PrefsOk = gX3Prefs.begin("mmx3", false);
  gX3.wakeMs = d.wakeMs; gX3.cmdMs = d.cmdMs; gX3.starMs = d.starMs; gX3.power = d.powerLevel;
  gX3.interleave = d.interleave; gX3.loopMs = loopMs;
  if (gX3PrefsOk) {
    gX3.wakeMs = gX3Prefs.getUShort("wake", gX3.wakeMs);
    gX3.cmdMs = gX3Prefs.getUShort("cmd", gX3.cmdMs);
    gX3.starMs = gX3Prefs.getUShort("star", gX3.starMs);
    gX3.power = gX3Prefs.getUChar("pwr", gX3.power);
    gX3.interleave = gX3Prefs.getBool("il", gX3.interleave);
    gX3.loopMs = gX3Prefs.getUInt("loop", gX3.loopMs);
  }
  if (gX3.power > 3) gX3.power = 3;
  d.wakeMs = gX3.wakeMs; d.cmdMs = gX3.cmdMs; d.starMs = gX3.starMs;
  d.powerLevel = gX3.power; d.interleave = gX3.interleave;
  loopMs = gX3.loopMs;
}
static void x3SaveSettings() {
  if (!gX3PrefsOk) return;
  gX3Prefs.putUShort("wake", gX3.wakeMs);
  gX3Prefs.putUShort("cmd", gX3.cmdMs);
  gX3Prefs.putUShort("star", gX3.starMs);
  gX3Prefs.putUChar("pwr", gX3.power);
  gX3Prefs.putBool("il", gX3.interleave);
  gX3Prefs.putUInt("loop", gX3.loopMs);
}
static void x3SaveSoon(uint32_t now) { gX3SaveAt = now + 2000; if (!gX3SaveAt) gX3SaveAt = 1; }

// ---- boot readout ----------------------------------------------------------------------------------
struct X3BootInfo {
  uint32_t flashJedec, flashDetected, flashConfigured;
  char     runPart[17];
  uint32_t runAddr;
  bool     launcher;  // a "test" app partition (Launcher's own) exists
  bool     otaOk;     // an update slot that is not the running one, same layout as ours
};
static X3BootInfo gX3Boot;

static void x3ReadBootInfo() {
  memset(&gX3Boot, 0, sizeof(gX3Boot));
  uint32_t id = 0;
  if (esp_flash_read_id(nullptr, &id) == ESP_OK) {
    gX3Boot.flashJedec = id;
    const uint8_t capByte = (uint8_t)(id & 0xFF);
    if (capByte >= 0x10 && capByte <= 0x20) gX3Boot.flashDetected = 1UL << capByte;
  }
  gX3Boot.flashConfigured = ESP.getFlashChipSize();
  const esp_partition_t* run = esp_ota_get_running_partition();
  if (run) {
    strncpy(gX3Boot.runPart, run->label, sizeof(gX3Boot.runPart) - 1);
    gX3Boot.runAddr = run->address;
  }
  gX3Boot.launcher = esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_APP_TEST, nullptr) != nullptr;
  const esp_partition_t* next = esp_ota_get_next_update_partition(nullptr);
  gX3Boot.otaOk = !gX3Boot.launcher && run && next && next != run && next->size == run->size &&
                  (run->subtype == ESP_PARTITION_SUBTYPE_APP_OTA_0 || run->subtype == ESP_PARTITION_SUBTYPE_APP_OTA_1);
  Serial.printf("[x3] flash JEDEC %06lX: %lu MB, image %lu MB; running %s at 0x%lX, launcher %d, BT update %s\n",
                (unsigned long)gX3Boot.flashJedec, (unsigned long)(gX3Boot.flashDetected >> 20),
                (unsigned long)(gX3Boot.flashConfigured >> 20), gX3Boot.runPart, (unsigned long)gX3Boot.runAddr,
                gX3Boot.launcher ? 1 : 0, gX3Boot.otaOk ? "ok" : "off");
}

// ---- rollback: an update is kept only once it has run (as on the pager) ---------------------------
extern "C" bool verifyRollbackLater() {
  return esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_APP_TEST, nullptr) == nullptr;
}
static const uint32_t X3_VALID_MS = 20000;
static bool gX3ValidDone = false;
static bool x3PendingVerify() {
  const esp_partition_t* run = esp_ota_get_running_partition();
  esp_ota_img_states_t st;
  return run && esp_ota_get_state_partition(run, &st) == ESP_OK && st == ESP_OTA_IMG_PENDING_VERIFY;
}
static void x3MarkValid() {
  if (gX3ValidDone) return;
  gX3ValidDone = true;
  if (x3PendingVerify()) esp_ota_mark_app_valid_cancel_rollback();
}

// ---- commands (the same parser as the phone's CMD writes) ------------------------------------------
static const char* gX3LastErr = nullptr;
static bool x3Command(const char* json) {
  RelayShadow sh;
  memset(&sh, 0, sizeof(sh));
  sh.hasBattery = true;
  sh.hasHubScan = true;
  sh.haveTxLoopPacket = gEngine.txLoop.len > 0;
  sh.haveWandLoopPacket = gEngine.wandLoop.len > 0;
  ChipCmd cmd;
  RelayReply reply;
  if (!relayParseCommand(json, strlen(json), sh, cmd, reply)) {
    gX3LastErr = reply.ok ? nullptr : "REFUSED";
    return false;
  }
  cmd.conn = HUB_CONN_NONE;
  if (xQueueSend(gCmdQueue, &cmd, 0) != pdTRUE) {
    gX3LastErr = "BUSY";
    return false;
  }
  if (cmd.flags & RELAY_CMDF_PACKET) {
    if (cmd.type == RELAY_CMD_TX_LOOP) gShadow.haveTxLoopPacket = true;
    if (cmd.type == RELAY_CMD_WAND_LOOP) gShadow.haveWandLoopPacket = true;
  }
  gX3LastErr = nullptr;
  return true;
}
static void x3Hex(char* out, const uint8_t* p, uint8_t n) {
  static const char H[] = "0123456789ABCDEF";
  for (uint8_t i = 0; i < n; i++) { out[2 * i] = H[p[i] >> 4]; out[2 * i + 1] = H[p[i] & 15]; }
  out[2 * n] = '\0';
}
static void x3SendPacket(const uint8_t* p, uint8_t n) {
  char hex[2 * 31 + 1], json[120];
  x3Hex(hex, p, n);
  snprintf(json, sizeof(json), "{\"action\":\"transmit\",\"hex\":\"%s\"}", hex);
  x3Command(json);
}
static void x3LoopPacket(const uint8_t* p, uint8_t n, const char* label) {
  char hex[2 * 31 + 1], safe[40], json[200];
  x3Hex(hex, p, n);
  uint8_t j = 0;
  for (const char* s = label; s && *s && j < sizeof(safe) - 1; s++) {
    const char c = *s;
    if (c >= 32 && c < 127 && c != '"' && c != '\\') safe[j++] = c;
  }
  safe[j] = '\0';
  const bool wand = relayPacketKind(p, n) == RELAY_KIND_WAND;
  snprintf(json, sizeof(json), "{\"action\":\"%s\",\"enabled\":true,\"hex\":\"%s\",\"label\":\"%s\",\"intervalMs\":%lu}",
           wand ? "wand_loop" : "tx_loop", hex, safe, (unsigned long)gX3.loopMs);
  x3Command(json);
}

// ---- library (the hub's current records, NS_LIB) ----------------------------------------------------
struct X3Lib {
  uint32_t seq;
  uint8_t  len;
  uint8_t  kind;
  uint8_t  pkt[29];
  char     label[37];
};
static X3Lib*     gX3Lib = nullptr;
static uint16_t   gX3LibN = 0, gX3LibCap = 0;
static FeedCursor gX3LibCur;
static bool       gX3LibBusy = false, gX3LibFull = false;
static uint32_t   gX3LibSeq = 0, gX3LibUntil = 0;
static bool       gX3LibChanged = false;

static void x3LibAlloc() {
  if (gX3Lib) return;
  gX3LibCap = 256;
  gX3Lib = (X3Lib*)malloc((size_t)gX3LibCap * sizeof(X3Lib));
  if (!gX3Lib) gX3LibCap = 0;
}
static int x3LibFind(const uint8_t* p, uint8_t n) {
  for (uint16_t i = 0; i < gX3LibN; i++)
    if (gX3Lib[i].len == n && memcmp(gX3Lib[i].pkt, p, n) == 0) return i;
  return -1;
}
static void x3LibTake(const DbEntry& e) {
  Body b;
  RecordClass cls;
  if (!decodeBody(e.body, e.bodyLen, &b, &cls).ok()) return;
  if (b.key.ns != NS_LIB) return;
  int at = gX3LibFull ? -1 : x3LibFind(b.key.packet, b.key.len);
  if (cls == CLS_TOMBSTONE) {
    if (at >= 0) {
      memmove(&gX3Lib[at], &gX3Lib[at + 1], (size_t)(gX3LibN - at - 1) * sizeof(X3Lib));
      gX3LibN--;
      gX3LibChanged = true;
    }
    return;
  }
  if (at < 0) {
    if (gX3LibN >= gX3LibCap) return;
    at = gX3LibN++;
  }
  X3Lib& t = gX3Lib[at];
  t.seq = e.seq;
  t.len = b.key.len;
  memcpy(t.pkt, b.key.packet, b.key.len);
  t.kind = relayPacketKind(t.pkt, t.len);
  uint8_t j = 0;
  for (uint8_t i = 0; i < b.labelLen && j < sizeof(t.label) - 1; i++) {
    const uint8_t c = b.label[i];
    if (c >= 32 && c < 127) t.label[j++] = (char)toupper(c);
    else if (c >= 0xC0 && j > 0 && t.label[j - 1] != '?') t.label[j++] = '?';
  }
  t.label[j] = '\0';
  gX3LibChanged = true;
}
static void x3LibService() {
  if (!gX3Lib || gDb.state() != DB_READY) return;
  if (!gX3LibBusy) {
    const uint32_t last = gDb.lastSeq();
    if (last == gX3LibSeq) return;
    gX3LibFull = gX3LibSeq == 0 || last < gX3LibSeq;
    if (gX3LibFull) gX3LibN = 0;
    gDb.feedBegin(&gX3LibCur, gX3LibFull ? 0 : gX3LibSeq, last);
    gX3LibUntil = last;
    gX3LibBusy = true;
  }
  FeedBudget bud = {48, 12000};
  for (;;) {
    DbEntry e;
    const uint8_t st = gDb.feedNext(&gX3LibCur, &bud, &e);
    if (st == DB_FEED_ENTRY) { x3LibTake(e); continue; }
    if (st == DB_FEED_YIELD) return;
    gX3LibBusy = false;
    if (st == DB_FEED_END) gX3LibSeq = gX3LibUntil;
    return;
  }
}

// ---- heard list (hub scanner) ----------------------------------------------------------------------
struct X3Heard {
  uint32_t at;
  int8_t   rssi;
  uint8_t  len;
  uint8_t  bytes[29];
  bool     show, learned;
  uint16_t count;
};
static const uint8_t X3_HEARD = 24;
static X3Heard gX3Heard[X3_HEARD];  // newest first
static uint8_t gX3HeardN = 0;
static bool gX3HeardChanged = false;

static void x3OnHeard(const HsHeard& h, bool show, bool learned) {
  int at = -1;
  for (uint8_t i = 0; i < gX3HeardN; i++)
    if (gX3Heard[i].len == h.len && memcmp(gX3Heard[i].bytes, h.bytes, h.len) == 0) { at = i; break; }
  X3Heard t;
  if (at >= 0) {
    t = gX3Heard[at];
    memmove(&gX3Heard[1], &gX3Heard[0], (size_t)at * sizeof(X3Heard));
    if (t.count < 0xFFFF) t.count++;
  } else {
    memset(&t, 0, sizeof(t));
    t.len = h.len > 29 ? 29 : h.len;
    memcpy(t.bytes, h.bytes, t.len);
    t.count = 1;
    if (gX3HeardN < X3_HEARD) gX3HeardN++;
    memmove(&gX3Heard[1], &gX3Heard[0], (size_t)(gX3HeardN - 1) * sizeof(X3Heard));
  }
  t.at = millis();
  t.rssi = h.rssi;
  t.show = show;
  t.learned = t.learned || learned;
  gX3Heard[0] = t;
  gX3HeardChanged = true;
}
#undef MM_HEARD_HOOK
#define MM_HEARD_HOOK x3OnHeard

// ---- UI state --------------------------------------------------------------------------------------
enum X3Page : uint8_t { X3_HOME = 0, X3_LIBRARY, X3_PROGRAMS, X3_SCANNER, X3_DEVICES, X3_SETTINGS, X3_INFO, X3_ACTION };
static const char* const X3_MENU[] = {"LIBRARY", "PROGRAMS", "SCANNER", "DEVICES", "SETTINGS", "INFO"};
static const uint8_t X3_MENU_N = 6;
static const uint8_t X3_LIST_ROWS = 20;  // rows 1..20 (21: detail, 22: footer)

static uint8_t  gX3Page = X3_HOME;
static uint8_t  gX3Back = X3_HOME;
static int16_t  gX3BackSel = 0, gX3BackTop = 0;
static int16_t  gX3Sel = 0, gX3Top = 0, gX3HomeSel = 0;
static bool     gX3OffArmed = false;
static uint32_t gX3OffArmedAt = 0;
static bool     gX3OffRequest = false;
static char     gX3Toast[30] = "";
static uint32_t gX3ToastAt = 0;
static uint8_t  gX3ActLen = 0;
static uint8_t  gX3ActPkt[29];
static char     gX3ActLabel[37];

// Screen: gX3Dirty = redraw as soon as the panel is free (input); gX3Soft = a background change,
// drawn at most every X3_SOFT_MS (each e-paper refresh flashes and takes time).
static bool     gX3Dirty = true, gX3Soft = false, gX3WantFull = false;
static uint32_t gX3DrawAt = 0;
static uint16_t gX3FastN = 0;
static const uint32_t X3_SOFT_MS = 5000, X3_IDLE_REDRAW_MS = 60000;
static const uint16_t X3_HALF_EVERY = 25;  // a cleaner (slower) refresh every N quick ones

static void x3Toast(const char* s) {
  strncpy(gX3Toast, s, sizeof(gX3Toast) - 1);
  gX3Toast[sizeof(gX3Toast) - 1] = '\0';
  gX3ToastAt = millis();
  gX3Dirty = true;
}

static const char* x3KindName(uint8_t k) {
  switch (k) {
    case RELAY_KIND_BAND: return "B";
    case RELAY_KIND_WAND: return "W";
    case RELAY_KIND_PING: return "P";
    default: return "?";
  }
}
static const char* x3ProgName() {
  switch (gEngine.program) {
    case RELAY_PROG_KEEP_AWAKE: return "KEEP AWAKE";
    case RELAY_PROG_TX_LOOP: return "TX LOOP";
    case RELAY_PROG_WAND_LOOP: return "WAND LOOP";
    default: return "";
  }
}
static void x3ListRow(uint8_t row, bool sel, const char* text) {
  char buf[X3D_COLS + 1];
  snprintf(buf, sizeof(buf), "%c%s", sel ? '>' : ' ', text);
  x3dLine(row, buf, sel);
}
static void x3ScrollTo(int16_t sel, int16_t rows) {
  if (sel < gX3Top) gX3Top = sel;
  if (sel >= gX3Top + rows) gX3Top = (int16_t)(sel - rows + 1);
  if (gX3Top < 0) gX3Top = 0;
}
static void x3Title(const char* title) {
  x3dLine(0, title, true);
  char b[12];
  if (gX3Power.pct >= 0) snprintf(b, sizeof(b), "%s%d%%", x3Charging() ? "+" : "", gX3Power.pct);
  else snprintf(b, sizeof(b), "--");
  x3dRight(0, b, true);
}
static void x3Footer() {
  if (gX3Toast[0] && millis() - gX3ToastAt < 6000) {
    x3dLine(22, gX3Toast, true);
    return;
  }
  gX3Toast[0] = '\0';
  if (gEngine.sent == 0) { x3dLine(22, "SENT 0"); return; }
  char hex[2 * 29 + 1];
  const RelayStarted& st = gEngine.started;
  x3Hex(hex, st.bytes, st.len > 29 ? 29 : st.len);
  x3dLinef(22, false, "SENT %lu %s", (unsigned long)gEngine.sent, hex);
}

// ---- pages -----------------------------------------------------------------------------------------
static void x3DrawHome() {
  x3Title("MAGIC MAKER " MM_FW_VERSION);
  x3dLinef(1, false, "PHONE %s", gLinked > 0 ? "LINKED" : "NONE");
  x3dLinef(2, false, "PROGRAM %s", gEngine.program == RELAY_PROG_NONE ? "IDLE" : x3ProgName());
  if (gDb.state() == DB_READY) x3dLinef(3, false, "HUB %u PATTERNS", (unsigned)gX3LibN);
  else x3dLine(3, gDb.state() == DB_FAILED ? "HUB STORAGE FAILED" : "HUB LOADING");
  if (hubScanEnabled()) x3dLinef(4, false, "SCAN ON  NEW %lu", (unsigned long)hubScanLearned());
  else x3dLine(4, "SCAN OFF");
  for (uint8_t i = 0; i < X3_MENU_N; i++) x3ListRow((uint8_t)(6 + i), gX3HomeSel == i, X3_MENU[i]);
  x3dLine(20, "UP/DOWN MOVE  CONFIRM OPENS");
  x3dLine(21, "POWER: REDRAW  HOLD: OFF");
  x3Footer();
}

static void x3DrawLibrary() {
  char t[X3D_COLS + 1];
  snprintf(t, sizeof(t), "LIBRARY %u%s", (unsigned)gX3LibN, gX3LibBusy ? " ..." : "");
  x3Title(t);
  const int count = gX3LibN;
  if (gX3Sel >= count) gX3Sel = (int16_t)(count > 0 ? count - 1 : 0);
  x3ScrollTo(gX3Sel, X3_LIST_ROWS);
  for (uint8_t r = 0; r < X3_LIST_ROWS; r++) {
    const int16_t i = (int16_t)(gX3Top + r);
    if (i >= count) { x3dLine((uint8_t)(1 + r), r == 0 && count == 0 ? " NO PATTERNS YET" : ""); continue; }
    const X3Lib& e = gX3Lib[count - 1 - i];  // newest first
    char text[X3D_COLS + 1], name[40];
    if (e.label[0]) snprintf(name, sizeof(name), "%s", e.label);
    else x3Hex(name, e.pkt, e.len > 18 ? 18 : e.len);
    snprintf(text, sizeof(text), "%s %s", x3KindName(e.kind), name);
    x3ListRow((uint8_t)(1 + r), i == gX3Sel, text);
  }
  if (count > 0) {
    char hex[2 * 29 + 1];
    const X3Lib& e = gX3Lib[count - 1 - gX3Sel];
    x3Hex(hex, e.pkt, e.len);
    x3dLine(21, hex);
  } else {
    x3dLine(21, "");
  }
  x3Footer();
}

enum : uint8_t { PG_STOP = 0, PG_KEEP, PG_TX, PG_WAND, PG_INTERVAL, PG_PING, PG_VIBRATE, PG_N };
static void x3DrawPrograms() {
  x3Title("PROGRAMS");
  char b[X3D_COLS + 1];
  x3ListRow(1, gX3Sel == PG_STOP, "STOP ALL");
  snprintf(b, sizeof(b), "KEEP AWAKE      %s", gEngine.program == RELAY_PROG_KEEP_AWAKE ? "ON" : "OFF");
  x3ListRow(2, gX3Sel == PG_KEEP, b);
  snprintf(b, sizeof(b), "TX LOOP         %s", gEngine.program == RELAY_PROG_TX_LOOP ? "ON" : "OFF");
  x3ListRow(3, gX3Sel == PG_TX, b);
  snprintf(b, sizeof(b), "WAND LOOP       %s", gEngine.program == RELAY_PROG_WAND_LOOP ? "ON" : "OFF");
  x3ListRow(5, gX3Sel == PG_WAND, b);
  x3dLinef(4, false, "  %.26s", gEngine.txLoop.len ? (gEngine.txLoop.label[0] ? gEngine.txLoop.label : "(PACKET)") : "(NONE)");
  x3dLinef(6, false, "  %.26s", gEngine.wandLoop.len ? (gEngine.wandLoop.label[0] ? gEngine.wandLoop.label : "(PACKET)") : "(NONE)");
  snprintf(b, sizeof(b), "INTERVAL     <%lu MS>", (unsigned long)gX3.loopMs);
  x3ListRow(7, gX3Sel == PG_INTERVAL, b);
  x3ListRow(8, gX3Sel == PG_PING, "SEND WAKE PING");
  x3ListRow(9, gX3Sel == PG_VIBRATE, "SEND VIBRATE");
  for (uint8_t r = 10; r < 22; r++) x3dLine(r, "");
  x3Footer();
}

enum : uint8_t { SC_SCAN = 0, SC_LIST };
static void x3DrawScanner() {
  x3Title("SCANNER");
  char b[X3D_COLS + 1];
  snprintf(b, sizeof(b), "HUB SCANNER   %s", hubScanEnabled() ? (hubScanRunning() ? "ON" : "ON (PAUSED)") : "OFF");
  x3ListRow(1, gX3Sel == SC_SCAN, b);
  uint32_t heard = 0, show = 0, dropped = 0;
  hubScanCounts(&heard, &show, &dropped);
  x3dLinef(2, false, "HEARD %lu NEW %lu", (unsigned long)heard, (unsigned long)hubScanLearned());
  const int16_t listSel = (int16_t)(gX3Sel - SC_LIST);
  const uint8_t rows = 18;  // rows 3..20
  if (listSel >= 0) x3ScrollTo(listSel, rows); else gX3Top = 0;
  const uint32_t now = millis();
  for (uint8_t r = 0; r < rows; r++) {
    const int16_t i = (int16_t)(gX3Top + r);
    if (i >= gX3HeardN) { x3dLine((uint8_t)(3 + r), r == 0 && gX3HeardN == 0 ? " NOTHING HEARD YET" : ""); continue; }
    const X3Heard& h = gX3Heard[i];
    char hex[2 * 29 + 1];
    x3Hex(hex, h.bytes, h.len);
    const uint32_t age = (now - h.at) / 1000;
    snprintf(b, sizeof(b), "%s%4d %3lus %s", h.learned ? "N" : (h.show ? "S" : " "), h.rssi,
             (unsigned long)(age > 999 ? 999 : age), hex);
    x3ListRow((uint8_t)(3 + r), i == listSel, b);
  }
  x3dLine(21, "N: NEW TO THE HUB  S: SHOW");
  x3Footer();
}

static void x3DrawDevices() {
  x3Title("DEVICES");
  for (uint8_t r = 1; r < 22; r++) x3dLine(r, "");
  const HubStatus& s = gSyncSnap;
  if (gSyncSnapValid) {
    x3dLinef(1, false, "GROUP %s REC %lu/%lu", s.grouped ? "YES" : "NO", (unsigned long)s.records, (unsigned long)s.cap);
    x3dLinef(2, false, "SEQ %lu CLOCK %s", (unsigned long)s.lastSeq, s.clockKnown ? "SET" : "UNSET");
    x3dLinef(3, false, "FLASH %lu/%lu KB", (unsigned long)s.fsUsedKB, (unsigned long)s.fsTotalKB);
    for (uint8_t r = 0; r < 8; r++) {
      if (r >= s.nPhones) { if (r == 0) x3dLine(5, " NO PHONES SEEN"); continue; }
      const HubPhoneRow& p = s.phones[r];
      char batt[8] = "--";
      if (p.battPct >= 0) snprintf(batt, sizeof(batt), "%d%%", p.battPct);
      char seen[12] = "";
      if (p.agoS != 0xFFFFFFFFu) snprintf(seen, sizeof(seen), "%lus", (unsigned long)(p.agoS > 99999 ? 99999 : p.agoS));
      x3dLinef((uint8_t)(5 + r), false, " %-7s %-6s %4s %s",
               p.kind == KIND_ANDROID ? "ANDROID" : (p.kind == KIND_IOS ? "IPHONE" : "DEVICE"),
               p.conn != HUB_CONN_NONE ? "LINKED" : "", batt, seen);
    }
  }
  x3Footer();
}

enum : uint8_t { ST_SCAN = 0, ST_WAKE, ST_CMD, ST_STAR, ST_PWR, ST_IL, ST_LOOP, ST_OTA, ST_FULL, ST_OFF, ST_N };
static void x3SettingText(uint8_t i, char* b, size_t n) {
  // Named levels, weakest to strongest. The radio's BEACON_POWER[4] maps these to -12, -6, 0, +9 dBm.
  static const char* const PWR[4] = {"LOW", "MEDIUM", "HIGH", "EXTREME"};
  switch (i) {
    case ST_SCAN: snprintf(b, n, "HUB SCANNER    %s", hubScanEnabled() ? "ON" : "OFF"); break;
    case ST_WAKE: snprintf(b, n, "WAKE PING     <%u MS>", gEngine.set.wakeMs); break;
    case ST_CMD: snprintf(b, n, "CMD STREAM    <%u MS>", gEngine.set.cmdMs); break;
    case ST_STAR: snprintf(b, n, "WAND BURST    <%u MS>", gEngine.set.starMs); break;
    case ST_PWR: snprintf(b, n, "TX POWER      <%s>", PWR[gEngine.set.powerLevel & 3]); break;
    case ST_IL: snprintf(b, n, "INTERLEAVE     %s", gEngine.set.interleave ? "ON" : "OFF"); break;
    case ST_LOOP: snprintf(b, n, "LOOP          <%lu MS>", (unsigned long)gX3.loopMs); break;
    case ST_OTA:
      if (!gX3Boot.otaOk) snprintf(b, n, "BT UPDATE OFF (LAUNCHER)");
      else if (otaArmedNow(millis())) snprintf(b, n, "BT UPDATE      READY");
      else snprintf(b, n, "BT UPDATE      ALLOW 2 MIN");
      break;
    case ST_FULL: snprintf(b, n, "CLEAN SCREEN"); break;
    case ST_OFF: snprintf(b, n, gX3OffArmed ? "POWER OFF  PRESS AGAIN" : "POWER OFF"); break;
    default: b[0] = '\0';
  }
}
static void x3DrawSettings() {
  x3Title("SETTINGS");
  for (uint8_t r = 0; r < 21; r++) {
    if (r >= ST_N) { x3dLine((uint8_t)(1 + r), r == ST_N + 1 ? "LEFT/RIGHT CHANGE <VALUES>" : ""); continue; }
    char b[X3D_COLS + 1];
    x3SettingText(r, b, sizeof(b));
    x3ListRow((uint8_t)(1 + r), r == gX3Sel, b);
  }
  x3Footer();
}

static void x3DrawInfo() {
  x3Title("INFO");
  for (uint8_t r = 1; r < 22; r++) x3dLine(r, "");
  x3dLinef(1, false, "FIRMWARE %s %s", MM_FW_VERSION, MM_SYNC_BOARD);
  x3dLinef(2, false, "SCREEN %s %02X%02X%02X", gX3Ctl == X3C_UC8279 ? "UC8279" : "UC8253", gX3Ver[0], gX3Ver[1], gX3Ver[2]);
  x3dLinef(3, false, "REFRESHES %lu LAST %lu MS", (unsigned long)gX3Refreshes, (unsigned long)gX3LastMs);
  x3dLinef(4, false, "FLASH %lu MB IMAGE %lu MB", (unsigned long)(gX3Boot.flashDetected >> 20),
           (unsigned long)(gX3Boot.flashConfigured >> 20));
  const bool undone = esp_ota_get_last_invalid_partition() != nullptr;
  x3dLinef(5, false, "APP %s 0x%lX", gX3Boot.runPart, (unsigned long)gX3Boot.runAddr);
  x3dLine(6, gX3Boot.launcher ? "RUNNING UNDER LAUNCHER" : (x3PendingVerify() ? "NEW IMAGE" : (undone ? "UPDATE UNDONE" : "")));
  const uint8_t* a = NimBLEDevice::getAddress().getNative();
  x3dLinef(7, false, "BT %02X:%02X:%02X:%02X:%02X:%02X", a[5], a[4], a[3], a[2], a[1], a[0]);
  x3dLinef(8, false, "NAME %s", DEVICE_NAME);
  x3dLinef(9, false, "HEAP %lu KB MIN %lu KB", (unsigned long)(ESP.getFreeHeap() >> 10),
           (unsigned long)(ESP.getMinFreeHeap() >> 10));
  const uint32_t up = (uint32_t)(esp_timer_get_time() / 1000000LL);
  x3dLinef(10, false, "UP %luH %02luM", (unsigned long)(up / 3600), (unsigned long)(up / 60 % 60));
  if (gX3Power.gaugeOk) {
    x3dLinef(11, false, "BATT %d MV %d MA %d%%", gX3Power.mv, gX3Power.ma, gX3Power.pct);
    if (gX3Power.toEmptyMin >= 0) x3dLinef(12, false, "TIME LEFT %ldH %02ldM", (long)(gX3Power.toEmptyMin / 60), (long)(gX3Power.toEmptyMin % 60));
  } else {
    x3dLine(11, "BATTERY GAUGE NOT FOUND");
  }
  x3Footer();
}

enum : uint8_t { AC_SEND = 0, AC_LOOP, AC_KEEP, AC_N };
static void x3DrawAction() {
  x3Title(gX3ActLabel[0] ? gX3ActLabel : "PACKET");
  for (uint8_t r = 1; r < 22; r++) x3dLine(r, "");
  char hex[2 * 29 + 1];
  x3Hex(hex, gX3ActPkt, gX3ActLen);
  x3dLine(1, hex);
  if (strlen(hex) > X3D_COLS) x3dLine(2, hex + X3D_COLS);
  if (gX3ActLen >= 3) {
    char d[64];
    bandDescribe(gX3ActPkt, gX3ActLen, d, sizeof(d));
    for (char* p = d; *p; p++) *p = (char)toupper((unsigned char)*p);
    x3dLine(4, d);
    if (strlen(d) > X3D_COLS) x3dLine(5, d + X3D_COLS);
  }
  const uint8_t kind = relayPacketKind(gX3ActPkt, gX3ActLen);
  x3ListRow(7, gX3Sel == AC_SEND, "SEND NOW");
  char b[X3D_COLS + 1];
  snprintf(b, sizeof(b), "%s %lu MS", kind == RELAY_KIND_WAND ? "WAND LOOP" : "TX LOOP", (unsigned long)gX3.loopMs);
  x3ListRow(8, gX3Sel == AC_LOOP, b);
  if (gX3ActLen >= RELAY_KEEP_MIN) x3ListRow(9, gX3Sel == AC_KEEP, "KEEP AWAKE WITH THIS");
  x3Footer();
}

static void x3Draw() {
  x3dClear();
  switch (gX3Page) {
    case X3_LIBRARY: x3DrawLibrary(); break;
    case X3_PROGRAMS: x3DrawPrograms(); break;
    case X3_SCANNER: x3DrawScanner(); break;
    case X3_DEVICES: x3DrawDevices(); break;
    case X3_SETTINGS: x3DrawSettings(); break;
    case X3_INFO: x3DrawInfo(); break;
    case X3_ACTION: x3DrawAction(); break;
    default: x3DrawHome(); break;
  }
}

// ---- update screen ---------------------------------------------------------------------------------
enum : uint8_t { X3U_NONE = 0, X3U_RX, X3U_DONE, X3U_FAIL };
static uint8_t     gX3Upd = X3U_NONE;
static uint32_t    gX3UpdAt = 0, gX3UpdDrawAt = 0;
static const char* gX3UpdWhy = nullptr;
static bool        gX3UpdDrawWanted = false;

static void x3UpdRender() {
  uint32_t done = 0, total = 0;
  otaProgress(&done, &total);
  uint8_t pct = total ? (uint8_t)((uint64_t)(done > total ? total : done) * 100 / total) : 0;
  if (gX3Upd == X3U_RX && pct > 99) pct = 99;
  if (gX3Upd == X3U_DONE) pct = 100;
  x3dClear();
  x3Title("FIRMWARE UPDATE");
  x3dLine(2, "RECEIVING OVER BLUETOOTH");
  x3dLine(3, "EVERYTHING ELSE IS STOPPED");
  if (gX3Upd == X3U_DONE) x3dLine(6, "UPDATE CHECKED. RESTARTING");
  else if (gX3Upd == X3U_FAIL) { x3dLinef(6, false, "STOPPED: %s", gX3UpdWhy ? gX3UpdWhy : "UNKNOWN"); x3dLine(8, "THE X3 KEEPS ITS FIRMWARE"); }
  else {
    if (total) x3dLinef(6, false, "%u%%  %lu OF %lu KB", (unsigned)pct, (unsigned long)(done >> 10), (unsigned long)(total >> 10));
    else x3dLinef(6, false, "%lu KB", (unsigned long)(done >> 10));
    x3dLine(10, "KEEP THE X3 ON");
  }
  const int y = x3dRowY(8), w = X3D_W - 40;
  x3dRect(20, y, w, 4, true);
  x3dRect(20, y + 26, w, 4, true);
  x3dRect(20, y, 4, 30, true);
  x3dRect(20 + w - 4, y, 4, 30, true);
  x3dRect(26, y + 6, (w - 12) * pct / 100, 18, true);
}

// The sketch's updatePause(), once per update, on the loop task.
static void x3UpdPause() {
  gX3Upd = X3U_RX;
  gX3UpdAt = millis();
  gX3UpdWhy = nullptr;
  gX3OffArmed = false;
  gX3UpdDrawWanted = true;
}

// ---- actions ---------------------------------------------------------------------------------------
static void x3Go(uint8_t page) {
  gX3Page = page;
  gX3Sel = 0;
  gX3Top = 0;
  gX3OffArmed = false;
  gX3Dirty = true;
}
static void x3OpenAction(const uint8_t* p, uint8_t n, const char* label) {
  gX3Back = gX3Page;
  gX3BackSel = gX3Sel;
  gX3BackTop = gX3Top;
  gX3ActLen = n > 29 ? 29 : n;
  memcpy(gX3ActPkt, p, gX3ActLen);
  strncpy(gX3ActLabel, label ? label : "", sizeof(gX3ActLabel) - 1);
  gX3ActLabel[sizeof(gX3ActLabel) - 1] = '\0';
  gX3Page = X3_ACTION;
  gX3Sel = 0;
  gX3Dirty = true;
}
static void x3SetHubScan(bool on) {
  char j[64];
  snprintf(j, sizeof(j), "{\"action\":\"set_hub_scan\",\"enabled\":%s}", on ? "true" : "false");
  x3Command(j);
}

// LEFT / RIGHT on a setting with a value.
static bool x3SettingStep(uint8_t i, int d, uint32_t now) {
  char j[80];
  switch (i) {
    case ST_WAKE: {
      int v = (int)gEngine.set.wakeMs + d * 20;
      v = v < (int)RELAY_WAKE_MIN_MS ? RELAY_WAKE_MIN_MS : (v > (int)RELAY_WAKE_MAX_MS ? RELAY_WAKE_MAX_MS : v);
      gX3.wakeMs = (uint16_t)v;
      snprintf(j, sizeof(j), "{\"action\":\"set_wakeup_preamble\",\"ms\":%d}", v);
      x3Command(j);
      break;
    }
    case ST_CMD: {
      int v = (int)gEngine.set.cmdMs + d * 100;
      v = v < (int)RELAY_CMD_MIN_MS ? RELAY_CMD_MIN_MS : (v > (int)RELAY_CMD_MAX_MS ? RELAY_CMD_MAX_MS : v);
      gX3.cmdMs = (uint16_t)v;
      snprintf(j, sizeof(j), "{\"action\":\"set_command_burst\",\"ms\":%d}", v);
      x3Command(j);
      break;
    }
    case ST_STAR: {
      int v = (int)gEngine.set.starMs + d * 50;
      v = v < (int)RELAY_STAR_MIN_MS ? RELAY_STAR_MIN_MS : (v > (int)RELAY_STAR_MAX_MS ? RELAY_STAR_MAX_MS : v);
      gX3.starMs = (uint16_t)v;
      snprintf(j, sizeof(j), "{\"action\":\"set_starlight_burst\",\"ms\":%d}", v);
      x3Command(j);
      break;
    }
    case ST_PWR: {
      int v = (int)gEngine.set.powerLevel + d;
      v = v < 0 ? 0 : (v > 3 ? 3 : v);
      gX3.power = (uint8_t)v;
      snprintf(j, sizeof(j), "{\"action\":\"set_tx_power\",\"level\":%d}", v);
      x3Command(j);
      break;
    }
    case ST_LOOP: {
      long v = (long)gX3.loopMs + d * 250;
      v = v < (long)RELAY_LOOP_MIN_MS ? RELAY_LOOP_MIN_MS : (v > (long)RELAY_LOOP_MAX_MS ? RELAY_LOOP_MAX_MS : v);
      gX3.loopMs = (uint32_t)v;
      break;
    }
    default: return false;
  }
  x3SaveSoon(now);
  return true;
}

static void x3SettingPress(uint8_t i, uint32_t now) {
  char j[64];
  switch (i) {
    case ST_SCAN: x3SetHubScan(!hubScanEnabled()); return;
    case ST_IL:
      gX3.interleave = !gEngine.set.interleave;
      snprintf(j, sizeof(j), "{\"action\":\"set_tx_interleave\",\"enabled\":%s}", gX3.interleave ? "true" : "false");
      x3Command(j);
      x3SaveSoon(now);
      return;
    case ST_OTA:
      if (gX3Boot.otaOk) { otaArm(now); x3Toast("BT UPDATE ALLOWED 2 MIN"); }
      else x3Toast("UPDATE FROM THE SD CARD");
      return;
    case ST_FULL: gX3WantFull = true; return;
    case ST_OFF:
      if (gX3OffArmed && now - gX3OffArmedAt < 5000) gX3OffRequest = true;
      else { gX3OffArmed = true; gX3OffArmedAt = now; }
      return;
    default: return;
  }
}

static void x3Select(uint32_t now) {
  switch (gX3Page) {
    case X3_HOME: x3Go((uint8_t)(X3_LIBRARY + gX3HomeSel)); return;
    case X3_LIBRARY:
      if (gX3Sel < gX3LibN) {
        const X3Lib& e = gX3Lib[gX3LibN - 1 - gX3Sel];
        x3OpenAction(e.pkt, e.len, e.label);
      }
      break;
    case X3_PROGRAMS:
      switch (gX3Sel) {
        case PG_STOP:
          x3Command("{\"action\":\"keep_awake\",\"enabled\":false}");
          x3Command("{\"action\":\"set_tx_loop\",\"enabled\":false}");
          x3Command("{\"action\":\"set_starlight_loop\",\"enabled\":false}");
          x3Toast("STOPPED");
          break;
        case PG_KEEP:
          x3Command(gEngine.program == RELAY_PROG_KEEP_AWAKE ? "{\"action\":\"keep_awake\",\"enabled\":false}"
                                                              : "{\"action\":\"keep_awake\",\"enabled\":true}");
          break;
        case PG_TX:
          if (gEngine.program == RELAY_PROG_TX_LOOP) x3Command("{\"action\":\"set_tx_loop\",\"enabled\":false}");
          else if (gEngine.txLoop.len) x3Command("{\"action\":\"set_tx_loop\",\"enabled\":true}");
          else x3Toast("PICK A PATTERN FIRST");
          break;
        case PG_WAND:
          if (gEngine.program == RELAY_PROG_WAND_LOOP) x3Command("{\"action\":\"set_starlight_loop\",\"enabled\":false}");
          else if (gEngine.wandLoop.len) x3Command("{\"action\":\"set_starlight_loop\",\"enabled\":true}");
          else x3Toast("PICK A WAND PATTERN FIRST");
          break;
        case PG_PING: x3Command("{\"action\":\"interrogate\"}"); break;
        case PG_VIBRATE: x3Command("{\"action\":\"vibrate\"}"); break;
        default: break;
      }
      break;
    case X3_SCANNER:
      if (gX3Sel == SC_SCAN) x3SetHubScan(!hubScanEnabled());
      else {
        const int16_t i = (int16_t)(gX3Sel - SC_LIST);
        if (i >= 0 && i < gX3HeardN) x3OpenAction(gX3Heard[i].bytes, gX3Heard[i].len, "HEARD");
      }
      break;
    case X3_SETTINGS: x3SettingPress((uint8_t)gX3Sel, now); break;
    case X3_ACTION:
      if (gX3Sel == AC_SEND) { x3SendPacket(gX3ActPkt, gX3ActLen); if (!gX3LastErr) x3Toast("SENDING"); }
      else if (gX3Sel == AC_LOOP) { x3LoopPacket(gX3ActPkt, gX3ActLen, gX3ActLabel); if (!gX3LastErr) x3Toast("LOOP ON"); }
      else if (gX3Sel == AC_KEEP) {
        char hex[2 * 29 + 1], j[110];
        x3Hex(hex, gX3ActPkt, gX3ActLen);
        snprintf(j, sizeof(j), "{\"action\":\"keep_awake\",\"enabled\":true,\"hex\":\"%s\"}", hex);
        x3Command(j);
        if (!gX3LastErr) x3Toast("KEEP AWAKE ON");
      }
      if (gX3LastErr) x3Toast(gX3LastErr);
      break;
    default: break;
  }
  gX3Dirty = true;
}

static void x3BackKey() {
  if (gX3Page == X3_ACTION) {
    gX3Page = gX3Back;
    gX3Sel = gX3BackSel;
    gX3Top = gX3BackTop;
    gX3Dirty = true;
    return;
  }
  if (gX3Page != X3_HOME) x3Go(X3_HOME);
}

static int x3ItemCount() {
  switch (gX3Page) {
    case X3_HOME: return X3_MENU_N;
    case X3_LIBRARY: return gX3LibN;
    case X3_PROGRAMS: return PG_N;
    case X3_SCANNER: return SC_LIST + gX3HeardN;
    case X3_SETTINGS: return ST_N;
    case X3_ACTION: return gX3ActLen >= RELAY_KEEP_MIN ? AC_N : AC_N - 1;
    default: return 1;
  }
}
static void x3Move(int steps) {
  const int n = x3ItemCount();
  if (n <= 0) return;
  int16_t& sel = gX3Page == X3_HOME ? gX3HomeSel : gX3Sel;
  int v = sel + steps;
  sel = (int16_t)(v < 0 ? 0 : (v >= n ? n - 1 : v));
  gX3OffArmed = false;
  gX3Dirty = true;
}
// LEFT / RIGHT: a value on SETTINGS / PROGRAMS > INTERVAL, otherwise a page of the list.
static void x3Side(int d, uint32_t now) {
  if (gX3Page == X3_SETTINGS && x3SettingStep((uint8_t)gX3Sel, d, now)) { gX3Dirty = true; return; }
  if (gX3Page == X3_PROGRAMS && gX3Sel == PG_INTERVAL) { x3SettingStep(ST_LOOP, d, now); gX3Dirty = true; return; }
  x3Move(d * (gX3Page == X3_SCANNER ? 18 : X3_LIST_ROWS));
}

// ---- buttons ---------------------------------------------------------------------------------------
// ADC ladders (freeink-sdk InputManager): GPIO1 BACK / CONFIRM / LEFT / RIGHT, GPIO2 UP / DOWN.
enum : uint8_t { XB_NONE = 0, XB_BACK, XB_CONFIRM, XB_LEFT, XB_RIGHT, XB_UP, XB_DOWN };
static const uint8_t X3_BTN_ADC1 = 1, X3_BTN_ADC2 = 2, X3_BTN_POWER = 3;
static uint8_t  gX3BtnRaw = XB_NONE, gX3Btn = XB_NONE;
static uint32_t gX3BtnAt = 0, gX3BtnRepAt = 0, gX3PollAt = 0;
static bool     gX3PwrDown = false, gX3PwrArmed = false, gX3PwrHeldOff = false;
static uint32_t gX3PwrAt = 0;
static const uint32_t X3_POLL_MS = 30, X3_REPEAT_DELAY_MS = 500, X3_REPEAT_MS = 150, X3_OFF_HOLD_MS = 2000;

static uint8_t x3ReadButtons() {
  const int a = analogRead(X3_BTN_ADC1);
  if (a <= 750) return XB_RIGHT;
  if (a <= 2090) return XB_LEFT;
  if (a <= 3100) return XB_CONFIRM;
  if (a <= 3900) return XB_BACK;
  const int b = analogRead(X3_BTN_ADC2);
  if (b <= 1120) return XB_DOWN;
  if (b <= 3900) return XB_UP;
  return XB_NONE;
}

static void x3ButtonAct(uint8_t b, uint32_t now) {
  switch (b) {
    case XB_UP: x3Move(-1); break;
    case XB_DOWN: x3Move(1); break;
    case XB_LEFT: x3Side(-1, now); break;
    case XB_RIGHT: x3Side(1, now); break;
    case XB_CONFIRM: x3Select(now); break;
    case XB_BACK: x3BackKey(); break;
    default: break;
  }
}

// Returns true when POWER was held for the off.
static bool x3ButtonService(uint32_t now) {
  if (now - gX3PollAt < X3_POLL_MS) return false;
  gX3PollAt = now;
  const uint8_t raw = x3ReadButtons();
  if (raw == gX3BtnRaw && raw != gX3Btn) {  // the same reading twice in a row: a new state
    gX3Btn = raw;
    gX3BtnAt = now;
    gX3BtnRepAt = now + X3_REPEAT_DELAY_MS;
    if (raw != XB_NONE && gX3Upd == X3U_NONE) x3ButtonAct(raw, now);
  } else if (raw == gX3Btn && raw != XB_NONE && (raw == XB_UP || raw == XB_DOWN || raw == XB_LEFT || raw == XB_RIGHT) &&
             (int32_t)(now - gX3BtnRepAt) >= 0 && gX3Upd == X3U_NONE) {
    gX3BtnRepAt = now + X3_REPEAT_MS;
    x3ButtonAct(raw, now);
  }
  gX3BtnRaw = raw;

  // POWER: armed only once released after boot (the press that woke the X3 is not a command).
  const bool pwr = digitalRead(X3_BTN_POWER) == LOW;
  if (!pwr) gX3PwrArmed = true;
  if (!gX3PwrArmed || gX3Upd != X3U_NONE) { gX3PwrDown = pwr; return false; }
  if (pwr && !gX3PwrDown) { gX3PwrDown = true; gX3PwrAt = now; gX3PwrHeldOff = false; }
  else if (!pwr && gX3PwrDown) {
    gX3PwrDown = false;
    if (!gX3PwrHeldOff && now - gX3PwrAt >= 40) gX3WantFull = true;  // a press: a clean full redraw
  } else if (pwr && gX3PwrDown && !gX3PwrHeldOff && now - gX3PwrAt >= X3_OFF_HOLD_MS) {
    gX3PwrHeldOff = true;
    return true;
  }
  return false;
}

// ---- setup / loop ----------------------------------------------------------------------------------
static void x3Setup(RelaySettings& defaults, uint32_t& loopMs) {
  Serial.begin(115200);
  pinMode(X3_BTN_POWER, INPUT_PULLUP);
  analogSetAttenuation(ADC_11db);
  x3dBegin();
  Serial.printf("[x3] screen controller %s (%02X %02X %02X)\n", gX3Ctl == X3C_UC8279 ? "UC8279" : "UC8253",
                gX3Ver[0], gX3Ver[1], gX3Ver[2]);
  // The boot screen: started now, finished by loop() (the first refreshes after power-up are full).
  x3dClear();
  x3dBig(220, "MAGIC");
  x3dBig(300, "MAKER");
  x3dLine(13, "     FIRMWARE " MM_FW_VERSION);
  x3dLine(14, "       XTEINK X3");
  x3dLine(16, "     STARTING BLUETOOTH");
  x3dRefresh(X3M_FULL);
  gX3Dirty = true;  // HOME next
  x3dService(millis());
  Wire.begin(X3_I2C_SDA, X3_I2C_SCL, 400000);
  x3PowerBegin();
  x3LoadSettings(defaults, loopMs);
  x3ReadBootInfo();
  x3LibAlloc();
  gX3PwrArmed = digitalRead(X3_BTN_POWER) == HIGH;
}

// loop(): input, the library list, the screen. Returns true when the board should turn off.
static bool x3Loop(uint32_t now) {
  x3dService(now);
  if (!gX3ValidDone && now >= X3_VALID_MS) x3MarkValid();
  if (gX3Upd != X3U_NONE) {  // a firmware update: only its screen runs
    if (gX3Upd == X3U_RX) {
      if (otaFinished()) { gX3Upd = X3U_DONE; gX3UpdAt = now; gX3UpdDrawWanted = true; }
      else if (!otaBusy()) { gX3Upd = X3U_FAIL; gX3UpdWhy = otaStopText(); gX3UpdAt = now; gX3UpdDrawWanted = true; }
    }
    if (gX3Upd == X3U_FAIL && now - gX3UpdAt >= 6000 && !x3dBusy()) {
      gX3Upd = X3U_NONE;
      gX3Dirty = true;
      gX3WantFull = true;
      return false;
    }
    if (!x3dBusy() && (gX3UpdDrawWanted || now - gX3UpdDrawAt >= 5000)) {
      gX3UpdDrawWanted = false;
      gX3UpdDrawAt = now;
      x3UpdRender();
      x3dRefresh(X3M_FAST);
    }
    x3ButtonService(now);  // keeps the debounce state; no actions while updating
    return false;
  }

  if (x3ButtonService(now)) gX3OffRequest = true;

  if (gX3OffArmed && now - gX3OffArmedAt >= 5000) { gX3OffArmed = false; gX3Dirty = true; }
  if (gX3SaveAt && (int32_t)(now - gX3SaveAt) >= 0) { gX3SaveAt = 0; x3SaveSettings(); }
  x3LibService();
  x3PowerPoll(now);

  if (gX3LibChanged) { gX3LibChanged = false; if (gX3Page == X3_HOME || gX3Page == X3_LIBRARY) gX3Soft = true; }
  if (gX3HeardChanged) { gX3HeardChanged = false; if (gX3Page == X3_HOME || gX3Page == X3_SCANNER) gX3Soft = true; }
  if (gX3Toast[0] && now - gX3ToastAt >= 6000) gX3Soft = true;  // the footer goes back
  if ((gX3Page == X3_HOME || gX3Page == X3_SCANNER || gX3Page == X3_INFO) && now - gX3DrawAt >= X3_IDLE_REDRAW_MS) gX3Soft = true;

  if (gX3OffRequest) return true;

  // A refresh: never while one runs, never while a timed send is on air.
  if (!x3dBusy() && !gEngine.timedJob()) {
    const bool soft = gX3Soft && now - gX3DrawAt >= X3_SOFT_MS;
    if (gX3Dirty || gX3WantFull || soft) {
      gX3Dirty = false;
      gX3Soft = false;
      gX3DrawAt = now;
      x3Draw();
      uint8_t mode = X3M_FAST;
      if (gX3WantFull) { mode = X3M_FULL; gX3FastN = 0; }
      else if (++gX3FastN >= X3_HALF_EVERY) { mode = X3M_HALF; gX3FastN = 0; }
      gX3WantFull = false;
      x3dRefresh(mode);
      x3dService(now);
    }
  }
  return false;
}

// loop()'s sleep.
static uint32_t x3NextMs(uint32_t now) {
  uint32_t d = X3_POLL_MS;  // the button poll (the ladders have no interrupt)
  const uint32_t disp = x3dNextMs(now);
  if (disp < d) d = disp;
  if (gX3Upd != X3U_NONE) return d;
  const uint32_t pw = x3PowerNextMs(now);
  if (pw < d) d = pw;
  if (gX3LibBusy || (gX3Lib && gDb.state() == DB_READY && gDb.lastSeq() != gX3LibSeq)) d = 0;
  if (!gX3ValidDone) { const uint32_t left = now >= X3_VALID_MS ? 0 : X3_VALID_MS - now; if (left < d) d = left; }
  return d;
}

// Power-off / restart: settings, the update kept.
static void x3BeforeOff() {
  x3MarkValid();
  if (gX3SaveAt) { gX3SaveAt = 0; x3SaveSettings(); }
}

// The X3's off: an "off" screen, the panel asleep, the SD card unpowered, deep sleep until POWER.
[[noreturn]] static void x3DeepSleep() {
  x3BeforeOff();
  x3dFinish();
  x3dClear();
  x3dBig(220, "MAGIC");
  x3dBig(300, "MAKER");
  x3dLine(13, "          OFF");
  x3dLine(15, "  PRESS POWER TO START");
  x3dRefresh(X3M_FULL);
  x3dFinish();
  x3dDeepSleep();
  digitalWrite(X3_SD_PWR, LOW);
  pinMode(X3_SD_CS, INPUT);
  // Wait for POWER to be let go, or it wakes the X3 at once.
  const uint32_t start = millis();
  while (digitalRead(X3_BTN_POWER) == LOW && millis() - start < 5000) delay(10);
  delay(50);
  pinMode(X3_BTN_POWER, INPUT_PULLUP);
  esp_sleep_disable_wakeup_source(ESP_SLEEP_WAKEUP_ALL);
  esp_deep_sleep_enable_gpio_wakeup(1ULL << X3_BTN_POWER, ESP_GPIO_WAKEUP_GPIO_LOW);
  esp_deep_sleep_start();
  for (;;) {}
}

#endif  // MM_X3
