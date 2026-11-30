import CoreImage
import SwiftUI
import UIKit

/// TX tab in the VFD theme: tools/vfd/screens/tx.py on the real library and TxEngine.
///
/// Pinned controls ([VIBRATE] [INTERROGATE], the collapsible TX LOOP block with LOOP and the
/// 61-stop interval slider, CLASS n/8, the hint and the status line), a divider, then the
/// library list (allTransmitPackets() grouped like TxScreen, the loop's packet inverted) in its
/// own scroll region with the header of the section at the top pinned under the divider.
/// Rows: tap sends, hold opens the packet menu, swipe left deletes, swipe right recategorizes,
/// exactly as TxScreen's PacketRow / packetSwipeActions / packetActionSheet do.
@MainActor
enum VFDTxScreen: VFDScreen {
    static let title: String = "TX"

    static let hint: String = "TAP TX · HOLD MENU · SWIPE ← DEL · SWIPE → RECAT"
    static let emptyText: String = "NO TX LIBRARY — RUN RX SESSION"
    /// Scroll region id of the library list.
    static let listRegion: String = "list"
    /// TxScreenPrefs keys (shared with the standard screen).
    static let collapsedSectionsKey: String = "tx_collapsed_sections"
    static let loopSettingsCollapsedKey: String = "tx_loop_settings_collapsed"
    /// Folded FAVOURITES / folder groups (their VFDTxGroupKeys keys, which start with "*" so
    /// they never match a section title); this theme's own key.
    static let collapsedGroupsKey: String = "tx_collapsed_groups"
    /// The line in place of the hint after a library action (added, saved, refused); "" = the hint.
    static let libraryNoteKey: String = "libraryNote"
    /// A section header block in the list: sectionGap - gap rows of air, then the header line and
    /// its rule (tx.py HEAD_H).
    static let headH: Int = VFDW.sectionGap - VFDW.gap + VFDW.sectionH

    static func headerRight(_ ctx: VFDContext) -> (text: String, action: () -> Void)? {
        return nil
    }

    static func draw(_ ctx: VFDContext) -> Int? {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let ui: VFDUIState = ctx.ui
        let st: VFDTxState = VFDTxScreen.state(ctx, ui)
        // The controls stay put (iOS keeps them above the List): undo any page scroll.
        let scroll: Int = -fb.originY
        fb.pushClip(0, L.contentTop + scroll, fb.cols, L.contentH, dy: scroll)
        if ui.bool(VFDTxScreen.variationsOpenKey) {
            VFDTxScreen.drawVariations(ctx, ui)
            fb.popClip()
            return nil
        }
        if ui.bool(VFDTxScreen.playlistOpenKey) {
            VFDTxScreen.drawPlaylist(ctx, ui)
            fb.popClip()
            return nil
        }
        if ui.bool(VFDTxScreen.historyOpenKey) {
            VFDTxScreen.drawHistory(ctx, ui)
            fb.popClip()
            return nil
        }
        let div: Int = VFDTxScreen.drawControls(ctx, ui, st)
        fb.hline(L.left, div, L.width, VFDInk.dim)
        VFDTxScreen.drawList(ctx, ui, st, listTop: div + 1)
        fb.popClip()
        return nil
    }

    // MARK: - State (read only; derived from the engines and this tab's UI state)

    fileprivate static func allTitles() -> Set<String> {
        var out = Set<String>()
        for section in LivePacketSection.allCases {
            out.insert(section.title)
        }
        return out
    }

    /// TxScreenPrefs.loadCollapsedSections, as section titles.
    fileprivate static func collapsedSections(_ ui: VFDUIState) -> Set<String> {
        let names: [String] = ui.storedStrings(VFDTxScreen.collapsedSectionsKey)
        var wanted = Set<String>()
        for name in names {
            wanted.insert(name.uppercased())
        }
        var out = Set<String>()
        for section in LivePacketSection.allCases where wanted.contains(section.title) {
            out.insert(section.title)
        }
        return out
    }

    /// The folded groups of the list: the folded sections, and the folded FAVOURITES / folder
    /// groups by their group keys.
    fileprivate static func collapsedGroups(_ ui: VFDUIState) -> Set<String> {
        var out: Set<String> = VFDTxScreen.collapsedSections(ui)
        for key in ui.storedStrings(VFDTxScreen.collapsedGroupsKey) where key.hasPrefix("*") {
            out.insert(key)
        }
        return out
    }

    /// SectionFilterMenu's set (in memory, every section until changed).
    fileprivate static func visibleSections(_ ui: VFDUIState) -> Set<String> {
        if ui.has("visible") {
            return ui.strings("visible")
        }
        return VFDTxScreen.allTitles()
    }

    /// The selected packet as TxScreen keeps it: the loop's packet, or the last tapped one while
    /// the loop's packet has not changed since; then validSelection (the first packet when the
    /// wanted one is not in the library).
    fileprivate static func selection(_ ctx: VFDContext, _ ui: VFDUIState, _ library: VFDTxLibrary) -> Int64 {
        let loopId: Int64 = ctx.tx.txLoopPacketId
        var wanted: Int64 = loopId
        let storedLoop: Int64 = Int64(ui.int("selLoop"))
        if ui.has("sel") && storedLoop == loopId {
            wanted = Int64(ui.int("sel"))
        }
        return library.validSelection(wanted)
    }

    /// TxScreen.intervalSec: follows tx.txLoopIntervalMs, or the last committed slider value
    /// while the engine's interval has not changed since.
    fileprivate static func interval(_ ctx: VFDContext, _ ui: VFDUIState) -> Float {
        let ms: Int = ctx.tx.txLoopIntervalMs
        if ui.has("intervalSec") && ui.int("intervalMs") == ms {
            return Float(ui.double("intervalSec"))
        }
        return TxLoopInterval.seconds(fromMilliseconds: ms)
    }

    fileprivate static func state(_ ctx: VFDContext, _ ui: VFDUIState) -> VFDTxState {
        let library: VFDTxLibrary = VFDTxLibraryCache.current(ctx.store)
        let selected: Int64 = VFDTxScreen.selection(ctx, ui, library)
        let sec: Float = VFDTxScreen.interval(ctx, ui)
        let settingsCollapsed: Bool = ui.storedBool(VFDTxScreen.loopSettingsCollapsedKey, default: true)
        return VFDTxState(
            library: library,
            selectedId: selected,
            intervalSec: sec,
            dragging: ui.bool("dragging"),
            dragStop: ui.int("dragStop"),
            collapsed: VFDTxScreen.collapsedGroups(ui),
            visible: VFDTxScreen.visibleSections(ui),
            loopSettingsCollapsed: settingsCollapsed
        )
    }

    /// txStatusLineColor: alarm ink when the last packet did not go out.
    fileprivate static func statusInk(_ status: String) -> UInt8 {
        if status == TxEngine.notLinkedStatus || status == TxEngine.sendFailedStatus {
            return VFDInk.alarm
        }
        return VFDInk.dim
    }

    /// "ON · 3.0S · LABEL" while the loop runs, else nil (TxScreen.loopStatusLabel).
    fileprivate static func loopStatusLabel(_ ctx: VFDContext, _ st: VFDTxState) -> String? {
        if !ctx.tx.txLoopEnabled { return nil }
        let seconds: String = TxLoopInterval.text(st.intervalSec)
        if let label = st.library.labels[st.selectedId] {
            return "ON · " + seconds + "S · " + VFDW.upper(label)
        }
        return "ON · " + seconds + "S"
    }

    // MARK: - Controls

    /// The pinned controls block from L.contentTop. Returns the row of the divider under it.
    fileprivate static func drawControls(_ ctx: VFDContext, _ ui: VFDUIState, _ st: VFDTxState) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let tx: TxEngine = ctx.tx
        let c: Int = L.left
        let w: Int = L.width
        var y: Int = L.contentTop

        // [VIBRATE] [INTERROGATE]
        y = VFDW.buttons(fb, L, c, y, w, ["VIBRATE", "INTERROGATE"], equal: false, onSelect: { (index: Int) in
            if index == 0 {
                tx.vibrate()
            } else {
                tx.transmit(hex: PacketBuilder.wakeupPing, label: "Interrogate")
            }
        })

        // Loop header: chevron + "HIDE TX LOOP" / "TX LOOP SETTINGS", loop status right-aligned.
        let folded: Bool = st.loopSettingsCollapsed
        let headTitle: String = folded ? "TX LOOP SETTINGS" : "HIDE TX LOOP"
        let ty: Int = y + 3
        if folded {
            VFDW.chevron(fb, c, ty, false, VFDInk.dim)
        } else {
            VFDW.chevronUp(fb, c, ty, VFDInk.dim)
        }
        let tend: Int = fb.text(c + 11, ty, headTitle, .small, VFDInk.highlight)
        if let status = VFDTxScreen.loopStatusLabel(ctx, st) {
            let room: Int = c + w - (tend - 1 + 7)
            let shown: String = VFDText.fit(status, room)
            fb.textRight(c + w - 1, ty, shown, .small, VFDInk.dim)
        }
        fb.tap(c, y - 1, w, VFDW.tapRows, name: "loop:settings", action: {
            let now: Bool = ui.storedBool(VFDTxScreen.loopSettingsCollapsedKey, default: true)
            ui.setStoredBool(VFDTxScreen.loopSettingsCollapsedKey, !now)
        })
        y += VFDW.ctrlH + VFDW.gap

        if !folded {
            y = VFDW.toggle(fb, L, c, y, w, "LOOP", tx.txLoopEnabled, enabled: st.selectedId >= 0,
                            labelColor: VFDInk.highlight, action: {
                                VFDTxScreen.setLoop(ctx, ui, !tx.txLoopEnabled)
                            })
            // Pace: the interval below, or again as soon as the effect has played out.
            y = VFDW.toggle(fb, L, c, y, w, "REPEAT WHEN EFFECT ENDS", tx.loopWhenEffectEnds, name: "toggle:LOOP WHEN ENDS",
                            labelColor: tx.loopWhenEffectEnds ? VFDInk.highlight : VFDInk.dim, action: {
                                tx.setLoopWhenEffectEnds(!tx.loopWhenEffectEnds)
                            })
            if !tx.loopWhenEffectEnds {
                y = VFDTxScreen.intervalSlider(ctx, ui, st, c, y, w)
            }
        }

