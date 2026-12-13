// Receive rules (band_receive.h) and strip mapping (strip_map.h), on the examples in
// docs/PACKET_REFERENCE.md.
#include <stdio.h>
#include "../../band_receive.h"
#include "../../strip_map.h"

static int fails = 0;
#define CHECK(c)                                                    \
    do {                                                            \
        if (!(c)) {                                                 \
            printf("FAIL line %d: %s\n", __LINE__, #c);             \
            fails++;                                                \
        }                                                           \
    } while (0)

static mb::Received take(mb::Receiver& r, const char* hex, int rssi, uint32_t ms) {
    uint8_t b[64];
    int n = mb::detail::parseHex(hex, b, sizeof b);
    return r.take(b, n, rssi, ms);
}

int main() {
    {
        mb::Receiver r;
        // Full range effect (PACKET_REFERENCE §8 example).
        auto x = take(r, "8301E905002E0EF5B0", -80, 0);
        CHECK(x.kind == mb::Received::Effect && x.bodyLen == 5 && x.gateDbm == -90);
        CHECK(x.body[0] == 0x00 && x.body[4] == 0xB0);
        // Weaker than -90: ignored.
        CHECK(take(r, "8301E905002E0EF5B0", -95, 0).kind == mb::Received::Ignored);
        // Not Disney.
        CHECK(take(r, "4C00E905002E0EF5B0", -40, 0).kind == mb::Received::Ignored);
        // Bare wake: no effect.
        CHECK(take(r, "8301CC03000100", -40, 0).kind == mb::Received::NoEffect);
    }
    {
        mb::Receiver r;
        // CC03 then E1: the band reads E1 as the gate -> -31 dBm.
        auto x = take(r, "8301CC03000100E100E90500090E00B0", -40, 0);
        CHECK(x.kind == mb::Received::Ignored && x.gateDbm == -31);
        x = take(r, "8301CC03000100E100E90500090E00B0", -30, 100);  // same marker within 5 s
        CHECK(x.kind == mb::Received::Ignored);
        x = take(r, "8301CC03000100E100E90500090E00B0", -30, 6000);
        CHECK(x.kind == mb::Received::Effect && x.gateDbm == -31);
    }
    {
        mb::Receiver r;
        // CC03 then E9 -> -23 dBm.
        CHECK(take(r, "8301CC03000100E905002E0EF5B0", -30, 0).kind == mb::Received::Ignored);
        CHECK(take(r, "8301CC03000100E905002E0EF5B0", -20, 0).kind == mb::Received::Effect);
        // CC04 ... 80 -> -90 (every band).
        auto x = take(r, "8301CC0400010080E905002E0EF5B0", -85, 0);
        CHECK(x.kind == mb::Received::Effect && x.gateDbm == -90);
        // CC04 ... CE -> -50.
        x = take(r, "8301CC04000100CEE905002E0EF5B0", -55, 0);
        CHECK(x.kind == mb::Received::Ignored && x.gateDbm == -50);
        r.honourGate = false;
        CHECK(take(r, "8301CC04000100CEE905002E0EF5B0", -55, 0).kind == mb::Received::Effect);
        r.honourGate = true;
        r.rssiOffsetDb = 10;
        CHECK(take(r, "8301CC04000100CEE905002E0EF5B0", -55, 0).kind == mb::Received::Effect);
    }
    {
        mb::Receiver r;
        // Different markers are independent; the length byte's top bits are ignored.
        CHECK(take(r, "8301E100E905002E0EF5B0", -40, 0).kind == mb::Received::Effect);
        CHECK(take(r, "8301E200E905002E0EF5B0", -40, 10).kind == mb::Received::Effect);
        CHECK(take(r, "8301E100E905002E0EF5B0", -40, 20).kind == mb::Received::Ignored);
        CHECK(take(r, "8301E3E0E925002E0EF5B0", -40, 30).kind == mb::Received::Effect);
    }
    {
        // Strip mapping: green curve undone, segments, current budget.
        CHECK(mb::intendedColour(mb::RGB8{0xE6, 0xBD, 0xFF}).g == 224);
        CHECK(mb::intendedColour(mb::RGB8{0xFF, 0, 0}).g == 0);
        mb::StripSettings s;
        s.count = 10;
        s.brightness = 255;
        s.budgetMa = 0;
        s.trueGreen = false;
        mb::RGB8 band[5] = {{255, 0, 0}, {0, 255, 0}, {0, 0, 255}, {1, 2, 3}, {9, 9, 9}};
        uint8_t out[30];
        mb::mapFrame(band, s, out);
        CHECK(out[0] == 255 && out[3] == 255 && out[7] == 255 && out[29] == 9);
        s.order[0] = 3;
        s.orderLen = 1;
        mb::mapFrame(band, s, out);
        CHECK(out[27] == 1 && out[28] == 2 && out[29] == 3);
        // 10 LEDs full white = 600 mA + 10 idle; a 310 mA budget halves it.
        mb::RGB8 white[5] = {{255, 255, 255}, {255, 255, 255}, {255, 255, 255}, {255, 255, 255}, {255, 255, 255}};
        s.orderLen = 5;
        s.budgetMa = 310;
        mb::mapFrame(white, s, out);
        CHECK(out[0] == 127);
        // Two sections: 4 + 6 LEDs, order 0 1 (red, green). The first runs red then green; the
        // second, flipped, runs green then red from its start, so the fold lines them up.
        s.budgetMa = 0;
        s.order[0] = 0;
        s.order[1] = 1;
        s.orderLen = 2;
        s.split = 4;
        s.flip = true;
        mb::mapFrame(band, s, out);
        CHECK(out[0] == 255 && out[1] == 0);       // LED 0 red
        CHECK(out[3 * 3 + 1] == 255);              // LED 3 green
        CHECK(out[3 * 4 + 1] == 255);              // LED 4 (second section start) green
        CHECK(out[3 * 9] == 255 && out[3 * 9 + 1] == 0);  // LED 9 (its far end) red
        s.flip = false;
        mb::mapFrame(band, s, out);
        CHECK(out[3 * 4] == 255 && out[3 * 4 + 1] == 0);  // unflipped: second section starts red
        CHECK(out[3 * 9 + 1] == 255);
        s.split = 0;
    }
    {
        // Playback timing on a rendered effect: pre-delay, loops, fade, end.
        static mb::Timeline t;
        uint8_t body[] = {0x02, 0x2E, 0x0E, 0xF5, 0xB0};  // 40 ms pre-delay, solid red
        CHECK(mb::render(body, sizeof body, &t));
        CHECK(t.preDelayMs == 40);
        mb::RGB8 l[5];
        bool end;
        t.ledsAt(10, l, &end);
        CHECK(!end && l[0].r == 0);
        t.ledsAt(100, l, &end);
        CHECK(!end && l[0].r > 0);
        t.ledsAt(t.totalMs() + 1, l, &end);
        CHECK(end);
    }
    printf("receive/strip tests: %s\n", fails ? "FAILED" : "all passed");
    return fails ? 1 : 0;
}
