package com.magicmaker.android.core

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Direct BLE GATT protocol, unlocked color palettes, and `animagictotl` sequence generator for
 * retail MagicBand+ hardware over the Amazon AMA / Alexa Gadgets GATT service (0xFE03).
 *
 * Pure Kotlin/JVM (no android.* imports) so it runs in JVM unit tests and mirrors
 * `ios/MagicMaker/Core/MagicBandDirectProtocol.swift`.
 */
object MagicBandDirectProtocol {
    // MARK: - BLE GATT UUIDs (AMA Service 0xFE03)

    const val AMA_SERVICE_UUID: String = "0000FE03-0000-1000-8000-00805F9B34FB"
    const val AMA_RX_CHAR_UUID: String = "F04EB177-3005-43A7-AC61-A390DDF83076" // Phone -> Band (Write, encrypted)
    const val AMA_TX_CHAR_UUID: String = "2BEEA05B-1879-4BB4-8A2F-72641F82420B" // Band -> Phone (Notify, encrypted)
    const val CCCD_UUID: String = "00002902-0000-1000-8000-00805F9B34FB"

    // MARK: - Namespaces & Directives

    const val NS_DISCOVERY: String = "Alexa.Discovery"
    const val NS_IN_PARK: String = "Custom.DisneyMagicBand.InPark"
    const val NS_ASSET: String = "Custom.DisneyMagicBand.Asset"
    const val NS_ANIMATION: String = "Custom.DisneyMagicBand.Animation"
    const val NS_SYSTEM: String = "Custom.DisneyMagicBand.System"

    const val DIR_DISCOVER: String = "Discover"
    const val EVT_DISCOVER_RESPONSE: String = "Discover.Response"
    const val EVT_APP_ID: String = "AppId"
    const val DIR_SET_PERSONALIZED_COLOR: String = "SetPersonalizedColor"
    const val DIR_GET_PERSONALIZED_COLOR: String = "GetPersonalizedColor"
    const val DIR_CUSTOMIZE_ASSET: String = "CustomizeAsset"
    const val DIR_PLAY_CUSTOM_ANIMATION: String = "PlayCustomAnimation"

    /** AMA BLE stream IDs verified against MagicBand+ 61.gbl firmware (`rx_decode` 0x36276 / `0x319bc`). */
    const val AMA_STREAM_CONTROL: Int = 0
    const val AMA_STREAM_GADGET: Int = 6

    /** AMA Stream 0 ControlEnvelope command IDs (`0x3755c` & `0x35270` in 61.gbl). */
    const val CMD_GET_DEVICE_INFORMATION: Int = 20
    const val CMD_GET_DEVICE_CONFIGURATION: Int = 21
    const val CMD_GET_DEVICE_FEATURES: Int = 28
    const val CMD_GET_FIRMWARE_INFORMATION: Int = 90
    const val CMD_GET_CENTRAL_INFORMATION: Int = 103

    /** AMA CentralInformation.Platform enum (`0x0adc7d` in 61.gbl). */
    const val PLATFORM_IOS: Int = 1
    const val PLATFORM_ANDROID: Int = 2

    /** Primary light-up theme swirl slots in MagicBand+ asset storage (slots 3, 4, 5). */
    val DEFAULT_THEME_SLOTS: List<Int> = listOf(3, 4, 5)

    // MARK: - Slot targets

    enum class AssetTarget(val label: String, val slotIds: List<Int>, val note: String) {
        DEFAULT_THEME("DEFAULT THEME (3-5)", listOf(3, 4, 5), "Primary light-up theme swirl slots"),
        SLOT_3("SLOT 3", listOf(3), "Theme swirl slot 3"),
        SLOT_4("SLOT 4", listOf(4), "Theme swirl slot 4"),
        SLOT_5("SLOT 5", listOf(5), "Theme swirl slot 5"),
        SLOT_0("SLOT 0 (WAKE)", listOf(0), "Power-on / wake spin slot"),
        SLOT_2("SLOT 2 (PAIRED)", listOf(2), "Connected / paired confirmation slot"),
        SLOT_6("SLOT 6 (SHOW A)", listOf(6), "Multi-LED theme slot 6"),
        SLOT_7("SLOT 7 (SHOW B)", listOf(7), "Multi-LED theme slot 7"),
    }

    // MARK: - Unlocked Color Palettes

    /** A 3-color palette (primary, secondary, accent) used for both SetPersonalizedColor and sequence generation. */
    data class ColorPalette(
        val id: String,
        val name: String,
        val category: String,
        val primary: RGB8,
        val secondary: RGB8,
        val accent: RGB8,
    ) {
        val colors: List<RGB8> get() = listOf(primary, secondary, accent)

        /** 9 bytes written to `ledfx_rgb` by `SetPersonalizedColor`. */
        val personalizedBytes: ByteArray
            get() = byteArrayOf(
                primary.r.toByte(), primary.g.toByte(), primary.b.toByte(),
                secondary.r.toByte(), secondary.g.toByte(), secondary.b.toByte(),
                accent.r.toByte(), accent.g.toByte(), accent.b.toByte(),
            )
    }

