// Host tests for the hub library store (part 'db': ../../hub_db.h over Storage / KvStore, with the
// POSIX and in-memory back-ends). Plan docs/SYNC_P2_FIRMWARE_PLAN.md §4.12.
//
// Covered (the plan's mandated list first): the on-flash format and single-byte-corruption
// rejection; accept == applyCheck + LWW; append / flush / reload round trip; durable-only serving
// and "durableHigh never ahead of disk" across crashes; power-loss fuzz (torn tail vs mid-log
// corruption); compaction atomicity and its crash-at-each-step recovery; the boot recovery table
// (torn tail, bad CRC mid-log, HEADER/NVS dbId mismatch, leftover lib.new, missing log with a
// stored dbId, liveHigh > maxSeq); feed paging, superseded-skip, budget, END, cursor across flush
// and compaction; capacity / eviction / FULL and the hubFull hysteresis + one re-pull; forced
// collisions; the flash / light gates and the starvation guard; peers durability and persistence;
// sync_reset; reserveLive; and a PosixStorage conformance pass on a temp directory.
//
// C++17, built and run by `make test` (ASan + UBSan). The gnu++11 -Werror compile of the same
// headers is hub_db_smoke11.cc.
//
// Host only: PlatformIO builds every source under the sketch folder, so this file is empty when
// ARDUINO is defined (like the other test_*.cc).
#ifndef ARDUINO

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <string>
#include <vector>

#include "../../hub_db.h"
#include "../../hub_ports.h"
#include "../../storage_posix.h"
#include "hub_db_seed.h"
#include "kv_mem.h"
#include "storage_mem.h"

using namespace mmsync;
using mmsync_test::HubDbSeed;
using mmsync_test::HubDbSeedEntry;
using mmsync_test::hubDbSeed;
using mmsync_test::hubDbSeedEmpty;
using mmsync_test::MemKv;
using mmsync_test::MemStorage;

// ---- tiny harness -----------------------------------------------------------------------------
static int g_failures = 0;
static int g_checks = 0;
static const char* g_group = "";
static void check(bool c, const char* expr, int line) {
  g_checks++;
  if (!c) {
    g_failures++;
    printf("  FAIL [%s] line %d: %s\n", g_group, line, expr);
  }
}
#define CHECK(c) check((c), #c, __LINE__)

// ---- scripted ports ---------------------------------------------------------------------------
struct ScriptGate : public TxGate {
  bool timed;
  bool cmd;
  bool ota;
  uint32_t gap;  // msUntilDue; HUB_NO_DEADLINE = no deadline (always allows flash work)
  ScriptGate() : timed(false), cmd(false), ota(false), gap(HUB_NO_DEADLINE) {}
  bool timedJob() override { return timed; }
  uint32_t msUntilDue(uint32_t) override { return gap; }
  bool cmdQueueEmpty() override { return !cmd; }
  bool otaBusy() override { return ota; }
  void open() { timed = cmd = ota = false; gap = HUB_NO_DEADLINE; }
  void closeTimed() { timed = true; }
};

struct ScriptRng : public Rng {
  uint32_t ctr;
  ScriptRng() : ctr(1) {}
  void random(uint8_t* out, size_t n) override {
    for (size_t i = 0; i < n; i++) out[i] = (uint8_t)(ctr * 73u + i * 31u + 7u);
    ctr++;
  }
  void nonce(uint16_t, uint8_t out[8]) override {
    for (int i = 0; i < 8; i++) out[i] = (uint8_t)(ctr + (uint32_t)i);
    ctr++;
  }
};

// A keyHash that collapses every key to one hash: any two distinct keys collide.
static uint64_t collideHash(const Key&) { return 0x0123456789ABCDEFull; }

// ---- body builders ----------------------------------------------------------------------------
static Id8 id8(uint8_t a) {
  uint8_t b[8] = {a, 2, 3, 4, 5, 6, 7, 8};
  return makeId8(b);
}

static std::vector<uint8_t> id8bytes(const Id8& x) {
  return std::vector<uint8_t>(x.b, x.b + 8);
}

static std::vector<uint8_t> presence(uint8_t a) {
  Body bd;
  clearBody(&bd);
  uint8_t pkt[3] = {0x83, 0x01, a};
  bd.key = makeKey(NS_LIB, pkt, 3);
  bd.updatedAt = U_PRESENCE;
  uint8_t out[BODY_MAX];
  size_t n = 0;
  Status s = encodeBody(bd, out, sizeof(out), &n);
  if (!s.ok()) { printf("presence encode failed\n"); exit(2); }
  return std::vector<uint8_t>(out, out + n);
}

static std::vector<uint8_t> userRec(uint8_t a, int64_t updatedAt, uint8_t labelByte = 'x') {
  Body bd;
  clearBody(&bd);
  uint8_t pkt[3] = {0x83, 0x01, a};
  bd.key = makeKey(NS_LIB, pkt, 3);
  bd.updatedAt = updatedAt;
  bd.hasOrigin = true;
  bd.origin = id8(0x40);
  bd.flags = FLAG_USER_EDITED;
  bd.label[0] = labelByte;
  bd.label[1] = 'y';
  bd.labelLen = 2;
  bd.hasCategory = true;
  bd.category = CAT_SHOW;
  bd.hasPlace = true;
  bd.place = PLACE_PRESETS;
  uint8_t out[BODY_MAX];
  size_t n = 0;
  Status s = encodeBody(bd, out, sizeof(out), &n);
  if (!s.ok()) { printf("user encode failed\n"); exit(2); }
  return std::vector<uint8_t>(out, out + n);
}

static std::vector<uint8_t> tombstone(uint8_t a, int64_t updatedAt) {
  Body bd;
  clearBody(&bd);
  uint8_t pkt[3] = {0x83, 0x01, a};
  bd.key = makeKey(NS_LIB, pkt, 3);
  bd.updatedAt = updatedAt;
  bd.hasOrigin = true;
  bd.origin = id8(0x50);
  bd.flags = FLAG_DELETED;
  uint8_t out[BODY_MAX];
  size_t n = 0;
  Status s = encodeBody(bd, out, sizeof(out), &n);
  if (!s.ok()) { printf("tombstone encode failed\n"); exit(2); }
  return std::vector<uint8_t>(out, out + n);
}

static Key keyOf(uint8_t a, uint8_t ns = NS_LIB) {
  uint8_t pkt[3] = {0x83, 0x01, a};
  return makeKey(ns, pkt, 3);
}

// ---- fixture ----------------------------------------------------------------------------------
struct Fix {
  MemStorage st;
  MemKv kv;
  ScriptGate gate;
  ScriptRng rng;
  std::vector<uint32_t> idx;
  std::vector<uint32_t> ckpt;
  std::vector<uint8_t> dirty;
  std::vector<uint8_t> io;
  HubDbImpl db;

