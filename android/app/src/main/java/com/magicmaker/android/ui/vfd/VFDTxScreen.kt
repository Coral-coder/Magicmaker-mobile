package com.magicmaker.android.ui.vfd

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.LifecycleOwner
import com.magicmaker.android.core.BandCheck
import com.magicmaker.android.core.EffectLink
import com.magicmaker.android.core.EffectPlaylist
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.core.LivePacketSection
import com.magicmaker.android.core.LivePacketSort
import com.magicmaker.android.core.MagicCategory
import com.magicmaker.android.core.MagicPacket
import com.magicmaker.android.core.PacketBuilder
import com.magicmaker.android.core.PlaylistEntry
import com.magicmaker.android.core.TxQuick
import com.magicmaker.android.core.StarlightColors
import com.magicmaker.android.service.MagicMakerForegroundService
import com.magicmaker.android.ui.UiPrefs
import java.lang.ref.WeakReference

/**
 * TX tab in the VFD theme: tools/vfd/screens/tx.py on the real library and the Android TX loop
 * (port of ios/MagicMaker/VFD/VFDTxScreen.swift, behaviour of the standard TransmitTab).
 *
 * Pinned controls ([VIBRATE] [INTERROGATE], the collapsible TX LOOP block with LOOP and the
 * 61-stop interval slider of TxLoopSettingsSection, CLASS n/8, the hint and the status line), a
 * divider, then the library (allTransmitPackets() grouped by LivePacketSort, the selected packet
 * inverted) in its own scroll region with the header of the section at the top pinned under the
 * divider. Rows: tap sends (and moves a running loop to it), hold opens the packet menu, swipe
 * left deletes, swipe right recategorizes, as TxSwipeRow / PacketActionSheet do. The colours
 * named in a row's subtitle get a true-colour swatch before each name; a packet with a playable
 * effect shows it on a small live band face in front of the row instead (VFDRowFace).
 * Between the controls and the library: GRID / LIST and the SEARCH row. GRID shows the whole
 * library as small tiles of just the live band face, as many across as fit (tap sends, hold opens
 * the row's menu); SEARCH filters the whole library by label or hex. FAVOURITES and the folders are groups of their
 * own above the sections. PLAYLIST opens the show playlist as a page over the controls (also
 * reached from the IMAGINE tab: VFDImagineScreen).
 */
object VFDTxScreen : VFDScreen {
    override val title: String = "TX"

    const val hint: String = "TAP TX · HOLD MENU · SWIPE ← DEL · SWIPE → RECAT"
    const val emptyText: String = "NO TX LIBRARY — RUN RX SESSION"
    /** Scroll region id of the library list. */
    const val listRegion: String = "list"
    /** The line in place of the hint after a library action (added, saved, refused); "" = the hint. */
    const val libraryNoteKey: String = "libraryNote"
    /** The search text (in memory; "" = the whole library). */
    const val searchKey: String = "search"
    /** Scroll region id of the grid. */
    const val gridRegion: String = "grid"
    /** A grid tile's band face, and the gap between tiles. */
    const val tileFace: Int = 29
    const val tileGap: Int = 4
    /** Keys of the groups that are not sections (they start with "*", so they never match a
     *  section title). */
    const val favouritesGroup: String = "*FAV"
    const val folderPrefix: String = "*F:"
    /** A section header block in the list: sectionGap - gap rows of air, then the header line and
     *  its rule (tx.py HEAD_H). */
    val headH: Int = VFDW.sectionGap - VFDW.gap + VFDW.sectionH

    /** UI keys of the values TransmitTab takes from the service again when it is composed (see
     *  [onShow]). */
    private val visitKeys: List<String> = listOf(
        "loopOn", "loopEpoch", "sel", "selEpoch", "intervalSec", "intervalEpoch", "dragging", "dragStop",
    )

    override fun headerRight(ctx: VFDContext): VFDHeaderRight? = null

    /** TransmitTab enters composition afresh each time the tab is shown, so the values it shadows
     *  the service with start over: the LOOP switch, the selected packet and the interval are the
     *  service's again (a tap since, or an interval set with the loop off, is dropped; no slider
     *  drag either). The CLASS filter stays, as the VFD keeps a tab's view state while the app runs
     *  (the collapsed sections and the loop block's fold are UiPrefs anyway). The app's return to
     *  the foreground keeps everything, as the standard tab's composition lives on through
     *  ON_STOP / ON_START. */
    override fun onShow(ctx: VFDContext) {
        if (VFDForegroundReturn.isReturn(ctx)) return
        val ui: VFDUIState = ctx.ui
        for (key in visitKeys) {
            ui.remove(key)
        }
    }

    override fun draw(ctx: VFDContext): Int? {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val ui: VFDUIState = ctx.ui
        val st: TxState = state(ctx, ui)
        // The controls stay put (the standard tab keeps them above the list): undo any page scroll.
        val scroll: Int = -fb.originY
        fb.pushClip(0, L.contentTop + scroll, fb.cols, L.contentH, dy = scroll)
        if (ui.bool(playlistOpenKey)) {
            drawPlaylist(ctx, ui)
            fb.popClip()
            return null
        }
        val div: Int = drawControls(ctx, ui, st)
        fb.hline(L.left, div, L.width, VFDInk.dim)
        val listTop: Int = drawLibraryBar(ctx, ui, st, top = div + 1)
        if (st.grid) {
            drawGrid(ctx, ui, st, listTop)
        } else {
            drawList(ctx, ui, st, listTop)
        }
        fb.popClip()
        return null
    }

    // MARK: - State (read only; derived from the service state and this tab's UI state)

    /** TransmitTab's in-memory SectionFilterDropdown set (every section until changed). */
    private fun visibleSections(ui: VFDUIState): Set<LivePacketSection> {
        if (!ui.has("visible")) return LivePacketSection.entries.toSet()
        val names: Set<String> = ui.strings("visible")
        return LivePacketSection.entries.filter { it.name in names }.toSet()
    }

    /** Goes up each time a draw or a tap sees one of the service values below change. */
    private var epochSeq: Int = 0

    /** The keys of TransmitTab's remember(...) / LaunchedEffect(...): a number that stays the same
     *  until [value] changes, and is new after every change (also a change back to an earlier
     *  value). A memo (ctx.cached), so draw stays free of visible state. */
    private fun epoch(ctx: VFDContext, key: String, value: Any?): Int =
        ctx.cached(key, value) {
            epochSeq += 1
            epochSeq
        }

    private fun loopEpoch(ctx: VFDContext): Int = epoch(ctx, "tx.epoch.loop", ctx.state.txLoopEnabled)

    private fun selEpoch(ctx: VFDContext): Int =
        epoch(ctx, "tx.epoch.sel", Pair(ctx.state.txLoopPacketId, ctx.state.storeRevision))

    private fun intervalEpoch(ctx: VFDContext): Int = epoch(ctx, "tx.epoch.interval", ctx.state.txLoopIntervalMs)

    /** TransmitTab.loopOn: remember(state.txLoopEnabled) — the switch's own value until the
     *  service's flag changes. */
    private fun loopOn(ctx: VFDContext, ui: VFDUIState): Boolean {
        if (ui.has("loopOn") && ui.int("loopEpoch") == loopEpoch(ctx)) {
            return ui.bool("loopOn")
        }
        return ctx.state.txLoopEnabled
    }

    /** TransmitTab.selectedTxId: remember(state.txLoopPacketId, storeRev) — the last tapped packet
     *  until the loop's packet or the store changes, else the loop's packet; then the
     *  LaunchedEffect(allPackets) fix-up (the first packet when the wanted one is gone). */
    private fun selection(ctx: VFDContext, ui: VFDUIState, library: TxLibrary): Long {
        val loopId: Long = ctx.state.txLoopPacketId
        var wanted: Long = loopId
        if (ui.has("sel") && ui.int("selEpoch") == selEpoch(ctx)) {
            wanted = ui.string("sel").toLongOrNull() ?: loopId
        }
        return library.validSelection(wanted)
    }

    /** TransmitTab.intervalSec: txLoopIntervalMs / 1000f, or the last committed slider value until
     *  the service's interval changes (LaunchedEffect(state.txLoopIntervalMs)). */
    private fun interval(ctx: VFDContext, ui: VFDUIState): Float {
        if (ui.has("intervalSec") && ui.int("intervalEpoch") == intervalEpoch(ctx)) {
            return ui.double("intervalSec").toFloat()
        }
        return ctx.state.txLoopIntervalMs / 1000f
    }

    /** Favourites and folders bump the store's revision when they change. */
    private fun library(ctx: VFDContext): TxLibrary =
        ctx.cached("tx.library", ctx.state.storeRevision) {
            TxLibrary.make(ctx.store.allTransmitPackets(), ctx.store.favouriteHexes(), ctx.store.packetFolders())
        }

