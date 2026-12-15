// T-LoRa Pager (2.9): saved Wi-Fi networks, the automatic update check, the update cache on the SD
// card and its install prompt. Included by tpager_app.h (loop task only).
//
// Networks: up to NET_MAX, in NVS "mmwifi" (n, s0.., p0..), newest first. They are never written
// to the SD card's settings backup (that file is plain text).
// The check: with AUTO UPDATES on, 60 s after boot and then every 6 h (30 min after a failed try),
// or CHECK FOR UPDATE at once. The pager joins the first saved network that answers (15 s each),
// sets its clock (SNTP), reads the release list this firmware is published with
//   https://raw.githubusercontent.com/Coral-coder/Magicmaker-mobile/main/web/flasher/firmware.json
// (only that file and the app image it names, from the same place; the server's certificate is
// checked against the roots in tpager_roots.h) and, for a newer version, downloads the pager's app
// image to /magicmaker/updates/tpager-<version>.tmp, checks its size and MD5 against the list,
// renames it to .bin and writes tpager-<version>.md5 ("<md5> <size>"). Wi-Fi then goes off again.
// Nothing on the card is ever deleted here.
// The prompt: a cached update newer than the running firmware (found at boot or just downloaded)
// opens UPDATE READY the next time the home screen is up. ENTER installs it from the card (the
// update screen; Update checks the MD5, the image and this board's marker, then the pager restarts
// into it, kept only once it reaches loop()). Under Launcher the prompt names the file instead.
// The check, the download and the install wait while a timed job is on air, during another
// update, while the upload access point (WIFI UPDATE) is open, and in a safe start.
#pragma once

#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <MD5Builder.h>
#include <time.h>
#include <sys/time.h>
#include "tpager_roots.h"

static void tpGo(uint8_t page);  // below

static const char* const NET_JSON_URL =
    "https://raw.githubusercontent.com/Coral-coder/Magicmaker-mobile/main/web/flasher/firmware.json";
static const char* const NET_BIN_BASE = "https://raw.githubusercontent.com/Coral-coder/Magicmaker-mobile/main/web/flasher/";
static const char* const NET_DIR = "/magicmaker/updates";
static const uint8_t  NET_MAX = 6;
static const uint32_t NET_FIRST_MS = 60000, NET_EVERY_MS = 6UL * 3600000UL, NET_RETRY_MS = 30UL * 60000UL;
static const uint32_t NET_JOIN_MS = 15000, NET_TIME_MS = 8000, NET_STALL_MS = 20000;

struct NetSaved { char ssid[33]; char pass[65]; };
static NetSaved gNet[NET_MAX];
static uint8_t  gNetN = 0;

enum : uint8_t { NET_IDLE = 0, NET_JOIN, NET_TIME, NET_CHECK, NET_DL };
static uint8_t  gNetState = NET_IDLE;
static uint8_t  gNetTry = 0;           // the saved network being joined
static uint32_t gNetAt = 0;            // the current step's start / last data
static uint32_t gNetNextAt = NET_FIRST_MS;
static bool     gNetManual = false;    // CHECK FOR UPDATE asked
static char     gNetNote[48] = "";     // the last result, for SETTINGS and WIFI NETWORKS
static char     gNetTlsErr[40] = "";   // mbedTLS reason from the last failed handshake, if any

// The newest version on offer (from the list) and the one cached on the card.
struct NetUpd { char ver[12]; char md5[33]; uint32_t size; char path[48]; };
static NetUpd   gNetGet;               // being downloaded
static NetUpd   gNetAsk;               // cached, newer than this firmware
static bool     gNetHaveAsk = false;
static bool     gNetAskPending = false; // open UPDATE READY at the next chance
static bool     gNetScanned = false;    // the card was looked at for a cached update

static WiFiClientSecure* gNetCli = nullptr;
static HTTPClient*       gNetHttp = nullptr;
static File              gNetFile;
static MD5Builder        gNetMd5;
static uint32_t          gNetGot = 0;
static int16_t           gNetScanN = -2;  // the network list: -2 not open, -1 looking, >= 0 found

// The SD install (the update screen runs it: tpUpdService()).
static File        gNetInstF;
static uint32_t    gNetInstDone = 0, gNetInstTotal = 0;
static uint8_t     gNetInstRes = 0;    // 0 running, 1 checked (restarting), 2 failed
static const char* gNetInstErr = nullptr;

// ---- saved networks ------------------------------------------------------------------------------
static void netLoad() {
  Preferences p;
  gNetN = 0;
  if (!p.begin("mmwifi", true)) return;
  const uint8_t n = p.getUChar("n", 0);
  for (uint8_t i = 0; i < n && i < NET_MAX; i++) {
    char k[4];
    snprintf(k, sizeof(k), "s%u", i);
    p.getString(k, gNet[gNetN].ssid, sizeof(gNet[0].ssid));
    snprintf(k, sizeof(k), "p%u", i);
    p.getString(k, gNet[gNetN].pass, sizeof(gNet[0].pass));
    if (gNet[gNetN].ssid[0]) gNetN++;
  }
  p.end();
}