    /** Every unlocked color palette (classic, park themes, seasonal, character, and special editions). */
    val PALETTES: List<ColorPalette> = listOf(
        ColorPalette("classic_cyan", "Classic Cyan", "CLASSIC", RGB8(0, 210, 255), RGB8(0, 80, 255), RGB8(180, 245, 255)),
        ColorPalette("sorcerer", "Sorcerer Mickey", "CLASSIC", RGB8(20, 60, 255), RGB8(255, 200, 0), RGB8(220, 20, 40)),
        ColorPalette("enchanted_rainbow", "Enchanted Rainbow", "CLASSIC", RGB8(255, 30, 60), RGB8(30, 220, 90), RGB8(40, 120, 255)),
        ColorPalette("figment", "Figment Spark", "PARK", RGB8(160, 40, 255), RGB8(255, 130, 0), RGB8(255, 220, 40)),
        ColorPalette("haunted", "Haunted Mansion", "PARK", RGB8(40, 255, 110), RGB8(130, 20, 220), RGB8(0, 190, 160)),
        ColorPalette("epcot_prism", "EPCOT Prism", "PARK", RGB8(0, 230, 255), RGB8(255, 40, 200), RGB8(255, 210, 40)),
        ColorPalette("tiki_tropical", "Tiki Tropical", "PARK", RGB8(0, 220, 170), RGB8(255, 110, 20), RGB8(255, 215, 0)),
        ColorPalette("main_street", "Main Street Gold", "PARK", RGB8(255, 190, 50), RGB8(255, 240, 190), RGB8(255, 110, 30)),
        ColorPalette("jedi_saber", "Jedi Saber", "GALAXY", RGB8(0, 140, 255), RGB8(40, 255, 90), RGB8(190, 240, 255)),
        ColorPalette("sith_crimson", "Sith Crimson", "GALAXY", RGB8(255, 10, 15), RGB8(180, 0, 40), RGB8(255, 90, 30)),
        ColorPalette("ahsoka_nebula", "Galaxy Nebula", "GALAXY", RGB8(140, 60, 255), RGB8(0, 200, 255), RGB8(255, 80, 190)),
        ColorPalette("frozen_ice", "Frozen Ice", "CHARACTER", RGB8(100, 220, 255), RGB8(210, 245, 255), RGB8(60, 110, 255)),
        ColorPalette("enchanted_rose", "Enchanted Rose", "CHARACTER", RGB8(255, 30, 110), RGB8(255, 160, 200), RGB8(255, 200, 40)),
        ColorPalette("princess_aurora", "Royal Aurora", "CHARACTER", RGB8(255, 70, 170), RGB8(80, 170, 255), RGB8(255, 225, 140)),
        ColorPalette("villains_toxic", "Villains Toxic", "CHARACTER", RGB8(140, 255, 0), RGB8(150, 0, 230), RGB8(255, 0, 90)),
        ColorPalette("pixar_ball", "Pixar Luxo", "CHARACTER", RGB8(255, 210, 0), RGB8(0, 130, 255), RGB8(255, 35, 35)),
        ColorPalette("holiday_festive", "Holiday Festive", "SEASONAL", RGB8(255, 20, 25), RGB8(20, 230, 50), RGB8(255, 210, 80)),
        ColorPalette("pride_spectrum", "Pride Spectrum", "SEASONAL", RGB8(255, 45, 85), RGB8(255, 205, 0), RGB8(90, 140, 255)),
    )

    // MARK: - Sequence Styles & Generator

    enum class SequenceStyle(val label: String, val note: String) {
        SWIRL("SWIRL", "Smooth 12-frame ring rotation matching the band's default theme"),
        BREATHE("BREATHE", "Soft breathing fade across primary, secondary, and accent"),
        COMET("COMET", "Bright comet chasing around the 4 corners with a glowing centre"),
        PULSE("PULSE", "Rhythmic dual-zone centre/corners pulse"),
        SPARKLE("SPARKLE", "Twinkling starlight bursts across all 5 LEDs"),
        DUAL_SPIN("DUAL SPIN", "Two opposing colours spinning around the ring"),
        RAINBOW_WHEEL("SPECTRUM", "Full-hue rotating wheel tinted by your palette"),
        SOLID_GLOW("SOLID", "Clean ramp-in steady glow in your palette"),
        FROM_LAB("FROM LAB", "Converts your current Lab effect directly into a band sequence"),
    }

    /**
     * Generates an `animagictotl` frame sequence (always <= [Animagictotl.MAX_CUSTOM_ASSET_FRAMES] frames
     * and <= [Animagictotl.MAX_CUSTOM_ASSET_BYTES] bytes).
     */
    fun generateSequence(
        palette: ColorPalette,
        style: SequenceStyle,
        speedMs: Int = 130,
        labHex: String = "",
    ): List<AnimagictotlFrame> {
        val step: Int = max(50, min(600, speedMs))
        val c0: RGB8 = palette.primary
        val c1: RGB8 = palette.secondary
        val c2: RGB8 = palette.accent

        if (style == SequenceStyle.FROM_LAB && labHex.isNotBlank()) {
            val fromLab: List<AnimagictotlFrame>? = framesFromLabHex(labHex)
            if (fromLab != null && fromLab.isNotEmpty()) return fromLab
        }

        val frames: List<AnimagictotlFrame> = when (style) {
            SequenceStyle.SWIRL, SequenceStyle.FROM_LAB -> buildSwirl(c0, c1, c2, step)
            SequenceStyle.BREATHE -> buildBreathe(c0, c1, c2, step)
            SequenceStyle.COMET -> buildComet(c0, c1, c2, step)
            SequenceStyle.PULSE -> buildPulse(c0, c1, c2, step)
            SequenceStyle.SPARKLE -> buildSparkle(c0, c1, c2, step)
            SequenceStyle.DUAL_SPIN -> buildDualSpin(c0, c1, c2, step)
            SequenceStyle.RAINBOW_WHEEL -> buildSpectrum(c0, c1, c2, step)
            SequenceStyle.SOLID_GLOW -> buildSolidGlow(c0, c1, c2, step)
        }
        return clampFrames(frames)
    }

