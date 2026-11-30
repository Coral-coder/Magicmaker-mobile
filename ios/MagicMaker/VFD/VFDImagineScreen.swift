import SwiftUI

/// IMAGINE tab in the VFD theme: the random light show and everything it has made.
///
/// Pinned, top to bottom: the NOW PLAYING card (the current show effect on an animated band face,
/// its label, its length / MOVES / BUZZ as the band engine reads it, and STOP SHOW / START SHOW,
/// SKIP, SAVE THIS), NEXT WHEN EFFECT ENDS and SHOW BUZZES, the INTERVAL slider (not shown while
/// NEXT WHEN EFFECT ENDS is on), TUNE THE SHOW and PLAYLIST, then the HISTORY: every effect the
/// show has made, newest first, in its own scroll region about ten rows tall. A row plays its
/// effect; a tap sends it, SAVE keeps it in the library, MENU (or a hold) opens its menu with MORE
/// LIKE THIS. Two pages open over this one: TUNE THE SHOW (scrolls as a page) and MORE LIKE THIS
/// (the variations of one effect). PLAYLIST is the TX tab's page: its button shows it there and
/// its ← BACK returns here.
///
/// The show runs in TxEngine (randomShow..., showHistory, skipShow). The row pieces shared with
/// the TX tab's PLAYLIST page (the small face, the running label, save / playlist / share) are
/// VFDTxScreen's.
@MainActor
enum VFDImagineScreen: VFDScreen {
    static let title: String = "IMAGINE"
    static let tab: String = "imagine"

    // In-memory UI keys of this tab.
    /// The line over the history after an action (sent, saved, refused); "" = the hint.
    static let noteKey: String = "note"
    static let tuneOpenKey: String = "tuneOpen"
    static let intervalKey: String = "intervalMs"
    static let intervalDragKey: String = "intervalDrag"
    static let intervalDraftKey: String = "intervalDraft"
    static let historyRegion: String = "showHistory"
    /// Cells square of the NOW PLAYING face.
    static let faceSize: Int = 35
    /// INTERVAL MS: SettingSlider 500...30000 step 250.
    static let intervalLow: Double = 500
    static let intervalHigh: Double = 30000
    static let intervalStep: Double = 250

    static func headerRight(_ ctx: VFDContext) -> (text: String, action: () -> Void)? {
        return nil
    }

    static func draw(_ ctx: VFDContext) -> Int? {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let ui: VFDUIState = ctx.ui
        if ui.bool(VFDImagineScreen.tuneOpenKey) {
            // TUNE THE SHOW is longer than the screen: it scrolls as a page.
            return VFDImagineScreen.drawTune(ctx, ui)
        }
        // Everything else stays put with its own scroll region: undo any page scroll.
        let scroll: Int = -fb.originY
        fb.pushClip(0, L.contentTop + scroll, fb.cols, L.contentH, dy: scroll)
        if ui.bool(VFDImagineScreen.variationsOpenKey) {
            VFDImagineScreen.drawVariations(ctx, ui)
        } else {
            let listTop: Int = VFDImagineScreen.drawShow(ctx, ui)
            VFDImagineScreen.drawHistory(ctx, ui, listTop: listTop)
        }
        fb.popClip()
        return nil
    }
}

// MARK: - Now playing and the show's controls

/// What the band does with the current show effect (BandCheck), kept between frames.
@MainActor
private final class VFDImagineNow {
    static let shared: VFDImagineNow = VFDImagineNow()

    private var hex: String = "-"
    private var facts: String = ""

    init() {}

    /// "12.3 S · MOVES · BUZZ" for `hex`, or the engine's verdict when the band would not play it.
    func factsLine(_ hex: String) -> String {
        if hex == self.hex { return facts }
        self.hex = hex
        if hex.isEmpty {
            facts = ""
            return facts
        }
        let verdict: BandCheck = BandCheck.check(hex)
        if !verdict.plays {
            facts = VFDW.upper(verdict.headline)
            return facts
        }
        let tenths: Int = (verdict.durationMs + 50) / 100
        let length: String = "\(tenths / 10).\(tenths % 10) S"
        let motion: String = verdict.moves ? "MOVES" : "STEADY"
        let buzz: String = verdict.buzzes ? "BUZZ" : "NO BUZZ"
        facts = length + " · " + motion + " · " + buzz
        return facts
    }
}

