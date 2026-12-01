package com.magicmaker.android.ui.vfd

import android.os.Handler
import android.os.Looper
import com.magicmaker.android.core.BandBlocks
import com.magicmaker.android.core.BandCheck
import com.magicmaker.android.core.BandShowOptions
import com.magicmaker.android.core.BandVariations
import com.magicmaker.android.core.ShowHistoryEntry
import com.magicmaker.android.service.MagicMakerForegroundService

/**
 * IMAGINE tab in the VFD theme: the random light show and everything it has made.
 * Port of ios/MagicMaker/VFD/VFDImagineScreen.swift.
 *
 * Pinned, top to bottom: the NOW PLAYING card (the current show effect on an animated band face,
 * its label, its length / MOVES / BUZZ as the band engine reads it, and STOP SHOW / START SHOW,
 * SKIP, SAVE THIS), NEXT WHEN EFFECT ENDS and SHOW BUZZES, the INTERVAL slider (not shown while
 * NEXT WHEN EFFECT ENDS is on), TUNE THE SHOW and PLAYLIST, then the HISTORY: every effect the
 * show has made, newest first, in its own scroll region about ten rows tall. A row plays its
 * effect; a tap sends it, SAVE keeps it in the library, MENU (or a hold) opens its menu with MORE
 * LIKE THIS and LOAD IN LAB. Two pages open over this one: TUNE THE SHOW (scrolls as a page) and
 * MORE LIKE THIS (the variations of one effect). PLAYLIST is the TX tab's page: its button shows
 * it there and its ← BACK returns here.
 *
 * The show runs in the service (ServiceState randomShow..., the store's show history,
 * ACTION_SKIP_SHOW). The row pieces shared with the TX tab's PLAYLIST page (the small face, the
 * running label, save / playlist / share) are VFDRowFace's and VFDTxScreen's.
 */
object VFDImagineScreen : VFDScreen {
    override val title: String = "IMAGINE"
    const val tab: String = "imagine"

    // In-memory UI keys of this tab.
    /** The line over the history after an action (sent, saved, refused); "" = the hint. */
    const val noteKey: String = "note"
    const val tuneOpenKey: String = "tuneOpen"
    const val intervalKey: String = "intervalMs"
    const val intervalDragKey: String = "intervalDrag"
    const val intervalDraftKey: String = "intervalDraft"
    const val historyRegion: String = "showHistory"
    /** Cells square of the NOW PLAYING face. */
    const val faceSize: Int = 35
    /** INTERVAL MS: SettingSlider 500..30000 step 250. */
    const val intervalLow: Double = 500.0
    const val intervalHigh: Double = 30000.0
    const val intervalStep: Double = 250.0

    const val variationsOpenKey: String = "variationsOpen"
    const val variationsRegion: String = "variations"
    const val variationsNoteKey: String = "variationsNote"
    /** The tile sent last (its index), -1 for none. */
    const val variationsSentKey: String = "variationsSent"

    override fun headerRight(ctx: VFDContext): VFDHeaderRight? = null

    override fun draw(ctx: VFDContext): Int? {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val ui: VFDUIState = ctx.ui
        if (ui.bool(tuneOpenKey)) {
            // TUNE THE SHOW is longer than the screen: it scrolls as a page.
            return drawTune(ctx, ui)
        }
        // Everything else stays put with its own scroll region: undo any page scroll.
        val scroll: Int = -fb.originY
        fb.pushClip(0, L.contentTop + scroll, fb.cols, L.contentH, dy = scroll)
        if (ui.bool(variationsOpenKey)) {
            drawVariations(ctx, ui)
        } else {
            val listTop: Int = drawShow(ctx, ui)
            drawHistory(ctx, ui, listTop)
        }
        fb.popClip()
        return null
    }

    // MARK: - Now playing and the show's controls

    /** "12.3 S · MOVES · BUZZ" for [hex], or the engine's verdict when the band would not play
     *  it; "" without a packet. */
    internal fun factsLine(hex: String): String {
        if (hex.isEmpty()) return ""
        val verdict: BandCheck = BandCheck.check(hex)
        if (!verdict.plays) return VFDW.upper(verdict.headline)
        val tenths: Int = (verdict.durationMs + 50) / 100
        val length = "${tenths / 10}.${tenths % 10} S"
        val motion: String = if (verdict.moves) "MOVES" else "STEADY"
        val buzz: String = if (verdict.buzzes) "BUZZ" else "NO BUZZ"
        return "$length · $motion · $buzz"
    }

