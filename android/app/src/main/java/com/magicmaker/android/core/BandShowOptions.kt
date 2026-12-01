package com.magicmaker.android.core

import kotlin.math.abs

// Mirror of iOS BandShowOptions.swift.

/**
 * What the random light show is allowed to make: which kinds of effect, whether anything may
 * flash, which palette colours, and how fast. Kept across launches ([load] / [save], in
 * [CorePrefs.main] under "show.options.v1" as JSON with the iOS field names); the default allows
 * everything. `BandShowGenerator.next` honours it.
 */
data class BandShowOptions(
    /** The kinds allowed (raw values, sorted). Everything by default. */
    val kinds: List<String> = Kind.values().map { it.rawValue }.sorted(),
    /** Leave out everything that strobes, blinks, flashes or flickers. */
    val noFlashing: Boolean = false,
    /** "Only these colours": palette indices 00...1C, sorted. Empty = every colour. */
    val palette: List<Int> = emptyList(),
    /** The speed steps allowed (0 fast ... 3 very slow), sorted. Empty = all four. */
    val speeds: List<Int> = emptyList(),
) {
    /** The kinds of effect the generator builds. */
    enum class Kind(val rawValue: String) {
        steady("steady"),      // the colours just glow
        arrange("arrange"),    // rotate / shuffle
        builtIn("builtIn"),    // a built-in effect
        knob("knob"),          // a built-in with one of its knobs turned
        recipe("recipe"),      // a motion built from engine parameters
        scenes("scenes"),      // a sequence of looks
        rgb("rgb");            // one LED's colour replaced by an RGB from outside the palette (an extra)

        val label: String
            get() = when (this) {
                steady -> "Steady colours"
                arrange -> "Rotate / shuffle"
                builtIn -> "Built-in effects"
                knob -> "Built-ins, a knob turned"
                recipe -> "Parameter motions"
                scenes -> "Scene sequences"
                rgb -> "Any-colour RGB"
            }

        /** How often the generator picks this kind when everything is allowed (out of 20). */
        val weight: Int
            get() = when (this) {
                steady -> 2
                arrange -> 3
                builtIn -> 5
                knob -> 3
                recipe -> 4
                scenes -> 3
                rgb -> 0
            }

        companion object {
            /** The kinds that are a whole effect, in the order the generator draws them. */
            val bases: List<Kind> = listOf(steady, arrange, builtIn, knob, recipe, scenes)

            fun from(raw: String): Kind? = values().firstOrNull { it.rawValue == raw }
        }
    }

    // MARK: Reading

    fun allows(kind: Kind): Boolean = kinds.contains(kind.rawValue)

    /** The whole-effect kinds allowed, in drawing order. */
    val allowedBases: List<Kind> get() = Kind.bases.filter { allows(it) }

    /** The colours the show may use (every visible colour when nothing is picked). */
    val allowedColours: List<Int>
        get() {
            val picked = palette.filter { it in 0 until colourCount }
            return if (picked.isEmpty()) (0 until colourCount).toList() else picked
        }

    val restrictsColours: Boolean get() = allowedColours.size < colourCount

    /** The speed steps the show may use (all four when nothing is picked). */
    val allowedSpeeds: List<Int>
        get() {
            val picked = speeds.filter { it in 0..3 }
            return if (picked.isEmpty()) listOf(0, 1, 2, 3) else picked
        }

    fun allowsSpeed(speed: Int): Boolean = allowedSpeeds.contains(speed)
    fun allowsColour(index: Int): Boolean = allowedColours.contains(index)

    /** True when nothing is restricted. */
    val isEverything: Boolean
        get() = Kind.values().all { allows(it) } && !noFlashing && !restrictsColours && allowedSpeeds.size == 4

    /** One line for a row: "Everything" or what is restricted. */
    val summary: String
        get() {
            if (isEverything) return "Everything"
            val parts = ArrayList<String>()
            val bases = allowedBases
            if (bases.size < Kind.bases.size) {
                parts.add(if (bases.isEmpty()) "steady only" else "${bases.size} of ${Kind.bases.size} kinds")
            }
            if (noFlashing) parts.add("no flashing")
            if (restrictsColours) parts.add("${allowedColours.size} colour" + (if (allowedColours.size == 1) "" else "s"))
            if (allowedSpeeds.size < 4) parts.add("${allowedSpeeds.size} speed" + (if (allowedSpeeds.size == 1) "" else "s"))
            if (!allows(Kind.rgb) && !restrictsColours) parts.add("no RGB")
            return if (parts.isEmpty()) "Everything" else parts.joinToString(" · ")
        }

    // MARK: Changing (each returns the new options)

    fun setting(kind: Kind, on: Boolean): BandShowOptions {
        val set = HashSet(kinds)
        if (on) set.add(kind.rawValue) else set.remove(kind.rawValue)
        return copy(kinds = set.sorted())
    }

    /** These options with exactly `allowed` kinds switched on. */
    fun kindsOnly(allowed: List<Kind>): BandShowOptions =
        copy(kinds = allowed.map { it.rawValue }.toSet().sorted())

    /**
     * Flip one palette colour in or out of "only these colours". Starting from "every colour",
     * the first tap leaves just that colour picked.
     */
    fun togglingColour(index: Int): BandShowOptions {
        if (index < 0 || index >= colourCount) return this
        val set = HashSet(palette.filter { it in 0 until colourCount })
        if (set.contains(index)) set.remove(index) else set.add(index)
        return copy(palette = set.sorted())
    }

    /** Flip one speed step. The last allowed step cannot be switched off. */
    fun togglingSpeed(speed: Int): BandShowOptions {
        if (speed < 0 || speed > 3) return this
        val set = HashSet(allowedSpeeds)
        if (set.contains(speed)) {
            if (set.size == 1) return this
            set.remove(speed)
        } else {
            set.add(speed)
        }
        return copy(speeds = if (set.size == 4) emptyList() else set.sorted())
    }

    /**
     * The engine's own check of "only these colours": no LED ever lights a channel (red, green,
     * blue) that none of the allowed colours has. It catches what no list can — a knob turned so
     * far that the band shows its red error frame, for one.
     */
    fun staysInColours(hex: String): Boolean {
        if (!restrictsColours) return true
        val tl = BandFrameGenerator.timeline(hex) ?: return false
        var red = false
        var green = false
        var blue = false
        for (c in allowedColours) {
            val rgb = BandEngine.paletteColour(c) ?: continue
            if (rgb.r > 0) red = true
            if (rgb.g > 0) green = true
            if (rgb.b > 0) blue = true
        }
        for (f in tl.main + tl.fade) {
            for (led in f.leds) {
                if ((!red && led.r > 0) || (!green && led.g > 0) || (!blue && led.b > 0)) return false
            }
        }
        return true
    }

    /** The options as JSON text (the iOS Codable field names: kinds, noFlashing, palette, speeds). */
    fun encode(): String {
        val sb = StringBuilder("{\"kinds\":[")
        sb.append(kinds.joinToString(",") { "\"" + it.filter { ch -> ch.isLetterOrDigit() } + "\"" })
        sb.append("],\"noFlashing\":").append(noFlashing)
        sb.append(",\"palette\":[").append(palette.joinToString(","))
        sb.append("],\"speeds\":[").append(speeds.joinToString(",")).append("]}")
        return sb.toString()
    }

    companion object {
        val all: BandShowOptions = BandShowOptions()

        /** Palette entries that are visible colours. */
        const val colourCount: Int = 0x1D
        val speedLabels: List<String> = listOf("Fast · 50 ms", "Medium · 100 ms", "Slow · 250 ms", "Very slow · 500 ms")

        // MARK: What counts as flashing

        /**
         * Built-in effects left out by "no flashing": the ones BandBlocks names as a blink, a flash
         * or a blip.
         */
        val flashingBuiltIns: List<Int> = listOf(
            0x8C,   // Blink
            0x93,   // Slow flash
            0x91,   // Yellow / red flash
            0x92,   // Flash with a white centre
            0x98,   // Quick flashes
            0x9D,   // Quick flashes (variant)
            0x80,   // Blue blip, one corner
        )

        /** Parameter-built motions (BandBlocks.recipes, by name) left out by "no flashing". */
        val flashingRecipes: List<String> = listOf(
            "Strobe", "Slow blink", "Flicker", "Random flashes", "Random brightness", "Flash pattern",
        )

        /** The words that make a name a flashing one (the two lists above cover every such name). */
        val flashingWords: List<String> = listOf("strobe", "blink", "flash", "flicker", "blip")

        fun isFlashingBuiltIn(id: Int): Boolean = flashingBuiltIns.contains(id)
        fun isFlashingRecipe(name: String): Boolean = flashingRecipes.contains(name)

        /**
         * Built-ins that add a colour of their own on top of yours (left out when the show is kept
         * to "only these colours", like the built-ins that bring all their own colours).
         */
        val colourAddingBuiltIns: List<Int> = listOf(
            0xA5,               // Red sparks over your colours
            0xA8, 0xA9,         // Twinkle sparks: the sparks take their colours from a gradient
            0x92,               // Flash with a white centre
            0xB1, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9,   // Centre + bottom-right turn …
        )

        /**
         * The engine's own reading of "it strobes", for effects no list names (a knob turned, a fast
         * speed): the band's light makes four or more big jumps inside one second — two on/off
         * cycles. A big jump is a frame-to-frame change of more than half the peak, both in the
         * brightest LED and in all five LEDs together (so colours taking turns, a fade or a slow
         * blink do not count).
         */
        fun flashes(hex: String): Boolean {
            val tl = BandFrameGenerator.timeline(hex) ?: return false
            if (tl.main.size <= 2) return false
            val sums = ArrayList<Int>()
            val tops = ArrayList<Int>()
            for (f in tl.main) {
                var sum = 0
                var top = 0
                for (led in f.leds) {
                    val v = maxOf(led.r, maxOf(led.g, led.b))
                    sum += v
                    top = maxOf(top, v)
                }
                sums.add(sum)
                tops.add(top)
            }
            val peakSum = sums.maxOrNull() ?: 0
            val peakTop = tops.maxOrNull() ?: 0
            if (peakSum <= 0 || peakTop <= 0) return false
            val jumps = ArrayList<Int>()
            var at = 0
            for (i in 1 until sums.size) {
                at += maxOf(0, tl.main[i - 1].durationMs)
                if (abs(sums[i] - sums[i - 1]) * 2 > peakSum && abs(tops[i] - tops[i - 1]) * 2 > peakTop) jumps.add(at)
            }
            if (jumps.size < 4) return false
            for (i in 0 until jumps.size - 3) if (jumps[i + 3] - jumps[i] <= 1000) return true
            return false
        }

        // MARK: Kept across launches

        const val key: String = "show.options.v1"
        private val lock = Any()
        private var cached: BandShowOptions? = null

        /**
         * Options from [encode] text (or the iPhone app's JSON); null when the text is not such an
         * object. A field that is missing keeps its default.
         */
        fun decode(text: String): BandShowOptions? {
            val o = MiniJson.parse(text) as? Map<*, *> ?: return null
            val base = BandShowOptions()
            fun ints(name: String): List<Int>? = (o[name] as? List<*>)?.mapNotNull { (it as? Number)?.toInt() }
            return BandShowOptions(
                kinds = (o["kinds"] as? List<*>)?.filterIsInstance<String>() ?: base.kinds,
                noFlashing = o["noFlashing"] as? Boolean ?: false,
                palette = ints("palette") ?: emptyList(),
                speeds = ints("speeds") ?: emptyList(),
            )
        }

        /** The saved options (everything allowed when none were saved). */
        fun load(): BandShowOptions = synchronized(lock) {
            cached?.let { return it }
            val out = CorePrefs.main.getString(key)?.let { decode(it) } ?: all
            cached = out
            out
        }

        fun save(options: BandShowOptions) {
            synchronized(lock) {
                cached = options
                CorePrefs.main.putString(key, options.encode())
            }
        }

        /** Forget the cached options, so the next [load] reads the store again (prefs restored from a file; tests). */
        fun resetCache() {
            synchronized(lock) { cached = null }
        }
    }
}