    /** What the list shows for [query] (TxQuick.normalized): the whole library without one, else
     *  the packets whose label or hex matches, grouped the same way. Rebuilt only when the query or
     *  the library changes. */
    private fun shownLibrary(ctx: VFDContext, whole: TxLibrary, query: String): TxLibrary {
        if (query.isEmpty()) return whole
        return ctx.cached("tx.shown", Pair(ctx.state.storeRevision, query)) {
            val matching: List<MagicPacket> = ctx.store.allTransmitPackets().filter {
                TxQuick.matches(it.label, it.hex, query)
            }
            TxLibrary.make(matching, ctx.store.favouriteHexes(), ctx.store.packetFolders())
        }
    }

    /** The folded groups of the list: the folded sections by title, and the folded FAVOURITES /
     *  folder groups by their group keys. */
    private fun collapsedGroups(ctx: VFDContext): Set<String> {
        val out = HashSet<String>()
        for (section in UiPrefs.loadCollapsedTx(ctx.context)) {
            out.add(section.title)
        }
        for (key in ctx.store.getTxCollapsedGroups()) {
            if (key.startsWith("*")) out.add(key)
        }
        return out
    }

    private fun state(ctx: VFDContext, ui: VFDUIState): TxState {
        val library: TxLibrary = library(ctx)
        val query: String = TxQuick.normalized(ui.string(searchKey))
        // A search looks through everything: no folded group and no CLASS filter hides a match.
        val searching: Boolean = query.isNotEmpty()
        val shown: TxLibrary = shownLibrary(ctx, library, query)
        val collapsed: Set<String> = if (searching) emptySet() else collapsedGroups(ctx)
        val visible: Set<LivePacketSection> = if (searching) LivePacketSection.entries.toSet() else visibleSections(ui)
        val layout: TxLayout = ctx.cached("tx.layout", listOf(ctx.state.storeRevision, query, collapsed, visible)) {
            TxLayout.build(shown, collapsed, visible)
        }
        return TxState(
            library = library,
            shown = shown,
            query = query,
            found = if (searching) shown.count else library.count,
            grid = ctx.store.getTxLibraryGrid(),
            layout = layout,
            selectedId = selection(ctx, ui, library),
            intervalSec = interval(ctx, ui),
            loopOn = loopOn(ctx, ui),
            dragging = ui.bool("dragging"),
            dragStop = ui.int("dragStop"),
            collapsed = collapsed,
            visible = visible,
            loopSettingsCollapsed = UiPrefs.isTxLoopSettingsCollapsed(ctx.context),
        )
    }

    /** "%.1f" as the standard tab formats seconds. */
    private fun seconds(v: Float): String = "%.1f".format(v)

    /** TransmitTab's statusLabel: "ON · 3.0S · LABEL" / "ON · 3.0S" while the loop is on. */
    private fun loopStatusLabel(st: TxState): String? {
        if (!st.loopOn) return null
        val label: String? = st.library.labels[st.selectedId]
        if (label != null) {
            return "ON · " + seconds(st.intervalSec) + "S · " + label.uppercase()
        }
        return "ON · " + seconds(st.intervalSec) + "S"
    }

    /** The Material slider's value at stop [stop] of 0.5 .. 30 s with 59 steps (lerp). */
    private fun stopSeconds(stop: Int): Float {
        val clamped: Int = VFDMath.clamp(stop, 0, VFDW.loopLastStop)
        val f: Float = clamped.toFloat() / VFDW.loopLastStop.toFloat()
        return (1f - f) * VFDW.loopMin.toFloat() + f * VFDW.loopMax.toFloat()
    }

    /** SettingSlider.onCommit's (sec * 1000).toLong(). */
    private fun millis(sec: Float): Long = (sec * 1000).toLong()

    // MARK: - Controls

    /** The pinned controls block from L.contentTop. Returns the row of the divider under it. */
    private fun drawControls(ctx: VFDContext, ui: VFDUIState, st: TxState): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val c: Int = L.left
        val w: Int = L.width
        var y: Int = L.contentTop

        // [VIBRATE] [INTERROGATE]
        y = VFDW.buttons(fb, L, c, y, w, listOf("VIBRATE", "INTERROGATE"), equal = false, onSelect = { index ->
            if (index == 0) {
                MagicMakerForegroundService.vibrate(ctx.context)
            } else {
                MagicMakerForegroundService.transmit(ctx.context, PacketBuilder.WAKEUP_PING, "Interrogate")
            }
        })

        // Loop header: chevron + "HIDE TX LOOP" / "TX LOOP SETTINGS", loop status right-aligned.
        val folded: Boolean = st.loopSettingsCollapsed
        val headTitle: String = if (folded) "TX LOOP SETTINGS" else "HIDE TX LOOP"
        val ty: Int = y + 3
        if (folded) {
            VFDW.chevron(fb, c, ty, false, VFDInk.dim)
        } else {
            VFDW.chevronUp(fb, c, ty, VFDInk.dim)
        }
        val tend: Int = fb.text(c + 11, ty, headTitle, VFDSize.small, VFDInk.highlight)
        val status: String? = loopStatusLabel(st)
        if (status != null) {
            val room: Int = c + w - (tend - 1 + 7)
            fb.textRight(c + w - 1, ty, VFDText.fit(status, room), VFDSize.small, VFDInk.dim)
        }
        fb.tap(c, y - 1, w, VFDW.tapRows, name = "loop:settings", action = {
            val now: Boolean = UiPrefs.isTxLoopSettingsCollapsed(ctx.context)
            UiPrefs.saveTxLoopSettingsCollapsed(ctx.context, !now)
        })
        y += VFDW.ctrlH + VFDW.gap

        if (!folded) {
            y = VFDW.toggle(fb, L, c, y, w, "LOOP", st.loopOn, enabled = st.selectedId >= 0,
                            labelColor = VFDInk.highlight, action = {
                                setLoop(ctx, ui, !loopOn(ctx, ui))
                            })
            // Pace: the interval below, or again as soon as the effect has played out.
            val whenEnds: Boolean = ctx.state.loopWhenEffectEnds
            y = VFDW.toggle(fb, L, c, y, w, "REPEAT WHEN EFFECT ENDS", whenEnds, name = "toggle:LOOP WHEN ENDS",
                            labelColor = if (whenEnds) VFDInk.highlight else VFDInk.dim, action = {
                                MagicMakerForegroundService.setLoopWhenEffectEnds(ctx.context, !ctx.state.loopWhenEffectEnds)
                            })
            if (!whenEnds) {
                y = intervalSlider(ctx, ui, st, c, y, w)
            }
        }

        // SectionFilterDropdown
        val total: Int = LivePacketSection.entries.size
        val shownCount: Int = visibleSections(ui).size
        val classEnd: Int = VFDW.menuButton(fb, L, c, y, "CLASS $shownCount/$total", name = "menu:CLASS", action = {
            showFilter(ctx, ui)
        })
        // An effect from another phone: a pasted link or hex, saved to this library.
        val importLabel = "IMPORT TEXT"
        if (classEnd + 4 + VFDText.width(importLabel) + 12 <= c + w) {
            VFDW.button(fb, L, classEnd + 4, y, null, importLabel, name = "button:IMPORT TEXT", action = {
                askImport(ctx, ui, libraryNoteKey)
            })
        }
        y += VFDW.ctrlH + VFDW.gap
        // The show playlist (the show itself and its history are on the IMAGINE tab).
        val queued: Int = ctx.state.playlistCount
        val playlistLabel: String = if (ctx.state.playlistEnabled) "PLAYLIST $queued · ON" else "PLAYLIST $queued"
        VFDW.menuButton(fb, L, c, y, playlistLabel, name = "menu:PLAYLIST", action = {
            openPlaylist(ctx, returnTo = "")
        })
        y += VFDW.ctrlH + VFDW.gap

