// The hub node's P2 gate (docs/SYNC_P2_FIRMWARE_PLAN.md §5.13 items 1 and 2):
//
//   replay    every golden transcript in tools/sync/transcripts re-run as a whole simulation
//             (hub_sim.h): H is a real HubNode (HUB_POLICY_TRANSCRIPT, FakeHubDb seeded from
//             nodes.H, the transcript's nonces, a clock that reads clockBaseMs + t once known),
//             the phones are the C++ stand-ins, X / Y / Z send the transcript's raw messages. The
//             produced step list must equal the transcript's (notes excluded): every msg (link,
//             gen, from, to, type, hex, frames), state, apply, durable, group, foreign, disconnect,
//             timer, ingest, gap and local step in order; then every final node state.
//   loopback  the same scenarios, and randomised ones, over a lossy network with random per-frame
//             latency, refused notifies, auto-relink, hub reboots, sync_reset, strangers and timed
//             jobs; the invariants of plan §5.13 item 2 are checked on every message, and the
//             ledgers must converge.
//
//   ./build/test_hub_replay <tools/sync dir> [seeds]       (exit 1 on any failure)
//
// Host only (C++17): PlatformIO builds every source under the sketch folder, so this file is empty
// when ARDUINO is defined.
#ifndef ARDUINO

#include <dirent.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <string>
#include <vector>

#include "hub_sim.h"

using namespace hubsim;
using jmini::Value;

namespace {

int g_failures = 0;
int g_checks = 0;

void fail(const std::string& s) {
  g_failures++;
  if (g_failures <= 40) std::printf("FAIL %s\n", s.c_str());
}

void check(bool ok, const std::string& what) {
  g_checks++;
  if (!ok) fail(what);
}

const std::vector<std::string>& internalReasons() {
  static const std::vector<std::string> r = {"foreign",  "auth_timeout", "auth_deadline", "page_timeout",
                                             "left_group", "db_reset",   "stale",         "slots",
                                             "deadline", "unsubscribed"};
  return r;
}
bool isInternal(const std::string& reason) {
  for (auto& x : internalReasons())
    if (x == reason) return true;
  return false;
}

// ---- one transcript as a simulation ------------------------------------------------------------------
struct Driver {
  Value j;
  Sim sim;
  std::vector<std::unique_ptr<SimNode>> owned;
  SimHub* hub = nullptr;
  std::map<std::pair<uint32_t, uint32_t>, int> evtRssi;
  std::map<std::string, Hb> firstHb;
  uint8_t policy = HUB_POLICY_TRANSCRIPT;

  explicit Driver(const Value& tj, const NetParams& net = NetParams(), uint8_t pol = HUB_POLICY_TRANSCRIPT)
      : j(tj), policy(pol) {
    sim.setNet(net);
    sim.base = j["clockBaseMs"].asInt();
    if (!net.loopback) sim.net.latMs = (uint32_t)j["latencyMs"].asInt();
    scanMessages();
    build();
    pushStimuli();
  }

  void scanMessages() {
    for (const auto& st : j["steps"].a) {
      if (st["ev"].asStr() != "msg") continue;
      const Bytes data = unhex(st["hex"].asStr());
      Msg m;
      if (!decodeMsg(data.data(), data.size(), &m).ok() || !m.known) continue;
      if (m.type == MSG_HB && m.hb.hops == 0 && !firstHb.count(st["from"].asStr())) firstHb[st["from"].asStr()] = m.hb;
      if (m.type == MSG_EVT) {
        const auto key = std::make_pair(m.evt.epoch, m.evt.seq);
        if (!evtRssi.count(key)) evtRssi[key] = m.evt.hasRssi ? m.evt.rssi : -60;
      }
    }
  }

  static GroupState groupOf(const Value& n) {
    GroupState g;
    memset(&g, 0, sizeof(g));
    if (n.has("groupKey") && !n["groupKey"].isNull()) {
      g.grouped = true;
      g.id = toId8(n["groupId"].asStr());
      const Bytes k = unhex(n["groupKey"].asStr());
      memcpy(g.key, k.data(), 16);
    }
    return g;
  }