  Fix() : idx(16384, 0), ckpt(1024, 0), dirty(32768, 0), io(8192, 0) {
    st.attachGate(&gate);
    kv.attachGate(&gate);
  }

  HubDbConfig cfg(uint32_t indexBytes = 49152, uint32_t dirtyBytes = 8192, uint32_t liveMax = 0,
                  uint64_t (*kh)(const Key&) = NULL, uint8_t policy = HUB_POLICY_PRODUCTION) {
    HubDbConfig c;
    memset(&c, 0, sizeof(c));
    c.storage = &st;
    c.kv = &kv;
    c.gate = &gate;
    c.rng = &rng;
    c.indexMem = idx.data();
    c.indexBytes = indexBytes;
    c.dirtyMem = dirty.data();
    c.dirtyBytes = dirtyBytes;
    c.ckptMem = ckpt.data();
    c.ckptBytes = HUB_CKPT_BYTES;
    c.ioMem = io.data();
    c.ioBytes = HUB_DB_IO_BYTES;
    c.fsTotalBytes = 0;
    c.liveMaxBytes = liveMax;
    c.keyHash = kh;
    c.policy = policy;
    return c;
  }

  // begin() and drive maintain() (gate open) until ready, WITHOUT running post-ready background
  // work (so transient boot state like appendHeld / full is still observable).
  bool beginReady(uint32_t now, uint32_t indexBytes = 49152, uint32_t dirtyBytes = 8192,
                  uint32_t liveMax = 0, uint64_t (*kh)(const Key&) = NULL) {
    gate.open();
    db.begin(cfg(indexBytes, dirtyBytes, liveMax, kh), now);
    for (int i = 0; i < 400 && !db.ready() && db.state() != DB_FAILED; i++) db.maintain(now);
    return db.ready();
  }

  // beginReady() then settle the due background work (NVS, recovery compaction, flag clears).
  bool boot(uint32_t now, uint32_t indexBytes = 49152, uint32_t dirtyBytes = 8192,
            uint32_t liveMax = 0, uint64_t (*kh)(const Key&) = NULL) {
    const bool r = beginReady(now, indexBytes, dirtyBytes, liveMax, kh);
    settle(now);
    return r;
  }

  void settle(uint32_t now) {
    gate.open();
    for (int i = 0; i < 200 && db.maintenanceDue(now); i++) db.maintain(now);
  }

  DbAccept acc(const std::vector<uint8_t>& b, Id8 from = zeroId8(), bool live = true,
               uint32_t now = 1000) {
    return db.accept(b.data(), b.size(), from, false, 0, live, now);
  }

  bool has(uint8_t a, uint8_t ns = NS_LIB) {
    DbEntry e;
    return db.lookup(keyOf(a, ns), &e);
  }
};

// ======================================================================================= tests

static void testFormat() {
  g_group = "format";
  // The pinned 51-byte PRESENCE entry (plan §4.2 example): packet 8301E100E90C00010F4D575A940705488BB0,
  // seq 1, syncFrom A1B2C3D4E5F60718.
  const uint8_t pkt[18] = {0x83, 0x01, 0xE1, 0x00, 0xE9, 0x0C, 0x00, 0x01, 0x0F,
                           0x4D, 0x57, 0x5A, 0x94, 0x07, 0x05, 0x48, 0x8B, 0xB0};
  Body bd;
  clearBody(&bd);
  bd.key = makeKey(NS_LIB, pkt, 18);
  bd.updatedAt = U_PRESENCE;
  uint8_t body[BODY_MAX];
  size_t blen = 0;
  CHECK(encodeBody(bd, body, sizeof(body), &blen).ok());
  CHECK(blen == 31);
  const uint8_t wantBody[31] = {0x10, 0x13, 0x00, 0x83, 0x01, 0xE1, 0x00, 0xE9, 0x0C, 0x00, 0x01,
                                0x0F, 0x4D, 0x57, 0x5A, 0x94, 0x07, 0x05, 0x48, 0x8B, 0xB0, 0x11,
                                0x08, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00};
  CHECK(blen == 31 && memcmp(body, wantBody, 31) == 0);

  const uint8_t sf[8] = {0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6, 0x07, 0x18};
  uint8_t ent[64];
  size_t esz = hubLogEncode(ent, sizeof(ent), HUB_LOG_RECORD, 1, makeId8(sf), body, (uint16_t)blen);
  CHECK(esz == 51);
  const uint8_t head[16] = {0xA7, 0x01, 0x1F, 0x00, 0x01, 0x00, 0x00, 0x00,
                            0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6, 0x07, 0x18};
  CHECK(esz == 51 && memcmp(ent, head, 16) == 0);
  HubLogHead h;
  CHECK(hubLogCheck(ent, esz, &h) == 51);
  CHECK(h.type == HUB_LOG_RECORD && h.len == 31 && h.seq == 1);

  // Reject every single-byte corruption of the 51-byte entry.
  int rejected = 0;
  for (size_t i = 0; i < esz; i++) {
    uint8_t save = ent[i];
    ent[i] = (uint8_t)(save ^ 0xFF);
    HubLogHead hh;
    if (hubLogCheck(ent, esz, &hh) != 51) rejected++;
    ent[i] = save;
  }
  CHECK(rejected == (int)esz);

  // HEADER and END round trip.
  uint8_t hb[64];
  size_t hn = hubLogEncodeHeader(hb, sizeof(hb), id8(9), 1700000000u);
  CHECK(hn == HUB_LOG_OVERHEAD + HUB_LOG_HEADER_PAYLOAD);
  CHECK(hubLogCheck(hb, hn, &h) == hn && h.type == HUB_LOG_HEADER && h.seq == 0);
  uint8_t eb[64];
  size_t en = hubLogEncodeEnd(eb, sizeof(eb), 42, 99);
  CHECK(hubLogCheck(eb, en, &h) == en && h.type == HUB_LOG_END);
  CHECK((uint32_t)getLE(eb + HUB_LOG_HEAD_BYTES, 4) == 42);
  CHECK((uint32_t)getLE(eb + HUB_LOG_HEAD_BYTES + 4, 4) == 99);
}