        // Hint (or what the last library action did), then the status line set apart by the
        // group gap.
        y += VFDW.groupGap
        val libraryNote: String = ui.string(libraryNoteKey)
        for ((hintLine, line) in VFDW.tokenLines(hint, w).withIndex()) {
            if (libraryNote.isEmpty()) {
                fb.text(c, y, line, VFDSize.small, VFDInk.dim)
            } else if (hintLine == 0) {
                fb.textFit(c, y, VFDW.upper(libraryNote), w, VFDSize.small, VFDInk.highlight)
            }
            y += VFDW.line
        }
        y += VFDW.groupGap
        // Alarm ink when the last packet did not go out.
        val statusInk: Int = if (ctx.state.sendFailed) VFDInk.alarm else VFDInk.dim
        y = VFDW.statusLine(fb, L, c, y, w, ctx.state.status, color = statusInk)
        return y + 1
    }

    /** TxLoopSettingsSection's SettingSlider: "3.0S INTERVAL" (the live value while dragging) over
     *  the 61-stop bar; the bar's drag follows the thumb and commits on release. */
    private fun intervalSlider(ctx: VFDContext, ui: VFDUIState, st: TxState, c: Int, r: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val shown: Float = if (st.dragging) stopSeconds(st.dragStop) else st.intervalSec
        val labelText: String = seconds(shown) + "S INTERVAL"
        val end: Int = VFDW.intervalSlider(fb, L, c, r, w, labelText, shown.toDouble())
        val top: Int = if (r > L.contentTop) r + VFDW.groupGap else r
        val barY: Int = top + VFDW.labelH
        fb.tap(c, barY - 6, w, VFDW.tapRows, name = "slider:INTERVAL:bar", drag = { fraction, ended ->
            val stop: Int = stopAt(fraction)
            if (ended) {
                ui.setBool("dragging", false)
                commitInterval(ctx, ui, stopSeconds(stop))
            } else {
                ui.setInt("dragStop", stop)
                ui.setBool("dragging", true)
            }
        })
        return end
    }

    /** The slider stop under a finger at [fraction] of the bar. */
    private fun stopAt(fraction: Double): Int {
        val clamped: Double = VFDMath.clamp(fraction, 0.0, 1.0)
        return VFDMath.clamp(VFDMath.roundHalfAway(clamped * VFDW.loopLastStop.toDouble()), 0, VFDW.loopLastStop)
    }

    // MARK: - Library list

    /** The library under the divider: section headers and packet rows in a scroll region, the
     *  header of the section at the top pinned under the divider (tx.py draw()). */
    private fun drawList(ctx: VFDContext, ui: VFDUIState, st: TxState, listTop: Int) {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val bottom: Int = L.contentBottom
        val viewH: Int = bottom - listTop
        if (viewH <= 0) return
        if (st.shown.groups.isEmpty()) {
            drawEmpty(fb, L, listTop, viewH, if (st.query.isEmpty()) emptyText else "NOTHING FOUND — × CLEARS THE SEARCH")
            return
        }
        val layout: TxLayout = st.layout
        val total: Int = layout.height
        val s: Int = ctx.scroll(listRegion, limit = total - viewH)
        // The renderer's drag limit is contentRows minus the region's clipped height: register it
        // so that limit is total - viewH, the one used here.
        val shownRows: Int = clippedRows(fb, listTop, viewH)
        fb.scrollRegion(listRegion, 0, listTop, fb.cols, viewH, contentRows = total - viewH + shownRows)

        // Pinned section header: once a header block has scrolled up to listTop it stays drawn
        // there and the window starts under it; when the next header block moves into the pinned
        // rows, the window starts at that block instead (no header cut or shown twice).
        var pinned: Int = -1
        var top: Int = listTop
        var p: Int = -1
        for ((k, lineIndex) in layout.heads.withIndex()) {
            if (listTop + layout.lines[lineIndex].y - s <= listTop) {
                p = k
            }
        }
        if (p >= 0) {
            val next: Int? = if (p + 1 < layout.heads.size) listTop + layout.lines[layout.heads[p + 1]].y - s else null
            if (next != null && next < listTop + headH) {
                top = next
            } else {
                pinned = layout.heads[p]
                top = listTop + headH
            }
        }

        // The list scrolls inside rows listTop until bottom; lines cut by the window edges are
        // hidden, and so are their (then too short) tap rectangles.
        fb.pushClip(0, listTop, fb.cols, viewH, dy = -s)
        val windowTop: Int = top
        val win: VFDWindow = VFDW.snappedWindow(fb, top = windowTop, bottom = bottom) { target ->
            drawLines(ctx, ui, st, layout, target, listTop, s, windowTop, bottom)
        }
        val firstTap: Int = fb.taps.size
        fb.pushClip(0, win.top - fb.originY, fb.cols, win.bottom - win.top)
        drawLines(ctx, ui, st, layout, fb, listTop, s, windowTop, bottom)
        fb.popClip()
        dropShortTaps(fb, firstTap)
        fb.popClip()

        if (pinned >= 0) {
            // Drawn at its scroll-0 place; the clip takes one row of the window for its 15-row tap.
            val line: TxLine = layout.lines[pinned]
            fb.pushClip(0, listTop, fb.cols, headH + 1)
            drawHeader(ctx, fb, st, line.group, listTop)
            fb.popClip()
        }

        VFDW.listScrollbar(fb, listTop, viewH, total, s)
    }

    /** Drops the taps from index [from] that the window cut below the minimum tap height. */
    private fun dropShortTaps(fb: VFDFrameBuffer, from: Int) {
        val taps: MutableList<VFDHit> = fb.taps
        var i: Int = taps.size - 1
        while (i >= from) {
            if (taps[i].h < VFDW.tapRows) {
                taps.removeAt(i)
            }
            i -= 1
        }
    }

    /** Rows of r until r + h (drawing coordinates) inside the current clip. */
    internal fun clippedRows(fb: VFDFrameBuffer, r: Int, h: Int): Int = VFDRowFace.clippedRows(fb, r, h)

    /** The lines of the list that reach screen rows from - 2 until to + 2, at their unscrolled
     *  rows (the clip's origin applies the scroll). */
    private fun drawLines(ctx: VFDContext, ui: VFDUIState, st: TxState, layout: TxLayout, target: VFDFrameBuffer,
                          listTop: Int, scroll: Int, from: Int, to: Int) {
        // First line that can reach the window (binary search on the sorted line offsets).
        var lo = 0
        var hi: Int = layout.lines.size
        while (lo < hi) {
            val mid: Int = (lo + hi) ushr 1
            val line: TxLine = layout.lines[mid]
            if (listTop + line.y - scroll + line.h < from - 2) lo = mid + 1 else hi = mid
        }
        var i: Int = lo
        while (i < layout.lines.size) {
            val line: TxLine = layout.lines[i]
            val screenTop: Int = listTop + line.y - scroll
            if (screenTop > to + 2) break
            val y: Int = listTop + line.y
            // The layout is a memo of this library; never index past it all the same.
            val group: TxGroup? = st.shown.groups.getOrNull(line.group)
            if (group != null) {
                if (line.row < 0) {
                    drawHeader(ctx, target, st, line.group, y)
                } else {
                    val row: TxRow? = group.rows.getOrNull(line.row)
                    if (row != null) drawRow(ctx, ui, target, st, row, y)
                }
            }
            i += 1
        }
    }

    /** CollapsibleSectionHeader: chevron, title, 3-digit count; a tap folds or opens the section. */
    private fun drawHeader(ctx: VFDContext, fb: VFDFrameBuffer, st: TxState, groupIndex: Int, y: Int) {
        val L: VFDLayout = ctx.L
        val group: TxGroup = st.shown.groups.getOrNull(groupIndex) ?: return
        val folded: Boolean = group.key in st.collapsed
        VFDW.section(fb, L, L.left, y, L.width, group.title, count = group.rows.size, collapsed = folded,
                     name = "section:" + VFDW.upper(group.key),
                     action = { toggleCollapsed(ctx, group) })
    }

    /** Folds or opens a group: a section through UiPrefs (shared with the standard tab), FAVOURITES
     *  or a folder through the store's own key. */
    private fun toggleCollapsed(ctx: VFDContext, group: TxGroup) {
        // During a search everything is shown unfolded, so a header tap must not silently flip the
        // saved fold state the user sees once the search is cleared.
        if (ctx.ui.string(searchKey).isNotEmpty()) return
        val section: LivePacketSection? = group.section
        if (section != null) {
            val now: Set<LivePacketSection> = UiPrefs.loadCollapsedTx(ctx.context)
            UiPrefs.saveCollapsedTx(ctx.context, if (section in now) now - section else now + section)
        } else {
            val now: Set<String> = ctx.store.getTxCollapsedGroups().filter { it.startsWith("*") }.toSet()
            ctx.store.saveTxCollapsedGroups(if (group.key in now) now - group.key else now + group.key)
        }
        ctx.redraw()
    }

    /** TxSwipeRow: label, hex (dim), "CATEGORY · COLOURS" with a true-colour swatch before each
     *  named colour; tap sends, hold opens the menu, swipe left deletes, swipe right
     *  recategorizes. */
    private fun drawRow(ctx: VFDContext, ui: VFDUIState, fb: VFDFrameBuffer, st: TxState, row: TxRow, y: Int) {
        val L: VFDLayout = ctx.L
        val packet: MagicPacket = row.packet
        val tag: String? = if (row.favourite) "FAV" else null
        // A packet with a playable effect shows it on a small live band face in front of the row
        // (VFDRowFace) instead of the colour swatches; its subtitle is then plain text.
        if (L.width >= VFDRowFace.inset + 60 && VFDRowFace.plays(packet.hex)) {
            VFDRowFace.packetRow(ctx, fb, L, L.left, y, L.width, packet.label, packet.hex, subtitle = row.subtitle,
                                 tag = tag, selected = packet.id == st.selectedId, hexColor = VFDInk.dim,
                                 action = { selectPacket(ctx, ui, packet) },
                                 long = { showActions(ctx, ui, packet) },
                                 swipeLeft = { askDelete(ctx, packet) },
                                 swipeRight = { askRecategorize(ctx, packet) })
            return
        }
        // The subtitle line is kept (a blank placeholder) and drawn below with its swatches.
        VFDW.packetRow(fb, L, L.left, y, L.width, packet.label, packet.hex, subtitle = " ", tag = tag,
                       selected = packet.id == st.selectedId, hexColor = VFDInk.dim,
                       action = { selectPacket(ctx, ui, packet) },
                       long = { showActions(ctx, ui, packet) },
                       swipeLeft = { askDelete(ctx, packet) },
                       swipeRight = { askRecategorize(ctx, packet) })
        var sy: Int = y + 3 + VFDW.line
        if (packet.hex.isNotEmpty()) sy += VFDW.line
        drawSubtitle(fb, L.left, sy, L.width, row)
    }

    /** The subtitle line as packetRow draws it (dim, uppercase, cut with … at the row's width),
     *  with a 5 x 5 swatch in the colour's true RGB before every palette colour name. */
    private fun drawSubtitle(fb: VFDFrameBuffer, c: Int, y: Int, w: Int, row: TxRow) {
        val limit: Int = c + w
        var x: Int = c + 2
        val segments: List<TxSegment> = row.segments
        for (seg in segments) {
            val text: String = seg.text
            val sw: Int = if (seg.color != null) swatchW else 0
            if (x + sw + VFDText.width(text) > limit) {
                // Cut here: the swatch when it and one character still fit, then the text with "…".
                if (seg.color != null && x + sw + VFDText.width(1) <= limit) {
                    swatch(fb, x, y, seg.color)
                    x += sw
                }
                fb.textFit(x, y, text, limit - x, VFDSize.small, VFDInk.dim)
                return
            }
            if (seg.color != null) {
                swatch(fb, x, y, seg.color)
                x += sw
            }
            x = fb.text(x, y, text, VFDSize.small, VFDInk.dim)
        }
    }

    /** Cells a swatch takes before its name: 5 lit cells and 3 cells of air. */
    private const val swatchW: Int = 8

    /** A 5 x 5 swatch of palette colour [index] (labSwatchColor); "Off" stays an unlit ring. */
    private fun swatch(fb: VFDFrameBuffer, x: Int, y: Int, index: Int) {
        if ((index and 0x1F) == 0x1D) {
            VFDW.led(fb, x, y + 1, null, size = 5)
        } else {
            fb.fill(x, y + 1, 5, 5, fb.rgb(VFDColors.labSwatch(index)))
        }
    }

    /** "NO TX LIBRARY — RUN RX SESSION" (or another line), centred in the list area. */
    private fun drawEmpty(fb: VFDFrameBuffer, L: VFDLayout, listTop: Int, viewH: Int, text: String) {
        val lines: List<String> = VFDText.wrap(text, L.width)
        var y: Int = listTop + VFDMath.floorDiv(viewH - lines.size * VFDW.line, 2)
        for (line in lines) {
            fb.text(VFDW.cx(L.left, L.width, line), y, line, VFDSize.small, VFDInk.dim)
            y += VFDW.line
        }
    }

    // MARK: - Actions (run from taps, never from draw)

    /** SectionFilterDropdown: one row per section (ticked when shown); a pick toggles it and the
     *  menu opens again, as the standard dropdown stays open. */
    private fun showFilter(ctx: VFDContext, ui: VFDUIState) {
        val visible: Set<LivePacketSection> = visibleSections(ui)
        val items = ArrayList<VFDMenuItem>()
        for (section in LivePacketSection.entries) {
            val on: Boolean = section in visible
            val itemLabel: String = section.title.uppercase() + if (on) " ✓" else ""
            items.add(VFDMenuItem(itemLabel) {
                val now: Set<LivePacketSection> = visibleSections(ui)
                val next: Set<LivePacketSection> = if (section in now) now - section else now + section
                ui.setStrings("visible", next.map { it.name }.toSet())
                showFilter(ctx, ui)
            })
        }
        ctx.menu("CLASS ${visible.size}/${LivePacketSection.entries.size}", items)
    }

    /** onSelectPacket: select it, send it, and make it the loop's packet while the loop is on. */
    private fun selectPacket(ctx: VFDContext, ui: VFDUIState, packet: MagicPacket) {
        val loopOn: Boolean = loopOn(ctx, ui)
        val sec: Float = interval(ctx, ui)
        ui.setInt("selEpoch", selEpoch(ctx))
        ui.setString("sel", packet.id.toString())
        MagicMakerForegroundService.transmit(ctx.context, packet.hex, packet.label)
        if (ui.string(libraryNoteKey).isNotEmpty()) {
            ui.setString(libraryNoteKey, "")
        }
        if (loopOn) {
            MagicMakerForegroundService.setTxLoop(ctx.context, enabled = true, packetId = packet.id,
                                                  intervalMs = millis(sec))
        }
    }

    /** onLoopOnChange: the switch, the service started when needed, the loop on the selection. */
    private fun setLoop(ctx: VFDContext, ui: VFDUIState, enabled: Boolean) {
        val packetId: Long = selection(ctx, ui, library(ctx))
        val sec: Float = interval(ctx, ui)
        ui.setInt("loopEpoch", loopEpoch(ctx))
        ui.setBool("loopOn", enabled)
        if (enabled && !ctx.state.running) MagicMakerForegroundService.start(ctx.context)
        if (packetId >= 0) {
            MagicMakerForegroundService.setTxLoop(ctx.context, enabled = enabled, packetId = packetId,
                                                  intervalMs = millis(sec))
        }
    }

    /** onIntervalCommit: the new interval, and the loop's when it is on. */
    private fun commitInterval(ctx: VFDContext, ui: VFDUIState, sec: Float) {
        val packetId: Long = selection(ctx, ui, library(ctx))
        val loopOn: Boolean = loopOn(ctx, ui)
        ui.setInt("intervalEpoch", intervalEpoch(ctx))
        ui.setDouble("intervalSec", sec.toDouble())
        if (loopOn && packetId >= 0) {
            MagicMakerForegroundService.setTxLoop(ctx.context, enabled = true, packetId = packetId,
                                                  intervalMs = millis(sec))
        }
    }

    /** The packet menu (PacketActionSheet): TRANSMIT, the favourite / folder / playlist / share
     *  rows, LOAD IN LAB, RENAME, RECATEGORIZE, DELETE. */
    private fun showActions(ctx: VFDContext, ui: VFDUIState, packet: MagicPacket) {
        val starred: Boolean = ctx.store.isFavourite(packet.hex)
        val items: List<VFDMenuItem> = listOf(
            VFDMenuItem("Transmit") { selectPacket(ctx, ui, packet) },
            VFDMenuItem(if (starred) "Remove from favourites" else "Add to favourites") {
                ctx.store.setFavourite(packet.hex, !starred)
                ui.setString(libraryNoteKey, (if (starred) "NOT A FAVOURITE NOW: " else "FAVOURITE: ") + packet.label)
            },
            VFDMenuItem("Move to folder…") { askFolder(ctx, ui, packet) },
            VFDMenuItem("Add to playlist") { addToPlaylist(ctx, ui, packet.label, packet.hex, libraryNoteKey) },
            VFDMenuItem("Share as QR") { share(ctx, packet.label, packet.hex) },
            VFDMenuItem("Copy link") { copyLink(ctx, ui, packet.label, packet.hex, libraryNoteKey) },
            VFDMenuItem("Load in Lab") { ctx.loadInLab(packet.hex, packet.label) },
            VFDMenuItem("Rename") { askRename(ctx, packet) },
            VFDMenuItem("Recategorize") { askRecategorize(ctx, packet) },
            VFDMenuItem("Delete", destructive = true) { askDelete(ctx, packet) },
        )
        ctx.menu(packet.label, items)
    }

    /** MOVE TO FOLDER…: the folders in use (the packet's own ticked), NEW FOLDER… and NO FOLDER.
     *  A packet in a folder is listed in that folder's group instead of its section. */
    private fun askFolder(ctx: VFDContext, ui: VFDUIState, packet: MagicPacket) {
        val hex: String = packet.hex
        val label: String = packet.label
        val current: String? = ctx.store.folderOf(hex)
        val items = ArrayList<VFDMenuItem>()
        var selectedIndex: Int? = null
        for (folderName in ctx.store.folderNames()) {
            val mine: Boolean = current == folderName
            if (mine) selectedIndex = items.size
            items.add(VFDMenuItem(if (mine) "$folderName ✓" else folderName) {
                ctx.store.setFolder(hex, folderName)
                ui.setString(libraryNoteKey, "IN FOLDER $folderName: $label")
            })
        }
        items.add(VFDMenuItem("New folder…") {
            ctx.prompt("New folder", message = "A name for the folder", text = "", keyboard = VFDKeyboard.text) { entered ->
                val folderName: String = com.magicmaker.android.core.TxLibrary.folderName(entered)
                if (folderName.isNotEmpty()) {
                    ctx.store.setFolder(hex, folderName)
                    ui.setString(libraryNoteKey, "IN FOLDER $folderName: $label")
                }
            }
        })
        items.add(VFDMenuItem("No folder", enabled = current != null) {
            ctx.store.setFolder(hex, null)
            ui.setString(libraryNoteKey, "OUT OF ITS FOLDER: $label")
        })
        ctx.menu("Folder · $label", items, selected = selectedIndex)
    }

    /** RenameDialog: "Rename packet", the field starts with the label; SAVE needs a non-blank one. */
    private fun askRename(ctx: VFDContext, packet: MagicPacket) {
        val packetId: Long = packet.id
        ctx.prompt("Rename packet", text = packet.label, keyboard = VFDKeyboard.text) { entered ->
            if (entered.isNotBlank()) {
                ctx.store.renamePacket(packetId, entered)
            }
        }
    }

    /** CategoryPickerDialog: one row per MagicCategory. */
    private fun askRecategorize(ctx: VFDContext, packet: MagicPacket) {
        val packetId: Long = packet.id
        val items = ArrayList<VFDMenuItem>()
        for (category in MagicCategory.entries) {
            items.add(VFDMenuItem(category.name) { ctx.store.recategorizePacket(packetId, category) })
        }
        ctx.menu("Recategorize · " + packet.label, items)
    }

    /** ConfirmDeleteDialog "Delete from TX library?": the label uppercased, then the hex. */
    private fun askDelete(ctx: VFDContext, packet: MagicPacket) {
        val packetId: Long = packet.id
        val upperLabel: String = packet.label.uppercase()
        val message: String = if (packet.hex.isEmpty()) upperLabel else upperLabel + "\n" + packet.hex
        ctx.confirm("Delete from TX library?", message, confirmLabel = "DELETE", destructive = true) {
            ctx.store.deletePacketById(packetId)
        }
    }

    // MARK: - GRID / LIST, search

    /** The row between the controls and the library: [GRID] [LIST] (the one showing is solid),
     *  then the search box: SEARCH, or the search text with "N FOUND" and a × that clears it.
     *  Taps "library:GRID", "library:LIST", "search", "search:clear". Returns the library's top row. */
    private fun drawLibraryBar(ctx: VFDContext, ui: VFDUIState, st: TxState, top: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val y: Int = top + 2
        var x: Int = L.left
        val gridW: Int = VFDText.width("GRID") + 10
        VFDW.button(fb, L, x, y, gridW, "GRID", primary = st.grid, name = "library:GRID", action = {
            ctx.store.saveTxLibraryGrid(true)
            ctx.redraw()
        })
        x += gridW + 3
        val listW: Int = VFDText.width("LIST") + 10
        VFDW.button(fb, L, x, y, listW, "LIST", primary = !st.grid, name = "library:LIST", action = {
            ctx.store.saveTxLibraryGrid(false)
            ctx.redraw()
        })
        x += listW + 4
        val boxW: Int = L.left + L.width - x
        val searching: Boolean = st.query.isNotEmpty()
        if (boxW >= VFDText.width(8)) {
            fb.box(x, y, boxW, VFDW.ctrlH, if (searching) VFDInk.highlight else VFDInk.dim)
            val typed: String = ui.string(searchKey)
            val ask: () -> Unit = {
                ctx.prompt("Search the library", message = "Part of a name, or hex digits", text = typed,
                           keyboard = VFDKeyboard.text) { entered ->
                    setSearch(ctx, ui, entered)
                }
            }
            val ty: Int = y + VFDW.ctrlText
            if (searching) {
                val clearW = 13
                val found: String = TxQuick.foundText(st.found)
                val foundW: Int = VFDText.width(found)
                val inner: Int = boxW - 8 - clearW
                var room: Int = inner
                if (inner >= foundW + 6 + VFDText.width(4)) {
                    fb.text(x + boxW - clearW - 2 - foundW, ty, found, VFDSize.small, VFDInk.dim)
                    room = inner - foundW - 6
                }
                fb.textFit(x + 4, ty, VFDW.upper(st.query), room, VFDSize.small, VFDInk.highlight)
                VFDW.tap(fb, x, y, boxW - clearW, VFDW.ctrlH, "search", action = ask)
                fb.vline(x + boxW - clearW, y + 2, VFDW.ctrlH - 4, VFDInk.dim)
                fb.text(x + boxW - clearW + 4, ty, "×", VFDSize.small, VFDInk.text)
                VFDW.tap(fb, x + boxW - clearW, y, clearW, VFDW.ctrlH, "search:clear", action = {
                    setSearch(ctx, ui, "")
                })
            } else {
                fb.textFit(x + 4, ty, "SEARCH…", boxW - 8, VFDSize.small, VFDInk.dim)
                VFDW.tap(fb, x, y, boxW, VFDW.ctrlH, "search", action = ask)
            }
        }
        return y + VFDW.ctrlH + 2
    }

    /** The search text typed (or "" from the ×): both the list and the grid start from the top. */
    private fun setSearch(ctx: VFDContext, ui: VFDUIState, typed: String) {
        ui.setString(searchKey, typed.trim())
        ctx.setScroll(listRegion, 0)
        ctx.setScroll(gridRegion, 0)
    }

    /** What GRID shows: the whole library (the folders, then the sections the CLASS filter keeps,
     *  or what the search found), in the list's order, each packet once. The FAVOURITES group is
     *  left out, so a favourite stays in the section or folder it is in rather than being pulled
     *  to the top; GRID only changes the layout. Folding does not apply: the grid has no headers. */
    private fun gridRows(st: TxState): List<TxRow> {
        val out = ArrayList<TxRow>()
        val seen = HashSet<String>()
        for (group in st.shown.groups) {
            if (group.key == favouritesGroup) continue
            val section: LivePacketSection? = group.section
            if (section != null && st.query.isEmpty() && section !in st.visible) continue
            for (row in group.rows) {
                if (seen.add("${row.packet.id}-${row.packet.hex}")) out.add(row)
            }
        }
        return out
    }

    /** GRID: the whole library as small tiles packed as many across as fit, in their own scroll
     *  region. A tile is only the packet's live band face; a packet with no effect the face can
     *  play shows its name instead (running as a ticker when it is wider than the tile). A tap
     *  sends, a hold opens the row's menu. Only whole rows of tiles are drawn. Taps "tile:<index>". */
    private fun drawGrid(ctx: VFDContext, ui: VFDUIState, st: TxState, listTop: Int) {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val bottom: Int = L.contentBottom
        val viewH: Int = bottom - listTop
        if (viewH <= 0) return
        val rows: List<TxRow> = gridRows(st)
        if (rows.isEmpty()) {
            val text: String = if (st.query.isEmpty()) emptyText else "NOTHING FOUND — × CLEARS THE SEARCH"
            drawEmpty(fb, L, listTop, viewH, text)
            return
        }
        val gap: Int = tileGap
        val face: Int = tileFace
        val cols: Int = maxOf(3, (L.width + gap) / (face + 4 + gap))
        val tileW: Int = (L.width - (cols - 1) * gap) / cols
        val tileH: Int = 2 + face + 2
        val pitch: Int = tileH + gap
        val lineCount: Int = (rows.size + cols - 1) / cols
        val top: Int = listTop + 2
        val total: Int = 2 + lineCount * pitch
        val s: Int = ctx.scroll(gridRegion, limit = total - viewH)
        val shownRows: Int = clippedRows(fb, listTop, viewH)
        fb.scrollRegion(gridRegion, 0, listTop, fb.cols, viewH, contentRows = total - viewH + shownRows)
        fb.pushClip(0, listTop, fb.cols, viewH, dy = -s)
        for ((index, row) in rows.withIndex()) {
            val col: Int = index % cols
            val line: Int = index / cols
            val x: Int = L.left + col * (tileW + gap)
            val ty: Int = top + line * pitch
            val screenTop: Int = ty - s
            // Whole tiles only (a view shorter than one tile shows what fits).
            val whole: Boolean = screenTop >= listTop && screenTop + tileH <= bottom
            val cut: Boolean = viewH < tileH + 2 && screenTop < bottom && screenTop + tileH > listTop
            if (!whole && !cut) continue
            val packet: MagicPacket = row.packet
            val selected: Boolean = packet.id == st.selectedId
            fb.box(x, ty, tileW, tileH, if (selected) VFDInk.highlight else VFDInk.dim)
            if (VFDRowFace.plays(packet.hex)) {
                val fx: Int = x + (tileW - face) / 2
                val fy: Int = ty + 2
                drawTileFace(fb, fx, fy, VFDRowFace.leds(packet.hex, ctx.time), face)
            } else {
                // Nothing for the face to play: the name stands in for it.
                val label: String = VFDW.upper(plainLabel(packet.label))
                val room: Int = tileW - 4
                val lw: Int = VFDText.width(label)
                val ink: Int = if (selected) VFDInk.highlight else VFDInk.text
                val ly: Int = ty + (tileH - VFDW.line) / 2
                if (lw <= room) {
                    fb.text(x + 2 + (room - lw) / 2, ly, label, VFDSize.small, ink)
                } else {
                    VFDRowFace.drawRunningLabel(ctx, fb, x + 2, ly, label, room, ink)
                }
            }
            VFDW.tap(fb, x, ty, tileW, tileH, "tile:$index", action = {
                selectPacket(ctx, ui, packet)
            }, long = {
                showActions(ctx, ui, packet)
            })
        }
        fb.popClip()
        VFDW.listScrollbar(fb, listTop, viewH, total, s)
        // The faces play.
        fb.wantsAnimation = true
    }

    /** A tile's band face: the diffused face at [size], or five LED discs for the dots style. */
    private fun drawTileFace(fb: VFDFrameBuffer, x: Int, y: Int, leds: List<VFDRGB?>, size: Int) {
        if (VFDBandFace.draw(fb, x, y, leds, VFDBandFace.style, size)) return
        val step: Int = maxOf(1, (size - 7 - 4) / 2)
        for ((z, spot) in com.magicmaker.android.core.BandLayout.spot.withIndex()) {
            val lx: Int = x + 2 + spot.col * step
            val ly: Int = y + 2 + spot.row * step
            val rgb: VFDRGB? = leds.getOrNull(z)
            if (rgb != null) {
                VFDW.led(fb, lx, ly, 0, size = 7, fill = rgb)
            } else {
                VFDW.led(fb, lx, ly, null, size = 7)
            }
        }
    }

    // MARK: - Shared row actions of the playlist page here and of the IMAGINE tab's history and
    // variation pages (VFDImagineScreen)

    /** A show effect's label without the show's "Show: " in front. */
    fun plainLabel(label: String): String = if (label.startsWith("Show: ")) label.substring(6) else label

    /** Saves an effect as a preset of the library; the page's note line says how it went. */
    internal fun saveToLibrary(ctx: VFDContext, ui: VFDUIState, label: String, hex: String, noteKey: String) {
        val name: String = plainLabel(label)
        val refusal: String? = ctx.store.saveCustomPreset(name, hex)
        ui.setString(noteKey, refusal ?: "SAVED TO THE LIBRARY: $name")
    }

    /** Adds an effect at the end of the show playlist; the page's note line says how it went. */
    internal fun addToPlaylist(ctx: VFDContext, ui: VFDUIState, label: String, hex: String, noteKey: String) {
        val name: String = plainLabel(label)
        val refusal: String? = ctx.store.addToPlaylist(name, hex)
        val count: Int = ctx.store.playlist().size
        ui.setString(noteKey, refusal ?: "PLAYLIST $count: + $name")
    }

    /** SHARE AS QR: a sheet with the effect's link as a QR code, the link itself, COPY and the
     *  system share sheet. */
    internal fun share(ctx: VFDContext, label: String, hex: String) {
        val name: String = plainLabel(label)
        val link: String = EffectLink.encode(name, hex)
        ctx.sheet("tx.share") { _ ->
            VFDEffectShareSheet(name, link)
        }
    }

    /** COPY LINK: the effect's magicmaker://effect link on the clipboard. */
    internal fun copyLink(ctx: VFDContext, ui: VFDUIState, label: String, hex: String, noteKey: String) {
        val name: String = plainLabel(label)
        val copied: Boolean = VFDEffectShare.copy(ctx.context, EffectLink.encode(name, hex))
        ui.setString(noteKey, if (copied) "LINK COPIED: $name" else "THE LINK COULD NOT BE COPIED")
    }

    /** IMPORT TEXT: a pasted magicmaker://effect link (or bare packet hex) is read, checked on the
     *  band engine and saved to the library. A packet the band would not play is only saved after
     *  a confirm. The field starts with an effect link found on the clipboard. */
    private fun askImport(ctx: VFDContext, ui: VFDUIState, noteKey: String) {
        val clip: String = VFDEffectShare.clipboardLink(ctx.context)
        ctx.prompt("Import effect", message = "Paste a magicmaker://effect link or the packet hex", text = clip,
                   keyboard = VFDKeyboard.text) { entered ->
            val found: EffectLink.Decoded? = EffectLink.decode(entered)
            if (found == null) {
                ui.setString(noteKey, "NOT AN EFFECT LINK OR PACKET HEX")
            } else {
                val hex: String = found.hex
                val name: String = found.label.ifEmpty { "Imported effect" }
                val save: () -> Unit = {
                    val refusal: String? = ctx.store.saveCustomPreset(name, hex)
                    ui.setString(noteKey, refusal ?: "IMPORTED TO THE LIBRARY: $name")
                }
                val verdict: BandCheck = BandCheck.check(hex)
                if (verdict.plays && verdict.lit) {
                    save()
                } else {
                    ctx.confirm("Save it anyway?", verdict.headline + "\n" + hex, confirmLabel = "SAVE",
                                destructive = false, action = save)
                }
            }
        }
    }

    // MARK: - Show playlist

    const val playlistOpenKey: String = "playlistOpen"
    const val playlistRegion: String = "playlist"
    const val playlistNoteKey: String = "playlistNote"
    /** The tab the playlist was opened from when that was not TX ("imagine"): ← BACK goes back
     *  there. "" = opened here. */
    const val playlistReturnKey: String = "playlistReturn"

    /** Opens the PLAYLIST page (it lives on the TX tab). From another tab ([returnTo] = that tab's
     *  key, e.g. IMAGINE's PLAYLIST button) the TX tab is shown and ← BACK returns there. */
    internal fun openPlaylist(ctx: VFDContext, returnTo: String) {
        val ui: VFDUIState = ctx.uiState("tx")
        ui.setString(playlistNoteKey, "")
        ui.setString(playlistReturnKey, returnTo)
        ui.setBool(playlistOpenKey, true)
        if (returnTo.isNotEmpty()) {
            ctx.selectTab("tx")
        }
    }

    /** ← BACK on the PLAYLIST page: the TX controls, or the tab it was opened from. */
    private fun closePlaylist(ctx: VFDContext, ui: VFDUIState) {
        val returnTo: String = ui.string(playlistReturnKey)
        ui.setString(playlistReturnKey, "")
        ui.setBool(playlistOpenKey, false)
        if (returnTo.isNotEmpty()) {
            ctx.selectTab(returnTo)
        }
    }

    private fun playlist(ctx: VFDContext): List<PlaylistEntry> =
        ctx.cached("tx.playlist", ctx.state.storeRevision) { ctx.store.playlist() }

    /** PLAYLIST: saved effects in order, each with its own time. Each row plays its effect; a
     *  tap opens the row's menu (play from here, its time, up, down, remove). */
    private fun drawPlaylist(ctx: VFDContext, ui: VFDUIState) {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val c: Int = L.left
        val w: Int = L.width
        var y: Int = L.contentTop
        val items: List<PlaylistEntry> = playlist(ctx)
        val playing: Boolean = ctx.state.playlistEnabled
        y = VFDW.buttons(fb, L, c, y, w, listOf("← BACK", if (playing) "STOP" else "START", "CLEAR"),
                         primary = if (playing) 1 else null,
                         enabled = listOf(true, playing || items.isNotEmpty(), items.isNotEmpty()), equal = false,
                         onSelect = { index ->
            if (index == 0) {
                closePlaylist(ctx, ui)
            } else if (index == 1) {
                val start: Boolean = !ctx.state.playlistEnabled
                if (start && !ctx.state.running) MagicMakerForegroundService.start(ctx.context)
                MagicMakerForegroundService.setPlaylist(ctx.context, start)
                ui.setString(playlistNoteKey, "")
            } else {
                ctx.confirm("CLEAR THE PLAYLIST?", "The effects stay in the library and the history.",
                            confirmLabel = "CLEAR", destructive = true) {
                    MagicMakerForegroundService.setPlaylist(ctx.context, false)
                    ctx.store.savePlaylist(emptyList())
                    ui.setString(playlistNoteKey, "")
                }
            }
        })
        val loop: Boolean = ctx.state.playlistLoop
        y = VFDW.toggle(fb, L, c, y, w, "LOOP", loop, name = "toggle:PLAYLIST LOOP",
                        labelColor = if (loop) VFDInk.highlight else VFDInk.dim, action = {
                            MagicMakerForegroundService.setPlaylistLoop(ctx.context, !ctx.state.playlistLoop)
                        })
        val note: String = ui.string(playlistNoteKey)
        val at: Int = ctx.state.playlistIndex
        var head = "PLAYLIST · ${items.size} · TAP A ROW FOR ITS MENU"
        if (note.isNotEmpty()) {
            head = VFDW.upper(note)
        } else if (playing && at >= 0) {
            head = "PLAYING ${at + 1}/${items.size} · " + VFDW.upper(ctx.state.playlistLabel)
        }
        fb.textFit(c, y + 1, head, w, VFDSize.small, if (note.isEmpty() && !playing) VFDInk.dim else VFDInk.highlight)
        y += VFDW.line + 2
        fb.hline(c, y, w, VFDInk.dim)
        val listTop: Int = y + 1
        val viewH: Int = L.contentBottom - listTop
        if (viewH <= 0) return
        if (items.isEmpty()) {
            fb.text(c, listTop + 4, "THE PLAYLIST IS EMPTY", VFDSize.small, VFDInk.dim)
            fb.text(c, listTop + 4 + VFDW.line, "HOLD A LIBRARY ROW, OR OPEN AN", VFDSize.small, VFDInk.dim)
            fb.text(c, listTop + 4 + 2 * VFDW.line, "IMAGINE HISTORY ROW'S MENU:", VFDSize.small, VFDInk.dim)
            fb.text(c, listTop + 4 + 3 * VFDW.line, "ADD TO PLAYLIST", VFDSize.small, VFDInk.highlight)
            return
        }
        val rowH: Int = maxOf(21, viewH / 10)
        val total: Int = items.size * rowH
        val s: Int = ctx.scroll(playlistRegion, limit = total - viewH)
        val shownRows: Int = clippedRows(fb, listTop, viewH)
        fb.scrollRegion(playlistRegion, 0, listTop, fb.cols, viewH, contentRows = total - viewH + shownRows)
        fb.pushClip(0, listTop, fb.cols, viewH, dy = -s)
        // The widest time text ("600 S") keeps the labels in one column.
        val timeW: Int = VFDText.width(5) + 4
        // Only the rows that reach the window are drawn (and animated).
        val first: Int = maxOf(0, s / rowH)
        val last: Int = minOf(items.size - 1, (s + viewH - 1) / rowH)
        for (index in first..last) {
            val item: PlaylistEntry = items[index]
            val ry: Int = listTop + index * rowH
            val current: Boolean = playing && at == index
            VFDRowFace.drawFace(fb, c + 1, ry + 1, VFDRowFace.leds(item.hex, ctx.time), minOf(19, rowH - 2))
            val tx0: Int = c + 22
            val room: Int = w - 22 - timeW - 4
            val label: String = "${index + 1} · " + VFDW.upper(item.label)
            val ty: Int = ry + (rowH - 7) / 2
            VFDRowFace.drawRunningLabel(ctx, fb, tx0, ty, label, room, if (current) VFDInk.highlight else VFDInk.text)
            val timeText: String = EffectPlaylist.timeText(item.seconds)
            val timeX: Int = c + w - VFDText.width(timeText) - 2
            if (current) {
                VFDW.badge(fb, timeX, ty, timeText, VFDInk.highlight)
            } else {
                fb.text(timeX, ty, timeText, VFDSize.small, VFDInk.dim)
            }
            fb.tap(c, ry, w, rowH, name = "playlist:${item.id}", action = {
                showPlaylistActions(ctx, ui, item, index)
            })
            fb.hline(c, ry + rowH - 1, w, VFDInk.dim)
        }
        fb.popClip()
        VFDW.listScrollbar(fb, listTop, viewH, total, s)
        fb.wantsAnimation = true
    }

    /** A playlist row's menu: PLAY FROM HERE, SEND ONCE, SET TIME…, MOVE UP, MOVE DOWN, REMOVE. */
    private fun showPlaylistActions(ctx: VFDContext, ui: VFDUIState, entry: PlaylistEntry, position: Int) {
        val store = ctx.store
        val entryId: Int = entry.id
        val count: Int = store.playlist().size
        val items: List<VFDMenuItem> = listOf(
            VFDMenuItem("Play from here") {
                // The row's place now (rows may have moved since the menu was drawn).
                val at: Int = maxOf(0, store.playlist().indexOfFirst { it.id == entryId })
                if (!ctx.state.running) MagicMakerForegroundService.start(ctx.context)
                MagicMakerForegroundService.setPlaylist(ctx.context, true, startAt = at)
                ui.setString(playlistNoteKey, "")
            },
            VFDMenuItem("Send once") {
                MagicMakerForegroundService.transmit(ctx.context, entry.hex, entry.label)
            },
            VFDMenuItem("Set time… (" + EffectPlaylist.timeText(entry.seconds) + ")") {
                askPlaylistTime(ctx, ui, entry)
            },
            VFDMenuItem("Move up", enabled = position > 0) {
                store.savePlaylist(EffectPlaylist.moving(store.playlist(), entryId, -1))
            },
            VFDMenuItem("Move down", enabled = position < count - 1) {
                store.savePlaylist(EffectPlaylist.moving(store.playlist(), entryId, 1))
            },
            VFDMenuItem("Load in Lab") { ctx.loadInLab(entry.hex, entry.label) },
            VFDMenuItem("Share as QR") { share(ctx, entry.label, entry.hex) },
            VFDMenuItem("Copy link") { copyLink(ctx, ui, entry.label, entry.hex, playlistNoteKey) },
            VFDMenuItem("Remove", destructive = true) {
                store.savePlaylist(EffectPlaylist.removing(store.playlist(), entryId))
            },
        )
        ctx.menu("${position + 1} · " + entry.label, items)
    }

    /** SET TIME…: WHEN THE EFFECT ENDS, the usual seconds, or OTHER… for any number of seconds. */
    private fun askPlaylistTime(ctx: VFDContext, ui: VFDUIState, entry: PlaylistEntry) {
        val store = ctx.store
        val entryId: Int = entry.id
        val items = ArrayList<VFDMenuItem>()
        var selectedIndex: Int? = if (entry.seconds <= 0) 0 else null
        items.add(VFDMenuItem("When the effect ends") {
            store.savePlaylist(EffectPlaylist.settingSeconds(store.playlist(), entryId, 0))
        })
        for (seconds in EffectPlaylist.secondChoices) {
            if (seconds == entry.seconds) selectedIndex = items.size
            items.add(VFDMenuItem("$seconds s") {
                store.savePlaylist(EffectPlaylist.settingSeconds(store.playlist(), entryId, seconds))
            })
        }
        items.add(VFDMenuItem("Other…") {
            val startText: String = if (entry.seconds > 0) entry.seconds.toString() else ""
            ctx.prompt("Seconds", message = "1 to ${EffectPlaylist.maxSeconds}", text = startText,
                       keyboard = VFDKeyboard.number) { entered ->
                val typed: Int? = entered.trim().toIntOrNull()
                if (typed == null || typed < 1) {
                    ui.setString(playlistNoteKey, "NOT A NUMBER OF SECONDS")
                } else {
                    store.savePlaylist(EffectPlaylist.settingSeconds(store.playlist(), entryId, typed))
                    ui.setString(playlistNoteKey, "")
                }
            }
        })
        ctx.menu("Time · " + entry.label, items, selected = selectedIndex)
    }
}