  void build() {
    for (const auto& kv : j["nodes"].o) {
      const std::string& name = kv.first;
      const Value& n = kv.second;
      const Id8 id = toId8(n["deviceId"].asStr());
      const uint8_t kind = (uint8_t)n["kind"].asInt();
      if (n.has("scripted") && n["scripted"].asBool()) {
        owned.emplace_back(new ScriptedNode(name, kind, id));
        sim.add(owned.back().get());
        continue;
      }
      const Hb* hb = firstHb.count(name) ? &firstHb[name] : nullptr;
      if (kind == KIND_HUB) {
        SimHub* h = new SimHub(name, id);
        owned.emplace_back(h);
        sim.add(h);
        hub = h;
        h->bootIdV = (uint16_t)n["bootId"].asInt();
        h->version = n["version"].isNull() ? "" : n["version"].asStr();
        h->devname = n["name"].isNull() ? "" : n["name"].asStr();
        h->db.id = toId8(n["dbId"].asStr());
        h->db.grp = groupOf(n);
        for (const auto& e : n["ledger"].a) {
          const Bytes b = unhex(e["b"].asStr());
          const bool hasF = !e["f"].isNull();
          h->db.seedEntry(b.data(), b.size(), (uint32_t)e["s"].asInt(), hasF, hasF ? toId8(e["f"].asStr()) : zeroId8());
        }
        h->db.seedDone((uint32_t)n["nextSyncSeq"].asInt(), (uint32_t)n["durableHigh"].asInt());
        for (const auto& p : n["peers"].o)
          h->db.seedPeer(toId8(p.first), toId8(p.second["dbId"].asStr()), (uint32_t)p.second["wm"].asInt(),
                         p.second["excludeOk"].asBool());
        h->tclock.known = n["clockKnown"].asBool();
        if (hb) {
          h->self.v.battPct = hb->battPctValue();
          h->self.v.battMv = hb->battMvValue();
          h->self.v.charging = hb->chargingValue();
          h->self.v.runtimeMin = hb->runtimeMinValue();
          h->self.v.state = hb->stateValue();
        }
        for (const auto& x : j["nonces"].a) {
          if (x["node"].asStr() != name) continue;
          auto& dq = h->rng.nonces[x["link"].asStr() + "|" + std::to_string(x["gen"].asInt())];
          for (const auto& nn : x["nonces"].a) dq.push_back(unhex(nn.asStr()));
        }
        h->start(policy);
        continue;
      }
      Phone* p = new Phone(name, kind, id);
      owned.emplace_back(p);
      sim.add(p);
      p->bootId = (uint16_t)n["bootId"].asInt();
      p->version = n["version"].isNull() ? "" : n["version"].asStr();
      p->devname = n["name"].isNull() ? "" : n["name"].asStr();
      p->dbId = toId8(n["dbId"].asStr());
      p->group = groupOf(n);
      p->clockKnown = n["clockKnown"].asBool();
      for (const auto& e : n["ledger"].a) {
        const Bytes b = unhex(e["b"].asStr());
        const bool hasF = !e["f"].isNull();
        p->ledger.restore(b.data(), b.size(), (uint32_t)e["s"].asInt(), hasF, hasF ? toId8(e["f"].asStr()) : zeroId8());
      }
      p->ledger.nextSyncSeq = (uint32_t)n["nextSyncSeq"].asInt();
      p->durableHigh = (uint32_t)n["durableHigh"].asInt();
      for (const auto& pp : n["peers"].o) {
        PeerState* ps = p->peer(toId8(pp.first));
        ps->dbId = toId8(pp.second["dbId"].asStr());
        ps->wm = (uint32_t)pp.second["wm"].asInt();
        ps->excludeOk = pp.second["excludeOk"].asBool();
      }
      if (hb) {
        p->battPct = hb->battPctValue();
        p->battMv = hb->battMvValue();
        p->charging = hb->chargingValue();
        p->runtimeMin = hb->runtimeMinValue();
        p->stateBits = hb->stateValue();
        if (hb->hasHubAirAgoS) {
          p->hasHubAirAgo = true;
          p->hubAirAgo = hb->hubAirAgoS;
        }
      }
      if (n.has("ringCap") && !n["ringCap"].isNull()) p->ringCap = (size_t)n["ringCap"].asInt();
      if (n.has("epoch") && !n["epoch"].isNull()) p->epoch = (uint32_t)n["epoch"].asInt();
    }
  }

  Phone* phone(const std::string& name) { return static_cast<Phone*>(sim.nodes[name]); }

  // The scenario's own sim.at() calls, recovered from the steps they logged (pushed first so they
  // win ties, as in the generator).
  void pushStimuli() {
    for (const auto& st : j["steps"].a) {
      const uint64_t t = (uint64_t)st["t"].asInt();
      const std::string ev = st["ev"].asStr();
      if (ev == "link_up") {
        const std::string lid = st["link"].asStr(), c = st["central"].asStr(), p = st["peripheral"].asStr();
        const uint16_t mtu = (uint16_t)st["mtu"].asInt();
        sim.at(t, [this, lid, c, p, mtu]() { sim.linkUp(lid, c, p, mtu); });
      } else if (ev == "link_down") {
        const std::string reason = st["reason"].asStr();
        if (isInternal(reason)) continue;
        const std::string lid = st["link"].asStr();
        sim.at(t, [this, lid, reason]() { sim.linkDown(lid, reason); });
      } else if (ev == "msg" && st["by"].asStr() == "script") {
        const std::string lid = st["link"].asStr(), from = st["from"].asStr();
        const Bytes data = unhex(st["hex"].asStr());
        sim.at(t, [this, lid, from, data]() { static_cast<ScriptedNode*>(sim.nodes[from])->sendRaw(lid, data); });
      } else if (ev == "local") {
        const std::string node = st["node"].asStr(), op = st["op"].asStr();
        if (op == "sync_reset") {
          const Bytes db = unhex(st["dbId"].asStr());
          sim.at(t, [this, node, db]() { hubReset(node, db); });
        } else if (op == "edit") {
          const std::string cls = st["cls"].asStr();
          const Bytes b = unhex(st["bodyHex"].asStr());
          sim.at(t, [this, node, cls, b]() {
            Body body;
            if (!decodeBody(b.data(), b.size(), &body, NULL).ok()) {
              fail("edit body does not decode");
              return;
            }
            phone(node)->localEdit(cls, body);
          });
        } else if (op == "learn") {
          const std::string key = st["key"].asStr();
          const Bytes packet = unhex(key.substr(key.find(':') + 1));
          sim.at(t, [this, node, packet]() { phone(node)->localLearn(packet); });
        } else if (op == "heard") {
          const Bytes packet = unhex(st["packet"].asStr());
          const auto k = std::make_pair((uint32_t)st["epoch"].asInt(), (uint32_t)st["seq"].asInt());
          const int rssi = evtRssi.count(k) ? evtRssi[k] : -60;
          sim.at(t, [this, node, packet, rssi]() { phone(node)->originate(packet, rssi); });
        } else if (op == "service_restart") {
          const uint16_t boot = (uint16_t)st["bootId"].asInt();
          sim.at(t, [this, node, boot]() { phone(node)->restartService(boot); });
        } else {
          fail("unknown local op " + op);
        }
      }
    }
  }

