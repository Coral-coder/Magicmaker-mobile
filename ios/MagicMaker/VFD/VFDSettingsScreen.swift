import SwiftUI
import PhotosUI

/// SETTINGS tab in the VFD theme, exactly as tools/vfd/screens/settings.py draws it, on the
/// standard SettingsScreen's real values and actions: the screen note, APPEARANCE (THEME, then
/// BASE COLOUR with the stored colour's hex on its label row and a true-colour swatch in every
/// chip; CUSTOM opens the system colour picker in a sheet; then the two STANDARD LOOK INSIDE VFD
/// switches: the street map in DIAG, the smooth band face in the Lab), BAND PREVIEW, MAP (the
/// capture map's heatmap: on / off, HEAT BY, RADIUS), TRANSMISSION SETTINGS (folds, under
/// the standard screen's preference key: relay note, TX MODE switch, BROADCAST STRENGTH, the WAKE
/// SLICE / COMMAND BURST / STARLIGHT WAND sliders), SCAN FILTER, BACKGROUND, APPLE WATCH (the watch
/// favourites, Watch/VFDWatchSection.swift), BOARD FIRMWARE (the
/// ESP32's firmware and its Bluetooth update, FirmwareUpdater), BOARD POWER (while the ESP32 is the
/// backend: its battery, the LOW CUTOFF and RADIO SLEEP chips and POWER OFF,
/// AppViewModel.esp32PowerSummary) and
/// ABOUT.
@MainActor
enum VFDSettingsScreen: VFDScreen {
    static let title: String = "SETTINGS"

    static let headerNote: String = "Global transmission tuning — applies to every TX."
    static let themes: [String] = ["STANDARD", "VFD"]

    static func headerRight(_ ctx: VFDContext) -> (text: String, action: () -> Void)? {
        return nil
    }

    static func draw(_ ctx: VFDContext) -> Int? {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let c: Int = L.left
        let w: Int = L.width
        var y: Int = L.contentTop
        y = VFDW.textBlock(fb, L, c, y, w, headerNote, color: VFDInk.dim)
        y = appearance(ctx, c, y, w)
        y = bandPreview(ctx, c, y, w)
        y = mapBlock(ctx, c, y, w)
        y = transmission(ctx, c, y, w)
        y = scanFilter(ctx, c, y, w)
        y = background(ctx, c, y, w)
        y = VFDWatchSection.draw(ctx, c, y, w)
        y = firmware(ctx, c, y, w)
        y = hubSync(ctx, c, y, w)
        y = boardPower(ctx, c, y, w)
        y = magicBand(ctx, c, y, w)
        y = ledStrip(ctx, c, y, w)
        y = about(ctx, c, y, w)
        return y
    }

    /// APPEARANCE: THEME [STANDARD] [VFD]; under VFD, BASE COLOUR (#RRGGBB right-aligned in
    /// highlight) and the chips, left-flowing like THEME.
    static func appearance(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let settings: VFDSettings = ctx.settings
        var y: Int = VFDW.section(fb, L, c, top, w, "APPEARANCE")
        let themeIndex: Int = settings.theme == .vfd ? 1 : 0
        y = VFDW.options(fb, L, c, y, w, themes, selected: themeIndex, label: "THEME", onSelect: { index in
            let next: VFDTheme = index == 0 ? VFDTheme.standard : VFDTheme.vfd
            settings.theme = next
        })
        // STORY THEME: the standard screens in one of the story skins (leaves the VFD theme).
        y = VFDW.button(fb, L, c, y + 2, nil, "Story themes…", primary: false, action: {
            var items: [VFDMenuItem] = []
            for skin in MMSkin.allCases {
                items.append(VFDMenuItem(skin.label, action: {
                    settings.skin = skin
                    settings.theme = VFDTheme.standard
                }))
            }
            ctx.menu(title: "Story theme (standard screens)", items: items)
        })
        if settings.theme != .vfd {
            return y
        }
        let r: Int = VFDW.groupTop(L, y)
        let hx: String = settings.base.rgb.hex
        let vw: Int = VFDText.width(hx)
        fb.text(c + w - vw, r, hx, .small, VFDInk.highlight)
        fb.textFit(c, r, "BASE COLOUR", w - vw - 6, .small, VFDInk.dim)
        y = baseChips(ctx, c, r + VFDW.labelH, w)
        return standardLooks(ctx, c, y, w)
    }

    /// The two places where this theme can show the standard theme's view inside the grid: the
    /// MapKit street map in DIAG's MAP section (off by default), and BAND DISPLAY, the one choice
    /// both themes share (BandDisplay): DOT MATRIX is this theme's band face everywhere; SMOOTH
    /// lays the Standard theme's smooth band over the Lab's two faces (the faces in lists stay
    /// dot matrix here).
    static func standardLooks(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let ui: VFDUIState = ctx.ui
        var y: Int = VFDW.label(fb, L, c, top, w, "STANDARD LOOK INSIDE VFD")
        let mapStandard: Bool = MapPrefs.standardMap
        y = VFDW.toggle(fb, L, c, y, w, "MAP: STANDARD STREET MAP", mapStandard, name: "toggle:MAP STANDARD",
                        labelColor: mapStandard ? VFDInk.highlight : VFDInk.dim, action: {
                            ui.setStoredBool(MapPrefs.standardMapKey, !MapPrefs.standardMap)
                        })
        y = VFDW.textBlock(fb, L, c, y, w, "ON: THE STREET MAP IN DIAG, AS THE STANDARD THEME SHOWS IT.",
                           color: VFDInk.dim)
        let modes: [BandDisplayMode] = BandDisplayMode.allCases
        let labels: [String] = modes.map { (mode: BandDisplayMode) -> String in mode.label }
        let current: BandDisplayMode = BandDisplay.mode
        let selected: Int = modes.firstIndex(of: current) ?? 0
        y = VFDW.options(fb, L, c, y, w, labels, selected: selected, label: "BAND DISPLAY", onSelect: { (index: Int) in
            if index >= 0 && index < modes.count {
                BandDisplay.set(modes[index])
                ctx.redraw()
            }
        })
        let multiOn: Bool = ctx.settings.multiViewEnabled
        y = VFDW.toggle(fb, L, c, y, w, "MULTI-VIEW (LANDSCAPE)", multiOn, name: "toggle:MULTI-VIEW",
                        labelColor: multiOn ? VFDInk.highlight : VFDInk.dim, action: {
                            ctx.settings.multiViewEnabled = !ctx.settings.multiViewEnabled
                            ctx.redraw()
                        })
        y = VFDW.textBlock(fb, L, c, y, w, "SPLIT SCREEN IN LANDSCAPE ONLY ON UNFOLDED DUO; PORTRAIT FOCUSES ON ONE SCREEN.",
                           color: VFDInk.dim)
        return VFDW.textBlock(fb, L, c, y, w, "ONE CHOICE FOR BOTH THEMES. DOT MATRIX: THE BAND ON THIS DISPLAY'S CELLS, IN THE BAND PREVIEW STYLE BELOW. SMOOTH: THE STANDARD THEME'S SMOOTH BAND, HERE OVER THE LAB'S BAND FACES (FACES IN LISTS STAY DOT MATRIX).",
                              color: VFDInk.dim)
    }