        // SectionFilterMenu
        let total: Int = LivePacketSection.allCases.count
        var shownCount: Int = 0
        for section in LivePacketSection.allCases where st.visible.contains(section.title) {
            shownCount += 1
        }
        let classEnd: Int = VFDW.menuButton(fb, L, c, y, "CLASS \(shownCount)/\(total)", name: "menu:CLASS", action: {
            VFDTxScreen.showFilter(ctx, ui)
        })
        // An effect from another phone: a pasted link or hex, saved to this library.
        let importLabel: String = "IMPORT TEXT"
        if classEnd + 4 + VFDText.width(importLabel) + 12 <= c + w {
            VFDW.button(fb, L, classEnd + 4, y, nil, importLabel, name: "button:IMPORT TEXT", action: {
                VFDTxScreen.askImport(ctx, ui, noteKey: VFDTxScreen.libraryNoteKey)
            })
        }
        y += VFDW.ctrlH + VFDW.gap
        // The show's effects, to send again or save to this library; next to it the playlist.
        let made: Int = tx.showHistory.count
        let historyEnd: Int = VFDW.menuButton(fb, L, c, y, tx.randomShowEnabled ? "SHOW HISTORY \(made) · SHOW ON" : "SHOW HISTORY \(made)",
                        name: "menu:SHOWHISTORY", action: {
            ui.setBool(VFDTxScreen.historyOpenKey, true)
        })
        let queued: Int = ctx.store.playlist().count
        let playlistLabel: String = tx.playlistEnabled ? "PLAYLIST \(queued) · ON" : "PLAYLIST \(queued)"
        var playlistX: Int = historyEnd + 4
        if playlistX + VFDText.width(playlistLabel) + 11 + 12 > c + w {
            // No room beside SHOW HISTORY: on its own row under it.
            y += VFDW.ctrlH + VFDW.gap
            playlistX = c
        }
        VFDW.menuButton(fb, L, playlistX, y, playlistLabel, name: "menu:PLAYLIST", action: {
            ui.setString(VFDTxScreen.playlistNoteKey, "")
            ui.setBool(VFDTxScreen.playlistOpenKey, true)
        })
        y += VFDW.ctrlH + VFDW.gap