    /**
     * Converts a Lab E9 effect hex string into a valid MagicBand+ `animagictotl` frame list
     * (<= 31 frames / <= 750 bytes) using [BandFrameGenerator].
     */
    fun framesFromLabHex(hex: String): List<AnimagictotlFrame>? {
        val tl: BandTimeline = BandFrameGenerator.timeline(hex) ?: return null
        val raw = ArrayList<AnimagictotlFrame>(tl.main.size + 4)
        for (f in tl.main) {
            val leds: List<RGB8> = (0 until 5).map { idx ->
                val rgb: BandRGB = f.leds.getOrElse(idx) { BandRGB.off }
                RGB8(rgb.r, rgb.g, rgb.b)
            }
            raw.add(AnimagictotlFrame(max(30, f.durationMs), leds))
        }
        if (raw.isEmpty()) return null
        // Coalesce adjacent identical frames so long holds stay compact.
        val coalesced = ArrayList<AnimagictotlFrame>(raw.size)
        for (f in raw) {
            val last: AnimagictotlFrame? = coalesced.lastOrNull()
            if (last != null && last.leds == f.leds) {
                coalesced[coalesced.lastIndex] = last.copy(durationMs = min(10_000, last.durationMs + f.durationMs))
            } else {
                coalesced.add(f)
            }
        }
        return clampFrames(coalesced)
    }

    private fun clampFrames(frames: List<AnimagictotlFrame>): List<AnimagictotlFrame> {
        if (frames.size <= Animagictotl.MAX_CUSTOM_ASSET_FRAMES) return frames
        val limit: Int = Animagictotl.MAX_CUSTOM_ASSET_FRAMES
        val out = ArrayList<AnimagictotlFrame>(limit)
        val stride: Double = frames.size.toDouble() / limit.toDouble()
        for (i in 0 until limit) {
            val idx: Int = min(frames.size - 1, (i * stride).toInt())
            out.add(frames[idx])
        }
        return out
    }

    // LED layout in animagictotl: [0]=centre, [1..4]=ring corners around the face.
    private fun buildSwirl(c0: RGB8, c1: RGB8, c2: RGB8, step: Int): List<AnimagictotlFrame> {
        val count = 12
        return (0 until count).map { k ->
            val phase: Double = k.toDouble() / count.toDouble()
            val centre: RGB8 = lerp(c0, c2, 0.5 - 0.5 * cos(phase * 2.0 * PI))
            val ring: List<RGB8> = (0 until 4).map { pos ->
                val p: Double = ((phase * 4.0) + pos.toDouble()) % 4.0
                when {
                    p < 1.33 -> lerp(c0, c1, p / 1.33)
                    p < 2.66 -> lerp(c1, c2, (p - 1.33) / 1.33)
                    else -> lerp(c2, c0, (p - 2.66) / 1.34)
                }
            }
            AnimagictotlFrame(step, listOf(centre, ring[0], ring[1], ring[2], ring[3]))
        }
    }

    private fun buildBreathe(c0: RGB8, c1: RGB8, c2: RGB8, step: Int): List<AnimagictotlFrame> {
        val count = 16
        return (0 until count).map { k ->
            val t: Double = k.toDouble() / count.toDouble()
            val level: Double = 0.15 + 0.85 * (0.5 - 0.5 * cos(t * 2.0 * PI))
            val body: RGB8 = scale(if (t < 0.5) lerp(c0, c1, t * 2.0) else lerp(c1, c0, (t - 0.5) * 2.0), level)
            val centre: RGB8 = scale(lerp(c2, c0, 0.5 + 0.5 * sin(t * 2.0 * PI)), level)
            AnimagictotlFrame(step, listOf(centre, body, body, body, body))
        }
    }

    private fun buildComet(c0: RGB8, c1: RGB8, c2: RGB8, step: Int): List<AnimagictotlFrame> {
        val count = 12
        return (0 until count).map { k ->
            val head: Int = k % 4
            val leds = ArrayList<RGB8>(5)
            leds.add(scale(c2, 0.45 + 0.55 * (0.5 - 0.5 * cos(k * 2.0 * PI / count))))
            for (pos in 0 until 4) {
                val dist: Int = (head - pos + 4) % 4
                val col: RGB8 = when (dist) {
                    0 -> c0
                    1 -> scale(lerp(c0, c1, 0.5), 0.72)
                    2 -> scale(c1, 0.35)
                    else -> scale(c1, 0.10)
                }
                leds.add(col)
            }
            AnimagictotlFrame(step, leds)
        }
    }

    private fun buildPulse(c0: RGB8, c1: RGB8, c2: RGB8, step: Int): List<AnimagictotlFrame> {
        val count = 12
        return (0 until count).map { k ->
            val a: Double = 0.5 - 0.5 * cos(k * 2.0 * PI / count)
            val b: Double = 1.0 - a
            val centre: RGB8 = lerp(scale(c2, 0.25), c0, a)
            val corner: RGB8 = lerp(scale(c0, 0.2), c1, b)
            AnimagictotlFrame(step, listOf(centre, corner, corner, corner, corner))
        }
    }

    private fun buildSparkle(c0: RGB8, c1: RGB8, c2: RGB8, step: Int): List<AnimagictotlFrame> {
        val pattern = intArrayOf(0, 2, 4, 1, 3, 2, 0, 3, 1, 4, 0, 2, 3, 1)
        return pattern.indices.map { k ->
            val litA: Int = pattern[k]
            val litB: Int = pattern[(k + 5) % pattern.size]
            val leds: List<RGB8> = (0 until 5).map { idx ->
                when (idx) {
                    litA -> c2
                    litB -> c0
                    else -> scale(c1, 0.22)
                }
            }
            AnimagictotlFrame(max(70, step), leds)
        }
    }

    private fun buildDualSpin(c0: RGB8, c1: RGB8, c2: RGB8, step: Int): List<AnimagictotlFrame> {
        val count = 8
        return (0 until count).map { k ->
            val rot: Int = k % 4
            val ring: List<RGB8> = (0 until 4).map { pos ->
                if (((pos + rot) and 1) == 0) c0 else c1
            }
            val centre: RGB8 = if ((k and 1) == 0) c2 else lerp(c0, c1, 0.5)
            AnimagictotlFrame(step, listOf(centre, ring[0], ring[1], ring[2], ring[3]))
        }
    }

