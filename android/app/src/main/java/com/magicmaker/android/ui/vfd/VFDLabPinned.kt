package com.magicmaker.android.ui.vfd

import com.magicmaker.android.core.BandCheck
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.core.LabSummary
import com.magicmaker.android.ui.vfd.VFDLabScreen.Keys
import com.magicmaker.android.ui.vfd.VFDLabScreen.LabModel

/**
 * The bar pinned under the Lab's header, LAST EDITS and COMPARE. Port of the "Pinned bar, LAST
 * EDITS, COMPARE" part of ios/MagicMaker/VFD/VFDLabScreen.swift: a small live band face of the
 * builder's packet, the band's verdict and one summary line (or what SAVE answered), SEND / UNDO /
 * SAVE / COMPARE, then the last packets the Lab held as small live faces (a tap goes back to one).
 * Everything under the bar scrolls in its own region.
 */
internal object VFDLabPinned {
    /** The page COMPARE opens over the body (Keys.gallery). */
    const val compareKind: String = "compare"

    /** The band's verdict on the packet COMPARE shows as BEFORE and its summary line, worked out
     *  once per packet. */
    private class Compare(val hex: String, val wakeAll: Boolean, val check: BandCheck, val line: String)

    private var compareCache: Compare? = null

    private fun compare(ctx: VFDContext, hex: String): Compare {
        val wake: Boolean = VFDLabScreen.wakeAll(ctx)
        val have: Compare? = compareCache
        if (have != null && have.hex == hex && have.wakeAll == wake) return have
        val made = Compare(hex, wake, BandCheck.check(hex, wake), LabSummary.oneLine(hex))
        compareCache = made
        return made
    }

    fun invalidate() {
        compareCache = null
    }

    /** Where the bar's buttons go: beside the face when they fit there, else in a row under it
     *  (each its label's width plus an equal share of what is left; an even split when even the
     *  labels do not fit). Pure (unit-tested). */
    internal fun buttonSpots(widths: List<Int>, beside: Boolean, tx: Int, c: Int, w: Int,
                             split: (Int) -> List<VFDSpan>): List<VFDSpan> {
        var need: Int = 3 * (widths.size - 1)
        for (bw in widths) need += bw
        val spots: ArrayList<VFDSpan> = ArrayList()
        if (beside) {
            var x: Int = tx
            for (bw in widths) {
                spots.add(VFDSpan(x, bw))
                x += bw + 3
            }
            return spots
        }
        if (need <= w) {
            val extra: Int = (w - need) / widths.size
            var x: Int = c
            for (bw in widths) {
                spots.add(VFDSpan(x, bw + extra))
                x += bw + extra + 3
            }
            return spots
        }
        return split(widths.size)
    }