  void hubReset(const std::string& node, const Bytes& db) {
    Value s = sim.step("local");
    s.set("node", vS(node));
    s.set("op", vS("sync_reset"));
    s.set("dbId", vS(hexOf(db)));
    sim.log(s);
    hub->rng.randoms.push_back(db);
    const uint16_t conn = hub->memberConn();
    if (!hub->node.syncReset(conn, (uint32_t)sim.t)) fail(j["name"].asStr() + ": syncReset refused");
    hub->drive();
  }

  void run(uint64_t extra = 0) { sim.run((uint64_t)j["final"]["t"].asInt() + extra); }

  std::string stepMismatch() const {
    std::vector<const Value*> want;
    for (const auto& st : j["steps"].a)
      if (st["ev"].asStr() != "note") want.push_back(&st);
    const auto& got = sim.steps;
    for (size_t i = 0; i < std::max(want.size(), got.size()); i++) {
      if (i >= got.size()) return "step " + std::to_string(i) + ": got <end>, want " + jmini::dump(*want[i]);
      if (i >= want.size()) return "step " + std::to_string(i) + ": got " + jmini::dump(got[i]) + ", want <end>";
      const Value& g = got[i];
      Value sub = Value::obj();
      for (const auto& kv : g.o) {
        const Value* w = want[i]->find(kv.first);
        sub.set(kv.first, w ? *w : Value::str("<missing>"));
      }
      // every transcript field must be produced, except the step index and the generator's
      // annotations (who built a message, its decoded fields)
      for (const auto& kv : want[i]->o) {
        if (kv.first == "i" || kv.first == "by" || kv.first == "fields" || kv.first == "decodeError") continue;
        if (!g.find(kv.first))
          return "step " + std::to_string(i) + ": field " + kv.first + " not produced\n  got:  " + jmini::dump(g) +
                 "\n  want: " + jmini::dump(*want[i]);
      }
      if (!jmini::equal(g, sub)) {
        std::string ctx;
        for (size_t k = i >= 3 ? i - 3 : 0; k < i; k++) ctx += "\n  ok:   " + jmini::dump(got[k]);
        return "step " + std::to_string(i) + ctx + "\n  got:  " + jmini::dump(g) + "\n  want: " + jmini::dump(sub);
      }
    }
    return std::string();
  }

  Value finalOf(const std::string& name) {
    SimNode* n = sim.nodes[name];
    if (n->isHub()) return static_cast<SimHub*>(n)->finalJson();
    return static_cast<Phone*>(n)->finalJson();
  }

