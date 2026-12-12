# MagicBand on a strip (Seeed Studio XIAO ESP32-S3)

Turns a XIAO ESP32-S3 and an addressable LED strip into a MagicBand+. It listens for the same
Bluetooth broadcasts a band does and plays the band's own light animation, spread over the strip.

This is the band firmware's light engine, not the transmitter (`../esp32-transmitter` sends
effects; this receives them). The engine (`band_engine.h`) is a C++ port of the app's
`BandEngine`, the rebuild of the band firmware `firmware/61.gbl`, and gives the same frames as the
band on all 8,241 firmware-checked effects in `ios/BandFrameCheck/vectors.txt.gz`.

## What it does like a band

- Takes only Disney packets (manufacturer data `83 01`), walks the records with the band's 5-bit
  lengths, plays the `E9` effect: pre-delay, 30 frames looped `repeats` times, then the fade.
- Repeat guard: a packet with an `E0`-`E3` marker blocks the same marker for 5 s.
- Range gate: a `CC` record's 4th byte sets how strong the signal must be (a `CC 03` packet only
  plays very close, exactly as on a band). `gate off` ignores it.
- One difference: the same packet heard again while its effect is still playing does not restart
  it (a band restarts unmarked effects on every repeat; the watch app does the same as this).

## Wiring

| Strip | XIAO ESP32-S3 |
|---|---|
| DIN (data) | D0 (GPIO1), changeable with `pin` |
| GND | GND, shared with the strip's power supply |
| 5V | its own 5 V supply for long strips (not the XIAO's 5V pin) |

WS2812B / SK6812 style strips (one data wire). A long strip needs its own power supply sized for
it; set `ma` to what that supply can give so bright effects are dimmed to fit.

## Flashing

Download `magicband-xiao-esp32s3.bin` from the `magicband-esp32s3` release and write it at
offset **0x0**:

- Browser (Chrome or Edge): https://espressif.github.io/esptool-js/ , Connect, address `0x0`,
  pick the file, Program.
- Command line: `python -m esptool --chip esp32s3 write_flash 0x0 magicband-xiao-esp32s3.bin`

If the board won't connect, hold BOOT, tap RESET, release BOOT, and try again.

## Settings (USB serial, 115200 baud)

Open any serial monitor (Arduino IDE, or https://espressif.github.io/esptool-js/ Console) and type
`help`. Settings are saved in flash.

| Command | What it sets | Default |
|---|---|---|
| `leds N` | LEDs on the strip (up to 10000) | 300 |
| `pin N` | data GPIO | 1 (D0) |
| `colour grb` | strip colour order (`grbw` for RGBW strips) | grb |
| `bright N` | brightness 0-255 | 128 |
| `ma N` | current budget in mA (0 = no limit) | 2000 |
| `order 0 1 2 3 4` | band LED shown on each equal segment of the strip | 0 1 2 3 4 |
| `green true` / `green band` | colours as meant, or the band's raw drive values | true |
| `gate on/off`, `rssi-offset N` | range gate, and dB added to the board's signal reading | on, 0 |
| `play 002E0EF5B0` | play an effect body by hand | |

Band LEDs: 0 is the centre core, 1 to 4 are the corners clockwise from top-right. `order 0` makes
the whole strip the centre LED; `order 1 2 3 4 0 4 3 2 1` mirrors the corners around the middle.

## Building and tests

`make -C test/host test` runs the engine against the band firmware vectors, the receive rules and
the strip mapping. GitHub Actions (`.github/workflows/magicband-esp32s3.yml`) runs those, compiles
with esp32 core 2.0.17, NimBLE-Arduino 1.4.3 and Adafruit NeoPixel 1.12.3 for
`esp32:esp32:XIAO_ESP32S3`, and publishes the merged image.
