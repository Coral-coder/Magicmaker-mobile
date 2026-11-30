# MagicBand+ band controls — the complete instruction set

Every control the band's light engine understands, grouped by what it is for. Generated
from `ios/MagicMaker/Core/BandControls.swift`; the exact behaviour is in
`docs/BAND_ENGINE.md`. Each control is one program instruction you can drop into an
effect in the Lab (ALL BAND CONTROLS, at the bottom of the page) and then edit.

A program is the tail of an `E9` effect record: two timing bytes, then these instructions,
usually ending in a vibration byte (`B0`–`BF`).

## Colour

Set which LEDs light and in what colour.

### Solid colour  ·  `0E  <LEDs(3) | colour(5)>`

Light one colour. The top 3 bits of the byte pick the LEDs — all five, or one corner, or the centre — and the low 5 bits are the palette colour.

- Example bytes: `0EFB`

### Per-LED colours  ·  `0F  <count(3)|colour0(5)>  colour1 … `

Give the LEDs separate colours. The first byte's top 3 bits say how many colours follow (1 = centre only, 2 = centre + all corners, 5 = one per LED); each colour byte is a palette index.

- Example bytes: `0FB5B2B9B6A4`

### Packed RGB  ·  `13  b0 b1 b2 b3 b4`

Five LEDs at once, a coarse red/green/blue each: every byte is three 2-bit channels (0–3), scaled ×85.

- Example bytes: `13300C033315`

### Quick colour (one zone)  ·  `6x  (bit3 zone, bits0–2 = R G B)`

Light the centre or the corners from the opcode's own bits — a 1-byte colour with no operand. The low 3 bits are red/green/blue on or off.

- Example bytes: `64`
- Note: Only the eight 6x colours; for anything else use Solid colour.

### Any colour (RGB)  ·  `D2  <55 + 3 × slot>  rr gg bb`

A colour outside the 32-colour palette: write red, green, blue (each 00–7F) straight into a colour slot. Slot 1 starts at parameter 55, slot 2 at 58, then 5B, 5E, 61; several slots in a row go in one step (D5 55 r g b r g b). Put it after the colour step, which decides which LED shows which slot. Checked on the band's own firmware.

- Example bytes: `D2557F2000`

### Temporary brightness  ·  `11  <time(4) | level(4)>`

Not a vibration: sets the LED brightness level (0–3) for a while. The high nibble is the time, (n + 1) × 15 s; the low nibble is the level.

- Example bytes: `1103`
- Note: Applied by the band outside the effect engine, so the preview does not show it.

## Movement

Move the colours around the five LEDs over time.

### Rotate  ·  `30`

The colours rotate one LED around the ring every hold-time.

- Example bytes: `30`

### Shuffle  ·  `31`

The colours jump to random LEDs every hold-time.

- Example bytes: `31`

### LED order  ·  `10  m0 m1 m2 m3 m4  (each mod 5)`

Set which colour slot each of the five LEDs reads from — a fixed re-mapping of the face.

- Example bytes: `100001020304`

### LED mask  ·  `7A  mask`

Set which LEDs are allowed to light (the mask parameter). Bits select LEDs; it also sets how the brightness spreads.

- Example bytes: `7A1F`
- Note: Interacts with brightness; experiment with the preview.

### Arrangement hold  ·  `7B  hold`

Set how long the colours hold before Rotate/Shuffle advances them (the arrangement hold-time).

- Example bytes: `7B40`

## Speed & clock

Set the motion clock — how fast everything advances.

### Restart clock  ·  `09`

Restart the motion clock from zero without changing its speed.

- Example bytes: `09`

### Set clock  ·  `0B  value`

Restart the motion clock at a chosen value — shift where in the cycle the effect begins.

- Example bytes: `0B00`

### Reset clock period  ·  `0C  value`

Set the step period back to 100 ms and restart the clock at a value.

- Example bytes: `0C00`

### Reset clock (short)  ·  `Ax  (x = 0–15)`

Same as Reset clock period, with the restart value baked into the opcode (A0–AF).

- Example bytes: `A0`

### Random clock  ·  `0D`

Start the motion clock at a random point and a random recent time — the effect begins mid-cycle, differently each play.

- Example bytes: `0D`

## Built-in effects

Call one of the 58 effects stored inside the band.

### Call built-in effect  ·  `48  id`

Run one of the band's 58 stored effects (ids 80–B9) — breathe, sparkle, the rainbows, the chases. Some use the colours you set before it; others bring their own. Pick the id after inserting.

