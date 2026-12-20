// tpager_droid.h - the pager's DROID page (MM_TPAGER builds only): Galaxy's Edge droid beacons.
//
// Three things, all on one page with an internal view state (gDroidView):
//   BROADCAST  pick a location beacon or a droid (personality) beacon, go random, or rotate
//              locations. The chosen 8-byte Disney packet (company id 0x0183) is looped on air
//              through the ordinary, tested broadcast engine (tpLoopPacket -> tx_loop), so a real
//              droid nearby reacts to a location beacon, and a phone or droid sees a droid beacon.
//   SCAN       the hub scanner already hears 83 01 .. adverts; droidOnHeard() picks the droid
//              beacons (83 01 03 04 ..) out of that stream and keeps a short nearby-droids list,
//              decoded to personality + affiliation + signal. Read-only: no new radio activity.
//   INTERACT   connect to a heard droid as a BLE client and make it play a sound or change volume
//              (ruthsarian's command bytes). This is the one part that opens a client link while the
//              phone link, advertiser and scanner all run; it is new and UNTESTED on real hardware.
//
// Beacon data and command bytes are ported from ruthsarian/Droid-Toolbox v0.83 (the open-source
// Galaxy's Edge droid beacon project). Payload bytes match what the Magic Maker iOS app broadcasts,
// because both come from that same .ino. The payload builders have a host unit test.
#pragma once
#if MM_TPAGER

#include <NimBLEDevice.h>
#include "droid_beacon.h"  // beacon data + payload builders (host-tested, shared with the iOS app)

// ---- nearby droids heard from the scanner ------------------------------------------------------
struct DroidHeard {
  uint32_t at;        // millis() last heard
  int8_t   rssi;
  uint8_t  chip;      // personality chip id
  uint8_t  aff;       // affiliation id
  bool     paired;    // appears paired with a remote
  uint8_t  addr[6];   // BLE address, for connecting
  uint16_t count;
};
static const uint8_t DROID_HEARD_MAX = 12;
static DroidHeard gDroidHeard[DROID_HEARD_MAX];
static uint8_t gDroidHeardN = 0;

// Called from tpOnHeard() for every 83 01 packet the scanner hears. Keeps the droid beacons only,
// newest-and-strongest first, deduplicated by address. addr may be null (then dedup by chip+aff).
static void droidOnHeard(const uint8_t* b, uint8_t n, int8_t rssi, const uint8_t* addr) {
  if (!droidIsDroidBeacon(b, n)) return;
  uint8_t chip, aff; bool paired;
  droidDecodeBeacon(b, &chip, &aff, &paired);
  int at = -1;
  for (uint8_t i = 0; i < gDroidHeardN; i++) {
    const bool sameAddr = addr && memcmp(gDroidHeard[i].addr, addr, 6) == 0;
    const bool sameId = !addr && gDroidHeard[i].chip == chip && gDroidHeard[i].aff == aff;
    if (sameAddr || sameId) { at = i; break; }
  }
  DroidHeard d;
  if (at >= 0) {
    d = gDroidHeard[at];
    if (d.count < 0xFFFF) d.count++;
    memmove(&gDroidHeard[1], &gDroidHeard[0], (size_t)at * sizeof(DroidHeard));
  } else {
    memset(&d, 0, sizeof(d));
    d.count = 1;
    if (gDroidHeardN < DROID_HEARD_MAX) gDroidHeardN++;
    memmove(&gDroidHeard[1], &gDroidHeard[0], (size_t)(gDroidHeardN - 1) * sizeof(DroidHeard));
  }
  d.at = millis();
  d.rssi = rssi;
  d.chip = chip;
  d.aff = aff;
  d.paired = paired;
  if (addr) memcpy(d.addr, addr, 6);
  gDroidHeard[0] = d;
  gTpDirty = true;
}