        // Hint (or what the last library action did), then the status line set apart by the
        // group gap.
        y += VFDW.groupGap
        let libraryNote: String = ui.string(VFDTxScreen.libraryNoteKey)
        var hintLine: Int = 0
        for line in VFDW.tokenLines(VFDTxScreen.hint, w) {
            if libraryNote.isEmpty {
                fb.text(c, y, line, .small, VFDInk.dim)
            } else if hintLine == 0 {
                fb.textFit(c, y, VFDW.upper(libraryNote), w, .small, VFDInk.highlight)
            }
            hintLine += 1
            y += VFDW.line
        }
        y += VFDW.groupGap
        y = VFDW.statusLine(fb, L, c, y, w, tx.status, color: VFDTxScreen.statusInk(tx.status))
        return y + 1
    }

    /// TxIntervalSlider: VFDW.intervalSlider draws it (the marker on TxLoopInterval's stop); the
    /// bar's own drag follows the thumb in the label and commits the stop on release.
    fileprivate static func intervalSlider(_ ctx: VFDContext, _ ui: VFDUIState, _ st: VFDTxState,
                               _ c: Int, _ r: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let restStop: Int = TxLoopInterval.stop(forSeconds: st.intervalSec)
        let shownStop: Int = st.dragging ? st.dragStop : restStop
        let shownSeconds: Float = st.dragging ? TxLoopInterval.seconds(forStop: st.dragStop) : st.intervalSec
        let labelText: String = TxLoopInterval.text(shownSeconds) + "S INTERVAL"
        let markerSeconds: Double = Double(TxLoopInterval.seconds(forStop: shownStop))
        let end: Int = VFDW.intervalSlider(fb, L, c, r, w, labelText, markerSeconds)
        let top: Int = r > L.contentTop ? r + VFDW.groupGap : r
        let barY: Int = top + VFDW.labelH
        fb.tap(c, barY - 6, w, VFDW.tapRows, name: "slider:INTERVAL:bar", drag: { (fraction: Double, ended: Bool) in
            let stop: Int = VFDTxScreen.stopAt(fraction)
            if ended {
                ui.setBool("dragging", false)
                VFDTxScreen.commitInterval(ctx, ui, TxLoopInterval.seconds(forStop: stop))
            } else {
                ui.setInt("dragStop", stop)
                ui.setBool("dragging", true)
            }
        })
        return end
    }

    /// The slider position under a finger at `fraction` of the bar (Slider value rounded).
    fileprivate static func stopAt(_ fraction: Double) -> Int {
        let clamped: Double = min(max(fraction, 0.0), 1.0)
        let stop: Int = VFDMath.roundHalfAway(clamped * Double(TxLoopInterval.lastStop))
        return min(max(stop, 0), TxLoopInterval.lastStop)
    }

    // MARK: - Library list

    /// The library under the divider: section headers and packet rows in a scroll region, the
    /// header of the section at the top pinned under the divider (tx.py draw()).
    fileprivate static func drawList(_ ctx: VFDContext, _ ui: VFDUIState, _ st: VFDTxState, listTop: Int) {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let bottom: Int = L.contentBottom
        let viewH: Int = bottom - listTop
        if viewH <= 0 { return }
        if st.library.groups.isEmpty {
            VFDTxScreen.drawEmpty(fb, L, listTop: listTop, viewH: viewH)
            return
        }
        let layout: VFDTxLayout = VFDTxLayoutCache.current(st)
        let total: Int = layout.height
        let s: Int = ctx.scroll(VFDTxScreen.listRegion, limit: total - viewH)
        // The renderer's drag limit is contentRows minus the region's clipped height: register it
        // so that limit is total - viewH, the one used here.
        let shownRows: Int = VFDTxScreen.clippedRows(fb, listTop, viewH)
        fb.scrollRegion(id: VFDTxScreen.listRegion, 0, listTop, fb.cols, viewH,
                        contentRows: total - viewH + shownRows)

        // Pinned section header: once a header block has scrolled up to listTop it stays drawn
        // there and the window starts under it; when the next header block moves into the pinned
        // rows, the window starts at that block instead (no header cut or shown twice).
        var pinned: Int? = nil
        var top: Int = listTop
        var p: Int = -1
        var k: Int = 0
        for lineIndex in layout.heads {
            if listTop + layout.lines[lineIndex].y - s <= listTop {
                p = k
            }
            k += 1
        }
        if p >= 0 {
            var next: Int? = nil
            if p + 1 < layout.heads.count {
                next = listTop + layout.lines[layout.heads[p + 1]].y - s
            }
            if let n = next, n < listTop + VFDTxScreen.headH {
                top = n
            } else {
                pinned = layout.heads[p]
                top = listTop + VFDTxScreen.headH
            }
        }

        // The list scrolls inside rows listTop ..< bottom; lines cut by the window edges are
        // hidden, and so are their (then too short) tap rectangles.
        fb.pushClip(0, listTop, fb.cols, viewH, dy: -s)
        let windowTop: Int = top
        let win = VFDW.snappedWindow(fb, top: windowTop, bottom: bottom, draw: { (target: VFDFrameBuffer) in
            VFDTxScreen.drawLines(ctx, ui, st, layout, target, listTop: listTop, scroll: s,
                                  from: windowTop, to: bottom)
        })
        let firstTap: Int = fb.taps.count
        fb.pushClip(0, win.top - fb.originY, fb.cols, win.bottom - win.top)
        VFDTxScreen.drawLines(ctx, ui, st, layout, fb, listTop: listTop, scroll: s, from: windowTop, to: bottom)
        fb.popClip()
        if fb.taps.count > firstTap {
            var kept: [VFDHit] = Array(fb.taps[0..<firstTap])
            for hit in fb.taps[firstTap...] where hit.h >= VFDW.tapRows {
                kept.append(hit)
            }
            fb.taps = kept
        }
        fb.popClip()

        if let pinnedLine = pinned {
            // Drawn at its scroll-0 place; the clip takes one row of the window for its 15-row tap.
            let line: VFDTxLine = layout.lines[pinnedLine]
            fb.pushClip(0, listTop, fb.cols, VFDTxScreen.headH + 1)
            VFDTxScreen.drawHeader(fb, L, ui, st, line.group, y: listTop)
            fb.popClip()
        }

        VFDW.listScrollbar(fb, listTop, viewH, total, s)
    }

    /// Rows of r ..< r + h (drawing coordinates) inside the current clip.
    fileprivate static func clippedRows(_ fb: VFDFrameBuffer, _ r: Int, _ h: Int) -> Int {
        let clip = fb.clipRect
        let top: Int = max(r + fb.originY, clip.r)
        let bottom: Int = min(r + h + fb.originY, clip.r + clip.h)
        return max(0, bottom - top)
    }

    /// The lines of the list that reach screen rows from - 2 ..< to + 2, at their unscrolled rows
    /// (the clip's origin applies the scroll).
    fileprivate static func drawLines(_ ctx: VFDContext, _ ui: VFDUIState, _ st: VFDTxState, _ layout: VFDTxLayout,
                          _ target: VFDFrameBuffer, listTop: Int, scroll: Int, from: Int, to: Int) {
        for line in layout.lines {
            let screenTop: Int = listTop + line.y - scroll
            if screenTop + line.h < from - 2 { continue }
            if screenTop > to + 2 { break }
            let y: Int = listTop + line.y
            // The layout is a memo of this library; never index past it all the same.
            if line.group < 0 || line.group >= st.library.groups.count { continue }
            if line.row < 0 {
                VFDTxScreen.drawHeader(target, ctx.L, ui, st, line.group, y: y)
            } else {
                let rows: [VFDTxRow] = st.library.groups[line.group].rows
                if line.row >= rows.count { continue }
                VFDTxScreen.drawRow(ctx, ui, st, target, rows[line.row], y: y)
            }
        }
    }

    /// MMListSectionHeader: chevron, title, 3-digit count; a tap folds or opens the section.
    fileprivate static func drawHeader(_ fb: VFDFrameBuffer, _ L: VFDLayout, _ ui: VFDUIState, _ st: VFDTxState,
                           _ groupIndex: Int, y: Int) {
        if groupIndex < 0 || groupIndex >= st.library.groups.count { return }
        let group: VFDTxGroup = st.library.groups[groupIndex]
        let groupKey: String = group.key
        let folded: Bool = st.collapsed.contains(groupKey)
        VFDW.section(fb, L, L.left, y, L.width, group.title, count: group.rows.count, collapsed: folded,
                     name: "section:" + VFDW.upper(groupKey),
                     action: {
                         VFDTxScreen.toggleCollapsed(ui, groupKey)
                     })
    }

    /// PacketRow + packetSwipeActions: tap sends, hold opens the menu, swipe left deletes,
    /// swipe right recategorizes; the Apple Watch star in the last VFDStar.colW cells (its own
    /// tap, on top of the row's).
    fileprivate static func drawRow(_ ctx: VFDContext, _ ui: VFDUIState, _ st: VFDTxState, _ fb: VFDFrameBuffer,
                        _ row: VFDTxRow, y: Int) {
        let L: VFDLayout = ctx.L
        let packet: MagicPacket = row.packet
        let withSwatches: Bool = !row.swatches.isEmpty
        // The row is narrower by the star column (row heights do not depend on the width).
        let rowW: Int = L.width - VFDStar.colW
        if withSwatches {
            // The subtitle line (VFDW.packetRow's rows): after "CATEGORY · " the true-colour
            // swatches of the named colours, then the names, dim like the rest of the line.
            let hexRows: Int = packet.hex.isEmpty ? 0 : VFDW.line
            let sy: Int = y + 3 + hexRows + VFDW.line
            let x0: Int = L.left + 2 + VFDText.length(VFDW.upper(row.lead)) * VFDW.adv
            VFDTxSwatches.draw(fb, x0, sy, row.swatches, VFDW.upper(row.colorNames), L.left + rowW, VFDInk.dim)
        }
        let end: Int = VFDW.packetRow(fb, L, L.left, y, rowW, packet.label, packet.hex,
                       subtitle: withSwatches ? row.lead : row.subtitle,
                       tag: row.favourite ? "FAV" : nil,
                       selected: packet.id == st.selectedId, hexColor: VFDInk.dim,
                       action: {
                           VFDTxScreen.selectPacket(ctx, ui, packet)
                       },
                       long: {
                           VFDTxScreen.showActions(ctx, ui, packet)
                       },
                       swipeLeft: {
                           VFDTxScreen.askDelete(ctx, packet)
                       },
                       swipeRight: {
                           VFDTxScreen.askRecategorize(ctx, packet)
                       })
        let starX: Int = L.left + rowW
        VFDStar.draw(fb, starX + 3, y + 3, on: WatchFavoritesStore.shared.isStarred(hex: packet.hex))
        VFDW.tap(fb, starX, y, VFDStar.colW, end - y, "star:" + VFDW.upper(packet.label), action: {
            VFDWatchSection.toggleStar(ctx, hex: packet.hex, label: packet.label, source: WatchFavorite.Source.library)
        })
        // The dotted divider (row end - 1) continues under the star column, same parity.
        var dx: Int = starX
        if VFDMath.floorMod(dx - L.left, 2) == 1 { dx += 1 }
        fb.hline(dx, end - 1, L.left + L.width - dx, VFDInk.dim, step: 2)
    }

    /// "NO TX LIBRARY — RUN RX SESSION", centred in the list area.
    fileprivate static func drawEmpty(_ fb: VFDFrameBuffer, _ L: VFDLayout, listTop: Int, viewH: Int) {
        let lines: [String] = VFDText.wrap(VFDTxScreen.emptyText, L.width)
        var y: Int = listTop + VFDMath.floorDiv(viewH - lines.count * VFDW.line, 2)
        for line in lines {
            fb.text(VFDW.cx(L.left, L.width, line), y, line, .small, VFDInk.dim)
            y += VFDW.line
        }
    }

    // MARK: - Actions (run from taps, never from draw)

    fileprivate static func toggleCollapsed(_ ui: VFDUIState, _ sectionTitle: String) {
        if sectionTitle.hasPrefix("*") {
            // FAVOURITES or a folder: kept under this theme's own key, by group key.
            var keys: [String] = []
            var wasFolded: Bool = false
            for key in ui.storedStrings(VFDTxScreen.collapsedGroupsKey) {
                if key == sectionTitle {
                    wasFolded = true
                } else if key.hasPrefix("*") && !keys.contains(key) {
                    keys.append(key)
                }
            }
            if !wasFolded {
                keys.append(sectionTitle)
            }
            ui.setStoredStrings(VFDTxScreen.collapsedGroupsKey, keys)
            return
        }
        var next: Set<String> = VFDTxScreen.collapsedSections(ui)
        if next.contains(sectionTitle) {
            next.remove(sectionTitle)
        } else {
            next.insert(sectionTitle)
        }
        var names: [String] = []
        for section in LivePacketSection.allCases where next.contains(section.title) {
            names.append(section.title)
        }
        ui.setStoredStrings(VFDTxScreen.collapsedSectionsKey, names)
    }

    /// SectionFilterMenu: one row per section (ticked when shown); a pick toggles it and the
    /// menu opens again, as the standard menu stays open.
    fileprivate static func showFilter(_ ctx: VFDContext, _ ui: VFDUIState) {
        let visible: Set<String> = VFDTxScreen.visibleSections(ui)
        var items: [VFDMenuItem] = []
        var shownCount: Int = 0
        for section in LivePacketSection.allCases {
            let sectionTitle: String = section.title
            let on: Bool = visible.contains(sectionTitle)
            if on {
                shownCount += 1
            }
            let itemLabel: String = on ? sectionTitle + " ✓" : sectionTitle
            items.append(VFDMenuItem(itemLabel, action: {
                var next: Set<String> = VFDTxScreen.visibleSections(ui)
                if next.contains(sectionTitle) {
                    next.remove(sectionTitle)
                } else {
                    next.insert(sectionTitle)
                }
                ui.setStrings("visible", next)
                VFDTxScreen.showFilter(ctx, ui)
            }))
        }
        let menuTitle: String = "CLASS \(shownCount)/\(LivePacketSection.allCases.count)"
        ctx.menu(title: menuTitle, items: items)
    }

    /// A tap sends the packet and, while the loop runs, makes it the loop's packet.
    fileprivate static func selectPacket(_ ctx: VFDContext, _ ui: VFDUIState, _ packet: MagicPacket) {
        let tx: TxEngine = ctx.tx
        let ms: Int = TxLoopInterval.milliseconds(VFDTxScreen.interval(ctx, ui))
        tx.transmit(hex: packet.hex, label: packet.label)
        if tx.txLoopEnabled {
            tx.setTxLoop(enabled: true, packetId: packet.id, intervalMs: ms)
        }
        if !ui.string(VFDTxScreen.libraryNoteKey).isEmpty {
            ui.setString(VFDTxScreen.libraryNoteKey, "")
        }
        ui.setInt("selLoop", Int(tx.txLoopPacketId))
        ui.setInt("sel", Int(packet.id))
    }

    fileprivate static func setLoop(_ ctx: VFDContext, _ ui: VFDUIState, _ enabled: Bool) {
        let library: VFDTxLibrary = VFDTxLibraryCache.current(ctx.store)
        let packetId: Int64 = VFDTxScreen.selection(ctx, ui, library)
        if packetId < 0 { return }
        let ms: Int = TxLoopInterval.milliseconds(VFDTxScreen.interval(ctx, ui))
        ctx.tx.setTxLoop(enabled: enabled, packetId: packetId, intervalMs: ms)
    }

    /// TxScreen.commitInterval: the new interval, and the loop's when it runs.
    fileprivate static func commitInterval(_ ctx: VFDContext, _ ui: VFDUIState, _ seconds: Float) {
        let tx: TxEngine = ctx.tx
        let library: VFDTxLibrary = VFDTxLibraryCache.current(ctx.store)
        let packetId: Int64 = VFDTxScreen.selection(ctx, ui, library)
        let before: Int = tx.txLoopIntervalMs
        if tx.txLoopEnabled && packetId >= 0 {
            tx.setTxLoop(enabled: true, packetId: packetId, intervalMs: TxLoopInterval.milliseconds(seconds))
        }
        if tx.txLoopIntervalMs != before {
            // TxScreen then takes the engine's interval (onChange of txLoopIntervalMs).
            ui.remove("intervalSec")
        } else {
            ui.setDouble("intervalSec", Double(seconds))
            ui.setInt("intervalMs", tx.txLoopIntervalMs)
        }
    }

    /// The packet menu (PacketActionSheet): TRANSMIT, the favourite / folder / playlist / share
    /// rows, LOAD IN LAB, RENAME, RECATEGORIZE, DELETE.
    fileprivate static func showActions(_ ctx: VFDContext, _ ui: VFDUIState, _ packet: MagicPacket) {
        let vm: AppViewModel = ctx.vm
        let store: MagicStore = ctx.store
        let starred: Bool = store.isFavourite(hex: packet.hex)
        let items: [VFDMenuItem] = [
            VFDMenuItem("Transmit", action: {
                VFDTxScreen.selectPacket(ctx, ui, packet)
            }),
            VFDMenuItem(starred ? "Remove from favourites" : "Add to favourites", action: {
                store.setFavourite(hex: packet.hex, !starred)
                ui.setString(VFDTxScreen.libraryNoteKey,
                             (starred ? "NOT A FAVOURITE NOW: " : "FAVOURITE: ") + packet.label)
            }),
            VFDMenuItem("Move to folder…", action: {
                VFDTxScreen.askFolder(ctx, ui, packet)
            }),
            VFDMenuItem("Add to playlist", action: {
                VFDTxScreen.addToPlaylist(ctx, ui, label: packet.label, hex: packet.hex,
                                          noteKey: VFDTxScreen.libraryNoteKey)
            }),
            VFDMenuItem("Share as QR", action: {
                VFDTxScreen.share(ctx, label: packet.label, hex: packet.hex)
            }),
            VFDMenuItem("Load in Lab", action: {
                vm.loadInLab(hex: packet.hex, label: packet.label)
            }),
            VFDMenuItem("Rename", action: {
                VFDTxScreen.askRename(ctx, packet)
            }),
            VFDMenuItem("Recategorize", action: {
                VFDTxScreen.askRecategorize(ctx, packet)
            }),
            VFDMenuItem("Delete", destructive: true, action: {
                VFDTxScreen.askDelete(ctx, packet)
            }),
        ]
        ctx.menu(title: packet.label, items: items)
    }

    /// MOVE TO FOLDER…: the folders in use (the packet's own ticked), NEW FOLDER… and NO FOLDER.
    /// A packet in a folder is listed in that folder's group instead of its section.
    fileprivate static func askFolder(_ ctx: VFDContext, _ ui: VFDUIState, _ packet: MagicPacket) {
        let store: MagicStore = ctx.store
        let hex: String = packet.hex
        let label: String = packet.label
        let current: String? = store.folder(ofHex: hex)
        var items: [VFDMenuItem] = []
        var selectedIndex: Int? = nil
        for name in store.folderNames() {
            let folderName: String = name
            let mine: Bool = current == folderName
            if mine {
                selectedIndex = items.count
            }
            items.append(VFDMenuItem(mine ? folderName + " ✓" : folderName, action: {
                store.setFolder(hex: hex, folder: folderName)
                ui.setString(VFDTxScreen.libraryNoteKey, "IN FOLDER " + folderName + ": " + label)
            }))
        }
        items.append(VFDMenuItem("New folder…", action: {
            ctx.prompt(title: "New folder", message: "A name for the folder", text: "", keyboard: .text,
                       onDone: { (entered: String) in
                let folderName: String = MagicStore.folderName(entered)
                if folderName.isEmpty { return }
                store.setFolder(hex: hex, folder: folderName)
                ui.setString(VFDTxScreen.libraryNoteKey, "IN FOLDER " + folderName + ": " + label)
            })
        }))
        items.append(VFDMenuItem("No folder", enabled: current != nil, action: {
            store.setFolder(hex: hex, folder: nil)
            ui.setString(VFDTxScreen.libraryNoteKey, "OUT OF ITS FOLDER: " + label)
        }))
        ctx.menu(title: "Folder · " + label, items: items, selected: selectedIndex)
    }

    /// RenameRequest: "Rename packet", the field starts with the label; a blank one is not saved.
    fileprivate static func askRename(_ ctx: VFDContext, _ packet: MagicPacket) {
        let store: MagicStore = ctx.store
        let packetId: Int64 = packet.id
        ctx.prompt(title: "Rename packet", text: packet.label, keyboard: .text, onDone: { (entered: String) in
            let trimmed: String = entered.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return }
            store.renamePacket(id: packetId, newLabel: entered)
        })
    }

    /// CategoryPickRequest: one row per MagicCategory.
    fileprivate static func askRecategorize(_ ctx: VFDContext, _ packet: MagicPacket) {
        let store: MagicStore = ctx.store
        let packetId: Int64 = packet.id
        var items: [VFDMenuItem] = []
        for category in MagicCategory.allCases {
            let picked: MagicCategory = category
            items.append(VFDMenuItem(category.rawValue, action: {
                store.recategorizePacket(id: packetId, category: picked)
            }))
        }
        ctx.menu(title: "Recategorize · " + packet.label, items: items)
    }

    /// Built-in presets stay, as on Android: the store removes only saved presets and learned
    /// packets.
    fileprivate static func askDelete(_ ctx: VFDContext, _ packet: MagicPacket) {
        let store: MagicStore = ctx.store
        let packetId: Int64 = packet.id
        let message: String = VFDTxScreen.deleteMessage(packet.label, packet.hex)
        ctx.confirm(title: "Delete from TX library?", message: message, confirmLabel: "DELETE", destructive: true,
                    action: {
                        store.deletePacketById(packetId)
                    })
    }

    /// The confirmDelete message: the label uppercased, then the hex.
    fileprivate static func deleteMessage(_ label: String, _ hex: String) -> String {
        let upperLabel: String = label.uppercased()
        if hex.isEmpty { return upperLabel }
        if upperLabel.isEmpty { return hex }
        return upperLabel + "\n" + hex
    }
}

