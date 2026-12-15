// tpager_sdbak.h - the pager's library, settings and Imagine patterns on the SD card (MM_TPAGER).
//
// Files in /magicmaker on the card:
//   library.mmlib   the whole hub library: "MMLIB 1", then one line per current record:
//                   <syncFrom, 16 hex> <record body, hex> (the body as the hub stores it, tombstones
//                   included, so a restore gives back labels, versions and deletions).
//   settings.txt    the pager's settings, favourites and the hub scanner switch, key=value.
//   imagine.csv     every effect IMAGINE made: uptime_ms,wall_ms,label,hex,ms (appended).
//   backups/        the previous library.mmlib / settings.txt, moved here (renamed, never deleted)
//                   the first time each start replaces them: library-NNNNN.mmlib, settings-NNNNN.txt.
// The library file is rewritten a while after the library last changed; settings.txt after a
// setting or a favourite changes. Neither writes while a timed job is on air (shared SPI bus).
// Restore: a start with no pager settings in NVS (a fresh flash) reads settings.txt into NVS before
// the settings load; a start whose library is empty loads library.mmlib into the hub. SETTINGS can
// also save the library now or load it from the card at any time (a load merges: newer wins).
#pragma once

#include "tpager_sd.h"

#if MM_TPAGER

static const char* SDB_DIR      = "/magicmaker";
static const char* SDB_BAK_DIR  = "/magicmaker/backups";
static const char* SDB_LIB      = "/magicmaker/library.mmlib";
static const char* SDB_LIB_TMP  = "/magicmaker/library.tmp";
static const char* SDB_SET      = "/magicmaker/settings.txt";
static const char* SDB_SET_TMP  = "/magicmaker/settings.tmp";
static const char* SDB_IMAGINE  = "/magicmaker/imagine.csv";
static const uint32_t SDB_LIB_QUIET_MS = 20000;  // the library unchanged this long, then it is written
static const uint32_t SDB_RETRY_MS     = 30000;  // no card / a failed write: try again after this

// ---- settings (NVS "mmpager", and "mm"/"hubScan") --------------------------------------------------
enum : uint8_t { SDB_U8 = 1, SDB_U16, SDB_U32 };
struct SdbKey { const char* key; uint8_t type; };
static const SdbKey SDB_KEYS[] = {
    {"bl", SDB_U8},    {"tmo", SDB_U16}, {"kbbl", SDB_U8}, {"flip", SDB_U8},  {"rev", SDB_U8},
    {"vibe", SDB_U8},  {"sd", SDB_U8},   {"wake", SDB_U16}, {"cmd", SDB_U16}, {"star", SDB_U16},
    {"pwr", SDB_U8},   {"il", SDB_U8},   {"loop", SDB_U32}, {"theme", SDB_U8},
    {"ctr", SDB_U8},   {"ovs", SDB_U8},  {"ovf", SDB_U8},  {"prv", SDB_U8},   {"psld", SDB_U8},
    {"fx", SDB_U8},    {"aup", SDB_U8},  {"srs", SDB_U8},
    {"txc", SDB_U8},   {"txcs", SDB_U8}, {"aota", SDB_U8}};
static const uint8_t SDB_KEY_N = sizeof(SDB_KEYS) / sizeof(SDB_KEYS[0]);

static bool     gSdbSetDirty = false;
static bool     gSdbSetFailed = false;  // the last write failed (or found no card): wait SDB_RETRY_MS
static uint32_t gSdbSetTriedAt = 0;
static bool     gSdbChecked = false;    // the card was looked at for missing files this start
static bool     gSdbSetMoved = false, gSdbLibMoved = false;  // this start's backup made
static char     gSdbSetNote[24] = "";