static void testAcceptApply() {
  g_group = "accept==apply";
  Fix f;
  CHECK(f.boot(1000));
  // ACCEPT a presence; a second identical accept is DUPLICATE.
  CHECK(f.acc(presence(1)).result == DBR_ACCEPT);
  CHECK(f.acc(presence(1)).result == DBR_DUPLICATE);
  // A USER key, then a newer version (LWW) ACCEPTs, an older one is STALE.
  CHECK(f.acc(userRec(2, 1600000000000LL)).result == DBR_ACCEPT);
  CHECK(f.acc(userRec(2, 1600000000001LL)).result == DBR_ACCEPT);
  CHECK(f.acc(userRec(2, 1600000000000LL)).result == DBR_STALE);
  CHECK(f.acc(userRec(2, 1600000000001LL)).result == DBR_DUPLICATE);
  // A malformed body: BAD_MSG (and the key reported when the 0x10 TLV parsed).
  std::vector<uint8_t> bad = presence(3);
  bad.push_back(0x99);  // trailing junk breaks TLV framing
  DbAccept r = f.acc(bad);
  CHECK(r.result == DBR_BAD_MSG);
  // CLOCK: a future-dated body once the clock is known.
  std::vector<uint8_t> fut = userRec(4, 1600000000000LL);
  DbAccept rc = f.db.accept(fut.data(), fut.size(), zeroId8(), true, 1500000000000LL, true, 1000);
  CHECK(rc.result == DBR_CLOCK && rc.hasKey);
  // Equivalence: a fresh key goes ACCEPT just as applyCheck(NULL) says.
  Version v;
  Status e;
  CHECK(applyCheck(presence(5).data(), presence(5).size(), false, 0, NULL, NULL, &v, &e) ==
        APPLY_ACCEPT);
  CHECK(f.acc(presence(5)).result == DBR_ACCEPT);
}

static void testAppendFlushReload() {
  g_group = "append/flush/reload";
  Fix f;
  CHECK(f.boot(1000));
  for (uint8_t a = 1; a <= 20; a++) CHECK(f.acc(presence(a)).result == DBR_ACCEPT);
  for (uint8_t a = 1; a <= 5; a++) CHECK(f.acc(userRec((uint8_t)(100 + a), 1600000000000LL)).result == DBR_ACCEPT);
  CHECK(f.db.lastSeq() == 25 && f.db.durableHigh() == 0);
  f.gate.open();
  CHECK(f.db.flush(1000, false) == DB_FLUSH_DONE);
  CHECK(f.db.durableHigh() == 25);
  f.settle(1000);
  DbStats before;
  f.db.stats(&before);
  const Id8 dbIdBefore = f.db.dbId();

  // Reload on the same storage / NVS.
  CHECK(f.boot(2000));
  DbStats after;
  f.db.stats(&after);
  CHECK(after.records == before.records);
  CHECK(after.presences == before.presences);
  CHECK(after.liveBytes == before.liveBytes);
  CHECK(f.db.lastSeq() == 25 && f.db.durableHigh() == 25);
  CHECK(f.db.dbId() == dbIdBefore);  // same log, same NVS => same dbId
  CHECK((after.bootFlags & DB_BOOT_NEW_DBID) == 0);
  for (uint8_t a = 1; a <= 20; a++) CHECK(f.has(a));
  for (uint8_t a = 1; a <= 5; a++) CHECK(f.has((uint8_t)(100 + a)));
}

static void testDurableOnly() {
  g_group = "durable-only";
  // Dirty entries are never served when limit = durableHigh.
  {
    Fix f;
    CHECK(f.boot(1000));
    for (uint8_t a = 1; a <= 4; a++) f.acc(presence(a));
    f.gate.open();
    CHECK(f.db.flush(1000, false) == DB_FLUSH_DONE);  // durable = 4
    for (uint8_t a = 5; a <= 7; a++) f.acc(presence(a));  // dirty = 5..7
    FeedCursor c;
    FeedBudget b = {64, 4096};
    f.db.feedBegin(&c, 0, f.db.durableHigh());
    int n = 0;
    uint32_t maxSeq = 0;
    DbEntry e;
    for (;;) {
      uint8_t s = f.db.feedNext(&c, &b, &e);
      if (s == DB_FEED_ENTRY) { n++; maxSeq = e.seq; continue; }
      if (s == DB_FEED_YIELD) continue;
      break;
    }
    CHECK(n == 4 && maxSeq <= 4);  // nothing above durableHigh
  }
  // durableHigh never ahead of disk across a crash before flush.
  {
    Fix f;
    CHECK(f.boot(1000));
    for (uint8_t a = 1; a <= 3; a++) f.acc(presence(a));
    CHECK(f.db.lastSeq() == 3 && f.db.durableHigh() == 0);
    f.st.crash(MemStorage::CRASH_DROP_TAIL);  // nothing was flushed
    CHECK(f.boot(2000));
    CHECK(f.db.durableHigh() == 0 && f.db.lastSeq() == 0);
    DbStats s;
    f.db.stats(&s);
    CHECK(s.records == 0);
  }
  // A failed sync keeps durableHigh where it was; a retry completes it.
  {
    Fix f;
    CHECK(f.boot(1000));
    for (uint8_t a = 1; a <= 3; a++) f.acc(presence(a));
    f.gate.open();
    f.st.failNext(MemStorage::OP_SYNC);
    CHECK(f.db.flush(1000, false) == DB_FLUSH_ERROR);
    CHECK(f.db.durableHigh() == 0);          // not advanced
    CHECK(f.db.dirtyBytes() > 0);            // kept
    CHECK(f.db.flush(1000, false) == DB_FLUSH_DONE);
    CHECK(f.db.durableHigh() == 3);
  }
}

