// heard_store.h: the MagicBand patterns the strip has heard (firmware 2.1), kept so the Magic Maker
// app can add the ones it lacks to its library. Only packets heard_filter.h calls show control and
// not noise are kept (the same test the transmitters' hub scanner uses). Each kept packet is the
// whole manufacturer data, company id first (83 01 ...), up to 29 bytes as it was on the air.
// Exact duplicates are kept once (the strongest signal is remembered). When full, the oldest goes.
// Pure C++, no Arduino: host-tested in test/host/heard_store_test.cpp.
#pragma once

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "heard_filter.h"

namespace mb {

struct HeardEntry {
    uint8_t len;
    int8_t rssi;
    uint8_t data[29];
};

static const int kHeardMax = 32;

struct HeardStore {
    HeardEntry e[kHeardMax];
    int count = 0;

    /// 1 = kept as new, 0 = already kept, -1 = not a pattern (noise, not show control, too long).
    int add(const uint8_t* p, int n, int8_t rssi) {
        if (!p || n < 3 || n > 29 || !hfShouldLearn(p, (size_t)n)) return -1;
        for (int i = 0; i < count; i++) {
            if (e[i].len == n && !memcmp(e[i].data, p, (size_t)n)) {
                if (rssi > e[i].rssi) e[i].rssi = rssi;
                return 0;
            }
        }
        if (count == kHeardMax) {
            memmove(e, e + 1, sizeof(HeardEntry) * (kHeardMax - 1));
            count--;
        }
        HeardEntry& x = e[count++];
        memset(&x, 0, sizeof(x));
        x.len = (uint8_t)n;
        x.rssi = rssi;
        memcpy(x.data, p, (size_t)n);
        return 1;
    }

    void clear() { count = 0; }

    /// The bytes saved to flash: the entries as they are.
    size_t blobSize() const { return (size_t)count * sizeof(HeardEntry); }
    const void* blob() const { return e; }

    /// Takes back what blob() saved; drops anything that no longer passes (a newer filter).
    void load(const void* b, size_t n) {
        count = 0;
        if (!b) return;
        const size_t k = n / sizeof(HeardEntry);
        const HeardEntry* in = (const HeardEntry*)b;
        for (size_t i = 0; i < k && i < (size_t)kHeardMax; i++) {
            HeardEntry x;
            memcpy(&x, in + i, sizeof(x));
            if (x.len >= 3 && x.len <= 29) add(x.data, x.len, x.rssi);
        }
    }
};

}  // namespace mb