static void netSave() {
  Preferences p;
  if (!p.begin("mmwifi", false)) return;
  p.clear();
  p.putUChar("n", gNetN);
  for (uint8_t i = 0; i < gNetN; i++) {
    char k[4];
    snprintf(k, sizeof(k), "s%u", i);
    p.putString(k, gNet[i].ssid);
    snprintf(k, sizeof(k), "p%u", i);
    p.putString(k, gNet[i].pass);
  }
  p.end();
}

// Newest first; the same name replaces its old entry; a full list drops its oldest.
static void netAdd(const char* ssid, const char* pass) {
  NetSaved e;
  memset(&e, 0, sizeof(e));
  strncpy(e.ssid, ssid, sizeof(e.ssid) - 1);
  strncpy(e.pass, pass, sizeof(e.pass) - 1);
  uint8_t n = 0;
  NetSaved keep[NET_MAX];
  keep[n++] = e;
  for (uint8_t i = 0; i < gNetN && n < NET_MAX; i++)
    if (strcmp(gNet[i].ssid, e.ssid) != 0) keep[n++] = gNet[i];
  memcpy(gNet, keep, sizeof(NetSaved) * n);
  gNetN = n;
  netSave();
}

static void netForget(uint8_t i) {
  if (i >= gNetN) return;
  for (uint8_t j = i; j + 1 < gNetN; j++) gNet[j] = gNet[j + 1];
  gNetN--;
  netSave();
}

// ---- versions and the card -----------------------------------------------------------------------
// "2.10" > "2.9": numbers compared part by part. 1 a newer, 0 same, -1 older.
static int netVerCmp(const char* a, const char* b) {
  while (*a || *b) {
    const long x = strtol(a, (char**)&a, 10), y = strtol(b, (char**)&b, 10);
    if (x != y) return x > y ? 1 : -1;
    if (*a == '.') a++;
    if (*b == '.') b++;
    if (!isdigit((unsigned char)*a) && !isdigit((unsigned char)*b)) break;
  }
  return 0;
}

static void netPaths(const char* ver, char* bin, char* md5, char* tmp) {
  if (bin) snprintf(bin, 48, "%s/tpager-%s.bin", NET_DIR, ver);
  if (md5) snprintf(md5, 48, "%s/tpager-%s.md5", NET_DIR, ver);
  if (tmp) snprintf(tmp, 48, "%s/tpager-%s.tmp", NET_DIR, ver);
}

// A cached update: the .bin with its .md5 sidecar ("<md5> <size>") and the same size on the card.
static bool netCached(const char* ver, NetUpd* out) {
  char bin[48], side[48];
  netPaths(ver, bin, side, nullptr);
  if (!SD.exists(bin) || !SD.exists(side)) return false;
  File s = SD.open(side, FILE_READ);
  if (!s) return false;
  char buf[64] = {0};
  s.readBytes(buf, sizeof(buf) - 1);
  s.close();
  NetUpd u;
  memset(&u, 0, sizeof(u));
  strncpy(u.ver, ver, sizeof(u.ver) - 1);
  if (sscanf(buf, "%32s %lu", u.md5, (unsigned long*)&u.size) != 2 || strlen(u.md5) != 32) return false;
  File f = SD.open(bin, FILE_READ);
  if (!f) return false;
  const uint32_t sz = (uint32_t)f.size();
  f.close();
  if (sz != u.size) return false;
  strncpy(u.path, bin, sizeof(u.path) - 1);
  if (out) *out = u;
  return true;
}

static void netOffer(const NetUpd& u) {
  if (netVerCmp(u.ver, MM_FW_VERSION) <= 0) return;
  if (gNetHaveAsk && netVerCmp(u.ver, gNetAsk.ver) <= 0) return;
  gNetAsk = u;
  gNetHaveAsk = true;
  gNetAskPending = true;
}

// Boot: the newest cached update on the card that is newer than this firmware.
static void netScanCard() {
  File d = SD.open(NET_DIR);
  if (!d) return;
  for (File f = d.openNextFile(); f; f = d.openNextFile()) {
    const char* full = f.name();
    const char* nm = strrchr(full, '/');
    nm = nm ? nm + 1 : full;
    const size_t L = strlen(nm);
    if (!f.isDirectory() && strncmp(nm, "tpager-", 7) == 0 && L > 11 && strcmp(nm + L - 4, ".bin") == 0) {
      char ver[12] = {0};
      const size_t vl = L - 11;
      if (vl < sizeof(ver)) {
        memcpy(ver, nm + 7, vl);
        f.close();
        NetUpd u;
        if (netCached(ver, &u)) netOffer(u);
        continue;
      }
    }
    f.close();
  }
  d.close();
}