    /// MAP: the heatmap of the capture map (DIAG → MAP), for both the dot-matrix plot and the
    /// street map: on / off, what the heat stands for and how far one cell spreads.
    static func mapBlock(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let ui: VFDUIState = ctx.ui
        var y: Int = VFDW.section(fb, L, c, top, w, "MAP")
        let heatOn: Bool = MapPrefs.heatOn
        y = VFDW.toggle(fb, L, c, y, w, "HEATMAP", heatOn, name: "toggle:MAP HEATMAP",
                        labelColor: heatOn ? VFDInk.highlight : VFDInk.dim, action: {
                            ui.setStoredBool(MapPrefs.heatOnKey, !MapPrefs.heatOn)
                        })
        let metrics: [MapHeatMetric] = MapHeatMetric.allCases
        var metricLabels: [String] = []
        var metricIndex: Int? = nil
        for metric in metrics {
            if metric == MapPrefs.heatBy { metricIndex = metricLabels.count }
            metricLabels.append(metric.label)
        }
        y = VFDW.options(fb, L, c, y, w, metricLabels, selected: metricIndex, label: "HEAT BY",
                         name: "option:MAP HEAT BY", onSelect: { (index: Int) in
                             if index >= 0 && index < metrics.count {
                                 ui.setStoredString(MapPrefs.heatByKey, metrics[index].rawValue)
                             }
                         })
        let radii: [MapHeatRadius] = MapHeatRadius.allCases
        var radiusLabels: [String] = []
        var radiusIndex: Int? = nil
        for radius in radii {
            if radius == MapPrefs.heatRadius { radiusIndex = radiusLabels.count }
            radiusLabels.append(radius.label)
        }
        y = VFDW.options(fb, L, c, y, w, radiusLabels, selected: radiusIndex, label: "RADIUS",
                         name: "option:MAP RADIUS", onSelect: { (index: Int) in
                             if index >= 0 && index < radii.count {
                                 ui.setStoredString(MapPrefs.heatRadiusKey, radii[index].rawValue)
                             }
                         })
        return VFDW.textBlock(fb, L, c, y, w, "THE MAP IS IN DIAG. HEAT BY PACKETS: HOW MANY WERE HEARD AT A SPOT. BY SIGNAL: HOW STRONG THE BEST ONE WAS.",
                              color: VFDInk.dim)
    }

    /// The BASE COLOUR chips: VFDW.options geometry with one extra glyph slot after "[" holding a
    /// 5 x 5 swatch of the chip's own colour (CUSTOM: the stored custom colour). The selected chip
    /// is the solid block with its name cut out and an unlit ring around the swatch. Taps
    /// "option:BASE COLOUR:<ITEM>".
    static func baseChips(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let settings: VFDSettings = ctx.settings
        let items: [String] = VFDSettings.baseItems
        let selected: Int = settings.baseIndex
        let adv: Int = VFDW.adv
        var x: Int = c
        var y: Int = top
        var i: Int = 0
        for item in items {
            var ow: Int = VFDText.width(count: VFDText.length(item) + 3)
            if x > c && x + ow > c + w {
                x = c
                y += VFDW.ctrlH + VFDW.gap
            }
            ow = min(ow, c + w - x)
            let shown: String = VFDText.fit(item, ow - 3 * adv)
            let fw: Int = VFDText.width(count: VFDText.length(shown) + 3)
            let ty: Int = y + VFDW.ctrlText
            if i == selected {
                fb.fill(x, y + 1, fw, VFDW.ctrlH - 2, VFDInk.highlight)
                fb.fill(x + adv - 1, ty, 7, 7, VFDInk.unlit)
                fb.text(x + 2 * adv, ty, shown, .small, VFDInk.unlit)
            } else {
                fb.text(x, ty, "[", .small, VFDInk.dim)
                fb.text(x + 2 * adv, ty, shown, .small, VFDInk.text)
                fb.text(x + fw - 5, ty, "]", .small, VFDInk.dim)
            }
            let swatch: UInt8 = fb.rgb(settings.itemRGB(i))
            fb.fill(x + adv, ty + 1, 5, 5, swatch)
            let index: Int = i
            VFDW.tap(fb, x - VFDW.optGap / 2, y, ow + VFDW.optGap, VFDW.ctrlH, "option:BASE COLOUR:" + item,
                     action: {
                         VFDSettingsScreen.chooseBase(ctx, index)
                     })
            x += ow + VFDW.optGap
            i += 1
        }
        return y + VFDW.ctrlH + VFDW.gap
    }

    /// A preset applies at once; CUSTOM selects the stored custom colour and opens the picker.
    static func chooseBase(_ ctx: VFDContext, _ index: Int) {
        ctx.settings.selectBase(index: index)
        if index >= VFDBase.presets.count {
            ctx.sheet(id: "vfd.customBase") {
                VFDCustomColorSheet()
            }
        }
    }
}

// MARK: - Copy and settings keys

private enum VFDSettingsCopy {
    /// SettingsScreenPrefs.transmissionCollapsedKey (Android's preference name).
    static let transmissionCollapsedKey: String = "lab_tx_settings_collapsed"
    /// settingsPowerNames: broadcast strength levels 0...3.
    static let powerNames: [String] = ["MIN", "LOW", "MED", "MAX"]
    static let linkedNote: String = "ANDROID RELAY LINKED — CHANGES ARE SENT TO IT TOO"
    static let esp32LinkedNote: String = "ESP32 LINKED — CHANGES ARE SENT TO IT TOO"
    static let unlinkedNote: String = "TX MODE AND STRENGTH APPLY ON THE RELAY (ANDROID OR ESP32)"
    static let interleaveHint: String = "Alternates wake/command slices — lighter, good in-park. WAKE=slice, COMMAND=total window."
    static let sustainedHint: String = "Sustained wake stream, then command stream — strongest wake. WAKE=wake length, COMMAND=command length."
    static let strengthHint: String = "Lower = shorter range, fewer nearby bands react · default MAX"
    static let filterHint: String = "Filter MagicBand/device noise out of the scan (default on); flip to see all raw."
    static let sep: String = " · "
}

// MARK: - Transmission, scan filter, about

