// looks.h: the button cycle, packet classification and what the strip plays for each look.
#include <stdio.h>
#include "../../band_engine.h"
#include "../../looks.h"

static int fails = 0;
#define CHECK(c)                                                    \
    do {                                                            \
        if (!(c)) {                                                 \
            printf("FAIL line %d: %s\n", __LINE__, #c);             \
            fails++;                                                \
        }                                                           \
    } while (0)

static void hexOf(const mb::Look& l, char* out) {
    static const char d[] = "0123456789ABCDEF";
    for (int i = 0; i < l.len; i++) {
        out[2 * i] = d[l.pkt[i] >> 4];
        out[2 * i + 1] = d[l.pkt[i] & 15];
    }
    out[2 * l.len] = 0;
}

int main() {
    char hex[80], name[32];
    // Pings and unrelated packets are never looks.
    CHECK(mb::classifyHex("8301CC03000100").kind == mb::Look::NONE);
    CHECK(mb::classifyHex("4C00E905002E0EF5B0").kind == mb::Look::NONE);
    CHECK(mb::classifyHex("8301E905002E0EF5B0").kind == mb::Look::BAND);

    CHECK(mb::kCycleCount == 17 + 1 + 16);
    // First: Cyan Starlight code, StarlightSerial.buildHex(defaultSerial, 0).
    mb::Look l = mb::cycleLook(0, name, sizeof name);
    hexOf(l, hex);
    CHECK(!strcmp(hex, "8301CF9B00C42922EFD819F22A6200"));
    CHECK(l.kind == mb::Look::STARLIGHT && l.colour == 0 && !strcmp(name, "Cyan"));
    l = mb::cycleLook(16, name, sizeof name);
    hexOf(l, hex);
    CHECK(!strcmp(hex, "8301CF9B00C42922EFD819F22A621B") && !strcmp(name, "White") && l.colour == 0x1B);
    l = mb::cycleLook(17, name, sizeof name);
    hexOf(l, hex);
    CHECK(l.kind == mb::Look::BAND && !strcmp(hex, mb::kRainbowFinaleHex) && !strcmp(name, "Rainbow"));
    l = mb::cycleLook(18, name, sizeof name);
    hexOf(l, hex);
    CHECK(l.kind == mb::Look::NEWWAND && !strcmp(hex, "8301CF0B00C020224EAC7807866E80") && !strcmp(name, "New Wand E80"));
    CHECK(l.colour == 0x00);
    l = mb::cycleLook(33, name, sizeof name);
    hexOf(l, hex);
    CHECK(!strcmp(hex, "8301CF0B00C020224EAC7807866E8F") && l.colour == 0x0F && !strcmp(name, "New Wand E8F"));
    // Wraps.
    l = mb::cycleLook(34);
    CHECK(l.kind == mb::Look::STARLIGHT && l.colour == 0);
    l = mb::cycleLook(-1);
    CHECK(l.kind == mb::Look::NEWWAND && l.colour == 0x0F);

    // Every look renders on the band engine, and a solid holds (always on) for a long time.
    for (int i = 0; i < mb::kCycleCount; i++) {
        mb::Look c = mb::cycleLook(i);
        uint8_t body[32];
        int n = mb::displayBody(c, body);
        CHECK(n >= 3);
        static mb::Timeline t;
        bool ok = mb::render(body, n, &t);
        CHECK(ok);
        if (!ok) printf("  look %d does not render\n", i);
        if (i == 0) printf("solid cyan always-on: %d ms\n", t.totalMs());
        if (i == 17) printf("rainbow finale: %d ms\n", t.totalMs());
    }
    // Timing: band commands get the wake ping, wand codes do not.
    CHECK(mb::wantsWake(mb::cycleLook(17)) && !mb::wantsWake(mb::cycleLook(0)) && !mb::wantsWake(mb::cycleLook(18)));
    CHECK(mb::burstMs(mb::cycleLook(0)) == 500 && mb::burstMs(mb::cycleLook(18)) == 2000);
    // effectBody skips gate and guard.
    uint8_t b[32], p[40];
    int n = mb::detail::parseHex("8301CC03000100E100E90500090E00B0", p, sizeof p);
    CHECK(mb::effectBody(p, n, b) == 5 && b[0] == 0 && b[4] == 0xB0);
    if (fails) {
        printf("%d looks checks failed\n", fails);
        return 1;
    }
    printf("looks: all checks passed\n");
    return 0;
}