  std::vector<std::string> finalMismatches() {
    std::vector<std::string> out;
    for (const auto& kv : j["final"]["nodes"].o) {
      const Value got = finalOf(kv.first);
      for (const auto& f : kv.second.o) {
        const Value* g = got.find(f.first);
        if (!g || !jmini::equal(*g, f.second))
          out.push_back(kv.first + "." + f.first + "\n  got:  " + (g ? jmini::dump(*g) : "<missing>") +
                        "\n  want: " + jmini::dump(f.second));
      }
    }
    return out;
  }
};

std::vector<std::string> listTranscripts(const std::string& dir) {
  std::vector<std::string> out;
  DIR* d = opendir(dir.c_str());
  if (!d) return out;
  while (dirent* e = readdir(d)) {
    const std::string n = e->d_name;
    if (n.size() > 5 && n.substr(n.size() - 5) == ".json") out.push_back(dir + "/" + n);
  }
  closedir(d);
  std::sort(out.begin(), out.end());
  return out;
}

bool hasHub(const Value& j) {
  for (const auto& kv : j["nodes"].o)
    if (kv.second["kind"].asInt() == KIND_HUB && !(kv.second.has("scripted") && kv.second["scripted"].asBool()))
      return true;
  return false;
}

// ---- 1. the replay ---------------------------------------------------------------------------------
int replayAll(const std::vector<std::string>& paths) {
  int hubTranscripts = 0;
  for (const auto& path : paths) {
    const Value j = jmini::parseFile(path);
    const std::string name = j["name"].asStr();
    const bool withHub = hasHub(j);
    if (withHub) hubTranscripts++;
    Driver d(j);
    d.run();
    for (auto& e : d.sim.errors) fail(name + ": " + e);
    const std::string m = d.stepMismatch();
    check(m.empty(), name + " steps: " + m);
    for (auto& f : d.finalMismatches()) fail(name + " final " + f);
    if (m.empty() && d.sim.errors.empty())
      std::printf("  replay %-32s %3zu steps%s\n", name.c_str(), d.sim.steps.size(), withHub ? "  (hub)" : "");
  }
  return hubTranscripts;
}

// ---- 2. loopback -------------------------------------------------------------------------------------
// H (HUB_POLICY_PRODUCTION, TaskTable, HubWallClock, a gated FakeHubDb) with the stand-in iPhone I
// and Android A over a lossy network: per-frame random latency, frame drops, refused notifies,
// random MTUs, links that drop and relink, hub reboots (clean: flushNow first; or a crash that keeps
// only what was flushed), sync_reset, timed jobs on the scripted TxGate, RX overflows, a stranger
// from another group, the I-A direct link (triangle), Android events through the hub. After the
// active phase the network goes quiet (no drops, no jobs, every link wanted up) and every ledger must
// converge, and every event A originated must have reached I.
struct LoopOpts {
  uint32_t seed = 1;
  bool hubGrouped = true;  // false: the first grouped phone hands the key over (TOFU)
  bool triangle = false;
  bool stranger = false;
  bool reboots = false;
  bool resets = false;
  bool timedJobs = false;
  bool rxOverflow = false;
  bool evtFlood = false;
  uint32_t activeMs = 90000;
  uint32_t quietMs = 240000;
  uint32_t dropPerMille = 10;
  uint32_t refusePerMille = 20;
  uint32_t latMin = 5;
  uint32_t latMax = 80;
};

struct LoopStats {
  uint64_t msgs = 0, hubMsgs = 0, hubFrames = 0, liveFwd = 0, pageRecs = 0, pageEnds = 0, evtRelays = 0;
  uint64_t edits = 0, learns = 0, events = 0, toggles = 0, reboots = 0, crashes = 0, resets = 0, jobs = 0;
  uint64_t strangers = 0, overflows = 0, restarts = 0;
  uint64_t dropped = 0, refused = 0, hubErrs = 0;
  std::map<std::string, uint64_t> hubDisc;  // the hub's disconnect reasons

  void add(const LoopStats& o) {
    msgs += o.msgs, hubMsgs += o.hubMsgs, hubFrames += o.hubFrames, liveFwd += o.liveFwd;
    pageRecs += o.pageRecs, pageEnds += o.pageEnds, evtRelays += o.evtRelays, edits += o.edits;
    learns += o.learns, events += o.events, toggles += o.toggles, reboots += o.reboots;
    crashes += o.crashes, resets += o.resets, jobs += o.jobs, strangers += o.strangers;
    overflows += o.overflows, restarts += o.restarts, dropped += o.dropped, refused += o.refused;
    hubErrs += o.hubErrs;
    for (auto& kv : o.hubDisc) hubDisc[kv.first] += kv.second;
  }
};

class Loop {
 public:
  LoopOpts o;
  LoopStats st;
  Sim sim;
  std::unique_ptr<SimHub> H;
  std::unique_ptr<Phone> I, A, S;
  std::mt19937 r;
  bool active = true;
  bool inJob = false;
  uint64_t hubUpAt = 0;   // a rebooting hub takes connections again from then on
  uint32_t flushNows = 0;
  std::map<std::string, bool> want;
  std::vector<Bytes> packets;
  std::vector<std::string> bad;
  std::map<std::string, int> liveCross;          // "from>to|body": live crossings of one version
  std::map<std::string, uint64_t> lastFrameAt;   // "link|gen": the hub's last accepted frame
  Msg m_;  // decode scratch (large)

  explicit Loop(const LoopOpts& opts) : o(opts), r(opts.seed * 2654435761u + 17u) { build(); }

  uint32_t rnd(uint32_t lo, uint32_t hi) { return hi <= lo ? lo : lo + (uint32_t)(r() % (hi - lo + 1)); }
  bool pct(uint32_t p) { return (r() % 100) < p; }

  void violation(const std::string& s) {
    if (bad.size() < 20) bad.push_back("seed " + std::to_string(o.seed) + " t=" + std::to_string(sim.t) + ": " + s);
  }

  static GroupState groupFrom(const char* keyHex) {
    GroupState g;
    memset(&g, 0, sizeof(g));
    const Bytes k = unhex(keyHex);
    g.grouped = true;
    memcpy(g.key, k.data(), 16);
    g.id = groupIdOf(g.key);
    return g;
  }