    private fun buildSpectrum(c0: RGB8, c1: RGB8, c2: RGB8, step: Int): List<AnimagictotlFrame> {
        val stops: List<RGB8> = listOf(
            c0,
            RGB8(255, 60, 60),
            RGB8(255, 200, 0),
            c1,
            RGB8(0, 220, 140),
            RGB8(0, 150, 255),
            c2,
            RGB8(180, 50, 255),
        )
        val count = 16
        return (0 until count).map { k ->
            val leds: List<RGB8> = (0 until 5).map { idx ->
                val pos: Double = ((k.toDouble() / count.toDouble()) * stops.size + idx * 1.1) % stops.size
                val i0: Int = pos.toInt() % stops.size
                val i1: Int = (i0 + 1) % stops.size
                lerp(stops[i0], stops[i1], pos - pos.toInt())
            }
            AnimagictotlFrame(step, leds)
        }
    }

    private fun buildSolidGlow(c0: RGB8, c1: RGB8, c2: RGB8, step: Int): List<AnimagictotlFrame> {
        val ramp = doubleArrayOf(0.25, 0.60, 0.90, 1.0, 1.0, 0.80, 0.45, 0.15)
        return ramp.mapIndexed { idx, lvl ->
            val dur: Int = if (idx == 3 || idx == 4) max(400, step * 4) else step
            AnimagictotlFrame(
                dur,
                listOf(
                    scale(c2, lvl),
                    scale(c0, lvl),
                    scale(c1, lvl),
                    scale(c0, lvl),
                    scale(c1, lvl),
                ),
            )
        }
    }

    private fun lerp(a: RGB8, b: RGB8, t: Double): RGB8 {
        val f: Double = max(0.0, min(1.0, t))
        return RGB8(
            (a.r + (b.r - a.r) * f).roundToInt().coerceIn(0, 255),
            (a.g + (b.g - a.g) * f).roundToInt().coerceIn(0, 255),
            (a.b + (b.b - a.b) * f).roundToInt().coerceIn(0, 255),
        )
    }

    private fun scale(c: RGB8, factor: Double): RGB8 {
        val f: Double = max(0.0, min(1.0, factor))
        return RGB8(
            (c.r * f).roundToInt().coerceIn(0, 255),
            (c.g * f).roundToInt().coerceIn(0, 255),
            (c.b * f).roundToInt().coerceIn(0, 255),
        )
    }

    // MARK: - Directive & Nanopb Builders

    /** Nanopb payload for `Custom.DisneyMagicBand.InPark / SetPersonalizedColor` (9 uint32 fields, tags 1..9). */
    fun encodeSetPersonalizedColorPayload(c1: RGB8, c2: RGB8, c3: RGB8): ByteArray {
        val pb = ProtoWriter()
        pb.writeVarintField(1, c1.r)
        pb.writeVarintField(2, c1.g)
        pb.writeVarintField(3, c1.b)
        pb.writeVarintField(4, c2.r)
        pb.writeVarintField(5, c2.g)
        pb.writeVarintField(6, c2.b)
        pb.writeVarintField(7, c3.r)
        pb.writeVarintField(8, c3.g)
        pb.writeVarintField(9, c3.b)
        return pb.toByteArray()
    }

    /** Nanopb payload for `Custom.DisneyMagicBand.Asset / CustomizeAsset` (tags 1=type(0), 2=assetId, 3=animBytes). */
    fun encodeCustomizeAssetPayload(assetId: Int, animBytes: ByteArray): ByteArray {
        require(assetId in 0..127) { "assetId out of range (0..127): $assetId" }
        require(animBytes.size <= Animagictotl.MAX_CUSTOM_ASSET_BYTES) {
            "animagictotl payload exceeds ${Animagictotl.MAX_CUSTOM_ASSET_BYTES} bytes (${animBytes.size})"
        }
        val pb = ProtoWriter()
        pb.writeVarintField(1, 0) // asset_type = LED
        pb.writeVarintField(2, assetId)
        pb.writeBytesField(3, animBytes)
        return pb.toByteArray()
    }

    /** Nanopb payload for `Custom.DisneyMagicBand.Animation / PlayCustomAnimation`. */
    fun encodePlayCustomAnimationPayload(
        animBytes: ByteArray,
        delayMs: Int = 0,
        priority: Int = 0,
        loopCount: Int = 2,
    ): ByteArray {
        val pb = ProtoWriter()
        pb.writeVarintField(1, 0) // asset_type = LED
        pb.writeVarintField(2, max(0, delayMs))
        pb.writeVarintField(3, max(0, priority))
        pb.writeVarintField(4, max(1, loopCount))
        pb.writeBytesField(5, animBytes)
        return pb.toByteArray()
    }

    fun newHexId(): String {
        val sb = StringBuilder(32)
        repeat(16) { sb.append(String.format("%02x", (0..255).random())) }
        return sb.toString()
    }

    /** Base64 of [bytes], with a line feed after every 76 characters and at the end. */
    fun base64Mime(bytes: ByteArray): String {
        val b64: String = java.util.Base64.getEncoder().encodeToString(bytes)
        if (b64.isEmpty()) return "\n"
        val out = StringBuilder()
        var idx = 0
        while (idx < b64.length) {
            val end: Int = min(idx + 76, b64.length)
            out.append(b64, idx, end)
            out.append('\n')
            idx = end
        }
        return out.toString()
    }

    /** The custom-directive payload text: {"data":<base64>} with the base64 unquoted. */
    fun jsonDataPayload(inner: ByteArray): ByteArray =
        ("{\"data\":" + base64Mime(inner) + "}").toByteArray(Charsets.UTF_8)