// MARK: - Library snapshot

/// One library row with its subtitle ("CATEGORY · colors", or the category alone).
private struct VFDTxRow {
    let packet: MagicPacket
    let subtitle: String
    /// The subtitle before the colour names ("CATEGORY · "), or the whole subtitle.
    let lead: String
    /// The colour names of the subtitle (packet.colors), "" when it names none.
    let colorNames: String
    /// True colours of the named palette colours, drawn between `lead` and `colorNames`.
    let swatches: [VFDRGB]
    /// A favourite: the row shows the FAV tag (in its own group and in the FAVOURITES group).
    let favourite: Bool

    init(packet: MagicPacket, favourite: Bool) {
        self.packet = packet
        self.favourite = favourite
        let category: String = packet.category.rawValue
        if packet.colors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.subtitle = category
            self.lead = category
            self.colorNames = ""
            self.swatches = []
        } else {
            self.subtitle = category + " · " + packet.colors
            self.lead = category + " · "
            self.colorNames = packet.colors
            self.swatches = VFDTxSwatches.named(packet.hex, packet.colors)
        }
    }
}

/// Colour names with true-colour swatches beside them (the library rows' subtitles).
private enum VFDTxSwatches {
    /// The true colours behind a classifier's colour names: each distinct palette colour that
    /// BandEffectModel reads from `hex` (a wand code's own colour when it reads none) and whose
    /// name is in `names`, in the order the names first appear there; at most five, OFF left out.
    static func named(_ hex: String, _ names: String) -> [VFDRGB] {
        let text: String = names.lowercased()
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        let model: BandEffectModel = BandEffectModel.from(hex)
        var indices: [Int] = model.colors
        for zone in model.perLed {
            if let index = zone {
                indices.append(index)
            }
        }
        if indices.isEmpty {
            let upperHex: String = hex.uppercased()
            if upperHex.contains("CF9B") || upperHex.contains("CF0B") {
                indices.append(MagicClassifier.starlightColorIndex(hex))
            }
        }
        var found: [VFDTxNamedSwatch] = []
        var seen = Set<Int>()
        for raw in indices {
            let index: Int = raw & 0x1F
            if !seen.insert(index).inserted { continue }
            let name: String = StarlightColors.nameFor(index).lowercased()
            if name == "off" { continue }
            guard let range = text.range(of: name) else { continue }
            let pos: Int = text.distance(from: text.startIndex, to: range.lowerBound)
            found.append(VFDTxNamedSwatch(pos: pos, order: found.count, rgb: VFDColors.starlightGlow(index)))
        }
        found.sort(by: { (a: VFDTxNamedSwatch, b: VFDTxNamedSwatch) -> Bool in
            if a.pos != b.pos { return a.pos < b.pos }
            return a.order < b.order
        })
        var out: [VFDRGB] = []
        for item in found.prefix(5) {
            out.append(item.rgb)
        }
        return out
    }

    /// `swatches` as 5 x 5 true-colour squares 7 cells apart from column x0 on text row r, then
    /// `names` 4 cells after the last one, cut to end before `limit` (exclusive); without
    /// swatches (or room for them) just the names at x0. Returns the end column (as fb.text).
    @discardableResult
    static func draw(_ fb: VFDFrameBuffer, _ x0: Int, _ r: Int, _ swatches: [VFDRGB], _ names: String,
                     _ limit: Int, _ color: UInt8) -> Int {
        var n: Int = swatches.count
        // Keep room for at least two characters of the names.
        while n > 0 && x0 + 7 * n + 2 + VFDText.width(count: 2) > limit {
            n -= 1
        }
        var x: Int = x0
        if n > 0 {
            for i in 0..<n {
                fb.fill(x0 + 7 * i, r + 1, 5, 5, fb.rgb(swatches[i]))
            }
            x = x0 + 7 * n + 2
        }
        return fb.textFit(x, r, names, limit - x, .small, color)
    }
}

/// One swatch of `VFDTxSwatches.named`: where its colour's name first appears, and the colour.
private struct VFDTxNamedSwatch {
    let pos: Int
    let order: Int
    let rgb: VFDRGB
}

/// The keys of the groups that are not sections (no actor: the library snapshot builds them).
private enum VFDTxGroupKeys {
    static let favourites: String = "*FAV"
    static let folderPrefix: String = "*F:"
}

private struct VFDTxGroup {
    /// What folding goes by: a section's title, VFDTxGroupKeys.favourites, or
    /// VFDTxGroupKeys.folderPrefix + the folder's name.
    let key: String
    /// The header text.
    let title: String
    /// A LivePacketSection group (the CLASS filter applies); false for FAVOURITES and folders,
    /// which always show.
    let builtIn: Bool
    let rows: [VFDTxRow]
}

/// The library as TxScreen's TxLibrarySnapshot holds it.
private struct VFDTxLibrary {
    let groups: [VFDTxGroup]
    let ids: Set<Int64>
    /// Each packet's label by id (the first packet with that id).
    let labels: [Int64: String]
    /// The first packet of allTransmitPackets(), or -1 for an empty library.
    let firstId: Int64