  void build() {
    NetParams net;
    net.loopback = true;
    net.latMin = o.latMin;
    net.latMax = o.latMax;
    net.dropPerMille = o.dropPerMille;
    net.refusePerMille = o.refusePerMille;
    net.seed = o.seed * 7919u + 3u;
    sim.setNet(net);
    sim.keepSteps = false;
    const GroupState g = groupFrom("B6DDFC8FC47B575D8935C8453BB843EA");

    H.reset(new SimHub("H", toId8("0100246F28AE52C6")));
    sim.add(H.get());
    H->useTaskTable = true;
    H->useWallClock = true;
    H->db.id = toId8("1269208CA2190C2D");
    if (o.hubGrouped) H->db.grp = g;
    H->self.v.battPct = 68;
    H->self.v.battMv = 3912;
    H->self.v.charging = 0;
    H->self.v.runtimeMin = 300;
    H->start(HUB_POLICY_PRODUCTION);

    I.reset(new Phone("I", KIND_IOS, toId8("A1B2C3D4E5F60718")));
    A.reset(new Phone("A", KIND_ANDROID, toId8("4A1D0B5E77C2903F")));
    sim.add(I.get());
    sim.add(A.get());
    I->bootId = 4097;
    I->version = "1.4.0";
    I->devname = "iPhone";
    I->dbId = toId8("9E859EDAA1D4E6A4");
    I->group = g;
    I->battPct = 81;
    I->charging = 0;
    A->bootId = 8194;
    A->version = "1.4.0";
    A->devname = "Pixel 8";
    A->dbId = toId8("AC34C9F15D8C2AED");
    A->group = g;
    A->epoch = 1795996400;
    A->battPct = 54;
    A->charging = 1;
    A->hasHubAirAgo = true;
    A->hubAirAgo = 3;
    if (o.stranger) {
      S.reset(new Phone("S", KIND_IOS, toId8("5E1F00C0FFEE0001")));
      sim.add(S.get());
      S->bootId = 20485;
      S->version = "1.4.0";
      S->devname = "iPhone";
      S->dbId = toId8("E3D0704555935E89");
      S->group = groupFrom("A04E9ED312FC509D45E1C8258461BDC3");
    }
    for (int i = 0; i < 14; i++) {
      Bytes p;
      p.push_back(0x83);
      p.push_back(0x01);
      const uint32_t n = rnd(1, 10);
      for (uint32_t k = 0; k < n; k++) p.push_back((uint8_t)r());
      packets.push_back(p);
    }
    want["I-H"] = true;
    want["A-H"] = true;
    want["I-A"] = o.triangle;
    want["S-H"] = false;
    sim.onMsg = [this](const SimLink& L, const SimNode* from, const SimNode* to, const Bytes& d) {
      onMsg(L, from, to, d);
    };
    sim.onHubFrame = [this](const SimLink& L, const uint8_t*, size_t, bool accepted) { onHubFrame(L, accepted); };
    sim.onLinkDown = [this](const std::string& lid, const std::string& reason) {
      (void)reason;
      if (want[lid]) later(lid, rnd(150, 2500));
    };
  }

  // ---- links ----
  uint16_t pickMtu() { return pct(25) ? (uint16_t)23 : (uint16_t)rnd(24, 247); }

  bool isUp(const std::string& lid) {
    auto it = sim.links.find(lid);
    return it != sim.links.end() && it->second.up;
  }

  void up(const std::string& lid) {
    if (isUp(lid)) return;
    const bool viaHub = lid[2] == 'H';
    if (viaHub && sim.t < hubUpAt) {
      later(lid, (uint32_t)(hubUpAt - sim.t) + rnd(20, 600));
      return;
    }
    sim.linkUp(lid, lid.substr(0, 1), lid.substr(2, 1), pickMtu());
  }

  void later(const std::string& lid, uint32_t ms) {
    sim.at(sim.t + ms, [this, lid]() {
      if (want[lid]) up(lid);
    });
  }