// ---- the check -----------------------------------------------------------------------------------
static void netNote(const char* s) {
  strncpy(gNetNote, s, sizeof(gNetNote) - 1);
  gNetNote[sizeof(gNetNote) - 1] = '\0';
  gTpDirty = true;
}

static void netStop(uint32_t now, bool ok) {
  if (gNetFile) gNetFile.close();
  if (gNetHttp) { gNetHttp->end(); delete gNetHttp; gNetHttp = nullptr; }
  if (gNetCli) { delete gNetCli; gNetCli = nullptr; }
  if (gNetState != NET_IDLE) {
    WiFi.disconnect(true);
    WiFi.mode(WIFI_OFF);
  }
  gNetState = NET_IDLE;
  gNetManual = false;
  gNetNextAt = now + (ok ? NET_EVERY_MS : NET_RETRY_MS);
  if (gNetNextAt == 0) gNetNextAt = 1;
}

static bool netBlocked() {
  return gTpSafe || tpWifiOn() || updateBusy() || gEngine.timedJob() || gNetScanN != -2;
}

static void netCheckNow(uint32_t now) {
  if (gTpSafe) { tpToast("SAFE START: WIFI OFF"); return; }
  if (!gNetN) { tpToast("ADD A WIFI NETWORK FIRST"); return; }
  if (tpWifiOn()) { tpToast("WIFI UPDATE IS OPEN"); return; }
  if (gNetState != NET_IDLE) { tpToast("ALREADY CHECKING"); return; }
  gNetManual = true;
  gNetNextAt = now;
  tpToast("CHECKING FOR AN UPDATE");
}

// A value after "key": in s (from p on): a quoted string or a number. Returns its end or nullptr.
static const char* netJsonVal(const char* s, const char* key, char* out, size_t cap) {
  char k[24];
  snprintf(k, sizeof(k), "\"%s\"", key);
  const char* p = strstr(s, k);
  if (!p) return nullptr;
  p = strchr(p + strlen(k), ':');
  if (!p) return nullptr;
  p++;
  while (*p == ' ' || *p == '\n' || *p == '\r' || *p == '\t') p++;
  size_t n = 0;
  if (*p == '"') {
    p++;
    while (*p && *p != '"' && n + 1 < cap) out[n++] = *p++;
  } else {
    while (*p && (isdigit((unsigned char)*p)) && n + 1 < cap) out[n++] = *p++;
  }
  out[n] = '\0';
  return n ? p : nullptr;
}

// The list: version, and the pager's app image (name, size, md5). false: not readable.
static bool netParse(const String& js, NetUpd* u, char* app, size_t appCap) {
  memset(u, 0, sizeof(*u));
  const char* s = js.c_str();
  if (!netJsonVal(s, "version", u->ver, sizeof(u->ver))) return false;
  const char* t = strstr(s, "\"tpager\"");
  if (!t) return false;
  const char* end = strchr(t, '}');
  if (!end) return false;
  String block(t);
  block = block.substring(0, (unsigned)(end - t));
  char size[16];
  if (!netJsonVal(block.c_str(), "app", app, appCap)) return false;
  if (!netJsonVal(block.c_str(), "size", size, sizeof(size))) return false;
  if (!netJsonVal(block.c_str(), "md5", u->md5, sizeof(u->md5)) || strlen(u->md5) != 32) return false;
  u->size = (uint32_t)strtoul(size, nullptr, 10);
  // Only a plain file name in the same folder.
  for (const char* c = app; *c; c++)
    if (!(isalnum((unsigned char)*c) || *c == '-' || *c == '_' || *c == '.')) return false;
  return u->size > 0x10000 && strstr(app, "..") == nullptr;
}

// >0: the HTTP status. 0: begin() failed. <0: an HTTPClient connect/TLS error (for example the
// clock is not set, so the certificate reads as not yet valid: the read needs a synced clock).
// A short, human reason for an HTTPClient error code (<=0), for the on-screen note.
static const char* netErrText(int code) {
  switch (code) {
    case 0:   return "cannot start";      // begin() failed
    case -1:  return "cannot connect";    // connect/TLS handshake refused
    case -4:  return "not connected";
    case -5:  return "connection lost";
    case -7:  return "no server";
    case -8:  return "low memory";
    case -11: return "read timeout";
    default:  return "connect error";
  }
}

static int netHttpGet(const char* url) {
  if (!gNetCli) {
    gNetCli = new WiFiClientSecure();
    gNetCli->setCACert(TP_NET_ROOTS);
    gNetCli->setTimeout(20);  // a cold TLS handshake on a weak/hotspot link can take longer than 10s
  }
  if (!gNetHttp) gNetHttp = new HTTPClient();
  gNetHttp->setTimeout(20000);
  gNetHttp->setReuse(false);
  gNetHttp->setFollowRedirects(HTTPC_STRICT_FOLLOW_REDIRECTS);  // a direct 200 today; follow if that changes
  if (!gNetHttp->begin(*gNetCli, url)) return 0;
  const int code = gNetHttp->GET();
  if (code <= 0) {
    // Capture the real TLS reason (e.g. "certificate is not valid yet" = unset clock, or a CA
    // mismatch) before tearing the client down, then rebuild fresh so a retry gets a clean handshake.
    gNetTlsErr[0] = '\0';
    if (gNetCli) gNetCli->lastError(gNetTlsErr, sizeof(gNetTlsErr));
    gNetHttp->end(); delete gNetHttp; gNetHttp = nullptr;
    delete gNetCli; gNetCli = nullptr;
  }
  return code;
}

