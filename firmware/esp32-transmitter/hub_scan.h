// hub_scan.h - the 2.1 hub scanner (every board): listens for MagicBand packets and adds the real
// show / animation / colour packets the hub does not have yet to the hub's library.
//
// Setting: NVS "mm"/"hubScan" (u8, 1 on / 0 off). Missing: MM_HUB_SCAN_DEFAULT (board.h: on for the
// pager, off for the ESP32 and Heltec V3). The app's {"action":"set_hub_scan","enabled":bool}
// stores it and applies it at once; STATUS "hubScan" / "hubLearned" report it.
//
// Radio: a passive NimBLE scan (no scan requests sent), duplicate filter off (a show packet repeats
// with the same bytes; the hub's own lookup drops what it already has), results not stored by
// NimBLE. Inside a scan window the controller listens HS_SCAN_WINDOW of every HS_SCAN_INTERVAL
// (30 ms of 100 ms), leaving the rest of the radio time to advertising and the phone links.
//
// Windows: the scanner runs in on / off windows (gHsOnMs listening, gHsOffMs off; off 0 = always
// on). hubScanService() starts and stops the scan at the window edges and hubScanNextMs() says
// when it next has work, so a loop that sleeps between events (a light-sleep build) can sleep the
// off windows. The scan also stops while a timed job (wake / command / Starlight burst) is on air
// and while a firmware update runs, and starts again after.
//
// Packets: the NimBLE host task's callback copies manufacturer data that starts 83 01 (3..29 bytes)
// into a small ring under a spinlock; hubScanDrain() (loop) empties it: every packet goes to the
// board's hook (the pager's heard list and SD log), and those heard_filter.h calls show control
// go to HubNode::learnHeard(), which adds the ones the hub lacks and pushes them to linked phones.
// The same burst is heard many times a second: a 32-entry recent list skips packets checked in
// the last HS_RECHECK_MS, so the hub's lookup runs about once per packet per 30 s.
#pragma once

#include <Arduino.h>
#include <NimBLEDevice.h>
#include <Preferences.h>
#include "board.h"
#include "heard_filter.h"
#include "hub_node.h"

static const char*    HS_NVS_NAMESPACE = "mm";
static const char*    HS_NVS_KEY       = "hubScan";
static const uint16_t HS_SCAN_INTERVAL = 160;  // 0.625 ms units: 100 ms
static const uint16_t HS_SCAN_WINDOW   = 48;   // 30 ms of every 100 ms
static const uint8_t  HS_RING          = 32;
static const uint8_t  HS_RECENT        = 32;
static const uint32_t HS_RECHECK_MS    = 30000;

struct HsHeard {
  uint32_t at;   // millis()
  int8_t   rssi;
  uint8_t  len;
  uint8_t  bytes[29];
  uint8_t  addr[6];  // sender BLE address (for connecting to a droid; the hub path ignores it)
};

// The board's hook: every heard 83 01 packet (pager: heard list + SD log). learned: added to the hub.
typedef void (*HsHeardHook)(const HsHeard& h, bool showControl, bool learned);

static bool          gHsEnabled = false;     // the saved setting
static bool          gHsRunning = false;     // NimBLE is scanning now
static bool          gHsBegun = false;
static uint32_t      gHsOnMs = 0, gHsOffMs = 0;  // windows (off 0: always on while enabled)
static uint32_t      gHsWindowAt = 0;        // when the current window began
static bool          gHsWindowOn = true;
static uint32_t      gHsLearned = 0;         // added to the hub since boot (STATUS "hubLearned")
static uint32_t      gHsHeard = 0;           // 83 01 packets heard since boot
static uint32_t      gHsShow = 0;            // of those, show control
static uint32_t      gHsDropped = 0;         // ring full
static HsHeardHook   gHsHook = nullptr;
static mmsync::HubNode* gHsHub = nullptr;

static portMUX_TYPE  gHsMux = portMUX_INITIALIZER_UNLOCKED;
static HsHeard       gHsRing[HS_RING];
static volatile uint8_t gHsHead = 0, gHsTail = 0;

struct HsRecent {
  uint32_t hash;
  uint32_t at;
  bool     used;
};
static HsRecent gHsRecent[HS_RECENT];

// Patron count (3.0): after a wake ping, how many distinct guest MagicBands (83 01 C0 telemetry) are
// heard. Only a hash of each sender's address is held, in RAM, until the count ends; then only the
// number is kept. The scanner listens for the count even when it is off or resting.
static const uint16_t HS_COUNT_MAX = 512;
static uint32_t      gHsCountSeen[HS_COUNT_MAX];
static volatile uint16_t gHsCountN = 0;
static volatile bool gHsCounting = false;
static uint32_t      gHsCountUntil = 0;
static int32_t       gHsCountLast = -1;      // the last finished count (-1: none yet)
static bool          gHsCountNew = false;    // a count finished; hubScanCountTake() reads it once