static void sdbHex(char* out, const uint8_t* p, size_t n) {
  static const char* H = "0123456789ABCDEF";
  for (size_t i = 0; i < n; i++) {
    out[2 * i] = H[p[i] >> 4];
    out[2 * i + 1] = H[p[i] & 15];
  }
  out[2 * n] = '\0';
}
static int sdbNib(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  return -1;
}
// Hex text (up to the first non-hex) into out; returns the byte count, -1 when odd / too long.
static int sdbUnhex(const char* s, uint8_t* out, size_t cap) {
  size_t n = 0;
  while (sdbNib(s[0]) >= 0) {
    if (sdbNib(s[1]) < 0 || n >= cap) return -1;
    out[n++] = (uint8_t)(sdbNib(s[0]) << 4 | sdbNib(s[1]));
    s += 2;
  }
  return (int)n;
}

// The card's /magicmaker and /magicmaker/backups (mounted through the scan log's mount).
static bool sdbReady(uint32_t now) {
  if (!sdlMount(now)) return false;
  if (!SD.exists(SDB_DIR)) SD.mkdir(SDB_DIR);
  if (!SD.exists(SDB_BAK_DIR)) SD.mkdir(SDB_BAK_DIR);
  return true;
}

// Puts the new file in place: the old one goes to backups/ the first time this start (moved, never
// deleted), after that it is replaced.
static bool sdbSwap(const char* tmp, const char* path, const char* bakName, const char* ext, bool* moved) {
  if (SD.exists(path)) {
    if (!*moved) {
      // backups/<name>-<card start>.<ext>; a name already there (the start counter begins again
      // after a full erase) gets -a .. -z, then the uptime: no backup is ever overwritten.
      char bak[72];
      snprintf(bak, sizeof(bak), "%s/%s-%05lu.%s", SDB_BAK_DIR, bakName, (unsigned long)(gSdlBoot % 100000), ext);
      for (uint8_t k = 0; SD.exists(bak) && k < 27; k++) {
        if (k < 26)
          snprintf(bak, sizeof(bak), "%s/%s-%05lu-%c.%s", SDB_BAK_DIR, bakName, (unsigned long)(gSdlBoot % 100000),
                   (char)('a' + k), ext);
        else
          snprintf(bak, sizeof(bak), "%s/%s-%05lu-%lu.%s", SDB_BAK_DIR, bakName, (unsigned long)(gSdlBoot % 100000),
                   (unsigned long)millis(), ext);
      }
      if (SD.exists(bak) || !SD.rename(path, bak)) return false;
      *moved = true;
    } else if (!SD.remove(path)) {
      return false;
    }
  }
  return SD.rename(tmp, path);
}

static void sdbWriteSettings(uint32_t now) {
  gSdbSetTriedAt = now;
  gSdbSetFailed = true;
  if (!sdbReady(now)) { snprintf(gSdbSetNote, sizeof(gSdbSetNote), "NO CARD"); return; }
  Preferences p;
  if (!p.begin("mmpager", true)) return;
  File f = SD.open(SDB_SET_TMP, FILE_WRITE);
  if (!f) { p.end(); gSdlMounted = false; SD.end(); snprintf(gSdbSetNote, sizeof(gSdbSetNote), "WRITE FAILED"); return; }
  f.print("# Magic Maker pager settings " MM_FW_VERSION "\n");
  for (uint8_t i = 0; i < SDB_KEY_N; i++) {
    const SdbKey& k = SDB_KEYS[i];
    if (!p.isKey(k.key)) continue;
    uint32_t v = k.type == SDB_U8 ? p.getUChar(k.key, 0) : (k.type == SDB_U16 ? p.getUShort(k.key, 0) : p.getUInt(k.key, 0));
    f.printf("%s=%lu\n", k.key, (unsigned long)v);
  }
  char key[3] = {'f', 'a', 0};
  for (uint8_t i = 0; i < 26; i++) {
    key[1] = (char)('a' + i);
    if (!p.isKey(key)) continue;
    uint8_t b[29];
    const size_t n = p.getBytes(key, b, sizeof(b));
    if (n < 3 || n > 29) continue;
    char hex[59];
    sdbHex(hex, b, n);
    f.printf("%s=%s\n", key, hex);
  }
  p.end();
  Preferences m;
  if (m.begin(HS_NVS_NAMESPACE, true)) {
    if (m.isKey(HS_NVS_KEY)) f.printf("hubScan=%u\n", (unsigned)m.getUChar(HS_NVS_KEY, 0));
    m.end();
  }
  f.close();
  if (sdbSwap(SDB_SET_TMP, SDB_SET, "settings", "txt", &gSdbSetMoved)) {
    gSdbSetDirty = false;
    gSdbSetFailed = false;
    snprintf(gSdbSetNote, sizeof(gSdbSetNote), "SAVED");
  } else {
    snprintf(gSdbSetNote, sizeof(gSdbSetNote), "WRITE FAILED");
  }
}

