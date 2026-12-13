// heard.h: one Disney advertisement handed from the Bluetooth scan to loop().
// (Its own header so the Arduino builder's generated prototypes can see the type.)
#pragma once
#include <stdint.h>

struct Heard {
    uint8_t len;
    int8_t rssi;
    uint8_t data[31];
};