    /** The bar pinned over the body: a small live face of the builder's packet, the band's
     *  verdict and one summary line (or what SAVE answered), SEND / UNDO / SAVE / COMPARE (beside
     *  the face when they fit there, else in a row under it), then LAST EDITS and the divider.
     *  Taps "pin:SEND", "pin:UNDO", "pin:SAVE", "pin:COMPARE", "last:<n>". Returns the divider row. */
    fun pinnedBar(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, c: Int, y: Int, w: Int): Int {
        val ui: VFDUIState = m.ui
        val hex: String = HexUtils.canonicalHex(m.built).uppercase()
        val facts: VFDLabComposer.Facts = VFDLabComposer.facts(ctx, hex)
        val face: Int = VFDLabScreen.PIN_FACE
        val labels: List<String> = listOf("SEND", "UNDO", "SAVE", "COMPARE")
        val widths: List<Int> = labels.map { VFDText.width(it) + 10 }
        val need: Int = 3 * (labels.size - 1) + widths.sum()
        val tx: Int = c + face + 5
        val tw: Int = c + w - tx
        val beside: Boolean = tw >= need
        val top: Int = y + 1
        val faceTop: Int = if (beside) top + 3 else top
        val line1: Int = if (beside) top + 1 else top + 4
        val line2: Int = line1 + VFDW.line
        val buttonsTop: Int = if (beside) top + 22 else top + face + 2

        // The VFD theme always draws the band as dot-matrix cells.
        VFDLabFaces.smallFace(fb, c, faceTop, VFDLabFaces.leds(hex, ctx.time), face)
        if (VFDLabFaces.plays(hex)) {
            // The face plays.
            fb.wantsAnimation = true
        }

        val bad: Boolean = facts.check.level == BandCheck.Level.bad
        val headline: String = VFDText.fit(if (hex.isEmpty()) "NO PACKET" else VFDW.upper(facts.check.headline), tw)
        if (bad) {
            VFDW.alarmText(fb, tx, line1, headline)
        } else {
            fb.text(tx, line1, headline, VFDSize.small, VFDInk.highlight)
        }
        val said: String = if (ui.string(Keys.pinNoteHex) == hex) ui.string(Keys.pinNote) else ""
        if (said.isEmpty()) {
            fb.textFit(tx, line2, VFDLabComposer.summary(hex).line, tw, VFDSize.small, VFDInk.dim)
        } else {
            fb.textFit(tx, line2, VFDW.upper(said), tw, VFDSize.small, VFDInk.text)
        }

        val undo: String = m.undoHex
        val canUndo: Boolean = undo.isNotEmpty() && undo != hex
        val comparing: Boolean = ui.string(Keys.gallery) == compareKind
        val spots: List<VFDSpan> = buttonSpots(widths, beside, tx, c, w) { n -> L.split(n, gap = 3, c = c, w = w) }
        VFDW.button(fb, L, spots[0].c, buttonsTop, spots[0].w, labels[0], primary = true, name = "pin:SEND",
                    action = { VFDLabScreen.sendPacket(ctx) })
        VFDW.button(fb, L, spots[1].c, buttonsTop, spots[1].w, labels[1], enabled = canUndo, name = "pin:UNDO",
                    action = { VFDLabScreen.undoPacket(ctx) })
        VFDW.button(fb, L, spots[2].c, buttonsTop, spots[2].w, labels[2], enabled = hex.isNotEmpty(), name = "pin:SAVE",
                    action = { pinnedSave(ctx) })
        VFDW.button(fb, L, spots[3].c, buttonsTop, spots[3].w, labels[3], primary = comparing,
                    enabled = canUndo || comparing, name = "pin:COMPARE", action = {
            if (comparing) {
                VFDLabEditors.closeSubPage(ctx)
            } else {
                VFDLabEditors.openSubPage(ctx, compareKind)
            }
        })
        var bottom: Int = buttonsTop + VFDW.ctrlH + 1

        // LAST EDITS: the newest at the right, the one the builder holds now boxed.
        val edits: List<String> = m.history
        if (edits.size >= 2) {
            val size: Int = VFDLabScreen.EDIT_FACE
            val title = "LAST EDITS"
            val sy: Int = bottom + 3
            fb.text(c, sy + (size - 7) / 2, title, VFDSize.small, VFDInk.dim)
            var x: Int = c + VFDText.width(title) + 8
            val pitch: Int = size + 6
            val room: Int = maxOf(1, (c + w - x) / pitch)
            for ((index, item) in edits.takeLast(room).withIndex()) {
                VFDLabFaces.smallFace(fb, x, sy, VFDLabFaces.leds(item, ctx.time), size)
                if (VFDLabFaces.plays(item)) {
                    // The faces play.
                    fb.wantsAnimation = true
                }
                if (item == hex) {
                    fb.box(x - 2, sy - 2, size + 4, size + 4, VFDInk.highlight)
                }
                val picked: String = item
                VFDW.tap(fb, x - 2, sy - 2, size + 4, size + 4, "last:$index", action = {
                    VFDLabScreen.setPacket(ctx, picked, "Back to an earlier packet — UNDO returns")
                })
                x += pitch
            }
            bottom = sy + size + 2
        }
        val div: Int = bottom + 2
        fb.hline(c, div, w, VFDInk.dim)
        return div
    }

    /** The pinned bar's SAVE: the Lab's packet as a preset of the library (as SAVE further down);
     *  the bar says how it went until the packet changes. */
    private fun pinnedSave(ctx: VFDContext) {
        VFDLabScreen.savePreset(ctx)
        val ui: VFDUIState = VFDLabScreen.labUI(ctx)
        val said: String = VFDLabScreen.resolve(ctx).presetMsg ?: ""
        ui.setString(Keys.pinNoteHex, VFDLabScreen.builtHex(ctx))
        ui.setString(Keys.pinNote, said)
    }

