package com.magicmaker.android.ui.vfd

import com.magicmaker.android.core.TxQuick

/**
 * The ON AIR bar of the VFD theme: one line just above the tab bar on every tab while something
 * is being sent or a loop, the show, the playlist or a replay runs ("ON AIR: LABEL · LOOP 3.0 S"),
 * with the time the effect on air has left, AGAIN, SKIP (while the show runs) and STOP. The
 * renderer (VFDRenderer.compose) gives the screen a layout whose content region ends [rows] rows
 * higher while the bar shows, and draws the bar in those rows.
 * Port of ios/MagicMaker/VFD/VFDOnAirBar.swift (SKIP and the time left are Android's).
 */
object VFDOnAirBar {
    /** Rows of the bar: its rule, 2 rows of air, a control row, 1 row of air. */
    const val rows: Int = 1 + 2 + VFDW.ctrlH + 1

    /** "4 S" / "1:05" for the time an effect has left; "" when it is not known or over. */
    fun leftText(leftMs: Long?): String {
        val ms: Long = leftMs ?: return ""
        if (ms <= 0L) return ""
        val seconds: Long = (ms + 999L) / 1000L
        if (seconds < 60L) return "$seconds S"
        val minutes: Long = seconds / 60L
        val rest: Long = seconds % 60L
        return "$minutes:" + (if (rest < 10L) "0" else "") + rest
    }

    /** The bar's text in [chars] characters: the line with " · 4 S" after it while there is room
     *  for both (the label is shortened first, but never below a few characters for the time's
     *  sake); the line alone otherwise. */
    fun text(line: TxQuick.OnAirLine, left: String, chars: Int): String {
        if (left.isNotEmpty()) {
            val tail: String = " · $left"
            val room: Int = chars - tail.length
            if (room >= line.lead.length + 8 || room >= line.text.length) {
                return line.fitted(room) + tail
            }
        }
        return line.fitted(chars)
    }

    /**
     * The bar in the last [rows] rows above the tab bar's rule of the full layout [L] (rows the
     * screen did not get): the line on the left, then AGAIN (send the last single packet again),
     * SKIP (a new show effect now) and STOP (the loops, the show, the playlist and a replay) on
     * the right. Taps "onair:AGAIN", "onair:SKIP" and "onair:STOP".
     */
    fun draw(fb: VFDFrameBuffer, L: VFDLayout, line: TxQuick.OnAirLine, running: Boolean, canAgain: Boolean,
             canSkip: Boolean, leftMs: Long?, onAgain: () -> Unit, onSkip: () -> Unit, onStop: () -> Unit) {
        while (fb.clipDepth > 0) {
            fb.popClip()
        }
        val top: Int = L.contentBottom - rows
        fb.fill(0, top, fb.cols, rows, VFDInk.unlit)
        fb.hline(L.left, top, L.width, VFDInk.dim)
        val y: Int = top + 3
        var right: Int = L.left + L.width
        if (running) {
            val label = "STOP"
            val bw: Int = VFDText.width(label) + 10
            right -= bw
            VFDW.button(fb, L, right, y, bw, label, name = "onair:STOP", alarm = true, action = onStop)
            right -= 3
        }
        if (canSkip) {
            val label = "SKIP"
            val bw: Int = VFDText.width(label) + 10
            right -= bw
            VFDW.button(fb, L, right, y, bw, label, name = "onair:SKIP", action = onSkip)
            right -= 3
        }
        // Beside SKIP on a narrow screen AGAIN gives way: the line needs some room.
        val againW: Int = VFDText.width("AGAIN") + 10
        if (canAgain && (!canSkip || right - againW - 3 - 2 - L.left >= VFDText.width(12))) {
            right -= againW
            VFDW.button(fb, L, right, y, againW, "AGAIN", name = "onair:AGAIN", action = onAgain)
            right -= 3
        }
        val room: Int = right - 2 - L.left
        val chars: Int = VFDText.maxChars(room)
        if (chars >= 4) {
            // A long label is shortened before the rest of the line is.
            fb.text(L.left, y + VFDW.ctrlText, VFDW.upper(text(line, leftText(leftMs), chars)), VFDSize.small,
                    VFDInk.highlight)
        }
    }
}
