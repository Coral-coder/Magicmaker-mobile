// Runs every E9 effect in ios/BandFrameCheck/vectors.txt.gz (captured from the band firmware)
// through band_engine.h and checks it frame for frame. Usage: zcat vectors.txt.gz | ./vectors_test
#include <stdio.h>
#include <string.h>
#include <string>
#include <iostream>
#include "../../band_engine.h"

static std::string runs(const mb::Frame* f, int n) {
    std::string out;
    int cnt = 0, lastDur = 0;
    std::string lastHex;
    char buf[40];
    for (int i = 0; i < n; i++) {
        std::string h;
        for (int k = 0; k < 5; k++) {
            snprintf(buf, sizeof buf, "%02x%02x%02x", f[i].leds[k].r, f[i].leds[k].g, f[i].leds[k].b);
            h += buf;
        }
        if (cnt > 0 && f[i].durationMs == lastDur && h == lastHex) {
            cnt++;
            continue;
        }
        if (cnt > 0) {
            snprintf(buf, sizeof buf, "%d*%d*", cnt, lastDur);
            if (!out.empty()) out += ",";
            out += buf + lastHex;
        }
        cnt = 1;
        lastDur = f[i].durationMs;
        lastHex = h;
    }
    if (cnt > 0) {
        snprintf(buf, sizeof buf, "%d*%d*", cnt, lastDur);
        if (!out.empty()) out += ",";
        out += buf + lastHex;
    }
    return out;
}

int main() {
    std::string line;
    int total = 0, fails = 0;
    static mb::Timeline t;
    while (std::getline(std::cin, line)) {
        size_t sp = line.find(' ');
        if (sp == std::string::npos) continue;
        total++;
        std::string hex = line.substr(0, sp), want = line.substr(sp + 1);
        uint8_t body[64];
        int n = mb::detail::parseHex(hex.c_str(), body, sizeof body);
        std::string got;
        if (n <= (int)sizeof body && mb::render(body, n, &t))
            got = runs(t.main, 30) + "|" + runs(t.fade, t.fadeCount);
        else
            got = "-";
        if (got != want) {
            fails++;
            if (fails <= 15)
                printf("MISMATCH %s\n  got  %.200s\n  want %.200s\n", hex.c_str(), got.c_str(), want.c_str());
        }
    }
    printf("BAND: %d/%d E9 effects frame-exact against the band firmware\n", total - fails, total);
    return fails == 0 && total > 8000 ? 0 : 1;
}