extension VFDSettingsScreen {
    /// TRANSMISSION SETTINGS (folds; chevron down when folded, up when open): relay note, TX MODE,
    /// BROADCAST STRENGTH, WAKE SLICE / COMMAND BURST / STARLIGHT WAND.
    fileprivate static func transmission(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let ui: VFDUIState = ctx.uiState(for: "settings")
        let key: String = VFDSettingsCopy.transmissionCollapsedKey
        let collapsed: Bool = ui.storedBool(key, default: false)
        var y: Int = disclosureHeader(fb, L, c, top, w, "TRANSMISSION SETTINGS", collapsed, action: {
            let folded: Bool = ui.storedBool(key, default: false)
            ui.setStoredBool(key, !folded)
        })
        if collapsed {
            return y
        }
        let store: MagicStore = ctx.store
        var note: String = VFDSettingsCopy.unlinkedNote
        if relayTakesSettings(ctx) {
            note = ctx.vm.relayBackend == .esp32 ? VFDSettingsCopy.esp32LinkedNote : VFDSettingsCopy.linkedNote
        }
        y = VFDW.textBlock(fb, L, c, y, w, note, color: VFDInk.dim)

        let interleave: Bool = store.getTxInterleave()
        let mode: String = interleave ? "TX MODE: INTERLEAVE" : "TX MODE: SUSTAINED"
        y = VFDW.toggle(fb, L, c, y, w, mode, interleave, name: "toggle:TX MODE", labelColor: VFDInk.highlight,
                        action: {
                            let next: Bool = !ctx.store.getTxInterleave()
                            VFDSettingsScreen.setInterleave(ctx, next)
                        })
        let modeHint: String = interleave ? VFDSettingsCopy.interleaveHint : VFDSettingsCopy.sustainedHint
        y = hint(fb, c, y, w, modeHint)

        // KEEP BAND AWAKE (moved here from the Lab): the relay streams wake pings between sends.
        let awake: Bool = ctx.vm.keepAwakeActive
        // Never greyed out: with no relay linked the switch still takes the tap (the ESP32 gets the
        // command as soon as it links) and the line under it says what is missing.
        y = VFDW.toggle(fb, L, c, y, w, "KEEP BAND AWAKE", awake,
                        name: "toggle:KEEP BAND AWAKE", labelColor: awake ? VFDInk.highlight : VFDInk.dim,
                        action: {
                            ctx.vm.setKeepAwake(!ctx.vm.keepAwakeActive)
                        })
        if !ctx.vm.remoteLinkReady {
            let esp: Bool = ctx.vm.relayBackend == .esp32
            y = hint(fb, c, y, w, esp ? (awake ? "ESP32 NOT LINKED YET — KEEP-AWAKE STARTS WHEN IT LINKS" : "ESP32 NOT LINKED — TURN IT ON AND IT STARTS WHEN THE ESP32 LINKS")
                                       : "NO RELAY LINKED — KEEP-AWAKE RUNS ON THE RELAY, LINK ONE ON THE LINK TAB")
        }
        // What goes on air (PacketFilters): the same switches as the standard Settings screen.
        let defaults: UserDefaults = UserDefaults.standard
        let wakeAll: Bool = PacketFilters.wakeAllEnabled
        y = VFDW.toggle(fb, L, c, y, w, "WAKE ALL BANDS", wakeAll, name: "toggle:WAKE ALL BANDS",
                        labelColor: wakeAll ? VFDInk.highlight : VFDInk.dim, action: {
                            defaults.set(!PacketFilters.wakeAllEnabled, forKey: PacketFilters.wakeAllKey)
                        })
        let strip: Bool = PacketFilters.stripCC03Enabled
        y = VFDW.toggle(fb, L, c, y, w, "STRIP CC03", strip, name: "toggle:STRIP CC03",
                        labelColor: strip ? VFDInk.highlight : VFDInk.dim, action: {
                            defaults.set(!PacketFilters.stripCC03Enabled, forKey: PacketFilters.stripCC03Key)
                        })
        let refire: Bool = PacketFilters.refireEnabled
        y = VFDW.toggle(fb, L, c, y, w, "RE-FIRE EVERY SEND", refire, name: "toggle:RE-FIRE",
                        labelColor: refire ? VFDInk.highlight : VFDInk.dim, action: {
                            defaults.set(!PacketFilters.refireEnabled, forKey: PacketFilters.refireKey)
                        })

        let power: Int? = store.getTxPowerLevel()
        let names: [String] = VFDSettingsCopy.powerNames
        y = VFDW.options(fb, L, c, y, w, names, selected: power, label: "BROADCAST STRENGTH", columns: names.count,
                         onSelect: { (level: Int) -> Void in
                             VFDSettingsScreen.setTxPower(ctx, level)
                         })
        y = hint(fb, c, y, w, VFDSettingsCopy.strengthHint)

        let wakeHint: String = "Each wake/command slice in the 1:1 interleave · default \(TransmitTiming.defaultWakeupPreludeMs)ms"
        y = timingSlider(ctx, c, y, w, title: "WAKE SLICE MS", name: "slider:WAKE SLICE", key: "wakeSlice",
                         value: store.getWakeupPreambleMs(), low: TransmitTiming.minWakeupPreludeMs,
                         high: TransmitTiming.maxWakeupPreludeMs, step: 50, hint: wakeHint,
                         commit: { (ms: Int) -> Void in
                             VFDSettingsScreen.commitPreamble(ctx, ms)
                         })
        let burstHint: String = "Total wake+command interleave window · default \(TransmitTiming.commandBurstMs)ms · global"
        y = timingSlider(ctx, c, y, w, title: "COMMAND BURST MS", name: "slider:COMMAND BURST", key: "commandBurst",
                         value: store.getCommandBurstMs(), low: TransmitTiming.minCommandBurstMs,
                         high: TransmitTiming.maxCommandBurstMs, step: 50, hint: burstHint,
                         commit: { (ms: Int) -> Void in
                             VFDSettingsScreen.commitBurst(ctx, ms)
                         })
        // Android gives this slider 18 inner stops over 250…5000 ms, which is one stop per 250 ms.
        let starHint: String = "On-air time for starlight wand TX · no band wakeup · default \(TransmitTiming.starlightBurstMs)ms"
        y = timingSlider(ctx, c, y, w, title: "STARLIGHT WAND MS", name: "slider:STARLIGHT WAND", key: "starlight",
                         value: store.getStarlightBurstMs(), low: TransmitTiming.minStarlightBurstMs,
                         high: TransmitTiming.maxStarlightBurstMs, step: 250, hint: starHint,
                         commit: { (ms: Int) -> Void in
                             VFDSettingsScreen.commitStarlight(ctx, ms)
                         })
        return y
    }

    /// SCAN FILTER: SHOW-CTRL / ALL RAW + switch (the iPhone's own filter; a linked Android relay is
    /// told too), then the hint.
    fileprivate static func scanFilter(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        var y: Int = VFDW.section(fb, L, c, top, w, "SCAN FILTER")
        let on: Bool = ctx.scan.showControlOnly
        let text: String = on ? "SHOW-CTRL" : "ALL RAW"
        y = VFDW.toggle(fb, L, c, y, w, text, on, name: "toggle:SCAN FILTER",
                        labelColor: on ? VFDInk.highlight : VFDInk.dim, action: {
                            let next: Bool = !ctx.scan.showControlOnly
                            ctx.scan.showControlOnly = next
                            VFDSettingsScreen.scanFilterChanged(ctx, next)
                        })
        return hint(fb, c, y, w, VFDSettingsCopy.filterHint)
    }

    /// The rainbow wheel on five LEDs: what the BAND PREVIEW section plays while it is adjusted.
    private static let previewHex: String = BandComposer.compose(
        layout: .five, colours: [0x15, 0x12, 0x19, 0x16, 0x04], motion: .builtIn(0xB0), buzz: 0,
        timing: BandComposer.Timing(startDelay: 0, hold: 0, speed: 1, fade: 0, repeats: 15), reach: .plain, channel: 0)

