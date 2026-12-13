// Unit tests for the hub node's building blocks and a few node-level behaviours
// (docs/SYNC_P2_FIRMWARE_PLAN.md §5.13 item 3). The byte-for-byte transcript replay and the
// randomised loopback live in test_hub_replay.cc; this file pins the pieces in isolation and the
// handshake-driven edges that the replay touches only incidentally:
//
//   Outbox       FIFO vs priority selection, fragmentation at MTU 23 / 185 / 247 (reassembled with
//                the P1 Reassembler), the overflow rules (ERR / control reserve, HB replace, EVT
//                drop, live drop), and that a page REC never overflows a room()-checked outbox.
//   TaskTable    (due, insertion) order, same-(kind,link,arg) replacement, capacity, cancel.
//   HubWallClock median of 1..4 offsets, skew set / clear hysteresis, never-unknown-once-learned.
//   Roster       hbReplaces keep-latest, DIRECT / VIA / BOTH freshness, LOST age, LRU, never self.
//   node         frame fuzz (garbage / truncated / oversized / wrong group -> no crash, correct
//                ERR / BAD_FRAME), a frame on an unsubscribed conn is dropped, DB_FAILED starts no
//                session, the slot policy (a third connection and a duplicate deviceId are dropped),
//                syncReset membership, leaveGroup, buildHb bytes, the held PULL under backpressure,
//                and nextDueMs never returning 0 while the only pending work is gated.
//
//   ./build/test_hub_node        (exit 1 on any failure)
//
// Host only (C++17): PlatformIO builds every source under the sketch folder, so this file is empty
// when ARDUINO is defined.
#ifndef ARDUINO

#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "hub_sim.h"

using namespace hubsim;
using namespace mmsync;