// ---- broadcasting (a continuous Galaxy's Edge beacon via the advertiser) ----------------
static bool     gDroidRotate = false;      // cycling location beacons
static uint32_t gDroidRotateAt = 0;
static uint8_t  gDroidRotateLast = 0xFF;
static const uint32_t DROID_ROTATE_MS = 12000;  // a new location every 12 s while rotating

// The chosen beacon is advertised continuously (advSetDroidBeacon), the way a real Galaxy's Edge
// beacon works, so a droid reliably reacts. Like Droid-Toolbox, the advert carries a name:
// "DROIDTLBX" normally, or "DROID" for a droid beacon when Be a droid is on (so it shows up as a
// droid to other toolboxes). Location beacons are always "DROIDTLBX".
static bool    gDroidBeADroid = false;       // DROID page "Be a droid" toggle (droid beacons only)
static bool    gDroidBcastIsDroid = false;   // the beacon on air now is a droid beacon (vs location)
static uint8_t gDroidBcastIdx = 0;           // which droid personality, to re-apply on a name change
static char gDroidBcastLabel[24] = "";
static void droidBroadcastLocation(uint8_t idx) {
  if (idx >= DROID_LOCATION_N) return;
  uint8_t p[8];
  droidLocationPayload(DROID_LOCATIONS[idx].id, p);
  advSetDroidBeacon(p, DROID_PAYLOAD_LEN, "DROIDTLBX");
  gDroidBcastIsDroid = false;
  snprintf(gDroidBcastLabel, sizeof(gDroidBcastLabel), "LOC %s", DROID_LOCATIONS[idx].name);
}
static void droidBroadcastDroid(uint8_t idx) {
  if (idx >= DROID_PERSONALITY_N) return;
  uint8_t p[8];
  droidBeaconPayload(DROID_PERSONALITIES[idx].id, DROID_PERSONALITIES[idx].affiliation, p);
  advSetDroidBeacon(p, DROID_PAYLOAD_LEN, gDroidBeADroid ? "DROID" : "DROIDTLBX");
  gDroidBcastIsDroid = true;
  gDroidBcastIdx = idx;
  snprintf(gDroidBcastLabel, sizeof(gDroidBcastLabel), "%.23s", DROID_PERSONALITIES[idx].name);
}
static void droidBroadcastStop() {
  gDroidRotate = false;
  advClearDroidBeacon();
  gDroidBcastLabel[0] = '\0';
}

// ---- interact: a BLE client to a heard droid (UNTESTED on hardware) ----------------------------
static const char* DROID_SERVICE_UUID = "09b600a0-3e42-41fc-b474-e9c0c8f0c801";
static const char* DROID_CMD_UUID     = "09b600b1-3e42-41fc-b474-e9c0c8f0c801";

enum : uint8_t { DC_IDLE = 0, DC_CONNECTING, DC_CONNECTED, DC_FAILED };
static uint8_t  gDroidConnState = DC_IDLE;
static NimBLEClient* gDroidClient = nullptr;
static NimBLERemoteCharacteristic* gDroidCmd = nullptr;
static uint8_t  gDroidGroup = 0;
static int16_t  gDroidVolume = 100;
static char     gDroidConnName[24] = "";

// True while a client link is open or being opened, so the sketch pauses the hub scanner (one
// radio can't passively scan and keep a clean central link at the same time on this controller).
static bool droidBusy() { return gDroidConnState == DC_CONNECTING || gDroidConnState == DC_CONNECTED; }

static void droidClientTeardown() {
  if (gDroidClient) {
    if (gDroidClient->isConnected()) gDroidClient->disconnect();
    NimBLEDevice::deleteClient(gDroidClient);
    gDroidClient = nullptr;
  }
  gDroidCmd = nullptr;
}

static void droidDisconnect() {
  droidClientTeardown();
  gDroidConnState = DC_IDLE;
  gDroidConnName[0] = '\0';
  gTpDirty = true;
}