static void testPowerLossFuzz() {
  g_group = "power-loss";
  // Build a clean 6-record store.
  Fix f;
  CHECK(f.boot(1000));
  for (uint8_t a = 1; a <= 6; a++) f.acc(presence(a));
  f.gate.open();
  CHECK(f.db.flush(1000, false) == DB_FLUSH_DONE);
  f.settle(1000);
  const uint32_t durable = f.db.durableHigh();
  std::vector<uint8_t> clean = f.st.image(HUB_FILE_LOG);

  // Torn tail: append non-entry bytes after a valid prefix -> keep prefix, hold appends, no new dbId.
  {
    std::vector<uint8_t> torn = clean;
    for (int i = 0; i < 12; i++) torn.push_back((uint8_t)(0x11 + i));  // not a valid entry, no magic
    f.st.setFile(HUB_FILE_LOG, torn);
    CHECK(f.beginReady(2000));  // no settle: appendHold is still observable
    DbStats s;
    f.db.stats(&s);
    CHECK((s.bootFlags & DB_BOOT_TORN_TAIL) != 0);
    CHECK((s.bootFlags & DB_BOOT_NEW_DBID) == 0);
    CHECK(f.db.appendHeld());  // appends held until the recovery compaction rewrites the file
    CHECK(f.db.durableHigh() == durable);
    for (uint8_t a = 1; a <= 6; a++) CHECK(f.has(a));
    // the recovery compaction then clears the hold and the reload is clean.
    f.settle(2000);
    CHECK(!f.db.appendHeld());
    CHECK(f.boot(2500));
    DbStats s2;
    f.db.stats(&s2);
    CHECK((s2.bootFlags & (DB_BOOT_TORN_TAIL | DB_BOOT_CORRUPT)) == 0);
    for (uint8_t a = 1; a <= 6; a++) CHECK(f.has(a));
  }
  // Mid-log corruption: flip a byte inside an early record, valid records follow -> new dbId,
  // peers zeroed, the valid entries after the hole stay indexed; a compaction rewrites it clean.
  {
    // find the second record's CRC region and flip a payload byte of it
    std::vector<uint8_t> corrupt = clean;
    // header is 20 + 12 = 32 bytes; records are 20 + presenceLen each. Flip a byte in record #2's body.
    size_t off = HUB_LOG_OVERHEAD + HUB_LOG_HEADER_PAYLOAD;  // record #1 start
    HubLogHead h;
    CHECK(hubLogParseHead(corrupt.data() + off, 16, &h));
    size_t rec1 = HUB_LOG_OVERHEAD + h.len;
    size_t rec2 = off + rec1 + HUB_LOG_HEAD_BYTES + 1;  // a body byte of record #2
    corrupt[rec2] ^= 0xFF;
    f.st.setFile(HUB_FILE_LOG, corrupt);
    // give the hub a stored peer so we can see it zeroed
    MemKv& kv = f.kv;
    HubPeerRecord pr;
    memset(&pr, 0, sizeof(pr));
    pr.id = id8(0x70);
    pr.dbId = id8(0x71);
    pr.wm = 5;
    uint8_t blob[HUB_PEER_BLOB_MAX];
    size_t bl = hubPeersBlobEncode(&pr, 1, blob);
    kv.putBlob(HUB_NVS_PEERS, std::vector<uint8_t>(blob, blob + bl));
    const Id8 dbIdBefore = makeId8(clean.data() + HUB_LOG_HEAD_BYTES);
    CHECK(f.boot(3000));
    DbStats s;
    f.db.stats(&s);
    CHECK((s.bootFlags & DB_BOOT_CORRUPT) != 0);
    CHECK((s.bootFlags & DB_BOOT_NEW_DBID) != 0);
    CHECK(f.db.dbId() != dbIdBefore);
    // the peer blob is zeroed (table emptied), persisted at settle
    CHECK(f.db.peerCount() == 0);
    // a recovery compaction was requested; drive it and confirm the reload is clean.
    f.gate.open();
    for (int i = 0; i < 100 && f.db.maintenanceDue(3000); i++) f.db.maintain(3000);
    CHECK(!f.db.appendHeld());
    CHECK(f.boot(4000));
    DbStats s2;
    f.db.stats(&s2);
    CHECK((s2.bootFlags & (DB_BOOT_CORRUPT | DB_BOOT_TORN_TAIL)) == 0);  // clean now
  }
}

static void driveCompaction(Fix& f, uint32_t now) {
  f.gate.open();
  f.db.requestCompaction();
  for (int i = 0; i < 300; i++) {
    f.db.maintain(now);
    if (f.db.compactPhase() == 0 && !f.db.maintenanceDue(now)) break;
  }
}

static void testCompaction() {
  g_group = "compaction";
  // A store with superseded entries: compaction drops them and keeps the current set.
  {
    Fix f;
    CHECK(f.boot(1000));
    for (uint8_t a = 1; a <= 10; a++) f.acc(userRec(a, 1600000000000LL));
    f.gate.open();
    f.db.flush(1000, false);
    // supersede half of them with newer versions, flush again
    for (uint8_t a = 1; a <= 5; a++) f.acc(userRec(a, 1600000000100LL));
    f.gate.open();
    f.db.flush(1000, false);
    DbStats pre;
    f.db.stats(&pre);
    CHECK(pre.records == 10);
    const uint32_t durableBefore = f.db.durableHigh();
    const uint32_t logBefore = pre.logBytes;
    driveCompaction(f, 1000);
    DbStats post;
    f.db.stats(&post);
    CHECK(post.records == 10);
    CHECK(post.logBytes < logBefore);              // superseded entries dropped
    CHECK(f.db.durableHigh() == durableBefore);    // no seq reuse / loss
    CHECK(post.compactions >= 1);
    for (uint8_t a = 1; a <= 10; a++) CHECK(f.has(a));
    // a reload gives the identical current set
    CHECK(f.boot(2000));
    for (uint8_t a = 1; a <= 10; a++) CHECK(f.has(a));
  }
  // Crash after lib.new is fully written but before the promote: boot removes lib.new, log intact.
  {
    Fix f;
    CHECK(f.boot(1000));
    for (uint8_t a = 1; a <= 6; a++) f.acc(userRec(a, 1600000000000LL));
    f.gate.open();
    f.db.flush(1000, false);
    for (uint8_t a = 1; a <= 3; a++) f.acc(userRec(a, 1600000000100LL));
    f.gate.open();
    f.db.flush(1000, false);
    f.gate.open();
    f.db.requestCompaction();
    // drive until the swap is pending (lib.new synced + closed, phase C_SWAP = 3)
    for (int i = 0; i < 100 && f.db.compactPhase() != 3; i++) f.db.maintain(1000);
    CHECK(f.db.compactPhase() == 3);
    CHECK(f.st.fileExists(HUB_FILE_NEW));
    f.st.crash(MemStorage::CRASH_DROP_TAIL);  // power loss before the rename
    CHECK(f.boot(2000));
    DbStats s;
    f.db.stats(&s);
    CHECK((s.bootFlags & DB_BOOT_NEW_REMOVED) != 0);
    CHECK(!f.st.fileExists(HUB_FILE_NEW));
    for (uint8_t a = 1; a <= 6; a++) CHECK(f.has(a));
  }
  // Fallback promote that crashes between remove(LOG) and rename: boot promotes lib.new.
  {
    Fix f;
    CHECK(f.boot(1000));
    for (uint8_t a = 1; a <= 6; a++) f.acc(userRec(a, 1600000000000LL));
    f.gate.open();
    f.db.flush(1000, false);
    for (uint8_t a = 1; a <= 3; a++) f.acc(userRec(a, 1600000000100LL));
    f.gate.open();
    f.db.flush(1000, false);
    f.st.fallbackPromote = true;
    f.st.crashInPromote = true;
    f.gate.open();
    f.db.requestCompaction();
    for (int i = 0; i < 100 && f.db.compactPhase() != 3; i++) f.db.maintain(1000);
    CHECK(f.db.compactPhase() == 3);
    f.db.maintain(1000);  // the swap: remove(LOG) then "power fails"
    CHECK(!f.st.fileExists(HUB_FILE_LOG));
    CHECK(f.st.fileExists(HUB_FILE_NEW));
    f.st.crash(MemStorage::CRASH_DROP_TAIL);  // recover the handles
    f.st.fallbackPromote = false;
    CHECK(f.boot(2000));
    DbStats s;
    f.db.stats(&s);
    CHECK((s.bootFlags & DB_BOOT_NEW_PROMOTED) != 0);
    for (uint8_t a = 1; a <= 6; a++) CHECK(f.has(a));
  }
}