extension VFDImagineScreen {
    /// The pinned block from L.contentTop: the NOW PLAYING card, the two switches, the interval,
    /// TUNE THE SHOW and PLAYLIST, the history's head line and its rule. Returns the first row of
    /// the history list.
    fileprivate static func drawShow(_ ctx: VFDContext, _ ui: VFDUIState) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let tx: TxEngine = ctx.tx
        let c: Int = L.left
        let w: Int = L.width
        var y: Int = VFDImagineScreen.nowPlaying(ctx, ui, c, L.contentTop, w)

        let whenEnds: Bool = tx.showWhenEffectEnds
        y = VFDW.toggle(fb, L, c, y, w, "NEXT WHEN EFFECT ENDS", whenEnds, name: "toggle:SHOW WHEN ENDS",
                        labelColor: whenEnds ? VFDInk.highlight : VFDInk.dim, action: {
                            tx.setShowWhenEffectEnds(!tx.showWhenEffectEnds)
                        })
        let buzzes: Bool = tx.showBuzzEnabled
        y = VFDW.toggle(fb, L, c, y, w, "SHOW BUZZES", buzzes, name: "toggle:SHOW BUZZES",
                        labelColor: buzzes ? VFDInk.highlight : VFDInk.dim, action: {
                            tx.setShowBuzz(!tx.showBuzzEnabled)
                        })
        if !whenEnds {
            y = VFDImagineScreen.intervalSlider(ctx, ui, c, y, w)
        }

        // TUNE THE SHOW and PLAYLIST side by side (PLAYLIST under it when they do not fit).
        let tuneLabel: String = "TUNE THE SHOW"
        let tuneW: Int = VFDText.width(tuneLabel) + 12
        VFDW.button(fb, L, c, y, tuneW, tuneLabel, name: "button:TUNE THE SHOW", action: {
            VFDImagineScreen.openTune(ctx, ui)
        })
        let queued: Int = ctx.store.playlist().count
        let playlistLabel: String = tx.playlistEnabled ? "PLAYLIST \(queued) · ON" : "PLAYLIST \(queued)"
        let playlistW: Int = VFDText.width(playlistLabel) + 12
        var playlistX: Int = c + tuneW + 4
        if playlistX + playlistW > c + w {
            y += VFDW.ctrlH + VFDW.gap
            playlistX = c
        }
        VFDW.button(fb, L, playlistX, y, playlistW, playlistLabel, name: "button:PLAYLIST", action: {
            VFDTxScreen.openPlaylist(ctx, returnTo: VFDImagineScreen.tab)
        })
        y += VFDW.ctrlH + VFDW.gap

