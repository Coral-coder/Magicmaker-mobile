package com.magicmaker.android.core

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.zip.GZIPInputStream

/**
 * BandEngine (through BandFrameGenerator) against the MagicBand+ firmware's own frames. The ground
 * truth is ios/BandFrameCheck/vectors.txt.gz: 8,241 E9 values run through the band firmware under
 * emulation. One line per vector:
 *   <body hex> <main>|<fade>      runs "count*durationMs*rrggbb x5" comma-separated
 *   <body hex> -                  the band ignores this body
 * Every vector must match frame for frame (durations included). This is the Kotlin half of the same
 * byte-for-byte check the iOS BandFrameCheck/main.swift performs.
 */
class BandEngineVectorsTest {

    private fun bytes(hex: String): ByteArray {
        val n = hex.length / 2
        return ByteArray(n) { i -> (hex.substring(i * 2, i * 2 + 2).toIntOrNull(16) ?: 0).toByte() }
    }

    /** The checker's run-length encoding: "count*durationMs*<5×rrggbb>" groups, comma-separated. */
    private fun runs(frames: List<BandFrame>): String {
        data class Run(var count: Int, val dur: Int, val hex: String)
        val out = ArrayList<Run>()
        for (f in frames) {
            val h = f.leds.joinToString("") { it.hex6 }
            val last = out.lastOrNull()
            if (last != null && last.dur == f.durationMs && last.hex == h) {
                last.count += 1
            } else {
                out.add(Run(1, f.durationMs, h))
            }
        }
        return out.joinToString(",") { "${it.count}*${it.dur}*${it.hex}" }
    }

    private fun locateVectors(): File {
        val rel = "ios/BandFrameCheck/vectors.txt.gz"
        val candidates = ArrayList<File>()
        // Walk up from the test working directory (gradle runs in android/ or android/app/).
        var dir: File? = File(".").absoluteFile
        while (dir != null) {
            candidates.add(File(dir, rel))
            dir = dir.parentFile
        }
        return candidates.firstOrNull { it.isFile }
            ?: throw AssertionError(
                "cannot find $rel from ${File(".").absolutePath}; tried:\n" +
                    candidates.joinToString("\n") { it.path },
            )
    }

    @Test
    fun everyFirmwareVectorIsFrameExact() {
        val file = locateVectors()
        val text = GZIPInputStream(file.inputStream()).bufferedReader().readText()

        var total = 0
        var failures = 0
        val examples = StringBuilder()
        for (line in text.split("\n")) {
            val parts = line.split(" ", limit = 2)
            if (parts.size != 2) continue
            total += 1
            val want = parts[1]
            val timeline = BandFrameGenerator.timeline(bytes(parts[0]))
            val got = if (timeline != null) runs(timeline.main) + "|" + runs(timeline.fade) else "-"
            if (got != want) {
                failures += 1
                if (failures <= 20) {
                    examples.append("MISMATCH ${parts[0]}\n  got  ${got.take(160)}\n  want ${want.take(160)}\n")
                }
            }
        }
        assertTrue("expected > 8000 vectors, parsed $total", total > 8000)
        assertTrue(
            "$failures of $total vectors differ from the firmware frames\n$examples",
            failures == 0,
        )
    }
}
