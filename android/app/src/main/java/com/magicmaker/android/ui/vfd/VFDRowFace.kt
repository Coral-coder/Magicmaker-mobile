package com.magicmaker.android.ui.vfd

import com.magicmaker.android.core.BandRGB
import com.magicmaker.android.core.BandTimelineCache

/**
 * The small band face in front of a packet row whose packet has a playable effect (the TX
 * library, SCAN's feed, LOGS, AUTO's rules): a dim rounded frame [box] cells square with the face
 * playing inside it, in place of colour swatches. The timeline comes from BandTimelineCache
 * (built once per packet); only rows inside the clip are drawn and only they ask for animation.
 * Port of iOS VFDRowFace (ios/MagicMaker/VFD/VFDTxScreen.swift).
 */
object VFDRowFace {
    /** The face itself, and its frame. */
    const val face: Int = 19
    const val box: Int = 21
    /** Columns a row's text moves right to make room for the frame. */
    const val inset: Int = 24
    /** The shortest row a face fits in: label and hex (VFDW.packetRow's 25 rows). */
    const val minRowH: Int = 25

    /** Whether a row of [hex] gets a face. */
    fun plays(hex: String): Boolean = hex.isNotEmpty() && BandTimelineCache.plays(hex)

    /** Rows of r until r + h (drawing coordinates) inside the current clip. */
    fun clippedRows(fb: VFDFrameBuffer, r: Int, h: Int): Int {
        val clip: VFDRect = fb.clipRect
        val t: Int = maxOf(r + fb.originY, clip.r)
        val b: Int = minOf(r + h + fb.originY, clip.r + clip.h)
        return maxOf(0, b - t)
    }

    /**
     * The frame and the face of [hex] for the row at (c, y) of [rowH] rows (rows y until y + rowH,
     * the divider last). The frame is always drawn, so a list's snapping window treats the row as
     * one block whether its face is lit or dark at that moment. [live] false (a scratch buffer that
     * only measures) draws the frame alone.
     */
    fun draw(fb: VFDFrameBuffer, c: Int, y: Int, rowH: Int, hex: String, time: Double, live: Boolean) {
        if (rowH < minRowH) return
        val x: Int = c
        val top: Int = y + 2 + (rowH - minRowH) / 2
        val e: Int = box - 1
        fb.hline(x + 4, top, box - 8, VFDInk.dim)
        fb.hline(x + 4, top + e, box - 8, VFDInk.dim)
        fb.vline(x, top + 4, box - 8, VFDInk.dim)
        fb.vline(x + e, top + 4, box - 8, VFDInk.dim)
        for ((dx, dy) in corners) {
            fb.set(x + dx, top + dy, VFDInk.dim)
            fb.set(x + e - dx, top + dy, VFDInk.dim)
            fb.set(x + dx, top + e - dy, VFDInk.dim)
            fb.set(x + e - dx, top + e - dy, VFDInk.dim)
        }
        if (!live) return
        if (clippedRows(fb, top, box) <= 0) return
        drawFace(fb, x + 1, top + 1, leds(hex, time), face)
        // The face plays: this row is on screen.
        fb.wantsAnimation = true
    }

    private val corners: List<Pair<Int, Int>> = listOf(2 to 1, 3 to 1, 1 to 2, 1 to 3)

    /** The five LEDs of [hex] at [time], looping with 0.6 s of dark; null = off. */
    fun leds(hex: String, time: Double): List<VFDRGB?> =
        BandTimelineCache.leds(hex, time, 600).map { c: BandRGB -> VFDColors.ledRGB(c) }

    /** The LED spots of the small faces on their 3 x 3 grid (LED0 centre, then top-right,
     *  bottom-right, bottom-left, top-left). */
    private val spots: List<Pair<Int, Int>> = listOf(1 to 1, 2 to 0, 2 to 2, 0 to 2, 0 to 0)

    /** A small band face at (x, y): the diffused face of SETTINGS → BAND PREVIEW at [size], or
     *  five LED discs for the dots style (iOS VFDTxScreen.drawFace). */
    fun drawFace(fb: VFDFrameBuffer, x: Int, y: Int, leds: List<VFDRGB?>, size: Int) {
        if (VFDBandFace.draw(fb, x, y, leds, VFDBandFace.style, size)) return
        for ((z, spot) in spots.withIndex()) {
            val lx: Int = x + spot.first * 6
            val ly: Int = y + spot.second * 6
            val rgb: VFDRGB? = leds.getOrNull(z)
            if (rgb != null) {
                VFDW.led(fb, lx, ly, 0, size = 5, fill = rgb)
            } else {
                VFDW.led(fb, lx, ly, null, size = 5)
            }
        }
    }