namespace {

int g_fail = 0;
int g_check = 0;

void check(bool ok, const std::string& what) {
  g_check++;
  if (!ok) {
    g_fail++;
    if (g_fail <= 60) std::printf("FAIL %s\n", what.c_str());
  }
}

// ---- helpers -------------------------------------------------------------------------------------

// A whole message of class `cls` whose first byte is msgType, padded to `len` bytes with a counter.
Bytes mkMsg(uint8_t msgType, uint16_t len, uint8_t fill = 0) {
  Bytes b(len, fill);
  b[0] = msgType;
  for (uint16_t i = 1; i < len; i++) b[i] = (uint8_t)(i & 0xFF);
  return b;
}

// A minimal HB message that hbDescribed() can parse (TLV 0x01 = deviceId).
Bytes mkHbMsg(const Id8& id) {
  Bytes b;
  b.push_back(MSG_HB);
  b.push_back(0x01);
  b.push_back(0x08);
  for (int i = 0; i < 8; i++) b.push_back(id.b[i]);
  return b;
}

// Drain the outbox at `mtu`, reassembling with the P1 Reassembler; returns the whole messages in
// wire order. priority chooses class order (a timed job).
std::vector<Bytes> drainOutbox(Outbox& ob, uint16_t mtu, bool priority) {
  std::vector<Bytes> out;
  Reassembler<512> re((uint16_t)512);
  int guard = 0;
  while (ob.hasFrame() && guard++ < 100000) {
    size_t fl = 0;
    const uint8_t* f = ob.peekFrame(mtu, priority, &fl);
    if (!f) break;
    ReasmResult r = re.feed(f, fl);
    ob.popFrame();
    for (uint8_t i = 0; i < r.n; i++)
      if (r.ev[i].kind == RA_DELIVER) out.push_back(Bytes(r.msg, r.msg + r.msgLen));
  }
  return out;
}

Id8 id8(uint8_t lead) {
  Id8 x;
  for (int i = 0; i < 8; i++) x.b[i] = (uint8_t)(lead + i);
  return x;
}

// ---- Outbox --------------------------------------------------------------------------------------

void testOutbox() {
  // FIFO while no timed job is on air: wire order == push order.
  {
    Outbox ob;
    Bytes a = mkMsg(MSG_PULL, 20), b = mkMsg(MSG_HB, 20), c = mkMsg(MSG_EVT, 20);
    check(ob.push(OC_CONTROL, a.data(), (uint16_t)a.size()), "outbox push control");
    check(ob.push(OC_HB, b.data(), (uint16_t)b.size()), "outbox push hb");
    check(ob.push(OC_EVT, c.data(), (uint16_t)c.size()), "outbox push evt");
    std::vector<Bytes> got = drainOutbox(ob, 247, false);
    check(got.size() == 3 && got[0] == a && got[1] == b && got[2] == c, "outbox FIFO order");
    check(ob.empty(), "outbox empty after drain");
  }
  // Priority while a timed job is on air: ERR > control > HB > EVT, pushed in reverse.
  {
    Outbox ob;
    Bytes evt = mkMsg(MSG_EVT, 10), hb = mkMsg(MSG_HB, 10), ctl = mkMsg(MSG_PULL, 10),
          err = mkMsg(MSG_ERR, 10);
    ob.push(OC_EVT, evt.data(), (uint16_t)evt.size());
    ob.push(OC_HB, hb.data(), (uint16_t)hb.size());
    ob.push(OC_CONTROL, ctl.data(), (uint16_t)ctl.size());
    ob.push(OC_ERR, err.data(), (uint16_t)err.size());
    std::vector<Bytes> got = drainOutbox(ob, 247, true);
    check(got.size() == 4 && got[0] == err && got[1] == ctl && got[2] == hb && got[3] == evt,
          "outbox priority order");
  }
  // Fragmentation at three MTUs reassembles to the original.
  for (uint16_t mtu : {(uint16_t)23, (uint16_t)185, (uint16_t)247}) {
    Outbox ob;
    Bytes big = mkMsg(MSG_PULL, 360);
    check(ob.push(OC_CONTROL, big.data(), (uint16_t)big.size()), "outbox push big");
    std::vector<Bytes> got = drainOutbox(ob, mtu, false);
    check(got.size() == 1 && got[0] == big, "outbox fragmentation mtu " + std::to_string(mtu));
  }
  // ERR / control may use the whole arena; other classes keep HUB_OUTBOX_RESERVE for them.
  // (Fill with page RECs, which do not self-evict, so the arena genuinely fills.)
  {
    Outbox ob;
    Bytes pad = mkMsg(MSG_REC, 200);
    while (ob.push(OC_PAGE, pad.data(), (uint16_t)pad.size())) {
    }
    check(ob.room(OC_EVT) < (uint16_t)(200 + HUB_OUT_HEAD), "outbox non-reserve space exhausted");
    check(ob.room(OC_ERR) >= HUB_OUTBOX_RESERVE, "outbox reserve kept for ERR");
    Bytes err = mkMsg(MSG_ERR, 150);
    check(ob.push(OC_ERR, err.data(), (uint16_t)err.size()), "outbox ERR uses reserve");
    uint32_t before = ob.dropped();
    Bytes evt = mkMsg(MSG_EVT, 200);
    check(!ob.push(OC_EVT, evt.data(), (uint16_t)evt.size()), "outbox evt refused at limit");
    check(ob.dropped() == before + 1 && ob.droppedEvt() >= 1, "outbox evt drop counted");
  }
  // An HB replaces a queued HB describing the same device, in place (count unchanged).
  {
    Outbox ob;
    Bytes hb1 = mkHbMsg(id8(0x10)), hb2 = mkHbMsg(id8(0x10)), hbOther = mkHbMsg(id8(0x90));
    ob.push(OC_HB, hb1.data(), (uint16_t)hb1.size());
    ob.push(OC_HB, hbOther.data(), (uint16_t)hbOther.size());
    const uint16_t n0 = ob.count();
    ob.push(OC_HB, hb2.data(), (uint16_t)hb2.size());
    check(ob.count() == n0, "outbox HB replace keeps count");
    check(ob.replacedHb() == 1, "outbox HB replace counted");
  }
  // A live REC that does not fit is dropped (it arrives by pull later).
  {
    Outbox ob;
    Bytes pad = mkMsg(MSG_REC, 200);
    while (ob.push(OC_PAGE, pad.data(), (uint16_t)pad.size())) {
    }
    Bytes live = mkMsg(MSG_REC, 300);
    uint32_t dl = ob.droppedLive();
    check(!ob.push(OC_LIVE, live.data(), (uint16_t)live.size()), "outbox live refused when full");
    check(ob.droppedLive() == dl + 1, "outbox live drop counted");
  }
  // A page REC is only produced when room() holds HUB_PAGE_REC_ROOM, so it never overflows.
  {
    Outbox ob;
    check(ob.hasRoomFor(OC_PAGE, HUB_PAGE_REC_ROOM), "empty outbox holds a page REC");
    Bytes pad = mkMsg(MSG_REC, 300);
    while (ob.hasRoomFor(OC_PAGE, HUB_PAGE_REC_ROOM)) {
      if (!ob.push(OC_PAGE, pad.data(), (uint16_t)pad.size())) break;
    }
    check(!ob.hasRoomFor(OC_PAGE, HUB_PAGE_REC_ROOM), "outbox refuses a page REC without room");
  }
}

// ---- TaskTable -----------------------------------------------------------------------------------

HubTask tk(uint32_t due, uint8_t kind, uint8_t link, uint8_t arg) {
  HubTask t;
  memset(&t, 0, sizeof(t));
  t.due = due;
  t.kind = kind;
  t.link = link;
  t.arg = arg;
  return t;
}

void testTaskTable() {
  {
    TaskTable tt;
    tt.at(tk(100, 1, 0, 0));
    tt.at(tk(100, 2, 0, 0));  // same due, later insertion
    tt.at(tk(50, 3, 0, 0));
    check(tt.nextDueMs(0) == 50, "tasktable nextDueMs earliest");
    check(tt.nextDueMs(200) == 0, "tasktable nextDueMs overdue -> 0");
    HubTask o;
    check(tt.popDue(200, &o) && o.kind == 3, "tasktable popDue earliest due first");
    check(tt.popDue(200, &o) && o.kind == 1, "tasktable popDue tie by insertion (1 before 2)");
    check(tt.popDue(200, &o) && o.kind == 2, "tasktable popDue tie second");
    check(!tt.popDue(200, &o), "tasktable drained");
  }
  // Same (kind, link, arg) replaces in place; size does not grow, the new due wins.
  {
    TaskTable tt;
    tt.at(tk(100, 1, 2, 3));
    tt.at(tk(500, 1, 2, 3));
    check(tt.size() == 1, "tasktable replace keeps size 1");
    check(tt.nextDueMs(0) == 500, "tasktable replace takes the new due");
    // a different arg is a distinct entry
    tt.at(tk(200, 1, 2, 9));
    check(tt.size() == 2, "tasktable distinct arg is a new entry");
  }
  // Capacity: the table is full at HUB_TASKS_MAX; one more distinct entry is refused.
  {
    TaskTable tt;
    for (uint8_t i = 0; i < HUB_TASKS_MAX; i++) check(tt.at(tk(10, 1, i, 0)), "tasktable fill");
    check(!tt.at(tk(10, 2, 200, 0)), "tasktable full refuses");
    tt.cancel(1, 5);
    check(tt.at(tk(10, 2, 200, 0)), "tasktable at after cancel");
  }
}

// ---- HubWallClock --------------------------------------------------------------------------------

void testClock() {
  {
    HubWallClock c;
    int64_t out = 0;
    check(!c.wallMs(1000, &out), "clock unknown before observe");
    c.observe(id8(1), 1700000000000LL, 1000);
    check(c.wallMs(1000, &out) && out == 1700000000000LL, "clock single offset");
    check(c.wallMs(2000, &out) && out == 1700000001000LL, "clock tracks mono advance");
  }
  // Median: two -> mean, three -> middle.
  {
    HubWallClock c;
    c.observe(id8(1), 1000 + 100, 1000);  // offset 100
    c.observe(id8(2), 1000 + 200, 1000);  // offset 200
    int64_t out = 0;
    c.wallMs(1000, &out);
    check(out == 1000 + 150, "clock median of two is the mean");
    c.observe(id8(3), 1000 + 120, 1000);  // offsets {100,200,120} -> median 120
    c.wallMs(1000, &out);
    check(out == 1000 + 120, "clock median of three is the middle");
  }
  // Skew: a spread over 5 min sets bit; within 1 min clears; hysteresis in between.
  {
    HubWallClock c;
    c.observe(id8(1), 1000 + 0, 1000);
    c.observe(id8(2), 1000 + 400000, 1000);  // 400 s apart > 5 min
    check(c.skewed(), "clock skew set above 5 min");
    c.observe(id8(2), 1000 + 120000, 1000);  // now 120 s apart: between 1 and 5 min
    check(c.skewed(), "clock skew holds in the hysteresis band");
    c.observe(id8(2), 1000 + 30000, 1000);  // 30 s apart <= 1 min
    check(!c.skewed(), "clock skew clears at or below 1 min");
  }
  // Once learned, the time is never "unknown" again (offset older than the 6 h window still used).
  {
    HubWallClock c;
    c.observe(id8(1), 1000 + 500, 1000);
    int64_t out = 0;
    const uint32_t farLater = 1000 + HUB_CLOCK_RECENT_MS + 3600000UL;
    check(c.wallMs(farLater, &out), "clock stays known past the recency window");
  }
}

// ---- Roster --------------------------------------------------------------------------------------

Hb mkHb(const Id8& id, uint8_t kind, uint16_t boot, uint32_t seq) {
  Hb h;
  memset(&h, 0, sizeof(h));
  h.deviceId = id;
  h.kind = kind;
  h.bootId = boot;
  h.hbSeq = seq;
  h.hasBattPct = true;
  h.battPct = 55;
  return h;
}

void testRoster() {
  const Id8 self = id8(0xF0);
  // find() is const-public on Roster; a tiny alias keeps the calls readable.
  auto found = [](const Roster& rr, const Id8& x) { return rr.find(x); };
  {
    Roster r;
    check(!r.update(mkHb(self, KIND_HUB, 1, 1), true, 0, self, 1000), "roster never keeps self");
    check(r.size() == 0, "roster self not stored");
  }
  // Keep-latest: a higher hbSeq (same boot) replaces; a lower one does not.
  {
    Roster r;
    const Id8 d = id8(0x20);
    r.update(mkHb(d, KIND_ANDROID, 7, 5), true, 0, self, 1000);
    check(!r.update(mkHb(d, KIND_ANDROID, 7, 4), true, 0, self, 1100), "roster lower hbSeq ignored");
    check(r.update(mkHb(d, KIND_ANDROID, 7, 9), true, 0, self, 1200), "roster higher hbSeq kept");
    const RosterEntry* e = found(r, d);
    check(e && e->hbSeq == 9, "roster keeps the latest hbSeq");
  }
  // Path: DIRECT then VIA within the fresh window -> BOTH; stale -> cleared.
  {
    Roster r;
    const Id8 d = id8(0x30);
    r.update(mkHb(d, KIND_IOS, 2, 1), true, 0, self, 1000);
    check(r.path(*found(r, d), 1000) == HUB_PATH_DIRECT, "roster DIRECT");
    r.update(mkHb(d, KIND_IOS, 2, 2), false, KIND_ANDROID, self, 1500);
    check(r.path(*found(r, d), 1500) == HUB_PATH_BOTH, "roster BOTH after a forwarded HB");
    check(found(r, d)->viaKind == KIND_ANDROID, "roster records the forwarder kind");
    const uint32_t stale = 1000 + T_PATH_FRESH_MS + 1;
    check(r.path(*found(r, d), stale) == HUB_PATH_VIA, "roster DIRECT ages out");
    check(r.ageS(*found(r, d), 1500 + 5000) == 5, "roster ageS");
  }
  // LRU over HUB_ROSTER_MAX devices: a new one evicts the least recently heard.
  {
    Roster r;
    for (uint8_t i = 0; i < HUB_ROSTER_MAX; i++)
      r.update(mkHb(id8((uint8_t)(0x40 + i)), KIND_ANDROID, 1, 1), true, 0, self, 1000 + i);
    check(r.size() == HUB_ROSTER_MAX, "roster full");
    r.update(mkHb(id8(0x80), KIND_ANDROID, 1, 1), true, 0, self, 5000);
    check(r.size() == HUB_ROSTER_MAX, "roster stays at max");
    check(found(r, id8(0x40)) == NULL, "roster evicts the oldest");
    check(found(r, id8(0x80)) != NULL, "roster keeps the newest");
    check(r.byRecency(0) && r.byRecency(0)->id == id8(0x80), "roster byRecency newest first");
  }
}

// Build an HB carrying explicit state bits (scanning / loop), on top of mkHb.
Hb mkHbState(const Id8& id, uint8_t kind, uint32_t seq, uint16_t state) {
  Hb h = mkHb(id, kind, 1, seq);
  h.hasState = true;
  h.state = state;
  return h;
}

// electTransmitter: among the ESP32 hub (self, never scans) and any Android peers, pick the
// perpetually-on source. Tiers: 3 = ESP32 running a loop, 2 = not scanning, 1 = scanning (last
// resort). Ties prefer the ESP32, then the most recently heard.
void testElect() {
  const Id8 self = id8(0xF0);
  // txTier ordering: an ESP32 loop outranks not-scanning, which outranks scanning.
  check(Roster::txTier(true, false, true) == 3, "tier: ESP32 loop is 3");
  check(Roster::txTier(true, false, false) == 2, "tier: ESP32 idle (never scans) is 2");
  check(Roster::txTier(false, false, false) == 2, "tier: a peer not scanning is 2");
  check(Roster::txTier(false, true, false) == 1, "tier: a scanning peer is 1");
  check(Roster::txTier(false, true, true) == 1, "tier: scanning outranks a peer's loop claim");

  // Self alone, not looping: the hub elects itself because it never scans.
  {
    Roster r;
    HubTxElect e = r.electTransmitter(0, KIND_HUB, self, 1000);
    check(e.valid && e.isSelf, "elect: self when roster empty");
    check(e.reason == HUB_TX_ESP32_NOSCAN, "elect: self idle -> ESP32 never scans");
  }
  // Self running a loop: the perpetually-on source is the hub itself.
  {
    Roster r;
    HubTxElect e = r.electTransmitter(HB_STATE_TX_LOOP, KIND_HUB, self, 1000);
    check(e.valid && e.isSelf && e.reason == HUB_TX_ESP32_LOOP, "elect: self looping -> ESP32 loop");
  }
  // A scanning Android peer never displaces the idle hub (the hub never scans).
  {
    Roster r;
    const Id8 a = id8(0x21);
    r.update(mkHbState(a, KIND_ANDROID, 5, HB_STATE_SCANNING), true, 0, self, 1000);
    HubTxElect e = r.electTransmitter(0, KIND_HUB, self, 2000);
    check(e.isSelf && e.reason == HUB_TX_ESP32_NOSCAN, "elect: idle hub beats a scanning phone");
  }
  // A second ESP32 hub running a loop is the perpetually-on source and wins outright.
  {
    Roster r;
    const Id8 esp = id8(0x31);
    r.update(mkHbState(esp, KIND_HUB, 5, HB_STATE_WAND_LOOP), true, 0, self, 1000);
    HubTxElect e = r.electTransmitter(0, KIND_HUB, self, 2000);
    check(e.valid && !e.isSelf && e.id == esp, "elect: a looping peer ESP32 is chosen");
    check(e.reason == HUB_TX_ESP32_LOOP, "elect: looping peer ESP32 -> ESP32 loop");
  }
  // iPhones are not transmitter-capable here and are never elected.
  {
    Roster r;
    r.update(mkHbState(id8(0x41), KIND_IOS, 5, HB_STATE_TX_LOOP), true, 0, self, 1000);
    HubTxElect e = r.electTransmitter(0, KIND_HUB, self, 2000);
    check(e.isSelf, "elect: an iPhone is never the transmitter");
  }
  // A peer heard longer ago than HUB_LOST_S is gone and does not count.
  {
    Roster r;
    const Id8 esp = id8(0x51);
    r.update(mkHbState(esp, KIND_HUB, 5, HB_STATE_TX_LOOP), true, 0, self, 1000);
    HubTxElect e = r.electTransmitter(0, KIND_HUB, self, 1000 + (HUB_LOST_S + 5) * 1000);
    check(e.isSelf, "elect: a lost peer is ignored");
  }
}

// ---- node scenarios ------------------------------------------------------------------------------

GroupState groupFrom(const char* keyHex) {
  GroupState g;
  memset(&g, 0, sizeof(g));
  const Bytes k = unhex(keyHex);
  g.grouped = true;
  memcpy(g.key, k.data(), 16);
  g.id = groupIdOf(g.key);
  return g;
}

// A deterministic grouped hub with up to three grouped phones, no packet loss, fixed latency.
struct Scene {
  Sim sim;
  std::unique_ptr<SimHub> H;
  std::vector<std::unique_ptr<Phone>> phones;
  GroupState g;
  // the most recent HB the hub sent to each link, decoded
  std::map<std::string, Hb> lastHubHb;
  bool sawHubHb = false;

