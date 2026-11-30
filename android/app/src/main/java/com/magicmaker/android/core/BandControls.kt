package com.magicmaker.android.core

// Every control the band's light engine understands — the complete instruction set, each one
// documented and ready to drop into a program. This is the reference behind the Lab's "ALL BAND
// CONTROLS" section and docs/BAND_CONTROLS.md (generated from this list by tools/band_controls_doc).
//
// Each control is one program instruction (or a small group that share an opcode). `bytes` is a
// working template the band accepts; once inserted, its parts are editable through
// BandProgramDecoder's fields like any other step. Behaviour follows docs/BAND_ENGINE.md §5–6;
// anything only partly understood is marked in `caution`. Mirror of iOS BandControls.swift.

class BandControl(
    /** The opcode byte (or the first of a range). */
    val opcode: Int,
    val name: String,
    val family: Family,
    /** One or two plain sentences: what it does. */
    val doc: String,
    /** How the bytes are laid out, e.g. "0E  <LEDs|colour>". */
    val format: String,
    /** A template the band accepts (full instruction). */
    val bytes: ByteArray,
    /** "" when solid, else what is only partly known / needs care. */
    val caution: String = "",
    /**
     * False for controls that stop the program where they sit (flow control) — still insertable,
     * but they end the run, so they belong last.
     */
    val lightsOnItsOwn: Boolean = true,
) {
    enum class Family(val rawValue: String) {
        colour("Colour"),
        movement("Movement"),
        speed("Speed & clock"),
        effects("Built-in effects"),
        randomness("Randomness"),
        parameters("Engine parameters"),
        gradients("Gradients & sources"),
        flow("Timing & flow"),
        targeting("Targeting"),
        haptics("Vibration"),
        state("Reset & state");

        val blurb: String
            get() = when (this) {
                colour -> "Set which LEDs light and in what colour."
                movement -> "Move the colours around the five LEDs over time."
                speed -> "Set the motion clock — how fast everything advances."
                effects -> "Call one of the 58 effects stored inside the band."
                randomness -> "Make the band choose, so each play (or each band) differs."
                parameters -> "Write the engine's parameters directly — the raw knobs behind every effect."
                gradients -> "Define colour ramps and the per-LED sources that read them."
                flow -> "Pause, wait for a condition, branch — build multi-stage effects in one packet."
                targeting -> "Limit which bands act on the effect."
                haptics -> "Buzz the band's motor."
                state -> "Reset colours, save and restore them, re-initialise the engine."
            }
    }

    val id: String get() = "%02X".format(opcode) + name
    val hex: String get() = HexUtils.bytesToHex(bytes).uppercase()
}

object BandControls {
    /** The whole catalogue, grouped order (colour first, flow and targeting last). */
    val all: List<BandControl> = colour + movement + speed + effects + randomness + parameters +
        gradients + state + haptics + flow + targeting

    fun inFamily(f: BandControl.Family): List<BandControl> = all.filter { it.family == f }

    // MARK: Colour

    private val colour: List<BandControl>
        get() = listOf(
            BandControl(
                opcode = 0x0E, name = "Solid colour", family = BandControl.Family.colour,
                doc = "Light one colour. The top 3 bits of the byte pick the LEDs — all five, or one corner, or the centre — and the low 5 bits are the palette colour.",
                format = "0E  <LEDs(3) | colour(5)>", bytes = byteArrayOf(0x0E, 0xFB.toByte()),
            ),
            BandControl(
                opcode = 0x0F, name = "Per-LED colours", family = BandControl.Family.colour,
                doc = "Give the LEDs separate colours. The first byte's top 3 bits say how many colours follow (1 = centre only, 2 = centre + all corners, 5 = one per LED); each colour byte is a palette index.",
                format = "0F  <count(3)|colour0(5)>  colour1 … ", bytes = byteArrayOf(0x0F, 0xB5.toByte(), 0xB2.toByte(), 0xB9.toByte(), 0xB6.toByte(), 0xA4.toByte()),
            ),
            BandControl(
                opcode = 0x13, name = "Packed RGB", family = BandControl.Family.colour,
                doc = "Five LEDs at once, a coarse red/green/blue each: every byte is three 2-bit channels (0–3), scaled ×85.",
                format = "13  b0 b1 b2 b3 b4", bytes = byteArrayOf(0x13, 0x30, 0x0C, 0x03, 0x33, 0x15),
            ),
            BandControl(
                opcode = 0x60, name = "Quick colour (one zone)", family = BandControl.Family.colour,
                doc = "Light the centre or the corners from the opcode's own bits — a 1-byte colour with no operand. The low 3 bits are red/green/blue on or off.",
                format = "6x  (bit3 zone, bits0–2 = R G B)", bytes = byteArrayOf(0x64),
                caution = "Only the eight 6x colours; for anything else use Solid colour.",
            ),
        )