static void testRecoveryMismatch() {
  g_group = "recovery-mismatch";
  // HEADER dbId != NVS db => new dbId, peers zeroed.
  {
    Fix f;
    HubDbSeed s = hubDbSeedEmpty();
    s.dbId = id8(0xAA);
    std::vector<uint8_t> p1 = presence(1);
    HubDbSeedEntry e = {1, zeroId8(), p1.data(), (uint16_t)p1.size()};
    s.entries = &e;
    s.nEntries = 1;
    CHECK(hubDbSeed(f.st, f.kv, s));
    f.kv.putBlob(HUB_NVS_DB, id8bytes(id8(0xBB)));  // mismatch
    CHECK(f.boot(1000));
    DbStats st;
    f.db.stats(&st);
    CHECK((st.bootFlags & DB_BOOT_HEADER_MISMATCH) != 0);
    CHECK((st.bootFlags & DB_BOOT_NEW_DBID) != 0);
    CHECK(f.db.dbId() != id8(0xAA) && f.db.dbId() != id8(0xBB));
    CHECK(f.has(1));  // the records survive a new dbId
  }
  // Missing lib.log with a stored dbId (and a peer wm) => LOG_CREATED | NEW_DBID, peers zeroed.
  {
    Fix f;
    f.kv.putBlob(HUB_NVS_DB, id8bytes(id8(0xCC)));
    HubPeerRecord pr;
    memset(&pr, 0, sizeof(pr));
    pr.id = id8(0x70);
    pr.dbId = id8(0xCC);
    pr.wm = 9;
    uint8_t blob[HUB_PEER_BLOB_MAX];
    size_t bl = hubPeersBlobEncode(&pr, 1, blob);
    f.kv.putBlob(HUB_NVS_PEERS, std::vector<uint8_t>(blob, blob + bl));
    f.st.deleteFile(HUB_FILE_LOG);
    CHECK(f.boot(1000));
    DbStats st;
    f.db.stats(&st);
    CHECK((st.bootFlags & DB_BOOT_LOG_CREATED) != 0);
    CHECK((st.bootFlags & DB_BOOT_NEW_DBID) != 0);
    CHECK(f.db.dbId() != id8(0xCC));
    CHECK(f.db.peerCount() == 0);
    CHECK(f.db.lastSeq() == 0 && f.db.durableHigh() == 0);
  }
  // Leftover lib.new alongside a good lib.log => removed (NEW_REMOVED), records intact.
  {
    Fix f;
    CHECK(f.boot(1000));
    for (uint8_t a = 1; a <= 3; a++) f.acc(presence(a));
    f.gate.open();
    f.db.flush(1000, false);
    f.settle(1000);
    std::vector<uint8_t> junk(40, 0xEE);
    f.st.setFile(HUB_FILE_NEW, junk);
    CHECK(f.boot(2000));
    DbStats st;
    f.db.stats(&st);
    CHECK((st.bootFlags & DB_BOOT_NEW_REMOVED) != 0);
    CHECK(!f.st.fileExists(HUB_FILE_NEW));
    for (uint8_t a = 1; a <= 3; a++) CHECK(f.has(a));
  }
  // NVS liveHigh above the max seq in the log => LIVE_LOST | NEW_DBID, peers zeroed, live cleared.
  {
    Fix f;
    HubDbSeed s = hubDbSeedEmpty();
    s.dbId = id8(0xDD);
    std::vector<uint8_t> p1 = presence(1);
    std::vector<uint8_t> p2 = presence(2);
    HubDbSeedEntry es[2] = {{1, zeroId8(), p1.data(), (uint16_t)p1.size()},
                            {2, zeroId8(), p2.data(), (uint16_t)p2.size()}};
    s.entries = es;
    s.nEntries = 2;
    s.liveHigh = 7;  // a forwarded record that never made it to the log
    CHECK(hubDbSeed(f.st, f.kv, s));
    CHECK(f.boot(1000));
    DbStats st;
    f.db.stats(&st);
    CHECK((st.bootFlags & DB_BOOT_LIVE_LOST) != 0);
    CHECK((st.bootFlags & DB_BOOT_NEW_DBID) != 0);
    CHECK(f.db.dbId() != id8(0xDD));
    CHECK(f.kv.u32(HUB_NVS_LIVE, 123) == 0);
  }
}

static void testFeed() {
  g_group = "feed";
  Fix f;
  CHECK(f.boot(1000));
  for (uint8_t a = 1; a <= 10; a++) f.acc(userRec(a, 1600000000000LL));
  // supersede key 3 (seq 3) with a newer version: the old seq must be skipped.
  f.acc(userRec(3, 1600000000100LL));
  f.gate.open();
  f.db.flush(1000, false);
  const uint32_t limit = f.db.durableHigh();

  // full walk: only current entries, ascending, no dup, seq 3 absent.
  FeedCursor c;
  FeedBudget b = {64, 4096};
  f.db.feedBegin(&c, 0, limit);
  std::vector<uint32_t> seqs;
  DbEntry e;
  uint32_t prev = 0;
  bool ascending = true;
  for (;;) {
    uint8_t s = f.db.feedNext(&c, &b, &e);
    if (s == DB_FEED_ENTRY) {
      if (e.seq <= prev) ascending = false;
      prev = e.seq;
      seqs.push_back(e.seq);
      continue;
    }
    if (s == DB_FEED_YIELD) continue;
    break;
  }
  CHECK(ascending);
  CHECK(seqs.size() == 10);  // 10 current keys
  bool has3 = false;
  for (uint32_t s : seqs) if (s == 3) has3 = true;
  CHECK(!has3);  // the superseded seq 3 is skipped (seq 11 carries key 3 now)

  // budget yields: with entries = 1, one ENTRY then YIELD.
  FeedCursor c2;
  FeedBudget b2 = {1, 4096};
  f.db.feedBegin(&c2, 0, limit);
  CHECK(f.db.feedNext(&c2, &b2, &e) == DB_FEED_ENTRY);
  CHECK(f.db.feedNext(&c2, &b2, &e) == DB_FEED_YIELD);

  // cursor survives a compaction: pull a few, compact, finish, total == 10 distinct ascending.
  FeedCursor c3;
  FeedBudget b3 = {3, 4096};
  f.db.feedBegin(&c3, 0, limit);
  std::vector<uint32_t> part;
  for (int i = 0; i < 3; i++) {
    if (f.db.feedNext(&c3, &b3, &e) == DB_FEED_ENTRY) part.push_back(e.seq);
  }
  driveCompaction(f, 1000);
  FeedBudget b3b = {64, 4096};
  for (;;) {
    uint8_t s = f.db.feedNext(&c3, &b3b, &e);
    if (s == DB_FEED_ENTRY) { part.push_back(e.seq); continue; }
    if (s == DB_FEED_YIELD) continue;
    break;
  }
  // every current key once, ascending across the compaction boundary
  CHECK(part.size() == 10);
  bool asc2 = true;
  for (size_t i = 1; i < part.size(); i++) if (part[i] <= part[i - 1]) asc2 = false;
  CHECK(asc2);
}

