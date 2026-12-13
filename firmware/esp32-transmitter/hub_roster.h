// MagicMaker sync hub, phase P2: Roster, the latest heartbeat per device as the hub heard it
// (docs/SYNC_P2_FIRMWARE_PLAN.md §5.9; SYNC_PROTOCOL.md §16.4; spec §9.3) for sync_status and the
// Heltec DEVICES page.
//
// Up to HUB_ROSTER_MAX devices (least recently heard is replaced), never the hub itself. The HB
// fields follow the keep-latest rule (hbReplaces: bootId differs or hbSeq greater); the path times
// are updated by every HB, so a device whose HB arrives both direct and forwarded shows both
// paths. Path: DIRECT when a direct HB is <= 90 s old, VIA when a forwarded one is, BOTH when both.
//
// Pure C++11, no heap, no Arduino dependency.
#pragma once

#include "hub_ports.h"

namespace mmsync {

struct RosterEntry {
  bool used;
  Id8 id;
  uint8_t kind;
  uint16_t bootId;
  uint32_t hbSeq;
  int8_t battPct;
  int8_t charging;
  int16_t runtimeMin;
  uint16_t state;  // the latest HB state bits (HB_STATE_*): scanning, loops, low power, ...
  uint8_t nameLen;
  uint8_t name[20];
  uint32_t lastAnyMs;
  bool hasDirect;
  uint32_t lastDirectMs;
  bool hasVia;
  uint32_t lastViaMs;
  uint8_t viaKind;  // the forwarder's kind of the latest forwarded HB
};

class Roster {
 public:
  Roster() { clear(); }

  void clear() { memset(items_, 0, sizeof(items_)); }

  // hb from the session whose peer has kind fromKind; direct = hops 0 and described == that peer.
  // self: the hub's own deviceId (never kept). Returns true when the HB fields were replaced.
  bool update(const Hb& hb, bool direct, uint8_t fromKind, const Id8& self, uint32_t now) {
    if (hb.deviceId == self) return false;
    RosterEntry* e = find(hb.deviceId);
    const bool fresh = e == NULL;
    if (!e) e = alloc(hb.deviceId);
    const bool repl = fresh || hbReplaces(true, e->bootId, e->hbSeq, hb.bootId, hb.hbSeq);
    if (repl) {
      e->kind = hb.kind;
      e->bootId = hb.bootId;
      e->hbSeq = hb.hbSeq;
      e->battPct = hb.battPctValue();
      e->charging = hb.chargingValue();
      e->runtimeMin = hb.runtimeMinValue();
      e->state = hb.stateValue();
      e->nameLen = hb.name.len > sizeof(e->name) ? (uint8_t)sizeof(e->name) : hb.name.len;
      if (e->nameLen) memcpy(e->name, hb.name.b, e->nameLen);
    }
    e->lastAnyMs = now;
    if (direct) {
      e->hasDirect = true;
      e->lastDirectMs = now;
    } else {
      e->hasVia = true;
      e->lastViaMs = now;
      e->viaKind = fromKind;
    }
    return repl;
  }

  const RosterEntry* find(const Id8& id) const {
    for (uint8_t i = 0; i < HUB_ROSTER_MAX; i++)
      if (items_[i].used && items_[i].id == id) return &items_[i];
    return NULL;
  }

  uint8_t path(const RosterEntry& e, uint32_t now) const {
    uint8_t p = HUB_PATH_NONE;
    if (e.hasDirect && now - e.lastDirectMs <= T_PATH_FRESH_MS) p |= HUB_PATH_DIRECT;
    if (e.hasVia && now - e.lastViaMs <= T_PATH_FRESH_MS) p |= HUB_PATH_VIA;
    return p;
  }

  uint32_t ageS(const RosterEntry& e, uint32_t now) const { return (now - e.lastAnyMs) / 1000; }

  // The i-th used entry, most recently heard first; NULL past the end.
  const RosterEntry* byRecency(uint8_t i) const {
    const RosterEntry* order[HUB_ROSTER_MAX];
    uint8_t n = 0;
    for (uint8_t k = 0; k < HUB_ROSTER_MAX; k++)
      if (items_[k].used) order[n++] = &items_[k];
    for (uint8_t a = 1; a < n; a++) {
      const RosterEntry* x = order[a];
      int b = a - 1;
      while (b >= 0 && (int32_t)(order[b]->lastAnyMs - x->lastAnyMs) < 0) {
        order[b + 1] = order[b];
        b--;
      }
      order[b + 1] = x;
    }
    return i < n ? order[i] : NULL;
  }