  // ---- invariants on every message and hub frame ----
  void onMsg(const SimLink& L, const SimNode* from, const SimNode* to, const Bytes& d) {
    (void)L;
    st.msgs++;
    const bool fromHub = from == H.get();
    if (fromHub) st.hubMsgs++;
    if (d.empty()) return;
    if (!decodeMsg(d.data(), d.size(), &m_).ok() || !m_.known) {
      if (fromHub) violation("the hub sent an undecodable message " + hexOf(d));
      return;
    }
    if (S && to == S.get() && m_.type != MSG_HELLO && m_.type != MSG_ERR)
      violation(std::string("the stranger got ") + msgTypeName(m_.type) + " from " + from->name);
    switch (m_.type) {
      case MSG_REC: {
        const Rec& rec = m_.rec;
        if (rec.reqId != 0) {
          if (fromHub) {
            st.pageRecs++;
            if (H->gate.timed) violation("a page REC queued during a timed job");
          }
          return;
        }
        if (fromHub) st.liveFwd++;
        Body b;
        RecordClass cls = CLS_NONE;
        if (!decodeBody(rec.body, rec.bodyLen, &b, &cls).ok()) {
          violation("live REC with a bad body from " + from->name);
          return;
        }
        if (b.hasOrigin && b.origin == to->id) violation("live REC to its origin " + to->name);
        const std::string body = hexOf(rec.body, rec.bodyLen);
        if (++liveCross[from->name + ">" + to->name + "|" + body] > 1)
          violation("one version crossed " + from->name + ">" + to->name + " live twice");
        if (cls != CLS_PRESENCE && liveCross.count(to->name + ">" + from->name + "|" + body))
          violation("live REC back to its sender " + to->name);
        return;
      }
      case MSG_PAGE_END:
        if (!fromHub) return;
        st.pageEnds++;
        if (H->gate.timed) violation("a PAGE_END queued during a timed job");
        if (m_.pageEnd.scannedTo > H->db.durableHigh() || m_.pageEnd.feedHigh > H->db.durableHigh())
          violation("PAGE_END beyond the hub's durableHigh");
        return;
      case MSG_PULL:
        if (fromHub && H->gate.timed) violation("the hub sent a PULL during a timed job");
        return;
      case MSG_EVT:
        if (fromHub) st.evtRelays++;
        if (to->id == m_.evt.origin) violation("EVT to its origin " + to->name);
        return;
      case MSG_ERR:
        if (fromHub) st.hubErrs++;
        return;
      default:
        return;
    }
  }

  void onHubFrame(const SimLink& L, bool accepted) {
    if (!accepted) {
      st.refused++;
      return;
    }
    st.hubFrames++;
    const std::string k = L.id + "|" + std::to_string(L.gen);
    auto it = lastFrameAt.find(k);
    if (H->gate.timed && it != lastFrameAt.end() && sim.t - it->second < HUB_TIMED_FRAME_GAP_MS)
      violation("hub frames " + std::to_string(sim.t - it->second) + " ms apart on " + L.id + " during a timed job");
    lastFrameAt[k] = sim.t;
  }

  // wm <= the server's durableHigh, for every pair that agrees on the dbId (SYNC_PROTOCOL §15.1, D5)
  void checkWm(Phone* P) {
    auto it = P->peers.find(hexOf(H->id));
    if (it != P->peers.end() && it->second.dbId == H->db.dbId() && it->second.wm > H->db.durableHigh())
      violation(P->name + "'s wm into the hub " + std::to_string(it->second.wm) + " > durableHigh " +
                std::to_string(H->db.durableHigh()));
    PeerState* ps = H->db.peerFind(P->id);
    if (ps && ps->dbId == P->dbId && ps->wm > P->durableHigh)
      violation("the hub's wm into " + P->name + " " + std::to_string(ps->wm) + " > its durableHigh " +
                std::to_string(P->durableHigh));
  }

  void periodic() {
    checkWm(I.get());
    checkWm(A.get());
    HubStatus hs;
    H->node.status(&hs, (uint32_t)sim.t);
    if (hs.nPhones > HUB_ROSTER_MAX || hs.counts.members > HUB_MAX_LINKS) violation("status out of range");
    sim.at(sim.t + 1000, [this]() { periodic(); });
  }

  // ---- random activity ----
  Body editFields(const Bytes& packet) {
    Body b;
    clearBody(&b);
    b.key = makeKey(NS_LIB, packet.data(), packet.size());
    const uint32_t c = rnd(0, 9);
    if (c < 6) {  // USER
      b.flags = FLAG_USER_EDITED;
      char label[24];
      const int n = snprintf(label, sizeof(label), "Show %u", (unsigned)rnd(1, 9999));
      b.labelLen = (uint8_t)n;
      memcpy(b.label, label, (size_t)n);
      b.hasCategory = true;
      b.category = (uint8_t)rnd(0, 3);
      b.hasPlace = true;
      b.place = (uint8_t)rnd(1, 4);
    } else if (c < 8) {  // TOMBSTONE
      b.flags = FLAG_DELETED;
    } else {  // RESET (a note only)
      static const char note[] = "reset";
      b.noteLen = (uint8_t)(sizeof(note) - 1);
      memcpy(b.note, note, b.noteLen);
    }
    return b;
  }

  Phone* somePhone() { return pct(50) ? I.get() : A.get(); }
  const Bytes& somePacket() { return packets[rnd(0, (uint32_t)packets.size() - 1)]; }

  void edit(Phone* P) {
    const Body b = editFields(somePacket());
    if (P->localEdit("USER", b)) st.edits++;
  }

  void heard() {
    A->originate(somePacket(), -40 - (int)rnd(0, 50));
    st.events++;
  }

  void toggle() {
    std::vector<std::string> ups;
    for (auto& kv : want)
      if (kv.second && isUp(kv.first)) ups.push_back(kv.first);
    if (ups.empty()) return;
    st.toggles++;
    sim.linkDown(ups[rnd(0, (uint32_t)ups.size() - 1)], "lost");  // onLinkDown relinks later
  }