    private fun headerBytes(namespace: String, name: String): ByteArray {
        val header = ProtoWriter()
        header.writeStringField(1, namespace)
        header.writeStringField(2, name)
        header.writeStringField(3, newHexId()) // messageId
        header.writeStringField(4, newHexId()) // correlationToken
        header.writeStringField(5, "3.0")      // payloadVersion
        return header.toByteArray()
    }

    /** Builds a custom directive: { 1: header, 2: endpoint{1:serial}, 3: {"data":base64} }. */
    fun buildDirectiveEnvelope(
        namespace: String,
        name: String,
        endpointSerial: String,
        innerProtobuf: ByteArray,
    ): ByteArray {
        val env = ProtoWriter()
        env.writeBytesField(1, headerBytes(namespace, name))
        val ep = ProtoWriter()
        ep.writeStringField(1, endpointSerial)
        env.writeBytesField(2, ep.toByteArray())
        if (innerProtobuf.isNotEmpty()) {
            env.writeBytesField(3, jsonDataPayload(innerProtobuf))
        }
        return env.toByteArray()
    }

    fun buildSetPersonalizedColorDirective(palette: ColorPalette, serial: String): ByteArray =
        buildDirectiveEnvelope(
            namespace = NS_IN_PARK,
            name = DIR_SET_PERSONALIZED_COLOR,
            endpointSerial = serial,
            innerProtobuf = encodeSetPersonalizedColorPayload(palette.primary, palette.secondary, palette.accent),
        )

    fun buildGetPersonalizedColorDirective(serial: String): ByteArray =
        buildDirectiveEnvelope(
            namespace = NS_IN_PARK,
            name = DIR_GET_PERSONALIZED_COLOR,
            endpointSerial = serial,
            innerProtobuf = ByteArray(0),
        )

    fun buildCustomizeAssetDirective(assetId: Int, frames: List<AnimagictotlFrame>, serial: String): ByteArray {
        val anim: ByteArray = Animagictotl.encode(clampFrames(frames))
        return buildDirectiveEnvelope(
            namespace = NS_ASSET,
            name = DIR_CUSTOMIZE_ASSET,
            endpointSerial = serial,
            innerProtobuf = encodeCustomizeAssetPayload(assetId, anim),
        )
    }

    fun buildPlayCustomAnimationDirective(
        frames: List<AnimagictotlFrame>,
        serial: String,
        loopCount: Int = 2,
    ): ByteArray {
        val anim: ByteArray = Animagictotl.encode(clampFrames(frames))
        return buildDirectiveEnvelope(
            namespace = NS_ANIMATION,
            name = DIR_PLAY_CUSTOM_ANIMATION,
            endpointSerial = serial,
            innerProtobuf = encodePlayCustomAnimationPayload(anim, loopCount = loopCount),
        )
    }

    /** Builds the Alexa.Discovery / Discover directive: no endpoint, payload { 1: { 1: { 1: token } } }. */
    fun buildDiscoverDirective(): ByteArray {
        val token = newHexId()
        val l1 = ProtoWriter(); l1.writeStringField(1, token)
        val l2 = ProtoWriter(); l2.writeBytesField(1, l1.toByteArray())
        val payload = ProtoWriter(); payload.writeBytesField(1, l2.toByteArray())

        val env = ProtoWriter()
        env.writeBytesField(1, headerBytes(NS_DISCOVERY, DIR_DISCOVER))
        env.writeBytesField(3, payload.toByteArray())
        return env.toByteArray()
    }

    // MARK: - AMA Version Exchange & Stream 0 ControlEnvelope (verified against 61.gbl)

    data class AmaVersionInfo(
        val major: Int,
        val minor: Int,
        val packetSize: Int,
        val maxTransactionSize: Int,
    )

    /** Parses the 20-byte AMA transport version packet (`FE 03 03 00 <pktSize:u16be> <maxTx:u16be> ...`). */
    fun parseAmaVersionPacket(packet: ByteArray): AmaVersionInfo? {
        if (packet.size < 8) return null
        if ((packet[0].toInt() and 0xFF) != 0xFE || (packet[1].toInt() and 0xFF) != 0x03) return null
        val major: Int = packet[2].toInt() and 0xFF
        val minor: Int = packet[3].toInt() and 0xFF
        val pktSize: Int = ((packet[4].toInt() and 0xFF) shl 8) or (packet[5].toInt() and 0xFF)
        val maxTx: Int = ((packet[6].toInt() and 0xFF) shl 8) or (packet[7].toInt() and 0xFF)
        return AmaVersionInfo(major, minor, pktSize, maxTx)
    }

    /** Builds a Stream 0 AMA ControlEnvelope request: field 1 only (the command id), no submessage. */
    fun buildControlCommand(command: Int): ByteArray {
        val pb = ProtoWriter()
        pb.writeVarintField(1, command)
        return pb.toByteArray()
    }

    fun buildGetDeviceInformationControl(): ByteArray = buildControlCommand(CMD_GET_DEVICE_INFORMATION)

    fun buildGetDeviceFeaturesControl(): ByteArray = buildControlCommand(CMD_GET_DEVICE_FEATURES)

    fun buildGetFirmwareInformationControl(): ByteArray = buildControlCommand(CMD_GET_FIRMWARE_INFORMATION)

    /**
     * Builds the Stream 0 `ControlEnvelope` response to `GET_CENTRAL_INFORMATION` (103),
     * matching `0x34fc8` (`ama_gateway_platform_handler`) and nanopb `0x0adc7d`:
     *   ControlEnvelope { command = 103 (1), response = Response { error_code = 0 (1), central_information = { name (1), platform (2) } (13) } (9) }
     */
    fun buildCentralInformationResponse(name: String = "MagicMaker", platform: Int = PLATFORM_ANDROID): ByteArray {
        val safeName: String = name.take(31)
        val central = ProtoWriter()
        central.writeStringField(1, safeName)
        central.writeVarintField(2, platform)

        val resp = ProtoWriter()
        resp.writeVarintField(1, 0) // ErrorCode.SUCCESS
        resp.writeBytesField(13, central.toByteArray())

        val env = ProtoWriter()
        env.writeVarintField(1, CMD_GET_CENTRAL_INFORMATION)
        env.writeBytesField(9, resp.toByteArray())
        return env.toByteArray()
    }