    private class Side(val title: String, val hex: String, val check: BandCheck, val line: String)

    /** COMPARE: BEFORE (the packet before the last change, what UNDO restores) and NOW side by
     *  side, each a large live face over the band's verdict, with KEEP and SEND under each.
     *  Taps "button:KEEP BEFORE", "button:KEEP NOW", "button:SEND BEFORE", "button:SEND NOW". */
    fun comparePage(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, c: Int, top: Int, w: Int): Int {
        val now: String = HexUtils.canonicalHex(m.built).uppercase()
        val before: String = m.undoHex
        var y: Int = VFDLabEditors.subPageHeader(ctx, fb, c, top, w, "COMPARE")
        if (before.isEmpty() || before == now) {
            return VFDLabScreen.note(fb, c, y, w, "Nothing to compare yet. Change something in the packet, then COMPARE shows the packet before the change beside the new one.")
        }
        val cols: List<VFDSpan> = L.split(2, gap = 6, c = c, w = w)
        val was: Compare = compare(ctx, before)
        val sides: List<Side> = listOf(
            Side("BEFORE", before, was.check, was.line),
            Side("NOW", now, VFDLabComposer.facts(ctx, now).check, VFDLabComposer.summary(now).line),
        )
        val face: Int = minOf(VFDLabScreen.FACE, cols[0].w - 4)
        var textBottom: Int = y
        for ((k, side) in sides.withIndex()) {
            val col: VFDSpan = cols[k]
            var r: Int = y
            fb.text(VFDW.cx(col.c, col.w, side.title), r, side.title, VFDSize.small,
                    if (k == 1) VFDInk.highlight else VFDInk.text)
            r += VFDW.line
            val fx: Int = col.c + (col.w - face) / 2
            if (face == VFDLabScreen.FACE) {
                VFDLabScreen.bandFace(fb, fx, r, side.hex, ctx.time)
            } else {
                VFDLabFaces.smallFace(fb, fx, r, VFDLabFaces.leds(side.hex, ctx.time), face)
            }
            r += face + 3
            val bad: Boolean = side.check.level == BandCheck.Level.bad
            for (ln in VFDLabScreen.wrapLines(VFDW.upper(side.check.headline), col.w, maxLines = 4)) {
                if (bad) {
                    VFDW.alarmText(fb, col.c, r, ln)
                } else {
                    fb.text(col.c, r, ln, VFDSize.small, VFDInk.highlight)
                }
                r += VFDW.line
            }
            for (ln in VFDLabScreen.wrapLines(side.line, col.w, maxLines = 3)) {
                fb.text(col.c, r, ln, VFDSize.small, VFDInk.dim)
                r += VFDW.line
            }
            textBottom = maxOf(textBottom, r)
        }
        y = textBottom + VFDW.gap
        VFDW.button(fb, L, cols[0].c, y, cols[0].w, "KEEP BEFORE", action = {
            VFDLabEditors.closeSubPage(ctx)
            VFDLabScreen.undoPacket(ctx)
        })
        VFDW.button(fb, L, cols[1].c, y, cols[1].w, "KEEP NOW", primary = true, action = {
            VFDLabEditors.closeSubPage(ctx)
        })
        y += VFDW.ctrlH + VFDW.gap + 2
        VFDW.button(fb, L, cols[0].c, y, cols[0].w, "SEND BEFORE", action = {
            VFDLabScreen.transmit(ctx, before, "Lab · before")
        })
        VFDW.button(fb, L, cols[1].c, y, cols[1].w, "SEND NOW", action = {
            VFDLabScreen.transmit(ctx, now, "Lab · now")
        })
        y += VFDW.ctrlH + VFDW.gap + 2
        y = VFDLabScreen.note(fb, c, y, w, "SEND each one to the band to judge it for real. KEEP BEFORE is UNDO: the packet you leave stays one UNDO away.")
        fb.wantsAnimation = true
        return y + VFDW.gap
    }
}