    /// The canonical hex of a library row. Stored rows are canonical already (upper-case hex
    /// digits from 8301), and the whole library is walked here: those are returned as they are.
    static func hexKey(_ hex: String) -> String {
        for byte in hex.utf8 {
            let isDigit: Bool = byte >= 0x30 && byte <= 0x39
            let isUpperHex: Bool = byte >= 0x41 && byte <= 0x46
            if !isDigit && !isUpperHex {
                return HexUtils.canonicalHex(hex)
            }
        }
        if hex.hasPrefix("8301") {
            return hex
        }
        return HexUtils.canonicalHex(hex)
    }

    /// `favourites`: canonical hexes of the starred packets; `folders`: folder name by canonical
    /// hex. The groups: FAVOURITES (when there are any), the folders by name, then the sections
    /// with everything that is in no folder.
    static func make(_ all: [MagicPacket], favourites: Set<String>, folders: [String: String]) -> VFDTxLibrary {
        var starred: [VFDTxRow] = []
        var folderRows: [String: [VFDTxRow]] = [:]
        var marked = Set<Int64>()
        var loose: [MagicPacket] = all
        if !favourites.isEmpty || !folders.isEmpty {
            loose = []
            loose.reserveCapacity(all.count)
            for packet in all {
                let hexKey: String = VFDTxLibrary.hexKey(packet.hex)
                let isStarred: Bool = favourites.contains(hexKey)
                if isStarred {
                    starred.append(VFDTxRow(packet: packet, favourite: true))
                    marked.insert(packet.id)
                }
                if let folderName = folders[hexKey] {
                    var rows: [VFDTxRow] = folderRows[folderName] ?? []
                    rows.append(VFDTxRow(packet: packet, favourite: isStarred))
                    folderRows[folderName] = rows
                } else {
                    loose.append(packet)
                }
            }
        }
        var groups: [VFDTxGroup] = []
        if !starred.isEmpty {
            groups.append(VFDTxGroup(key: VFDTxGroupKeys.favourites, title: "FAVOURITES", builtIn: false, rows: starred))
        }
        let folderOrder: [String] = folderRows.keys.sorted { (a: String, b: String) -> Bool in
            let order: ComparisonResult = a.localizedCaseInsensitiveCompare(b)
            if order != .orderedSame { return order == .orderedAscending }
            return a < b
        }
        for folderName in folderOrder {
            let rows: [VFDTxRow] = folderRows[folderName] ?? []
            groups.append(VFDTxGroup(key: VFDTxGroupKeys.folderPrefix + folderName, title: "FOLDER · " + folderName,
                                     builtIn: false, rows: rows))
        }
        let grouped: [(LivePacketSection, [MagicPacket])] = LivePacketSort.groupedMagicPackets(loose)
        for entry in grouped {
            let packets: [MagicPacket] = entry.1
            if packets.isEmpty { continue }
            var rows: [VFDTxRow] = []
            rows.reserveCapacity(packets.count)
            for packet in packets {
                rows.append(VFDTxRow(packet: packet, favourite: marked.contains(packet.id)))
            }
            groups.append(VFDTxGroup(key: entry.0.title, title: entry.0.title, builtIn: true, rows: rows))
        }
        var ids = Set<Int64>()
        var labels: [Int64: String] = [:]
        for packet in all {
            if ids.insert(packet.id).inserted {
                labels[packet.id] = packet.label
            }
        }
        let firstId: Int64 = all.first?.id ?? -1
        return VFDTxLibrary(groups: groups, ids: ids, labels: labels, firstId: firstId)
    }

    /// The wanted packet when it is in the library, otherwise the first one.
    func validSelection(_ wanted: Int64) -> Int64 {
        if wanted >= 0 && ids.contains(wanted) {
            return wanted
        }
        return firstId
    }
}

/// The grouped library, rebuilt only when the store's revision (or the library's size) changes,
/// as TxScreen reads it again on `store.revision`. A memo: drawing stays free of visible state.
@MainActor
private enum VFDTxLibraryCache {
    static var revision: Int = Int.min
    static var count: Int = -1
    static var cached: VFDTxLibrary? = nil
    /// Goes up every time `cached` is rebuilt (VFDTxLayoutCache's key).
    static var generation: Int = 0

    static func current(_ store: MagicStore) -> VFDTxLibrary {
        let all: [MagicPacket] = store.allTransmitPackets()
        if let hit = cached, revision == store.revision, count == all.count {
            return hit
        }
        // Favourites and folders bump the store's revision when they change.
        let built: VFDTxLibrary = VFDTxLibrary.make(all, favourites: store.favouriteHexes(),
                                                    folders: store.packetFolders())
        cached = built
        revision = store.revision
        count = all.count
        generation &+= 1
        return built
    }
}

/// The list layout of the cached library, built again only when the library is rebuilt or the
/// CLASS filter / folded sections change: VFDTxLayout.build walks every row of the library and
/// the draw runs twice a frame (30 fps while a fling runs). A memo only: drawing stays free of
/// visible state.
@MainActor
private enum VFDTxLayoutCache {
    static var generation: Int = -1
    static var visible: Set<String> = []
    static var collapsed: Set<String> = []
    static var cached: VFDTxLayout? = nil

    /// The layout of st (whose library is VFDTxLibraryCache's current one).
    static func current(_ st: VFDTxState) -> VFDTxLayout {
        let gen: Int = VFDTxLibraryCache.generation
        if let hit = cached, generation == gen, visible == st.visible, collapsed == st.collapsed {
            return hit
        }
        let built: VFDTxLayout = VFDTxLayout.build(st)
        cached = built
        generation = gen
        visible = st.visible
        collapsed = st.collapsed
        return built
    }
}

/// What one draw of the TX tab reads.
private struct VFDTxState {
    let library: VFDTxLibrary
    let selectedId: Int64
    let intervalSec: Float
    let dragging: Bool
    let dragStop: Int
    /// Folded groups (VFDTxGroup.key: section titles and the FAVOURITES / folder keys).
    let collapsed: Set<String>
    /// Sections the CLASS filter shows (titles).
    let visible: Set<String>
    let loopSettingsCollapsed: Bool
}

// MARK: - List layout

/// One line of the list: a section header block (row -1) or a packet row.
private struct VFDTxLine {
    /// Rows from the list's first row.
    let y: Int
    /// Rows to the next line.
    let h: Int
    let group: Int
    let row: Int
}

/// Rows of every header block and packet row of the visible sections, as tx.py draw_library
/// stacks them (a header block takes sectionGap - gap + sectionH + gap rows when folded; an open
/// section's first row starts gap rows earlier, right under the rule).
private struct VFDTxLayout {
    var lines: [VFDTxLine] = []
    /// Indices into lines of the header blocks.
    var heads: [Int] = []
    var height: Int = 0

    static func rowHeight(_ row: VFDTxRow) -> Int {
        var h: Int = 3
        if !row.packet.hex.isEmpty {
            h += VFDW.line
        }
        if !row.subtitle.isEmpty {
            h += VFDW.line
        }
        return h + 7 + 3 + 1
    }

    static func build(_ st: VFDTxState) -> VFDTxLayout {
        var out = VFDTxLayout()
        let headerBlock: Int = VFDW.sectionGap - VFDW.gap + VFDW.sectionH + VFDW.gap
        var y: Int = 0
        var g: Int = 0
        for group in st.library.groups {
            defer { g += 1 }
            let sectionTitle: String = group.key
            if group.builtIn && !st.visible.contains(sectionTitle) { continue }
            out.heads.append(out.lines.count)
            if st.collapsed.contains(sectionTitle) {
                out.lines.append(VFDTxLine(y: y, h: headerBlock, group: g, row: -1))
                y += headerBlock
                continue
            }
            let openBlock: Int = headerBlock - VFDW.gap
            out.lines.append(VFDTxLine(y: y, h: openBlock, group: g, row: -1))
            y += openBlock
            var r: Int = 0
            for row in group.rows {
                let h: Int = VFDTxLayout.rowHeight(row)
                out.lines.append(VFDTxLine(y: y, h: h, group: g, row: r))
                y += h
                r += 1
            }
        }
        out.height = y
        return out
    }
}


// MARK: - Show history

/// Band timelines of the history rows, kept between frames.
@MainActor
private final class VFDTxHistoryFaces {
    static let shared: VFDTxHistoryFaces = VFDTxHistoryFaces()
    var timelines: [String: BandTimeline] = [:]
    var dark: Set<String> = []
    init() {}

    func leds(_ hex: String, _ time: Double) -> [VFDRGB?] {
        if dark.contains(hex) { return Array(repeating: nil, count: 5) }
        var tl: BandTimeline? = timelines[hex]
        if tl == nil {
            if timelines.count > 260 { timelines.removeAll() }
            tl = BandFrameGenerator.timeline(fromHex: hex)
            if let made = tl { timelines[hex] = made } else { dark.insert(hex); return Array(repeating: nil, count: 5) }
        }
        guard let t = tl else { return Array(repeating: nil, count: 5) }
        let loop: Double = Double(max(1, t.totalMs + 600))
        let ms: Int = time.isFinite ? Int((time * 1000).truncatingRemainder(dividingBy: loop).magnitude) : 0
        return t.leds(atMs: ms).map { (c: BandRGB) -> VFDRGB? in
            if c.isOff { return nil }
            let d = c.display
            return VFDColors.rgb(d.r, d.g, d.b)
        }
    }
}

extension VFDTxScreen {
    static let historyOpenKey: String = "showHistoryOpen"
    static let historyRegion: String = "showHistory"
    static let historyNoteKey: String = "showHistoryNote"