    data class ControlMessage(
        val command: Int,
        val isResponse: Boolean,
        val errorCode: Int = 0,
        val deviceSerial: String = "",
        val deviceName: String = "",
    )

    /** Parses an incoming Stream 0 `ControlEnvelope` (either a command from the band or a response). */
    fun parseControlEnvelope(data: ByteArray): ControlMessage? {
        var command = -1
        var responseBytes: ByteArray? = null
        val r = ProtoReader(data)
        while (r.hasMore()) {
            val tag: Int = r.readTag() ?: break
            val field: Int = tag ushr 3
            val wire: Int = tag and 7
            if (field == 1 && wire == 0) {
                command = (r.readVarint() ?: break).toInt()
            } else if (field == 9 && wire == 2) {
                responseBytes = r.readBytes() ?: break
            } else {
                if (!r.skip(wire)) break
            }
        }
        if (command < 0) return null
        val rb: ByteArray = responseBytes ?: return ControlMessage(command = command, isResponse = false)
        var errorCode = 0
        var devInfoBytes: ByteArray? = null
        val rr = ProtoReader(rb)
        while (rr.hasMore()) {
            val tag: Int = rr.readTag() ?: break
            val field: Int = tag ushr 3
            val wire: Int = tag and 7
            if (field == 1 && wire == 0) {
                errorCode = (rr.readVarint() ?: break).toInt()
            } else if (field == 3 && wire == 2) {
                devInfoBytes = rr.readBytes() ?: break
            } else {
                if (!rr.skip(wire)) break
            }
        }
        var serial = ""
        var name = ""
        if (devInfoBytes != null) {
            val dr = ProtoReader(devInfoBytes)
            while (dr.hasMore()) {
                val tag: Int = dr.readTag() ?: break
                val field: Int = tag ushr 3
                val wire: Int = tag and 7
                if (wire == 2) {
                    val s: String = (dr.readBytes() ?: break).toString(Charsets.UTF_8)
                    if (field == 1) serial = s
                    else if (field == 2) name = s
                } else {
                    if (!dr.skip(wire)) break
                }
            }
        }
        return ControlMessage(
            command = command,
            isResponse = true,
            errorCode = errorCode,
            deviceSerial = serial,
            deviceName = name,
        )
    }

    /** 6-byte AMA transport ACK/NACK packet matching `0x367a0` in 61.gbl. */
    fun buildAmaAck(streamId: Int, txnId: Int, success: Boolean = true): ByteArray = byteArrayOf(
        (((streamId and 0x0F) shl 4) or (txnId and 0x0F)).toByte(),
        (if (success) 0x0E else 0x0C).toByte(),
        0x00,
        0x02,
        0x01,
        (if (success) 0x00 else 0x01).toByte(),
    )

    // MARK: - AMA BLE Transport Framing (verified against 61.gbl rx_decode & ama_serializer_process)

    /**
     * Splits an AMA payload on [streamId] (0 = Control, 6 = Alexa Gadgets) into BLE writes
     * respecting [maxWriteBytes].
     */
    fun frameAmaPacket(
        streamId: Int,
        payload: ByteArray,
        appId: Int = 0,
        transaction: Int = 0,
        maxWriteBytes: Int = 20,
        requestAck: Boolean = false,
    ): List<ByteArray> {
        val mtu: Int = max(20, maxWriteBytes)
        // byte 0 low nibble = appId<<2 | transaction (the handshake uses app 0, transaction 0).
        val b0Low: Int = ((appId and 0x3) shl 2) or (transaction and 0x3)
        val totalLen: Int = payload.size
        val ackFlag: Int = if (requestAck) 0x02 else 0x00
        val out = ArrayList<ByteArray>()
        var offset = 0
        var seq = 0

        while (offset < totalLen || out.isEmpty()) {
            val isFirst: Boolean = (offset == 0)
            val baseHeaderSize: Int = if (isFirst) 5 else 2
            val remaining: Int = totalLen - offset
            // Decide 1-byte vs 2-byte chunk length
            val maxSingleByteChunk: Int = min(255, mtu - baseHeaderSize - 1)
            val useExt: Boolean = remaining > 255 && (mtu - baseHeaderSize - 2) > 255
            val lenFieldSize: Int = if (useExt) 2 else 1
            val maxChunk: Int = if (useExt) mtu - baseHeaderSize - 2 else max(1, maxSingleByteChunk)
            val chunkLen: Int = min(remaining, maxChunk)
            val isLast: Boolean = (offset + chunkLen >= totalLen)
            val txnType: Int = when {
                isFirst -> 0x00 // INITIAL (also used for single-packet transactions)
                isLast -> 0x08  // FINAL
                else -> 0x04    // CONTINUE
            }
            val extFlag: Int = if (useExt) 0x01 else 0x00
            val pkt = ByteArray(baseHeaderSize + lenFieldSize + chunkLen)
            var p = 0
            pkt[p++] = (((streamId and 0x0F) shl 4) or b0Low).toByte()
            pkt[p++] = (((seq and 0x0F) shl 4) or txnType or ackFlag or extFlag).toByte()
            if (isFirst) {
                pkt[p++] = 0x00
                pkt[p++] = ((totalLen ushr 8) and 0xFF).toByte()
                pkt[p++] = (totalLen and 0xFF).toByte()
            }
            if (useExt) {
                pkt[p++] = ((chunkLen ushr 8) and 0xFF).toByte()
                pkt[p++] = (chunkLen and 0xFF).toByte()
            } else {
                pkt[p++] = (chunkLen and 0xFF).toByte()
            }
            if (chunkLen > 0) {
                System.arraycopy(payload, offset, pkt, p, chunkLen)
            }
            out.add(pkt)
            offset += chunkLen
            seq = (seq + 1) and 0x0F
            if (totalLen == 0) break
        }
        return out
    }

