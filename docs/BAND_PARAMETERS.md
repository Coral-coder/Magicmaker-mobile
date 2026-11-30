# MagicBand+ engine parameters — every one, named

Generated from `ios/MagicMaker/Core/BandParams.swift`. Every effect, the built-in ones included,
works by writing these bytes; the Lab's EVERY PARAMETER section sets any of them directly
(`D0 <parameter> <value>` in the program). A *level* value is `00`–`7F` for a fixed amount
(7F = full) or `80`+ to FOLLOW a driver: `80 | driver`.

## Drivers a level can follow

- `F0` Oscillator 1
- `F2` Oscillator 2
- `F4` Oscillator 3
- `F1` Oscillator 1 phase (ramp)
- `F3` Oscillator 2 phase (ramp)
- `F5` Oscillator 3 phase (ramp)
- `E8` Bit pattern 1 (hard steps)
- `E9` Bit pattern 1 (smooth)
- `EA` Bit pattern 2 (hard steps)
- `EB` Bit pattern 2 (smooth)
- `EC` Value list 1 (hard steps)
- `ED` Value list 1 (smooth)
- `EE` Value list 2 (hard steps)
- `EF` Value list 2 (smooth)
- `F6` Random, new every read
- `84` Random, new every step
- `83` Seed byte (fixed per play)
- `FA` Inverse of the inverter input
- `F9` Full when the inverter input is zero
- `F7` Distance falloff (straight)
- `FD` Distance falloff (rounded)
- `F8` Calculator result
- `80` Step counter
- `FC` Always full
- `FB` Always 1

## Brightness

Overall brightness and the two colour scalers. Each can be a fixed level or follow an oscillator, a pattern or random.

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `31` | LED mask | `FC` follows Always full | Which LEDs are lit, one bit each (bit 1 = centre … bit 5 = top-left). FC lights all. |
| `37` | Brightness | `7F` full (7F) | How bright every LED is. Make it follow an oscillator for a pulse, a pattern for a flash sequence. |
| `38` | Centre level | `7F` full (7F) | Scales indirect source A (the centre in the centre + corners layout). |
| `39` | Corner level | `7F` full (7F) | Scales indirect sources B–E (the corners). |

## What each LED shows

Each LED reads one source: its colour slot, a blend, a gradient, the chase, twinkle or shimmer.

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `10` | Centre LED shows | `05` Indirect source A | The source this LED reads. |
| `11` | Top-right LED shows | `05` Indirect source A | The source this LED reads. |
| `12` | Bottom-right LED shows | `05` Indirect source A | The source this LED reads. |
| `13` | Bottom-left LED shows | `05` Indirect source A | The source this LED reads. |
| `14` | Top-left LED shows | `05` Indirect source A | The source this LED reads. |
| `15` | Indirect source A | `00` Colour slot 1 | What indirect source A really is. A is scaled by Centre level, B–E by Corner level. |
| `16` | Indirect source B | `01` Colour slot 2 | What indirect source B really is. A is scaled by Centre level, B–E by Corner level. |
| `17` | Indirect source C | `02` Colour slot 3 | What indirect source C really is. A is scaled by Centre level, B–E by Corner level. |
| `18` | Indirect source D | `03` Colour slot 4 | What indirect source D really is. A is scaled by Centre level, B–E by Corner level. |
| `19` | Indirect source E | `04` Colour slot 5 | What indirect source E really is. A is scaled by Centre level, B–E by Corner level. |

## Oscillator 1

A repeating wave (0–255) other parameters can follow: its shape, speed, range and phase.

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `3D` | Oscillator 1 shape | `06` Saw (ramp up) | The wave: sine, triangle, saw, square, random pulse, noise, random walk — plus one-shot, inverted, duty and timing flags. |
| `3E` | Oscillator 1 period | `0A` 20 steps (0A) | How long one cycle takes, in motion steps (a step is 100 ms unless the step period is changed). |
| `3F` | Oscillator 1 low | `00` 0 % (00) | The value at the bottom of the wave. |
| `40` | Oscillator 1 high | `7F` full (7F) | The value at the top of the wave. |
| `4B` | Oscillator duty | `40` 50 % (40) | For oscillators with the duty flag: how much of the cycle is the rising part. |