// A fresh start (no pager settings in NVS): settings.txt from the card into NVS, before they load.
// Returns true when something was restored.
static bool sdbRestoreSettings(Preferences& p) {
  if (!sdbReady(millis()) || !SD.exists(SDB_SET)) return false;
  File f = SD.open(SDB_SET, FILE_READ);
  if (!f) return false;
  bool any = false;
  char line[96];
  while (f.available()) {
    const size_t n = f.readBytesUntil('\n', line, sizeof(line) - 1);
    line[n] = '\0';
    if (n && line[n - 1] == '\r') line[n - 1] = '\0';
    char* eq = strchr(line, '=');
    if (line[0] == '#' || !eq) continue;
    *eq = '\0';
    const char* key = line;
    const char* val = eq + 1;
    if (strcmp(key, "hubScan") == 0) {
      Preferences m;
      if (m.begin(HS_NVS_NAMESPACE, false)) { m.putUChar(HS_NVS_KEY, atoi(val) ? 1 : 0); m.end(); any = true; }
      continue;
    }
    if (key[0] == 'f' && key[1] >= 'a' && key[1] <= 'z' && key[2] == '\0') {
      uint8_t b[29];
      const int bn = sdbUnhex(val, b, sizeof(b));
      if (bn >= 3) { p.putBytes(key, b, (size_t)bn); any = true; }
      continue;
    }
    for (uint8_t i = 0; i < SDB_KEY_N; i++) {
      const SdbKey& k = SDB_KEYS[i];
      if (strcmp(key, k.key) != 0) continue;
      const unsigned long v = strtoul(val, nullptr, 10);
      if (k.type == SDB_U8) p.putUChar(k.key, (uint8_t)v);
      else if (k.type == SDB_U16) p.putUShort(k.key, (uint16_t)v);
      else p.putUInt(k.key, (uint32_t)v);
      any = true;
      break;
    }
  }
  f.close();
  return any;
}

// Start (before the settings load): on the first start after a full erase (no "sdRest" mark in
// NVS), the card's settings.txt goes into NVS. The mark is set once the card was read, or once a
// setting is saved here, so a later start never puts old card settings over newer ones.
static bool gSdbRestored = false;
static void sdbStartRestore() {
  Preferences p;
  if (!p.begin("mmpager", false)) return;
  const bool done = p.isKey("sdRest");
  p.end();
  if (done || !sdbReady(millis())) return;
  if (!p.begin("mmpager", false)) return;
  gSdbRestored = sdbRestoreSettings(p);
  p.putUChar("sdRest", 1);
  p.end();
}

// ---- Imagine patterns (appended, a few lines kept until the bus is free) ---------------------------
static const uint8_t SDB_IM_PENDING = 12;
static char    gSdbIm[SDB_IM_PENDING][112];
static uint8_t gSdbImN = 0;
static uint32_t gSdbImLost = 0, gSdbImSaved = 0;