    private fun history(ctx: VFDContext): List<ShowHistoryEntry> =
        ctx.cached("imagine.history", ctx.state.showHistoryRevision) { ctx.store.getShowHistory().toList() }

    /** The pinned block from L.contentTop: the NOW PLAYING card, the two switches, the interval,
     *  TUNE THE SHOW and PLAYLIST, the history's head line and its rule. Returns the first row of
     *  the history list. */
    private fun drawShow(ctx: VFDContext, ui: VFDUIState): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val c: Int = L.left
        val w: Int = L.width
        var y: Int = nowPlaying(ctx, ui, c, L.contentTop, w)

        val whenEnds: Boolean = ctx.state.showWhenEffectEnds
        y = VFDW.toggle(fb, L, c, y, w, "NEXT WHEN EFFECT ENDS", whenEnds, name = "toggle:SHOW WHEN ENDS",
                        labelColor = if (whenEnds) VFDInk.highlight else VFDInk.dim, action = {
                            MagicMakerForegroundService.setShowWhenEffectEnds(ctx.context, !ctx.state.showWhenEffectEnds)
                        })
        val buzzes: Boolean = ctx.state.showBuzzEnabled
        y = VFDW.toggle(fb, L, c, y, w, "SHOW BUZZES", buzzes, name = "toggle:SHOW BUZZES",
                        labelColor = if (buzzes) VFDInk.highlight else VFDInk.dim, action = {
                            MagicMakerForegroundService.setShowBuzz(ctx.context, !ctx.state.showBuzzEnabled)
                        })
        if (!whenEnds) {
            y = intervalSlider(ctx, ui, c, y, w)
        }

        // TUNE THE SHOW and PLAYLIST side by side (PLAYLIST under it when they do not fit).
        val tuneLabel = "TUNE THE SHOW"
        val tuneW: Int = VFDText.width(tuneLabel) + 12
        VFDW.button(fb, L, c, y, tuneW, tuneLabel, name = "button:TUNE THE SHOW", action = {
            openTune(ctx, ui)
        })
        val queued: Int = ctx.state.playlistCount
        val playlistLabel: String = if (ctx.state.playlistEnabled) "PLAYLIST $queued · ON" else "PLAYLIST $queued"
        val playlistW: Int = VFDText.width(playlistLabel) + 12
        var playlistX: Int = c + tuneW + 4
        if (playlistX + playlistW > c + w) {
            y += VFDW.ctrlH + VFDW.gap
            playlistX = c
        }
        VFDW.button(fb, L, playlistX, y, playlistW, playlistLabel, name = "button:PLAYLIST", action = {
            VFDTxScreen.openPlaylist(ctx, returnTo = tab)
        })
        y += VFDW.ctrlH + VFDW.gap