    /// BAND PREVIEW: how the band's face is drawn everywhere - the style, its amounts, the
    /// silhouette on the face and how see-through it is - with the rainbow wheel playing on a loop.
    fileprivate static func bandPreview(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        var y: Int = VFDW.section(fb, L, c, top, w, "BAND PREVIEW")
        let style: BandFaceStyle = VFDBandFace.style
        let n: Int = BandFaceRender.size
        // The live face, centred, on a loop.
        let fx: Int = c + (w - n) / 2
        let leds: [VFDRGB?] = VFDColors.bandLEDs(hex: previewHex, time: ctx.time)
        fb.box(fx - 2, y, n + 4, n + 4, VFDInk.dim)
        if !VFDBandFace.draw(fb, fx, y + 2, leds, style) {
            let spots: [(c: Int, r: Int)] = [(1, 1), (2, 0), (2, 2), (0, 2), (0, 0)]
            let at: [Int] = [8, 22, 36]
            var z: Int = 0
            for spot in spots {
                if z < leds.count, let rgb = leds[z] {
                    VFDW.led(fb, fx + at[spot.c], y + 2 + at[spot.r], 0, size: 11, fill: rgb)
                } else {
                    VFDW.led(fb, fx + at[spot.c], y + 2 + at[spot.r], nil, size: 11)
                }
                z += 1
            }
        }
        fb.wantsAnimation = true
        y += n + 4 + VFDW.gap
        func change(_ edit: (inout BandFaceStyle) -> Void) {
            var next: BandFaceStyle = VFDBandFace.style
            edit(&next)
            VFDBandFace.set(next)
        }
        func step(_ v: Double, _ by: Double) -> Double { return min(1, max(0, v + by)) }
        func pct(_ v: Double) -> String { return "\(Int((v * 100).rounded())) %" }
        VFDW.menuButton(fb, L, c, y, "STYLE: " + style.kind.label, name: "menu:FACESTYLE", action: {
            var items: [VFDMenuItem] = []
            var current: Int? = nil
            for k in BandFaceStyle.Kind.allCases {
                if k == style.kind { current = items.count }
                items.append(VFDMenuItem(VFDW.upper(k.label) + (k == style.kind ? " ✓" : ""), action: {
                    change { (s: inout BandFaceStyle) -> Void in s.kind = k }
                }))
            }
            ctx.menu(title: "BAND PREVIEW STYLE", items: items, selected: current)
        })
        y += VFDW.ctrlH + VFDW.gap
        if style.kind == .dots {
            return hint(fb, c, y, w, "FIVE DOTS: EACH LED AS A DISC. PICK ANOTHER STYLE TO SEE THE LIGHT SPREAD THROUGH THE PUCK.")
        }
        y = VFDW.slider(fb, L, c, y, w, "SPREAD", pct(style.spread), style.spread, name: "slider:FACE SPREAD",
                        onDec: { change { (s: inout BandFaceStyle) -> Void in s.spread = step(s.spread, -0.05) } },
                        onInc: { change { (s: inout BandFaceStyle) -> Void in s.spread = step(s.spread, 0.05) } },
                        onSet: { (v: Double) -> Void in change { (s: inout BandFaceStyle) -> Void in s.spread = v } })
        y = VFDW.slider(fb, L, c, y, w, "BRIGHTNESS", pct(style.gain), style.gain, name: "slider:FACE GAIN",
                        onDec: { change { (s: inout BandFaceStyle) -> Void in s.gain = step(s.gain, -0.05) } },
                        onInc: { change { (s: inout BandFaceStyle) -> Void in s.gain = step(s.gain, 0.05) } },
                        onSet: { (v: Double) -> Void in change { (s: inout BandFaceStyle) -> Void in s.gain = v } })
        if style.kind == .ring || style.kind == .puck {
            y = VFDW.slider(fb, L, c, y, w, "RING WIDTH", pct(style.ring), style.ring, name: "slider:FACE RING",
                            onDec: { change { (s: inout BandFaceStyle) -> Void in s.ring = step(s.ring, -0.05) } },
                            onInc: { change { (s: inout BandFaceStyle) -> Void in s.ring = step(s.ring, 0.05) } },
                            onSet: { (v: Double) -> Void in change { (s: inout BandFaceStyle) -> Void in s.ring = v } })
        }
        if style.kind == .puck {
            y = VFDW.slider(fb, L, c, y, w, "CENTRE BACKLIGHT", pct(style.backlight), style.backlight, name: "slider:FACE BACKLIGHT",
                            onDec: { change { (s: inout BandFaceStyle) -> Void in s.backlight = step(s.backlight, -0.05) } },
                            onInc: { change { (s: inout BandFaceStyle) -> Void in s.backlight = step(s.backlight, 0.05) } },
                            onSet: { (v: Double) -> Void in change { (s: inout BandFaceStyle) -> Void in s.backlight = v } })
        }
        let hasMine: Bool = style.customMask.count == n * n
        VFDW.menuButton(fb, L, c, y, "SILHOUETTE: " + style.silhouette.label, name: "menu:FACESIL", action: {
            var items: [VFDMenuItem] = []
            items.append(VFDMenuItem("NONE", action: { change { (s: inout BandFaceStyle) -> Void in s.silhouette = .none } }))
            items.append(VFDMenuItem("THREE CIRCLES", action: { change { (s: inout BandFaceStyle) -> Void in s.silhouette = .classic } }))
            items.append(VFDMenuItem("THREE RINGS", action: { change { (s: inout BandFaceStyle) -> Void in s.silhouette = .rings } }))
            if hasMine {
                items.append(VFDMenuItem("MY IMAGE", action: { change { (s: inout BandFaceStyle) -> Void in s.silhouette = .custom } }))
            }
            items.append(VFDMenuItem(hasMine ? "CHOOSE ANOTHER IMAGE…" : "CHOOSE MY IMAGE…", action: {
                VFDSettingsScreen.pickSilhouette(ctx)
            }))
            ctx.menu(title: "SILHOUETTE", items: items, selected: nil)
        })
        y += VFDW.ctrlH + VFDW.gap
        if style.silhouette != .none {
            y = VFDW.slider(fb, L, c, y, w, style.kind == .puck ? "FACE OPACITY" : (style.stencil ? "LAYER OPACITY" : "SILHOUETTE STRENGTH"), pct(style.silhouetteOpacity), style.silhouetteOpacity,
                            name: "slider:FACE SIL OPACITY",
                            onDec: { change { (s: inout BandFaceStyle) -> Void in s.silhouetteOpacity = step(s.silhouetteOpacity, -0.05) } },
                            onInc: { change { (s: inout BandFaceStyle) -> Void in s.silhouetteOpacity = step(s.silhouetteOpacity, 0.05) } },
                            onSet: { (v: Double) -> Void in change { (s: inout BandFaceStyle) -> Void in s.silhouetteOpacity = v } })
            y = VFDW.slider(fb, L, c, y, w, "SILHOUETTE SIZE", pct(style.silhouetteSize), style.silhouetteSize,
                            name: "slider:FACE SIL SIZE",
                            onDec: { change { (s: inout BandFaceStyle) -> Void in s.silhouetteSize = step(s.silhouetteSize, -0.05) } },
                            onInc: { change { (s: inout BandFaceStyle) -> Void in s.silhouetteSize = step(s.silhouetteSize, 0.05) } },
                            onSet: { (v: Double) -> Void in change { (s: inout BandFaceStyle) -> Void in s.silhouetteSize = v } })
        }
        if style.silhouette != .none {
            if style.kind == .puck {
                if style.silhouette == .custom {
                    y = VFDW.slider(fb, L, c, y, w, "ARTWORK TINT", pct(style.tint), style.tint, name: "slider:FACE TINT",
                                    onDec: { change { (s: inout BandFaceStyle) -> Void in s.tint = step(s.tint, -0.05) } },
                                    onInc: { change { (s: inout BandFaceStyle) -> Void in s.tint = step(s.tint, 0.05) } },
                                    onSet: { (v: Double) -> Void in change { (s: inout BandFaceStyle) -> Void in s.tint = v } })
                }
            } else {
                // STENCIL: a layer over the LEDs with the shape cut into it.
                y = VFDW.toggle(fb, L, c, y, w, "STENCIL (CARVING)", style.stencil, name: "toggle:FACE STENCIL",
                                labelColor: style.stencil ? VFDInk.highlight : VFDInk.dim, action: {
                                    change { (s: inout BandFaceStyle) -> Void in s.stencil = !s.stencil }
                                })
            }
            y = VFDW.toggle(fb, L, c, y, w, "INVERT (SWAP CUT AND SOLID)", style.invert, name: "toggle:FACE INVERT",
                            labelColor: style.invert ? VFDInk.highlight : VFDInk.dim, action: {
                                change { (s: inout BandFaceStyle) -> Void in s.invert = !s.invert }
                            })
            y = VFDW.slider(fb, L, c, y, w, "STENCIL EDGE", style.hardness <= 0 ? "SOFT" : pct(style.hardness), style.hardness,
                            name: "slider:FACE HARDNESS",
                            onDec: { change { (s: inout BandFaceStyle) -> Void in s.hardness = step(s.hardness, -0.05) } },
                            onInc: { change { (s: inout BandFaceStyle) -> Void in s.hardness = step(s.hardness, 0.05) } },
                            onSet: { (v: Double) -> Void in change { (s: inout BandFaceStyle) -> Void in s.hardness = v } })
            if style.hardness > 0 {
                y = VFDW.slider(fb, L, c, y, w, "STENCIL CUT", pct(style.cut), style.cut, name: "slider:FACE CUT",
                                onDec: { change { (s: inout BandFaceStyle) -> Void in s.cut = step(s.cut, -0.05) } },
                                onInc: { change { (s: inout BandFaceStyle) -> Void in s.cut = step(s.cut, 0.05) } },
                                onSet: { (v: Double) -> Void in change { (s: inout BandFaceStyle) -> Void in s.cut = v } })
            }
        }
        return hint(fb, c, y, w, style.kind == .puck
            ? "PUCK: THE CORNER LEDS LIGHT THE RING; THE FACE IS BLACK EXCEPT WHERE THE ARTWORK LETS THE BACKLIGHT THROUGH. ANY PICTURE WORKS: ITS BRIGHT PARTS GLOW (INVERT SWAPS THAT), ITS COLOURS TINT THE LIGHT. FACE OPACITY 100 % = ONLY THE ARTWORK GLOWS. STENCIL EDGE AND CUT TURN A PHOTO INTO CLEAN SHAPES."
            : "STENCIL OFF: THE SHAPE IS AN EMBLEM LIT BY THE CENTRE LED. STENCIL ON: A LAYER OVER THE LEDS WITH THE SHAPE CUT INTO IT - THE LEDS SHOW THROUGH THE CUT AND LAYER OPACITY SETS HOW MUCH THE REST LETS THROUGH. INVERT SWAPS CUT AND LAYER. STENCIL EDGE MAKES A SOFT PICTURE A HARD STENCIL; CUT MOVES THE LINE.")
    }

