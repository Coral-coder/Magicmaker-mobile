// heard_filter.h - which heard MagicBand packets are kept (strip firmware 2.1 heard store, and the
// transmitters' hub scanner; the same file as firmware/esp32-transmitter/heard_filter.h).
//
// A C++ port of the Android app's MagicClassifier.isLibraryNoise() and isShowControl() (without
// isShowControl's list of known show packets, which lives in the app): a heard packet is added
// only when it is show control and not noise.
//   Noise: guest MagicBand telemetry (83 01 C0 ...), rolling band ID broadcasts (83 01 0F 11 ...),
//          and interaction / wake pings (83 01 CC 03 ...) that carry no E9 effect record.
//   Show control: a ping that carries an effect (83 01 CC 03 ... with E9), Starlight / New Wand
//          (the byte pairs CF 9B or CF 0B anywhere), or an E9 effect record anywhere in the chain.
// The record chain is read as Android's DisneyTlv.parse() reads it: from byte 2, type + length
// pairs; CF with length 9B (the legacy Starlight framing) takes the rest of the packet and ends
// the walk; a final record cut short still counts when it has at least one body byte.
// Android matches CF9B / CF0B on the hex text; here the pair must sit on a byte boundary.
// Pure functions, no Arduino: host-tested in test/host/test_heard_filter.cc.
#pragma once

#include <stddef.h>
#include <stdint.h>

static const uint8_t HF_TYPE_PING = 0xCC;
static const uint8_t HF_TYPE_WAND = 0xCF;
static const uint8_t HF_TYPE_EFFECT = 0xE9;
static const uint8_t HF_LEGACY_STARLIGHT_LEN = 0x9B;

static inline bool hfIsDisney(const uint8_t* p, size_t n) { return p && n >= 2 && p[0] == 0x83 && p[1] == 0x01; }

// An E9 record somewhere in the 83 01 record chain.
static inline bool hfHasEffect(const uint8_t* p, size_t n) {
  if (!hfIsDisney(p, n)) return false;
  size_t i = 2;
  while (i < n) {
    if (i + 1 >= n) return false;  // a trailing type byte with no length
    const uint8_t type = p[i], len = p[i + 1];
    const size_t start = i + 2;
    if (type == HF_TYPE_WAND && len == HF_LEGACY_STARLIGHT_LEN) return false;  // takes the rest
    if (start + len > n) return type == HF_TYPE_EFFECT && start < n;          // cut short
    if (type == HF_TYPE_EFFECT) return true;
    i = start + len;
  }
  return false;
}

static inline bool hfIsNoise(const uint8_t* p, size_t n) {
  if (!hfIsDisney(p, n)) return true;  // not a MagicBand packet at all
  if (n >= 3 && p[2] == 0xC0) return true;                      // guest band telemetry
  if (n >= 4 && p[2] == 0x0F && p[3] == 0x11) return true;      // rolling band ID broadcasts
  if (n >= 4 && p[2] == HF_TYPE_PING && p[3] == 0x03) return !hfHasEffect(p, n);  // bare pings
  return false;
}

static inline bool hfIsShowControl(const uint8_t* p, size_t n) {
  if (!hfIsDisney(p, n)) return false;
  if (n >= 4 && p[2] == HF_TYPE_PING && p[3] == 0x03) return true;
  for (size_t i = 0; i + 1 < n; i++)
    if (p[i] == HF_TYPE_WAND && (p[i + 1] == 0x9B || p[i + 1] == 0x0B)) return true;
  return hfHasEffect(p, n);
}

// The scanner's test: add this heard packet to the hub's library (when the hub lacks it).
static inline bool hfShouldLearn(const uint8_t* p, size_t n) {
  return n >= 3 && n <= 29 && !hfIsNoise(p, n) && hfIsShowControl(p, n);
}