// Some Wi-Fi networks block NTP (UDP 123), so SNTP never answers and the clock stays near 1970. The
// TLS check then rejects GitHub's certificate as not yet valid and the release never reads. As a
// fallback, take the wall clock from GitHub's HTTP Date header (port 80: the redirect to HTTPS
// still carries Date), which gets through where NTP does not. The header is only read, never
// followed.
static time_t netTimegm(const struct tm* t) {
  static const int md[] = {0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334};
  const int y = t->tm_year + 1900;
  long days = (long)(y - 1970) * 365 + (y - 1969) / 4 - (y - 1901) / 100 + (y - 1601) / 400;
  days += md[t->tm_mon] + (t->tm_mday - 1);
  if (t->tm_mon >= 2 && ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0)) days++;
  return (time_t)days * 86400 + (time_t)t->tm_hour * 3600 + t->tm_min * 60 + t->tm_sec;
}

// Parses an RFC 7231 IMF-fixdate: "Tue, 15 Dec 2026 00:35:43 GMT".
static bool netHttpDate(const char* s, struct tm* out) {
  const char* c = strchr(s, ' ');  // skip the weekday and its comma
  if (!c) return false;
  c++;
  char mon[4] = {0};
  int d = 0, y = 0, hh = 0, mm = 0, ss = 0;
  if (sscanf(c, "%d %3s %d %d:%d:%d", &d, mon, &y, &hh, &mm, &ss) != 6) return false;
  const char* M = "JanFebMarAprMayJunJulAugSepOctNovDec";
  const char* p = strstr(M, mon);
  if (!p) return false;
  memset(out, 0, sizeof(*out));
  out->tm_mday = d;
  out->tm_mon = (int)((p - M) / 3);
  out->tm_year = y - 1900;
  out->tm_hour = hh;
  out->tm_min = mm;
  out->tm_sec = ss;
  return y >= 2024 && d >= 1 && d <= 31;
}

static bool netClockFromHttp() {
  WiFiClient cli;  // plain HTTP; only the Date header is used, so no certificate
  HTTPClient http;
  http.setTimeout(6000);
  http.setReuse(false);
  http.setFollowRedirects(HTTPC_DISABLE_FOLLOW_REDIRECTS);  // keep the 301; its Date header is what we want
  if (!http.begin(cli, "http://raw.githubusercontent.com/")) return false;
  const char* want[] = {"Date"};
  http.collectHeaders(want, 1);
  const int code = http.GET();
  if (code <= 0) { http.end(); return false; }
  const String date = http.header("Date");
  http.end();
  struct tm tmv;
  if (date.length() < 20 || !netHttpDate(date.c_str(), &tmv)) return false;
  const time_t t = netTimegm(&tmv);
  if (t < 1700000000) return false;
  struct timeval tv;
  tv.tv_sec = t;
  tv.tv_usec = 0;
  settimeofday(&tv, nullptr);
  return true;
}