    // MARK: Movement

    private val movement: List<BandControl>
        get() = listOf(
            BandControl(
                opcode = 0x30, name = "Rotate", family = BandControl.Family.movement,
                doc = "The colours rotate one LED around the ring every hold-time.",
                format = "30", bytes = byteArrayOf(0x30),
            ),
            BandControl(
                opcode = 0x31, name = "Shuffle", family = BandControl.Family.movement,
                doc = "The colours jump to random LEDs every hold-time.",
                format = "31", bytes = byteArrayOf(0x31),
            ),
            BandControl(
                opcode = 0x10, name = "LED order", family = BandControl.Family.movement,
                doc = "Set which colour slot each of the five LEDs reads from — a fixed re-mapping of the face.",
                format = "10  m0 m1 m2 m3 m4  (each mod 5)", bytes = byteArrayOf(0x10, 0x00, 0x01, 0x02, 0x03, 0x04),
            ),
            BandControl(
                opcode = 0x7A, name = "LED mask", family = BandControl.Family.movement,
                doc = "Set which LEDs are allowed to light (the mask parameter). Bits select LEDs; it also sets how the brightness spreads.",
                format = "7A  mask", bytes = byteArrayOf(0x7A, 0x1F),
                caution = "Interacts with brightness; experiment with the preview.",
            ),
            BandControl(
                opcode = 0x7B, name = "Arrangement hold", family = BandControl.Family.movement,
                doc = "Set how long the colours hold before Rotate/Shuffle advances them (the arrangement hold-time).",
                format = "7B  hold", bytes = byteArrayOf(0x7B, 0x40),
            ),
        )

    // MARK: Speed & clock

    private val speed: List<BandControl>
        get() = listOf(
            BandControl(
                opcode = 0x09, name = "Restart clock", family = BandControl.Family.speed,
                doc = "Restart the motion clock from zero without changing its speed.",
                format = "09", bytes = byteArrayOf(0x09),
            ),
            BandControl(
                opcode = 0x0B, name = "Set clock", family = BandControl.Family.speed,
                doc = "Restart the motion clock at a chosen value — shift where in the cycle the effect begins.",
                format = "0B  value", bytes = byteArrayOf(0x0B, 0x00),
            ),
            BandControl(
                opcode = 0x0C, name = "Reset clock period", family = BandControl.Family.speed,
                doc = "Set the step period back to 100 ms and restart the clock at a value.",
                format = "0C  value", bytes = byteArrayOf(0x0C, 0x00),
            ),
            BandControl(
                opcode = 0xA0, name = "Reset clock (short)", family = BandControl.Family.speed,
                doc = "Same as Reset clock period, with the restart value baked into the opcode (A0–AF).",
                format = "Ax  (x = 0–15)", bytes = byteArrayOf(0xA0.toByte()),
            ),
            BandControl(
                opcode = 0x0D, name = "Random clock", family = BandControl.Family.speed,
                doc = "Start the motion clock at a random point and a random recent time — the effect begins mid-cycle, differently each play.",
                format = "0D", bytes = byteArrayOf(0x0D),
            ),
        )

    // MARK: Built-in effects

    private val effects: List<BandControl>
        get() = listOf(
            BandControl(
                opcode = 0x48, name = "Call built-in effect", family = BandControl.Family.effects,
                doc = "Run one of the band's 58 stored effects (ids 80–B9) — breathe, sparkle, the rainbows, the chases. Some use the colours you set before it; others bring their own. Pick the id after inserting.",
                format = "48  id", bytes = byteArrayOf(0x48, 0xA2.toByte()),
            ),
            BandControl(
                opcode = 0x4A, name = "Call built-in effect (+arg)", family = BandControl.Family.effects,
                doc = "Call a built-in effect and pass it one extra argument byte. Only a few effects read the argument.",
                format = "4A  id  arg", bytes = byteArrayOf(0x4A, 0xA2.toByte(), 0x00),
                caution = "What the argument does depends on the effect.",
            ),
        )

    // MARK: Randomness

