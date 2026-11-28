// gnu++11 -Werror -fno-rtti smoke compile of the hub node's headers
// (docs/SYNC_P2_FIRMWARE_PLAN.md §5.13 item 4). It proves the pure node headers build under the
// Arduino-ESP32 sketch standard (gnu++11, no RTTI, no exceptions) with no Arduino / NimBLE / FreeRTOS
// dependency, and that the HubSync / Scheduler / Clock vtables instantiate. The behavioural tests
// are test_hub_node.cc (C++17); this file only has to compile clean and run without crashing.
//
// PlatformIO builds every source under the sketch folder, so this file is empty when ARDUINO is
// defined.
#if !defined(ARDUINO)

#include <stdio.h>
#include <string.h>

#include "../../hub_node.h"
#include "../../hub_outbox.h"
#include "../../hub_roster.h"
#include "../../hub_clock.h"
#include "../../hub_tasks.h"

namespace {

using namespace mmsync;

Id8 id8(uint8_t lead) {
  Id8 x;
  for (int i = 0; i < 8; i++) x.b[i] = (uint8_t)(lead + i);
  return x;
}

int fails = 0;
void want(bool ok, const char* w) {
  if (!ok) {
    fails++;
    printf("FAIL %s\n", w);
  }
}

// Outbox: a whole message in, one frame out, reassembled back.
void outbox() {
  Outbox ob;
  uint8_t msg[20];
  for (int i = 0; i < 20; i++) msg[i] = (uint8_t)i;
  msg[0] = MSG_PULL;
  want(ob.push(OC_CONTROL, msg, 20), "outbox push");
  Reassembler<512> re((uint16_t)512);
  bool delivered = false;
  int guard = 0;
  while (ob.hasFrame() && guard++ < 1000) {
    size_t fl = 0;
    const uint8_t* f = ob.peekFrame(247, false, &fl);
    if (!f) break;
    ReasmResult r = re.feed(f, fl);
    ob.popFrame();
    for (uint8_t i = 0; i < r.n; i++)
      if (r.ev[i].kind == RA_DELIVER && r.msgLen == 20 && memcmp(r.msg, msg, 20) == 0) delivered = true;
  }
  want(delivered, "outbox round trip");
}

// TaskTable: insert, pop in order, replace, cancel.
void tasks() {
  TaskTable tt;
  HubTask a;
  memset(&a, 0, sizeof(a));
  a.due = 100;
  a.kind = 1;
  want(tt.at(a), "task at");
  a.due = 50;
  a.kind = 2;
  tt.at(a);
  want(tt.nextDueMs(0) == 50, "task nextDue");
  HubTask o;
  want(tt.popDue(200, &o) && o.kind == 2, "task pop earliest");
  tt.cancel(1, 0xFF);
  want(tt.size() == 0, "task cancel");
}

// HubWallClock: observe one offset, read it back.
void clock() {
  HubWallClock c;
  int64_t out = 0;
  want(!c.wallMs(1000, &out), "clock unknown");
  c.observe(id8(1), 1700000000000LL, 1000);
  want(c.wallMs(1000, &out) && out == 1700000000000LL, "clock known");
  want(!c.skewed(), "clock not skewed");
}

// Roster: one HB, direct path.
void roster() {
  Roster r;
  Hb h;
  memset(&h, 0, sizeof(h));
  h.deviceId = id8(0x20);
  h.kind = KIND_ANDROID;
  h.bootId = 7;
  h.hbSeq = 1;
  want(r.update(h, true, 0, id8(0xF0), 1000), "roster update");
  const Roster& cr = r;
  const RosterEntry* e = cr.find(id8(0x20));
  want(e != NULL && r.path(*e, 1000) == HUB_PATH_DIRECT, "roster direct path");
}

// HubNode instantiates as a HubSync; the vtable and all its members compile. We do not call begin()
// (that needs live ports): default-construct and read a const observer.
void node() {
  HubNode n;
  HubSync* s = &n;
  want(s->nextDueMs(0) == HUB_NO_DEADLINE, "node idle before begin");
  HubCounts c;
  s->counts(&c);
  want(c.conns == 0, "node zero conns before begin");
}

}  // namespace

int main() {
  outbox();
  tasks();
  clock();
  roster();
  node();
  printf("hub_node_smoke11: %s\n", fails ? "FAIL" : "ok");
  return fails ? 1 : 0;
}

#endif  // ARDUINO