    /** A band face [size] cells square at (x, y) for the bigger faces (a NOW PLAYING card, a grid
     *  tile, the settings demo): the diffused face, or five LED discs spread over its 3 x 3 grid
     *  for the dots style (iOS VFDImagineScreen.drawBigFace). */
    fun drawBigFace(fb: VFDFrameBuffer, x: Int, y: Int, leds: List<VFDRGB?>, size: Int) {
        if (VFDBandFace.draw(fb, x, y, leds, VFDBandFace.style, size)) return
        val led: Int = maxOf(5, (size * 9) / 35)
        val pitch: Int = maxOf(led + 1, (size - led) / 2)
        for ((z, spot) in spots.withIndex()) {
            val lx: Int = x + spot.first * pitch
            val ly: Int = y + spot.second * pitch
            val rgb: VFDRGB? = leds.getOrNull(z)
            if (rgb != null) {
                VFDW.led(fb, lx, ly, 0, size = led, fill = rgb)
            } else {
                VFDW.led(fb, lx, ly, null, size = led)
            }
        }
    }

    /** A label at (x, y) in [room] columns: as it is when it fits, else scrolling round. */
    fun drawRunningLabel(ctx: VFDContext, fb: VFDFrameBuffer, x: Int, y: Int, label: String, room: Int, color: Int) {
        if (room <= 0) return
        val lw: Int = VFDText.width(label)
        if (lw <= room) {
            fb.text(x, y, label, VFDSize.small, color)
            return
        }
        val period: Int = lw + 14
        val shift: Int = runningShift(ctx.time, period)
        fb.pushClip(x, y - 1, room, VFDW.line + 1)
        fb.text(x - shift, y, label, VFDSize.small, color)
        fb.text(x - shift + period, y, label, VFDSize.small, color)
        fb.popClip()
        fb.wantsAnimation = true
    }

    /** Cells a running label has moved at [time] (18 cells a second), within 0 until [period]. */
    internal fun runningShift(time: Double, period: Int): Int {
        if (period <= 0 || !time.isFinite()) return 0
        val cells: Long = Math.floor(time * 18.0).toLong()
        return Math.floorMod(cells, period.toLong()).toInt()
    }

    /**
     * VFDW.packetRow with the small live face in front when [hexText] has a playable effect: the
     * text moves right by [inset], the row keeps its height, its divider and its tap, hold and
     * swipes over the whole width. Any other packet is VFDW.packetRow as it is.
     */
    fun packetRow(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, c: Int, r: Int, w: Int, labelText: String,
                  hexText: String, subtitle: String = "", tag: String? = null, selected: Boolean = false,
                  right: String? = null, name: String? = null, hexColor: Int = VFDInk.highlight,
                  action: (() -> Unit)? = null, long: (() -> Unit)? = null, swipeLeft: (() -> Unit)? = null,
                  swipeRight: (() -> Unit)? = null): Int {
        if (hexText.isEmpty() || w < inset + 60 || !plays(hexText)) {
            return VFDW.packetRow(fb, L, c, r, w, labelText, hexText, subtitle = subtitle, tag = tag,
                                  selected = selected, right = right, name = name, hexColor = hexColor,
                                  action = action, long = long, swipeLeft = swipeLeft, swipeRight = swipeRight)
        }
        val end: Int = VFDW.packetRow(fb, L, c + inset, r, w - inset, labelText, hexText, subtitle = subtitle,
                                      tag = tag, selected = selected, right = right, name = name,
                                      hexColor = hexColor, action = action, long = long, swipeLeft = swipeLeft,
                                      swipeRight = swipeRight)
        val rowH: Int = end - r
        // The row's divider and its touches carry on under the face.
        fb.hline(c, end - 1, inset, VFDInk.dim, step = 2)
        VFDW.tap(fb, c, r, inset, rowH - 1, "packet:face:" + VFDW.upper(labelText), action = action, long = long,
                 swipeLeft = swipeLeft, swipeRight = swipeRight)
        draw(fb, c, r, rowH, hexText, ctx.time, live = fb === ctx.fb)
        return end
    }
}