    private val randomness: List<BandControl>
        get() = listOf(
            BandControl(
                opcode = 0x01, name = "Reseed random", family = BandControl.Family.randomness,
                doc = "Reseed the random generator. 00 reseeds from itself (different every play); FF reseeds from the band's Party ID, so every band sharing a party makes the same random choices and animates in lockstep; any other value is a fixed seed (every band identical).",
                format = "01  seed  (00 / FF / fixed)", bytes = byteArrayOf(0x01, 0x00),
            ),
            BandControl(
                opcode = 0x0A, name = "Pick from a list", family = BandControl.Family.randomness,
                doc = "Set a parameter to one of up to eight values, chosen at random (or by the per-band seed, or by a running counter). One packet, many looks.",
                format = "0A  param  count  v0 … vN", bytes = byteArrayOf(0x0A, 0x37, 0x03, 0x14, 0x28, 0x3C),
            ),
            BandControl(
                opcode = 0x22, name = "Random parameter", family = BandControl.Family.randomness,
                doc = "Set a parameter to a random value in a range [low, high].",
                format = "22  param  low  high", bytes = byteArrayOf(0x22, 0x37, 0x20, 0x80.toByte()),
            ),
            BandControl(
                opcode = 0x23, name = "Random parameter (stepped)", family = BandControl.Family.randomness,
                doc = "Set a parameter to a random value in a range, snapped to a multiple — random but tidy.",
                format = "23  param  low  high  step", bytes = byteArrayOf(0x23, 0x37, 0x20, 0x80.toByte(), 0x10),
            ),
        )

    // MARK: Engine parameters

    private val parameters: List<BandControl>
        get() = listOf(
            BandControl(
                opcode = 0xD0, name = "Set parameters", family = BandControl.Family.parameters,
                doc = "Write one or more engine parameters directly, starting at a chosen number. The low nibble of the opcode is how many values follow. This is the raw control behind motion, brightness, oscillators and sources — see the parameter map in the docs.",
                format = "Dx  first  v0 … vx", bytes = byteArrayOf(0xD0.toByte(), 0x37, 0xF4.toByte()),
            ),
            BandControl(
                opcode = 0xC0, name = "Set parameters (indirect)", family = BandControl.Family.parameters,
                doc = "Like Set parameters, but each value is written to the parameter whose NUMBER is held in another parameter — a pointer write, for effects that move their own targets.",
                format = "Cx  ptr  v0 … vx", bytes = byteArrayOf(0xC0.toByte(), 0x37, 0xF4.toByte()),
                caution = "Advanced: writes stop at the first pointer past the parameter file.",
            ),
            BandControl(
                opcode = 0x02, name = "Copy a parameter", family = BandControl.Family.parameters,
                doc = "Set one parameter equal to another's current value.",
                format = "02  dest  source", bytes = byteArrayOf(0x02, 0x37, 0x38),
            ),
            BandControl(
                opcode = 0x06, name = "Blend a parameter", family = BandControl.Family.parameters,
                doc = "Move a parameter halfway toward a value — a soft, repeatable approach.",
                format = "06  param  toward", bytes = byteArrayOf(0x06, 0x37, 0x80.toByte()),
            ),
            BandControl(
                opcode = 0x2E, name = "Nudge a parameter (wrap)", family = BandControl.Family.parameters,
                doc = "Add a signed amount to a parameter; the result wraps around 0–255.",
                format = "2E  param  delta", bytes = byteArrayOf(0x2E, 0x37, 0x08),
            ),
            BandControl(
                opcode = 0x2F, name = "Nudge a parameter (clamp)", family = BandControl.Family.parameters,
                doc = "Add a signed amount to a parameter; the result sticks at 0 or 255.",
                format = "2F  param  delta", bytes = byteArrayOf(0x2F, 0x37, 0x08),
            ),
            BandControl(
                opcode = 0x50, name = "Arguments / copy", family = BandControl.Family.parameters,
                doc = "Load a run of bytes into the argument registers, or copy them back out into parameters — the scratch space built-in effects pass values through.",
                format = "5x  byte0 … byteN", bytes = byteArrayOf(0x50, 0x00, 0x00),
                caution = "Advanced: paired with the built-in effects that read ARGS.",
            ),
        )

    // MARK: Gradients & sources