## Oscillator 2

A repeating wave (0–255) other parameters can follow: its shape, speed, range and phase.

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `41` | Oscillator 2 shape | `05` Cosine | The wave: sine, triangle, saw, square, random pulse, noise, random walk — plus one-shot, inverted, duty and timing flags. |
| `42` | Oscillator 2 period | `14` 40 steps (14) | How long one cycle takes, in motion steps (a step is 100 ms unless the step period is changed). |
| `43` | Oscillator 2 low | `00` 0 % (00) | The value at the bottom of the wave. |
| `44` | Oscillator 2 high | `7F` full (7F) | The value at the top of the wave. |
| `45` | Oscillator 2 phase | `20` 32 (20) | Where in the cycle it starts (0–255 = 0–100 %). |

## Oscillator 3

A repeating wave (0–255) other parameters can follow: its shape, speed, range and phase.

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `46` | Oscillator 3 shape | `02` Sine | The wave: sine, triangle, saw, square, random pulse, noise, random walk — plus one-shot, inverted, duty and timing flags. |
| `47` | Oscillator 3 period | `0A` 20 steps (0A) | How long one cycle takes, in motion steps (a step is 100 ms unless the step period is changed). |
| `48` | Oscillator 3 low | `00` 0 % (00) | The value at the bottom of the wave. |
| `49` | Oscillator 3 high | `7F` full (7F) | The value at the top of the wave. |
| `4A` | Oscillator 3 phase | `40` 64 (40) | Where in the cycle it starts (0–255 = 0–100 %). |

## Gradients

Two colour ramps the gradient sources read: which colours, where it starts, how far each LED is along it.

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `0E` | Gradient 1 colours | `80` Built-in gradient 1 | Which colour list gradient 1 uses: a built-in gradient, your own, or the whole palette. |
| `0F` | Gradient 2 colours | `80` Built-in gradient 1 | Which colour list gradient 2 uses. |
| `1A` | Your gradient A colour 1 | `1D` 29 (1D) | A palette colour of your gradient A (selector FF). |
| `1B` | Your gradient A colour 2 | `1D` 29 (1D) | A palette colour of your gradient A (selector FF). |
| `1C` | Your gradient A colour 3 | `1D` 29 (1D) | A palette colour of your gradient A (selector FF). |
| `1D` | Your gradient A colour 4 | `1D` 29 (1D) | A palette colour of your gradient A (selector FF). |
| `1E` | Your gradient A colour 5 | `1D` 29 (1D) | A palette colour of your gradient A (selector FF). |
| `1F` | Your gradient B colour 1 | `1D` 29 (1D) | A palette colour of your gradient B (selector FE); the same bytes hold RGB gradient C. |
| `20` | Your gradient B colour 2 | `1D` 29 (1D) | A palette colour of your gradient B (selector FE); the same bytes hold RGB gradient C. |
| `21` | Your gradient B colour 3 | `1D` 29 (1D) | A palette colour of your gradient B (selector FE); the same bytes hold RGB gradient C. |
| `22` | Your gradient B colour 4 | `1D` 29 (1D) | A palette colour of your gradient B (selector FE); the same bytes hold RGB gradient C. |
| `23` | Your gradient B colour 5 | `1D` 29 (1D) | A palette colour of your gradient B (selector FE); the same bytes hold RGB gradient C. |
| `4D` | Gradient 1 position | `F0` follows Oscillator 1 | Where along the gradient the first LED sits. Follow an oscillator to make the colours travel. |
| `4E` | Gradient 1 spread | `00` 0 % (00) | How far along the gradient each next LED is. 0 = all LEDs the same colour. |
| `4F` | Gradient 2 position | `F0` follows Oscillator 1 | Where along gradient 2 the first LED sits. |
| `50` | Gradient 2 spread | `00` 0 % (00) | How far along gradient 2 each next LED is. |

