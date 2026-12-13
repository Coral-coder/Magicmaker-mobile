// looks.h: what the strip shows when nothing is being received, and what its button sends.
//
// A "look" is one over-the-air packet (manufacturer data, company id first) plus how the strip
// shows it:
//   BAND      a band packet with an E9 effect: the strip plays that effect.
//   STARLIGHT a Starlight wand code (CF9B): the strip shows its colour as a solid.
//   NEWWAND   a New Wand code (CF0B): the strip shows the colour the app lists it as, a solid.
// The wand colour is the code's last byte, low 5 bits, into the band palette, exactly as the app
// labels it (ios/MagicMaker/Core/StarlightColors.swift, NewWandCatalog in LabPacketBuilder.swift).
//
// The button cycle (short press) uses the app's own tables:
//   - every distinct solid Starlight colour in PresetCatalog.starlightColorNames (Off, Unique and
//     Random left out; repeated names such as Pink 0x08-0x0E listed once, lowest index),
//     sent with the app's default wand serial (StarlightSerial.defaultSerial),
//   - the park-captured rainbow finale (PacketBuilder.rainbowFinale),
//   - the first 16 New Wand codes, E80-E8F (NewWandCatalog).
//
// Nothing here ever answers a packet: the strip transmits only when its button is held or the app
// sends "transmit". A bare wake / interrogation ping (8301CC03000100) has no effect and is never a
// look.

#pragma once
#include <stdint.h>
#include <string.h>
#include "band_receive.h"

