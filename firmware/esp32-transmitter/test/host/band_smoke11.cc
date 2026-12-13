// band_names.h + band_engine.h compile clean as gnu++11 (the Arduino-ESP32 2.0.17 sketch standard)
// and work end to end: a packet's E9 body found, rendered, described.
#include <stdio.h>
#include <string.h>

#include "../../band_engine.h"
#include "../../band_names.h"

int main() {
  static const uint8_t red[] = {0x83, 0x01, 0xCC, 0x03, 0x00, 0x01, 0x00, 0xE1, 0x00,
                                0xE9, 0x05, 0x00, 0x2E, 0x0E, 0xF5, 0xB0};
  const uint8_t* body = 0;
  uint8_t n = 0;
  static mb::Timeline t;
  if (!bandE9Body(red, sizeof red, &body, &n) || n != 5 || !mb::render(body, n, &t)) return 1;
  mb::RGB8 leds[5];
  bool ended = true;
  t.ledsAt(t.preDelayMs + 50, leds, &ended);
  if (ended || leds[0].r == 0) return 2;
  char desc[48], label[48], colors[48];
  bandDescribe(red, sizeof red, desc, sizeof desc);
  if (!bandLabel(red, sizeof red, label, sizeof label, colors, sizeof colors)) return 3;
  if (strcmp(desc, "SINGLE COLOR RED SINGLE COLOUR") != 0 || strcmp(label, "Single Color: Red") != 0) return 4;
  if (strcmp(bandColorName(0x15), "RED") != 0) return 5;
  printf("band_smoke11: ok (%s)\n", desc);
  return 0;
}