## Blend, chase, twinkle

Settings of the blend, chase, twinkle and shimmer sources.

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `64` | Blend position | `00` 0 % (00) | For the blend sources: how far from colour A to colour B. Follow an oscillator for a crossfade. |
| `65` | Per-LED offset / chance | `00` 0 % (00) | Blend: how much further along each next LED is. Chase: the gap between lit LEDs. Twinkle / shimmer: how often a spark starts. |
| `66` | Chase groups / decay | `03` 2 % (03) | Chase: how many positions the chase cycles through. Twinkle / shimmer: how slowly a spark fades. |

## Sequences (patterns)

Four step patterns other parameters can follow: two on/off bit patterns and two value lists.

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `06` | Bit pattern 1 data at | `28` parameter 28 (Pattern data 5) | The parameter number where the pattern's bytes start. |
| `07` | Bit pattern 2 data at | `2A` parameter 2A (Pattern data 7) | The parameter number where the pattern's bytes start. |
| `08` | Value list 1 data at | `24` parameter 24 (Pattern data 1) | The parameter number where the pattern's bytes start. |
| `09` | Value list 2 data at | `28` parameter 28 (Pattern data 5) | The parameter number where the pattern's bytes start. |
| `0A` | Bit pattern 1 length | `10` 16 steps, repeats | How many steps the pattern has (1–127); +80 makes it play once and hold. |
| `0B` | Bit pattern 2 length | `10` 16 steps, repeats | How many steps the pattern has (1–127); +80 makes it play once and hold. |
| `0C` | Value list 1 length | `04` 4 steps, repeats | How many steps the pattern has (1–127); +80 makes it play once and hold. |
| `0D` | Value list 2 length | `00` 0 steps, repeats | How many steps the pattern has (1–127); +80 makes it play once and hold. |
| `24` | Pattern data 1 | `00` 0 (00) | Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit). |
| `25` | Pattern data 2 | `00` 0 (00) | Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit). |
| `26` | Pattern data 3 | `00` 0 (00) | Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit). |
| `27` | Pattern data 4 | `00` 0 (00) | Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit). |
| `28` | Pattern data 5 | `00` 0 (00) | Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit). |
| `29` | Pattern data 6 | `00` 0 (00) | Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit). |
| `2A` | Pattern data 7 | `00` 0 (00) | Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit). |
| `2B` | Pattern data 8 | `00` 0 (00) | Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit). |
| `2C` | Pattern data 9 | `00` 0 (00) | Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit). |
| `2D` | Pattern data 10 | `00` 0 (00) | Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit). |
| `51` | Bit pattern 1 speed | `0A` 20 steps (0A) | How long the whole pattern takes, in motion steps. |
| `52` | Bit pattern 2 speed | `14` 40 steps (14) | How long the whole pattern takes, in motion steps. |
| `53` | Value list 1 speed | `0A` 20 steps (0A) | How long the whole pattern takes, in motion steps. |
| `54` | Value list 2 speed | `14` 40 steps (14) | How long the whole pattern takes, in motion steps. |

## Clock & arrangement

The motion clock and how rotate / shuffle advance.

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `01` | Step period (ms) | `64` 100 (64) | How long one motion step lasts. 100 unless changed. |
| `2E` | Tap counter | `00` 0 (00) | Used by tap tempo. |
| `36` | Arrangement hold | `20` 25 % (20) | How long the colours stay put before Rotate / Shuffle moves them. |

## Distance & maths

