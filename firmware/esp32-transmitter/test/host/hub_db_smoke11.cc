// gnu++11 -Werror smoke compile of the hub DB headers (part 'db'): hub_db.h, storage_posix.h and
// the in-memory back-ends must stay C++11 clean under the Arduino-ESP32 sketch standard (-fno-rtti,
// no exceptions, no std::optional / structured bindings / if constexpr). The full behaviour suite
// is test_hub_db.cc (C++17). PlatformIO never compiles test/host sources, so this is host only.
#if !defined(ARDUINO)

#include <stdio.h>
#include <string.h>

#include "../../hub_db.h"
#include "../../hub_ports.h"
#include "../../storage_posix.h"
#include "kv_mem.h"
#include "storage_mem.h"

using namespace mmsync;

namespace {

struct SmokeRng : public Rng {
  uint8_t c;
  SmokeRng() : c(1) {}
  void random(uint8_t* out, size_t n) override {
    for (size_t i = 0; i < n; i++) out[i] = (uint8_t)(c * 97u + i + 3u);
    c++;
  }
  void nonce(uint16_t, uint8_t out[8]) override {
    for (int i = 0; i < 8; i++) out[i] = (uint8_t)(c + (uint8_t)i);
    c++;
  }
};

struct SmokeGate : public TxGate {
  bool timedJob() override { return false; }
  uint32_t msUntilDue(uint32_t) override { return HUB_NO_DEADLINE; }
  bool cmdQueueEmpty() override { return true; }
  bool otaBusy() override { return false; }
};

int failures = 0;
void expect(bool c, const char* what) {
  if (!c) {
    failures++;
    printf("hub_db_smoke11: FAIL %s\n", what);
  }
}

// A canonical presence body for key {0x83,0x01,a}.
size_t presenceBody(uint8_t a, uint8_t* out) {
  Body bd;
  clearBody(&bd);
  uint8_t pkt[3] = {0x83, 0x01, a};
  bd.key = makeKey(NS_LIB, pkt, 3);
  bd.updatedAt = U_PRESENCE;
  size_t n = 0;
  Status s = encodeBody(bd, out, BODY_MAX, &n);
  return s.ok() ? n : 0;
}

}  // namespace

int main() {
  // Entry codec round trip.
  {
    uint8_t body[BODY_MAX];
    const size_t bn = presenceBody(7, body);
    expect(bn > 0, "presence encode");
    uint8_t ent[64];
    const size_t esz = hubLogEncode(ent, sizeof(ent), HUB_LOG_RECORD, 1, zeroId8(), body,
                                    (uint16_t)bn);
    HubLogHead h;
    expect(hubLogCheck(ent, esz, &h) == esz, "entry check");
    expect(h.type == HUB_LOG_RECORD && h.seq == 1, "entry fields");
  }

  // A HubDbImpl over the in-memory back-ends: begin -> accept -> flush -> feed -> reload.
  mmsync_test::MemStorage st;
  mmsync_test::MemKv kv;
  SmokeGate gate;
  SmokeRng rng;
  static uint32_t idx[16384];
  static uint32_t ckpt[1024];
  static uint8_t dirty[8192];
  static uint8_t io[8192];
  HubDbConfig cfg;
  memset(&cfg, 0, sizeof(cfg));
  cfg.storage = &st;
  cfg.kv = &kv;
  cfg.gate = &gate;
  cfg.rng = &rng;
  cfg.indexMem = idx;
  cfg.indexBytes = sizeof(idx);
  cfg.dirtyMem = dirty;
  cfg.dirtyBytes = sizeof(dirty);
  cfg.ckptMem = ckpt;
  cfg.ckptBytes = HUB_CKPT_BYTES;
  cfg.ioMem = io;
  cfg.ioBytes = HUB_DB_IO_BYTES;
  cfg.liveMaxBytes = 400000;

  HubDbImpl db;
  db.begin(cfg, 1000);
  for (int i = 0; i < 100 && !db.ready() && db.state() != DB_FAILED; i++) db.maintain(1000);
  expect(db.ready(), "ready");

  uint8_t body[BODY_MAX];
  for (uint8_t a = 1; a <= 3; a++) {
    const size_t bn = presenceBody(a, body);
    const DbAccept r = db.accept(body, bn, zeroId8(), false, 0, true, 1000);
    expect(r.result == DBR_ACCEPT, "accept");
  }
  expect(db.flush(1000, false) == DB_FLUSH_DONE, "flush");
  expect(db.durableHigh() == 3, "durableHigh");
  for (int i = 0; i < 50 && db.maintenanceDue(1000); i++) db.maintain(1000);

  FeedCursor c;
  FeedBudget b = {32, 4096};
  db.feedBegin(&c, 0, db.durableHigh());
  int n = 0;
  DbEntry e;
  for (;;) {
    const uint8_t s = db.feedNext(&c, &b, &e);
    if (s == DB_FEED_ENTRY) { n++; continue; }
    if (s == DB_FEED_YIELD) continue;
    break;
  }
  expect(n == 3, "feed count");

  HubDbImpl db2;
  db2.begin(cfg, 2000);
  for (int i = 0; i < 100 && !db2.ready() && db2.state() != DB_FAILED; i++) db2.maintain(2000);
  expect(db2.ready() && db2.durableHigh() == 3, "reload");

  if (failures) {
    printf("hub_db_smoke11: %d failures\n", failures);
    return 1;
  }
  printf("hub_db_smoke11: ok\n");
  return 0;
}

#else
int main() { return 0; }
#endif  // !ARDUINO
