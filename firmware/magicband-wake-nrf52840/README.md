# Wake board for the MagicBand strip (Seeed Studio XIAO nRF52840)

The XIAO ESP32-S3 can't listen for Bluetooth cheaply (93 mA radio receive, per Espressif's
datasheet), so in `sleep nrf` mode it stays in deep sleep and this board listens for it.
Nordic's nRF52840 product spec gives 4.6 mA peak radio receive and 1.5 uA idle with the RTC
running. These are datasheet figures; the board hasn't been measured in the wand yet.

It scans half of every 100 ms for:
- a park packet (manufacturer data `83 01`), and
- Magic Maker's wake call (the app sends it while LED STRIP settings is open).

On either it raises WAKE, which wakes the S3, and sends what it heard down a serial line
(115200 baud) so the S3 plays the packet that woke it. WAKE drops after 3 s of quiet.

Schematic: [schematic.svg](schematic.svg)

## Wiring

| From | To | Why |
|---|---|---|
| nRF D0 | S3 D1 (GPIO2) | WAKE, high wakes the S3 |
| nRF D6 (TX) | S3 D7 (GPIO44) | packets from the park |
| nRF 3V3 | S3 3V3 | the S3's regulator powers the nRF |
| nRF GND | S3 GND | common ground |
| Strip DIN | S3 D0 (GPIO1) | LED data |
| Switch gate drive | S3 D2 (GPIO3) | strip power on/off |

S3 settings for this wiring (Settings > LED STRIP in the app, or USB serial):
`sleep nrf`, `wake 2`, `uart 44`, `power 3`, `power-on high`.

## Strip power switch

A WS2812-type LED draws close to 1 mA even when dark (PJRC's measurement), so 24 LEDs left on
the battery drain it about 24 mA around the clock, far more than both sleeping boards. The
switch cuts the strip's power while the S3 sleeps.

| Part | Value | Job |
|---|---|---|
| Q1 | AO3401A P-channel MOSFET, SOT-23 | high-side switch, LiPo+ to strip 5V/VDD |
| Q2 | AO3400A N-channel MOSFET, SOT-23 | pulls Q1's gate low to turn it on |
| R1 | 100 k | Q1 gate to LiPo+ (Q1 off by default) |
| R2 | 100 k | Q2 gate to GND (off while the S3 sleeps or boots) |

Q1: source to LiPo+, drain to strip VDD, gate to R1 and Q2's drain.
Q2: source to GND, gate to S3 D2 and R2.
D2 high turns the strip on. In deep sleep the S3 holds D2 low, and R2 keeps Q2 off if it floats.

From the AO3401A datasheet: 4 A, Vgs(th) -0.5 to -1.3 V, 60-85 mOhm at Vgs -2.5 V, so it turns
fully on from a 3.0-4.2 V cell. AO3400A: Vgs(th) 0.65 to 1.45 V, so 3.3 V from the S3 turns it on.

## Battery

Single-cell 3.7 V LiPo. The strip runs straight off the cell through Q1. WS2812B's datasheet
lists 3.5 V as its lowest supply, so below about 3.5 V the strip is out of spec (colours may
shift or flicker); 3.3 V data from the S3 is within spec for the cell's range. The S3 board's own
battery input and charging are described on Seeed's XIAO ESP32-S3 wiki.

## Flashing

Download `magicband-wake-xiao-nrf52840.uf2` from the `magicband-esp32s3` release, double-tap the
XIAO nRF52840's reset button so it shows up as a USB drive, and drag the file onto it. To build
it yourself: Arduino IDE, board package "Seeed nRF52 Boards" (not the mbed one), board
"Seeed XIAO nRF52840".

## Not tested

This firmware compiles on GitHub; it hasn't run on hardware. Current draw in the wand is not
measured.