A distance falloff and a small calculator, for parameters that depend on others.

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `32` | Distance: position | `00` 0 % (00) | The point the distance falloff is measured from. |
| `34` | Distance: target | `00` 0 % (00) | The point it is measured to. |
| `35` | Distance: width | `0F` 11 % (0F) | How wide the falloff is. |
| `3A` | Calculator: operation | `00` 0 (00) | 0 ×, 1 ÷, 2 +, 3 −, 4 remainder, 5 ×/256, 6 larger, 7 smaller. |
| `3B` | Calculator: first value | `00` 0 % (00) | First input. |
| `3C` | Calculator: second value | `00` 0 % (00) | Second input. |
| `4C` | Inverter input | `00` 0 % (00) | The value the inverse and is-zero drivers read. |

## Colour slots (RGB)

The five colours as raw RGB (written by the colour steps; each channel is stored halved).

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `55` | Slot 1 red | `00` 0 % (00) | Half the colour channel (7F = full). |
| `56` | Slot 1 green | `00` 0 % (00) | Half the colour channel (7F = full). |
| `57` | Slot 1 blue | `00` 0 % (00) | Half the colour channel (7F = full). |
| `58` | Slot 2 red | `00` 0 % (00) | Half the colour channel (7F = full). |
| `59` | Slot 2 green | `00` 0 % (00) | Half the colour channel (7F = full). |
| `5A` | Slot 2 blue | `00` 0 % (00) | Half the colour channel (7F = full). |
| `5B` | Slot 3 red | `00` 0 % (00) | Half the colour channel (7F = full). |
| `5C` | Slot 3 green | `00` 0 % (00) | Half the colour channel (7F = full). |
| `5D` | Slot 3 blue | `00` 0 % (00) | Half the colour channel (7F = full). |
| `5E` | Slot 4 red | `00` 0 % (00) | Half the colour channel (7F = full). |
| `5F` | Slot 4 green | `00` 0 % (00) | Half the colour channel (7F = full). |
| `60` | Slot 4 blue | `00` 0 % (00) | Half the colour channel (7F = full). |
| `61` | Slot 5 red | `00` 0 % (00) | Half the colour channel (7F = full). |
| `62` | Slot 5 green | `00` 0 % (00) | Half the colour channel (7F = full). |
| `63` | Slot 5 blue | `00` 0 % (00) | Half the colour channel (7F = full). |

## Engine state

Counters and scratch values the engine keeps; rarely written directly.

| Parameter | Name | Idle value | What it is |
|---|---|---|---|
| `00` | Step counter | `00` 0 (00) | Counts motion steps. |
| `02` | Step counter ÷ 10 | `00` 0 (00) | Counts every tenth step. |
| `03` | Seed byte | `F9` 249 (F9) | A random byte fixed when the effect starts (or from the Party ID). |
| `04` | Random byte | `00` 0 (00) | A new random byte every step. |
| `05` | Unused 05 | `00` 0 (00) | Not read by the engine. |
| `2F` | Saved state 2F | `00` 0 (00) | Used by save / restore colours. |
| `30` | Saved state 30 | `00` 0 (00) | Used by save / restore colours. |
| `33` | Unused 33 | `00` 0 (00) | Not read by the engine. |

## LED sources

- `00` Colour slot 1
- `01` Colour slot 2
- `02` Colour slot 3
- `03` Colour slot 4
- `04` Colour slot 5
- `05` Indirect source A
- `06` Indirect source B
- `07` Indirect source C
- `08` Indirect source D
- `09` Indirect source E
- `0A` Blend A → B
- `0B` Blend B → A
- `0C` Gradient 1, hard steps
- `0D` Gradient 1, smooth
- `0E` Gradient 2, hard steps
- `0F` Gradient 2, smooth
- `10` Chase
- `11` Off (black)
- `12` Twinkle
- `13` Shimmer

## Oscillator shapes

- `02` Sine
- `09` Triangle
- `06` Saw (ramp up)
- `07` Square (on / off)
- `04` Half sine (bumps)
- `05` Cosine
- `08` Random pulses
- `0A` Smooth noise
- `0B` Random walk
- `00` Flat (off)
- add `80` plays once · `40` inverted · `10` duty · `20` period in ms

## Built-in gradients (palette colours)