static void testCapacity() {
  g_group = "capacity";
  // Small cap (8 entries) to exercise eviction / FULL cheaply.
  {
    Fix f;
    CHECK(f.boot(1000, /*indexBytes*/ 8 * 12, /*dirtyBytes*/ 8192, /*liveMax*/ 400000));
    DbStats s0;
    f.db.stats(&s0);
    CHECK(s0.cap == 8);
    for (uint8_t a = 1; a <= 8; a++) CHECK(f.acc(presence(a)).result == DBR_ACCEPT);
    // a 9th PRESENCE (new key) at cap => FULL, hubFull set.
    DbAccept r = f.acc(presence(9));
    CHECK(r.result == DBR_FULL);
    CHECK(f.db.full());
    // a USER (non-presence) new key evicts the oldest PRESENCE (lowest seq = key 1).
    DbAccept r2 = f.acc(userRec(100, 1600000000000LL));
    CHECK(r2.result == DBR_ACCEPT && r2.evicted);
    CHECK(!f.has(1));   // oldest presence evicted
    CHECK(f.has(100));
    DbStats s1;
    f.db.stats(&s1);
    CHECK(s1.records == 8);
  }
  // Eviction falls back to the oldest TOMBSTONE when no PRESENCE remains.
  {
    Fix f;
    CHECK(f.boot(1000, 4 * 12, 8192, 400000));
    for (uint8_t a = 1; a <= 4; a++) CHECK(f.acc(tombstone(a, 1600000000000LL)).result == DBR_ACCEPT);
    DbAccept r = f.acc(userRec(50, 1600000000000LL));
    CHECK(r.result == DBR_ACCEPT && r.evicted);
    CHECK(!f.has(1));  // oldest tombstone evicted
    CHECK(f.has(50));
  }
  // hubFull persists and restores; the clear hysteresis fires takeRepullNeeded once.
  {
    Fix f;
    CHECK(f.boot(1000, 8 * 12, 8192, 400000));
    for (uint8_t a = 1; a <= 8; a++) f.acc(presence(a));
    CHECK(f.acc(presence(9)).result == DBR_FULL);
    f.gate.open();
    f.db.flush(1000, false);
    f.settle(1000);
    CHECK((f.kv.u32(HUB_NVS_FLAGS, 0) & HUB_FLAG_FULL) != 0);  // persisted
    // reboot with a BIG cap: hubFull should clear (hysteresis: records <= cap-64) and re-pull once.
    CHECK(f.beginReady(2000, 49152, 8192, 400000));  // no settle: see the restored flag first
    DbStats s;
    f.db.stats(&s);
    CHECK(s.full);  // restored from NVS at boot
    f.gate.open();
    for (int i = 0; i < 50 && f.db.maintenanceDue(2000); i++) f.db.maintain(2000);
    CHECK(!f.db.full());             // cleared by hysteresis
    CHECK(f.db.takeRepullNeeded());  // once
    CHECK(!f.db.takeRepullNeeded()); // not twice
  }
  // FS free < 64 KB refuses new keys (FULL) with MemStorage::setTotal.
  {
    Fix f;
    f.st.setTotal(65536);  // tiny FS
    CHECK(f.boot(1000, 49152, 8192, 400000));
    DbAccept r = f.acc(presence(1));
    CHECK(r.result == DBR_FULL);
    CHECK(f.db.full());
  }
}

static void testCollision() {
  g_group = "collision";
  Fix f;
  CHECK(f.boot(1000, 49152, 8192, 0, collideHash));
  CHECK(f.acc(presence(1)).result == DBR_ACCEPT);
  DbAccept r = f.acc(presence(2));  // a different key, the same forced hash
  CHECK(r.result == DBR_COLLISION);
  DbStats s;
  f.db.stats(&s);
  CHECK(s.collisions == 1);
  CHECK(f.has(1));   // key 1 stored
  CHECK(!f.has(2));  // key 2 rejected, nothing stored
}

static void testGating() {
  g_group = "gating";
  Fix f;
  CHECK(f.boot(1000));
  CHECK(f.st.violations == 0 && f.kv.violations == 0);  // boot stayed inside the gate
  // Close the flash gate (a timed job on air): accepts stay in RAM, flush defers, maintain is a
  // no-op, and nothing touches flash.
  const uint32_t stMut = f.st.mutations;
  const uint32_t kvW = f.kv.writes;
  f.gate.closeTimed();
  for (uint8_t a = 1; a <= 4; a++) CHECK(f.acc(presence(a)).result == DBR_ACCEPT);
  CHECK(f.db.flush(5000, false) == DB_FLUSH_DEFERRED);
  CHECK(!f.db.maintain(5000));
  CHECK(f.st.mutations == stMut && f.kv.writes == kvW);  // no flash work
  CHECK(f.st.violations == 0 && f.kv.violations == 0);
  // No index merge while a timed job is on air: the 4 new keys are pending inserts; maintain with
  // the light gate closed leaves them unmerged. Opening the light gate merges them.
  {
    DbStats sp;
    f.db.stats(&sp);
    CHECK(sp.pendingInserts == 4);
    f.db.maintain(5000);  // light gate still closed (timed job)
    f.db.stats(&sp);
    CHECK(sp.pendingInserts == 4);  // not merged
  }
  // The starvation guard: dirty older than 30 s + a 250 ms gap (< 400 but >= 200) => flush runs.
  // Clearing timed also opens the light gate, so the pending inserts merge on the next maintain.
  f.gate.timed = false;
  f.gate.cmd = false;
  f.gate.ota = false;
  f.gate.gap = 250;  // below the 400 ms normal gap
  f.db.maintain(5000);  // light gate open now: the pending inserts merge
  {
    DbStats sp;
    f.db.stats(&sp);
    CHECK(sp.pendingInserts == 0);  // merged once the light gate opened
  }
  CHECK(f.db.flush(5000, false) == DB_FLUSH_DEFERRED);  // not starved yet (dirtySince ~1000)
  CHECK(f.db.flush(1000 + HUB_DIRTY_STARVED_MS + 1, false) == DB_FLUSH_DONE);  // starved: 200 ms gap ok
  CHECK(f.st.violations == 0);
  // flush(force) is the one ungated exception.
  {
    Fix f2;
    CHECK(f2.boot(1000));
    for (uint8_t a = 1; a <= 3; a++) f2.acc(presence(a));
    f2.gate.closeTimed();
    f2.st.allowUngated = true;
    f2.kv.allowUngated = true;
    CHECK(f2.db.flush(2000, true) == DB_FLUSH_DONE);
    CHECK(f2.db.durableHigh() == 3);
    CHECK(f2.st.violations == 0 && f2.kv.violations == 0);
  }
}