// MARK: - Library snapshot

/** A piece of a row's subtitle: its text (display case) and, for a colour name, its palette index. */
private class TxSegment(val text: String, val color: Int?)

/** One library row with its subtitle pieces ("CATEGORY · colours", or the category alone).
 *  [favourite]: the row shows the FAV tag (in its own group and in the FAVOURITES group). */
private class TxRow(val packet: MagicPacket, val favourite: Boolean) {
    val segments: List<TxSegment> by lazy { TxColorNames.segments(packet.category.name, packet.colors) }
    /** The subtitle as plain text (a row with a band face). */
    val subtitle: String
        get() = if (packet.colors.isBlank()) packet.category.name else packet.category.name + " · " + packet.colors
}

/** A group of the list. [key]: what folding goes by (a section's title, VFDTxScreen.favouritesGroup,
 *  or VFDTxScreen.folderPrefix + the folder's name); [section]: the LivePacketSection of a built-in
 *  group (the CLASS filter applies), null for FAVOURITES and folders, which always show. */
private class TxGroup(val key: String, val title: String, val section: LivePacketSection?, val rows: List<TxRow>)

/** The library as TransmitTab groups it (sections in order, labels sorted, empty ones left out). */
private class TxLibrary(
    val groups: List<TxGroup>,
    val ids: Set<Long>,
    /** Each packet's label by id (the first packet with that id). */
    val labels: Map<Long, String>,
    /** The first packet of allTransmitPackets(), or -1 for an empty library. */
    val firstId: Long,
    /** Packets in it. */
    val count: Int,
) {
    /** The wanted packet when it is in the library, otherwise the first one. */
    fun validSelection(wanted: Long): Long = if (wanted >= 0 && wanted in ids) wanted else firstId

    companion object {
        /** The canonical hex of a library row. Stored rows are canonical already (upper-case hex
         *  digits from 8301), and the whole library is walked here: those are returned as they are. */
        fun hexKey(hex: String): String {
            for (ch in hex) {
                val ok: Boolean = (ch in '0'..'9') || (ch in 'A'..'F')
                if (!ok) return HexUtils.canonicalHex(hex)
            }
            return if (hex.startsWith("8301")) hex else HexUtils.canonicalHex(hex)
        }

        /** [favourites]: canonical hexes of the starred packets; [folders]: folder name by canonical
         *  hex. The groups: FAVOURITES (when there are any), the folders by name, then the sections
         *  with everything that is in no folder. */
        fun make(all: List<MagicPacket>, favourites: Set<String> = emptySet(),
                 folders: Map<String, String> = emptyMap()): TxLibrary {
            val starred = ArrayList<TxRow>()
            val folderRows = HashMap<String, ArrayList<TxRow>>()
            val marked = HashSet<Long>()
            var loose: List<MagicPacket> = all
            if (favourites.isNotEmpty() || folders.isNotEmpty()) {
                val rest = ArrayList<MagicPacket>(all.size)
                for (packet in all) {
                    val key: String = hexKey(packet.hex)
                    val isStarred: Boolean = key in favourites
                    if (isStarred) {
                        starred.add(TxRow(packet, true))
                        marked.add(packet.id)
                    }
                    val folderName: String? = folders[key]
                    if (folderName != null) {
                        folderRows.getOrPut(folderName) { ArrayList() }.add(TxRow(packet, isStarred))
                    } else {
                        rest.add(packet)
                    }
                }
                loose = rest
            }
            val groups = ArrayList<TxGroup>()
            if (starred.isNotEmpty()) {
                groups.add(TxGroup(VFDTxScreen.favouritesGroup, "FAVOURITES", null, starred))
            }
            val folderOrder: List<String> = folderRows.keys.sortedWith(
                compareBy<String> { it.lowercase() }.thenBy { it },
            )
            for (folderName in folderOrder) {
                groups.add(TxGroup(VFDTxScreen.folderPrefix + folderName, "FOLDER · $folderName", null,
                                   folderRows[folderName] ?: emptyList()))
            }
            for ((section, packets) in LivePacketSort.groupedMagicPackets(loose)) {
                if (section !in LivePacketSection.entries || packets.isEmpty()) continue
                groups.add(TxGroup(section.title, section.title, section, packets.map { TxRow(it, it.id in marked) }))
            }
            val ids = HashSet<Long>()
            val labels = HashMap<Long, String>()
            for (packet in all) {
                if (ids.add(packet.id)) {
                    labels[packet.id] = packet.label
                }
            }
            return TxLibrary(groups, ids, labels, all.firstOrNull()?.id ?: -1L, all.size)
        }
    }
}