- `80` gradient 1: 15 14 12 19 17 04 08
- `81` gradient 2: 0A 05 06 0E
- `82` gradient 3: 04 02 14
- `83` gradient 4: 15 1D 0D 1D 04 1D 19 1D 14 1D
- `84` gradient 5: 0F 13 10 11
- `85` gradient 6: 15 14 12 19 16 04 0D
- `86` gradient 7: 15 1C 04
- `87` gradient 8: 19 1C 15
- `88` gradient 9: 0C 17
- `89` gradient 10: 08 07 06 05
- `8A` gradient 11: 14 0D 15
- `8B` gradient 12: 15 16 12
- `8C` gradient 13: 15 04 1D 1D
- `8D` gradient 14: 1C 16 1D 1D
- `8E` gradient 15: 0D 15 1D 1D
- `8F` gradient 16: 14 04 0D
- `90` gradient 17: 15 19 04
- `91` gradient 18: 0D 16 04
- `92` gradient 19: 0D 12 15
- `93` gradient 20: 0D 14 12
- `94` gradient 21: 0D 06 13
- `95` gradient 22: 0E 03 14
- `96` gradient 23: 12 14 08
- `97` gradient 24: 03 16 06
- `98` gradient 25: 08 0D 04
- `99` gradient 26: 16 19 04
- `9A` gradient 27: 04 01 06
- `9B` gradient 28: 14 0D
- `9C` gradient 29: 0E 12
- `9D` gradient 30: 0D 12
- `9E` gradient 31: 14 04
- `9F` gradient 32: 15 0D
- `A0` gradient 33: 04 16
- `A1` gradient 34: 08 15
- `A2` gradient 35: 0D 03
- `A3` gradient 36: 17 08

## Ready-made motions (recipes)

- **Pulse** `D13D020AD037F0` — Brightness follows a 2 s sine.
- **Pulse, fast** `D13D0203D037F0` — Brightness follows a 0.6 s sine.
- **Heartbeat** `D13D0406D037F0` — Brightness follows half-sine bumps.
- **Strobe** `D13D0701D037F0` — On / off every 0.2 s.
- **Slow blink** `D13D070AD037F0` — On / off every 2 s.
- **Fade in, once** `D13D8614D037F0` — Brightness ramps up over 4 s and stays.
- **Fade out, once** `D13DC614D037F0` — Brightness ramps down over 4 s.
- **Flicker** `D13D0A02D037F0` — Brightness follows smooth noise.
- **Random flashes** `D13D0803D037F0` — Brightness follows random pulses.
- **Random brightness** `D03784` — A new brightness every step.
- **Crossfade** `58F44882D146020F` — Centre and corners swap colours smoothly.
- **Crossfade wave** `58F44882D146020FD0650A` — The swap ripples from LED to LED.
- **LEDs take turns** `D031F0` — The LED mask follows a ramp.
- **Twinkle** `59206048AE` — Sparks start at random and fade.
- **Twinkle, busy** `59704048AE` — More sparks, quicker fade.
- **Flash pattern** `5B0408AA00489D` — Brightness follows an on/off bit pattern.

## Knobs of the built-in effects

A built-in (`48 <id>`) takes arguments: a `58`–`5F` step in front of the call hands over 1–8
values (`58 v1`, `59 v1 v2`, …) and the built-in copies them into the parameters below. A slot
that is not handed over is `0C`. The Lab lists these as KNOB rows under MOTION.