    /// The photo picker for the user's own silhouette, in a sheet.
    fileprivate static func pickSilhouette(_ ctx: VFDContext) {
        ctx.sheet(id: "vfd.silhouette") {
            VFDSilhouettePicker(onDone: { (picked: [UInt8]?) -> Void in
                let cells: Int = BandFaceRender.size * BandFaceRender.size
                // The picker hands back the mask followed by the picture's colours.
                if let all = picked, all.count == cells * 4 {
                    var next: BandFaceStyle = VFDBandFace.style
                    next.customMask = Array(all[0..<cells])
                    next.customRGB = Array(all[cells...])
                    next.silhouette = .custom
                    VFDBandFace.set(next)
                }
                ctx.dismissSheet()
            })
        }
    }

    /// BACKGROUND: the KEEP RUNNING switch, its state line (ALARM while it needs Location) and the
    /// note (SettingsBackgroundSection).
    fileprivate static func background(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let vm: AppViewModel = ctx.vm
        var y: Int = VFDW.section(fb, L, c, top, w, "BACKGROUND")
        let on: Bool = vm.keepRunningInBackground
        y = VFDW.toggle(fb, L, c, y, w, "KEEP RUNNING", on, name: "toggle:KEEP RUNNING",
                        labelColor: on ? VFDInk.highlight : VFDInk.dim, action: {
                            ctx.vm.setKeepRunningInBackground(!ctx.vm.keepRunningInBackground)
                        })
        let state: AppViewModel.BackgroundKeepAlive = vm.backgroundKeepAlive
        let stateColor: UInt8 = state == .needsLocation ? VFDInk.alarm : VFDInk.dim
        y = VFDW.textBlock(fb, L, c, y, w, state.text, color: stateColor)
        return VFDW.textBlock(fb, L, c, y, w, AppViewModel.backgroundKeepAliveNote, color: VFDInk.dim)
    }

    /// BOARD FIRMWARE (SettingsFirmwareSection): BOARD and AVAILABLE key / value lines (BOARD in
    /// ALARM for firmware without Bluetooth updates), the last web check and [CHECK WEB], the
    /// instruction (highlight while the board's button is awaited), the LED progress meter with
    /// percent and KB/s, the result (ALARM on an error), then [UPDATE …] (primary; the same or an
    /// older version asks first) or, while an update runs, [CANCEL] (alarm).
    fileprivate static func firmware(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let s: FirmwareUpdater.Summary = ctx.vm.firmware.summary(linked: ctx.vm.esp32Linked)
        var y: Int = VFDW.section(fb, L, c, top, w, "BOARD FIRMWARE")
        y = VFDW.kv(fb, L, c, y, w, "BOARD", VFDW.upper(s.boardText),
                    color: s.boardAlarm ? VFDInk.alarm : VFDInk.highlight)
        for item in s.available {
            y = VFDW.kv(fb, L, c, y, w, item.key, VFDW.upper(item.value))
        }
        if !s.webText.isEmpty {
            y = VFDW.textBlock(fb, L, c, y + 1, w, s.webText, color: VFDInk.dim)
        }
        let webLabel: String = s.checkingWeb ? "CHECKING…" : "CHECK WEB"
        y = VFDW.button(fb, L, c, y + 2, nil, webLabel, enabled: !s.checkingWeb && !s.busy,
                        name: "button:CHECK WEB", action: {
                            ctx.vm.firmware.catalog.checkWeb()
                        })
        if !s.instruction.isEmpty {
            y = VFDW.textBlock(fb, L, c, y + 2, w, s.instruction,
                               color: s.instructionIsPrompt ? VFDInk.highlight : VFDInk.dim)
        }
        if s.showsProgress {
            y = VFDW.meter(fb, L, c, y, w, "PROGRESS", VFDW.upper(s.progressText), s.progress)
        }
        if !s.resultText.isEmpty {
            y = VFDW.textBlock(fb, L, c, y + 1, w, s.resultText,
                               color: s.resultIsError ? VFDInk.alarm : VFDInk.highlight)
        }
        if s.canCancel {
            return VFDW.button(fb, L, c, y + 4, nil, "CANCEL", alarm: true, action: {
                ctx.vm.firmware.cancel()
            })
        }
        let confirm: String? = s.confirmMessage
        return VFDW.button(fb, L, c, y + 4, nil, s.actionTitle, primary: true, enabled: s.actionEnabled,
                           name: "button:FIRMWARE UPDATE", action: {
                               VFDSettingsScreen.startFirmwareUpdate(ctx, confirm: confirm)
                           })
    }

    /// MAGICBAND+ DIRECT PAIR (SettingsMagicBandSection): pair/connect over BLE GATT (0xFE03)
    /// to unlock and set any default color palette or custom LED sequence.
    fileprivate static func magicBand(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let band: MagicBandDirectClient = MagicBandDirectClient.shared
        var y: Int = VFDW.section(fb, L, c, top, w, "MAGICBAND+ DIRECT PAIR")
        y = VFDW.textBlock(fb, L, c, y, w,
                           "PAIR DIRECTLY WITH YOUR MAGICBAND+ OVER BLUETOOTH (0XFE03) TO UNLOCK AND SET ANY DEFAULT COLOR PALETTE OR SEQUENCE.",
                           color: VFDInk.dim)
        y = VFDW.kv(fb, L, c, y + 1, w, "STATUS", band.phase.label,
                    color: band.isReady ? VFDInk.highlight : VFDInk.text)
        let label: String = band.connectedName.isEmpty ? band.pairedName : band.connectedName
        if !label.isEmpty {
            y = VFDW.kv(fb, L, c, y, w, "BAND", VFDW.upper(label), color: VFDInk.text)
        }
        let btnTitle: String = band.isReady ? "MANAGE PAIRED BAND" : "PAIR / SETUP BAND"
        return VFDW.button(fb, L, c, y + 2, nil, btnTitle, primary: true,
                           name: "button:MAGICBAND PAIR", action: {
                               ctx.sheet(id: "magicband.pair") {
                                   MagicBandPairingSheet()
                               }
                           })
    }