- Example bytes: `48A2`

### Call built-in effect (+arg)  ·  `4A  id  arg`

Call a built-in effect and pass it one extra argument byte. Only a few effects read the argument.

- Example bytes: `4AA200`
- Note: What the argument does depends on the effect.

## Randomness

Make the band choose, so each play (or each band) differs.

### Reseed random  ·  `01  seed  (00 / FF / fixed)`

Reseed the random generator. 00 reseeds from itself (different every play); FF reseeds from the band's Party ID, so every band sharing a party makes the same random choices and animates in lockstep; any other value is a fixed seed (every band identical).

- Example bytes: `0100`

### Pick from a list  ·  `0A  param  count  v0 … vN`

Set a parameter to one of up to eight values, chosen at random (or by the per-band seed, or by a running counter). One packet, many looks.

- Example bytes: `0A370314283C`

### Random parameter  ·  `22  param  low  high`

Set a parameter to a random value in a range [low, high].

- Example bytes: `22372080`

### Random parameter (stepped)  ·  `23  param  low  high  step`

Set a parameter to a random value in a range, snapped to a multiple — random but tidy.

- Example bytes: `2337208010`

## Engine parameters

Write the engine's parameters directly — the raw knobs behind every effect.

### Set parameters  ·  `Dx  first  v0 … vx`

Write one or more engine parameters directly, starting at a chosen number. The low nibble of the opcode is how many values follow. This is the raw control behind motion, brightness, oscillators and sources — see the parameter map in the docs.

- Example bytes: `D037F4`

### Set parameters (indirect)  ·  `Cx  ptr  v0 … vx`

Like Set parameters, but each value is written to the parameter whose NUMBER is held in another parameter — a pointer write, for effects that move their own targets.

- Example bytes: `C037F4`
- Note: Advanced: writes stop at the first pointer past the parameter file.

### Copy a parameter  ·  `02  dest  source`

Set one parameter equal to another's current value.

- Example bytes: `023738`

### Blend a parameter  ·  `06  param  toward`

Move a parameter halfway toward a value — a soft, repeatable approach.

- Example bytes: `063780`

### Nudge a parameter (wrap)  ·  `2E  param  delta`

Add a signed amount to a parameter; the result wraps around 0–255.

- Example bytes: `2E3708`

### Nudge a parameter (clamp)  ·  `2F  param  delta`

Add a signed amount to a parameter; the result sticks at 0 or 255.

- Example bytes: `2F3708`

### Arguments / copy  ·  `5x  byte0 … byteN`

Load a run of bytes into the argument registers, or copy them back out into parameters — the scratch space built-in effects pass values through.

- Example bytes: `500000`
- Note: Advanced: paired with the built-in effects that read ARGS.

## Gradients & sources

Define colour ramps and the per-LED sources that read them.

### Gradient from palette  ·  `12  <count(low nibble)>  colour0 …`

Define a colour ramp of up to three palette colours that a source can sweep across the LEDs.

- Example bytes: `1203151904`

### Gradient from RGB  ·  `28  n  data…`

Define a colour ramp from raw RGB triples (3–9 bytes).

- Example bytes: `2806FF00000000FF`

### Gradient (palette, A/B)  ·  `29  n  index…`

Define one of the two palette-index gradients the sources can read (set bit 0x10 of n for the second).

- Example bytes: `2903151904`
- Note: Advanced: which source reads it depends on the LED source ids.

## Timing & flow

Pause, wait for a condition, branch — build multi-stage effects in one packet.

### Store an effect on the band  ·  `14  key  id  + 17 program bytes`

Keeps the 17 bytes after the key and id on the band as a stored effect; this packet plays nothing. A later packet runs it with 48 <id> like a built-in, so an effect can be longer than one packet. The id needs bit 5 or 6 set (60–7F is safe); up to 15 are kept, all under one key — storing with a different key wipes the others. Checked on the band's firmware: store, then call seven seconds later, and it plays.

- Example bytes: `1401600EE4300000000000000000000000000000`
- Flow/targeting: ends or gates the run; combine with other steps.
- Note: The preview cannot show a stored effect being called: the app does not know what a band has stored.

### Wait, then continue  ·  `44  n   (n × 0.2 s)`

Hold what is showing, then carry on with the next instruction: one packet plays scene after scene. The byte counts double ticks of 0.1 s (44 05 = 1 s), whatever the speed setting. Everything after a wait has to sit in the first 19 program bytes. Checked on the band's firmware.