    private val gradients: List<BandControl>
        get() = listOf(
            BandControl(
                opcode = 0x12, name = "Gradient from palette", family = BandControl.Family.gradients,
                doc = "Define a colour ramp of up to three palette colours that a source can sweep across the LEDs.",
                format = "12  <count(low nibble)>  colour0 …", bytes = byteArrayOf(0x12, 0x03, 0x15, 0x19, 0x04),
            ),
            BandControl(
                opcode = 0x28, name = "Gradient from RGB", family = BandControl.Family.gradients,
                doc = "Define a colour ramp from raw RGB triples (3–9 bytes).",
                format = "28  n  data…", bytes = byteArrayOf(0x28, 0x06, 0xFF.toByte(), 0x00, 0x00, 0x00, 0x00, 0xFF.toByte()),
            ),
            BandControl(
                opcode = 0x29, name = "Gradient (palette, A/B)", family = BandControl.Family.gradients,
                doc = "Define one of the two palette-index gradients the sources can read (set bit 0x10 of n for the second).",
                format = "29  n  index…", bytes = byteArrayOf(0x29, 0x03, 0x15, 0x19, 0x04),
                caution = "Advanced: which source reads it depends on the LED source ids.",
            ),
        )

    // MARK: Reset & state

    private val state: List<BandControl>
        get() = listOf(
            BandControl(
                opcode = 0x24, name = "Clear colours", family = BandControl.Family.state,
                doc = "Reset the colour state; the centre goes black.",
                format = "24", bytes = byteArrayOf(0x24), lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0x26, name = "Defaults", family = BandControl.Family.state,
                doc = "Reset the engine's colour defaults; the centre goes black.",
                format = "26", bytes = byteArrayOf(0x26), lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0x27, name = "Engine init", family = BandControl.Family.state,
                doc = "Re-initialise the engine. Only acts on its exact signature; otherwise it is ignored.",
                format = "27  06 04 86", bytes = byteArrayOf(0x27, 0x06, 0x04, 0x86.toByte()), lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0x2C, name = "Save colours", family = BandControl.Family.state,
                doc = "Remember the five LED colours as they are now.",
                format = "2C", bytes = byteArrayOf(0x2C), lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0x2D, name = "Restore colours", family = BandControl.Family.state,
                doc = "Put the remembered colours back.",
                format = "2D", bytes = byteArrayOf(0x2D), lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0x20, name = "Resume now", family = BandControl.Family.state,
                doc = "Resume a paused program immediately, cancelling a pending wait.",
                format = "20", bytes = byteArrayOf(0x20), lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0x21, name = "Cancel wait", family = BandControl.Family.state,
                doc = "Cancel a pending wait without resuming.",
                format = "21", bytes = byteArrayOf(0x21), lightsOnItsOwn = false,
            ),
        )

    // MARK: Vibration

    private val haptics: List<BandControl>
        get() = listOf(
            BandControl(
                opcode = 0xB1, name = "Vibration pattern", family = BandControl.Family.haptics,
                doc = "Buzz the motor with one of the band's eleven stored patterns: B1 short tap, B2 double tap, B3 triple tap, B4 rising three, B5 six-tap burst, B6 short-long-short, B7 long swell, B8 pulsing swell, B9 / BA / BB one buzz of 150 / 350 / 700 ms. B0 stops the motor; BC–BF do nothing.",
                format = "Bx  (x = pattern 0–B)", bytes = byteArrayOf(0xB1.toByte()),
                caution = "Vibration is on by default on a band but can be switched off from the park app; a band with it off plays the lights only.",
            ),
            BandControl(
                opcode = 0xD2, name = "Any colour (RGB)", family = BandControl.Family.colour,
                doc = "A colour outside the 32-colour palette: write red, green, blue (each 00–7F) straight into a colour slot. Slot 1 starts at parameter 55, slot 2 at 58, then 5B, 5E, 61; several slots in a row go in one step (D5 55 r g b r g b). Put it after the colour step, which decides which LED shows which slot. Checked on the band's own firmware.",
                format = "D2  <55 + 3 × slot>  rr gg bb", bytes = byteArrayOf(0xD2.toByte(), 0x55, 0x7F, 0x20, 0x00),
            ),
            BandControl(
                opcode = 0x11, name = "Temporary brightness", family = BandControl.Family.colour,
                doc = "Not a vibration: sets the LED brightness level (0–3) for a while. The high nibble is the time, (n + 1) × 15 s; the low nibble is the level.",
                format = "11  <time(4) | level(4)>", bytes = byteArrayOf(0x11, 0x03),
                caution = "Applied by the band outside the effect engine, so the preview does not show it.",
            ),
        )