static void netCheck(uint32_t now) {
  netNote("READING THE RELEASE");
  // The certificate's validity dates are checked against the clock, so make sure it is set first
  // (SNTP may have been blocked). Without a clock the handshake fails and the release never reads.
  if (time(nullptr) <= 1700000000) netClockFromHttp();
  int code = netHttpGet(NET_JSON_URL);
  if (code <= 0) {  // one clean retry: a cold handshake often fails the first time on a weak link
    delay(400);
    code = netHttpGet(NET_JSON_URL);
  }
  if (code != 200) {
    char b[48];
    if (code > 0) snprintf(b, sizeof(b), "RELEASE HTTP %d", code);
    else if (gNetTlsErr[0]) snprintf(b, sizeof(b), "READ FAIL: %s", gNetTlsErr);
    else snprintf(b, sizeof(b), "READ FAIL: %s", netErrText(code));
    netNote(b);
    netStop(now, false);
    return;
  }
  const String js = gNetHttp->getString();
  gNetHttp->end();
  char app[48];
  NetUpd u;
  if (!netParse(js, &u, app, sizeof(app))) { netNote("RELEASE NOT UNDERSTOOD"); netStop(now, false); return; }
  if (netVerCmp(u.ver, MM_FW_VERSION) <= 0) {
    char b[24];
    snprintf(b, sizeof(b), "UP TO DATE %s", MM_FW_VERSION);
    netNote(b);
    netStop(now, true);
    return;
  }
  if (!sdlMount(now)) { netNote("NEW: NO SD CARD"); netStop(now, false); return; }
  if (!SD.exists(NET_DIR)) SD.mkdir(NET_DIR);
  NetUpd have;
  if (netCached(u.ver, &have) && strcasecmp(have.md5, u.md5) == 0) {
    netOffer(have);
    char b[24];
    snprintf(b, sizeof(b), "%s ON SD", u.ver);
    netNote(b);
    netStop(now, true);
    return;
  }
  char url[160], tmp[48];
  snprintf(url, sizeof(url), "%s%s", NET_BIN_BASE, app);
  netPaths(u.ver, nullptr, nullptr, tmp);
  int dcode = netHttpGet(url);
  if (dcode <= 0) { delay(400); dcode = netHttpGet(url); }  // same one clean retry as the release read
  if (dcode != 200) {
    char b[48];
    if (dcode > 0) snprintf(b, sizeof(b), "DOWNLOAD HTTP %d", dcode);
    else if (gNetTlsErr[0]) snprintf(b, sizeof(b), "DOWNLOAD FAIL: %s", gNetTlsErr);
    else snprintf(b, sizeof(b), "DOWNLOAD FAIL: %s", netErrText(dcode));
    netNote(b);
    netStop(now, false);
    return;
  }
  gNetFile = SD.open(tmp, FILE_WRITE);
  if (!gNetFile) { netNote("SD WRITE FAILED"); netStop(now, false); return; }
  gNetGet = u;
  gNetGot = 0;
  gNetMd5.begin();
  gNetState = NET_DL;
  gNetAt = now;
  char b[24];
  snprintf(b, sizeof(b), "GETTING %s", u.ver);
  netNote(b);
}

static void netFinish(uint32_t now) {
  gNetFile.close();
  gNetMd5.calculate();
  const String got = gNetMd5.toString();
  if (gNetGot != gNetGet.size || strcasecmp(got.c_str(), gNetGet.md5) != 0) {
    netNote("DOWNLOAD DID NOT MATCH");
    netStop(now, false);
    return;
  }
  char bin[48], side[48], tmp[48];
  netPaths(gNetGet.ver, bin, side, tmp);
  if (SD.exists(bin)) {  // an earlier file under the same name that did not check out: kept aside
    char old[64];
    snprintf(old, sizeof(old), "%s/tpager-%s-%lu.old", NET_DIR, gNetGet.ver, (unsigned long)millis());
    SD.rename(bin, old);
  }
  if (!SD.rename(tmp, bin)) { netNote("SD RENAME FAILED"); netStop(now, false); return; }
  File s = SD.open(side, FILE_WRITE);
  if (s) { s.printf("%s %lu\n", gNetGet.md5, (unsigned long)gNetGet.size); s.close(); }
  NetUpd u = gNetGet;
  strncpy(u.path, bin, sizeof(u.path) - 1);
  netOffer(u);
  char b[24];
  snprintf(b, sizeof(b), "%s READY ON SD", u.ver);
  netNote(b);
  netStop(now, true);
}

static void netDownloadStep(uint32_t now) {
  WiFiClient* st = gNetHttp ? gNetHttp->getStreamPtr() : nullptr;
  if (!st) { netNote("DOWNLOAD STOPPED"); netStop(now, false); return; }
  static uint8_t buf[4096];
  for (uint8_t round = 0; round < 8 && gNetGot < gNetGet.size; round++) {
    const int av = st->available();
    if (av <= 0) break;
    const size_t want = gNetGet.size - gNetGot;
    const int n = st->read(buf, (size_t)av < sizeof(buf) ? (size_t)av : sizeof(buf));
    if (n <= 0) break;
    const size_t take = (size_t)n < want ? (size_t)n : want;
    if (gNetFile.write(buf, take) != take) { netNote("SD WRITE FAILED"); netStop(now, false); return; }
    gNetMd5.add(buf, take);
    gNetGot += (uint32_t)take;
    gNetAt = now;
  }
  if (gNetGot >= gNetGet.size) { netFinish(now); return; }
  if (!st->connected() && st->available() <= 0) { netNote("DOWNLOAD CUT OFF"); netStop(now, false); return; }
  if (now - gNetAt >= NET_STALL_MS) { netNote("DOWNLOAD STALLED"); netStop(now, false); }
}