        // The history's head line (or what the last action did), CLEAR at its right, the rule.
        let made: Int = tx.showHistory.count
        let clearW: Int = VFDText.width("CLEAR") + 12
        VFDW.button(fb, L, c + w - clearW, y, clearW, "CLEAR", enabled: made > 0, name: "button:HISTORY CLEAR",
                    alarm: true, action: {
                        ctx.confirm(title: "CLEAR THE SHOW HISTORY?", message: "Saved presets stay in the library.",
                                    confirmLabel: "CLEAR", destructive: true) {
                            tx.clearShowHistory()
                            ui.setString(VFDImagineScreen.noteKey, "")
                        }
                    })
        let note: String = ui.string(VFDImagineScreen.noteKey)
        let head: String = note.isEmpty ? "HISTORY · \(made) · TAP SENDS · MENU: MORE" : VFDW.upper(note)
        fb.textFit(c, y + VFDW.ctrlText, head, w - clearW - 6, .small, note.isEmpty ? VFDInk.dim : VFDInk.highlight)
        y += VFDW.ctrlH + VFDW.gap
        fb.hline(c, y, w, VFDInk.dim)
        return y + 1
    }

    /// The NOW PLAYING card from row `top`: the face on the left, the label and the facts beside
    /// it, the three buttons under them, in a titled panel. Returns the next free row.
    fileprivate static func nowPlaying(_ ctx: VFDContext, _ ui: VFDUIState, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let tx: TxEngine = ctx.tx
        let inner = VFDW.panelInner(c, top, w, title: true)
        let face: Int = VFDImagineScreen.faceSize
        let hex: String = tx.randomShowHex
        let running: Bool = tx.randomShowEnabled
        var leds: [VFDRGB?] = Array(repeating: nil, count: 5)
        if !hex.isEmpty {
            leds = VFDTxHistoryFaces.shared.leds(hex, ctx.time)
            fb.wantsAnimation = true
        }
        let fx: Int = inner.c
        let fy: Int = inner.r
        VFDImagineScreen.drawBigFace(fb, fx, fy, leds, size: face)

        // The text column: the label (running when it is longer than the column), the facts, the
        // show's state.
        let tx0: Int = fx + face + 6
        let room: Int = inner.c + inner.w - tx0
        var label: String = VFDW.upper(VFDTxScreen.plainLabel(tx.randomShowLabel))
        if VFDText.strip(label).isEmpty {
            label = running ? "ROLLING THE DICE…" : "NOTHING YET"
        }
        var ty: Int = fy + 3
        VFDTxScreen.drawRunningLabel(ctx, tx0, ty, label, room: room, VFDInk.highlight)
        ty += VFDW.line
        let facts: String = VFDImagineNow.shared.factsLine(hex)
        if facts.isEmpty {
            fb.textFit(tx0, ty, "START THE SHOW OR SKIP", room, .small, VFDInk.dim)
        } else {
            fb.textFit(tx0, ty, facts, room, .small, VFDInk.text)
        }
        ty += VFDW.line
        fb.textFit(tx0, ty, running ? "SHOW ON" : "SHOW OFF", room, .small, running ? VFDInk.highlight : VFDInk.dim)

        var y: Int = fy + face + 3
        let hasEffect: Bool = !hex.isEmpty
        y = VFDW.buttons(fb, L, inner.c, y, inner.w, [running ? "STOP SHOW" : "START SHOW", "SKIP", "SAVE THIS"],
                         primary: running ? 0 : nil, enabled: [true, true, hasEffect], equal: false,
                         onSelect: { (index: Int) in
            if index == 0 {
                VFDImagineScreen.toggleShow(ctx, ui)
            } else if index == 1 {
                tx.skipShow()
                ui.setString(VFDImagineScreen.noteKey, "")
            } else {
                VFDTxScreen.saveToLibrary(ctx, ui, label: tx.randomShowLabel, hex: tx.randomShowHex,
                                          noteKey: VFDImagineScreen.noteKey)
            }
        })
        return VFDW.panel(fb, L, c, top, w, y - top + 1, title: "NOW PLAYING")
    }

    /// The band face `size` cells square at (x, y): the diffused face of SETTINGS → BAND PREVIEW
    /// (VFDBandFace.draw), or five LED discs on its 3 x 3 grid for the dots style.
    fileprivate static func drawBigFace(_ fb: VFDFrameBuffer, _ x: Int, _ y: Int, _ leds: [VFDRGB?], size: Int) {
        if VFDBandFace.draw(fb, x, y, leds, VFDBandFace.style, size: size) { return }
        let led: Int = max(5, (size * 9) / 35)
        let pitch: Int = max(led + 1, (size - led) / 2)
        let spots: [(c: Int, r: Int)] = [(1, 1), (2, 0), (2, 2), (0, 2), (0, 0)]
        var z: Int = 0
        for spot in spots {
            let lx: Int = x + spot.c * pitch
            let ly: Int = y + spot.r * pitch
            if z < leds.count, let rgb = leds[z] {
                VFDW.led(fb, lx, ly, 0, size: led, fill: rgb)
            } else {
                VFDW.led(fb, lx, ly, nil, size: led)
            }
            z += 1
        }
    }

    // MARK: interval

    /// The pace kept for START: what the slider was set to here, else the engine's.
    fileprivate static func intervalValue(_ ctx: VFDContext, _ ui: VFDUIState) -> Double {
        if ui.has(VFDImagineScreen.intervalKey) {
            return ui.double(VFDImagineScreen.intervalKey, default: 3000)
        }
        return Double(ctx.tx.randomShowIntervalMs)
    }

    /// A new pace applies to a running show at once; otherwise it is kept for START.
    fileprivate static func commitInterval(_ ctx: VFDContext, _ ui: VFDUIState, _ ms: Double) {
        ui.setDouble(VFDImagineScreen.intervalKey, ms)
        if ctx.tx.randomShowEnabled {
            ctx.tx.setRandomShow(enabled: true, intervalMs: VFDImagineScreen.showMilliseconds(ms))
        }
    }

    fileprivate static func toggleShow(_ ctx: VFDContext, _ ui: VFDUIState) {
        let next: Bool = !ctx.tx.randomShowEnabled
        let ms: Int = VFDImagineScreen.showMilliseconds(VFDImagineScreen.intervalValue(ctx, ui))
        ctx.tx.setRandomShow(enabled: next, intervalMs: ms)
    }

    fileprivate static func showMilliseconds(_ value: Double) -> Int {
        if !value.isFinite { return 3000 }
        let bounded: Double = min(max(value, 0), 3_600_000)
        return Int(bounded)
    }

    /// SettingSlider.snap: the nearest multiple of step (halves up), kept inside the range.
    fileprivate static func snap(_ v: Double) -> Double {
        let low: Double = VFDImagineScreen.intervalLow
        let high: Double = VFDImagineScreen.intervalHigh
        let step: Double = VFDImagineScreen.intervalStep
        if !v.isFinite { return low }
        let steps: Double = (v / step + 0.5).rounded(.down)
        return min(max(steps * step, low), high)
    }

    /// INTERVAL MS (500...30000 step 250): [-] and [+] step it, the bar's drag follows the finger
    /// and commits on release.
    fileprivate static func intervalSlider(_ ctx: VFDContext, _ ui: VFDUIState, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let low: Double = VFDImagineScreen.intervalLow
        let high: Double = VFDImagineScreen.intervalHigh
        let step: Double = VFDImagineScreen.intervalStep
        let value: Double = VFDImagineScreen.intervalValue(ctx, ui)
        let dragging: Bool = ui.bool(VFDImagineScreen.intervalDragKey)
        let raw: Double = dragging ? ui.double(VFDImagineScreen.intervalDraftKey, default: value) : value
        let shown: Double = VFDImagineScreen.snap(raw)
        let frac: Double = (shown - low) / (high - low)
        let valueText: String = String(Int(shown.rounded()))
        let end: Int = VFDW.slider(fb, L, c, top, w, "INTERVAL MS", valueText, frac,
                                   name: "slider:INTERVAL", canDec: value > low, canInc: value < high,
                                   onDec: {
                                       ui.setBool(VFDImagineScreen.intervalDragKey, false)
                                       VFDImagineScreen.commitInterval(ctx, ui, VFDImagineScreen.snap(value - step))
                                   },
                                   onInc: {
                                       ui.setBool(VFDImagineScreen.intervalDragKey, false)
                                       VFDImagineScreen.commitInterval(ctx, ui, VFDImagineScreen.snap(value + step))
                                   })
        // The bar's drag: the value follows the finger and is committed on release.
        let barRow: Int = VFDW.groupTop(L, top) + VFDW.labelH
        let bx: Int = c + VFDW.stepW + 4
        let bw: Int = w - 2 * (VFDW.stepW + 4)
        VFDW.tap(fb, bx - 2, barRow, bw + 4, VFDW.ctrlH, "slider:INTERVAL:bar",
                 drag: { (fraction: Double, ended: Bool) -> Void in
                     let span: Double = Double(bw + 4)
                     let barW: Double = Double(max(1, bw))
                     let pos: Double = (fraction * span - 2.0) / barW
                     let f: Double = min(max(pos, 0.0), 1.0)
                     let ms: Double = low + f * (high - low)
                     if ended {
                         ui.setBool(VFDImagineScreen.intervalDragKey, false)
                         VFDImagineScreen.commitInterval(ctx, ui, VFDImagineScreen.snap(ms))
                     } else {
                         ui.setDouble(VFDImagineScreen.intervalDraftKey, ms)
                         ui.setBool(VFDImagineScreen.intervalDragKey, true)
                     }
                 })
        return end
    }
}