    /** Convenience wrapper framing an Alexa Gadgets payload on Stream 6 ([AMA_STREAM_GADGET]). */
    fun frameAmaGadget(
        payload: ByteArray,
        appId: Int = 0,
        transaction: Int = 0,
        maxWriteBytes: Int = 20,
        requestAck: Boolean = false,
    ): List<ByteArray> = frameAmaPacket(AMA_STREAM_GADGET, payload, appId, transaction, maxWriteBytes, requestAck)

    /** Convenience wrapper framing a ControlEnvelope payload on Stream 0 ([AMA_STREAM_CONTROL]). */
    fun frameAmaControl(
        payload: ByteArray,
        appId: Int = 0,
        transaction: Int = 0,
        maxWriteBytes: Int = 20,
        requestAck: Boolean = false,
    ): List<ByteArray> = frameAmaPacket(AMA_STREAM_CONTROL, payload, appId, transaction, maxWriteBytes, requestAck)

    // MARK: - Incoming Multi-Stream AMA Reassembler & Response Decoder

    data class AmaFrame(
        val streamId: Int,
        val txnId: Int,
        val ackRequested: Boolean,
        val payload: ByteArray,
    )

    data class IncomingEvent(
        val namespace: String,
        val name: String,
        val innerProtobuf: ByteArray,
    )

    /** Stateful per-stream reassembler for notifications arriving on AMA TX (`2BEEA05B-...`). */
    class AmaStreamReassembler {
        private class StreamBuf {
            var activeTxn: Int = -1
            var expectedTotal: Int = 0
            var ackRequested: Boolean = false
            var buf: ByteArray = ByteArray(0)
            var filled: Int = 0

            fun reset() {
                activeTxn = -1
                expectedTotal = 0
                ackRequested = false
                buf = ByteArray(0)
                filled = 0
            }
        }

        private val streams = HashMap<Int, StreamBuf>()

        fun reset() {
            streams.clear()
        }

        /** Feeds one BLE notification packet; returns a complete [AmaFrame] (Stream 0, 6, or 7) when finished. */
        fun feed(packet: ByteArray): AmaFrame? {
            if (packet.size < 3) return null
            val b0: Int = packet[0].toInt() and 0xFF
            val b1: Int = packet[1].toInt() and 0xFF
            // Ignore 20-byte AMA version exchange packets (handled separately via parseAmaVersionPacket).
            if (b0 == 0xFE && b1 == 0x03) return null
            val streamId: Int = (b0 ushr 4) and 0x0F
            if (streamId != AMA_STREAM_CONTROL && streamId != AMA_STREAM_GADGET && streamId != 7) return null
            val txnId: Int = b0 and 0x0F
            val txnType: Int = b1 and 0x0C
            val ackReq: Boolean = (b1 and 0x02) != 0
            val extLen: Boolean = (b1 and 0x01) != 0
            if (txnType == 0x0C) return null // CONTROL/ACK frame

            val st: StreamBuf = streams.getOrPut(streamId) { StreamBuf() }
            var pos = 2
            if (txnType == 0x00) { // INITIAL
                if (packet.size < 5) return null
                val total: Int = ((packet[3].toInt() and 0xFF) shl 8) or (packet[4].toInt() and 0xFF)
                if (total <= 0 || total > 8192) {
                    st.reset()
                    return null
                }
                st.activeTxn = txnId
                st.expectedTotal = total
                st.ackRequested = ackReq
                st.buf = ByteArray(total)
                st.filled = 0
                pos = 5
            } else if (txnId != st.activeTxn || st.expectedTotal <= 0) {
                return null
            } else if (ackReq) {
                st.ackRequested = true
            }

            val chunkLen: Int = if (extLen) {
                if (pos + 2 > packet.size) return null
                val v: Int = ((packet[pos].toInt() and 0xFF) shl 8) or (packet[pos + 1].toInt() and 0xFF)
                pos += 2
                v
            } else {
                if (pos + 1 > packet.size) return null
                packet[pos++].toInt() and 0xFF
            }
            val avail: Int = min(chunkLen, min(packet.size - pos, st.expectedTotal - st.filled))
            if (avail > 0) {
                System.arraycopy(packet, pos, st.buf, st.filled, avail)
                st.filled += avail
            }
            if (st.filled >= st.expectedTotal) {
                val complete = AmaFrame(
                    streamId = streamId,
                    txnId = st.activeTxn,
                    ackRequested = st.ackRequested,
                    payload = st.buf,
                )
                st.reset()
                return complete
            }
            return null
        }
    }

    /** Parses an Alexa Gadgets Event/Directive protobuf envelope sent back by the band. */
    fun parseEnvelope(data: ByteArray): IncomingEvent? {
        // No outer wrapper: { 1: header, 2: endpoint, 3: payload }.
        var headerBytes: ByteArray? = null
        var payloadBytes: ByteArray? = null
        val r = ProtoReader(data)
        while (r.hasMore()) {
            val tag: Int = r.readTag() ?: break
            val field: Int = tag ushr 3
            val wire: Int = tag and 7
            if (wire == 2) {
                val bytes: ByteArray = r.readBytes() ?: break
                if (field == 1) headerBytes = bytes
                else if (field == 3) payloadBytes = bytes
            } else {
                if (!r.skip(wire)) break
            }
        }
        val hb: ByteArray = headerBytes ?: return null

        var ns = ""
        var name = ""
        val hr = ProtoReader(hb)
        while (hr.hasMore()) {
            val tag: Int = hr.readTag() ?: break
            val field: Int = tag ushr 3
            val wire: Int = tag and 7
            if (wire == 2) {
                val s: String = (hr.readBytes() ?: break).toString(Charsets.UTF_8)
                if (field == 1) ns = s
                else if (field == 2) name = s
            } else {
                if (!hr.skip(wire)) break
            }
        }
        if (ns.isEmpty() && name.isEmpty()) return null
        val inner: ByteArray = payloadBytes?.let { extractDataPayload(it) } ?: ByteArray(0)
        return IncomingEvent(ns, name, inner)
    }

