// Host tests for heard_store.h: what the strip keeps of the patterns it hears.
#include <cstdio>
#include <string>
#include <vector>

#include "../../heard_store.h"

static int checks = 0, failures = 0;
#define CHECK(x)                                                \
    do {                                                        \
        checks++;                                               \
        if (!(x)) {                                             \
            failures++;                                         \
            std::fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #x); \
        }                                                       \
    } while (0)

static std::vector<uint8_t> hx(const std::string& h) {
    std::vector<uint8_t> b;
    for (size_t i = 0; i + 1 < h.size(); i += 2) b.push_back((uint8_t)std::stoul(h.substr(i, 2), nullptr, 16));
    return b;
}

static int add(mb::HeardStore& s, const std::string& h, int rssi = -60) {
    const std::vector<uint8_t> b = hx(h);
    return s.add(b.data(), (int)b.size(), (int8_t)rssi);
}

int main() {
    mb::HeardStore s;
    // Noise is never kept.
    CHECK(add(s, "8301C0112233445566") == -1);
    CHECK(add(s, "83010F11AABBCCDDEE") == -1);
    CHECK(add(s, "8301CC03000100") == -1);
    CHECK(add(s, "4C000215") == -1);
    CHECK(s.count == 0);
    // An effect is kept once; a repeat is known and keeps the stronger signal.
    CHECK(add(s, "8301E9050E0102030405", -80) == 1);
    CHECK(add(s, "8301E9050E0102030405", -50) == 0);
    CHECK(add(s, "8301E9050E0102030405", -90) == 0);
    CHECK(s.count == 1 && s.e[0].rssi == -50 && s.e[0].len == 10);
    // A wand code is kept too.
    CHECK(add(s, "8301CF0B0102030405060708090A0B") == 1);
    CHECK(s.count == 2);
    // Full: the oldest goes.
    s.clear();
    for (int i = 0; i < mb::kHeardMax + 3; i++) {
        char h[64];
        std::snprintf(h, sizeof(h), "8301E9050E01020304%02X", i);
        CHECK(add(s, h) == 1);
    }
    CHECK(s.count == mb::kHeardMax);
    CHECK(s.e[0].data[9] == 3 && s.e[mb::kHeardMax - 1].data[9] == mb::kHeardMax + 2);
    // Saved and loaded back unchanged.
    std::vector<uint8_t> blob((const uint8_t*)s.blob(), (const uint8_t*)s.blob() + s.blobSize());
    mb::HeardStore t;
    t.load(blob.data(), blob.size());
    CHECK(t.count == s.count);
    CHECK(!memcmp(t.e, s.e, s.blobSize()));
    // A damaged blob loses only the bad entries.
    blob[0] = 0;  // first entry's length
    t.load(blob.data(), blob.size());
    CHECK(t.count == s.count - 1);
    t.load(nullptr, 0);
    CHECK(t.count == 0);
    if (failures) {
        std::fprintf(stderr, "heard_store_test: %d of %d checks FAILED\n", failures, checks);
        return 1;
    }
    std::printf("heard_store_test: all %d checks passed\n", checks);
    return 0;
}
