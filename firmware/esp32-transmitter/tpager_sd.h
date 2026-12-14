// tpager_sd.h - the pager's scan log on the SD card, written in batches (MM_TPAGER).
//
// Every heard MagicBand packet and every NFC tag read goes into a RAM buffer (16 KB, PSRAM when
// there is some) as one CSV line; the buffer goes to the card when it is 3/4 full, once a minute,
// and before the board turns off or restarts, never on every packet. While a timed job is on air
// the write waits (the card shares the SPI bus with the screen and the NFC reader, and a write can
// hold it for tens of ms).
// The same packet heard again within SDL_REPEAT_MS is logged once (with how many times it was
// heard), so a park full of bands does not fill the card with copies.
// File: /magicmaker/scan-NNNNN.csv, a new one each boot (NVS "mmpager"/"sdBoot"). Columns:
//   uptime_ms,wall_ms,kind,rssi,hex,show,added,repeats
//   kind: ble | nfc (for nfc, hex = tag UID and rssi = the tag type); wall_ms: Unix ms from the
//   hub's clock (set by the linked phones), empty until a phone has given the time.
#pragma once

#include "tpager_hw.h"

#if MM_TPAGER

#include <FS.h>
#include <SD.h>
#include <Preferences.h>

static const size_t   SDL_BUF_BYTES   = 16384;
static const size_t   SDL_FLUSH_AT    = SDL_BUF_BYTES * 3 / 4;
static const uint32_t SDL_FLUSH_MS    = 60000;
static const uint32_t SDL_REPEAT_MS   = 10000;
static const uint8_t  SDL_REPEATS     = 48;
static const uint32_t SDL_RETRY_MS    = 15000;  // card missing / mount failed: try again

static char*    gSdlBuf = nullptr;
static size_t   gSdlLen = 0;
static uint32_t gSdlFlushedAt = 0;
static bool     gSdlEnabled = true;    // the "SD logging" setting
static bool     gSdlMounted = false;
static uint32_t gSdlTriedAt = 0;
static bool     gSdlTried = false;
static char     gSdlPath[40] = "";
static uint32_t gSdlBoot = 0;          // the card start number (NVS "mmpager"/"sdBoot"), names files
static uint32_t gSdlLines = 0;         // lines written to the card this boot
static uint32_t gSdlBytes = 0;
static uint32_t gSdlLost = 0;          // lines dropped (buffer full while the card was missing)
static uint64_t gSdlCardMb = 0, gSdlUsedMb = 0;

struct SdlRepeat {
  uint32_t hash, at;
  uint16_t count;
  bool used;
};
static SdlRepeat gSdlRep[SDL_REPEATS];
static uint8_t gSdlRepNext = 0;

