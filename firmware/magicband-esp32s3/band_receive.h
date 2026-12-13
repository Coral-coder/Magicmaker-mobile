// band_receive.h: what a MagicBand+ does with one received advertisement, before the light engine.
//
// From docs/PACKET_REFERENCE.md (checked on the band firmware 61.gbl under emulation):
//   1. The manufacturer data must start 83 01 (Disney, company id 0x0183). Otherwise ignored.
//   2. Records follow back to back: <type> <len> <value...>, where the band uses the LOW 5 BITS of
//      the length byte as the value length.
//   3. Repeat guard: a zero-length E0..E3 marker. Once the band takes a packet carrying a marker,
//      it ignores every packet with the same marker for 5 s (the whole advertisement). A different
//      marker, or none, goes through at once.
//   4. Signal gate: a CC record's 4th value byte is a signed dBm threshold if it is -89..-11, else
//      -90 (every band in range). A CC with only 3 value bytes reads the byte after them (the next
//      record's type byte, e.g. E1 -> -31 dBm, E9 -> -23 dBm). Without a CC the threshold is -90.
//      An effect heard weaker than the threshold is ignored.
//   5. An E9 record's value bytes are the effect body (band_engine.h renders it).
//
// One choice of ours on top (same as the watch receiver in ios/MagicMakerWatch): an identical
// packet heard again while its effect is still playing does not restart it. A real band restarts
// an unmarked effect on every repeat, which on a strip would freeze it on the first frames.

#pragma once
#include <stdint.h>
#include <string.h>

namespace mb {

struct Received {
    enum Kind { Ignored, NoEffect, Effect };
    Kind kind = Ignored;
    const char* why = "";
    int gateDbm = -90;      // signal strength the effect needed
    uint8_t body[32];       // E9 value bytes when kind == Effect
    int bodyLen = 0;
};

class Receiver {
  public:
    /// rssiOffsetDb is added to the measured RSSI before the gate (the board's antenna is not a
    /// band's); honourGate false skips the signal gate entirely.
    int rssiOffsetDb = 0;
    bool honourGate = true;

    /// payload = manufacturer-specific data, company id first. nowMs = a millisecond clock.
    Received take(const uint8_t* payload, int n, int rssi, uint32_t nowMs) {
        Received r;
        if (n < 2 || payload[0] != 0x83 || payload[1] != 0x01) {
            r.why = "not a Disney (0x0183) packet";
            return r;
        }
        // Repeat guard first: it drops the whole advertisement.
        int marker = -1;
        for (int i = 2; i + 1 < n;) {
            const int type = payload[i], len = payload[i + 1] & 0x1F;
            if (type >= 0xE0 && type <= 0xE3 && len == 0) {
                marker = type;
                break;
            }
            i += 2 + len;
        }
        if (marker >= 0) {
            const int k = marker - 0xE0;
            if (seen_[k] && (uint32_t)(nowMs - markerAt_[k]) < 5000u) {
                r.why = "same repeat marker within 5 s";
                return r;
            }
            seen_[k] = true;
            markerAt_[k] = nowMs;
        }
        int gate = -90;
        bool anyRecord = false;
        for (int i = 2; i + 1 < n;) {
            const int type = payload[i], len = payload[i + 1] & 0x1F;
            const int v = i + 2;
            if (v + len > n) break;  // truncated record
            anyRecord = true;
            if (type == 0xCC && len >= 3) {
                // 4th value byte, or the byte after a 3-byte CC (the next record's type). A 3-byte
                // CC at the very end has no next byte; what the band reads there is not known, so
                // it counts as -90 here.
                int t = (v + 3 < n) ? (int)(int8_t)payload[v + 3] : -90;
                gate = (t >= -89 && t <= -11) ? t : -90;
            } else if (type == 0xE9) {
                r.gateDbm = gate;
                if (honourGate && rssi + rssiOffsetDb < gate) {
                    r.why = "signal weaker than the packet's range gate";
                    return r;
                }
                memcpy(r.body, payload + v, len);
                r.bodyLen = len;
                r.kind = Received::Effect;
                r.why = "effect";
                return r;
            }
            i = v + len;
        }
        r.kind = anyRecord ? Received::NoEffect : Received::Ignored;
        r.why = anyRecord ? "no effect in the packet" : "no records";
        return r;
    }

  private:
    bool seen_[4] = {false, false, false, false};
    uint32_t markerAt_[4] = {0, 0, 0, 0};
};

}  // namespace mb