static void sdbImagineNote(uint32_t now, int64_t wall, const char* label, const uint8_t* p, uint8_t n, uint32_t ms) {
  if (gSdbImN >= SDB_IM_PENDING) { gSdbImLost++; return; }
  char hex[59];
  sdbHex(hex, p, n > 29 ? 29 : n);
  char lab[41];
  uint8_t j = 0;
  for (const char* c = label; *c && j < sizeof(lab) - 1; c++) lab[j++] = (*c == ',' || *c == '"') ? ' ' : *c;
  lab[j] = '\0';
  char wallTxt[24] = "";
  if (wall >= 0) snprintf(wallTxt, sizeof(wallTxt), "%lld", (long long)wall);
  snprintf(gSdbIm[gSdbImN++], sizeof(gSdbIm[0]), "%lu,%s,%s,%s,%lu\n", (unsigned long)now, wallTxt, lab, hex,
           (unsigned long)ms);
}
static void sdbImagineFlush(uint32_t now) {
  if (gSdbImN == 0 || !sdbReady(now)) return;
  File f = SD.open(SDB_IMAGINE, FILE_APPEND);
  if (!f) { gSdlMounted = false; SD.end(); return; }
  if (f.size() == 0) f.print("uptime_ms,wall_ms,label,hex,ms\n");
  for (uint8_t i = 0; i < gSdbImN; i++) f.print(gSdbIm[i]);
  f.close();
  gSdbImSaved += gSdbImN;
  gSdbImN = 0;
}

// ---- the library file -----------------------------------------------------------------------------
enum : uint8_t { SDB_IDLE = 0, SDB_SAVING, SDB_LOADING };
static uint8_t    gSdbLibOp = SDB_IDLE;
static File       gSdbLibFile;
static FeedCursor gSdbCur;
static uint32_t   gSdbLibSeq = 0;        // lastSeq the card's file matches (0: not written this start)
static uint32_t   gSdbLibSeqAt = 0;      // when lastSeq last changed
static uint32_t   gSdbLibSeen = 0;       // the lastSeq last looked at
static uint32_t   gSdbSaveUntil = 0;     // the running save covers up to this seq
static uint32_t   gSdbLibTriedAt = 0;
static bool       gSdbLibTried = false;
static bool       gSdbSaveNow = false;   // SETTINGS asked for a save
static bool       gSdbLoadNow = false;   // SETTINGS asked for a load
static bool       gSdbAutoDone = false;  // the empty-library restore was looked at this start
static uint32_t   gSdbRecs = 0, gSdbLoaded = 0, gSdbSkipped = 0;
static char       gSdbLibNote[24] = "";
static char       gSdbLine[16 + 1 + 2 * BODY_MAX + 4];
static uint32_t   gSdbLinePos = 0;       // where the line being loaded starts (a BUSY retries it)

static bool sdbSaving() { return gSdbLibOp == SDB_SAVING; }
static bool sdbLoading() { return gSdbLibOp == SDB_LOADING; }

static void sdbLibStop(const char* note) {
  if (gSdbLibFile) gSdbLibFile.close();
  gSdbLibOp = SDB_IDLE;
  if (note) snprintf(gSdbLibNote, sizeof(gSdbLibNote), "%s", note);
}

static bool sdbSaveStart(uint32_t now) {
  gSdbLibTried = true;
  gSdbLibTriedAt = now;
  if (!sdbReady(now)) { snprintf(gSdbLibNote, sizeof(gSdbLibNote), "NO CARD"); return false; }
  gSdbLibFile = SD.open(SDB_LIB_TMP, FILE_WRITE);
  if (!gSdbLibFile) { gSdlMounted = false; SD.end(); snprintf(gSdbLibNote, sizeof(gSdbLibNote), "WRITE FAILED"); return false; }
  gSdbLibFile.print("MMLIB 1\n");
  gSdbSaveUntil = gDb.lastSeq();
  gDb.feedBegin(&gSdbCur, 0, gSdbSaveUntil);
  gSdbRecs = 0;
  gSdbLibOp = SDB_SAVING;
  return true;
}