/** What one draw of the TX tab reads. */
private class TxState(
    /** The whole library (the selection and the loop's packet go by it). */
    val library: TxLibrary,
    /** What the list and the grid show: the whole library, or the rows the search found. */
    val shown: TxLibrary,
    /** The search text as matched (TxQuick.normalized); "" = no search. */
    val query: String,
    /** Packets the search found (the library's size without a search). */
    val found: Int,
    /** The grid of band-face tiles instead of the list. */
    val grid: Boolean,
    val layout: TxLayout,
    val selectedId: Long,
    val intervalSec: Float,
    val loopOn: Boolean,
    val dragging: Boolean,
    val dragStop: Int,
    /** Folded groups (TxGroup.key: section titles and the FAVOURITES / folder keys). */
    val collapsed: Set<String>,
    val visible: Set<LivePacketSection>,
    val loopSettingsCollapsed: Boolean,
)

// MARK: - List layout

/** One line of the list: a section header block (row -1) or a packet row; y and h in rows from
 *  the list's first row. */
private class TxLine(val y: Int, val h: Int, val group: Int, val row: Int)

/** Rows of every header block and packet row of the visible sections, as tx.py draw_library
 *  stacks them (a header block takes sectionGap - gap + sectionH + gap rows when folded; an open
 *  section's first row starts gap rows earlier, right under the rule). */