- Example bytes: `4408`
- Flow/targeting: ends or gates the run; combine with other steps.

### Wait, then loop  ·  `45  n   (n × 0.2 s)`

Hold what is showing, then start the program again from the top: the last step of a looping scene sequence (the Lab's SCENES builds these). The byte counts double ticks of 0.1 s.

- Example bytes: `4508`
- Flow/targeting: ends or gates the run; combine with other steps.

### Wait (short)  ·  `Fx`

Hold what is showing for 1–15 ticks of 0.1 s (the count is the opcode's low digit), then carry on.

- Example bytes: `F4`
- Flow/targeting: ends or gates the run; combine with other steps.

### Wait until a test holds  ·  `46  (followed by an 8x test)`

Pause until the condition in the following test instruction becomes true, then continue at it. Pair it with a Condition.

- Example bytes: `46`
- Flow/targeting: ends or gates the run; combine with other steps.

### Condition (continue if…)  ·  `8x  a  b  [c]`

Continue only if a test passes, otherwise stop the program. The opcode's low bits pick the test: equal, less-than, bits-set, or in-range. Bit 3 flips it to stop when true.

- Example bytes: `883780`
- Flow/targeting: ends or gates the run; combine with other steps.
- Note: Advanced: operands are parameter numbers or literals.

## Targeting

Limit which bands act on the effect.

### Only this party (4-byte id)  ·  `32  id0 id1 id2 id3  (big-endian)`

Continue only on a band whose Party ID equals the four bytes you give (big-endian); every other band stops here and shows nothing. The Party ID groups a guest party, so this gates an effect to one party of bands at once.

- Example bytes: `3200000000`
- Flow/targeting: ends or gates the run; combine with other steps.
- Note: A band's Party ID is assigned over a direct connection (it is 0 until then) and is NOT broadcast — it can't be read from a band's advertisements, so it cannot be used to pick a band out of the air passively.

### Only this party (2-byte id)  ·  `33  id0 id1  (big-endian, low half)`

The shorter form — continue only on a band whose Party ID's low 16 bits match the two bytes you give (big-endian).

- Example bytes: `330000`
- Flow/targeting: ends or gates the run; combine with other steps.
- Note: Same Party ID as the 4-byte form; assigned over a connection, never broadcast.

### Channel marker  ·  `E1 00 / E2 00 / E3 00`

Not a program step but a record placed before the effect: bands that have latched this channel (1–3) act on the effect; it is de-duped for 5 seconds. Set it in WHO GETS IT above.

- Example bytes: `E100`
- Flow/targeting: ends or gates the run; combine with other steps.

## Vibration

Buzz the band's motor.

### Vibration pattern  ·  `Bx  (x = pattern 0–B)`

Buzz the motor with one of the band's eleven stored patterns: B1 short tap, B2 double tap, B3 triple tap, B4 rising three, B5 six-tap burst, B6 short-long-short, B7 long swell, B8 pulsing swell, B9 / BA / BB one buzz of 150 / 350 / 700 ms. B0 stops the motor; BC–BF do nothing.

- Example bytes: `B1`
- Note: Vibration is on by default on a band but can be switched off from the park app; a band with it off plays the lights only.

## Reset & state

Reset colours, save and restore them, re-initialise the engine.

### Clear colours  ·  `24`

Reset the colour state; the centre goes black.

- Example bytes: `24`
- Flow/targeting: ends or gates the run; combine with other steps.

### Defaults  ·  `26`

Reset the engine's colour defaults; the centre goes black.

- Example bytes: `26`
- Flow/targeting: ends or gates the run; combine with other steps.

### Engine init  ·  `27  06 04 86`

Re-initialise the engine. Only acts on its exact signature; otherwise it is ignored.

- Example bytes: `27060486`
- Flow/targeting: ends or gates the run; combine with other steps.

### Save colours  ·  `2C`

Remember the five LED colours as they are now.

- Example bytes: `2C`
- Flow/targeting: ends or gates the run; combine with other steps.

### Restore colours  ·  `2D`

Put the remembered colours back.

- Example bytes: `2D`
- Flow/targeting: ends or gates the run; combine with other steps.

### Resume now  ·  `20`

Resume a paused program immediately, cancelling a pending wait.

- Example bytes: `20`
- Flow/targeting: ends or gates the run; combine with other steps.

### Cancel wait  ·  `21`

Cancel a pending wait without resuming.

- Example bytes: `21`
- Flow/targeting: ends or gates the run; combine with other steps.