  void job() {
    if (!o.timedJobs || inJob) return;
    inJob = true;
    st.jobs++;
    const uint32_t lead = rnd(100, 900), len = rnd(150, 2500);
    H->gate.hasDue = true;
    H->gate.dueAt = (uint32_t)(sim.t + lead);
    H->drive();
    sim.at(sim.t + lead, [this]() {
      H->gate.timed = true;
      H->drive();
    });
    sim.at(sim.t + lead + len, [this]() {
      H->gate.timed = false;
      H->gate.hasDue = false;
      inJob = false;
      H->drive();  // the engine's job end wakes loop()
    });
  }

  void reboot() {
    const bool clean = pct(50);
    if (clean) {
      H->node.flushNow((uint32_t)sim.t);
      flushNows++;
      st.reboots++;
    } else {
      st.crashes++;
    }
    hubUpAt = sim.t + rnd(300, 3000);
    for (const char* lid : {"I-H", "A-H", "S-H"})
      if (isUp(lid)) sim.linkDown(lid, "reboot");
    uint8_t nid[8];
    for (int i = 0; i < 8; i++) nid[i] = (uint8_t)r();
    nid[0] |= 1;
    H->reboot(HUB_POLICY_PRODUCTION, makeId8(nid));
  }

  void reset() {
    if (!o.resets) return;
    const uint16_t conn = H->memberConn();
    if (conn == HUB_CONN_NONE) return;
    Bytes db(8);
    for (auto& x : db) x = (uint8_t)r();
    db[0] |= 1;
    H->rng.randoms.push_back(db);
    if (!H->node.syncReset(conn, (uint32_t)sim.t)) {
      violation("syncReset refused from a member");
      H->rng.randoms.clear();
      return;
    }
    st.resets++;
    H->drive();
  }

  void stranger() {
    if (!S || !H->db.group().grouped || isUp("S-H") || sim.t < hubUpAt) return;
    st.strangers++;
    sim.linkUp("S-H", "S", "H", pickMtu());
  }

  void overflow() {
    const uint16_t conn = H->memberConn();
    if (conn == HUB_CONN_NONE) return;
    st.overflows++;
    H->radio.push(HUB_EV_RX_OVERFLOW, conn, 0);
    H->drive();
  }

  void tick() {
    if (!active) return;
    const uint32_t c = rnd(0, 999);
    if (c < 200) {
      edit(somePhone());
    } else if (c < 330) {
      somePhone()->localLearn(somePacket());
      st.learns++;
    } else if (c < 530) {
      heard();
    } else if (c < 630) {
      toggle();
    } else if (c < 700) {
      job();
    } else if (c < 715 && o.reboots) {
      reboot();
    } else if (c < 727) {
      reset();
    } else if (c < 757) {
      stranger();
    } else if (c < 787 && o.rxOverflow) {
      overflow();
    } else if (c < 800) {
      A->restartService((uint16_t)(A->bootId + 1));
      st.restarts++;
    }
    sim.at(sim.t + rnd(200, 2000), [this]() { tick(); });
  }

  void quiet() {
    active = false;
    sim.net.dropPerMille = 0;
    sim.net.refusePerMille = 0;
    for (auto& kv : want)
      if (kv.second) later(kv.first, rnd(10, 400));
    // a path exists for these: every one of them must reach I (and so must everything before them
    // in A's epoch, through EVT_SINCE / the evtWm catch-up)
    for (uint32_t k = 0; k < 3; k++) sim.at(sim.t + 30000 + 7000 * k, [this]() { heard(); });
    sim.at(sim.t + 40000, [this]() { edit(I.get()); });
    sim.at(sim.t + 41000, [this]() { edit(A.get()); });
  }

  void run() {
    sim.at(10, [this]() { up("I-H"); });
    sim.at(400, [this]() { up("A-H"); });
    if (o.triangle) sim.at(900, [this]() { up("I-A"); });
    for (int k = 0; k < 4; k++) {
      sim.at(50 + 100 * k, [this]() { edit(I.get()); });
      sim.at(60 + 100 * k, [this]() { edit(A.get()); });
    }
    sim.at(1500, [this]() { tick(); });
    sim.at(1000, [this]() { periodic(); });
    if (o.evtFlood) {
      sim.at(20000, [this]() {
        for (int k = 0; k < 90; k++) sim.at(sim.t + 15 * (uint64_t)k, [this]() { heard(); });
      });
    }
    sim.at(o.activeMs, [this]() { quiet(); });
    sim.run((uint64_t)o.activeMs + o.quietMs);
    st.dropped = sim.framesDropped;
    for (auto& e : sim.errors) violation("sim: " + e);
    finalChecks();
  }

  static std::map<std::string, std::string> view(const FakeLedger& l) {
    std::map<std::string, std::string> v;
    for (const auto& e : l.entries) v[keyStr(e.key)] = hexOf(e.body, e.bodyLen);
    return v;
  }