    /// LED STRIP (SettingsStripSection): whether app sends go to the strip, and [STRIP SETTINGS],
    /// which opens the strip's settings page (link, SEND MY PATTERNS HERE, LEDs, pins, button).
    fileprivate static func ledStrip(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let strip: StripSettingsClient = StripSettingsClient.shared
        var y: Int = VFDW.section(fb, L, c, top, w, "LED STRIP")
        y = VFDW.textBlock(fb, L, c, y, w,
                           "AN ESP32-S3 PLAYING BAND EFFECTS ON AN LED STRIP: SEND PATTERNS TO IT, LEDS, PINS, BRIGHTNESS, BUTTON.",
                           color: VFDInk.dim)
        let state: String
        if !strip.direct {
            state = "OFF"
        } else if strip.directReady {
            state = "ON, LINKED"
        } else {
            state = "ON, LOOKING"
        }
        y = VFDW.kv(fb, L, c, y + 1, w, "SEND PATTERNS HERE", state,
                    color: strip.directReady ? VFDInk.highlight : VFDInk.text)
        return VFDW.button(fb, L, c, y + 2, nil, "STRIP SETTINGS", primary: true,
                           name: "button:STRIP SETTINGS", action: {
                               ctx.sheet(id: "strip.settings") {
                                   StripSettingsView()
                               }
                           })
    }

    /// UPDATE: the same or an older version than the board runs asks first.
    fileprivate static func startFirmwareUpdate(_ ctx: VFDContext, confirm: String?) {
        guard let message = confirm else {
            ctx.vm.firmware.startUpdate()
            return
        }
        ctx.confirm(title: "Install firmware?", message: message, confirmLabel: "INSTALL", action: {
            ctx.vm.firmware.startUpdate()
        })
    }

    /// BOARD POWER (SettingsBoardPowerSection), only while the ESP32 is the backend: BATTERY (ALARM
    /// while the board warns of a low battery), LOW CUTOFF [OFF] [3.20V] [3.30V] [3.40V] with its
    /// caption (only when the board reports its cutoff; dim and ignoring taps while not linked),
    /// RADIO SLEEP [ON] [OFF] with its note (only when the board reports the setting; the chip that
    /// is not current asks first; highlight when the board turned it off itself), the state note
    /// (highlight when the board was powered off from here) and [POWER OFF] (alarm, asks first;
    /// linked, firmware 1.5+).
    /// HUB SYNC (SettingsHubSyncSection): LINKS, RECORDS, LAST SYNC and what it does.
    fileprivate static func hubSync(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let s: HubSyncStatus = ctx.vm.hubSync
        var y: Int = VFDW.section(fb, L, c, top, w, HubSyncStatus.title)
        y = VFDW.kv(fb, L, c, y, w, "LINKS", VFDW.upper(s.summary), color: VFDInk.highlight)
        y = VFDW.kv(fb, L, c, y, w, "RECORDS", "\(s.records)", color: VFDInk.highlight)
        y = VFDW.kv(fb, L, c, y, w, "LAST SYNC", s.lastSyncText, color: VFDInk.highlight)
        y = hint(fb, c, y, w, HubSyncStatus.caption)
        return y
    }

    fileprivate static func boardPower(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        if ctx.vm.relayBackend != .esp32 {
            return top
        }
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let p: Esp32PowerSummary = ctx.vm.esp32PowerSummary
        var y: Int = VFDW.section(fb, L, c, top, w, "BOARD POWER")
        if let battery = p.batteryText {
            y = VFDW.kv(fb, L, c, y, w, "BATTERY", VFDW.upper(battery),
                        color: p.batteryLow ? VFDInk.alarm : VFDInk.highlight)
        }
        if let mv = p.cutoffMv {
            let labels: [String] = Esp32PowerCopy.cutoffLabels
            y = VFDW.options(fb, L, c, y, w, labels, selected: Esp32PowerCopy.cutoffIndex(mv), label: "LOW CUTOFF",
                             enabled: p.cutoffEnabled, columns: labels.count,
                             onSelect: { (index: Int) -> Void in
                                 let options: [Int] = Esp32PowerCopy.cutoffOptionsMv
                                 if index >= 0 && index < options.count {
                                     ctx.vm.setEsp32LowCutoff(options[index])
                                 }
                             })
            y = hint(fb, c, y, w, Esp32PowerCopy.cutoffCaption)
        }
        if let setting = p.radioSleep {
            let labels: [String] = Esp32PowerCopy.radioSleepLabels
            let current: Int = Esp32PowerCopy.radioSleepIndex(setting)
            y = VFDW.options(fb, L, c, y, w, labels, selected: current, label: Esp32PowerCopy.radioSleepTitle,
                             enabled: p.radioSleepEnabled, columns: labels.count,
                             onSelect: { (index: Int) -> Void in
                                 if index != current {
                                     VFDSettingsScreen.confirmRadioSleep(ctx, Esp32PowerCopy.radioSleepEnabled(index: index))
                                 }
                             })
            if !p.radioSleepNote.isEmpty {
                y = VFDW.textBlock(fb, L, c, y + 1, w, p.radioSleepNote,
                                   color: p.radioSleepNoteIsWarning ? VFDInk.highlight : VFDInk.dim)
            }
        }
        if let on = p.hubScan {
            let labels: [String] = Esp32PowerCopy.hubScanLabels
            let current: Int = Esp32PowerCopy.hubScanIndex(on)
            y = VFDW.options(fb, L, c, y, w, labels, selected: current, label: Esp32PowerCopy.hubScanTitle,
                             enabled: p.hubScanEnabled, columns: labels.count,
                             onSelect: { (index: Int) -> Void in
                                 if index != current {
                                     ctx.vm.setEsp32HubScan(Esp32PowerCopy.hubScanEnabled(index: index))
                                 }
                             })
            if !p.hubScanNote.isEmpty {
                y = VFDW.textBlock(fb, L, c, y + 1, w, p.hubScanNote, color: VFDInk.dim)
            }
        }
        if !p.note.isEmpty {
            y = VFDW.textBlock(fb, L, c, y + 1, w, p.note, color: p.noteIsWarning ? VFDInk.highlight : VFDInk.dim)
        }
        if !p.canPowerOff {
            return y
        }
        return VFDW.button(fb, L, c, y + 4, nil, Esp32PowerCopy.powerOffLabel, name: "button:POWER OFF", alarm: true,
                           action: {
                               ctx.confirm(title: Esp32PowerCopy.powerOffTitle, message: Esp32PowerCopy.powerOffMessage,
                                           confirmLabel: Esp32PowerCopy.powerOffLabel, destructive: true, action: {
                                               ctx.vm.powerOffEsp32()
                                           })
                           })
    }

    /// RADIO SLEEP: the chip that is not current asks first, as the board restarts to apply it.
    fileprivate static func confirmRadioSleep(_ ctx: VFDContext, _ enabled: Bool) {
        ctx.confirm(title: Esp32PowerCopy.radioSleepConfirmTitle(enabled), message: Esp32PowerCopy.radioSleepMessage,
                    confirmLabel: Esp32PowerCopy.radioSleepConfirmLabel(enabled), action: {
                        ctx.vm.setEsp32RadioSleep(enabled)
                    })
    }