        // The history's head line (or what the last action did), CLEAR at its right, the rule.
        val made: Int = history(ctx).size
        val clearW: Int = VFDText.width("CLEAR") + 12
        VFDW.button(fb, L, c + w - clearW, y, clearW, "CLEAR", enabled = made > 0, name = "button:HISTORY CLEAR",
                    alarm = true, action = {
                        ctx.confirm("CLEAR THE SHOW HISTORY?", "Saved presets stay in the library.",
                                    confirmLabel = "CLEAR", destructive = true) {
                            ctx.store.clearShowHistory()
                            ui.setString(noteKey, "")
                        }
                    })
        val note: String = ui.string(noteKey)
        val head: String = if (note.isEmpty()) "HISTORY · $made · TAP SENDS · MENU: MORE" else VFDW.upper(note)
        fb.textFit(c, y + VFDW.ctrlText, head, w - clearW - 6, VFDSize.small,
                   if (note.isEmpty()) VFDInk.dim else VFDInk.highlight)
        y += VFDW.ctrlH + VFDW.gap
        fb.hline(c, y, w, VFDInk.dim)
        return y + 1
    }

    /** The NOW PLAYING card from row [top]: the face on the left, the label and the facts beside
     *  it, the three buttons under them, in a titled panel. Returns the next free row. */
    private fun nowPlaying(ctx: VFDContext, ui: VFDUIState, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val inner: VFDPanelInner = VFDW.panelInner(c, top, w, title = true)
        val face: Int = faceSize
        val hex: String = ctx.state.randomShowHex
        val running: Boolean = ctx.state.randomShowEnabled
        var leds: List<VFDRGB?> = List(5) { null }
        if (hex.isNotEmpty()) {
            leds = VFDRowFace.leds(hex, ctx.time)
            fb.wantsAnimation = true
        }
        val fx: Int = inner.c
        val fy: Int = inner.r
        VFDRowFace.drawBigFace(fb, fx, fy, leds, face)

        // The text column: the label (running when it is longer than the column), the facts, the
        // show's state.
        val tx0: Int = fx + face + 6
        val room: Int = inner.c + inner.w - tx0
        var label: String = VFDW.upper(VFDTxScreen.plainLabel(ctx.state.randomShowLabel))
        if (VFDText.strip(label).isEmpty()) {
            label = if (running) "ROLLING THE DICE…" else "NOTHING YET"
        }
        var ty: Int = fy + 3
        VFDRowFace.drawRunningLabel(ctx, fb, tx0, ty, label, room, VFDInk.highlight)
        ty += VFDW.line
        val facts: String = ctx.cached("imagine.facts", hex) { factsLine(hex) }
        if (facts.isEmpty()) {
            fb.textFit(tx0, ty, "START THE SHOW OR SKIP", room, VFDSize.small, VFDInk.dim)
        } else {
            fb.textFit(tx0, ty, facts, room, VFDSize.small, VFDInk.text)
        }
        ty += VFDW.line
        fb.textFit(tx0, ty, if (running) "SHOW ON" else "SHOW OFF", room, VFDSize.small,
                   if (running) VFDInk.highlight else VFDInk.dim)

        var y: Int = fy + face + 3
        val hasEffect: Boolean = hex.isNotEmpty()
        y = VFDW.buttons(fb, L, inner.c, y, inner.w,
                         listOf(if (running) "STOP SHOW" else "START SHOW", "SKIP", "SAVE THIS"),
                         primary = if (running) 0 else null, enabled = listOf(true, true, hasEffect), equal = false,
                         onSelect = { index ->
            if (index == 0) {
                toggleShow(ctx, ui)
            } else if (index == 1) {
                if (!ctx.state.running) MagicMakerForegroundService.start(ctx.context)
                MagicMakerForegroundService.skipShow(ctx.context)
                ui.setString(noteKey, "")
            } else {
                VFDTxScreen.saveToLibrary(ctx, ui, ctx.state.randomShowLabel, ctx.state.randomShowHex, noteKey)
            }
        })
        return VFDW.panel(fb, L, c, top, w, y - top + 1, title = "NOW PLAYING")
    }

    // MARK: interval

    /** The pace kept for START: what the slider was set to here, else the service's. */
    private fun intervalValue(ctx: VFDContext, ui: VFDUIState): Double {
        if (ui.has(intervalKey)) return ui.double(intervalKey, 3000.0)
        return ctx.state.randomShowIntervalMs.toDouble()
    }

    /** A new pace applies to a running show at once; otherwise it is kept for START. */
    private fun commitInterval(ctx: VFDContext, ui: VFDUIState, ms: Double) {
        ui.setDouble(intervalKey, ms)
        if (ctx.state.randomShowEnabled) {
            MagicMakerForegroundService.setRandomShow(ctx.context, true, showMilliseconds(ms))
        }
    }

    private fun toggleShow(ctx: VFDContext, ui: VFDUIState) {
        val next: Boolean = !ctx.state.randomShowEnabled
        val ms: Long = showMilliseconds(intervalValue(ctx, ui))
        if (next && !ctx.state.running) MagicMakerForegroundService.start(ctx.context)
        MagicMakerForegroundService.setRandomShow(ctx.context, next, ms)
    }

    internal fun showMilliseconds(value: Double): Long {
        if (!value.isFinite()) return 3000L
        return VFDMath.clamp(value, 0.0, 3_600_000.0).toLong()
    }

    /** SettingSlider.snap: the nearest multiple of step (halves up), kept inside the range. */
    internal fun snap(v: Double): Double {
        if (!v.isFinite()) return intervalLow
        val steps: Double = Math.floor(v / intervalStep + 0.5)
        return VFDMath.clamp(steps * intervalStep, intervalLow, intervalHigh)
    }

    /** INTERVAL MS (500..30000 step 250): [-] and [+] step it, the bar's drag follows the finger
     *  and commits on release. */
    private fun intervalSlider(ctx: VFDContext, ui: VFDUIState, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val low: Double = intervalLow
        val high: Double = intervalHigh
        val step: Double = intervalStep
        val value: Double = intervalValue(ctx, ui)
        val dragging: Boolean = ui.bool(intervalDragKey)
        val raw: Double = if (dragging) ui.double(intervalDraftKey, value) else value
        val shown: Double = snap(raw)
        val frac: Double = (shown - low) / (high - low)
        val valueText: String = VFDMath.roundHalfAway(shown).toString()
        val end: Int = VFDW.slider(fb, L, c, top, w, "INTERVAL MS", valueText, frac,
                                   name = "slider:INTERVAL", canDec = value > low, canInc = value < high,
                                   onDec = {
                                       ui.setBool(intervalDragKey, false)
                                       commitInterval(ctx, ui, snap(value - step))
                                   },
                                   onInc = {
                                       ui.setBool(intervalDragKey, false)
                                       commitInterval(ctx, ui, snap(value + step))
                                   })
        // The bar's drag: the value follows the finger and is committed on release.
        val barRow: Int = VFDW.groupTop(L, top) + VFDW.labelH
        val bx: Int = c + VFDW.stepW + 4
        val bw: Int = w - 2 * (VFDW.stepW + 4)
        VFDW.tap(fb, bx - 2, barRow, bw + 4, VFDW.ctrlH, "slider:INTERVAL:bar", drag = { fraction, ended ->
            val span: Double = (bw + 4).toDouble()
            val barW: Double = maxOf(1, bw).toDouble()
            val pos: Double = (fraction * span - 2.0) / barW
            val f: Double = VFDMath.clamp(pos, 0.0, 1.0)
            val ms: Double = low + f * (high - low)
            if (ended) {
                ui.setBool(intervalDragKey, false)
                commitInterval(ctx, ui, snap(ms))
            } else {
                ui.setDouble(intervalDraftKey, ms)
                ui.setBool(intervalDragKey, true)
            }
        })
        return end
    }

    // MARK: - History

    private fun send(ctx: VFDContext, hex: String, label: String) {
        MagicMakerForegroundService.transmit(ctx.context, hex, label)
    }

    /** HISTORY: every effect the show has made, newest first, in a list that scrolls about ten
     *  rows at a time, from row [listTop] to the bottom of the content. Each row plays its
     *  effect; a tap sends it, SAVE puts it in the library, MENU (or a hold) opens its menu. */
    private fun drawHistory(ctx: VFDContext, ui: VFDUIState, listTop: Int) {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val c: Int = L.left
        val w: Int = L.width
        val viewH: Int = L.contentBottom - listTop
        if (viewH <= 0) return
        val items: List<ShowHistoryEntry> = history(ctx)
        if (items.isEmpty()) {
            fb.text(c, listTop + 4, "NOTHING YET — START THE SHOW", VFDSize.small, VFDInk.dim)
            fb.text(c, listTop + 4 + VFDW.line, "EVERY EFFECT IT MAKES LANDS HERE", VFDSize.small, VFDInk.dim)
            return
        }
        // Ten rows fill the window; never smaller than a face needs.
        val rowH: Int = maxOf(19, viewH / 10)
        val total: Int = items.size * rowH
        val s: Int = ctx.scroll(historyRegion, limit = total - viewH)
        val shownRows: Int = VFDTxScreen.clippedRows(fb, listTop, viewH)
        fb.scrollRegion(historyRegion, 0, listTop, fb.cols, viewH, contentRows = total - viewH + shownRows)
        fb.pushClip(0, listTop, fb.cols, viewH, dy = -s)
        val saveW: Int = VFDText.width("SAVE") + 8
        // [MENU] [SAVE] at the row's right edge.
        val menuW: Int = VFDText.width("MENU") + 8
        val sideW: Int = saveW + 2 + menuW
        // Only the rows that reach the window are drawn (and animated).
        val first: Int = maxOf(0, s / rowH)
        val last: Int = minOf(items.size - 1, (s + viewH - 1) / rowH)
        for (index in first..last) {
            val item: ShowHistoryEntry = items[index]
            val ry: Int = listTop + index * rowH
            VFDRowFace.drawFace(fb, c + 1, ry + 1, VFDRowFace.leds(item.hex, ctx.time), minOf(19, rowH - 2))
            val tx0: Int = c + 22
            val room: Int = w - 22 - sideW - 4
            val label: String = VFDW.upper(VFDTxScreen.plainLabel(item.label))
            val ty: Int = ry + (rowH - 7) / 2
            VFDRowFace.drawRunningLabel(ctx, fb, tx0, ty, label, room, VFDInk.text)
            fb.tap(c, ry, w - sideW - 2, rowH, name = "history:${item.id}", action = {
                send(ctx, item.hex, item.label)
                ui.setString(noteKey, "SENT: " + VFDTxScreen.plainLabel(item.label))
            }, long = {
                showHistoryActions(ctx, ui, item)
            })
            val by: Int = ry + (rowH - 11) / 2
            val mx: Int = c + w - sideW
            fb.box(mx, by, menuW, 11, VFDInk.dim)
            fb.text(mx + 4, by + 2, "MENU", VFDSize.small, VFDInk.text)
            fb.tap(mx, ry, menuW + 1, rowH, name = "history:menu:${item.id}", action = {
                showHistoryActions(ctx, ui, item)
            })
            val sx: Int = c + w - saveW
            fb.box(sx, by, saveW, 11, VFDInk.dim)
            fb.text(sx + 4, by + 2, "SAVE", VFDSize.small, VFDInk.highlight)
            fb.tap(sx, ry, saveW, rowH, name = "history:save:${item.id}", action = {
                VFDTxScreen.saveToLibrary(ctx, ui, item.label, item.hex, noteKey)
            })
            fb.hline(c, ry + rowH - 1, w, VFDInk.dim)
        }
        fb.popClip()
        VFDW.listScrollbar(fb, listTop, viewH, total, s)
        fb.wantsAnimation = true
    }

    /** A history row's menu: SEND, MORE LIKE THIS, ADD TO PLAYLIST, SAVE, LOAD IN LAB, SHARE AS
     *  QR, COPY LINK, REMOVE. */
    private fun showHistoryActions(ctx: VFDContext, ui: VFDUIState, entry: ShowHistoryEntry) {
        val plain: String = VFDTxScreen.plainLabel(entry.label)
        val items: List<VFDMenuItem> = listOf(
            VFDMenuItem("Send") {
                send(ctx, entry.hex, entry.label)
                ui.setString(noteKey, "SENT: $plain")
            },
            VFDMenuItem("More like this") { openVariations(ctx, ui, entry.label, entry.hex) },
            VFDMenuItem("Add to playlist") { VFDTxScreen.addToPlaylist(ctx, ui, entry.label, entry.hex, noteKey) },
            VFDMenuItem("Save to library") { VFDTxScreen.saveToLibrary(ctx, ui, entry.label, entry.hex, noteKey) },
            VFDMenuItem("Load in Lab") { ctx.loadInLab(entry.hex, plain) },
            VFDMenuItem("Share as QR") { VFDTxScreen.share(ctx, entry.label, entry.hex) },
            VFDMenuItem("Copy link") { VFDTxScreen.copyLink(ctx, ui, entry.label, entry.hex, noteKey) },
            VFDMenuItem("Remove from history", destructive = true) { ctx.store.removeShowHistory(entry.id) },
        )
        ctx.menu(plain, items)
    }

    // MARK: - More like this

    /** The variations on show: what they are of, and the set made last. Main thread only; the
     *  set itself is made on a worker thread (it runs the band engine). */
    private object Variations {
        const val count: Int = 12
        var sourceLabel: String = ""
        var sourceHex: String = ""
        var items: List<BandVariations.Made> = emptyList()
        /** A set is being made. */
        var making: Boolean = false
        /** Goes up with every request: a slower, older one does not replace a newer set. */
        var serial: Int = 0
        val main: Handler = Handler(Looper.getMainLooper())

        fun make(label: String, hex: String, done: () -> Unit) {
            sourceLabel = label
            sourceHex = hex
            items = emptyList()
            making = true
            serial += 1
            val mine: Int = serial
            Thread {
                val made: List<BandVariations.Made> = try {
                    BandVariations.of(hex, count)
                } catch (e: Exception) {
                    emptyList()
                }
                main.post {
                    if (mine == serial) {
                        items = made
                        making = false
                        done()
                    }
                }
            }.start()
        }
    }

    /** MORE LIKE THIS: makes the variations of an effect and opens their page. */
    private fun openVariations(ctx: VFDContext, ui: VFDUIState, label: String, hex: String) {
        Variations.make(VFDTxScreen.plainLabel(label), hex) { ctx.redraw() }
        ctx.setScroll(variationsRegion, 0)
        ui.setString(variationsNoteKey, "")
        ui.setInt(variationsSentKey, -1)
        ui.setBool(variationsOpenKey, true)
    }

    /** The variations of one effect as animated tiles, two to a row: a tap sends one, a hold
     *  opens its menu (save, playlist, more like it, share). */
    private fun drawVariations(ctx: VFDContext, ui: VFDUIState) {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val model: Variations = Variations
        val c: Int = L.left
        val w: Int = L.width
        var y: Int = L.contentTop
        y = VFDW.buttons(fb, L, c, y, w, listOf("← BACK", "NEW SET", "ORIGINAL"), equal = false, onSelect = { index ->
            if (index == 0) {
                ui.setBool(variationsOpenKey, false)
            } else if (index == 1) {
                model.make(model.sourceLabel, model.sourceHex) { ctx.redraw() }
                ui.setInt(variationsSentKey, -1)
                ui.setString(variationsNoteKey, "")
            } else {
                send(ctx, model.sourceHex, model.sourceLabel)
                ui.setInt(variationsSentKey, -1)
                ui.setString(variationsNoteKey, "SENT THE ORIGINAL")
            }
        })
        fb.textFit(c, y + 1, "LIKE: " + VFDW.upper(model.sourceLabel), w, VFDSize.small, VFDInk.text)
        y += VFDW.line
        val note: String = ui.string(variationsNoteKey)
        val head: String = if (note.isEmpty()) "TAP SENDS · HOLD: SAVE, PLAYLIST, MORE" else VFDW.upper(note)
        fb.textFit(c, y + 1, head, w, VFDSize.small, if (note.isEmpty()) VFDInk.dim else VFDInk.highlight)
        y += VFDW.line + 2
        fb.hline(c, y, w, VFDInk.dim)
        val listTop: Int = y + 1
        val viewH: Int = L.contentBottom - listTop
        if (viewH <= 0) return
        val items: List<BandVariations.Made> = model.items
        if (model.making) {
            fb.text(c, listTop + 4, "MAKING VARIATIONS…", VFDSize.small, VFDInk.dim)
            return
        }
        if (items.isEmpty()) {
            fb.text(c, listTop + 4, "NO VARIATIONS OF THIS ONE", VFDSize.small, VFDInk.dim)
            fb.text(c, listTop + 4 + VFDW.line, "IT CARRIES NO LIGHT EFFECT TO CHANGE", VFDSize.small, VFDInk.dim)
            return
        }
        // Two tiles to a row: the face, then the label on two lines beside it.
        val gapX = 4
        val tileW: Int = VFDMath.floorDiv(w - gapX, 2)
        val tileH = 25
        val rowCount: Int = (items.size + 1) / 2
        val total: Int = rowCount * tileH
        val s: Int = ctx.scroll(variationsRegion, limit = total - viewH)
        val shownRows: Int = VFDTxScreen.clippedRows(fb, listTop, viewH)
        fb.scrollRegion(variationsRegion, 0, listTop, fb.cols, viewH, contentRows = total - viewH + shownRows)
        fb.pushClip(0, listTop, fb.cols, viewH, dy = -s)
        val sent: Int = ui.int(variationsSentKey, -1)
        for ((index, item) in items.withIndex()) {
            val tx0: Int = c + (index % 2) * (tileW + gapX)
            val ty0: Int = listTop + (index / 2) * tileH
            val screenTop: Int = ty0 - s
            if (screenTop + tileH <= listTop || screenTop >= listTop + viewH) continue
            VFDRowFace.drawFace(fb, tx0 + 2, ty0 + 2, VFDRowFace.leds(item.hex, ctx.time), 19)
            val textX: Int = tx0 + 24
            val lines: List<String> = VFDText.wrap(VFDW.upper(item.label), tileW - 26)
            var lineY: Int = ty0 + 3
            for (line in lines.take(2)) {
                fb.text(textX, lineY, line, VFDSize.small, if (index == sent) VFDInk.highlight else VFDInk.text)
                lineY += VFDW.line - 1
            }
            fb.box(tx0, ty0, tileW, tileH - 2, if (index == sent) VFDInk.highlight else VFDInk.dim)
            // Sent and saved under a name that says what it is a variation of.
            val fullLabel: String = model.sourceLabel + " · " + item.label
            fb.tap(tx0, ty0, tileW, tileH - 2, name = "variation:$index", action = {
                send(ctx, item.hex, fullLabel)
                ui.setInt(variationsSentKey, index)
                ui.setString(variationsNoteKey, "SENT: " + item.label)
            }, long = {
                showVariationActions(ctx, ui, fullLabel, item.hex)
            })
        }
        fb.popClip()
        VFDW.listScrollbar(fb, listTop, viewH, total, s)
        fb.wantsAnimation = true
    }

    /** A variation tile's menu: SAVE TO LIBRARY, ADD TO PLAYLIST, MORE LIKE THIS, LOAD IN LAB,
     *  SHARE AS QR, COPY LINK. */
    private fun showVariationActions(ctx: VFDContext, ui: VFDUIState, label: String, hex: String) {
        val key: String = variationsNoteKey
        val items: List<VFDMenuItem> = listOf(
            VFDMenuItem("Save to library") { VFDTxScreen.saveToLibrary(ctx, ui, label, hex, key) },
            VFDMenuItem("Add to playlist") { VFDTxScreen.addToPlaylist(ctx, ui, label, hex, key) },
            VFDMenuItem("More like this") { openVariations(ctx, ui, label, hex) },
            VFDMenuItem("Load in Lab") { ctx.loadInLab(hex, label) },
            VFDMenuItem("Share as QR") { VFDTxScreen.share(ctx, label, hex) },
            VFDMenuItem("Copy link") { VFDTxScreen.copyLink(ctx, ui, label, hex, key) },
        )
        ctx.menu(label, items)
    }

    // MARK: - Tune the show

    private fun openTune(ctx: VFDContext, ui: VFDUIState) {
        ui.setBool(tuneOpenKey, true)
        ctx.setPageScroll(0)
    }

    private fun closeTune(ctx: VFDContext, ui: VFDUIState) {
        ui.setBool(tuneOpenKey, false)
        ctx.setPageScroll(0)
    }

    private fun saveShowOptions(ctx: VFDContext, options: BandShowOptions) {
        ctx.store.saveShowOptions(options)
        ctx.redraw()
    }

    /** Text wrapped full width, as given. Returns the next free row. */
    private fun tuneNote(ctx: VFDContext, c: Int, y: Int, w: Int, s: String, color: Int = VFDInk.dim): Int =
        VFDW.textBlock(ctx.fb, ctx.L, c, y, w, s, color = color)

    /** TUNE THE SHOW: which kinds of effect the random show may make, no flashing, how fast, and
     *  "only these colours" as a grid of the 29 palette colours to tap in and out. A page that
     *  scrolls: returns its end row. */
    private fun drawTune(ctx: VFDContext, ui: VFDUIState): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val c: Int = L.left
        val w: Int = L.width
        val options: BandShowOptions = ctx.store.getShowOptions()
        var y: Int = L.contentTop
        val backW: Int = VFDText.width("← BACK") + 12
        VFDW.button(fb, L, c, y, backW, "← BACK", name = "button:TUNE BACK", action = {
            closeTune(ctx, ui)
        })
        fb.textFit(c + backW + 6, y + VFDW.ctrlText, "TUNE THE SHOW", w - backW - 6, VFDSize.small, VFDInk.highlight)
        y += VFDW.ctrlH + VFDW.gap + 2
        y = tuneNote(ctx, c, y, w, "What the random light show may make. Now: " + options.summary + ".", VFDInk.text)
        if (!options.isEverything) {
            y = VFDW.button(fb, L, c, y, null, "ALLOW EVERYTHING", action = {
                saveShowOptions(ctx, BandShowOptions.all)
            })
        }
        y = VFDW.label(fb, L, c, y, w, "KINDS OF EFFECT", color = VFDInk.highlight)
        for (which in BandShowOptions.Kind.values()) {
            val on: Boolean = options.allows(which)
            y = VFDW.toggle(fb, L, c, y, w, which.label, on, name = "toggle:SHOW KIND " + which.rawValue,
                            labelColor = if (on) VFDInk.highlight else VFDInk.dim, action = {
                                saveShowOptions(ctx, options.setting(which, !on))
                            })
        }
        if (options.allowedBases.isEmpty()) {
            y = tuneNote(ctx, c, y, w, "Every kind is off: the show plays steady colours.")
        }
        y = VFDW.label(fb, L, c, y, w, "FLASHING", color = VFDInk.highlight)
        val calm: Boolean = options.noFlashing
        y = VFDW.toggle(fb, L, c, y, w, "NO FLASHING", calm, name = "toggle:SHOW NO FLASHING",
                        labelColor = if (calm) VFDInk.highlight else VFDInk.dim, action = {
                            saveShowOptions(ctx, options.copy(noFlashing = !calm))
                        })
        val left = ArrayList<String>()
        for (id in BandShowOptions.flashingBuiltIns) {
            val b: BandBlocks.BuiltIn? = BandBlocks.builtIn(id)
            if (b != null) left.add(b.name)
        }
        left.addAll(BandShowOptions.flashingRecipes)
        y = tuneNote(ctx, c, y, w, "Leaves out: " + left.joinToString(", ") +
            " — and anything else the band's engine shows going on and off twice a second or faster.")
        y = VFDW.label(fb, L, c, y, w, "HOW FAST", color = VFDInk.highlight)
        val speeds: List<Int> = options.allowedSpeeds
        for (step in 0 until 4) {
            val on: Boolean = step in speeds
            val only: Boolean = on && speeds.size == 1
            val title: String = BandShowOptions.speedLabels.getOrNull(step) ?: "Speed $step"
            y = VFDW.toggle(fb, L, c, y, w, title, on, enabled = !only, name = "toggle:SHOW SPEED $step",
                            labelColor = if (on) VFDInk.highlight else VFDInk.dim, action = {
                                saveShowOptions(ctx, options.togglingSpeed(step))
                            })
        }
        y = tuneNote(ctx, c, y, w, "The time one frame lasts; a pass is 30 frames. At least one stays on.")
        y = VFDW.label(fb, L, c, y, w, "ONLY THESE COLOURS", color = VFDInk.highlight)
        val picked: List<Int> = if (options.restrictsColours) options.allowedColours else emptyList()
        var words = "None picked: the show uses every colour. Tap colours to keep it to them."
        if (picked.isNotEmpty()) {
            words = "${picked.size} picked. Effects that bring their own colours, and RGB, are left out."
        }
        y = tuneNote(ctx, c, y, w, words, if (picked.isEmpty()) VFDInk.dim else VFDInk.text)
        val cols = 8
        val gap = 3
        val bw: Int = (w - (cols - 1) * gap) / cols
        val bh: Int = bw + 10
        for (i in 0 until BandShowOptions.colourCount) {
            val x: Int = c + (i % cols) * (bw + gap)
            val ty: Int = y + (i / cols) * (bh + gap)
            val code: String = "%02X".format(i)
            val on: Boolean = i in picked
            fb.fill(x, ty, bw, bw, fb.rgb(VFDColors.starlightGlow(i)))
            if (on) {
                fb.box(x - 1, ty - 1, bw + 2, bh + 1, VFDInk.highlight)
            }
            fb.text(VFDW.cx(x, bw, code), ty + bw + 2, code, VFDSize.small, if (on) VFDInk.highlight else VFDInk.dim)
            VFDW.tap(fb, x, ty, bw, bh, "showcolour:$i", action = {
                saveShowOptions(ctx, options.togglingColour(i))
            })
        }
        val rows: Int = (BandShowOptions.colourCount + cols - 1) / cols
        y += rows * (bh + gap) + VFDW.gap
        if (picked.isNotEmpty()) {
            y = VFDW.button(fb, L, c, y, null, "EVERY COLOUR", action = {
                saveShowOptions(ctx, options.copy(palette = emptyList()))
            })
        }
        return y + VFDW.gap
    }
}