| Built-in | Name | Knobs (argument slot → parameter) |
|---|---|---|
| `80` | Blue blip, one corner | 1 → `02` Step counter ÷ 10<br>3 → `52` Bit pattern 2 speed |
| `81` | Fade in, again and again | 1 → `02` Step counter ÷ 10<br>3 → `52` Bit pattern 2 speed |
| `82` | Steady, corners dimmed | 1 → `64` Blend position |
| `83` | Steady, centre dimmed | 1 → `38` Centre level |
| `8A` | Steady (needs parameters to move) | 1 → `3D` Oscillator 1 shape<br>2 → `3E` Oscillator 1 period<br>3 → `41` Oscillator 2 shape<br>4 → `42` Oscillator 2 period<br>5 → `46` Oscillator 3 shape<br>6 → `47` Oscillator 3 period |
| `8B` | (part used by other built-ins) | 1 → `3D` Oscillator 1 shape<br>2 → `3E` Oscillator 1 period<br>3 → `4B` Oscillator duty |
| `8C` | Blink | 1 → `42` Oscillator 2 period |
| `8D` | Centre and corners, then centre | 1 → `47` Oscillator 3 period |
| `8E` | (part used by other built-ins) | 1 → `3D` Oscillator 1 shape<br>2 → `3E` Oscillator 1 period |
| `90` | Yellow chase | 1 → `65` Per-LED offset / chance<br>2 → `66` Chase groups / decay |
| `91` | Yellow / red flash | 1 → `47` Oscillator 3 period |
| `94` | Steady (94, needs parameters) | 1 → `32` Distance: position<br>2 → `34` Distance: target<br>3 → `35` Distance: width<br>4 → `2E` Tap counter |
| `95` | Steady (95, needs parameters) | 1 → `32` Distance: position<br>2 → `34` Distance: target<br>3 → `35` Distance: width<br>4 → `2E` Tap counter |
| `98` | Quick flashes | 1 → `42` Oscillator 2 period |
| `9D` | Quick flashes (variant) | 1 → `51` Bit pattern 1 speed<br>2 → `0A` Bit pattern 1 length<br>3 → `28` Pattern data 5<br>4 → `29` Pattern data 6 |
| `9E` | Centre and corners, then corners | 1 → `51` Bit pattern 1 speed<br>2 → `0A` Bit pattern 1 length<br>3 → `28` Pattern data 5<br>4 → `29` Pattern data 6 |
| `A2` | Breathe | 1 → `0B` Bit pattern 2 length<br>2 → `2A` Pattern data 7<br>3 → `52` Bit pattern 2 speed |
| `A3` | Steady (A3, needs parameters) | 1 → `3D` Oscillator 1 shape, `41` Oscillator 2 shape, `46` Oscillator 3 shape<br>2 → `3E` Oscillator 1 period, `42` Oscillator 2 period, `47` Oscillator 3 period |
| `A4` | Steady (A4, needs parameters) | 1 → `51` Bit pattern 1 speed<br>2 → `0A` Bit pattern 1 length<br>3 → `28` Pattern data 5<br>4 → `29` Pattern data 6 |
| `A6` | Rainbow chase | 1 → `4E` Gradient 1 spread<br>2 → `0E` Gradient 1 colours |
| `A7` | Rainbow chase (variant) | 1 → `4E` Gradient 1 spread<br>2 → `0E` Gradient 1 colours |
| `A8` | Twinkle sparks | 1 → `0E` Gradient 1 colours |
| `A9` | Twinkle sparks (variant) | 1 → `0E` Gradient 1 colours |
| `AA` | Blue-purple-red drift | 1 → `0E` Gradient 1 colours<br>2 → `0F` Gradient 2 colours |
| `AB` | Steady (AB, needs parameters) | 1 → `53` Value list 1 speed<br>2 → `24` Pattern data 1<br>3 → `25` Pattern data 2<br>4 → `26` Pattern data 3<br>5 → `27` Pattern data 4 |
| `AC` | Green-aqua-blue, steady | 1 → `4E` Gradient 1 spread |
| `AD` | Rainbow steps (variant 2) | 1 → `10` Centre LED shows, `11` Top-right LED shows, `12` Bottom-right LED shows, `13` Bottom-left LED shows, `14` Top-left LED shows |
| `AE` | Sparkle | 1 → `65` Per-LED offset / chance<br>2 → `66` Chase groups / decay |
| `AF` | Slow build-up | 1 → `65` Per-LED offset / chance<br>2 → `66` Chase groups / decay |
