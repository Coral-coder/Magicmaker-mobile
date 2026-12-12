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

## Settings from the app

Magic Maker > Settings > LED STRIP > STRIP SETTINGS. The page finds the strip over Bluetooth
(it advertises its name, `MagicStrip` until you change it), reads every setting and sends each
change as one of the commands below. The strip saves it to flash and answers `ok` or the error.
Changes marked "restarts" make the strip restart; the page links again by itself.

While the page is open the phone also advertises a wake call (service UUID
`3F040010-74B3-44E0-ADD8-BD9661C7E3FA`). A sleeping strip only hears it with the nRF52840 wake
board fitted (see below); in the other sleep modes, wake the strip first.

Bluetooth service `3F040001-74B3-44E0-ADD8-BD9661C7E3FA`: `...0002` read (settings as
`key=value` lines), `...0003` write (one command), `...0004` notify (the answer).

## Settings over USB serial (115200 baud)

The same commands work typed into any serial monitor (Arduino IDE, or
https://espressif.github.io/esptool-js/ Console). Type `help` for the list.

| Command | What it sets | Default |
|---|---|---|
| `name TEXT` | Bluetooth name, up to 12 characters (restarts) | MagicStrip |
| `leds N` | LEDs on the strip, up to 10000 (restarts) | 300 |
| `pin N` | data GPIO (restarts) | 1 (D0) |
| `colour grb` | strip colour order, `grbw`/`rgbw` for RGBW strips (restarts) | grb |
| `bright N` | brightness 0-255 | 128 |
| `ma N` | current budget in mA (0 = no limit) | 2000 |
| `order 0 1 2 3 4` | band LED shown on each equal segment of the strip | 0 1 2 3 4 |
| `green true` / `green band` | colours as meant, or the band's raw drive values | true |
| `gate on/off`, `rssi-offset N` | range gate, and dB added to the board's signal reading | on, 0 |
| `sleep off/button/timed/nrf` | sleep mode (next section) | off |
| `idle N` | seconds awake after the last effect, link or command (10-3600) | 60 |
| `every N`, `listen N` | timed mode: wake every N s, listen N s | 10, 2 |
| `wake N/none`, `wake-level high/low` | wake pin (GPIO 1-9) and the level that wakes | none, high |
| `power N/none`, `power-on high/low` | strip power switch pin and its on level | none, high |
| `uart N/none` | pin that receives packets from the wake board (restarts) | none |
| `blink`, `sleep-now`, `reboot`, `play HEX`, `stop` | actions | |

Pins by GPIO number: D0=1 D1=2 D2=3 D3=4 D4=5 D5=6 D6=43 D7=44 D8=7 D9=8 D10=9. A pin can have
only one job. Band LEDs: 0 is the centre core, 1 to 4 are the corners clockwise from top-right.
`order 0` makes the whole strip the centre LED; `order 1 2 3 4 0 4 3 2 1` mirrors the corners.

## Sleep

What the ESP32-S3 can and can't do, from Espressif's ESP32-S3 datasheet: its radio draws up to
93 mA while receiving Bluetooth, and deep sleep is about 7-8 uA. Light sleep (240 uA) with
Bluetooth kept alive needs a power-management build of the Bluetooth stack that this Arduino
core (esp32 2.0.17) doesn't offer. So the S3 alone has no cheap way to keep listening: it either
listens at full radio current or sleeps deaf. These figures are the datasheet's; nothing here has
been measured on the board yet.

| Mode | Asleep | Wakes on | Misses |
|---|---|---|---|
| `off` | never | | nothing; uses the most power |
| `button` | after `idle` s quiet | wake pin pulled low (button to GND; `wake-level low`) | everything while asleep |
| `timed` | after `idle` s quiet | every `every` s, listens `listen` s | effects that start and end while it sleeps |
| `nrf` | after `idle` s quiet | the wake board (`wake-level high`) | nothing the wake board hears |

It never sleeps while an effect plays, while the app is linked, or while the wake pin is active.
Before sleeping it blanks the strip, holds the data pin low and turns the power switch off.

The `woke` value in the settings says why it last started: `power-on`, `pin` or `timer`.

## Wake board (nRF52840) and power switch

For sleep that still hears the park, fit a Seeed Studio XIAO nRF52840 running
`../magicband-wake-nrf52840`. Its datasheet figure is 4.6 mA peak while receiving, against the
S3's 93 mA. It listens half of every 100 ms and wakes the S3 when it hears a Disney packet or
the app's wake call, then passes the packets over a serial line so the S3 plays the one that
woke it. Wiring, the strip power switch and parts are in
[`../magicband-wake-nrf52840/README.md`](../magicband-wake-nrf52840/README.md) and
[`schematic.svg`](../magicband-wake-nrf52840/schematic.svg).

Settings for that wiring: `sleep nrf`, `wake 2` (D1), `uart 44` (D7), `power 3` (D2),
`power-on high`.

## Flashing the wake board

Download `magicband-wake-xiao-nrf52840.uf2` from the same release, double-tap the XIAO
nRF52840's reset button so it shows up as a USB drive, and drag the file onto it.

## Building and tests

`make -C test/host test` runs the engine against the band firmware vectors, the receive rules and
the strip mapping. GitHub Actions (`.github/workflows/magicband-esp32s3.yml`) runs those, compiles
with esp32 core 2.0.17, NimBLE-Arduino 1.4.3 and Adafruit NeoPixel 1.12.3 for
`esp32:esp32:XIAO_ESP32S3`, compiles the wake board with Seeed's nRF52 core for
`Seeeduino:nrf52:xiaonRF52840`, and publishes both images.