// Connect to the heard droid at list index idx, log in, and play the activation chirp. Returns
// false on any failure (state left DC_FAILED, link torn down).
static bool droidConnect(uint8_t idx) {
  if (idx >= gDroidHeardN) return false;
  DroidHeard d = gDroidHeard[idx];
  const char* cn = droidChipName(d.chip);
  snprintf(gDroidConnName, sizeof(gDroidConnName), "%s", cn ? cn : "DROID");
  gDroidConnState = DC_CONNECTING;
  gTpDirty = true;

  droidClientTeardown();
  NimBLEDevice::getScan()->stop();  // free the radio for the central link
  gDroidClient = NimBLEDevice::createClient();
  if (!gDroidClient) { gDroidConnState = DC_FAILED; return false; }
  gDroidClient->setConnectTimeout(8);

  uint8_t addr6[6];
  memcpy(addr6, d.addr, 6);
  NimBLEAddress addr(addr6, (uint8_t)BLE_ADDR_RANDOM);
  if (!gDroidClient->connect(addr)) { droidClientTeardown(); gDroidConnState = DC_FAILED; return false; }

  NimBLERemoteService* svc = gDroidClient->getService(NimBLEUUID(DROID_SERVICE_UUID));
  if (!svc) { droidClientTeardown(); gDroidConnState = DC_FAILED; return false; }
  gDroidCmd = svc->getCharacteristic(NimBLEUUID(DROID_CMD_UUID));
  if (!gDroidCmd) { droidClientTeardown(); gDroidConnState = DC_FAILED; return false; }

  uint8_t login[] = { 0x22, 0x20, 0x01 };
  uint8_t actA[]  = { 0x27, 0x42, 0x0f, 0x44, 0x44, 0x00, 0x1f, 0x07 };
  uint8_t actB[]  = { 0x27, 0x42, 0x0f, 0x44, 0x44, 0x00, 0x18, 0x00 };
  gDroidCmd->writeValue(login, sizeof(login), false); delay(100);
  gDroidCmd->writeValue(login, sizeof(login), false); delay(100);
  gDroidCmd->writeValue(actA, sizeof(actA), false);   delay(100);
  gDroidCmd->writeValue(actB, sizeof(actB), false);   delay(100);

  gDroidConnState = DC_CONNECTED;
  gDroidGroup = 0;
  gDroidVolume = 100;
  gTpDirty = true;
  return true;
}

static bool droidConnected() {
  return gDroidConnState == DC_CONNECTED && gDroidClient && gDroidClient->isConnected() && gDroidCmd;
}

// Play track 0 of the current group, then advance the group (0..11) so repeated presses vary.
static void droidPlaySound() {
  if (!droidConnected()) return;
  uint8_t setGroup[] = { 0x27, 0x42, 0x0f, 0x44, 0x44, 0x00, 0x1f, (uint8_t)(gDroidGroup % 12) };
  uint8_t playTrk[]  = { 0x27, 0x42, 0x0f, 0x44, 0x44, 0x00, 0x18, 0x00 };
  gDroidCmd->writeValue(setGroup, sizeof(setGroup), false); delay(100);
  gDroidCmd->writeValue(playTrk, sizeof(playTrk), false);   delay(100);
  gDroidGroup = (uint8_t)((gDroidGroup + 1) % 12);
}
static void droidPlayNext() {
  if (!droidConnected()) return;
  uint8_t next[] = { 0x26, 0x42, 0x0f, 0x43, 0x44, 0x00, 0x1c };
  gDroidCmd->writeValue(next, sizeof(next), false); delay(100);
}
static void droidSetVolume(int16_t vol) {
  if (!droidConnected()) return;
  if (vol < 0) vol = 0; if (vol > 100) vol = 100;
  gDroidVolume = vol;
  uint8_t cmd[] = { 0x27, 0x42, 0x0f, 0x44, 0x44, 0x00, 0x0e, (uint8_t)((float)vol / 3.2f) };
  gDroidCmd->writeValue(cmd, sizeof(cmd), false); delay(100);
}