  void finalChecks() {
    const auto vi = view(I->ledger), va = view(A->ledger), vh = view(H->db.ledger);
    if (vi != va) violation("I and A did not converge (" + std::to_string(vi.size()) + " vs " + std::to_string(va.size()) + " keys)");
    if (vi != vh) violation("I and H did not converge (" + std::to_string(vi.size()) + " vs " + std::to_string(vh.size()) + " keys)");
    if (H->db.durableHigh() != H->db.lastSeq()) violation("the hub still has dirty records at the end");
    // both phones are SYNCED members of the hub
    for (Phone* P : {I.get(), A.get()}) {
      bool ok = false;
      for (auto& kv : H->connLink) {
        const HubLink* L = H->node.linkByConn(kv.first);
        if (L && L->session.hasPeer() && L->session.peerId() == P->id && L->session.state() == ST_SYNCED) ok = true;
      }
      if (!ok) violation(P->name + " is not a SYNCED member of the hub at the end");
    }
    // events: I holds every event of A's current epoch, each accepted once
    const EvtWindow* w = I->dedupe.newest(A->id);
    if (A->evtSeq > 0) {
      if (!w || w->epoch != A->epoch || w->hc != A->evtSeq || w->bits != 0)
        violation("I's event window for A is " +
                  (w ? std::to_string(w->epoch) + "/" + std::to_string(w->hc) + "/" + std::to_string(w->bits) : std::string("absent")) +
                  ", A is at " + std::to_string(A->epoch) + "/" + std::to_string(A->evtSeq));
    }
    if (I->evtDoubleAccept) violation("I accepted an event twice");
    if (H->db.forcedFlushes > flushNows) violation("a forced flush outside flushNow");
    if (S) {
      if (S->ledger.entries.size() != 0) violation("the stranger received records");
      for (auto& kv : S->peers)
        if (kv.second.wm) violation("the stranger pulled from the hub");
    }
  }
};

int loopbackAll(uint32_t seeds) {
  LoopStats total;
  int failedSeeds = 0;
  uint64_t simMs = 0;
  for (uint32_t s = 1; s <= seeds; s++) {
    LoopOpts o;
    o.seed = s;
    o.hubGrouped = (s % 4) != 0;
    o.triangle = (s % 3) == 0;
    o.stranger = (s % 5) == 1 || (s % 5) == 3;
    o.reboots = (s % 2) == 0;
    o.resets = (s % 7) == 2 || (s % 7) == 5;
    o.timedJobs = (s % 3) != 1;
    o.rxOverflow = (s % 4) == 1;
    o.evtFlood = (s % 10) == 7;
    o.activeMs = 40000 + (s % 5) * 15000;
    if (s % 11 == 4) o.dropPerMille = 30;
    if (s % 13 == 6) o.latMax = 250;
    Loop L(o);
    L.run();
    total.add(L.st);
    simMs += o.activeMs + o.quietMs;
    if (!L.bad.empty()) {
      failedSeeds++;
      for (auto& b : L.bad) fail("loopback " + b);
    }
    g_checks++;
  }
  std::printf("  loopback %u seeds (%llu sim s), %d failed: %llu msgs (hub %llu, %llu frames, %llu refused), "
              "%llu frames dropped\n",
              seeds, (unsigned long long)(simMs / 1000), failedSeeds, (unsigned long long)total.msgs,
              (unsigned long long)total.hubMsgs, (unsigned long long)total.hubFrames,
              (unsigned long long)total.refused, (unsigned long long)total.dropped);
  std::printf("           %llu edits, %llu learns, %llu events (%llu relayed), %llu live forwards, %llu page RECs, "
              "%llu PAGE_ENDs, %llu hub ERRs\n",
              (unsigned long long)total.edits, (unsigned long long)total.learns, (unsigned long long)total.events,
              (unsigned long long)total.evtRelays, (unsigned long long)total.liveFwd,
              (unsigned long long)total.pageRecs, (unsigned long long)total.pageEnds,
              (unsigned long long)total.hubErrs);
  std::printf("           %llu link drops, %llu clean reboots, %llu crashes, %llu sync_resets, %llu timed jobs, "
              "%llu stranger links, %llu RX overflows, %llu Android restarts\n",
              (unsigned long long)total.toggles, (unsigned long long)total.reboots,
              (unsigned long long)total.crashes, (unsigned long long)total.resets, (unsigned long long)total.jobs,
              (unsigned long long)total.strangers, (unsigned long long)total.overflows,
              (unsigned long long)total.restarts);
  return failedSeeds;
}

}  // namespace

int main(int argc, char** argv) {
  const std::string dir = argc > 1 ? argv[1] : "../../../../tools/sync";
  const std::vector<std::string> paths = listTranscripts(dir + "/transcripts");
  check(paths.size() >= 6, "transcripts found in " + dir + "/transcripts");
  const int hubs = replayAll(paths);
  check(hubs >= 5, "transcripts with a hub node: " + std::to_string(hubs));
  const uint32_t seeds = argc > 2 ? (uint32_t)std::strtoul(argv[2], nullptr, 10) : 200;
  if (seeds) loopbackAll(seeds);
  std::printf("test_hub_replay: %d checks, %d failures\n", g_checks, g_failures);
  return g_failures ? 1 : 0;
}

#endif  // ARDUINO
