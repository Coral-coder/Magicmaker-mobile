# MagicBand+ packet reference — the complete guide

What a MagicBand+ receives over Bluetooth, how it decides whether to act, and exactly what
every byte does. This is the authoritative, portable reference for building packets by hand or
in the Lab. It is **behavioural**: everything here was proven against the band's own application
firmware running under a full CPU emulation (see "How this was verified"), but it contains no
firmware code, addresses or disassembly, so it is safe to share and to hand to another tool.

Companion docs:
- `docs/BAND_ENGINE.md` — the deep spec of the E9 light engine (opcodes, motion, parameters).
- `docs/PROTOCOL.md` — the broadcast/listener-community view of the air protocol.
- In the app: `BandEngine` renders any packet's frames; `BandFirmwareRunner` runs the real
  firmware on the phone and reports accept/ignore + the exact LEDs + vibration.

> Terminology: a **packet** is one BLE manufacturer advertisement. It carries one or more
> **records** (type-length-value). The record that makes the band light up is an **E9 effect
> record**; its value is the **effect body**; the tail of the body is a tiny **program** the
> band's light engine runs.

---

## 1. The big picture — from air to LEDs

```
BLE advertisement (manufacturer data)
  └─ 8301  ............... Disney company id 0x0183 (little-endian). Checked first; no 8301 → ignored.
     └─ records, back to back:  <type> <len> <value...>
          ├─ E1/E2/E3 00 ...... channel marker (latches a "channel", 5 s timeout)
          ├─ CC <len> <value> .. interaction / wake / signal-strength gate
          ├─ E9 <len> <body> ... THE EFFECT: runs the light engine → the LEDs + vibration
          └─ E4/E5/C2 ......... infrastructure / beacon (no light)
```

The band is always scanning. For each advertisement it:

1. **Checks the company id** is `8301`. If not, done.
2. **Walks the records** left to right. Each record is `type`, then a length byte (**low 5 bits**
   = value length), then that many value bytes.
3. **Latches channel markers** (`E1`/`E2`/`E3`), **applies the signal-strength gate** from any
   `CC` record, and **dispatches** `CC` and `E9` records to their handlers.
4. An accepted **E9** record builds a 30-frame light animation and plays it on the five LEDs,
   firing vibration if the program asks for it.

Two independent "effect" worlds exist; don't confuse them:
- **Broadcast effects** (this doc) — `8301…` packets the band *receives* and plays. This is what
  the app sends and what you build in the Lab.
- **Built-in UX animations** — sequences baked into the band that it plays itself on boot,
  charging, pairing, etc. Not reachable by a packet.

### Does the band have to be "listening"?

Yes. The band only acts on broadcast effects while its in-park listening state is on. In the app
the firmware runner assumes it is; a real band enters it after the usual park handshake. A bare
**wake** (`CC` record, below) is also how a packet nudges nearby bands before an effect arrives.

---

## 2. Record types

| Type | Name | What it does |
|---|---|---|
| `E1` `E2` `E3` | Channel marker | Zero-length. Latches a "channel" for 5 s; a repeat of the same channel is ignored (de-dupe). Lets a show target one channel of bands. |
| `CC` | Interaction / wake / **gate** | No light of its own. Carries timing/channel/repeat fields **and the signal-strength gate** (§3) that limits how far the *following* effect reaches. The wake ping is a `CC` record. |
| `E9` | **Effect** | The light show. Its body is decoded into a 30-frame animation (§4–§6). This is the one you build. |
| `E4` `E5` `C2` | Beacon / infrastructure | Proximity/calibration. No light. |
| others (`C1`,`C3`,`C5`–`CA`,`E6`…) | System | Pairing, calibration, config. Not light effects. |

A packet usually looks like one of:
- `8301` + `E9 …` — effect, full range.
- `8301` + `CC …` + `E9 …` — effect gated by the `CC` (often close-range park effects).
- `8301` + `E1 00` + `E9 …` — effect on channel 1.
- `8301` + `CC 03 000100` — a bare wake, no effect.