// Drops the client link if the droid went away, so a stale "CONNECTED" never lingers. Called from
// the pager loop.
static void droidService(uint32_t now) {
  if (gDroidConnState == DC_CONNECTED && gDroidClient && !gDroidClient->isConnected()) droidDisconnect();
  if (gDroidRotate && !droidBusy() && now - gDroidRotateAt >= DROID_ROTATE_MS) {
    gDroidRotateAt = now;
    uint8_t idx;
    do { idx = (uint8_t)(esp_random() % DROID_LOCATION_N); } while (DROID_LOCATION_N > 1 && idx == gDroidRotateLast);
    gDroidRotateLast = idx;
    droidBroadcastLocation(idx);
  }
}

// ---- page views --------------------------------------------------------------------------------
enum : uint8_t { DV_MENU = 0, DV_LOCS, DV_DROIDS, DV_HEARD, DV_CONN };
static uint8_t gDroidView = DV_MENU;

// DV_MENU rows.
enum : uint8_t { DM_LOC = 0, DM_DROID, DM_BEADROID, DM_RANDOM, DM_ROTATE, DM_STOP, DM_HEAR, DM_N };
// DV_CONN rows.
enum : uint8_t { DK_SOUND = 0, DK_NEXT, DK_VOLUP, DK_VOLDN, DK_DISC, DK_N };

static void droidSetView(uint8_t v) {
  gDroidView = v;
  gTpSel = 0;
  gTpTop = 0;
  gTpDirty = true;
}

// The list length of the current view (for the wheel and scrolling).
static int droidCount() {
  switch (gDroidView) {
    case DV_MENU:   return DM_N;
    case DV_LOCS:   return DROID_LOCATION_N;
    case DV_DROIDS: return DROID_PERSONALITY_N;
    case DV_HEARD:  return gDroidHeardN > 0 ? gDroidHeardN : 1;  // one row for the empty message
    case DV_CONN:   return DK_N;
    default:        return 1;
  }
}

static void droidDrawMenu() {
  tpTitle("DROID");
  char b[TPD_COLS + 1];
  tpListRow(1, gTpSel == DM_LOC,   "BROADCAST LOCATION BEACON");
  tpListRow(2, gTpSel == DM_DROID, "BROADCAST DROID BEACON");
  snprintf(b, sizeof(b), "BE A DROID   %s", gDroidBeADroid ? "ON" : "OFF");
  tpListRow(3, gTpSel == DM_BEADROID, b);
  tpListRow(4, gTpSel == DM_RANDOM,"RANDOM BEACON");
  snprintf(b, sizeof(b), "ROTATE LOCATIONS   %s", gDroidRotate ? "ON" : "OFF");
  tpListRow(5, gTpSel == DM_ROTATE, b);
  tpListRow(6, gTpSel == DM_STOP,  "STOP BROADCAST");
  tpListRow(7, gTpSel == DM_HEAR,  "HEAR NEARBY DROIDS");
  // Live transmit status, so she can see exactly what is going out and whether the radio took it.
  if (advDroidBeaconOn()) {
    const bool air = advDroidBeaconOnAir();
    snprintf(b, sizeof(b), "%s  NONCONN  %s", air ? "ON AIR" : "RADIO OFF", advDroidBeaconName());
    tpdLine(8, b, air ? TPC_GOOD : TPC_WARN);
    char hx[2 * DROID_PAYLOAD_LEN + 1];
    tpHex(hx, advDroidBeaconData(), advDroidBeaconDataLen());
    snprintf(b, sizeof(b), "TX %s  START %s", hx, advDroidBeaconStartOk() ? "OK" : "ERR");
    tpdLine(9, b, air ? TPC_NORMAL : TPC_DIM);
  } else {
    tpdLine(8, "BEACONS MAKE NEARBY DROIDS REACT", TPC_DIM);
  }
  tpFooter();
}