static void hsCountNote(const uint8_t* a) {
  uint32_t h = 2166136261u;
  for (uint8_t i = 0; i < 6; i++) h = (h ^ a[i]) * 16777619u;
  for (uint16_t i = 0; i < gHsCountN; i++)
    if (gHsCountSeen[i] == h) return;
  if (gHsCountN < HS_COUNT_MAX) gHsCountSeen[gHsCountN++] = h;
}
static uint8_t  gHsRecentNext = 0;

class HsCallbacks : public NimBLEAdvertisedDeviceCallbacks {
  void onResult(NimBLEAdvertisedDevice* d) override {
    if (!d || !d->haveManufacturerData()) return;
    const std::string m = d->getManufacturerData();
    const size_t n = m.size();
    if (n < 3 || n > 29 || (uint8_t)m[0] != 0x83 || (uint8_t)m[1] != 0x01) return;
    portENTER_CRITICAL(&gHsMux);
    const uint8_t next = (uint8_t)((gHsHead + 1) % HS_RING);
    if (next == gHsTail) {
      gHsDropped++;
    } else {
      HsHeard& h = gHsRing[gHsHead];
      h.at = millis();
      const int r = d->getRSSI();
      h.rssi = (int8_t)(r < -127 ? -127 : (r > 0 ? 0 : r));
      h.len = (uint8_t)n;
      memcpy(h.bytes, m.data(), n);
      const uint8_t* a = d->getAddress().getNative();
      if (a) memcpy(h.addr, a, 6); else memset(h.addr, 0, 6);
      gHsHead = next;
    }
    // Guest MagicBand telemetry, both families in docs/PROTOCOL.md: 8301C0.. and 83010F11..
    if (gHsCounting && ((uint8_t)m[2] == 0xC0 || ((uint8_t)m[2] == 0x0F && n >= 4 && (uint8_t)m[3] == 0x11)))
      hsCountNote(d->getAddress().getNative());
    portEXIT_CRITICAL(&gHsMux);
  }
};
static HsCallbacks gHsCallbacks;

static uint32_t hsHash(const uint8_t* p, uint8_t n) {
  uint32_t h = 2166136261u;
  for (uint8_t i = 0; i < n; i++) h = (h ^ p[i]) * 16777619u;
  return (h ^ n) | 1u;
}

// True when this packet was checked against the hub within HS_RECHECK_MS (then the hub is not asked).
static bool hsRecentlyChecked(uint32_t hash, uint32_t now) {
  for (uint8_t i = 0; i < HS_RECENT; i++) {
    if (gHsRecent[i].used && gHsRecent[i].hash == hash) {
      if (now - gHsRecent[i].at < HS_RECHECK_MS) return true;
      gHsRecent[i].at = now;
      return false;
    }
  }
  gHsRecent[gHsRecentNext] = {hash, now, true};
  gHsRecentNext = (uint8_t)((gHsRecentNext + 1) % HS_RECENT);
  return false;
}

static void hsRadioStart() {
  if (gHsRunning) return;
  NimBLEScan* s = NimBLEDevice::getScan();
  s->setAdvertisedDeviceCallbacks(&gHsCallbacks, true);  // every advert, not just new addresses
  s->setActiveScan(false);
  s->setInterval(HS_SCAN_INTERVAL);
  s->setWindow(gHsCounting ? HS_SCAN_INTERVAL : HS_SCAN_WINDOW);  // a count listens the whole time
  s->setDuplicateFilter(false);
  s->setMaxResults(0);  // NimBLE keeps nothing; the callback copies what it needs
  gHsRunning = s->start(0, nullptr, false);
}

static void hsRadioStop() {
  if (!gHsRunning) return;
  NimBLEDevice::getScan()->stop();
  gHsRunning = false;
}

// After NimBLEDevice::init(). hub: the sketch's HubNode; hook: the board's heard hook (or null).
static void hubScanBegin(mmsync::HubNode* hub, HsHeardHook hook) {
  gHsHub = hub;
  gHsHook = hook;
  bool on = MM_HUB_SCAN_DEFAULT != 0;
  Preferences prefs;
  if (prefs.begin(HS_NVS_NAMESPACE, true)) {  // read-only open fails while nothing is stored
    on = prefs.getUChar(HS_NVS_KEY, on ? 1 : 0) != 0;
    prefs.end();
  }
  gHsEnabled = on;
  gHsBegun = true;
  gHsWindowAt = millis();
  gHsWindowOn = true;
}

// The app's set_hub_scan (and the pager's menu): stored, applied at the next hubScanService().
static void hubScanSetEnabled(bool on) {
  if (on == gHsEnabled) return;
  gHsEnabled = on;
  Preferences prefs;
  if (prefs.begin(HS_NVS_NAMESPACE, false)) {
    prefs.putUChar(HS_NVS_KEY, on ? 1 : 0);
    prefs.end();
  }
  gHsWindowAt = millis();
  gHsWindowOn = true;
}