    /**
     * Decodes a {"data":<base64>} payload (base64 quoted or unquoted, line feeds ignored) to its
     * inner protobuf. If there is no "data" field the bytes are returned unchanged.
     */
    fun extractDataPayload(raw: ByteArray): ByteArray {
        val text: String = raw.toString(Charsets.UTF_8)
        val key: Int = text.indexOf("\"data\"")
        if (key < 0) return raw
        val colon: Int = text.indexOf(':', key + 6)
        if (colon < 0) return raw
        val sb = StringBuilder()
        var started = false
        var i = colon + 1
        while (i < text.length) {
            val ch = text[i]
            if (!started) {
                if (ch == ' ' || ch == '\n' || ch == '\r' || ch == '\t') { i++; continue }
                if (ch == '"') { started = true; i++; continue } // opening quote (quoted form)
                started = true                                   // unquoted form begins here
            }
            if (ch == '"' || ch == '}') break
            if (ch == ' ' || ch == '\n' || ch == '\r' || ch == '\t') { i++; continue }
            sb.append(ch)
            i++
        }
        if (sb.isEmpty()) return ByteArray(0)
        return try {
            java.util.Base64.getDecoder().decode(sb.toString())
        } catch (e: IllegalArgumentException) {
            ByteArray(0)
        }
    }

    /** Reads the app ID (payload field 1) from the band's AppId event (Custom.DisneyMagicBand.System). */
    fun parseAppId(inner: ByteArray): Int? {
        val r = ProtoReader(inner)
        while (r.hasMore()) {
            val tag: Int = r.readTag() ?: break
            val field: Int = tag ushr 3
            val wire: Int = tag and 7
            if (field == 1 && wire == 0) {
                return r.readVarint()?.toInt()
            }
            if (!r.skip(wire)) break
        }
        return null
    }

    /** Decodes 9 varint fields (3 RGB triples) from a `PersonalizedColorStatus` inner protobuf. */
    fun parsePersonalizedColorStatus(innerProtobuf: ByteArray): List<RGB8>? {
        val vals = IntArray(9)
        var found = 0
        val r = ProtoReader(innerProtobuf)
        while (r.hasMore()) {
            val tag: Int = r.readTag() ?: break
            val field: Int = tag ushr 3
            val wire: Int = tag and 7
            if (wire == 0 && field in 1..9) {
                val v: Long = r.readVarint() ?: break
                vals[field - 1] = (v.toInt() and 0xFF)
                found++
            } else {
                if (!r.skip(wire)) break
            }
        }
        if (found == 0) return null
        return listOf(
            RGB8(vals[0], vals[1], vals[2]),
            RGB8(vals[3], vals[4], vals[5]),
            RGB8(vals[6], vals[7], vals[8]),
        )
    }

    // MARK: - Minimal Protobuf Wire Writer / Reader

    private class ProtoWriter {
        private var buf = ByteArray(64)
        private var len = 0

        private fun ensure(extra: Int) {
            if (len + extra <= buf.size) return
            var next: Int = buf.size * 2
            while (next < len + extra) next *= 2
            buf = buf.copyOf(next)
        }

        private fun writeByte(b: Int) {
            ensure(1)
            buf[len++] = (b and 0xFF).toByte()
        }

        private fun writeVarint(v: Long) {
            var x: Long = v
            while (true) {
                if ((x and 0x7FL.inv()) == 0L) {
                    writeByte(x.toInt())
                    return
                }
                writeByte(((x.toInt() and 0x7F) or 0x80))
                x = x ushr 7
            }
        }

        fun writeVarintField(field: Int, value: Int) {
            writeVarint(((field shl 3) or 0).toLong())
            writeVarint(value.toLong() and 0xFFFFFFFFL)
        }

        fun writeBytesField(field: Int, bytes: ByteArray) {
            writeVarint(((field shl 3) or 2).toLong())
            writeVarint(bytes.size.toLong())
            ensure(bytes.size)
            System.arraycopy(bytes, 0, buf, len, bytes.size)
            len += bytes.size
        }

        fun writeStringField(field: Int, text: String) {
            writeBytesField(field, text.toByteArray(Charsets.UTF_8))
        }

        fun toByteArray(): ByteArray = buf.copyOf(len)
    }

    private class ProtoReader(private val data: ByteArray) {
        private var pos = 0

        fun hasMore(): Boolean = pos < data.size

        fun readVarint(): Long? {
            var shift = 0
            var res = 0L
            while (pos < data.size && shift < 64) {
                val b: Int = data[pos++].toInt() and 0xFF
                res = res or ((b and 0x7F).toLong() shl shift)
                if ((b and 0x80) == 0) return res
                shift += 7
            }
            return null
        }

        fun readTag(): Int? = readVarint()?.toInt()

        fun readBytes(): ByteArray? {
            val n: Int = readVarint()?.toInt() ?: return null
            if (n < 0 || pos + n > data.size) return null
            val out: ByteArray = data.copyOfRange(pos, pos + n)
            pos += n
            return out
        }

        fun skip(wire: Int): Boolean = when (wire) {
            0 -> readVarint() != null
            1 -> if (pos + 8 <= data.size) { pos += 8; true } else false
            2 -> readBytes() != null
            5 -> if (pos + 4 <= data.size) { pos += 4; true } else false
            else -> false
        }
    }
}