    /// SHOW HISTORY: every effect the show has made, newest first, in a list that scrolls about
    /// ten rows at a time. Each row plays its effect; a tap sends it, SAVE puts it in the library.
    fileprivate static func drawHistory(_ ctx: VFDContext, _ ui: VFDUIState) {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let tx: TxEngine = ctx.tx
        let c: Int = L.left
        let w: Int = L.width
        var y: Int = L.contentTop
        y = VFDW.buttons(fb, L, c, y, w, ["← BACK", tx.randomShowEnabled ? "STOP SHOW" : "START SHOW", "CLEAR"], equal: false,
                         onSelect: { (index: Int) in
            if index == 0 {
                ui.setBool(VFDTxScreen.historyOpenKey, false)
            } else if index == 1 {
                tx.setRandomShow(enabled: !tx.randomShowEnabled, intervalMs: nil)
            } else {
                ctx.confirm(title: "CLEAR THE SHOW HISTORY?", message: "Saved presets stay in the library.",
                            confirmLabel: "CLEAR", destructive: true) {
                    tx.clearShowHistory()
                }
            }
        })
        y = VFDW.toggle(fb, L, c, y, w, "SHOW BUZZES", tx.showBuzzEnabled, name: "toggle:SHOW BUZZES",
                        labelColor: tx.showBuzzEnabled ? VFDInk.highlight : VFDInk.dim, action: {
                            tx.setShowBuzz(!tx.showBuzzEnabled)
                        })
        y = VFDW.toggle(fb, L, c, y, w, "NEXT WHEN EFFECT ENDS", tx.showWhenEffectEnds, name: "toggle:SHOW WHEN ENDS",
                        labelColor: tx.showWhenEffectEnds ? VFDInk.highlight : VFDInk.dim, action: {
                            tx.setShowWhenEffectEnds(!tx.showWhenEffectEnds)
                        })
        let note: String = ui.string(VFDTxScreen.historyNoteKey)
        let head: String = note.isEmpty ? "HISTORY · \(tx.showHistory.count) · TAP SENDS · MENU: MORE LIKE IT" : VFDW.upper(note)
        fb.textFit(c, y + 1, head, w, .small, note.isEmpty ? VFDInk.dim : VFDInk.highlight)
        y += VFDW.line + 2
        fb.hline(c, y, w, VFDInk.dim)
        let listTop: Int = y + 1
        let viewH: Int = L.contentBottom - listTop
        if viewH <= 0 { return }
        let items: [ShowHistoryEntry] = tx.showHistory
        if items.isEmpty {
            fb.text(c, listTop + 4, "NOTHING YET — START THE SHOW", .small, VFDInk.dim)
            fb.text(c, listTop + 4 + VFDW.line, "EVERY EFFECT IT MAKES LANDS HERE", .small, VFDInk.dim)
            return
        }
        // Ten rows fill the window; never smaller than a face needs.
        let rowH: Int = max(19, viewH / 10)
        let total: Int = items.count * rowH
        let s: Int = ctx.scroll(VFDTxScreen.historyRegion, limit: total - viewH)
        let shownRows: Int = VFDTxScreen.clippedRows(fb, listTop, viewH)
        fb.scrollRegion(id: VFDTxScreen.historyRegion, 0, listTop, fb.cols, viewH, contentRows: total - viewH + shownRows)
        fb.pushClip(0, listTop, fb.cols, viewH, dy: -s)
        let faces: VFDTxHistoryFaces = VFDTxHistoryFaces.shared
        let saveW: Int = VFDText.width("SAVE") + 8
        // [MENU] [SAVE] at the row's right edge.
        let menuW: Int = VFDText.width("MENU") + 8
        let sideW: Int = saveW + 2 + menuW
        var index: Int = 0
        for item in items {
            let ry: Int = listTop + index * rowH
            let screenTop: Int = ry - s
            if screenTop + rowH > listTop && screenTop < listTop + viewH {
                let leds: [VFDRGB?] = faces.leds(item.hex, ctx.time)
                VFDTxScreen.drawFace(fb, c + 1, ry + 1, leds, size: min(19, rowH - 2))
                let tx0: Int = c + 22
                let room: Int = w - 22 - sideW - 4
                var label: String = VFDW.upper(item.label)
                if label.hasPrefix("SHOW: ") { label = String(label.dropFirst(6)) }
                let lw: Int = VFDText.width(label)
                let ty: Int = ry + (rowH - 7) / 2
                if lw <= room {
                    fb.text(tx0, ty, label, .small, VFDInk.text)
                } else {
                    let period: Int = lw + 14
                    let shift: Int = Int(ctx.time * 18.0) % period
                    fb.pushClip(tx0, ty - 1, room, VFDW.line + 1)
                    fb.text(tx0 - shift, ty, label, .small, VFDInk.text)
                    fb.text(tx0 - shift + period, ty, label, .small, VFDInk.text)
                    fb.popClip()
                }
                let picked: ShowHistoryEntry = item
                fb.tap(c, ry, w - sideW - 2, rowH, name: "history:\(item.id)", action: {
                    tx.transmit(hex: picked.hex, label: picked.label)
                    ui.setString(VFDTxScreen.historyNoteKey, "SENT: " + picked.label)
                }, long: {
                    VFDTxScreen.showHistoryActions(ctx, ui, picked)
                })
                let mx: Int = c + w - sideW
                fb.box(mx, ry + (rowH - 11) / 2, menuW, 11, VFDInk.dim)
                fb.text(mx + 4, ry + (rowH - 11) / 2 + 2, "MENU", .small, VFDInk.text)
                fb.tap(mx, ry, menuW + 1, rowH, name: "history:menu:\(item.id)", action: {
                    VFDTxScreen.showHistoryActions(ctx, ui, picked)
                })
                let sx: Int = c + w - saveW
                fb.box(sx, ry + (rowH - 11) / 2, saveW, 11, VFDInk.dim)
                fb.text(sx + 4, ry + (rowH - 11) / 2 + 2, "SAVE", .small, VFDInk.highlight)
                fb.tap(sx, ry, saveW, rowH, name: "history:save:\(item.id)", action: {
                    VFDTxScreen.saveToLibrary(ctx, ui, label: picked.label, hex: picked.hex,
                                              noteKey: VFDTxScreen.historyNoteKey)
                })
                fb.hline(c, ry + rowH - 1, w, VFDInk.dim)
            }
            index += 1
        }
        fb.popClip()
        VFDW.listScrollbar(fb, listTop, viewH, total, s)
        fb.wantsAnimation = true
    }
}

// MARK: - Shared row pieces and actions of the history, playlist and variation pages

extension VFDTxScreen {
    /// The band face of the history rows at (x, y): the Lab's diffused face at `size`, or five
    /// LED discs for the dots style.
    fileprivate static func drawFace(_ fb: VFDFrameBuffer, _ x: Int, _ y: Int, _ leds: [VFDRGB?], size: Int) {
        if VFDBandFace.draw(fb, x, y, leds, VFDBandFace.style, size: size) { return }
        let spots: [(c: Int, r: Int)] = [(1, 1), (2, 0), (2, 2), (0, 2), (0, 0)]
        var z: Int = 0
        for spot in spots {
            let lx: Int = x + spot.c * 6
            let ly: Int = y + spot.r * 6
            if z < leds.count, let rgb = leds[z] {
                VFDW.led(fb, lx, ly, 0, size: 5, fill: rgb)
            } else {
                VFDW.led(fb, lx, ly, nil, size: 5)
            }
            z += 1
        }
    }

    /// A label at (x, y) in `room` columns: as it is when it fits, else scrolling round.
    fileprivate static func drawRunningLabel(_ ctx: VFDContext, _ x: Int, _ y: Int, _ label: String, room: Int,
                                             _ color: UInt8) {
        let fb: VFDFrameBuffer = ctx.fb
        if room <= 0 { return }
        let lw: Int = VFDText.width(label)
        if lw <= room {
            fb.text(x, y, label, .small, color)
            return
        }
        let period: Int = lw + 14
        let shift: Int = Int(ctx.time * 18.0) % period
        fb.pushClip(x, y - 1, room, VFDW.line + 1)
        fb.text(x - shift, y, label, .small, color)
        fb.text(x - shift + period, y, label, .small, color)
        fb.popClip()
    }

    /// A show effect's label without the show's "Show: " in front.
    fileprivate static func plainLabel(_ label: String) -> String {
        if label.hasPrefix("Show: ") { return String(label.dropFirst(6)) }
        return label
    }

    /// Saves an effect as a preset of the library; the page's note line says how it went.
    fileprivate static func saveToLibrary(_ ctx: VFDContext, _ ui: VFDUIState, label: String, hex: String, noteKey: String) {
        let name: String = VFDTxScreen.plainLabel(label)
        let refusal: String? = ctx.store.saveCustomPreset(label: name, hex: hex)
        ui.setString(noteKey, refusal ?? ("SAVED TO THE LIBRARY: " + name))
    }

    /// Adds an effect at the end of the show playlist; the page's note line says how it went.
    fileprivate static func addToPlaylist(_ ctx: VFDContext, _ ui: VFDUIState, label: String, hex: String, noteKey: String) {
        let name: String = VFDTxScreen.plainLabel(label)
        let refusal: String? = ctx.store.addToPlaylist(label: name, hex: hex)
        let count: Int = ctx.store.playlist().count
        ui.setString(noteKey, refusal ?? ("PLAYLIST \(count): + " + name))
    }

    /// SHARE AS QR: a sheet with the effect's link as a QR code and the system share sheet.
    fileprivate static func share(_ ctx: VFDContext, label: String, hex: String) {
        let name: String = VFDTxScreen.plainLabel(label)
        let link: String = EffectLink.encode(label: name, hex: hex)
        let image: UIImage? = VFDTxQR.image(link)
        let sheet: VFDTxShareSheet = VFDTxShareSheet(title: name, link: link, image: image)
        ctx.sheet(id: "tx.share") {
            sheet
        }
    }

    /// IMPORT TEXT: a pasted magicmaker://effect link (or bare packet hex) is read, checked on
    /// the band engine and saved to the library. A packet the band would not play is only saved
    /// after a confirm.
    fileprivate static func askImport(_ ctx: VFDContext, _ ui: VFDUIState, noteKey: String) {
        let store: MagicStore = ctx.store
        ctx.prompt(title: "Import effect", message: "Paste a magicmaker://effect link or the packet hex",
                   text: "", keyboard: .text, onDone: { (entered: String) in
            guard let found = EffectLink.decode(entered) else {
                ui.setString(noteKey, "NOT AN EFFECT LINK OR PACKET HEX")
                return
            }
            let hex: String = found.hex
            let name: String = found.label.isEmpty ? "Imported effect" : found.label
            let save: () -> Void = {
                let refusal: String? = store.saveCustomPreset(label: name, hex: hex)
                ui.setString(noteKey, refusal ?? ("IMPORTED TO THE LIBRARY: " + name))
            }
            let verdict: BandCheck = BandCheck.check(hex)
            if verdict.plays && verdict.lit {
                save()
                return
            }
            ctx.confirm(title: "Save it anyway?", message: verdict.headline + "\n" + hex,
                        confirmLabel: "SAVE", destructive: false, action: save)
        })
    }