static void sdbSaveStep(uint32_t now) {
  FeedBudget bud = {32, 8000};
  for (;;) {
    DbEntry e;
    const uint8_t st = gDb.feedNext(&gSdbCur, &bud, &e);
    if (st == DB_FEED_ENTRY) {
      char* w = gSdbLine;
      const Id8 from = e.hasSyncFrom ? e.syncFrom : zeroId8();
      sdbHex(w, from.b, 8);
      w[16] = ' ';
      const uint16_t n = e.bodyLen > BODY_MAX ? BODY_MAX : e.bodyLen;
      sdbHex(w + 17, e.body, n);
      const size_t len = 17 + 2 * (size_t)n;
      w[len] = '\n';
      if (gSdbLibFile.write((const uint8_t*)w, len + 1) != len + 1) {
        gSdlMounted = false;
        sdbLibStop("WRITE FAILED");
        SD.end();
        return;
      }
      gSdbRecs++;
      continue;
    }
    if (st == DB_FEED_YIELD) return;
    // The end (or the DB changed state): put the file in place.
    gSdbLibFile.close();
    gSdbLibOp = SDB_IDLE;
    if (st == DB_FEED_END && sdbSwap(SDB_LIB_TMP, SDB_LIB, "library", "mmlib", &gSdbLibMoved)) {
      gSdbLibSeq = gSdbSaveUntil;
      Preferences p;
      if (p.begin("mmpager", false)) { p.putUInt("sdLibSeq", gSdbLibSeq); p.end(); }
      snprintf(gSdbLibNote, sizeof(gSdbLibNote), "SAVED %lu", (unsigned long)gSdbRecs);
    } else {
      snprintf(gSdbLibNote, sizeof(gSdbLibNote), "WRITE FAILED");
    }
    (void)now;
    return;
  }
}

static bool sdbLoadStart(uint32_t now) {
  gSdbLibTried = true;
  gSdbLibTriedAt = now;
  if (!sdbReady(now)) { snprintf(gSdbLibNote, sizeof(gSdbLibNote), "NO CARD"); return false; }
  if (!SD.exists(SDB_LIB)) { snprintf(gSdbLibNote, sizeof(gSdbLibNote), "NO LIBRARY FILE"); return false; }
  gSdbLibFile = SD.open(SDB_LIB, FILE_READ);
  if (!gSdbLibFile) { snprintf(gSdbLibNote, sizeof(gSdbLibNote), "READ FAILED"); return false; }
  const size_t n = gSdbLibFile.readBytesUntil('\n', gSdbLine, sizeof(gSdbLine) - 1);
  gSdbLine[n] = '\0';
  if (strncmp(gSdbLine, "MMLIB 1", 7) != 0) { sdbLibStop("NOT A LIBRARY FILE"); return false; }
  gSdbLoaded = 0;
  gSdbSkipped = 0;
  gSdbLibOp = SDB_LOADING;
  snprintf(gSdbLibNote, sizeof(gSdbLibNote), "LOADING");
  return true;
}

static void sdbLoadStep(uint32_t now) {
  for (uint8_t k = 0; k < 24; k++) {
    if (!gSdbLibFile.available()) {
      const uint32_t loaded = gSdbLoaded;
      sdbLibStop(nullptr);
      snprintf(gSdbLibNote, sizeof(gSdbLibNote), "LOADED %lu", (unsigned long)loaded);
      gSdbLibSeq = 0;  // written again later (the merged library)
      return;
    }
    gSdbLinePos = gSdbLibFile.position();
    const size_t n = gSdbLibFile.readBytesUntil('\n', gSdbLine, sizeof(gSdbLine) - 1);
    gSdbLine[n] = '\0';
    if (n < 17 + 2 || gSdbLine[16] != ' ') { gSdbSkipped++; continue; }
    uint8_t from[8];
    if (sdbUnhex(gSdbLine, from, sizeof(from)) != 8) { gSdbSkipped++; continue; }
    static uint8_t body[BODY_MAX];
    const int bn = sdbUnhex(gSdbLine + 17, body, sizeof(body));
    if (bn <= 0) { gSdbSkipped++; continue; }
    int64_t wall = 0;
    const bool known = gClock.wallMs(now, &wall);
    const DbAccept a = gDb.accept(body, (size_t)bn, makeId8(from), known, wall, true, now);
    if (a.result == DBR_BUSY || a.result == DBR_NOT_READY) {
      gSdbLibFile.seek(gSdbLinePos);  // this line again on a later pass
      return;
    }
    if (a.result == DBR_ACCEPT) gSdbLoaded++;
    else gSdbSkipped++;  // already there (same or newer), or refused
  }
}