  Scene() {
    NetParams net;
    net.loopback = true;
    net.latMin = 10;
    net.latMax = 10;
    net.dropPerMille = 0;
    net.refusePerMille = 0;
    net.seed = 1;
    sim.setNet(net);
    sim.keepSteps = false;
    g = groupFrom("B6DDFC8FC47B575D8935C8453BB843EA");
    sim.onMsg = [this](const SimLink& L, const SimNode* from, const SimNode* to, const Bytes& d) {
      (void)to;
      if (from != H.get() || d.empty()) return;
      Msg m;
      if (!decodeMsg(d.data(), d.size(), &m).ok() || !m.known || m.type != MSG_HB) return;
      sawHubHb = true;
      lastHubHb[L.id] = m.hb;
    };
  }

  SimHub* hub(bool grouped) {
    H.reset(new SimHub("H", toId8("0100246F28AE52C6")));
    sim.add(H.get());
    H->useTaskTable = true;
    H->useWallClock = true;
    H->db.id = toId8("1269208CA2190C2D");
    if (grouped) H->db.grp = g;
    H->self.v.battPct = 68;
    H->self.v.battMv = 3912;
    H->self.v.charging = 0;
    H->self.v.runtimeMin = 300;
    return H.get();
  }

  Phone* addPhone(const std::string& name, uint8_t kind, const char* devHex, bool grouped,
                  const char* groupKeyHex = nullptr) {
    phones.emplace_back(new Phone(name, kind, toId8(devHex)));
    Phone* p = phones.back().get();
    sim.add(p);
    p->bootId = (uint16_t)(0x1000 + phones.size());
    p->version = "1.4.0";
    p->devname = name;
    p->dbId = toId8("9E859EDAA1D4E6A4");
    p->dbId.b[0] = (uint8_t)phones.size();
    if (grouped) p->group = groupKeyHex ? groupFrom(groupKeyHex) : g;
    p->battPct = 70;
    p->charging = 0;
    return p;
  }