// Starts a patron count of ms (the wake ping is sent by the caller). False while one is running.
static bool hubScanCountStart(uint32_t now, uint32_t ms) {
  if (gHsCounting) return false;
  portENTER_CRITICAL(&gHsMux);
  gHsCountN = 0;
  gHsCounting = true;
  portEXIT_CRITICAL(&gHsMux);
  gHsCountUntil = now + ms;
  hsRadioStop();  // restarted by hubScanService() with the full listening window
  return true;
}
static bool hubScanCounting() { return gHsCounting; }
static int32_t hubScanCountLast() { return gHsCountLast; }
// True once per finished count; n: the number of bands.
static bool hubScanCountTake(int32_t* n) {
  if (!gHsCountNew) return false;
  gHsCountNew = false;
  if (n) *n = gHsCountLast;
  return true;
}
static void hsCountService(uint32_t now) {
  if (!gHsCounting || (int32_t)(now - gHsCountUntil) < 0) return;
  portENTER_CRITICAL(&gHsMux);
  gHsCounting = false;
  gHsCountLast = gHsCountN;
  gHsCountN = 0;
  memset(gHsCountSeen, 0, sizeof(gHsCountSeen));  // no sender outlives the count
  portEXIT_CRITICAL(&gHsMux);
  gHsCountNew = true;
  hsRadioStop();  // back to the normal listening window (or off)
}

static bool hubScanEnabled() { return gHsEnabled; }
static bool hubScanRunning() { return gHsRunning; }
static uint32_t hubScanLearned() { return gHsLearned; }

// Listening windows: onMs listening, then offMs off. offMs 0: always listening while enabled.
static void hubScanSetWindows(uint32_t onMs, uint32_t offMs) {
  gHsOnMs = onMs;
  gHsOffMs = offMs;
  gHsWindowAt = millis();
  gHsWindowOn = true;
}

// Empties the ring: hook + learn. Loop only.
static void hubScanDrain(uint32_t now) {
  for (;;) {
    HsHeard h;
    portENTER_CRITICAL(&gHsMux);
    const bool any = gHsTail != gHsHead;
    if (any) {
      h = gHsRing[gHsTail];
      gHsTail = (uint8_t)((gHsTail + 1) % HS_RING);
    }
    portEXIT_CRITICAL(&gHsMux);
    if (!any) break;
    gHsHeard++;
    const bool show = hfShouldLearn(h.bytes, h.len);
    bool learned = false;
    if (show) {
      gHsShow++;
      if (gHsHub && !hsRecentlyChecked(hsHash(h.bytes, h.len), now)) {
        const uint8_t res = gHsHub->learnHeard(h.bytes, h.len, now);
        if (res == mmsync::DBR_ACCEPT) {
          learned = true;
          gHsLearned++;
        }
      }
    }
    if (gHsHook) gHsHook(h, show, learned);
  }
}

// Starts / stops the scan for the setting, the window and what is on air. pause: a timed job or a
// firmware update is running. Loop only.
static void hubScanService(uint32_t now, bool pause) {
  if (!gHsBegun) return;
  if (gHsEnabled && gHsOffMs > 0) {
    const uint32_t span = gHsWindowOn ? gHsOnMs : gHsOffMs;
    if (now - gHsWindowAt >= span) {
      gHsWindowOn = !gHsWindowOn;
      gHsWindowAt = now;
    }
  } else {
    gHsWindowOn = true;
  }
  hsCountService(now);
  const bool want = ((gHsEnabled && gHsWindowOn) || gHsCounting) && !pause;
  if (want) {
    // NimBLE can end a scan by itself (a host reset): start it again.
    if (gHsRunning && !NimBLEDevice::getScan()->isScanning()) gHsRunning = false;
    hsRadioStart();
  } else {
    hsRadioStop();
  }
  hubScanDrain(now);
}

// ms until hubScanService() next has work (a window edge, or packets waiting). ~0u: none.
static uint32_t hubScanNextMs(uint32_t now) {
  if (gHsTail != gHsHead) return 0;
  if (gHsCounting) return (int32_t)(gHsCountUntil - now) <= 0 ? 0 : (gHsCountUntil - now < 100 ? gHsCountUntil - now : 100);
  if (!gHsEnabled) return ~0u;
  uint32_t d = gHsRunning ? 100 : ~0u;  // drain heard packets at least every 100 ms while listening
  if (gHsOffMs > 0) {
    const uint32_t span = gHsWindowOn ? gHsOnMs : gHsOffMs;
    const uint32_t since = now - gHsWindowAt;
    const uint32_t edge = since >= span ? 0 : span - since;
    if (edge < d) d = edge;
  }
  return d;
}

static void hubScanCounts(uint32_t* heard, uint32_t* show, uint32_t* dropped) {
  if (heard) *heard = gHsHeard;
  if (show) *show = gHsShow;
  if (dropped) *dropped = gHsDropped;
}

// The board's heard hook, named by the board's headers after this one (the pager: tpOnHeard).
#ifndef MM_HEARD_HOOK
#define MM_HEARD_HOOK nullptr
#endif