static bool sdlAlloc() {
  if (gSdlBuf) return true;
  gSdlBuf = (char*)heap_caps_malloc(SDL_BUF_BYTES, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
  if (!gSdlBuf) gSdlBuf = (char*)malloc(SDL_BUF_BYTES);
  return gSdlBuf != nullptr;
}

static bool sdlMount(uint32_t now) {
  if (gSdlMounted) return true;
  if (gSdlTried && now - gSdlTriedAt < SDL_RETRY_MS) return false;
  gSdlTried = true;
  gSdlTriedAt = now;
  if (!tpSdInserted()) return false;
  if (!SD.begin(TP_SD_CS, SPI, 40000000, "/sd", 4, false)) return false;
  gSdlMounted = true;
  gSdlCardMb = SD.cardSize() / (1024ULL * 1024ULL);
  if (!SD.exists("/magicmaker")) SD.mkdir("/magicmaker");
  uint32_t boot = 0;
  Preferences p;
  if (p.begin("mmpager", false)) {
    boot = p.getUInt("sdBoot", 0) + 1;
    p.putUInt("sdBoot", boot);
    p.end();
  }
  gSdlBoot = boot;
  // The scan file itself is made with its first lines (the card is also used for the library and
  // the settings backup, with or without the scan log).
  snprintf(gSdlPath, sizeof(gSdlPath), "/magicmaker/scan-%05lu.csv", (unsigned long)(boot % 100000));
  gSdlUsedMb = SD.usedBytes() / (1024ULL * 1024ULL);
  return true;
}

static void sdlBegin(bool enabled) {
  gSdlEnabled = enabled;
  sdlAlloc();
  gSdlFlushedAt = millis();
}

// Writes the buffer to the card. force: also while a job is on air (power-off, restart).
static void sdlFlush(uint32_t now, bool force) {
  (void)force;
  gSdlFlushedAt = now;
  if (!gSdlBuf || gSdlLen == 0) return;
  if (!sdlMount(now)) return;  // kept in RAM until the card is back (new lines drop when full)
  File f = SD.open(gSdlPath, FILE_APPEND);
  if (!f) {
    gSdlMounted = false;  // the card was pulled: mount again next time
    SD.end();
    return;
  }
  if (f.size() == 0) f.print("uptime_ms,wall_ms,kind,rssi,hex,show,added,repeats\n");
  const size_t w = f.write((const uint8_t*)gSdlBuf, gSdlLen);
  f.close();
  if (w == gSdlLen) {
    for (size_t i = 0; i < gSdlLen; i++)
      if (gSdlBuf[i] == '\n') gSdlLines++;
    gSdlBytes += (uint32_t)gSdlLen;
    gSdlLen = 0;
  } else {
    gSdlMounted = false;
    SD.end();
  }
}

static void sdlAppend(const char* line, size_t n) {
  if (!gSdlEnabled || !gSdlBuf) return;
  if (gSdlLen + n > SDL_BUF_BYTES) {
    gSdlLost++;
    return;
  }
  memcpy(gSdlBuf + gSdlLen, line, n);
  gSdlLen += n;
}

static void sdlHex(char* out, const uint8_t* p, uint8_t n) {
  static const char* H = "0123456789ABCDEF";
  for (uint8_t i = 0; i < n; i++) {
    out[2 * i] = H[p[i] >> 4];
    out[2 * i + 1] = H[p[i] & 15];
  }
  out[2 * n] = '\0';
}

// One heard / read item. wall: Unix ms (< 0: unknown). Repeats within SDL_REPEAT_MS fold into the
// first line's count (written with the next new line or flush: the count shows on the repeat line).
static void sdlLog(uint32_t now, int64_t wall, const char* kind, int rssi, const uint8_t* p, uint8_t n, bool show,
                   bool added) {
  if (!gSdlEnabled) return;
  uint32_t h = 2166136261u;
  for (uint8_t i = 0; i < n; i++) h = (h ^ p[i]) * 16777619u;
  h ^= (uint32_t)kind[0] << 24;
  uint16_t repeats = 0;
  for (uint8_t i = 0; i < SDL_REPEATS; i++) {
    SdlRepeat& r = gSdlRep[i];
    if (r.used && r.hash == h) {
      if (!added && now - r.at < SDL_REPEAT_MS) {
        r.count++;
        return;
      }
      repeats = r.count;
      r.at = now;
      r.count = 0;
      goto write;
    }
  }
  gSdlRep[gSdlRepNext] = {h, now, 0, true};
  gSdlRepNext = (uint8_t)((gSdlRepNext + 1) % SDL_REPEATS);
write:
  char hex[2 * 32 + 1];
  sdlHex(hex, p, n > 32 ? 32 : n);
  char line[160];
  char wallTxt[24] = "";
  if (wall >= 0) snprintf(wallTxt, sizeof(wallTxt), "%lld", (long long)wall);
  const int len = snprintf(line, sizeof(line), "%lu,%s,%s,%d,%s,%d,%d,%u\n", (unsigned long)now, wallTxt, kind, rssi,
                           hex, show ? 1 : 0, added ? 1 : 0, (unsigned)repeats);
  if (len > 0) sdlAppend(line, (size_t)len < sizeof(line) ? (size_t)len : sizeof(line) - 1);
}

// Loop: flush when the buffer is 3/4 full or a minute has passed; not while a burst is on air.
static void sdlService(uint32_t now, bool onAir) {
  if (!gSdlEnabled || onAir) return;
  if (gSdlLen >= SDL_FLUSH_AT || (gSdlLen > 0 && now - gSdlFlushedAt >= SDL_FLUSH_MS)) sdlFlush(now, false);
}

static uint32_t sdlNextMs(uint32_t now) {
  if (!gSdlEnabled || gSdlLen == 0) return ~0u;
  const uint32_t since = now - gSdlFlushedAt;
  return since >= SDL_FLUSH_MS ? 0 : SDL_FLUSH_MS - since;
}

static void sdlSetEnabled(bool on, uint32_t now) {
  if (!on && gSdlEnabled) sdlFlush(now, true);
  gSdlEnabled = on;
}

#endif  // MM_TPAGER