---

## 3. The signal-strength gate (why some packets only work up close) **[verified this session]**

On the band, **the 4th value byte of a `CC` record sets the minimum signal strength** (how close
the transmitter must be) for every effect that follows it in the packet. The band turns that byte
into a dBm threshold; a received effect weaker than the threshold is **ignored**.

- A **`CC 03` record has only 3 value bytes** (`CC 03 00 01 00`). There is no 4th byte, so the
  band reads **the next record's type byte** as the threshold:
  - followed by `E1` (0xE1) → ≈ **−31 dBm** (must be within a few centimetres),
  - followed by `E9` (0xE9) → ≈ **−23 dBm** (basically touching).
  This is why scanned park packets that start `CC03 000100 …` look dead unless the phone is
  right on the band.
- A **`CC 04` record with a 4th byte `0x80`** (`CC 04 00 01 00 80`) sets the threshold to its most
  permissive, ≈ **−90 dBm** — **every band in Bluetooth range reacts.**

The app does this for you: **Settings → Transmission → WAKE ALL BANDS** (default on) rewrites every
`CC 03` to `CC 04 … 80` just before transmitting. **STRIP CC03** instead removes the `CC` record
entirely (the effect then plays at the band's own default range). Either way the effect reaches
any band that hears it.

**The whole wake record** (`CC <len> v0 v1 v2 [v3]`, checked on the firmware):

| Byte | Bits | Meaning |
|---|---|---|
| v0 | high nibble | wake length: 0 → 1.6 s, 1 → 80 ms, 2 → 160 ms, 4 → 8 s, 5 → 320 ms, 6 → 800 ms |
| v0 | low 3 bits | how long the band stays engaged: 1 → 30 s, 2 → 1 min, 3 → 5 min, 4 → 10 min, 5 → 15 min, 6 → 20 min, 0/7 → 30 min (bit 3 set → 30 min) |
| v1 | high nibble | repeat gap: 0 none, 1 → 5 min, 2 → 10 min, 3 → 15 min, 4 → 30 min |
| v1 | low nibble | wake channel 0–2 |
| v3 | whole byte | **signal strength needed, as a signed dBm value from −89 to −11**; anything else means −90 (every band) |

So the range is a dial, not just on/off: `CC 04 00 01 00 CE` needs −50 dBm (about arm's length). The
Lab's WHO GETS IT → RANGE sets it. The record lights nothing and does not vibrate by itself.

**Repeat guard (`E0`–`E3`, zero length).** A band that takes a packet carrying one of these markers
ignores every packet with the *same* marker for 5 seconds (the whole advertisement is dropped,
effect included); a different marker, or none, plays at once. It does not select a group of
bands. Without a marker an effect can restart on every repeat of the broadcast, so the Lab's
looks carry one, and Settings → RE-FIRE EVERY SEND rotates the marker on each send so sending
the same packet again always plays.

**What a broadcast cannot do:** vibrate on its own record, form lasting groups, or address one
band. The addressed record types (C1, C5–CA) and the program's party match (`32`/`33`) need an
id the band was given over a connection.

---

## 4. The E9 effect body — header

`E9 <len> <body>`. The length byte's **low 5 bits** = body length. The body is:

```
body[0]  body[1]  body[2] ........ body[n]
  │        │        └──────────────── PROGRAM (the light engine runs this; §5–§6)
  │        └───────────────────────── timing byte
  └────────────────────────────────── start/hold byte
```

**`body[0]` — start & hold**
- bits 0–5: **pre-delay** = value × 20 ms (the band waits this long before starting). No effect
  on the frames themselves.
- bits 6–7: **head hold** = `{0, 500, 1000, 2000}` ms — how long the final image is held at the
  start of the fade-out.

**`body[1]` — timing**
- bits 6–7: **step** = `{50, 100, 250, 500}` ms per frame (100 ms if the whole byte is 0),
  clamped 20–1000. How fast motion advances.
- bits 4–5: **fade** = `{0, 500, 1000, 2000}` ms — the ramp to black after the effect.
- bits 0–3: **repeats** = how many times the 30-frame loop plays (does not change the frames).

**`body[2…]` — the program.** Empty → the band ignores the packet. Two to three bytes is a simple
"set these colours"; longer programs add motion, oscillators, sequences and the "mystery" data
you've seen. See §5.

Every effect always renders as **30 main frames** (held `step` ms each, looped `repeats` times)
followed by a **fade** (9–10 frames ramping to black). Motion keeps advancing through the fade.

---

## 5. The program — what's actually possible

The program is a tiny bytecode. `body[2]` is the **first opcode**; what follows depends on it.
`docs/BAND_ENGINE.md` is the complete instruction set; this is the practical catalogue of the
things you'll actually build, in plain terms.

### 5.1 Colours (the common case)

| Opcode | Shape | Body (after header) |
|---|---|---|
| `0E` | **One solid colour** | `0E <o>` — colour `o & 0x1F`; the top 3 bits of `o` pick which LED(s): all five, or one of LED0..4. |
| `0F` | **Per-LED colours** | `0F <o> <c0> <c1> …` — `o`'s top 3 bits say how many LEDs; each `c` is a 5-bit palette index for that LED. |
| `13` | **Packed RGB** | `13` + 5 bytes, each byte a coarse (R,G,B) triple (2 bits per channel). |

Colours are **5-bit palette indices** (0–31), not RGB. The band maps each index through its own
colour correction to the on-screen RGB. Special indices:
- `0x1D` = off, `0x1E` = the band's per-device colour (not knowable off-band), `0x1F` = **random**
  (a palette colour chosen when the effect starts). Indices above `0x1D` otherwise do nothing.

**Any colour (RGB).** The palette is not the limit. Each LED shows a *colour slot*, and a slot is
three engine parameters (red, green, blue, `00`–`7F` each): slot 1 = `55 56 57`, slot 2 = `58 59 5A`,
then `5B…`, `5E…`, `61…`. A direct write after the colour step sets one to any RGB:

- `0E FB  D2 55 7F 20 00` — all LEDs a custom orange (`0E` puts every LED on slot 1).
- `0F 5B 55  D5 55 rr gg bb rr gg bb` — centre and corners, two custom colours.
- `0F` with five colours, then `Dx 55 …` — a custom colour per LED (3 bytes each; five do not fit
  in one advert next to a wake record, three or four do).

Red and blue are linear (value × 2); green goes through the band's green correction like every
other colour. `13` is the short form: five LEDs in six bytes, 2 bits per channel (64 colours).
Confirmed on the band's own firmware: the LED output matches the app's engine byte for byte.

The LED order is **LED0 = centre core, LED1 = top-right, LED2 = bottom-right, LED3 = bottom-left,
LED4 = top-left** (confirmed on a real band). Opcode `0E`'s single-LED forms and `0F`'s per-LED
list use this order.

### 5.2 Motion & the "mystery" data bytes

The long hex runs you've seen (e.g. `30D037F4D2460064FC`) are **not random** — they are more
program bytes that drive motion. Each byte is an opcode or an operand to one. The families:

| Family | Opcodes | What they create |
|---|---|---|
| **Arrangement** | `30` rotate, `31` shuffle | The current colours **rotate** or **shuffle** around the LEDs over time. |
| **Timing / clock** | `0B`,`0C`,`0D`,`2A`,`2B`,`09` | Set or restart the motion clock, random-speed, tap-tempo. |
| **Oscillators** | read via params `0x70–0x75` | Sine / cosine / saw / square / triangle / noise / random-walk brightness over time, with period, duty and phase. |
| **Sequences** | params `0x68–0x6F` | Step through a list of bytes or bits over time (patterns, marching bits). |
| **Gradients** | `28`,`29`,`12`, selectors | A colour gradient the LEDs sample across position/time (comet, sweep). |
| **Colour sources** | per-LED source ids | crossfade, chase, **twinkle**, **shimmer**, gradients, indirection. |
| **Random** | `01`/`36`/`37` seed, `22`/`23` | Reseed and draw random colours/values. |
| **Parameters** | `02`,`06`,`0A`,`2E`,`2F`,`Cx`,`Dx`,`5x` | Set/alter the engine's parameter file directly. |
| **Waits / macros** | `44`–`4B`, `Fx`, ROM macros | Pause, resume on a condition, call a built-in sub-program. |
| **Haptics** | `11`, `Bx` | **Vibration** (see §7). |

So a packet like the "Rotate" one in your screenshot
(`E912 00 8F0F A8 BB A8 A2 A2 30D037F4D2460064FC B9`) is:
header `00 8F` → `0F` five per-LED colours (`A8 BB A8 A2 A2` = pink/white/pink/blue/blue) → `30`
rotate → `D0 37 F4 D2 46 00 64 FC` motion/timing operands → `B9` a haptics opcode (buzz pattern).

The app can decode these for you byte by byte (see §8); nothing in a valid packet is opaque.

### 5.2a Scenes: one packet, several looks in turn **[verified on the firmware]**

A program can hold and carry on, so one packet can play a sequence:

| Bytes | Meaning |
|---|---|
| `F1`–`FF` | hold what is showing for 1–15 ticks, then carry on |
| `44 n` | hold for `2n` ticks, then carry on |
| `45 n` | hold for `2n` ticks, then start the program again (loop) |
| `F0` | hold for good |

A tick is 0.1 s whatever the speed setting. `0E E4 F5 0E F5 45 05` is blue for 0.5 s, red for 1 s,
round again. The band resumes from a 19-byte copy of the program, so a sequence has to fit in
**19 program bytes** (six one-colour scenes, or two five-colour ones); longer and it sticks on the
first scene. The Lab builds these under MOTION → MAKE A SCENE SEQUENCE.

### 5.2b Stored effects: longer than one packet **[verified on the firmware]**

`14 <key> <id> + 17 bytes` stores those 17 bytes on the band as effect `<id>` and plays nothing.
Any later packet runs it with `48 <id>`, exactly like a built-in (arguments included). The id needs
bit 5 or 6 set (`60`–`7F`); the band keeps up to 15, all under one key (a store with another key
wipes the rest). Calling an id that was never stored makes the band ignore the packet. They live in
memory, so expect them to be gone after the band sleeps.

### 5.2c What the bytes that are not instructions do

`03 04 05 07 08`, `15`–`1F`, `35`–`43`, `49 4B 4D 4F`, `90`–`9F` and `E0`–`EF` are not
instructions: the band **stops reading the program** at one and ignores the rest. `8x` is a test
(`80`–`87` stop if true, `88`–`8F` carry on only if true; equal / less / shared bit / either
non-zero / in range).

### 5.3 How to always build something that works

- Start from a **colour opcode** (`0E` or `0F`) so there's always something lit.
- Add **one** motion idea at a time: rotate (`30`), or a gradient, or a twinkle source.
- Keep the body within one advertisement (≈ 27 bytes of value). The app flags a packet that
  won't fit.
- A program the band can't parse (a stray opcode, a bad length) makes the band **ignore** the
  whole packet — the app's firmware panel tells you when that happens, so you never ship a dud.

---

## 6. What the band does with the program (the engine, briefly)

For each of the 30 frames the engine:
1. advances its motion clock (0–10 micro-steps, by the step time),
2. computes each LED's colour from its **source** (a slot colour, a gradient sample, a twinkle, …),
3. applies the **on/off mask** and global **brightness**,
4. applies **arrangement** (rotate/shuffle), then
5. runs the result through colour correction → the frame's five RGB values.

The fade then ramps the last frame to black (motion still running). `docs/BAND_ENGINE.md` has the
exact maths; the app's `BandEngine` reproduces it frame-for-frame (checked against 8,241 packets
run on the firmware).

---

## 7. Vibration

Vibration is **part of the E9 program**, not a separate record, and no other record can buzz the
band. The opcode is `Bx`: `B0` stops the motor (the usual "no buzz" tail), `B1`–`BB` play one of
the band's **eleven** stored patterns, `BC`–`BF` do nothing. Exact firmware timings:

| Byte | Pattern | Motor |
|---|---|---|
| `B1` | Short tap | 85 ms |
| `B2` | Double tap | 2 × 85 ms, 250 ms apart (0.4 s) |
| `B3` | Triple tap | 3 × 85 ms, 250 ms apart (0.8 s) |
| `B4` | Rising three | 85, 200, 300 ms (0.8 s) |
| `B5` | Six-tap burst | 6 × 85 ms, 100 ms apart (1 s) |
| `B6` | Short-long-short | 3 short, 3 long, 3 short (2 s) |
| `B7` | Long swell | strength ramps up and down twice (1.7 s) |
| `B8` | Pulsing swell | ten pulses that grow then fade (1.2 s) |
| `B9` | Short buzz | 150 ms |
| `BA` | Medium buzz | 350 ms |
| `BB` | Long buzz | 700 ms |

Vibration is enabled on a band by default but can be switched off from the park app; such a
band plays the lights only. Opcode `11` is **not** vibration: it sets a temporary LED brightness
level (low nibble 0–3) for (high nibble + 1) × 15 s.

---

## 8. Reading this in the app

- **Lab → Packet Anatomy**: every record and byte is a labelled block; tap one to edit it, tap the
  info area to read what it is.
- **Lab → BAND FIRMWARE panel**: runs the real firmware on the exact packet you're building (at a
  chosen signal strength) and shows accept/ignore + why, the records it reads, the LEDs it plays,
  and any vibration.
