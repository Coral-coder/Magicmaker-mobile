// strip_map.h: turns the band's five LEDs into colours for a long addressable strip.
//
// - Green: the band's frames carry green already bent by its green-correction curve (its green LED
//   is brighter). The strip gets the green the effect meant, recovered the same way the app's
//   preview does (BandRGB.intendedGreen in ios/MagicMaker/Core/BandFrameGenerator.swift).
// - Layout: the strip is cut into equal segments; each segment shows one band LED, in the order
//   given (default 0 1 2 3 4: centre core, then the corners clockwise from top-right). An order of
//   "0" makes the whole strip the centre LED; "1 2 3 4 0 4 3 2 1" mirrors it, and so on.
// - Sections: with split N the first N LEDs and the rest each show the whole layout on their own;
//   flip runs the second section back the other way, for a strip folded over at the split.
// - Power: a brightness scale, then a current budget. Each lit channel is estimated at 20 mA at
//   full (the usual WS2812B figure); if the frame would draw more than the budget, the whole frame
//   is dimmed to fit.

#pragma once
#include <math.h>
#include <stdint.h>
#include <string.h>
#include "band_engine.h"

namespace mb {

// The band's green curve (indexed by green >> 3) with its top end, as the app's preview uses it.
static const double kGreenCurve[33] = {0,   1,   1,   2,   3,   5,   7,   9,   12,  16,  20,
                                       24,  29,  35,  41,  48,  55,  63,  71,  80,  90,  100,
                                       111, 122, 134, 147, 160, 174, 189, 204, 220, 237, 255};

/// The band frame's colour with green as the effect intended it.
inline RGB8 intendedColour(RGB8 c) {
    if (c.g == 0) return c;
    const double rb = c.r > c.b ? c.r : c.b;
    const double scale = rb >= c.g ? 255.0 / rb : 1.0;
    double v = c.g * scale;
    if (v > 255.0) v = 255.0;
    int i = 0;
    while (i < 31 && kGreenCurve[i + 1] <= v) i++;
    const double span = kGreenCurve[i + 1] - kGreenCurve[i];
    double frac = span > 0 ? (v - kGreenCurve[i]) / span : 0;
    if (frac > 1.0) frac = 1.0;
    double g = (i + frac) * 8.0;
    if (g > 255.0) g = 255.0;
    g /= scale;
    long gi = lround(g);
    if (gi > 255) gi = 255;
    if (gi < 0) gi = 0;
    return RGB8{c.r, (uint8_t)gi, c.b};
}

struct StripSettings {
    int count = 300;             // LEDs on the strip
    uint8_t brightness = 128;    // 0..255 scale on every channel
    int budgetMa = 2000;         // 0 = no current limit
    bool trueGreen = true;       // undo the band's green curve
    uint8_t order[16] = {0, 1, 2, 3, 4};
    int orderLen = 5;            // segments (1..16), each one band LED 0..4
    int split = 0;               // LEDs in the first section; 0 = one section, the whole strip
    bool flip = true;            // the second section runs back the other way (strip folded over)
};

namespace detail {

/// One section of the strip [start, start+len): the order's segments spread over its length,
/// from its far end back when reverse. Returns the section's current estimate (mA at dim 1).
inline double fillSection(const RGB8* c, const StripSettings& s, int start, int len, bool reverse,
                          double dim, uint8_t* out) {
    const int segs = s.orderLen > 0 ? s.orderLen : 1;
    double ma = 0;
    for (int k = 0; k < segs; k++) {
        const int a = (int)((long)len * k / segs), b = (int)((long)len * (k + 1) / segs);
        RGB8 x = c[s.order[k] % 5];
        ma += (b - a) * ((x.r + x.g + x.b) * 20.0 / 255.0);
        if (!out) continue;
        if (dim < 1.0) {
            x.r = (uint8_t)(x.r * dim);
            x.g = (uint8_t)(x.g * dim);
            x.b = (uint8_t)(x.b * dim);
        }
        for (int j = a; j < b; j++) {
            const int i = start + (reverse ? len - 1 - j : j);
            out[3 * i] = x.r;
            out[3 * i + 1] = x.g;
            out[3 * i + 2] = x.b;
        }
    }
    return ma;
}

}  // namespace detail

/// Fill out[0..count) (3 bytes per LED, R G B) from the band's five LEDs. With a split, each
/// section shows the whole pattern over its own LEDs; the second one reversed when flip is on.
inline void mapFrame(const RGB8 band[5], const StripSettings& s, uint8_t* out) {
    RGB8 c[5];
    for (int i = 0; i < 5; i++) {
        c[i] = s.trueGreen ? intendedColour(band[i]) : band[i];
        c[i].r = (uint8_t)((c[i].r * s.brightness + 127) / 255);
        c[i].g = (uint8_t)((c[i].g * s.brightness + 127) / 255);
        c[i].b = (uint8_t)((c[i].b * s.brightness + 127) / 255);
    }
    const bool two = s.split > 0 && s.split < s.count;
    const int len1 = two ? s.split : s.count;
    // Current estimate: 20 mA per channel at 255, plus about 1 mA idle per LED.
    double ma = detail::fillSection(c, s, 0, len1, false, 1.0, nullptr);
    if (two) ma += detail::fillSection(c, s, len1, s.count - len1, s.flip, 1.0, nullptr);
    double dim = 1.0;
    const double idle = s.count * 1.0;
    if (s.budgetMa > 0 && ma + idle > s.budgetMa) {
        const double room = s.budgetMa - idle;
        dim = room > 0 ? room / ma : 0.0;
    }
    detail::fillSection(c, s, 0, len1, false, dim, out);
    if (two) detail::fillSection(c, s, len1, s.count - len1, s.flip, dim, out);
}

}  // namespace mb