    /// ABOUT: MAGICMAKER v<version> (<build>).
    fileprivate static func about(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let y: Int = VFDW.section(fb, L, c, top, w, "ABOUT")
        fb.textFit(c, y, "MAGICMAKER " + appVersionText(), w, .small, VFDInk.dim)
        return y + VFDW.line
    }

    /// "v1.3.0 (13)" from the bundle's short version and build number (settingsAppVersionText).
    fileprivate static func appVersionText() -> String {
        let info: [String: Any] = Bundle.main.infoDictionary ?? [:]
        let short: String = (info["CFBundleShortVersionString"] as? String) ?? "?"
        let build: String = (info["CFBundleVersion"] as? String) ?? "?"
        return "v\(short) (\(build))"
    }

    // MARK: drawing pieces

    /// TRANSMISSION SETTINGS: section() geometry with the iOS up / down chevron (up when open);
    /// the whole line is the fold tap.
    fileprivate static func disclosureHeader(_ fb: VFDFrameBuffer, _ L: VFDLayout, _ c: Int, _ top: Int, _ w: Int,
                                             _ title: String, _ collapsed: Bool,
                                             action: @escaping () -> Void) -> Int {
        var r: Int = top
        if r > L.contentTop {
            r += VFDW.sectionGap - VFDW.gap
        }
        if collapsed {
            VFDW.chevron(fb, c, r, false, VFDInk.dim)
        } else {
            VFDW.chevronUp(fb, c, r, VFDInk.dim)
        }
        let upperTitle: String = VFDW.upper(title)
        fb.textFit(c + 11, r, upperTitle, w - 11, .small, VFDInk.highlight)
        fb.hline(c, r + 9, w, VFDInk.dim)
        VFDW.tap(fb, c, r - 3, w, 14, "section:" + upperTitle, action: action)
        return r + VFDW.sectionH + VFDW.gap
    }

    /// A dim wrapped hint under a control (as given), 1 row lower: lines every `line` rows, then
    /// gap. Returns the next free row.
    fileprivate static func hint(_ fb: VFDFrameBuffer, _ c: Int, _ y: Int, _ w: Int, _ s: String) -> Int {
        let lines: [String] = wrapHint(s, w)
        if lines.isEmpty { return y }
        var i: Int = 0
        for ln in lines {
            fb.text(c, y + 1 + i * VFDW.line, ln, .small, VFDInk.dim)
            i += 1
        }
        return y + 1 + lines.count * VFDW.line + VFDW.gap
    }

    /// Word-wrap a hint whose clauses are joined by " · ": a clause that does not fit on the
    /// current line but fits a line of its own starts the next line; a longer clause is
    /// word-wrapped from where the line is. No line starts or ends with "·"; over-long words are
    /// hard-broken (settings.py wrap_hint).
    fileprivate static func wrapHint(_ s: String, _ maxCols: Int) -> [String] {
        let n: Int = VFDText.maxChars(maxCols)
        if n <= 0 { return [] }
        let sep: String = VFDSettingsCopy.sep
        let sepLen: Int = VFDText.length(sep)
        var lines: [String] = []
        var cur: String = ""
        for clause in s.components(separatedBy: sep) {
            let words: [String] = clause.components(separatedBy: " ").filter { (word: String) -> Bool in
                !word.isEmpty
            }
            if words.isEmpty { continue }
            let text: String = words.joined(separator: " ")
            let curLen: Int = VFDText.length(cur)
            let textLen: Int = VFDText.length(text)
            if !cur.isEmpty && curLen + sepLen + textLen <= n {
                cur += sep + text
                continue
            }
            if !cur.isEmpty && textLen <= n {
                lines.append(cur)
                cur = text
                continue
            }
            var first: Bool = true
            for original in words {
                let joint: String = first ? sep : " "
                var word: [Unicode.Scalar] = VFDText.scalars(original)
                let need: Int = VFDText.length(cur) + VFDText.length(joint) + word.count
                if !cur.isEmpty && need <= n {
                    cur += joint + original
                } else {
                    if !cur.isEmpty {
                        lines.append(cur)
                    }
                    while word.count > n {
                        lines.append(VFDText.string(Array(word[0..<n])))
                        word = Array(word[n...])
                    }
                    cur = VFDText.string(word)
                }
                first = false
            }
        }
        if !cur.isEmpty {
            lines.append(cur)
        }
        return lines
    }

    /// SettingSlider: the title (unit in it) and the value on the label row, [-] LED bar [+], the
    /// wrapped hint. [-] / [+] commit one step; dragging the bar shows the value under the finger
    /// and commits it on release (a tap on the bar commits there).
    fileprivate static func timingSlider(_ ctx: VFDContext, _ c: Int, _ top: Int, _ w: Int, title: String,
                                         name: String, key: String, value: Int, low: Int, high: Int, step: Int,
                                         hint hintText: String, commit: @escaping (Int) -> Void) -> Int {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let ui: VFDUIState = ctx.uiState(for: "settings")
        let dragKey: String = key + ".dragging"
        let draftKey: String = key + ".draft"
        let lo: Double = Double(low)
        let hi: Double = Double(high)
        let stepD: Double = Double(step)
        let current: Double = Double(value)
        let dragging: Bool = ui.bool(dragKey)
        let raw: Double = dragging ? ui.double(draftKey, default: current) : current
        let shown: Double = snap(raw, lo, hi, stepD)
        let span: Double = hi - lo
        let frac: Double = span > 0 ? (shown - lo) / span : 0
        let valueText: String = String(Int(shown.rounded()))
        let y: Int = VFDW.slider(fb, L, c, top, w, title, valueText, frac, name: name, canDec: current > lo,
                                 canInc: current < hi,
                                 onDec: {
                                     ui.setBool(dragKey, false)
                                     let next: Double = VFDSettingsScreen.snap(current - stepD, lo, hi, stepD)
                                     commit(VFDSettingsScreen.milliseconds(next))
                                 },
                                 onInc: {
                                     ui.setBool(dragKey, false)
                                     let next: Double = VFDSettingsScreen.snap(current + stepD, lo, hi, stepD)
                                     commit(VFDSettingsScreen.milliseconds(next))
                                 })
        // The bar's drag, over the slider's own bar hit.
        let barRow: Int = VFDW.groupTop(L, top) + VFDW.labelH
        let bx: Int = c + VFDW.stepW + 4
        let bw: Int = w - 2 * (VFDW.stepW + 4)
        VFDW.tap(fb, bx - 2, barRow, bw + 4, VFDW.ctrlH, name + ":bar",
                 drag: { (fraction: Double, ended: Bool) -> Void in
                     let width: Double = Double(bw + 4)
                     let barW: Double = Double(max(1, bw))
                     let pos: Double = (fraction * width - 2.0) / barW
                     let f: Double = min(max(pos, 0.0), 1.0)
                     let ms: Double = lo + f * span
                     if ended {
                         ui.setBool(dragKey, false)
                         let next: Double = VFDSettingsScreen.snap(ms, lo, hi, stepD)
                         commit(VFDSettingsScreen.milliseconds(next))
                     } else {
                         ui.setDouble(draftKey, ms)
                         ui.setBool(dragKey, true)
                     }
                 })
        return hint(fb, c, y, w, hintText)
    }

    /// SettingSlider.snap: the nearest multiple of step (halves up), kept inside the range.
    fileprivate static func snap(_ v: Double, _ low: Double, _ high: Double, _ step: Double) -> Double {
        if !v.isFinite { return low }
        if step <= 0 { return min(max(v, low), high) }
        let steps: Double = (v / step + 0.5).rounded(.down)
        return min(max(steps * step, low), high)
    }