namespace mb {

struct Look {
    enum Kind : uint8_t { NONE = 0, BAND = 1, STARLIGHT = 2, NEWWAND = 3 };
    Kind kind = NONE;
    uint8_t pkt[31];
    uint8_t len = 0;
    uint8_t colour = 0;  // palette index for STARLIGHT / NEWWAND
};

/// The E9 effect body of a Disney packet, ignoring the range gate and the repeat guard (for
/// packets the app sends straight to the strip). 0 when the packet has none.
static inline int effectBody(const uint8_t* p, int n, uint8_t* body) {
    if (n < 2 || p[0] != 0x83 || p[1] != 0x01) return 0;
    for (int i = 2; i + 1 < n;) {
        const int type = p[i], len = p[i + 1] & 0x1F;
        const int v = i + 2;
        if (v + len > n) return 0;
        if (type == 0xE9) {
            if (len < 3) return 0;
            memcpy(body, p + v, len);
            return len;
        }
        i = v + len;
    }
    return 0;
}

/// Classifies a packet as a look; kind NONE when it is neither a band effect nor a wand code
/// (a ping, a beacon, anything else).
static inline Look classify(const uint8_t* p, int n) {
    Look l;
    if (n < 4 || n > 31 || p[0] != 0x83 || p[1] != 0x01) return l;
    uint8_t body[32];
    if (p[2] == 0xCF && (p[3] == 0x9B || p[3] == 0x0B) && n >= 6) {
        l.kind = p[3] == 0x9B ? Look::STARLIGHT : Look::NEWWAND;
        l.colour = p[n - 1] & 0x1F;
    } else if (effectBody(p, n, body) > 0) {
        l.kind = Look::BAND;
    } else {
        return l;
    }
    memcpy(l.pkt, p, n);
    l.len = (uint8_t)n;
    return l;
}

static inline Look classifyHex(const char* hex) {
    uint8_t b[40];
    const int n = detail::parseHex(hex, b, sizeof b);
    if (n < 1 || n > 31) return Look();
    return classify(b, n);
}

/// A solid band effect body in palette colour c (the app's PacketBuilder.preset body), with the
/// timing byte set to `timing` (0x8F = always on).
static inline int solidBody(uint8_t c, uint8_t* body, uint8_t timing = 0x8F) {
    body[0] = 0x00;
    body[1] = timing;
    body[2] = 0x0E;
    body[3] = (uint8_t)(0xE0 | (c & 0x1F));
    body[4] = 0xB0;
    return 5;
}

/// The body the strip plays to show a look; 0 for NONE.
static inline int displayBody(const Look& l, uint8_t* body) {
    switch (l.kind) {
        case Look::BAND: return effectBody(l.pkt, l.len, body);
        case Look::STARLIGHT:
        case Look::NEWWAND: return solidBody(l.colour, body);
        default: return 0;
    }
}

// ---- The button cycle -------------------------------------------------------------------------

/// StarlightSerial.defaultSerial in the app.
static const char kWandSerialHex[] = "C42922EFD819F22A62";
/// PacketBuilder.rainbowFinale in the app.
static const char kRainbowFinaleHex[] = "8301CC03000100E100E90C000F0F5D465BF005323748B0";
/// NewWandCatalog.prefix in the app (the code's three hex digits follow).
static const char kNewWandPrefixHex[] = "8301CF0B00C020224EAC7807866";

/// Distinct solid Starlight colours, lowest index of each name (PresetCatalog.starlightColorNames):
/// Cyan, Purple, Blue, Midnight Blue, Bright Purple, Lavender, Pink, Yellow Orange, Off Yellow,
/// Yellow, Lime, Orange, Red Orange, Red, Green, Lime Green, White.
static const uint8_t kStarlightSolids[] = {0x00, 0x01, 0x02, 0x03, 0x05, 0x06, 0x08, 0x0F, 0x10,
                                           0x11, 0x12, 0x13, 0x14, 0x15, 0x19, 0x1A, 0x1B};
static const char* const kStarlightNames[] = {"Cyan",   "Purple",     "Blue",       "Midnight Blue",
                                              "Bright Purple", "Lavender", "Pink", "Yellow Orange",
                                              "Off Yellow", "Yellow", "Lime", "Orange", "Red Orange",
                                              "Red",    "Green",      "Lime Green", "White"};
static const int kStarlightCount = (int)(sizeof(kStarlightSolids) / sizeof(kStarlightSolids[0]));
static const int kNewWandFirst = 0xE80;
static const int kNewWandCount = 16;
static const int kCycleCount = kStarlightCount + 1 + kNewWandCount;

/// Look number i of the cycle (0 .. kCycleCount-1) and a short name for it.
static inline Look cycleLook(int i, char* name = nullptr, int nameCap = 0) {
    char hex[80];
    i = ((i % kCycleCount) + kCycleCount) % kCycleCount;
    if (i < kStarlightCount) {
        const uint8_t c = kStarlightSolids[i];
        // StarlightSerial.buildHex: 8301 CF9B 00 <serial> <colour>
        static const char digits[] = "0123456789ABCDEF";
        int k = 0;
        const char* head = "8301CF9B00";
        for (const char* s = head; *s; s++) hex[k++] = *s;
        for (const char* s = kWandSerialHex; *s; s++) hex[k++] = *s;
        hex[k++] = digits[c >> 4];
        hex[k++] = digits[c & 15];
        hex[k] = 0;
        if (name && nameCap > 0) {
            strncpy(name, kStarlightNames[i], nameCap - 1);
            name[nameCap - 1] = 0;
        }
    } else if (i == kStarlightCount) {
        strcpy(hex, kRainbowFinaleHex);
        if (name && nameCap > 0) {
            strncpy(name, "Rainbow", nameCap - 1);
            name[nameCap - 1] = 0;
        }
    } else {
        const int code = kNewWandFirst + (i - kStarlightCount - 1);
        static const char digits[] = "0123456789ABCDEF";
        int k = 0;
        for (const char* s = kNewWandPrefixHex; *s; s++) hex[k++] = *s;
        hex[k++] = digits[(code >> 8) & 15];
        hex[k++] = digits[(code >> 4) & 15];
        hex[k++] = digits[code & 15];
        hex[k] = 0;
        if (name && nameCap > 0) {
            const char* p = "New Wand ";
            int j = 0;
            for (; p[j] && j < nameCap - 4; j++) name[j] = p[j];
            if (j + 3 < nameCap) {
                name[j++] = digits[(code >> 8) & 15];
                name[j++] = digits[(code >> 4) & 15];
                name[j++] = digits[code & 15];
            }
            name[j] = 0;
        }
    }
    return classifyHex(hex);
}

// ---- Transmit timing (the app's and the transmitter firmware's) ------------------------------

/// Band wake ping the transmitter sends ahead of a band command (esp32-transmitter DEFAULT_WAKE_MS).
static const uint8_t kWakePing[] = {0x83, 0x01, 0xCC, 0x03, 0x00, 0x01, 0x00};
static const uint32_t kWakeMs = 520;
/// Burst lengths from the app's BleTransmitter: Starlight 500 ms, band command 2 s. New Wand codes
/// go out as a 2 s burst with no wake ping (the app's relays skip the wake for wand codes).
static inline uint32_t burstMs(const Look& l) { return l.kind == Look::STARLIGHT ? 500 : 2000; }
static inline bool wantsWake(const Look& l) { return l.kind == Look::BAND; }

}  // namespace mb