static void testPeers() {
  g_group = "peers";
  Fix f;
  CHECK(f.boot(1000));
  for (uint8_t a = 1; a <= 3; a++) f.acc(presence(a));  // lastSeq 3, dirty
  // a peer commits a wm before the covering records are durable: its wm must NOT persist as > 0 yet.
  PeerState* ps = f.db.peerGet(id8(0x90), 2);
  CHECK(ps != NULL);
  ps->wm = 3;
  ps->dbId = f.db.dbId();
  f.db.peerCommitted(id8(0x90), 1700000000u, 1000);
  f.gate.open();
  for (int i = 0; i < 20 && f.db.maintenanceDue(1000); i++) f.db.maintain(1000);
  // the records are still dirty (never flushed), so the safe wm is 0 -> persisted wm 0
  {
    std::vector<uint8_t> blob = f.kv.blob(HUB_NVS_PEERS);
    if (!blob.empty()) {
      HubPeerRecord recs[HUB_PEERS_MAX];
      int n = hubPeersBlobDecode(blob.data(), blob.size(), recs, HUB_PEERS_MAX);
      bool found0 = false;
      for (int i = 0; i < n; i++) if (recs[i].id == id8(0x90)) found0 = (recs[i].wm == 0);
      CHECK(found0 || n == 0);
    }
  }
  // flush: the commit becomes safe; persist; reload shows the wm.
  f.gate.open();
  CHECK(f.db.flush(1000, false) == DB_FLUSH_DONE);
  f.settle(1000);
  {
    std::vector<uint8_t> blob = f.kv.blob(HUB_NVS_PEERS);
    CHECK(!blob.empty());
    HubPeerRecord recs[HUB_PEERS_MAX];
    int n = hubPeersBlobDecode(blob.data(), blob.size(), recs, HUB_PEERS_MAX);
    bool ok = false;
    for (int i = 0; i < n; i++) if (recs[i].id == id8(0x90) && recs[i].wm == 3) ok = true;
    CHECK(ok);
  }
  // at most once per 60 s: a second commit within the window writes nothing new.
  const int before = f.kv.keyWrites[HUB_NVS_PEERS];
  ps = f.db.peerGet(id8(0x90), 2);
  ps->wm = 3;
  f.db.peerCommitted(id8(0x90), 1700000000u, 1500);
  f.gate.open();
  for (int i = 0; i < 20 && f.db.maintenanceDue(1500); i++) f.db.maintain(1500);
  CHECK(f.kv.keyWrites[HUB_NVS_PEERS] == before);  // no extra write (same bytes + 60 s rule)
  // zeroAllWm persists wm 0.
  f.db.zeroAllWm(2000);
  f.gate.open();
  for (int i = 0; i < 20 && f.db.maintenanceDue(2000); i++) f.db.maintain(2000);
  {
    std::vector<uint8_t> blob = f.kv.blob(HUB_NVS_PEERS);
    HubPeerRecord recs[HUB_PEERS_MAX];
    int n = hubPeersBlobDecode(blob.data(), blob.size(), recs, HUB_PEERS_MAX);
    bool zeroed = true;
    for (int i = 0; i < n; i++) if (recs[i].wm != 0) zeroed = false;
    CHECK(zeroed);
  }
  // LRU reuse: filling past 8 keeps the table at 8.
  Fix g;
  CHECK(g.boot(1000));
  for (uint8_t a = 0; a < 10; a++) g.db.peerGet(id8((uint8_t)(0xA0 + a)), 2);
  CHECK(g.db.peerCount() == HUB_PEERS_MAX);
}

static void testReset() {
  g_group = "sync_reset";
  Fix f;
  CHECK(f.boot(1000));
  GroupState grp;
  memset(&grp, 0, sizeof(grp));
  grp.grouped = true;
  grp.id = id8(0xE0);
  for (int i = 0; i < 16; i++) grp.key[i] = (uint8_t)(i + 1);
  f.db.setGroup(grp, 1000);
  for (uint8_t a = 1; a <= 5; a++) f.acc(presence(a));
  f.gate.open();
  f.db.flush(1000, false);
  f.settle(1000);
  const Id8 oldDbId = f.db.dbId();
  const Id8 newId = id8(0xF0);
  // reset while the flash gate is closed: DB_RESETTING, nothing written.
  f.gate.closeTimed();
  const uint32_t mut = f.st.mutations;
  f.db.requestReset(newId, 2000);
  CHECK(f.db.state() == DB_RESETTING && !f.db.ready());
  CHECK(!f.db.maintain(2000));
  CHECK(f.st.mutations == mut);
  // open the gate: the wipe runs.
  f.gate.open();
  for (int i = 0; i < 20 && !f.db.ready(); i++) f.db.maintain(2000);
  CHECK(f.db.ready());
  CHECK(f.db.dbId() == newId && f.db.dbId() != oldDbId);
  CHECK(f.db.lastSeq() == 0 && f.db.durableHigh() == 0);
  CHECK(f.db.peerCount() == 0);
  for (uint8_t a = 1; a <= 5; a++) CHECK(!f.has(a));  // library wiped
  CHECK(f.db.group().grouped && f.db.group().id == grp.id);  // group kept
  CHECK(!f.db.full());
  CHECK(f.kv.u32(HUB_NVS_LIVE, 42) == 0);
  // the reset survives a reload (dbId in NVS).
  f.settle(2000);
  CHECK(f.boot(3000));
  CHECK(f.db.dbId() == newId);
}

