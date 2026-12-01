package com.magicmaker.android.ui.vfd

import com.magicmaker.android.core.BandLayout
import com.magicmaker.android.core.BandRGB
import com.magicmaker.android.core.BandTimeline
import com.magicmaker.android.core.BandTimelineCache

/**
 * What the Lab's band faces need beyond the shared helpers: the five LEDs of a timeline that is
 * not simply a packet's, and the Lab's small face with its own disc layout for the dots style.
 * The style and the diffused face are VFDBandFace's, a packet's LEDs are VFDColors.bandLEDs and
 * whether a packet plays is VFDRowFace.plays. In the VFD theme the band is always drawn as
 * dot-matrix cells (the iPhone's smooth SwiftUI embed has no counterpart here).
 */
internal object VFDLabFaces {
    private val dark: List<VFDRGB?> = listOf(null, null, null, null, null)

    /** LED0..LED4 as (column, row) in the face's 3 x 3 spots (BandLayout: centre core, then the
     *  corners clockwise from top-right). */
    val zoneSpot: List<BandLayout.Spot> get() = BandLayout.spot

    /** Engine LED values as screen colours, always five; null = off. */
    fun colours(leds: List<BandRGB>): List<VFDRGB?> {
        val out: ArrayList<VFDRGB?> = ArrayList(5)
        for (led in leds) out.add(VFDColors.ledRGB(led))
        while (out.size < 5) out.add(null)
        return out
    }

    /** The five LEDs of [hex] at [time], looping with a short dark gap; null = off. */
    fun leds(hex: String, time: Double, gapMs: Int = 600): List<VFDRGB?> = VFDColors.bandLEDs(hex, time, gapMs)

    /** The five LEDs of timeline [tl] at [time] (null timeline: dark). */
    fun leds(tl: BandTimeline?, time: Double, gapMs: Int = 600): List<VFDRGB?> {
        if (tl == null) return dark
        return colours(BandTimelineCache.leds(tl, time, gapMs))
    }

    /** A band face [size] cells square at (x, y) playing [leds]: the diffused face of the chosen
     *  style, or five LED discs for the dots style. */
    fun smallFace(fb: VFDFrameBuffer, x: Int, y: Int, leds: List<VFDRGB?>, size: Int) {
        if (VFDBandFace.draw(fb, x, y, leds, VFDBandFace.style, size)) return
        val disc: Int = if (size >= 27) 7 else 5
        val step: Int = maxOf(1, (size - disc - 4) / 2)
        for ((z, spot) in zoneSpot.withIndex()) {
            val lx: Int = x + 2 + spot.col * step
            val ly: Int = y + 2 + spot.row * step
            val rgb: VFDRGB? = leds.getOrNull(z)
            if (rgb != null) {
                VFDW.led(fb, lx, ly, 0, size = disc, fill = rgb)
            } else {
                VFDW.led(fb, lx, ly, null, size = disc)
            }
        }
    }
}