// MARK: - History

extension VFDImagineScreen {
    /// HISTORY: every effect the show has made, newest first, in a list that scrolls about ten
    /// rows at a time, from row `listTop` to the bottom of the content. Each row plays its
    /// effect; a tap sends it, SAVE puts it in the library, MENU (or a hold) opens its menu.
    fileprivate static func drawHistory(_ ctx: VFDContext, _ ui: VFDUIState, listTop: Int) {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let tx: TxEngine = ctx.tx
        let c: Int = L.left
        let w: Int = L.width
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
        let s: Int = ctx.scroll(VFDImagineScreen.historyRegion, limit: total - viewH)
        let shownRows: Int = VFDTxScreen.clippedRows(fb, listTop, viewH)
        fb.scrollRegion(id: VFDImagineScreen.historyRegion, 0, listTop, fb.cols, viewH,
                        contentRows: total - viewH + shownRows)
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
                let label: String = VFDW.upper(VFDTxScreen.plainLabel(item.label))
                let ty: Int = ry + (rowH - 7) / 2
                VFDTxScreen.drawRunningLabel(ctx, tx0, ty, label, room: room, VFDInk.text)
                let picked: ShowHistoryEntry = item
                fb.tap(c, ry, w - sideW - 2, rowH, name: "history:\(item.id)", action: {
                    tx.transmit(hex: picked.hex, label: picked.label)
                    ui.setString(VFDImagineScreen.noteKey, "SENT: " + VFDTxScreen.plainLabel(picked.label))
                }, long: {
                    VFDImagineScreen.showHistoryActions(ctx, ui, picked)
                })
                let mx: Int = c + w - sideW
                fb.box(mx, ry + (rowH - 11) / 2, menuW, 11, VFDInk.dim)
                fb.text(mx + 4, ry + (rowH - 11) / 2 + 2, "MENU", .small, VFDInk.text)
                fb.tap(mx, ry, menuW + 1, rowH, name: "history:menu:\(item.id)", action: {
                    VFDImagineScreen.showHistoryActions(ctx, ui, picked)
                })
                let sx: Int = c + w - saveW
                fb.box(sx, ry + (rowH - 11) / 2, saveW, 11, VFDInk.dim)
                fb.text(sx + 4, ry + (rowH - 11) / 2 + 2, "SAVE", .small, VFDInk.highlight)
                fb.tap(sx, ry, saveW, rowH, name: "history:save:\(item.id)", action: {
                    VFDTxScreen.saveToLibrary(ctx, ui, label: picked.label, hex: picked.hex,
                                              noteKey: VFDImagineScreen.noteKey)
                })
                fb.hline(c, ry + rowH - 1, w, VFDInk.dim)
            }
            index += 1
        }
        fb.popClip()
        VFDW.listScrollbar(fb, listTop, viewH, total, s)
        fb.wantsAnimation = true
    }

    /// A history row's menu: SEND, MORE LIKE THIS, ADD TO PLAYLIST, SAVE, SHARE AS QR, REMOVE.
    fileprivate static func showHistoryActions(_ ctx: VFDContext, _ ui: VFDUIState, _ entry: ShowHistoryEntry) {
        let tx: TxEngine = ctx.tx
        let noteKey: String = VFDImagineScreen.noteKey
        let items: [VFDMenuItem] = [
            VFDMenuItem("Send", action: {
                tx.transmit(hex: entry.hex, label: entry.label)
                ui.setString(noteKey, "SENT: " + VFDTxScreen.plainLabel(entry.label))
            }),
            VFDMenuItem("More like this", action: {
                VFDImagineScreen.openVariations(ctx, ui, label: entry.label, hex: entry.hex)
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

// MARK: - More like this

/// The variations on show: what they are of, and the set made last.
@MainActor
private final class VFDImagineVariations {
    static let shared: VFDImagineVariations = VFDImagineVariations()
    static let count: Int = 12
    var sourceLabel: String = ""
    var sourceHex: String = ""
    var items: [(label: String, hex: String)] = []
    init() {}

    func make(label: String, hex: String) {
        sourceLabel = label
        sourceHex = hex
        items = BandVariations.of(hex, count: VFDImagineVariations.count)
    }
}

extension VFDImagineScreen {
    static let variationsOpenKey: String = "variationsOpen"
    static let variationsRegion: String = "variations"
    static let variationsNoteKey: String = "variationsNote"
    /// The tile sent last (its index), -1 for none.
    static let variationsSentKey: String = "variationsSent"

    /// MORE LIKE THIS: makes the variations of an effect and opens their page.
    fileprivate static func openVariations(_ ctx: VFDContext, _ ui: VFDUIState, label: String, hex: String) {
        VFDImagineVariations.shared.make(label: VFDTxScreen.plainLabel(label), hex: hex)
        ctx.setScroll(VFDImagineScreen.variationsRegion, 0)
        ui.setString(VFDImagineScreen.variationsNoteKey, "")
        ui.setInt(VFDImagineScreen.variationsSentKey, -1)
        ui.setBool(VFDImagineScreen.variationsOpenKey, true)
    }

    /// The variations of one effect as animated tiles, two to a row: a tap sends one, a hold
    /// opens its menu (save, playlist, more like it, share).
    fileprivate static func drawVariations(_ ctx: VFDContext, _ ui: VFDUIState) {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let tx: TxEngine = ctx.tx
        let model: VFDImagineVariations = VFDImagineVariations.shared
        let c: Int = L.left
        let w: Int = L.width
        var y: Int = L.contentTop
        y = VFDW.buttons(fb, L, c, y, w, ["← BACK", "NEW SET", "ORIGINAL"], equal: false,
                         onSelect: { (index: Int) in
            if index == 0 {
                ui.setBool(VFDImagineScreen.variationsOpenKey, false)
            } else if index == 1 {
                model.make(label: model.sourceLabel, hex: model.sourceHex)
                ui.setInt(VFDImagineScreen.variationsSentKey, -1)
                ui.setString(VFDImagineScreen.variationsNoteKey, "")
            } else {
                tx.transmit(hex: model.sourceHex, label: model.sourceLabel)
                ui.setInt(VFDImagineScreen.variationsSentKey, -1)
                ui.setString(VFDImagineScreen.variationsNoteKey, "SENT THE ORIGINAL")
            }
        })
        fb.textFit(c, y + 1, "LIKE: " + VFDW.upper(model.sourceLabel), w, .small, VFDInk.text)
        y += VFDW.line
        let note: String = ui.string(VFDImagineScreen.variationsNoteKey)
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
        let s: Int = ctx.scroll(VFDImagineScreen.variationsRegion, limit: total - viewH)
        let shownRows: Int = VFDTxScreen.clippedRows(fb, listTop, viewH)
        fb.scrollRegion(id: VFDImagineScreen.variationsRegion, 0, listTop, fb.cols, viewH,
                        contentRows: total - viewH + shownRows)
        fb.pushClip(0, listTop, fb.cols, viewH, dy: -s)
        let faces: VFDTxHistoryFaces = VFDTxHistoryFaces.shared
        let sent: Int = ui.int(VFDImagineScreen.variationsSentKey, default: -1)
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
                    ui.setInt(VFDImagineScreen.variationsSentKey, pickedIndex)
                    ui.setString(VFDImagineScreen.variationsNoteKey, "SENT: " + pickedLabel)
                }, long: {
                    VFDImagineScreen.showVariationActions(ctx, ui, label: fullLabel, hex: pickedHex)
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
        let noteKey: String = VFDImagineScreen.variationsNoteKey
        let items: [VFDMenuItem] = [
            VFDMenuItem("Save to library", action: {
                VFDTxScreen.saveToLibrary(ctx, ui, label: label, hex: hex, noteKey: noteKey)
            }),
            VFDMenuItem("Add to playlist", action: {
                VFDTxScreen.addToPlaylist(ctx, ui, label: label, hex: hex, noteKey: noteKey)
            }),
            VFDMenuItem("More like this", action: {
                VFDImagineScreen.openVariations(ctx, ui, label: label, hex: hex)
            }),
            VFDMenuItem("Share as QR", action: {
                VFDTxScreen.share(ctx, label: label, hex: hex)
            }),
        ]
        ctx.menu(title: label, items: items)
    }
}

// MARK: - Tune the show

extension VFDImagineScreen {
    fileprivate static func openTune(_ ctx: VFDContext, _ ui: VFDUIState) {
        ui.setBool(VFDImagineScreen.tuneOpenKey, true)
        ctx.setPageScroll(0)
    }

    fileprivate static func closeTune(_ ctx: VFDContext, _ ui: VFDUIState) {
        ui.setBool(VFDImagineScreen.tuneOpenKey, false)
        ctx.setPageScroll(0)
    }

    fileprivate static func saveShowOptions(_ ctx: VFDContext, _ options: BandShowOptions) {
        BandShowOptions.save(options)
        ctx.redraw()
    }

    /// Text wrapped full width, as given. Returns the next free row.
    fileprivate static func tuneNote(_ ctx: VFDContext, _ c: Int, _ y: Int, _ w: Int, _ s: String,
                                     _ color: UInt8 = VFDInk.dim) -> Int {
        return VFDW.textBlock(ctx.fb, ctx.L, c, y, w, s, color: color)
    }

    /// TUNE THE SHOW: which kinds of effect the random show may make, no flashing, how fast, and
    /// "only these colours" as a grid of the 29 palette colours to tap in and out. A page that
    /// scrolls: returns its end row.
    fileprivate static func drawTune(_ ctx: VFDContext, _ ui: VFDUIState) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let c: Int = L.left
        let w: Int = L.width
        let options: BandShowOptions = BandShowOptions.load()
        var y: Int = L.contentTop
        let backW: Int = VFDText.width("← BACK") + 12
        VFDW.button(fb, L, c, y, backW, "← BACK", name: "button:TUNE BACK", action: {
            VFDImagineScreen.closeTune(ctx, ui)
        })
        fb.textFit(c + backW + 6, y + VFDW.ctrlText, "TUNE THE SHOW", w - backW - 6, .small, VFDInk.highlight)
        y += VFDW.ctrlH + VFDW.gap + 2
        y = tuneNote(ctx, c, y, w, "What the random light show may make. Now: " + options.summary + ".", VFDInk.text)
        if !options.isEverything {
            y = VFDW.button(fb, L, c, y, nil, "ALLOW EVERYTHING", action: {
                VFDImagineScreen.saveShowOptions(ctx, BandShowOptions.all)
            })
        }
        y = VFDW.label(fb, L, c, y, w, "KINDS OF EFFECT", color: VFDInk.highlight)
        for kind in BandShowOptions.Kind.allCases {
            let which: BandShowOptions.Kind = kind
            let on: Bool = options.allows(which)
            y = VFDW.toggle(fb, L, c, y, w, which.label, on, name: "toggle:SHOW KIND " + which.rawValue,
                            labelColor: on ? VFDInk.highlight : VFDInk.dim, action: {
                                VFDImagineScreen.saveShowOptions(ctx, options.setting(which, !on))
                            })
        }
        if options.allowedBases.isEmpty {
            y = tuneNote(ctx, c, y, w, "Every kind is off: the show plays steady colours.")
        }
        y = VFDW.label(fb, L, c, y, w, "FLASHING", color: VFDInk.highlight)
        let calm: Bool = options.noFlashing
        y = VFDW.toggle(fb, L, c, y, w, "NO FLASHING", calm, name: "toggle:SHOW NO FLASHING",
                        labelColor: calm ? VFDInk.highlight : VFDInk.dim, action: {
                            var next: BandShowOptions = options
                            next.noFlashing = !calm
                            VFDImagineScreen.saveShowOptions(ctx, next)
                        })
        var left: [String] = []
        for id in BandShowOptions.flashingBuiltIns {
            if let b = BandBlocks.builtIn(id) { left.append(b.name) }
        }
        for name in BandShowOptions.flashingRecipes { left.append(name) }
        let leftOut: String = "Leaves out: " + left.joined(separator: ", ")
        y = tuneNote(ctx, c, y, w, leftOut + " — and anything else the band's engine shows going on and off twice a second or faster.")
        y = VFDW.label(fb, L, c, y, w, "HOW FAST", color: VFDInk.highlight)
        let speeds: [Int] = options.allowedSpeeds
        for speed in 0..<4 {
            let step: Int = speed
            let on: Bool = speeds.contains(step)
            let only: Bool = on && speeds.count == 1
            let title: String = step < BandShowOptions.speedLabels.count ? BandShowOptions.speedLabels[step] : "Speed \(step)"
            y = VFDW.toggle(fb, L, c, y, w, title, on, enabled: !only, name: "toggle:SHOW SPEED \(step)",
                            labelColor: on ? VFDInk.highlight : VFDInk.dim, action: {
                                VFDImagineScreen.saveShowOptions(ctx, options.togglingSpeed(step))
                            })
        }
        y = tuneNote(ctx, c, y, w, "The time one frame lasts; a pass is 30 frames. At least one stays on.")
        y = VFDW.label(fb, L, c, y, w, "ONLY THESE COLOURS", color: VFDInk.highlight)
        let picked: [Int] = options.restrictsColours ? options.allowedColours : []
        var words: String = "None picked: the show uses every colour. Tap colours to keep it to them."
        if !picked.isEmpty {
            words = "\(picked.count) picked. Effects that bring their own colours, and RGB, are left out."
        }
        y = tuneNote(ctx, c, y, w, words, picked.isEmpty ? VFDInk.dim : VFDInk.text)
        let cols: Int = 8
        let gap: Int = 3
        let bw: Int = (w - (cols - 1) * gap) / cols
        let bh: Int = bw + 10
        for i in 0..<BandShowOptions.colourCount {
            let index: Int = i
            let x: Int = c + (i % cols) * (bw + gap)
            let ty: Int = y + (i / cols) * (bh + gap)
            let code: String = String(format: "%02X", i)
            let on: Bool = picked.contains(index)
            fb.fill(x, ty, bw, bw, fb.rgb(VFDColors.starlightGlow(i)))
            if on {
                fb.box(x - 1, ty - 1, bw + 2, bh + 1, VFDInk.highlight)
            }
            fb.text(VFDW.cx(x, bw, code), ty + bw + 2, code, .small, on ? VFDInk.highlight : VFDInk.dim)
            VFDW.tap(fb, x, ty, bw, bh, "showcolour:\(i)", action: {
                VFDImagineScreen.saveShowOptions(ctx, options.togglingColour(index))
            })
        }
        let rows: Int = (BandShowOptions.colourCount + cols - 1) / cols
        y += rows * (bh + gap) + VFDW.gap
        if !picked.isEmpty {
            y = VFDW.button(fb, L, c, y, nil, "EVERY COLOUR", action: {
                var next: BandShowOptions = options
                next.palette = []
                VFDImagineScreen.saveShowOptions(ctx, next)
            })
        }
        return y + VFDW.gap
    }
}