// loop(): the check's steps (each short; the release read blocks up to ~10 s on a bad link).
static void netService(uint32_t now) {
  if (!gNetScanned && !gTpSafe && now > 5000) {
    gNetScanned = true;
    if (sdlMount(now)) netScanCard();
  }
  if (gNetAskPending && gTpLit && gTpPage == TP_HOME && !gTpEditing) {
    gNetAskPending = false;
    tpGo(TP_UPDASK);
  }
  if (gNetState == NET_IDLE) {
    if (!gNetN || (!gTp.autoUpd && !gNetManual)) return;
    if ((int32_t)(now - gNetNextAt) < 0) return;
    if (netBlocked()) { if (gNetManual) { netNote("BUSY, TRY AGAIN"); gNetManual = false; } return; }
    WiFi.mode(WIFI_STA);
    gNetTry = 0;
    WiFi.begin(gNet[0].ssid, gNet[0].pass);
    gNetState = NET_JOIN;
    gNetAt = now;
    char b[24];
    snprintf(b, sizeof(b), "JOINING %.15s", gNet[0].ssid);
    netNote(b);
    return;
  }
  if (updateBusy() || gEngine.timedJob() || tpWifiOn()) {  // stand back: retried later
    netNote("PAUSED, RETRY LATER");
    netStop(now, false);
    return;
  }
  switch (gNetState) {
    case NET_JOIN:
      if (WiFi.status() == WL_CONNECTED) {
        configTime(0, 0, "pool.ntp.org", "time.google.com");
        gNetState = NET_TIME;
        gNetAt = now;
        netNote("SETTING THE CLOCK");
      } else if (now - gNetAt >= NET_JOIN_MS) {
        WiFi.disconnect(false);
        if (++gNetTry >= gNetN) { netNote("NO NETWORK JOINED"); netStop(now, false); return; }
        WiFi.begin(gNet[gNetTry].ssid, gNet[gNetTry].pass);
        gNetAt = now;
        char b[24];
        snprintf(b, sizeof(b), "JOINING %.15s", gNet[gNetTry].ssid);
        netNote(b);
      }
      break;
    case NET_TIME:
      if (time(nullptr) > 1700000000) {
        netCheck(now);
      } else if (now - gNetAt >= NET_TIME_MS) {
        // SNTP did not answer (some networks block UDP 123): set the clock from an HTTP Date header
        // so the certificate check has a time. Without a clock the read fails as RELEASE NOT READ.
        if (netClockFromHttp()) netCheck(now);
        else { netNote("CLOCK NOT SET"); netStop(now, false); }
      }
      break;
    case NET_DL: netDownloadStep(now); break;
    default: netStop(now, false); break;
  }
}

static uint32_t netNextMs(uint32_t now) {
  if (gNetState == NET_DL) return 0;
  if (gNetState != NET_IDLE) return 100;
  if (gNetAskPending) return 500;
  if (!gNetScanned) return now > 5000 ? 0 : 5000 - now;
  if (!gNetN || (!gTp.autoUpd && !gNetManual)) return 0xFFFFFFFFu;
  const int32_t d = (int32_t)(gNetNextAt - now);
  return d > 0 ? (uint32_t)d : 0;
}

// ---- install from the card -----------------------------------------------------------------------
static bool netInstallBegin() {
  if (!gNetHaveAsk) return false;
  if (!gTpBoot.otaOk) { tpToast("INSTALL IT FROM LAUNCHER"); return false; }
  if (updateBusy() || gEngine.timedJob()) { tpToast("BUSY, TRY AGAIN"); return false; }
  if (gNetState != NET_IDLE) netStop(millis(), false);
  if (tpWifiOn()) tpWifiStop();
  if (!sdlMount(millis())) { tpToast("NO SD CARD"); return false; }
  gNetInstF = SD.open(gNetAsk.path, FILE_READ);
  if (!gNetInstF) { tpToast("UPDATE FILE NOT FOUND"); return false; }
  if (!Update.begin(gNetAsk.size, U_FLASH)) { gNetInstF.close(); tpToast("NO UPDATE SLOT"); return false; }
  Update.setMD5(gNetAsk.md5);
  gNetInstDone = 0;
  gNetInstTotal = gNetAsk.size;
  gNetInstRes = 0;
  gNetInstErr = nullptr;
  gTpWifiTag = false;  // the pager's marker is looked for in what is written (shared with the upload)
  gTpWifiCarryN = 0;
  gTpSdInstall = true;  // updateBusy(): loop() pauses everything and the update screen goes up
  return true;
}

static void netInstallFail(const char* why) {
  if (Update.isRunning()) Update.abort();
  if (gNetInstF) gNetInstF.close();
  gNetInstErr = why;
  gNetInstRes = 2;
  gTpSdInstall = false;
}

// The update screen's loop: up to 32 KB a call.
static void netInstallStep(uint32_t now) {
  if (!gTpSdInstall || gNetInstRes != 0) return;
  static uint8_t buf[4096];
  for (uint8_t k = 0; k < 8 && gNetInstDone < gNetInstTotal; k++) {
    const int n = gNetInstF.read(buf, sizeof(buf));
    if (n <= 0) { netInstallFail("SD READ FAILED"); return; }
    if (gNetInstDone == 0 && (n < 0x24 || buf[0] != 0xE9)) { netInstallFail("NOT A FIRMWARE IMAGE"); return; }
    if (Update.write(buf, (size_t)n) != (size_t)n) { netInstallFail("WRITE FAILED"); return; }
    tpWifiScanTag(buf, (size_t)n);
    gNetInstDone += (uint32_t)n;
  }
  if (gNetInstDone < gNetInstTotal) return;
  gNetInstF.close();
  if (!gTpWifiTag) { netInstallFail("NOT A PAGER IMAGE"); return; }
  if (!Update.end(true)) { netInstallFail("IMAGE CHECK FAILED"); return; }
  gNetInstRes = 1;
  gOtaRebootAt = now + 1500;
  if (gOtaRebootAt == 0) gOtaRebootAt = 1;
}