private class TxLayout(val lines: List<TxLine>, val heads: List<Int>, val height: Int) {
    companion object {
        fun rowHeight(row: TxRow): Int {
            var h = 3
            if (row.packet.hex.isNotEmpty()) h += VFDW.line
            h += VFDW.line                  // the subtitle (the category is never empty)
            return h + 7 + 3 + 1
        }

        fun build(library: TxLibrary, collapsed: Set<String>, visible: Set<LivePacketSection>): TxLayout {
            val lines = ArrayList<TxLine>()
            val heads = ArrayList<Int>()
            val headerBlock: Int = VFDW.sectionGap - VFDW.gap + VFDW.sectionH + VFDW.gap
            var y = 0
            for ((g, group) in library.groups.withIndex()) {
                if (group.section != null && group.section !in visible) continue
                heads.add(lines.size)
                if (group.key in collapsed) {
                    lines.add(TxLine(y, headerBlock, g, -1))
                    y += headerBlock
                    continue
                }
                val openBlock: Int = headerBlock - VFDW.gap
                lines.add(TxLine(y, openBlock, g, -1))
                y += openBlock
                for ((r, row) in group.rows.withIndex()) {
                    val h: Int = rowHeight(row)
                    lines.add(TxLine(y, h, g, r))
                    y += h
                }
            }
            return TxLayout(lines, heads, y)
        }
    }
}