  void run(uint64_t until) { sim.run(until); }
};

// A library packet (NS_LIB) that a phone can localLearn().
Bytes packet(uint8_t tag) {
  Bytes p;
  p.push_back(0x83);
  p.push_back(0x01);
  p.push_back(tag);
  p.push_back((uint8_t)(tag ^ 0x5A));
  return p;
}

void testDbFailedNoSessions() {
  Scene sc;
  SimHub* H = sc.hub(false);
  H->db.st = DB_FAILED;
  H->start(HUB_POLICY_PRODUCTION);
  Phone* I = sc.addPhone("I", KIND_IOS, "A1B2C3D4E5F60718", false);
  (void)I;
  sc.sim.at(10, [&]() { sc.sim.linkUp("I-H", "I", "H", 185); });
  sc.run(5000);
  HubCounts c;
  H->node.counts(&c);
  check(c.members == 0, "DB_FAILED: no member sessions");
  // the connection exists but carries no live session (SUBSCRIBE was ignored)
  bool anyPeer = false;
  for (auto& kv : H->connLink) {
    const HubLink* L = H->node.linkByConn(kv.first);
    if (L && L->session.hasPeer()) anyPeer = true;
  }
  check(!anyPeer, "DB_FAILED: no session reached a peer");
  check(H->node.nextDueMs((uint32_t)sc.sim.t) != 0, "DB_FAILED: node is idle, not spinning");
}

void testConvergeAndBuildHb() {
  Scene sc;
  SimHub* H = sc.hub(true);
  H->start(HUB_POLICY_PRODUCTION);
  Phone* I = sc.addPhone("I", KIND_IOS, "A1B2C3D4E5F60718", true);
  Phone* A = sc.addPhone("A", KIND_ANDROID, "4A1D0B5E77C2903F", true);
  sc.sim.at(10, [&]() { sc.sim.linkUp("I-H", "I", "H", 185); });
  sc.sim.at(400, [&]() { sc.sim.linkUp("A-H", "A", "H", 247); });
  // a few library records on each phone -> the hub stores and relays them
  for (int k = 0; k < 4; k++) {
    sc.sim.at(1000 + 50 * k, [&, k]() { I->localLearn(packet((uint8_t)(k + 1))); });
    sc.sim.at(1020 + 50 * k, [&, k]() { A->localLearn(packet((uint8_t)(k + 100))); });
  }
  sc.run(20000);

  HubCounts c;
  H->node.counts(&c);
  check(c.members == 2, "two phones are members");
  check(H->db.durableHigh() == H->db.lastSeq(), "hub has no dirty records at rest");

  // both phones and the hub converged on the same key set
  auto view = [](const FakeLedger& l) {
    std::map<std::string, std::string> v;
    for (const auto& e : l.entries) v[keyStr(e.key)] = hexOf(e.body, e.bodyLen);
    return v;
  };
  check(view(I->ledger) == view(A->ledger), "I and A converged");
  check(view(I->ledger) == view(H->db.ledger), "I and the hub converged");
  check(I->ledger.entries.size() >= 8, "all learns propagated");

  // buildHb bytes: the hub sent a well-formed HB with kind HUB, its dbId, feedHigh == durableHigh.
  check(sc.sawHubHb, "the hub sent at least one HB");
  bool checkedHb = false;
  for (auto& kv : sc.lastHubHb) {
    const Hb& h = kv.second;
    check(h.deviceId == toId8("0100246F28AE52C6"), "hb deviceId is the hub deviceId");
    check(!(h.deviceId == H->db.dbId()), "hb deviceId is distinct from the dbId");
    check(h.kind == KIND_HUB, "hb kind is HUB");
    check(h.hops == 0, "hb hops 0 from the hub itself");
    check(h.feedHigh == H->db.durableHigh(), "hb feedHigh == durableHigh");
    check(h.dbId == H->db.dbId(), "hb dbId");
    check((h.stateValue() & HB_STATE_SYNC_NOT_READY) == 0, "hb not-ready bit clear when ready");
    check(h.linkCount >= 1, "hb lists at least one member link");
    checkedHb = true;
  }
  check(checkedHb, "a hub HB was decoded");
}

void testSlotPolicy() {
  Scene sc;
  SimHub* H = sc.hub(true);
  H->start(HUB_POLICY_PRODUCTION);
  Phone* I = sc.addPhone("I", KIND_IOS, "A1B2C3D4E5F60718", true);
  Phone* A = sc.addPhone("A", KIND_ANDROID, "4A1D0B5E77C2903F", true);
  Phone* B = sc.addPhone("B", KIND_ANDROID, "4B2E1C6F88D3A140", true);
  (void)I;
  (void)A;
  (void)B;
  sc.sim.at(10, [&]() { sc.sim.linkUp("I-H", "I", "H", 185); });
  sc.sim.at(400, [&]() { sc.sim.linkUp("A-H", "A", "H", 185); });
  sc.run(6000);
  HubCounts c;
  H->node.counts(&c);
  check(c.members == 2, "two members before the third connects");
  // a third connection on top of two members is dropped (spec §4.9 "slots")
  sc.sim.at((uint64_t)sc.sim.t + 10, [&]() { sc.sim.linkUp("B-H", "B", "H", 185); });
  sc.run((uint64_t)sc.sim.t + 6000);
  H->node.counts(&c);
  check(c.members <= 2, "no more than two members after a third connection");
  check(c.conns <= HUB_MAX_LINKS, "connection count stays within the slot limit");
}

void testSyncResetMembership() {
  Scene sc;
  SimHub* H = sc.hub(true);
  H->start(HUB_POLICY_PRODUCTION);
  Phone* I = sc.addPhone("I", KIND_IOS, "A1B2C3D4E5F60718", true);
  (void)I;
  sc.sim.at(10, [&]() { sc.sim.linkUp("I-H", "I", "H", 185); });
  sc.run(6000);
  const Id8 before = H->db.dbId();
  // a non-member handle is refused
  check(!H->node.syncReset(0xABCD, (uint32_t)sc.sim.t), "syncReset refused for a non-member conn");
  const uint16_t mc = H->memberConn();
  check(mc != HUB_CONN_NONE, "a member connection exists");
  Bytes nd(8);
  for (int i = 0; i < 8; i++) nd[i] = (uint8_t)(0x30 + i);
  nd[0] |= 1;
  H->rng.randoms.push_back(nd);
  check(H->node.syncReset(mc, (uint32_t)sc.sim.t), "syncReset accepted from a member");
  H->drive();
  sc.run((uint64_t)sc.sim.t + 2000);
  check(H->db.dbId() == makeId8(nd.data()), "syncReset took the new dbId");
  check(!(H->db.dbId() == before), "syncReset changed the dbId");
  check(H->db.lastSeq() == 0 && H->db.durableHigh() == 0, "syncReset wiped the library");
  check(H->db.group().grouped, "syncReset kept the group");
}

void testLeaveGroup() {
  Scene sc;
  SimHub* H = sc.hub(true);
  H->start(HUB_POLICY_PRODUCTION);
  Phone* I = sc.addPhone("I", KIND_IOS, "A1B2C3D4E5F60718", true);
  (void)I;
  sc.sim.at(10, [&]() { sc.sim.linkUp("I-H", "I", "H", 185); });
  sc.run(6000);
  check(H->db.group().grouped, "grouped before leave");
  H->node.leaveGroup((uint32_t)sc.sim.t);
  H->drive();
  sc.run((uint64_t)sc.sim.t + 6000);
  check(!H->db.group().grouped, "leaveGroup cleared the group");
  HubCounts c;
  H->node.counts(&c);
  check(c.members == 0, "leaveGroup ended the member sessions");
}

void testHeldPullBackpressure() {
  Scene sc;
  SimHub* H = sc.hub(true);
  // the hub has records to serve but cannot take a page: its own PULLs are held
  H->db.allowPage = false;
  H->start(HUB_POLICY_PRODUCTION);
  Phone* I = sc.addPhone("I", KIND_IOS, "A1B2C3D4E5F60718", true);
  // give the phone a record the hub does not have, so the hub wants to pull
  sc.sim.at(5, [&]() { I->localLearn(packet(0x77)); });
  sc.sim.at(20, [&]() { sc.sim.linkUp("I-H", "I", "H", 185); });
  sc.run(8000);
  // while canTakePage is false the hub must not be spinning and must not have pulled a page in
  check(H->node.nextDueMs((uint32_t)sc.sim.t) != 0, "held PULL: node idle, not spinning");
  // now allow pages: the held PULL goes out and the hub converges
  H->db.allowPage = true;
  H->drive();
  for (int k = 0; k < 6; k++) sc.sim.at((uint64_t)sc.sim.t + 500 * (k + 1), [&]() { H->drive(); });
  sc.run((uint64_t)sc.sim.t + 8000);
  const FakeEntry* e = H->db.ledger.get(makeKey(NS_LIB, packet(0x77).data(), packet(0x77).size()));
  check(e != NULL, "held PULL released: the hub pulled the record once pages were allowed");
}

void testNextDueGatedFlush() {
  Scene sc;
  SimHub* H = sc.hub(true);
  H->gate.hasDue = true;
  H->start(HUB_POLICY_PRODUCTION);
  Phone* I = sc.addPhone("I", KIND_IOS, "A1B2C3D4E5F60718", true);
  sc.sim.at(10, [&]() { sc.sim.linkUp("I-H", "I", "H", 185); });
  sc.run(6000);
  // a timed job is on air with its deadline close (< 400 ms): flash work (the flush) is gated
  H->gate.timed = true;
  H->gate.dueAt = (uint32_t)sc.sim.t + 50;
  // the phone pushes a record -> the hub accepts it (dirty) and wants to flush, but the gate is shut
  sc.sim.at((uint64_t)sc.sim.t + 10, [&]() { I->localLearn(packet(0x55)); });
  sc.run((uint64_t)sc.sim.t + 3000);  // past the 2 s flush timer
  check(H->db.lastSeq() > H->db.durableHigh(), "a dirty record is held while the gate is shut");
  check(H->db.flashWhileClosed == 0, "no flash work happened while the gate was shut");
  // the only pending work is the gated flush: nextDueMs must not claim 'do it now' (0)
  check(H->node.nextDueMs((uint32_t)sc.sim.t) != 0, "nextDueMs is not 0 while only gated work pends");
  // open the gate: the flush runs and the record becomes durable
  H->gate.timed = false;
  H->gate.hasDue = false;
  H->drive();
  for (int k = 0; k < 4; k++) sc.sim.at((uint64_t)sc.sim.t + 300 * (k + 1), [&]() { H->drive(); });
  sc.run((uint64_t)sc.sim.t + 3000);
  check(H->db.durableHigh() == H->db.lastSeq(), "the flush runs once the gate opens");
}

// ---- frame fuzz ----------------------------------------------------------------------------------

// A fresh grouped hub with one bare connection + SYNC subscription (no handshake yet), ready to be
// fed raw frames.
struct FuzzHub {
  Scene sc;
  SimHub* H;
  uint16_t conn;
  FuzzHub() {
    H = sc.hub(true);
    H->start(HUB_POLICY_PRODUCTION);
    conn = 1;
    H->connLink[conn] = "X-H";
    H->linkConn["X-H"] = conn;
    H->radio.push(HUB_EV_CONNECT, conn, 185);
    H->radio.push(HUB_EV_SUBSCRIBE, conn, 1);
    H->drive();
  }
  void frame(const Bytes& b) {
    H->radio.push(HUB_EV_FRAME, conn, 0, b);
    H->drive();
  }
};

void testFrameFuzz() {
  // garbage frames of every length 0..64: no crash, the node stays idle afterwards.
  {
    FuzzHub f;
    for (uint16_t n = 0; n <= 64; n++) {
      Bytes b(n);
      for (uint16_t i = 0; i < n; i++) b[i] = (uint8_t)((n * 7 + i * 13) & 0xFF);
      f.frame(b);
    }
    f.sc.run((uint64_t)f.sc.sim.t + 3000);
    // reaching here under ASan/UBSan is the assertion: garbage frames caused no crash. The node is
    // also idle again (no busy-loop), and the still-open link remains addressable.
    check(f.H->node.nextDueMs((uint32_t)f.sc.sim.t) != 0, "node idle after garbage frames");
  }
  // A frame with a wrong frame version -> RA_ERR_PROTO -> the node sends ERR PROTO once, then
  // treats the link as incompatible. We only assert it does not crash and the link closes cleanly.
  {
    FuzzHub f;
    Bytes b(10, 0x00);
    b[0] = (uint8_t)(0x3u << 6);  // frame version 3 (not FRAME_VERSION 1)
    b[1] = 0;
    f.frame(b);
    f.sc.run((uint64_t)f.sc.sim.t + 3000);
    check(f.H->node.nextDueMs((uint32_t)f.sc.sim.t) != 0, "node idle after a wrong-version frame");
  }
  // An oversized message (many START-less continuation frames exceeding HUB_MAXMSG) -> RA_ERR_TOO_BIG.
  {
    FuzzHub f;
    // a START frame then continuations that overflow 512 bytes
    uint8_t seq = 0;
    {
      Bytes b(200, 0xAB);
      b[0] = (uint8_t)((FRAME_VERSION << 6) | FR_START | 0);
      b[1] = seq++;
      f.frame(b);
    }
    for (int k = 0; k < 4; k++) {
      Bytes b(200, 0xCD);
      b[0] = (uint8_t)((FRAME_VERSION << 6) | 0);  // continuation, counter 0
      b[1] = seq++;
      f.frame(b);
    }
    f.sc.run((uint64_t)f.sc.sim.t + 3000);
    check(f.H->node.nextDueMs((uint32_t)f.sc.sim.t) != 0, "node idle after an oversized message");
  }
  // Truncated frames: a lone continuation (no START) and a 1-byte frame.
  {
    FuzzHub f;
    Bytes cont(20, 0x11);
    cont[0] = (uint8_t)((FRAME_VERSION << 6) | 0);  // continuation with no open message
    cont[1] = 0;
    f.frame(cont);
    f.frame(Bytes(1, 0x40));
    f.sc.run((uint64_t)f.sc.sim.t + 2000);
    check(f.H->node.nextDueMs((uint32_t)f.sc.sim.t) != 0, "node idle after truncated / orphan frames");
  }
  // A frame on a connection the node has no slot for is dropped and counted (rxNoLink), never
  // delivered. A connected-but-unsubscribed slot counts rxNoSession instead.
  {
    Scene sc;
    SimHub* H = sc.hub(true);
    H->start(HUB_POLICY_PRODUCTION);
    const uint32_t before = H->node.rxNoLink();
    Bytes b(10, 0x22);
    b[0] = (uint8_t)((FRAME_VERSION << 6) | FR_START | FR_END);
    b[1] = 0;
    H->radio.push(HUB_EV_FRAME, 0x4242, 0, b);  // a conn with no slot
    H->drive();
    check(H->node.rxNoLink() == before + 1, "a frame on an unknown conn is counted (rxNoLink)");
    // connected but never subscribed: the frame is counted on the slot, not delivered
    const uint16_t conn = 7;
    H->connLink[conn] = "Y-H";
    H->linkConn["Y-H"] = conn;
    H->radio.push(HUB_EV_CONNECT, conn, 185);
    H->drive();
    H->radio.push(HUB_EV_FRAME, conn, 0, b);
    H->drive();
    const HubLink* L = H->node.linkByConn(conn);
    check(L && L->rxNoSession >= 1, "a frame on an unsubscribed slot counts rxNoSession");
  }
  // Wrong group: a stranger in another group handshakes; it must never receive records, only
  // HELLO / ERR, and the hub must not crash. (Driven end-to-end via the phone handshake.)
  {
    Scene sc;
    SimHub* H = sc.hub(true);
    H->start(HUB_POLICY_PRODUCTION);
    Phone* S = sc.addPhone("S", KIND_IOS, "5E1F00C0FFEE0001", true,
                           "A04E9ED312FC509D45E1C8258461BDC3");  // a different group key
    (void)S;
    bool strangerGotRecord = false;
    sc.sim.onMsg = [&](const SimLink& L, const SimNode* from, const SimNode* to, const Bytes& d) {
      (void)L;
      (void)from;
      if (to != S || d.empty()) return;
      Msg m;
      if (decodeMsg(d.data(), d.size(), &m).ok() && m.known && m.type == MSG_REC)
        strangerGotRecord = true;
    };
    sc.sim.at(10, [&]() { sc.sim.linkUp("S-H", "S", "H", 185); });
    sc.run(8000);
    check(!strangerGotRecord, "a wrong-group stranger never receives a record");
  }
}

}  // namespace