static void testReserveLive() {
  g_group = "reserveLive";
  Fix f;
  CHECK(f.boot(1000));
  for (uint8_t a = 1; a <= 2; a++) f.acc(presence(a));
  f.gate.open();
  f.db.flush(1000, false);  // durable = 2
  f.settle(1000);
  // a durable seq: true, no NVS write.
  const int w0 = f.kv.keyWrites[HUB_NVS_LIVE];
  CHECK(f.db.reserveLive(2, 1000));
  CHECK(f.kv.keyWrites[HUB_NVS_LIVE] == w0);
  // a non-durable seq with the gate open: true, exactly one write, NVS live updated.
  f.acc(presence(3));  // seq 3 dirty
  f.gate.open();
  CHECK(f.db.reserveLive(3, 1000));
  CHECK(f.kv.u32(HUB_NVS_LIVE, 0) == 3);
  const int w1 = f.kv.keyWrites[HUB_NVS_LIVE];
  CHECK(f.db.reserveLive(3, 1000));  // already reserved: no new write
  CHECK(f.kv.keyWrites[HUB_NVS_LIVE] == w1);
  // the gate closed: a higher non-durable seq is refused and counted.
  f.acc(presence(4));
  f.gate.closeTimed();
  CHECK(!f.db.reserveLive(4, 1000));
  DbStats s;
  f.db.stats(&s);
  CHECK(s.liveSkipped >= 1);
}

// A storage-conformance pass shared by MemStorage and PosixStorage.
static void storageConformance(Storage& st, const char* which) {
  g_group = which;
  CHECK(st.mounted());
  CHECK(st.remove(HUB_FILE_LOG) && st.remove(HUB_FILE_NEW));
  CHECK(!st.exists(HUB_FILE_LOG));
  CHECK(st.open(HUB_FILE_LOG, true));
  const uint8_t a[5] = {1, 2, 3, 4, 5};
  CHECK(st.append(HUB_FILE_LOG, a, 5));
  CHECK(st.size(HUB_FILE_LOG) == 5);  // visible before sync
  uint8_t buf[8] = {0};
  CHECK(st.read(HUB_FILE_LOG, 0, buf, 5) == 5 && memcmp(buf, a, 5) == 0);
  CHECK(st.sync(HUB_FILE_LOG));
  const uint8_t b[3] = {6, 7, 8};
  CHECK(st.append(HUB_FILE_LOG, b, 3));
  CHECK(st.read(HUB_FILE_LOG, 5, buf, 3) == 3 && memcmp(buf, b, 3) == 0);
  CHECK(st.read(HUB_FILE_LOG, 7, buf, 8) == 1);  // clamped to EOF
  CHECK(st.sync(HUB_FILE_LOG));
  st.close(HUB_FILE_LOG);
  // promoteNew: NEW replaces LOG atomically.
  CHECK(st.open(HUB_FILE_NEW, true));
  const uint8_t n[4] = {9, 10, 11, 12};
  CHECK(st.append(HUB_FILE_NEW, n, 4) && st.sync(HUB_FILE_NEW));
  st.close(HUB_FILE_NEW);
  CHECK(st.promoteNew());
  CHECK(st.exists(HUB_FILE_LOG) && !st.exists(HUB_FILE_NEW));
  CHECK(st.open(HUB_FILE_LOG, false));
  CHECK(st.size(HUB_FILE_LOG) == 4);
  CHECK(st.read(HUB_FILE_LOG, 0, buf, 4) == 4 && memcmp(buf, n, 4) == 0);
  st.close(HUB_FILE_LOG);
}

static void testBackends() {
  MemStorage mem;
  storageConformance(mem, "MemStorage");

  char tmpl[] = "/tmp/hubdbXXXXXX";
  char* dir = mkdtemp(tmpl);
  if (!dir) { printf("  FAIL [posix] mkdtemp\n"); g_failures++; return; }
  {
    PosixStorage px(dir);
    CHECK(px.makeDir());
    storageConformance(px, "PosixStorage");
  }
  // A HubDbImpl end-to-end on PosixStorage: accept, flush, reload.
  {
    g_group = "PosixStorage/db";
    ScriptGate gate;
    ScriptRng rng;
    MemKv kv;
    std::vector<uint32_t> idx(16384, 0), ckpt(1024, 0);
    std::vector<uint8_t> dirty(8192, 0), io(8192, 0);
    PosixStorage px(dir);
    px.makeDir();
    px.remove(HUB_FILE_LOG);  // the conformance pass left files here; start clean
    px.remove(HUB_FILE_NEW);
    px.setUsageTotal(1441792);
    HubDbConfig c;
    memset(&c, 0, sizeof(c));
    c.storage = &px;
    c.kv = &kv;
    c.gate = &gate;
    c.rng = &rng;
    c.indexMem = idx.data();
    c.indexBytes = 49152;
    c.dirtyMem = dirty.data();
    c.dirtyBytes = 8192;
    c.ckptMem = ckpt.data();
    c.ckptBytes = HUB_CKPT_BYTES;
    c.ioMem = io.data();
    c.ioBytes = HUB_DB_IO_BYTES;
    c.liveMaxBytes = 400000;
    HubDbImpl db;
    db.begin(c, 1000);
    for (int i = 0; i < 100 && !db.ready() && db.state() != DB_FAILED; i++) db.maintain(1000);
    CHECK(db.ready());
    for (uint8_t a = 1; a <= 5; a++) {
      std::vector<uint8_t> p = presence(a);
      CHECK(db.accept(p.data(), p.size(), zeroId8(), false, 0, true, 1000).result == DBR_ACCEPT);
    }
    CHECK(db.flush(1000, false) == DB_FLUSH_DONE);
    for (int i = 0; i < 50 && db.maintenanceDue(1000); i++) db.maintain(1000);
    const Id8 idBefore = db.dbId();
    // reload
    HubDbImpl db2;
    db2.begin(c, 2000);
    for (int i = 0; i < 100 && !db2.ready() && db2.state() != DB_FAILED; i++) db2.maintain(2000);
    CHECK(db2.ready());
    CHECK(db2.lastSeq() == 5 && db2.durableHigh() == 5);
    CHECK(db2.dbId() == idBefore);
    DbEntry e;
    for (uint8_t a = 1; a <= 5; a++) CHECK(db2.lookup(keyOf(a), &e));
  }
  // cleanup
  std::string f1 = std::string(dir) + "/lib.log";
  std::string f2 = std::string(dir) + "/lib.new";
  unlink(f1.c_str());
  unlink(f2.c_str());
  rmdir(dir);
}

int main() {
  testFormat();
  testAcceptApply();
  testAppendFlushReload();
  testDurableOnly();
  testPowerLossFuzz();
  testCompaction();
  testRecoveryMismatch();
  testFeed();
  testCapacity();
  testCollision();
  testGating();
  testPeers();
  testReset();
  testReserveLive();
  testBackends();

  if (g_failures) {
    printf("test_hub_db: %d/%d checks FAILED\n", g_failures, g_checks);
    return 1;
  }
  printf("test_hub_db: all %d checks passed\n", g_checks);
  return 0;
}

#endif  // ARDUINO