static bool sdbSetDue(uint32_t now) {
  return gSdbSetDirty && (!gSdbSetFailed || now - gSdbSetTriedAt >= SDB_RETRY_MS);
}

// Start: the library seq the card's file was written at (no rewrite when nothing changed).
static void sdbBegin() {
  Preferences p;
  if (p.begin("mmpager", true)) { gSdbLibSeq = p.getUInt("sdLibSeq", 0); p.end(); }
}

// Loop: settings, Imagine lines and the library file, never while a timed job is on air.
static void sdbService(uint32_t now, bool onAir, bool safe) {
  if (safe || onAir) return;
  if (!gSdbChecked && sdbReady(now)) {  // the first time the card is there: write what it lacks
    gSdbChecked = true;
    if (!SD.exists(SDB_SET)) gSdbSetDirty = true;
    if (!SD.exists(SDB_LIB)) gSdbLibSeq = 0;
  }
  if (gSdbImN) sdbImagineFlush(now);
  if (sdbSetDue(now)) sdbWriteSettings(now);
  if (gDb.state() != DB_READY) return;
  const uint32_t last = gDb.lastSeq();
  if (last != gSdbLibSeen) { gSdbLibSeen = last; gSdbLibSeqAt = now; }
  if (gSdbLibOp == SDB_SAVING) { sdbSaveStep(now); return; }
  if (gSdbLibOp == SDB_LOADING) { sdbLoadStep(now); return; }
  if (!gSdbAutoDone) {  // an empty library at start (a full erase): the card's file, if there is one
    if (!gSdbChecked) return;  // no card yet: looked at once it is there
    gSdbAutoDone = true;
    if (last == 0 && sdbLoadStart(now)) return;
    gSdbLibTried = false;
  }
  if (gSdbLoadNow) { gSdbLoadNow = false; sdbLoadStart(now); return; }
  if (gSdbSaveNow) { gSdbSaveNow = false; sdbSaveStart(now); return; }
  const bool retryOk = !gSdbLibTried || now - gSdbLibTriedAt >= SDB_RETRY_MS;
  if (gSdbChecked && last != 0 && last != gSdbLibSeq && now - gSdbLibSeqAt >= SDB_LIB_QUIET_MS && retryOk)
    sdbSaveStart(now);
}

// How long the loop may sleep before sdbService has work (0: now).
static uint32_t sdbNextMs(uint32_t now) {
  if (gSdbLibOp != SDB_IDLE || gSdbImN || gSdbSaveNow || gSdbLoadNow) return 0;
  uint32_t d = 0xFFFFFFFFu;
  auto upto = [&](uint32_t since, uint32_t wait) {
    const uint32_t r = since >= wait ? 0 : wait - since;
    if (r < d) d = r;
  };
  if (!gSdbChecked) upto(now - gSdlTriedAt, SDL_RETRY_MS);  // the card is looked for again
  if (gSdbSetDirty) upto(now - gSdbSetTriedAt, gSdbSetFailed ? SDB_RETRY_MS : 0);
  if (gDb.state() == DB_READY) {
    const uint32_t last = gDb.lastSeq();
    if (last != gSdbLibSeen || (gSdbChecked && !gSdbAutoDone)) return 0;
    if (gSdbChecked && last != 0 && last != gSdbLibSeq) {
      const uint32_t q = now - gSdbLibSeqAt, t = now - gSdbLibTriedAt;
      uint32_t r = q >= SDB_LIB_QUIET_MS ? 0 : SDB_LIB_QUIET_MS - q;
      if (gSdbLibTried && t < SDB_RETRY_MS && SDB_RETRY_MS - t > r) r = SDB_RETRY_MS - t;
      if (r < d) d = r;
    }
  }
  return d;
}

// Power-off / restart: the Imagine lines and settings now; a library save in progress is dropped
// (library.tmp; the card keeps the last whole file).
static void sdbBeforeOff(uint32_t now) {
  if (gSdbLibOp != SDB_IDLE) sdbLibStop(nullptr);
  if (gSdbImN) sdbImagineFlush(now);
  if (gSdbSetDirty) sdbWriteSettings(now);
}

#endif  // MM_TPAGER