// ---- pages: WIFI NETWORKS, the network scan, typing, UPDATE READY ----------------------------------
enum : uint8_t { NW_ADD = 0, NW_CHECK, NW_LIST };
static int8_t gNetForgetArm = -1;

static void tpDrawNets() {
  tpTitle("WIFI NETWORKS");
  const int16_t n = (int16_t)(NW_LIST + gNetN);
  if (gTpSel >= n) gTpSel = (int16_t)(n - 1);
  tpScrollTo(gTpSel, 8);
  for (uint8_t r = 0; r < 8; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    const uint8_t row = (uint8_t)(1 + r);
    if (i >= n) { tpdLine(row, i == NW_LIST && !gNetN ? " NO NETWORKS SAVED" : "", TPC_DIM); continue; }
    char b[TPD_COLS + 1];
    if (i == NW_ADD) snprintf(b, sizeof(b), "ADD A NETWORK");
    else if (i == NW_CHECK) snprintf(b, sizeof(b), "CHECK FOR UPDATE NOW");
    else if (gNetForgetArm == i - NW_LIST) snprintf(b, sizeof(b), "%.24s  PRESS TO FORGET", gNet[i - NW_LIST].ssid);
    else snprintf(b, sizeof(b), "%.32s", gNet[i - NW_LIST].ssid);
    tpListRow(row, i == gTpSel, b);
  }
  tpdLinef(9, TPC_DIM, "%s %s", gNetState != NET_IDLE ? "WIFI ON " : "", gNetNote);
  tpFooter();
}

static void netScanStart() {
  if (gNetState != NET_IDLE) netStop(millis(), false);
  WiFi.mode(WIFI_STA);
  WiFi.disconnect(false);
  WiFi.scanDelete();
  gNetScanN = WiFi.scanNetworks(true) == WIFI_SCAN_RUNNING ? -1 : -2;
}
static void netScanEnd() {
  WiFi.scanDelete();
  if (gNetState == NET_IDLE) WiFi.mode(WIFI_OFF);
  gNetScanN = -2;
}

static void tpDrawNetScan() {
  tpTitle(gNetScanN == -1 ? "PICK A NETWORK (LOOKING)" : "PICK A NETWORK");
  if (gNetScanN == -1) {
    const int16_t r = WiFi.scanComplete();
    if (r >= 0) gNetScanN = r > 30 ? 30 : r;
    else if (r == WIFI_SCAN_FAILED) gNetScanN = 0;
  }
  const int16_t found = gNetScanN > 0 ? gNetScanN : 0;
  const int16_t n = (int16_t)(1 + found);
  if (gTpSel >= n) gTpSel = (int16_t)(n - 1);
  tpScrollTo(gTpSel, 9);
  for (uint8_t r = 0; r < 9; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    const uint8_t row = (uint8_t)(1 + r);
    if (i >= n) { tpdLine(row, ""); continue; }
    char b[TPD_COLS + 1];
    if (i == 0) snprintf(b, sizeof(b), "TYPE A NAME");
    else {
      const int k = i - 1;
      snprintf(b, sizeof(b), "%-26.26s %4d %s", WiFi.SSID(k).c_str(), (int)WiFi.RSSI(k),
               WiFi.encryptionType(k) == WIFI_AUTH_OPEN ? "OPEN" : "LOCK");
    }
    tpListRow(row, i == gTpSel, b);
  }
  if (gNetScanN == 0) tpdLine(2, " NOTHING FOUND", TPC_DIM);
  tpFooter();
}

// Typing: a name, then its password. CAPS (the key right of M) and ALT (left of Z) toggle; ALT twice
// gives the second symbol set; backspace deletes; ENTER or the wheel press finishes.
static const char TP_SYM1[3][10] = {{'1', '2', '3', '4', '5', '6', '7', '8', '9', '0'},
                                    {'*', '/', '+', '-', '=', ':', '\'', '"', '@', 0},
                                    {0, '_', '$', ';', '?', '!', ',', '.', 0, 0}};
static const char TP_SYM2[3][10] = {{'#', '%', '^', '&', '(', ')', '[', ']', '{', '}'},
                                    {'~', '`', '<', '>', '\\', '|', 0, 0, 0, 0},
                                    {0, 0, 0, 0, 0, 0, 0, 0, 0, 0}};
static const uint8_t TP_KEY_ALT = 20, TP_KEY_CAPS = 28;
static char    gNetTxt[65] = "";
static char    gNetTxtSsid[33] = "";
static uint8_t gNetTxtStep = 0;   // 0 the name, 1 the password
static bool    gNetCaps = false;
static uint8_t gNetSym = 0;       // 0 letters, 1 / 2 symbol sets