    /// A history row's menu: SEND, MORE LIKE THIS, ADD TO PLAYLIST, SAVE, SHARE AS QR, REMOVE.
    fileprivate static func showHistoryActions(_ ctx: VFDContext, _ ui: VFDUIState, _ entry: ShowHistoryEntry) {
        let tx: TxEngine = ctx.tx
        let noteKey: String = VFDTxScreen.historyNoteKey
        let items: [VFDMenuItem] = [
            VFDMenuItem("Send", action: {
                tx.transmit(hex: entry.hex, label: entry.label)
                ui.setString(noteKey, "SENT: " + entry.label)
            }),
            VFDMenuItem("More like this", action: {
                VFDTxScreen.openVariations(ctx, ui, label: entry.label, hex: entry.hex)
            }),
            VFDMenuItem("Add to playlist", action: {
                VFDTxScreen.addToPlaylist(ctx, ui, label: entry.label, hex: entry.hex, noteKey: noteKey)
            }),
            VFDMenuItem("Save to library", action: {
                VFDTxScreen.saveToLibrary(ctx, ui, label: entry.label, hex: entry.hex, noteKey: noteKey)
            }),
            VFDMenuItem("Share as QR", action: {
                VFDTxScreen.share(ctx, label: entry.label, hex: entry.hex)
            }),
            VFDMenuItem("Remove from history", destructive: true, action: {
                tx.removeShowHistory(entry.id)
            }),
        ]
        ctx.menu(title: VFDTxScreen.plainLabel(entry.label), items: items)
    }
}

// MARK: - Show playlist

extension VFDTxScreen {
    static let playlistOpenKey: String = "playlistOpen"
    static let playlistRegion: String = "playlist"
    static let playlistNoteKey: String = "playlistNote"

    /// PLAYLIST: saved effects in order, each with its own time. Each row plays its effect; a
    /// tap opens the row's menu (play from here, its time, up, down, remove).
    fileprivate static func drawPlaylist(_ ctx: VFDContext, _ ui: VFDUIState) {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let tx: TxEngine = ctx.tx
        let store: MagicStore = ctx.store
        let c: Int = L.left
        let w: Int = L.width
        var y: Int = L.contentTop
        let items: [PlaylistEntry] = store.playlist()
        let playing: Bool = tx.playlistEnabled
        y = VFDW.buttons(fb, L, c, y, w, ["← BACK", playing ? "STOP" : "START", "CLEAR"],
                         primary: playing ? 1 : nil, enabled: [true, playing || !items.isEmpty, !items.isEmpty], equal: false,
                         onSelect: { (index: Int) in
            if index == 0 {
                ui.setBool(VFDTxScreen.playlistOpenKey, false)
            } else if index == 1 {
                tx.setPlaylist(enabled: !tx.playlistEnabled, startAt: nil)
                ui.setString(VFDTxScreen.playlistNoteKey, "")
            } else {
                ctx.confirm(title: "CLEAR THE PLAYLIST?", message: "The effects stay in the library and the history.",
                            confirmLabel: "CLEAR", destructive: true) {
                    tx.setPlaylist(enabled: false, startAt: nil)
                    store.savePlaylist([])
                    ui.setString(VFDTxScreen.playlistNoteKey, "")
                }
            }
        })
        y = VFDW.toggle(fb, L, c, y, w, "LOOP", tx.playlistLoop, name: "toggle:PLAYLIST LOOP",
                        labelColor: tx.playlistLoop ? VFDInk.highlight : VFDInk.dim, action: {
                            tx.setPlaylistLoop(!tx.playlistLoop)
                        })
        let note: String = ui.string(VFDTxScreen.playlistNoteKey)
        var head: String = "PLAYLIST · \(items.count) · TAP A ROW FOR ITS MENU"
        if !note.isEmpty {
            head = VFDW.upper(note)
        } else if playing && tx.playlistIndex >= 0 {
            head = "PLAYING \(tx.playlistIndex + 1)/\(items.count) · " + VFDW.upper(tx.playlistLabel)
        }
        fb.textFit(c, y + 1, head, w, .small, note.isEmpty && !playing ? VFDInk.dim : VFDInk.highlight)
        y += VFDW.line + 2
        fb.hline(c, y, w, VFDInk.dim)
        let listTop: Int = y + 1
        let viewH: Int = L.contentBottom - listTop
        if viewH <= 0 { return }
        if items.isEmpty {
            fb.text(c, listTop + 4, "THE PLAYLIST IS EMPTY", .small, VFDInk.dim)
            fb.text(c, listTop + 4 + VFDW.line, "HOLD A LIBRARY ROW, OR OPEN A", .small, VFDInk.dim)
            fb.text(c, listTop + 4 + 2 * VFDW.line, "SHOW HISTORY ROW'S MENU:", .small, VFDInk.dim)
            fb.text(c, listTop + 4 + 3 * VFDW.line, "ADD TO PLAYLIST", .small, VFDInk.highlight)
            return
        }
        let rowH: Int = max(21, viewH / 10)
        let total: Int = items.count * rowH
        let s: Int = ctx.scroll(VFDTxScreen.playlistRegion, limit: total - viewH)
        let shownRows: Int = VFDTxScreen.clippedRows(fb, listTop, viewH)
        fb.scrollRegion(id: VFDTxScreen.playlistRegion, 0, listTop, fb.cols, viewH, contentRows: total - viewH + shownRows)
        fb.pushClip(0, listTop, fb.cols, viewH, dy: -s)
        let faces: VFDTxHistoryFaces = VFDTxHistoryFaces.shared
        // The widest time text ("600 S") keeps the labels in one column.
        let timeW: Int = VFDText.width(count: 5) + 4
        var index: Int = 0
        for item in items {
            let ry: Int = listTop + index * rowH
            let screenTop: Int = ry - s
            if screenTop + rowH > listTop && screenTop < listTop + viewH {
                let current: Bool = playing && tx.playlistIndex == index
                let leds: [VFDRGB?] = faces.leds(item.hex, ctx.time)
                VFDTxScreen.drawFace(fb, c + 1, ry + 1, leds, size: min(19, rowH - 2))
                let tx0: Int = c + 22
                let room: Int = w - 22 - timeW - 4
                let label: String = "\(index + 1) · " + VFDW.upper(item.label)
                let ty: Int = ry + (rowH - 7) / 2
                VFDTxScreen.drawRunningLabel(ctx, tx0, ty, label, room: room, current ? VFDInk.highlight : VFDInk.text)
                let timeText: String = EffectPlaylist.timeText(item.seconds)
                let timeX: Int = c + w - VFDText.width(timeText) - 2
                if current {
                    VFDW.badge(fb, timeX, ty, timeText, VFDInk.highlight)
                } else {
                    fb.text(timeX, ty, timeText, .small, VFDInk.dim)
                }
                let picked: PlaylistEntry = item
                let position: Int = index
                fb.tap(c, ry, w, rowH, name: "playlist:\(item.id)", action: {
                    VFDTxScreen.showPlaylistActions(ctx, ui, picked, position: position)
                })
                fb.hline(c, ry + rowH - 1, w, VFDInk.dim)
            }
            index += 1
        }
        fb.popClip()
        VFDW.listScrollbar(fb, listTop, viewH, total, s)
        fb.wantsAnimation = true
    }

    /// A playlist row's menu: PLAY FROM HERE, SEND ONCE, SET TIME…, MOVE UP, MOVE DOWN, REMOVE.
    fileprivate static func showPlaylistActions(_ ctx: VFDContext, _ ui: VFDUIState, _ entry: PlaylistEntry, position: Int) {
        let tx: TxEngine = ctx.tx
        let store: MagicStore = ctx.store
        let entryId: Int = entry.id
        let count: Int = store.playlist().count
        let items: [VFDMenuItem] = [
            VFDMenuItem("Play from here", action: {
                // The row's place now (rows may have moved since the menu was drawn).
                var at: Int = 0
                var k: Int = 0
                for row in store.playlist() {
                    if row.id == entryId { at = k }
                    k += 1
                }
                tx.setPlaylist(enabled: true, startAt: at)
                ui.setString(VFDTxScreen.playlistNoteKey, "")
            }),
            VFDMenuItem("Send once", action: {
                tx.transmit(hex: entry.hex, label: entry.label)
            }),
            VFDMenuItem("Set time… (" + EffectPlaylist.timeText(entry.seconds) + ")", action: {
                VFDTxScreen.askPlaylistTime(ctx, ui, entry)
            }),
            VFDMenuItem("Move up", enabled: position > 0, action: {
                store.savePlaylist(EffectPlaylist.moving(store.playlist(), id: entryId, by: -1))
            }),
            VFDMenuItem("Move down", enabled: position < count - 1, action: {
                store.savePlaylist(EffectPlaylist.moving(store.playlist(), id: entryId, by: 1))
            }),
            VFDMenuItem("Share as QR", action: {
                VFDTxScreen.share(ctx, label: entry.label, hex: entry.hex)
            }),
            VFDMenuItem("Remove", destructive: true, action: {
                store.savePlaylist(EffectPlaylist.removing(store.playlist(), id: entryId))
            }),
        ]
        ctx.menu(title: "\(position + 1) · " + entry.label, items: items)
    }