static void droidDrawLocs() {
  tpTitle("BROADCAST LOCATION");
  tpScrollTo(gTpSel, 8);
  for (uint8_t r = 0; r < 8; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    if (i >= DROID_LOCATION_N) { tpdLine((uint8_t)(1 + r), "", TPC_DIM); continue; }
    tpListRow((uint8_t)(1 + r), i == gTpSel, DROID_LOCATIONS[i].name);
  }
  tpFooter();
}

static void droidDrawDroids() {
  tpTitle("BROADCAST DROID");
  tpScrollTo(gTpSel, 8);
  char b[TPD_COLS + 1];
  for (uint8_t r = 0; r < 8; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    if (i >= DROID_PERSONALITY_N) { tpdLine((uint8_t)(1 + r), "", TPC_DIM); continue; }
    snprintf(b, sizeof(b), "%-10s %s", DROID_PERSONALITIES[i].name, droidAfflName(DROID_PERSONALITIES[i].affiliation));
    tpListRow((uint8_t)(1 + r), i == gTpSel, b);
  }
  tpFooter();
}

static void droidDrawHeard() {
  tpTitle("NEARBY DROIDS");
  char b[TPD_COLS + 1];
  snprintf(b, sizeof(b), "SCANNER %s   SEEN %u", hubScanEnabled() ? "ON" : "OFF", (unsigned)gDroidHeardN);
  tpdLine(1, b, TPC_DIM);
  const uint32_t now = millis();
  tpScrollTo(gTpSel, 7);
  for (uint8_t r = 0; r < 7; r++) {
    const int16_t i = (int16_t)(gTpTop + r);
    if (gDroidHeardN == 0) {
      if (r == 0) tpdLine(2, hubScanEnabled() ? " NO DROIDS NEARBY YET" : " TURN THE HUB SCANNER ON", TPC_DIM);
      else tpdLine((uint8_t)(2 + r), "", TPC_DIM);
      continue;
    }
    if (i >= gDroidHeardN) { tpdLine((uint8_t)(2 + r), "", TPC_DIM); continue; }
    const DroidHeard& d = gDroidHeard[i];
    const char* cn = droidChipName(d.chip);
    const uint32_t age = (now - d.at) / 1000;
    snprintf(b, sizeof(b), "%-9.9s %-10.10s %4d %lus", cn ? cn : "DROID", droidAfflName(d.aff), d.rssi,
             (unsigned long)(age > 999 ? 999 : age));
    tpListRow((uint8_t)(2 + r), i == gTpSel, b);
  }
  tpFooter();
}

static void droidDrawConn() {
  tpTitle("DROID");
  char b[TPD_COLS + 1];
  const char* st = gDroidConnState == DC_CONNECTING ? "CONNECTING..."
                 : gDroidConnState == DC_CONNECTED  ? "CONNECTED"
                 : gDroidConnState == DC_FAILED     ? "CONNECT FAILED" : "NOT CONNECTED";
  snprintf(b, sizeof(b), "%s  %s", st, gDroidConnName);
  tpdLine(1, b, gDroidConnState == DC_CONNECTED ? TPC_GOOD : (gDroidConnState == DC_FAILED ? TPC_WARN : TPC_DIM));
  const bool on = droidConnected();
  tpListRow(3, gTpSel == DK_SOUND, on ? "MAKE A SOUND" : "MAKE A SOUND  (NOT CONNECTED)");
  tpListRow(4, gTpSel == DK_NEXT,  "NEXT SOUND");
  snprintf(b, sizeof(b), "VOLUME UP     (%d%%)", (int)gDroidVolume);
  tpListRow(5, gTpSel == DK_VOLUP, b);
  tpListRow(6, gTpSel == DK_VOLDN, "VOLUME DOWN");
  tpListRow(7, gTpSel == DK_DISC,  "DISCONNECT");
  tpdLine(9, "UNTESTED ON HARDWARE", TPC_DIM);
  tpFooter();
}