static void netTextOpen(uint8_t step, const char* ssid) {
  gNetTxtStep = step;
  gNetTxt[0] = '\0';
  if (ssid) { strncpy(gNetTxtSsid, ssid, sizeof(gNetTxtSsid) - 1); gNetTxtSsid[sizeof(gNetTxtSsid) - 1] = '\0'; }
  gNetCaps = false;
  gNetSym = 0;
  tpGo(TP_TEXT);
}

static void netTextDone() {
  if (gNetTxtStep == 0) {
    if (!gNetTxt[0]) { tpToast("TYPE THE NETWORK NAME"); return; }
    char s[33];
    strncpy(s, gNetTxt, sizeof(s) - 1);
    s[sizeof(s) - 1] = '\0';
    netTextOpen(1, s);
    return;
  }
  netAdd(gNetTxtSsid, gNetTxt);
  memset(gNetTxt, 0, sizeof(gNetTxt));
  netScanEnd();
  tpGo(TP_NETS);
  tpToast("NETWORK SAVED");
}

static void netTextKey(uint8_t k) {
  if (k == TP_KEY_BACKSPACE) {
    const size_t n = strlen(gNetTxt);
    if (n) gNetTxt[n - 1] = '\0';
    gTpDirty = true;
    return;
  }
  if (k == TP_KEY_ALT) { gNetSym = (uint8_t)((gNetSym + 1) % 3); gTpDirty = true; return; }
  if (k == TP_KEY_CAPS) { gNetCaps = !gNetCaps; gTpDirty = true; return; }
  const uint8_t row = k / 10, col = k % 10;
  if (row >= 4) return;
  const char base = TP_KEYS[row][col];
  if (base == '\n') { netTextDone(); return; }
  char c = base;
  if (gNetSym && row < 3) c = gNetSym == 1 ? TP_SYM1[row][col] : TP_SYM2[row][col];
  else if (gNetCaps && c >= 'a' && c <= 'z') c = (char)toupper(c);
  if (!c) return;
  const size_t n = strlen(gNetTxt), cap = gNetTxtStep == 0 ? 32 : 64;
  if (n < cap) { gNetTxt[n] = c; gNetTxt[n + 1] = '\0'; }
  gTpDirty = true;
}

static void tpDrawText() {
  tpTitle(gNetTxtStep == 0 ? "NETWORK NAME" : "PASSWORD");
  if (gNetTxtStep == 1) tpdLinef(1, TPC_DIM, "FOR %.32s", gNetTxtSsid);
  else tpdLine(1, "");
  // The text in lines of 38, a block cursor at its end (blinks with the animation step).
  const size_t n = strlen(gNetTxt);
  for (uint8_t r = 0; r < 2; r++) {
    char b[TPD_COLS + 1] = {0};
    const size_t from = r * 38;
    if (from <= n) snprintf(b, sizeof(b), " %.38s", gNetTxt + from);
    tpdLine((uint8_t)(3 + r), b, TPC_ACCENT);
  }
  const uint8_t cr = (uint8_t)(3 + (n >= 38 ? 1 : 0)), cc = (uint8_t)(1 + n % 38);
  if (((gTpFxTick >> 2) & 1) == 0 && cc < TPD_COLS) tpdPut(cr, cc, "_", TPC_SEL);
  tpdLinef(6, TPC_DIM, "%s%s", gNetSym == 1 ? "SYMBOLS " : (gNetSym == 2 ? "SYMBOLS 2 " : ""), gNetCaps && !gNetSym ? "CAPS" : "");
  for (uint8_t r = 7; r < 10; r++) tpdLine(r, "");
  tpFooter();
}

static void tpDrawUpdAsk() {
  tpTitle("UPDATE READY");
  for (uint8_t r = 1; r < 10; r++) tpdLine(r, "");
  tpdLinef(2, TPC_ACCENT, "MAGIC MAKER %s IS ON THE SD CARD", gNetAsk.ver);
  tpdLinef(3, TPC_DIM, "THIS PAGER RUNS %s", MM_FW_VERSION);
  if (gTpBoot.otaOk) {
    tpdLine(5, "ENTER  INSTALL NOW", TPC_NORMAL);
    tpdLine(6, "BACK   LATER", TPC_DIM);
  } else {
    tpdLine(5, "RUNNING UNDER LAUNCHER: INSTALL", TPC_NORMAL);
    tpdLinef(6, TPC_NORMAL, "%.38s", gNetAsk.path);
  }
  if (gTp.fx) {
    static const uint8_t SKY[][2] = {{1, 4}, {1, 30}, {4, 36}, {7, 8}, {8, 25}, {9, 34}};
    for (uint8_t i = 0; i < sizeof(SKY) / sizeof(SKY[0]); i++) tpStar(SKY[i][0], SKY[i][1], (uint8_t)(i * 4));
  }
  tpFooter();
}