    /// SET TIME…: WHEN THE EFFECT ENDS, the usual seconds, or OTHER… for any number of seconds.
    fileprivate static func askPlaylistTime(_ ctx: VFDContext, _ ui: VFDUIState, _ entry: PlaylistEntry) {
        let store: MagicStore = ctx.store
        let entryId: Int = entry.id
        var items: [VFDMenuItem] = []
        var selectedIndex: Int? = entry.seconds <= 0 ? 0 : nil
        items.append(VFDMenuItem("When the effect ends", action: {
            store.savePlaylist(EffectPlaylist.settingSeconds(store.playlist(), id: entryId, seconds: 0))
        }))
        for choice in EffectPlaylist.secondChoices {
            let seconds: Int = choice
            if seconds == entry.seconds {
                selectedIndex = items.count
            }
            items.append(VFDMenuItem("\(seconds) s", action: {
                store.savePlaylist(EffectPlaylist.settingSeconds(store.playlist(), id: entryId, seconds: seconds))
            }))
        }
        items.append(VFDMenuItem("Other…", action: {
            let startText: String = entry.seconds > 0 ? "\(entry.seconds)" : ""
            ctx.prompt(title: "Seconds", message: "1 to \(EffectPlaylist.maxSeconds)", text: startText, keyboard: .number,
                       onDone: { (entered: String) in
                let trimmed: String = entered.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let typed = Int(trimmed), typed >= 1 else {
                    ui.setString(VFDTxScreen.playlistNoteKey, "NOT A NUMBER OF SECONDS")
                    return
                }
                store.savePlaylist(EffectPlaylist.settingSeconds(store.playlist(), id: entryId, seconds: typed))
                ui.setString(VFDTxScreen.playlistNoteKey, "")
            })
        }))
        ctx.menu(title: "Time · " + entry.label, items: items, selected: selectedIndex)
    }
}

// MARK: - More like this

/// The variations on show: what they are of, and the set made last.
@MainActor
private final class VFDTxVariations {
    static let shared: VFDTxVariations = VFDTxVariations()
    static let count: Int = 12
    var sourceLabel: String = ""
    var sourceHex: String = ""
    var items: [(label: String, hex: String)] = []
    init() {}

    func make(label: String, hex: String) {
        sourceLabel = label
        sourceHex = hex
        items = BandVariations.of(hex, count: VFDTxVariations.count)
    }
}

extension VFDTxScreen {
    static let variationsOpenKey: String = "variationsOpen"
    static let variationsRegion: String = "variations"
    static let variationsNoteKey: String = "variationsNote"
    /// The tile sent last (its index), -1 for none.
    static let variationsSentKey: String = "variationsSent"

    /// MORE LIKE THIS: makes the variations of an effect and opens their page.
    fileprivate static func openVariations(_ ctx: VFDContext, _ ui: VFDUIState, label: String, hex: String) {
        VFDTxVariations.shared.make(label: VFDTxScreen.plainLabel(label), hex: hex)
        ctx.setScroll(VFDTxScreen.variationsRegion, 0)
        ui.setString(VFDTxScreen.variationsNoteKey, "")
        ui.setInt(VFDTxScreen.variationsSentKey, -1)
        ui.setBool(VFDTxScreen.variationsOpenKey, true)
    }

    /// The variations of one effect as animated tiles, two to a row: a tap sends one, a hold
    /// opens its menu (save, playlist, more like it, share).
    fileprivate static func drawVariations(_ ctx: VFDContext, _ ui: VFDUIState) {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let tx: TxEngine = ctx.tx
        let model: VFDTxVariations = VFDTxVariations.shared
        let c: Int = L.left
        let w: Int = L.width
        var y: Int = L.contentTop
        y = VFDW.buttons(fb, L, c, y, w, ["← BACK", "NEW SET", "ORIGINAL"], equal: false,
                         onSelect: { (index: Int) in
            if index == 0 {
                ui.setBool(VFDTxScreen.variationsOpenKey, false)
            } else if index == 1 {
                model.make(label: model.sourceLabel, hex: model.sourceHex)
                ui.setInt(VFDTxScreen.variationsSentKey, -1)
                ui.setString(VFDTxScreen.variationsNoteKey, "")
            } else {
                tx.transmit(hex: model.sourceHex, label: model.sourceLabel)
                ui.setInt(VFDTxScreen.variationsSentKey, -1)
                ui.setString(VFDTxScreen.variationsNoteKey, "SENT THE ORIGINAL")
            }
        })
        fb.textFit(c, y + 1, "LIKE: " + VFDW.upper(model.sourceLabel), w, .small, VFDInk.text)
        y += VFDW.line
        let note: String = ui.string(VFDTxScreen.variationsNoteKey)
        let head: String = note.isEmpty ? "TAP SENDS · HOLD: SAVE, PLAYLIST, MORE" : VFDW.upper(note)
        fb.textFit(c, y + 1, head, w, .small, note.isEmpty ? VFDInk.dim : VFDInk.highlight)
        y += VFDW.line + 2
        fb.hline(c, y, w, VFDInk.dim)
        let listTop: Int = y + 1
        let viewH: Int = L.contentBottom - listTop
        if viewH <= 0 { return }
        let items: [(label: String, hex: String)] = model.items
        if items.isEmpty {
            fb.text(c, listTop + 4, "NO VARIATIONS OF THIS ONE", .small, VFDInk.dim)
            fb.text(c, listTop + 4 + VFDW.line, "IT CARRIES NO LIGHT EFFECT TO CHANGE", .small, VFDInk.dim)
            return
        }
        // Two tiles to a row: the face, then the label on two lines beside it.
        let gapX: Int = 4
        let tileW: Int = VFDMath.floorDiv(w - gapX, 2)
        let tileH: Int = 25
        let rowCount: Int = (items.count + 1) / 2
        let total: Int = rowCount * tileH
        let s: Int = ctx.scroll(VFDTxScreen.variationsRegion, limit: total - viewH)
        let shownRows: Int = VFDTxScreen.clippedRows(fb, listTop, viewH)
        fb.scrollRegion(id: VFDTxScreen.variationsRegion, 0, listTop, fb.cols, viewH, contentRows: total - viewH + shownRows)
        fb.pushClip(0, listTop, fb.cols, viewH, dy: -s)
        let faces: VFDTxHistoryFaces = VFDTxHistoryFaces.shared
        let sent: Int = ui.int(VFDTxScreen.variationsSentKey, default: -1)
        var index: Int = 0
        for item in items {
            let tx0: Int = c + (index % 2) * (tileW + gapX)
            let ty0: Int = listTop + (index / 2) * tileH
            let screenTop: Int = ty0 - s
            if screenTop + tileH > listTop && screenTop < listTop + viewH {
                let leds: [VFDRGB?] = faces.leds(item.hex, ctx.time)
                VFDTxScreen.drawFace(fb, tx0 + 2, ty0 + 2, leds, size: 19)
                let textX: Int = tx0 + 24
                let lines: [String] = VFDText.wrap(VFDW.upper(item.label), tileW - 26)
                var lineY: Int = ty0 + 3
                for line in lines.prefix(2) {
                    fb.text(textX, lineY, line, .small, index == sent ? VFDInk.highlight : VFDInk.text)
                    lineY += VFDW.line - 1
                }
                fb.box(tx0, ty0, tileW, tileH - 2, index == sent ? VFDInk.highlight : VFDInk.dim)
                let pickedLabel: String = item.label
                let pickedHex: String = item.hex
                let pickedIndex: Int = index
                // Sent and saved under a name that says what it is a variation of.
                let fullLabel: String = model.sourceLabel + " · " + pickedLabel
                fb.tap(tx0, ty0, tileW, tileH - 2, name: "variation:\(index)", action: {
                    tx.transmit(hex: pickedHex, label: fullLabel)
                    ui.setInt(VFDTxScreen.variationsSentKey, pickedIndex)
                    ui.setString(VFDTxScreen.variationsNoteKey, "SENT: " + pickedLabel)
                }, long: {
                    VFDTxScreen.showVariationActions(ctx, ui, label: fullLabel, hex: pickedHex)
                })
            }
            index += 1
        }
        fb.popClip()
        VFDW.listScrollbar(fb, listTop, viewH, total, s)
        fb.wantsAnimation = true
    }

    /// A variation tile's menu: SAVE TO LIBRARY, ADD TO PLAYLIST, MORE LIKE THIS, SHARE AS QR.
    fileprivate static func showVariationActions(_ ctx: VFDContext, _ ui: VFDUIState, label: String, hex: String) {
        let noteKey: String = VFDTxScreen.variationsNoteKey
        let items: [VFDMenuItem] = [
            VFDMenuItem("Save to library", action: {
                VFDTxScreen.saveToLibrary(ctx, ui, label: label, hex: hex, noteKey: noteKey)
            }),
            VFDMenuItem("Add to playlist", action: {
                VFDTxScreen.addToPlaylist(ctx, ui, label: label, hex: hex, noteKey: noteKey)
            }),
            VFDMenuItem("More like this", action: {
                VFDTxScreen.openVariations(ctx, ui, label: label, hex: hex)
            }),
            VFDMenuItem("Share as QR", action: {
                VFDTxScreen.share(ctx, label: label, hex: hex)
            }),
        ]
        ctx.menu(title: label, items: items)
    }
}

// MARK: - Share as QR

/// The QR code of a text as an image (CoreImage's generator), black on white.
private enum VFDTxQR {
    static func image(_ text: String) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        // One module becomes 12 x 12 pixels; the view scales it without smoothing.
        let scaled: CIImage = output.transformed(by: CGAffineTransform(scaleX: 12.0, y: 12.0))
        let context: CIContext = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// SHARE AS QR: the effect's link as a QR code another phone can scan, the link itself (it can
/// be selected and copied) and the system share sheet for it.
private struct VFDTxShareSheet: View {
    let title: String
    let link: String
    let image: UIImage?

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                if let qr = image {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 280, maxHeight: 280)
                        .padding(14)
                        .background(Color.white)
                        .accessibilityLabel(Text("QR code of the effect link"))
                } else {
                    Text("The QR code could not be made. The link below still works.")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                }
                Text(link)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .multilineTextAlignment(.center)
                ShareLink(item: link) {
                    Label("Share link", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                Text("On the other phone: TX → IMPORT TEXT, paste the link.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
    }
}
