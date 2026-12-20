// droid_beacon.h - Galaxy's Edge droid beacon data and payload bytes, ported from
// ruthsarian/Droid-Toolbox v0.83. No Arduino or NimBLE dependency, so the host tests build it and
// check the bytes against the known-good values (which the Magic Maker iOS app matches, because it
// comes from the same .ino). tpager_droid.h includes this for the pager's DROID page.
//
// A SWGE beacon is 8 bytes of BLE manufacturer data: 0x83 0x01 (company id 0x0183, Disney) then 6
// bytes. Droids react to location beacons; a droid beacon makes this device look like a droid.
#pragma once

#include <stddef.h>
#include <stdint.h>
#include <string.h>

static const uint8_t DROID_PAYLOAD_LEN = 8;

struct DroidPersonality { uint8_t id; const char* name; uint8_t affiliation; };
// id, NAME, affiliation (0x01 Scoundrel, 0x05 Resistance, 0x09 First Order)
static const DroidPersonality DROID_PERSONALITIES[] = {
  {0x01, "R-SERIES",   0x01}, {0x02, "BB-SERIES",  0x01}, {0x03, "BLUE",       0x05},
  {0x04, "GRAY",       0x01}, {0x05, "RED",        0x09}, {0x06, "ORANGE",     0x05},
  {0x07, "PURPLE",     0x01}, {0x08, "BLACK",      0x09}, {0x09, "CB-23",      0x01},
  {0x0A, "YELLOW",     0x05}, {0x0B, "C1-SERIES",  0x05}, {0x0C, "D-O",        0x05},
  {0x0D, "BLUE 2",     0x01}, {0x0E, "BD UNIT",    0x05}, {0x0F, "A-LT UNIT",  0x01},
  {0x10, "DRUM KIT",   0x01},
};
static const uint8_t DROID_PERSONALITY_N = (uint8_t)(sizeof(DROID_PERSONALITIES) / sizeof(DROID_PERSONALITIES[0]));

struct DroidLocation { uint8_t id; const char* name; };
static const DroidLocation DROID_LOCATIONS[] = {
  {0x01, "MARKETPLACE"}, {0x02, "DROID DEPOT"}, {0x03, "RESISTANCE"}, {0x04, "UNKNOWN"},
  {0x05, "ALERT"},       {0x06, "DOK ONDAR'S"}, {0x07, "FIRST ORDER"},
};
static const uint8_t DROID_LOCATION_N = (uint8_t)(sizeof(DROID_LOCATIONS) / sizeof(DROID_LOCATIONS[0]));

// The affiliation name for a personality's affiliation id, or "" if custom.
static inline const char* droidAfflName(uint8_t aff) {
  switch (aff) {
    case 0x01: return "SCOUNDREL";
    case 0x05: return "RESISTANCE";
    case 0x09: return "FIRST ORDER";
    default:   return "";
  }
}
// The personality name for a chip id, or nullptr if unknown.
static inline const char* droidChipName(uint8_t chip) {
  for (uint8_t i = 0; i < DROID_PERSONALITY_N; i++)
    if (DROID_PERSONALITIES[i].id == chip) return DROID_PERSONALITIES[i].name;
  return nullptr;
}

// Location beacon: 83 01 0A 04 <id> <react> <0x80+rssi> 01. Droid-Toolbox's list picks use its
// DEFAULT_BEACON_REACTION_TIME (2) -> (2 % 20) * 12 = 0x18, and minimum RSSI 38 -> 0x80+38 = 0xA6.
static inline void droidLocationPayload(uint8_t locationId, uint8_t out[8]) {
  out[0] = 0x83; out[1] = 0x01; out[2] = 0x0A; out[3] = 0x04;
  out[4] = locationId;
  out[5] = (uint8_t)(((2u) % 20u) * 12u);  // 0x18, matching DEFAULT_BEACON_REACTION_TIME = 2
  out[6] = (uint8_t)(0x80 + 38);           // 0xA6, minimum RSSI -38 dBm
  out[7] = 0x01;
}
// Droid beacon (as emulated from the personality list: paired): 83 01 03 04 44 81 <0x80+aff*2> <chip>.
static inline void droidBeaconPayload(uint8_t chipId, uint8_t affiliation, uint8_t out[8]) {
  out[0] = 0x83; out[1] = 0x01; out[2] = 0x03; out[3] = 0x04;
  out[4] = 0x44;
  out[5] = 0x81;                                        // 0x01 + 0x80 (paired with a remote)
  out[6] = (uint8_t)(0x80 + affiliation * 2);
  out[7] = chipId;
}
// True when an 8-byte 83 01 packet is a droid beacon (type 0x03, data length 0x04).
static inline bool droidIsDroidBeacon(const uint8_t* b, uint8_t n) {
  return n == 8 && b[0] == 0x83 && b[1] == 0x01 && b[2] == 0x03 && b[3] == 0x04;
}
// Decode a heard droid beacon's chip, affiliation and paired flag.
static inline void droidDecodeBeacon(const uint8_t* b, uint8_t* chip, uint8_t* aff, bool* paired) {
  if (chip) *chip = b[7];
  if (aff) *aff = (uint8_t)((b[6] >= 0x80 ? (b[6] - 0x80) : b[6]) / 2);
  if (paired) *paired = (b[5] & 0x80) != 0;
}
