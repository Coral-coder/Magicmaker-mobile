// Host tests for droid_beacon.h: the Galaxy's Edge beacon payload bytes and decode, ported from
// ruthsarian/Droid-Toolbox v0.83. The byte vectors here are the known-good values the Magic Maker
// iOS app must also produce (both come from the same .ino), so this pins firmware/app parity.
//
//   test_droid_beacon
#include <cstdint>
#include <cstdio>
#include <cstring>

#include "../../droid_beacon.h"

static int g_checks = 0, g_failures = 0;
#define CHECK(x)                                                     \
  do {                                                               \
    g_checks++;                                                      \
    if (!(x)) {                                                      \
      g_failures++;                                                  \
      std::fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #x);      \
    }                                                                \
  } while (0)

static bool eq(const uint8_t* a, const uint8_t* b, size_t n) { return memcmp(a, b, n) == 0; }

int main() {
  // ---- location beacons: 83 01 0A 04 <id> 18 A6 01 ----
  {
    uint8_t p[8];
    droidLocationPayload(0x02, p);  // Droid Depot
    const uint8_t want[8] = {0x83, 0x01, 0x0A, 0x04, 0x02, 0x18, 0xA6, 0x01};
    CHECK(eq(p, want, 8));
    CHECK(!droidIsDroidBeacon(p, 8));  // a location beacon is not a droid beacon
  }
  {
    uint8_t p[8];
    droidLocationPayload(0x01, p);  // Marketplace
    const uint8_t want[8] = {0x83, 0x01, 0x0A, 0x04, 0x01, 0x18, 0xA6, 0x01};
    CHECK(eq(p, want, 8));
  }

  // ---- droid beacons: 83 01 03 04 44 81 <0x80+aff*2> <chip> ----
  {
    uint8_t p[8];
    droidBeaconPayload(0x01, 0x01, p);  // R-SERIES, Scoundrel -> 0x80+2 = 0x82
    const uint8_t want[8] = {0x83, 0x01, 0x03, 0x04, 0x44, 0x81, 0x82, 0x01};
    CHECK(eq(p, want, 8));
    CHECK(droidIsDroidBeacon(p, 8));
  }
  {
    uint8_t p[8];
    droidBeaconPayload(0x05, 0x09, p);  // RED, First Order -> 0x80+18 = 0x92
    const uint8_t want[8] = {0x83, 0x01, 0x03, 0x04, 0x44, 0x81, 0x92, 0x05};
    CHECK(eq(p, want, 8));
  }
  {
    uint8_t p[8];
    droidBeaconPayload(0x0E, 0x05, p);  // BD UNIT, Resistance -> 0x80+10 = 0x8A
    const uint8_t want[8] = {0x83, 0x01, 0x03, 0x04, 0x44, 0x81, 0x8A, 0x0E};
    CHECK(eq(p, want, 8));
  }

  // ---- decode round-trips every personality ----
  for (uint8_t i = 0; i < DROID_PERSONALITY_N; i++) {
    uint8_t p[8];
    droidBeaconPayload(DROID_PERSONALITIES[i].id, DROID_PERSONALITIES[i].affiliation, p);
    uint8_t chip = 0, aff = 0; bool paired = false;
    droidDecodeBeacon(p, &chip, &aff, &paired);
    CHECK(chip == DROID_PERSONALITIES[i].id);
    CHECK(aff == DROID_PERSONALITIES[i].affiliation);
    CHECK(paired);
    CHECK(droidChipName(DROID_PERSONALITIES[i].id) != nullptr);
    CHECK(droidAfflName(DROID_PERSONALITIES[i].affiliation)[0] != '\0');
  }

  // ---- tables ----
  CHECK(DROID_PERSONALITY_N == 16);
  CHECK(DROID_LOCATION_N == 7);
  CHECK(DROID_PAYLOAD_LEN == 8);
  CHECK(strcmp(DROID_PERSONALITIES[0].name, "R-SERIES") == 0);
  CHECK(strcmp(DROID_LOCATIONS[1].name, "DROID DEPOT") == 0);
  // affiliation ids map to the three base groups
  CHECK(strcmp(droidAfflName(0x01), "SCOUNDREL") == 0);
  CHECK(strcmp(droidAfflName(0x05), "RESISTANCE") == 0);
  CHECK(strcmp(droidAfflName(0x09), "FIRST ORDER") == 0);
  CHECK(droidChipName(0x00) == nullptr);  // unknown chip

  // ---- a too-short or wrong packet is not a droid beacon ----
  {
    const uint8_t loc[8] = {0x83, 0x01, 0x0A, 0x04, 0x02, 0x18, 0xA6, 0x01};
    CHECK(!droidIsDroidBeacon(loc, 8));
    const uint8_t shortp[4] = {0x83, 0x01, 0x03, 0x04};
    CHECK(!droidIsDroidBeacon(shortp, 4));
    const uint8_t notdisney[8] = {0x4C, 0x00, 0x03, 0x04, 0x44, 0x81, 0x82, 0x01};
    CHECK(!droidIsDroidBeacon(notdisney, 8));
  }

  std::printf("droid_beacon: %d checks, %d failures\n", g_checks, g_failures);
  return g_failures ? 1 : 0;
}