    // MARK: Timing & flow

    private val flow: List<BandControl>
        get() = listOf(
            BandControl(
                opcode = 0x14, name = "Store an effect on the band", family = BandControl.Family.flow,
                doc = "Keeps the 17 bytes after the key and id on the band as a stored effect; this packet plays nothing. A later packet runs it with 48 <id> like a built-in, so an effect can be longer than one packet. The id needs bit 5 or 6 set (60–7F is safe); up to 15 are kept, all under one key — storing with a different key wipes the others. Checked on the band's firmware: store, then call seven seconds later, and it plays.",
                format = "14  key  id  + 17 program bytes",
                bytes = byteArrayOf(0x14, 0x01, 0x60, 0x0E, 0xE4.toByte(), 0x30, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
                caution = "The preview cannot show a stored effect being called: the app does not know what a band has stored.",
                lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0x44, name = "Wait, then continue", family = BandControl.Family.flow,
                doc = "Hold what is showing, then carry on with the next instruction: one packet plays scene after scene. The byte counts double ticks of 0.1 s (44 05 = 1 s), whatever the speed setting. Everything after a wait has to sit in the first 19 program bytes. Checked on the band's firmware.",
                format = "44  n   (n × 0.2 s)", bytes = byteArrayOf(0x44, 0x08), lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0x45, name = "Wait, then loop", family = BandControl.Family.flow,
                doc = "Hold what is showing, then start the program again from the top: the last step of a looping scene sequence (the Lab's SCENES builds these). The byte counts double ticks of 0.1 s.",
                format = "45  n   (n × 0.2 s)", bytes = byteArrayOf(0x45, 0x08), lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0xF0, name = "Wait (short)", family = BandControl.Family.flow,
                doc = "Hold what is showing for 1–15 ticks of 0.1 s (the count is the opcode's low digit), then carry on.",
                format = "Fx", bytes = byteArrayOf(0xF4.toByte()), lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0x46, name = "Wait until a test holds", family = BandControl.Family.flow,
                doc = "Pause until the condition in the following test instruction becomes true, then continue at it. Pair it with a Condition.",
                format = "46  (followed by an 8x test)", bytes = byteArrayOf(0x46), lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0x80, name = "Condition (continue if…)", family = BandControl.Family.flow,
                doc = "Continue only if a test passes, otherwise stop the program. The opcode's low bits pick the test: equal, less-than, bits-set, or in-range. Bit 3 flips it to stop when true.",
                format = "8x  a  b  [c]", bytes = byteArrayOf(0x88.toByte(), 0x37, 0x80.toByte()),
                caution = "Advanced: operands are parameter numbers or literals.", lightsOnItsOwn = false,
            ),
        )

    // MARK: Targeting

    private val targeting: List<BandControl>
        get() = listOf(
            BandControl(
                opcode = 0x32, name = "Only this party (4-byte id)", family = BandControl.Family.targeting,
                doc = "Continue only on a band whose Party ID equals the four bytes you give (big-endian); every other band stops here and shows nothing. The Party ID groups a guest party, so this gates an effect to one party of bands at once.",
                format = "32  id0 id1 id2 id3  (big-endian)", bytes = byteArrayOf(0x32, 0x00, 0x00, 0x00, 0x00),
                caution = "A band's Party ID is assigned over a direct connection (it is 0 until then) and is NOT broadcast — it can't be read from a band's advertisements, so it cannot be used to pick a band out of the air passively.", lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0x33, name = "Only this party (2-byte id)", family = BandControl.Family.targeting,
                doc = "The shorter form — continue only on a band whose Party ID's low 16 bits match the two bytes you give (big-endian).",
                format = "33  id0 id1  (big-endian, low half)", bytes = byteArrayOf(0x33, 0x00, 0x00),
                caution = "Same Party ID as the 4-byte form; assigned over a connection, never broadcast.", lightsOnItsOwn = false,
            ),
            BandControl(
                opcode = 0xE1, name = "Channel marker", family = BandControl.Family.targeting,
                doc = "Not a program step but a record placed before the effect: bands that have latched this channel (1–3) act on the effect; it is de-duped for 5 seconds. Set it in WHO GETS IT above.",
                format = "E1 00 / E2 00 / E3 00", bytes = byteArrayOf(0xE1.toByte(), 0x00), lightsOnItsOwn = false,
            ),
        )
}