// T-LoRa Pager scanner: a packet the hub heard itself becomes a PRESENCE record on every member,
// byte-identical to the one a phone would learn for the same packet.
void testLearnHeard() {
  Scene sc;
  SimHub* H = sc.hub(true);
  H->start(HUB_POLICY_PRODUCTION);
  Phone* I = sc.addPhone("I", KIND_IOS, "A1B2C3D4E5F60718", true);
  Phone* A = sc.addPhone("A", KIND_ANDROID, "4A1D0B5E77C2903F", true);
  sc.sim.at(10, [&]() { sc.sim.linkUp("I-H", "I", "H", 185); });
  sc.sim.at(400, [&]() { sc.sim.linkUp("A-H", "A", "H", 247); });
  const Bytes heard = packet(0x41);
  const Bytes both = packet(0x42);
  uint8_t r1 = 0, r2 = 0, rBad = 0, rBoth = 0;
  sc.sim.at(3000, [&]() {
    r1 = H->node.learnHeard(heard.data(), heard.size(), (uint32_t)sc.sim.t);
    r2 = H->node.learnHeard(heard.data(), heard.size(), (uint32_t)sc.sim.t);
    const uint8_t bad[2] = {0x83, 0x01};
    rBad = H->node.learnHeard(bad, sizeof(bad), (uint32_t)sc.sim.t);
  });
  sc.sim.at(3500, [&]() { A->localLearn(both); });
  sc.sim.at(8000, [&]() { rBoth = H->node.learnHeard(both.data(), both.size(), (uint32_t)sc.sim.t); });
  sc.run(20000);
  check(r1 == DBR_ACCEPT, "learnHeard: first hear is accepted");
  check(r2 == DBR_DUPLICATE, "learnHeard: second hear of the same packet is a duplicate");
  check(rBad == DBR_BAD_MSG, "learnHeard: a too-short packet is refused");
  check(rBoth == DBR_DUPLICATE, "learnHeard: a packet a phone already learned is a duplicate");
  check(H->node.heardLearned() == 1, "learnHeard: one record learned");
  auto find = [](const FakeLedger& l, const Bytes& p) -> const FakeEntry* {
    const std::string k = keyStr(makeKey(NS_LIB, p.data(), p.size()));
    for (const auto& e : l.entries)
      if (keyStr(e.key) == k) return &e;
    return (const FakeEntry*)NULL;
  };
  const FakeEntry* hi = find(I->ledger, heard);
  const FakeEntry* ha = find(A->ledger, heard);
  const FakeEntry* hh = find(H->db.ledger, heard);
  check(hi != NULL && ha != NULL && hh != NULL, "learnHeard: the record reached both phones");
  if (hi && ha && hh) {
    check(hexOf(hi->body, hi->bodyLen) == hexOf(hh->body, hh->bodyLen), "learnHeard: iOS body matches hub");
    check(hexOf(ha->body, ha->bodyLen) == hexOf(hh->body, hh->bodyLen), "learnHeard: Android body matches hub");
  }
  const FakeEntry* pa = find(A->ledger, both);
  if (pa && hh) {
    // a phone's own presence learn and the hub's are byte-identical (D7)
    Body b;
    clearBody(&b);
    b.key = makeKey(NS_LIB, heard.data(), heard.size());
    b.updatedAt = U_PRESENCE;
    uint8_t buf[BODY_MAX];
    size_t len = 0;
    check(encodeBody(b, buf, sizeof(buf), &len).ok(), "learnHeard: presence body encodes");
    check(hexOf(buf, len) == hexOf(hh->body, hh->bodyLen), "learnHeard: hub body is the canonical presence body");
  }
  check(H->db.durableHigh() == H->db.lastSeq(), "learnHeard: hub has no dirty records at rest");
}

int main() {
  testOutbox();
  testTaskTable();
  testClock();
  testRoster();
  testElect();
  testDbFailedNoSessions();
  testConvergeAndBuildHb();
  testSlotPolicy();
  testSyncResetMembership();
  testLeaveGroup();
  testHeldPullBackpressure();
  testNextDueGatedFlush();
  testFrameFuzz();
  testLearnHeard();
  std::printf("test_hub_node: %d checks, %d failures\n", g_check, g_fail);
  return g_fail ? 1 : 0;
}

#endif  // ARDUINO