  uint8_t size() const {
    uint8_t n = 0;
    for (uint8_t i = 0; i < HUB_ROSTER_MAX; i++)
      if (items_[i].used) n++;
    return n;
  }

  // How good a transmitter one candidate is, highest first (the user's rule): the ESP32 while it
  // runs a loop is the perpetually-on source; then whoever is not scanning, since a scanning radio
  // transmits worse; a scanning device is the last resort. Ties break toward the ESP32 (it never
  // scans), then the most recently heard. Pure, so the host tests can check the ordering directly.
  static uint8_t txTier(bool isEsp32, bool scanning, bool looping) {
    if (isEsp32 && looping) return 3;
    if (!scanning) return 2;
    return 1;
  }

  // The fastest transmitter the hub can see, among the devices that can transmit: the hub itself
  // (an ESP32, which never scans) and any Android relay. An iPhone cannot transmit manufacturer
  // data on stock iOS, so it is never a candidate. selfState carries the hub's own HB_STATE_* bits
  // (its loops); selfId/selfKind describe the hub. A roster device is a candidate only while it is
  // still present (heard within HUB_LOST_S).
  HubTxElect electTransmitter(uint16_t selfState, uint8_t selfKind, const Id8& selfId,
                              uint32_t now) const {
    const bool selfLoop = (selfState & (HB_STATE_TX_LOOP | HB_STATE_WAND_LOOP)) != 0;
    HubTxElect best;
    best.valid = true;
    best.isSelf = true;
    best.id = selfId;
    best.kind = selfKind;
    best.reason = selfLoop ? HUB_TX_ESP32_LOOP : HUB_TX_ESP32_NOSCAN;
    uint8_t bestTier = txTier(true, false, selfLoop);
    bool bestIsEsp = true;
    uint32_t bestLast = now;  // the hub is "heard now"
    for (uint8_t i = 0; i < HUB_ROSTER_MAX; i++) {
      const RosterEntry& e = items_[i];
      if (!e.used) continue;
      if (e.kind != KIND_HUB && e.kind != KIND_ANDROID) continue;  // iPhone cannot transmit
      if (ageS(e, now) > HUB_LOST_S) continue;                     // no longer present
      const bool isEsp = e.kind == KIND_HUB;
      const bool scanning = (e.state & HB_STATE_SCANNING) != 0;
      const bool looping = (e.state & (HB_STATE_TX_LOOP | HB_STATE_WAND_LOOP)) != 0;
      const uint8_t t = txTier(isEsp, scanning, looping);
      bool better = t > bestTier;
      if (!better && t == bestTier) {
        if (isEsp && !bestIsEsp) better = true;
        else if (isEsp == bestIsEsp && (int32_t)(e.lastAnyMs - bestLast) > 0) better = true;
      }
      if (better) {
        bestTier = t;
        bestIsEsp = isEsp;
        bestLast = e.lastAnyMs;
        best.valid = true;
        best.isSelf = false;
        best.id = e.id;
        best.kind = e.kind;
        best.reason = t == 3 ? HUB_TX_ESP32_LOOP
                             : (t == 2 ? (isEsp ? HUB_TX_ESP32_NOSCAN : HUB_TX_PEER_NOSCAN)
                                       : HUB_TX_PEER_SCAN);
      }
    }
    return best;
  }

 private:
  RosterEntry* find(const Id8& id) {
    for (uint8_t i = 0; i < HUB_ROSTER_MAX; i++)
      if (items_[i].used && items_[i].id == id) return &items_[i];
    return NULL;
  }

  RosterEntry* alloc(const Id8& id) {
    RosterEntry* pick = &items_[0];
    for (uint8_t i = 0; i < HUB_ROSTER_MAX; i++) {
      if (!items_[i].used) {
        pick = &items_[i];
        break;
      }
      if ((int32_t)(items_[i].lastAnyMs - pick->lastAnyMs) < 0) pick = &items_[i];
    }
    memset(pick, 0, sizeof(*pick));
    pick->used = true;
    pick->id = id;
    return pick;
  }

  RosterEntry items_[HUB_ROSTER_MAX];
};

}  // namespace mmsync