// MARK: - Colour names

/** Palette colour names (StarlightColors, the names MagicClassifier writes into a packet's colours)
 *  to their palette index, and a subtitle split into text and colour-name pieces. */
private object TxColorNames {
    private val byName: Map<String, Int> = HashMap<String, Int>().also { m ->
        for (i in 0..0x1F) {
            val name: String = StarlightColors.palette[i] ?: continue
            m.putIfAbsent(name.lowercase(), i)
        }
    }
    private val separators: List<String> = listOf(" / ", ", ")
    private val suffixes: List<String> = listOf(" centre", " corners")

    /** Palette index of a colour token ("Pink", "Lime corners"), or null. */
    fun index(token: String): Int? {
        var t: String = token.trim().lowercase()
        for (suffix in suffixes) {
            if (t.endsWith(suffix)) t = t.removeSuffix(suffix).trim()
        }
        return byName[t]
    }

    /** "CATEGORY", then " · " and the colours split at " / " and ", " (each colour name with its
     *  palette index), all in display case. */
    fun segments(category: String, colors: String): List<TxSegment> {
        val out = ArrayList<TxSegment>()
        out.add(TxSegment(VFDW.upper(category), null))
        if (colors.isBlank()) return out
        out.add(TxSegment(" · ", null))
        var i = 0
        while (i < colors.length) {
            var at: Int = -1
            var sep = ""
            for (s in separators) {
                val k: Int = colors.indexOf(s, i)
                if (k >= 0 && (at < 0 || k < at)) {
                    at = k
                    sep = s
                }
            }
            val token: String = if (at < 0) colors.substring(i) else colors.substring(i, at)
            if (token.isNotEmpty()) out.add(TxSegment(VFDW.upper(token), index(token)))
            if (at < 0) break
            out.add(TxSegment(sep, null))
            i = at + sep.length
        }
        return out
    }
}