static void droidDraw() {
  tpdClear();  // the DROID page owns the whole screen (no HOME menu bleeding through behind it)
  switch (gDroidView) {
    case DV_LOCS:   droidDrawLocs(); break;
    case DV_DROIDS: droidDrawDroids(); break;
    case DV_HEARD:  droidDrawHeard(); break;
    case DV_CONN:   droidDrawConn(); break;
    default:        droidDrawMenu(); break;
  }
}

static void droidPress(uint32_t now) {
  switch (gDroidView) {
    case DV_MENU:
      switch (gTpSel) {
        case DM_LOC:    droidSetView(DV_LOCS); break;
        case DM_DROID:  droidSetView(DV_DROIDS); break;
        case DM_BEADROID:
          gDroidBeADroid = !gDroidBeADroid;
          // apply the name change now if a droid beacon is already on air (location is always DROIDTLBX)
          if (advDroidBeaconOn() && gDroidBcastIsDroid) droidBroadcastDroid(gDroidBcastIdx);
          tpToast(gDroidBeADroid ? "BE A DROID ON (DROID)" : "BE A DROID OFF (DROIDTLBX)");
          break;
        case DM_RANDOM:
          if (esp_random() % 2) droidBroadcastDroid((uint8_t)(esp_random() % DROID_PERSONALITY_N));
          else                  droidBroadcastLocation((uint8_t)(esp_random() % DROID_LOCATION_N));
          tpToast("RANDOM BEACON ON");
          break;
        case DM_ROTATE:
          gDroidRotate = !gDroidRotate;
          if (gDroidRotate) { gDroidRotateAt = now - DROID_ROTATE_MS; droidService(now); tpToast("ROTATING LOCATIONS"); }
          else tpToast("ROTATE OFF");
          break;
        case DM_STOP:   droidBroadcastStop(); tpToast("BROADCAST OFF"); break;
        case DM_HEAR:
          if (!hubScanEnabled()) tpSetHubScan(true);
          droidSetView(DV_HEARD);
          break;
      }
      break;
    case DV_LOCS:
      droidBroadcastLocation((uint8_t)gTpSel);
      gDroidRotate = false;
      { char t[32]; snprintf(t, sizeof(t), "BROADCASTING %s", DROID_LOCATIONS[gTpSel].name); tpToast(t); }
      droidSetView(DV_MENU);
      break;
    case DV_DROIDS:
      droidBroadcastDroid((uint8_t)gTpSel);
      gDroidRotate = false;
      { char t[32]; snprintf(t, sizeof(t), "BROADCASTING %s", DROID_PERSONALITIES[gTpSel].name); tpToast(t); }
      droidSetView(DV_MENU);
      break;
    case DV_HEARD:
      if (gDroidHeardN == 0) break;
      droidSetView(DV_CONN);
      if (!droidConnect((uint8_t)gTpSel)) tpToast("CONNECT FAILED");
      break;
    case DV_CONN:
      switch (gTpSel) {
        case DK_SOUND: droidPlaySound(); break;
        case DK_NEXT:  droidPlayNext(); break;
        case DK_VOLUP: droidSetVolume((int16_t)(gDroidVolume + 20)); break;
        case DK_VOLDN: droidSetVolume((int16_t)(gDroidVolume - 20)); break;
        case DK_DISC:  droidDisconnect(); droidSetView(DV_HEARD); break;
      }
      break;
  }
  gTpDirty = true;
}

// BACK: a sub-view returns to the menu; the menu returns to HOME (handled by the caller). Returns
// true when it handled BACK itself (stayed on the DROID page).
static bool droidBack() {
  if (gDroidView == DV_CONN) { droidDisconnect(); droidSetView(DV_HEARD); return true; }
  if (gDroidView != DV_MENU) { droidSetView(DV_MENU); return true; }
  return false;
}

#endif  // MM_TPAGER