- **Band preview / face**: the exact frames, drawn like the real band (diffuser ring + core).

The "DATA" block the Lab used to show as raw hex is decoded into its motion/timing/haptic meaning
(§5.2); see `docs/BAND_ENGINE.md` for the per-opcode detail behind each label.

---

## 9. Worked examples

**Solid red, all LEDs, ~21 s then 2 s fade**
`8301 E905 002E0EF5B0`
- `E9 05` effect, 5 body bytes `00 2E 0E F5 B0`.
- `00` pre-delay 0, head hold 0. `2E` step 50 ms, fade 1 s, repeats 14.
- `0E F5` solid: colour `F5 & 0x1F` = 0x15 = red, top bits = all LEDs.
- `B0` haptics opcode, pattern 0 = no buzz.

**Close-range park effect → make it reach everyone**
`8301 CC03 000100 E100 E905 00090E00B0`
- `CC 03 00 01 00` — only 3 value bytes, so the band reads the next byte (`E1`) as the gate
  → ≈ −31 dBm (close range). WAKE ALL BANDS rewrites it to `CC 04 00 01 00 80` → −90 dBm (any range).
- `E1 00` channel 1. `E9 05 00 09 0E 00 B0` — solid colour index 0, no buzz.

**Rotate (your screenshot)**
`8301 E100 E912 00 8F 0F A8BBA8A2A2 30D037F4D2460064FC B9`
- `E1 00` channel 1. `E9 12` effect, 0x12 = 18 body bytes.
- `00 8F` header: no pre-delay/hold; step 250 ms (`8F` bits 6–7 = 10), fade 0, repeats 15.
- `0F A8 BB A8 A2 A2` five per-LED palette colours (pink/white/pink/blue/blue).
- `30` rotate; `D0 37 F4 D2 46 00 64 FC` its timing/curve operands.
- `B9` haptics, buzz pattern 9.

---

## How this was verified

The band's real application firmware (`firmware/61.gbl`) was run under a full Cortex-M33 CPU
emulation: the actual BLE receive path (company-id check, record walk, channel latch, signal gate,
dispatch), the effect handler, the light engine and the LED/haptics output. Every claim above was
observed directly from the firmware's behaviour, and the app's `BandEngine` (frames) and
`BandFirmwareRunner` (accept/ignore, records, LEDs, vibration) match it exactly on thousands of
packets. No firmware bytes or disassembly are in this repository.