// MARK: - Visits

/**
 * Tells a tab's [VFDScreen.onShow] whether it is only the app's return to the foreground with that
 * tab still on screen. onShow runs then too, but a standard tab (TransmitTab, WandTab) keeps its
 * remember state through ON_STOP / ON_START and starts it over only when it enters composition
 * again: a tab change, the VFD theme turned on, the activity recreated (a new renderer and
 * context), the permissions granted. Notes the tab on screen at the activity's ON_STOP (the tab
 * cannot change in the background); the next show of TX or WAND reads the note and clears it.
 * Main thread only.
 */
internal object VFDForegroundReturn {
    /** The context of the last show: its tab is the one on screen at ON_STOP. */
    private var context: WeakReference<VFDContext>? = null
    private var owner: WeakReference<LifecycleOwner>? = null
    /** The tab on screen at the last ON_STOP and the context it was drawn by, until a show reads
     *  them. */
    private var stoppedTab: String? = null
    private var stoppedContext: WeakReference<VFDContext>? = null
    private val observer: LifecycleEventObserver = LifecycleEventObserver { _, event ->
        if (event == Lifecycle.Event.ON_STOP) {
            val ctx: VFDContext? = context?.get()
            stoppedTab = ctx?.tab
            stoppedContext = if (ctx != null) WeakReference(ctx) else null
        }
    }

    /** True when this show of [ctx]'s tab is the return to the foreground of the tab that was on
     *  screen when the app last stopped, drawn by the same context. Call once per show. */
    fun isReturn(ctx: VFDContext): Boolean {
        watch(ctx)
        val back: Boolean = stoppedTab != null && stoppedTab == ctx.tab && stoppedContext?.get() === ctx
        stoppedTab = null
        stoppedContext = null
        return back
    }

    /** Watches the activity [ctx] draws for (once per activity). */
    private fun watch(ctx: VFDContext) {
        context = WeakReference(ctx)
        val next: LifecycleOwner = ctx.context as? LifecycleOwner ?: return
        if (owner?.get() === next) return
        owner?.get()?.lifecycle?.removeObserver(observer)
        next.lifecycle.addObserver(observer)
        owner = WeakReference(next)
    }
}