    /// settingsMilliseconds: whole milliseconds.
    fileprivate static func milliseconds(_ value: Double) -> Int {
        if !value.isFinite { return 0 }
        let bounded: Double = min(max(value, -1_000_000), 1_000_000)
        return Int(bounded)
    }

    // MARK: actions (SettingsScreen)

    /// A relay is linked and takes commands: an Android relay (BLE or WiFi) or the ESP32, which
    /// keeps these settings in its RAM (the iPhone gives them again on every link).
    fileprivate static func relayTakesSettings(_ ctx: VFDContext) -> Bool {
        return ctx.vm.remoteLinkReady
    }

    /// An Android relay (BLE or WiFi) took the change. Otherwise it is noted for the Android
    /// relay's next link, as it was before the ESP32 took settings too.
    fileprivate static func androidRelayLinked(_ ctx: VFDContext) -> Bool {
        return ctx.vm.relayBackend != .esp32 && ctx.vm.remoteLinkReady
    }

    fileprivate static func setInterleave(_ ctx: VFDContext, _ on: Bool) {
        ctx.store.saveTxInterleave(on)
        if relayTakesSettings(ctx) {
            ctx.vm.sendRelaySetting("set_tx_interleave", ["enabled": on])
        }
        if !androidRelayLinked(ctx) {
            ctx.vm.noteRelaySettingPending("tx_interleave")
        }
    }

    fileprivate static func setTxPower(_ ctx: VFDContext, _ level: Int) {
        ctx.store.saveTxPowerLevel(level)
        if relayTakesSettings(ctx) {
            ctx.vm.sendRelaySetting("set_tx_power", ["level": level])
        }
        if !androidRelayLinked(ctx) {
            ctx.vm.noteRelaySettingPending("tx_power")
        }
    }

    fileprivate static func commitPreamble(_ ctx: VFDContext, _ ms: Int) {
        ctx.store.saveWakeupPreambleMs(ms)
        if relayTakesSettings(ctx) {
            ctx.vm.setAndroidWakeupPreamble(ms)
        }
        if !androidRelayLinked(ctx) {
            ctx.vm.noteRelaySettingPending("wakeup_preamble")
        }
    }

    fileprivate static func commitBurst(_ ctx: VFDContext, _ ms: Int) {
        ctx.store.saveCommandBurstMs(ms)
        if relayTakesSettings(ctx) {
            ctx.vm.setAndroidCommandBurst(ms)
        }
        if !androidRelayLinked(ctx) {
            ctx.vm.noteRelaySettingPending("command_burst")
        }
    }

    fileprivate static func commitStarlight(_ ctx: VFDContext, _ ms: Int) {
        ctx.store.saveStarlightBurstMs(ms)
        if relayTakesSettings(ctx) {
            ctx.vm.setAndroidStarlightBurst(ms)
        }
        if !androidRelayLinked(ctx) {
            ctx.vm.noteRelaySettingPending("starlight_burst")
        }
    }

    /// The ESP32 does not scan, so only an Android relay is told.
    fileprivate static func scanFilterChanged(_ ctx: VFDContext, _ on: Bool) {
        if androidRelayLinked(ctx) {
            ctx.vm.sendRelaySetting("set_show_control_only", ["enabled": on])
        } else {
            ctx.vm.noteRelaySettingPending("show_control_only")
        }
    }
}


/// Pick a picture from Photos and turn it into the band preview's silhouette mask.
private struct VFDSilhouettePicker: View {
    let onDone: ([UInt8]?) -> Void
    @State private var item: PhotosPickerItem? = nil
    @State private var failed: Bool = false

    var body: some View {
        VStack(spacing: 16) {
            Text("MY SILHOUETTE").font(MMTheme.techHeader()).foregroundStyle(MMTheme.cyan)
            Text("Pick any picture. Its bright parts let the light through and its colours tint it; a picture with a clear background keeps its shape. INVERT, STENCIL EDGE and CUT in Settings tidy it up.")
                .font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.textDim).multilineTextAlignment(.center)
            PhotosPicker(selection: $item, matching: .images) {
                Text("CHOOSE A PICTURE").font(MMTheme.techLabel()).foregroundStyle(MMTheme.cyan)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(MMTheme.cyan, lineWidth: 1))
            }
            if failed {
                Text("THAT PICTURE COULD NOT BE READ").font(MMTheme.techLabel(10)).foregroundStyle(.red)
            }
            Button("CANCEL") { onDone(nil) }.font(MMTheme.techLabel()).foregroundStyle(MMTheme.textDim)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MMTheme.navy)
        .onChange(of: item) { _, picked in
            guard let picked else { return }
            Task {
                let data: Data? = try? await picked.loadTransferable(type: Data.self)
                let mask: [UInt8]? = data.flatMap { VFDSilhouettePicker.mask(from: $0) }
                await MainActor.run {
                    if let mask { onDone(mask) } else { failed = true }
                }
            }
        }
    }

    /// The picture as a silhouette mask: drawn small, then its darkness or opacity read per cell.
    static func mask(from data: Data) -> [UInt8]? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let side: Int = 110
        // Draw it upright first: a photo's pixels are often stored turned, with a note saying so.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let fit: CGFloat = CGFloat(side) / max(image.size.width, image.size.height)
        let fw: CGFloat = image.size.width * fit, fh: CGFloat = image.size.height * fit
        let upright: UIImage = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: (CGFloat(side) - fw) / 2, y: (CGFloat(side) - fh) / 2, width: fw, height: fh))
        }
        guard let cg = upright.cgImage else { return nil }
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let ok: Bool = rgba.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            let iw: CGFloat = CGFloat(cg.width), ih: CGFloat = CGFloat(cg.height)
            let scale: CGFloat = CGFloat(side) / max(iw, ih)
            let dw: CGFloat = iw * scale, dh: CGFloat = ih * scale
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: (CGFloat(side) - dw) / 2, y: (CGFloat(side) - dh) / 2, width: dw, height: dh))
            return true
        }
        if !ok { return nil }
        var gray = [UInt8](repeating: 0, count: side * side), alpha = [UInt8](repeating: 0, count: side * side)
        var colour = [UInt8](repeating: 0, count: side * side * 3)
        // A picture that fills the frame and is solid everywhere has no shape of its own.
        var clear: Int = 0
        for i in 0..<(side * side) where rgba[i * 4 + 3] < 128 { clear += 1 }
        let letterbox: Int = side * side - Int(fw.rounded()) * Int(fh.rounded())
        let hasAlpha: Bool = clear > letterbox + side
        for i in 0..<(side * side) {
            let a: Int = Int(rgba[i * 4 + 3])
            // Clear areas (and the bars beside a picture that is not square) stay dark: no light there.
            let r: Int = Int(rgba[i * 4]), g: Int = Int(rgba[i * 4 + 1]), b: Int = Int(rgba[i * 4 + 2])
            gray[i] = UInt8(min(255, (r * 30 + g * 59 + b * 11) / 100))
            alpha[i] = UInt8(a)
            colour[i * 3] = UInt8(min(255, r)); colour[i * 3 + 1] = UInt8(min(255, g)); colour[i * 3 + 2] = UInt8(min(255, b))
        }
        let mask: [UInt8] = BandFaceRender.mask(gray: gray, alpha: hasAlpha ? alpha : [], width: side, height: side)
        let tints: [UInt8] = BandFaceRender.colours(rgb: colour, width: side, height: side)
        if mask.isEmpty || tints.isEmpty { return nil }
        return mask + tints
    }
}
