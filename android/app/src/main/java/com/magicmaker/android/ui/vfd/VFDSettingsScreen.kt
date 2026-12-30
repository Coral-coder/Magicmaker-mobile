package com.magicmaker.android.ui.vfd

import com.magicmaker.android.BuildConfig
import com.magicmaker.android.core.BandComposer
import com.magicmaker.android.core.BandDisplay
import com.magicmaker.android.core.BandDisplayMode
import com.magicmaker.android.core.BandFaceRender
import com.magicmaker.android.core.BandFaceStyle
import com.magicmaker.android.core.MapHeatMetric
import com.magicmaker.android.core.MapHeatRadius
import com.magicmaker.android.core.MapPrefs
import com.magicmaker.android.core.TransmitTiming
import com.magicmaker.android.data.MagicStore
import com.magicmaker.android.service.MagicMakerForegroundService
import com.magicmaker.android.service.ServiceState
import com.magicmaker.android.sync.PacketSync
import com.magicmaker.android.ble.MagicBandDirectClient
import com.magicmaker.android.ui.BandFaceUi
import com.magicmaker.android.ui.CLOUD_TOKEN_EXPLANATION
import com.magicmaker.android.ui.MagicBandPairingSheet
import com.magicmaker.android.ui.MapPrefsState
import com.magicmaker.android.ui.UiPrefs
import com.magicmaker.android.ui.cloudTokenStateText
import kotlin.math.roundToInt

/**
 * SETTINGS tab in the VFD theme, exactly as tools/vfd/screens/settings.py draws it, on the
 * standard SettingsTabScreen's real values and actions: the screen note, APPEARANCE (THEME, then
 * BASE COLOUR with the stored colour's hex on its label row and a true-colour swatch in every
 * chip; CUSTOM opens the colour picker; then BAND DISPLAY, the one choice both themes share),
 * BAND PREVIEW (how every band face is drawn: the style, its amounts, the silhouette, with the
 * rainbow wheel playing on a loop while it is adjusted), MAP (the capture map's heatmap: on / off,
 * HEAT BY, RADIUS), TRANSMISSION SETTINGS (folds under the standard screen's preference: TX MODE
 * switch, KEEP BAND AWAKE, what goes on air, BROADCAST STRENGTH, the WAKE SLICE / COMMAND BURST /
 * STARLIGHT WAND sliders, each with its hint), SCAN FILTER (the store's show-control filter, the same switch as
 * the SCAN tab's SHOW-CTRL / ALL RAW chip), CLOUD DICTIONARY (Android only: the cloud token,
 * entered on the phone) and ABOUT (the installed version).
 * Port of ios/MagicMaker/VFD/VFDSettingsScreen.swift. Android itself transmits, so the iPhone's
 * relay note (changes sent to a linked Android relay) has no counterpart here.
 */
object VFDSettingsScreen : VFDScreen {
    override val title: String = "SETTINGS"

    const val headerNote: String = "Global transmission tuning — applies to every TX."
    val themes: List<String> = listOf("STANDARD", "VFD")

    override fun headerRight(ctx: VFDContext): VFDHeaderRight? = null

    override fun draw(ctx: VFDContext): Int? {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val c: Int = L.left
        val w: Int = L.width
        var y: Int = L.contentTop
        y = VFDW.textBlock(fb, L, c, y, w, headerNote, color = VFDInk.dim)
        y = appearance(ctx, c, y, w)
        y = bandPreview(ctx, c, y, w)
        y = mapBlock(ctx, c, y, w)
        y = magicBand(ctx, c, y, w)
        y = transmission(ctx, c, y, w)
        y = scanFilter(ctx, c, y, w)
        y = cloud(ctx, c, y, w)
        y = about(ctx, c, y, w)
        return y
    }

    /** MAGICBAND+ DIRECT PAIR: pair/connect over BLE GATT (0xFE03) to set default color palettes and sequences. */
    fun magicBand(ctx: VFDContext, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val st: MagicBandDirectClient.State = MagicBandDirectClient.state.value
        var y: Int = VFDW.section(fb, L, c, top, w, "MAGICBAND+ DIRECT PAIR")
        y = VFDW.textBlock(
            fb, L, c, y, w,
            "PAIR DIRECTLY WITH YOUR MAGICBAND+ OVER BLUETOOTH (0XFE03) TO UNLOCK AND SET ANY DEFAULT COLOR PALETTE OR SEQUENCE.",
            color = VFDInk.dim,
        )
        y = VFDW.kv(fb, L, c, y + 1, w, "STATUS", st.phase.label, color = if (st.isReady) VFDInk.highlight else VFDInk.text)
        val bandLabel: String = st.connectedName.ifEmpty { st.pairedName }
        if (bandLabel.isNotEmpty()) {
            y = VFDW.kv(fb, L, c, y, w, "BAND", VFDW.upper(bandLabel), color = VFDInk.text)
        }
        val btnLabel: String = if (st.isReady) "MANAGE PAIRED BAND" else "PAIR / SETUP BAND"
        return VFDW.button(
            fb, L, c, y + 2, null, btnLabel, primary = true, name = "button:MAGICBAND PAIR",
            action = {
                ctx.sheet("magicband.pair") { scope ->
                    MagicBandPairingSheet(onDismiss = scope.dismiss)
                }
            },
        )
    }

    /** APPEARANCE: THEME [STANDARD] [VFD]; under VFD, BASE COLOUR (#RRGGBB right-aligned in
     *  highlight) and the chips, left-flowing like THEME. */
    fun appearance(ctx: VFDContext, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val settings: VFDSettings = ctx.settings
        var y: Int = VFDW.section(fb, L, c, top, w, "APPEARANCE")
        val themeIndex: Int = if (settings.theme == VFDTheme.vfd) 1 else 0
        y = VFDW.options(fb, L, c, y, w, themes, selected = themeIndex, label = "THEME", onSelect = { index ->
            settings.theme = if (index == 0) VFDTheme.standard else VFDTheme.vfd
        })
        if (settings.theme != VFDTheme.vfd) {
            return y
        }
        val r: Int = VFDW.groupTop(L, y)
        val hx: String = settings.base.rgb.hex
        val vw: Int = VFDText.width(hx)
        fb.text(c + w - vw, r, hx, VFDSize.small, VFDInk.highlight)
        fb.textFit(c, r, "BASE COLOUR", w - vw - 6, VFDSize.small, VFDInk.dim)
        y = baseChips(ctx, c, r + VFDW.labelH, w)
        return bandDisplay(ctx, c, y, w)
    }

    /** BAND DISPLAY, the one choice both themes share (BandDisplay): DOT MATRIX is this theme's
     *  band face; SMOOTH is the Standard theme's smooth band. On this grid every face is drawn in
     *  cells, so the choice shows in the Standard theme. */
    fun bandDisplay(ctx: VFDContext, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val modes: Array<BandDisplayMode> = BandDisplayMode.values()
        val labels: List<String> = modes.map { it.label }
        val selected: Int = maxOf(0, modes.indexOf(BandDisplay.mode))
        val y: Int = VFDW.options(fb, L, c, top, w, labels, selected = selected, label = "BAND DISPLAY",
                                  onSelect = { index ->
                                      val next: BandDisplayMode? = modes.getOrNull(index)
                                      if (next != null) {
                                          BandDisplay.set(next)
                                          ctx.redraw()
                                      }
                                  })
        var nextY: Int = VFDW.textBlock(fb, L, c, y, w, "ONE CHOICE FOR BOTH THEMES. DOT MATRIX: THE BAND ON THIS DISPLAY'S CELLS, " +
            "IN THE BAND PREVIEW STYLE BELOW. SMOOTH: THE STANDARD THEME'S SMOOTH BAND (ON THIS GRID THE BAND ALWAYS " +
            "DRAWS IN CELLS).", color = VFDInk.dim)
        val multiOn: Boolean = ctx.settings.multiViewEnabled
        nextY = VFDW.toggle(fb, L, c, nextY, w, "MULTI-VIEW (LANDSCAPE)", multiOn, name = "toggle:MULTI-VIEW",
                            labelColor = if (multiOn) VFDInk.highlight else VFDInk.dim, action = {
                                ctx.settings.multiViewEnabled = !ctx.settings.multiViewEnabled
                                ctx.redraw()
                            })
        return VFDW.textBlock(fb, L, c, nextY, w, "SPLIT SCREEN IN LANDSCAPE ONLY ON WIDE / UNFOLDED DISPLAYS; PORTRAIT FOCUSES ON ONE SCREEN.",
                              color = VFDInk.dim)
    }

    /** MAP: the heatmap of the capture map (DIAG → MAP), for both the dot-matrix plot and the
     *  street map: on / off, what the heat stands for and how far one cell spreads. */
    fun mapBlock(ctx: VFDContext, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        var y: Int = VFDW.section(fb, L, c, top, w, "MAP")
        val heatOn: Boolean = MapPrefs.heatOn
        y = VFDW.toggle(fb, L, c, y, w, "HEATMAP", heatOn, name = "toggle:MAP HEATMAP",
                        labelColor = if (heatOn) VFDInk.highlight else VFDInk.dim, action = {
                            MapPrefs.heatOn = !MapPrefs.heatOn
                            MapPrefsState.changed()
                            ctx.redraw()
                        })
        val metrics: Array<MapHeatMetric> = MapHeatMetric.values()
        y = VFDW.options(fb, L, c, y, w, metrics.map { it.label }, selected = metrics.indexOf(MapPrefs.heatBy),
                         label = "HEAT BY", name = "option:MAP HEAT BY", onSelect = { index ->
                             val next: MapHeatMetric? = metrics.getOrNull(index)
                             if (next != null) {
                                 MapPrefs.heatBy = next
                                 MapPrefsState.changed()
                                 ctx.redraw()
                             }
                         })
        val radii: Array<MapHeatRadius> = MapHeatRadius.values()
        y = VFDW.options(fb, L, c, y, w, radii.map { it.label }, selected = radii.indexOf(MapPrefs.heatRadius),
                         label = "RADIUS", name = "option:MAP RADIUS", onSelect = { index ->
                             val next: MapHeatRadius? = radii.getOrNull(index)
                             if (next != null) {
                                 MapPrefs.heatRadius = next
                                 MapPrefsState.changed()
                                 ctx.redraw()
                             }
                         })
        return VFDW.textBlock(fb, L, c, y, w, "THE MAP IS IN DIAG. HEAT BY PACKETS: HOW MANY WERE HEARD AT A SPOT. " +
            "BY SIGNAL: HOW STRONG THE BEST ONE WAS.", color = VFDInk.dim)
    }

    // MARK: - Band preview

    /** The rainbow wheel on five LEDs: what the BAND PREVIEW section plays while it is adjusted. */
    private val previewHex: String by lazy {
        BandComposer.compose(
            BandComposer.Layout.five, listOf(0x15, 0x12, 0x19, 0x16, 0x04), BandComposer.Motion.builtIn(0xB0), 0,
            BandComposer.Timing(startDelay = 0, hold = 0, speed = 1, fade = 0, repeats = 15), BandComposer.Reach.plain, 0,
        )
    }

    /** A new style for every band face: kept for this run, shown by the standard theme too and
     *  saved (BandFaceUi.set saves it through the store, which also sets BandFaceStyle.current). */
    private fun changeFace(ctx: VFDContext, edit: (BandFaceStyle) -> BandFaceStyle) {
        val next: BandFaceStyle = edit(VFDBandFace.style)
        VFDBandFace.set(next)
        BandFaceUi.set(ctx.context, next)
        ctx.redraw()
    }

    private fun stepped(v: Double, by: Double): Double = VFDMath.clamp(v + by, 0.0, 1.0)

    private fun percent(v: Double): String = VFDMath.roundHalfAway(v * 100.0).toString() + " %"

    /** A 0..1 amount of the style: [-] and [+] step it by 5 %; the bar's drag follows the finger
     *  (the face changes at once) and the style is saved when the finger lifts. */
    private fun faceSlider(ctx: VFDContext, c: Int, top: Int, w: Int, title: String, valueText: String, value: Double,
                           name: String, set: (BandFaceStyle, Double) -> BandFaceStyle): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val y: Int = VFDW.slider(fb, L, c, top, w, title, valueText, VFDMath.clamp(value, 0.0, 1.0), name = name,
                                 onDec = { changeFace(ctx) { s -> set(s, stepped(value, -0.05)) } },
                                 onInc = { changeFace(ctx) { s -> set(s, stepped(value, 0.05)) } })
        // The bar's drag, over the slider's own bar hit.
        val barRow: Int = VFDW.groupTop(L, top) + VFDW.labelH
        val bx: Int = c + VFDW.stepW + 4
        val bw: Int = w - 2 * (VFDW.stepW + 4)
        VFDW.tap(fb, bx - 2, barRow, bw + 4, VFDW.ctrlH, "$name:bar", drag = { fraction: Double, ended: Boolean ->
            val width: Double = (bw + 4).toDouble()
            val barW: Double = maxOf(1, bw).toDouble()
            val f: Double = VFDMath.clamp((fraction * width - 2.0) / barW, 0.0, 1.0)
            if (ended) {
                changeFace(ctx) { s -> set(s, f) }
            } else {
                VFDBandFace.set(set(VFDBandFace.style, f))
                ctx.redraw()
            }
        })
        return y
    }

    /** BAND PREVIEW: how the band's face is drawn everywhere - the style, its amounts, the
     *  silhouette on the face and how see-through it is - with the rainbow wheel playing on a loop. */
    private fun bandPreview(ctx: VFDContext, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        var y: Int = VFDW.section(fb, L, c, top, w, "BAND PREVIEW")
        val style: BandFaceStyle = VFDBandFace.style
        val n: Int = BandFaceRender.size
        // The live face, centred, on a loop (only while its rows are on screen).
        val fx: Int = c + (w - n) / 2
        fb.box(fx - 2, y, n + 4, n + 4, VFDInk.dim)
        if (VFDRowFace.clippedRows(fb, y, n + 4) > 0) {
            val leds: List<VFDRGB?> = VFDColors.bandLEDs(previewHex, ctx.time)
            if (!VFDBandFace.draw(fb, fx, y + 2, leds, style)) {
                val spots: List<Pair<Int, Int>> = listOf(1 to 1, 2 to 0, 2 to 2, 0 to 2, 0 to 0)
                val at: IntArray = intArrayOf(8, 22, 36)
                for ((z, spot) in spots.withIndex()) {
                    val rgb: VFDRGB? = leds.getOrNull(z)
                    if (rgb != null) {
                        VFDW.led(fb, fx + at[spot.first], y + 2 + at[spot.second], 0, size = 11, fill = rgb)
                    } else {
                        VFDW.led(fb, fx + at[spot.first], y + 2 + at[spot.second], null, size = 11)
                    }
                }
            }
            fb.wantsAnimation = true
        }
        y += n + 4 + VFDW.gap
        VFDW.menuButton(fb, L, c, y, "STYLE: " + style.kind.label, name = "menu:FACESTYLE", action = {
            val items = ArrayList<VFDMenuItem>()
            var current: Int? = null
            for (k in BandFaceStyle.Kind.values()) {
                if (k == style.kind) current = items.size
                items.add(VFDMenuItem(VFDW.upper(k.label) + (if (k == style.kind) " ✓" else "")) {
                    changeFace(ctx) { s -> s.copy(kind = k) }
                })
            }
            ctx.menu("BAND PREVIEW STYLE", items, selected = current)
        })
        y += VFDW.ctrlH + VFDW.gap
        if (style.kind == BandFaceStyle.Kind.dots) {
            return hint(fb, c, y, w, "FIVE DOTS: EACH LED AS A DISC. PICK ANOTHER STYLE TO SEE THE LIGHT SPREAD THROUGH THE PUCK.")
        }
        val puck: Boolean = style.kind == BandFaceStyle.Kind.puck
        y = faceSlider(ctx, c, y, w, "SPREAD", percent(style.spread), style.spread, "slider:FACE SPREAD") { s, v ->
            s.copy(spread = v)
        }
        y = faceSlider(ctx, c, y, w, "BRIGHTNESS", percent(style.gain), style.gain, "slider:FACE GAIN") { s, v ->
            s.copy(gain = v)
        }
        if (style.kind == BandFaceStyle.Kind.ring || puck) {
            y = faceSlider(ctx, c, y, w, "RING WIDTH", percent(style.ring), style.ring, "slider:FACE RING") { s, v ->
                s.copy(ring = v)
            }
        }
        if (puck) {
            y = faceSlider(ctx, c, y, w, "CENTRE BACKLIGHT", percent(style.backlight), style.backlight,
                           "slider:FACE BACKLIGHT") { s, v -> s.copy(backlight = v) }
        }
        val hasMine: Boolean = style.customMask.size == n * n
        VFDW.menuButton(fb, L, c, y, "SILHOUETTE: " + style.silhouette.label, name = "menu:FACESIL", action = {
            val items = ArrayList<VFDMenuItem>()
            items.add(VFDMenuItem("NONE") { changeFace(ctx) { s -> s.copy(silhouette = BandFaceStyle.Silhouette.none) } })
            items.add(VFDMenuItem("THREE CIRCLES") {
                changeFace(ctx) { s -> s.copy(silhouette = BandFaceStyle.Silhouette.classic) }
            })
            items.add(VFDMenuItem("THREE RINGS") {
                changeFace(ctx) { s -> s.copy(silhouette = BandFaceStyle.Silhouette.rings) }
            })
            if (hasMine) {
                items.add(VFDMenuItem("MY IMAGE") {
                    changeFace(ctx) { s -> s.copy(silhouette = BandFaceStyle.Silhouette.custom) }
                })
            }
            items.add(VFDMenuItem(if (hasMine) "CHOOSE ANOTHER IMAGE…" else "CHOOSE MY IMAGE…") {
                pickSilhouette(ctx)
            })
            ctx.menu("SILHOUETTE", items)
        })
        y += VFDW.ctrlH + VFDW.gap
        if (style.silhouette != BandFaceStyle.Silhouette.none) {
            val opacityTitle: String = if (puck) "FACE OPACITY" else if (style.stencil) "LAYER OPACITY" else "SILHOUETTE STRENGTH"
            y = faceSlider(ctx, c, y, w, opacityTitle, percent(style.silhouetteOpacity), style.silhouetteOpacity,
                           "slider:FACE SIL OPACITY") { s, v -> s.copy(silhouetteOpacity = v) }
            y = faceSlider(ctx, c, y, w, "SILHOUETTE SIZE", percent(style.silhouetteSize), style.silhouetteSize,
                           "slider:FACE SIL SIZE") { s, v -> s.copy(silhouetteSize = v) }
            if (puck) {
                if (style.silhouette == BandFaceStyle.Silhouette.custom) {
                    y = faceSlider(ctx, c, y, w, "ARTWORK TINT", percent(style.tint), style.tint, "slider:FACE TINT") { s, v ->
                        s.copy(tint = v)
                    }
                }
            } else {
                // STENCIL: a layer over the LEDs with the shape cut into it.
                y = VFDW.toggle(fb, L, c, y, w, "STENCIL (CARVING)", style.stencil, name = "toggle:FACE STENCIL",
                                labelColor = if (style.stencil) VFDInk.highlight else VFDInk.dim, action = {
                                    changeFace(ctx) { s -> s.copy(stencil = !s.stencil) }
                                })
            }
            y = VFDW.toggle(fb, L, c, y, w, "INVERT (SWAP CUT AND SOLID)", style.invert, name = "toggle:FACE INVERT",
                            labelColor = if (style.invert) VFDInk.highlight else VFDInk.dim, action = {
                                changeFace(ctx) { s -> s.copy(invert = !s.invert) }
                            })
            y = faceSlider(ctx, c, y, w, "STENCIL EDGE", if (style.hardness <= 0) "SOFT" else percent(style.hardness),
                           style.hardness, "slider:FACE HARDNESS") { s, v -> s.copy(hardness = v) }
            if (style.hardness > 0) {
                y = faceSlider(ctx, c, y, w, "STENCIL CUT", percent(style.cut), style.cut, "slider:FACE CUT") { s, v ->
                    s.copy(cut = v)
                }
            }
        }
        return hint(fb, c, y, w, if (puck) {
            "PUCK: THE CORNER LEDS LIGHT THE RING; THE FACE IS BLACK EXCEPT WHERE THE ARTWORK LETS THE BACKLIGHT THROUGH. " +
                "ANY PICTURE WORKS: ITS BRIGHT PARTS GLOW (INVERT SWAPS THAT), ITS COLOURS TINT THE LIGHT. FACE OPACITY " +
                "100 % = ONLY THE ARTWORK GLOWS. STENCIL EDGE AND CUT TURN A PHOTO INTO CLEAN SHAPES."
        } else {
            "STENCIL OFF: THE SHAPE IS AN EMBLEM LIT BY THE CENTRE LED. STENCIL ON: A LAYER OVER THE LEDS WITH THE SHAPE " +
                "CUT INTO IT - THE LEDS SHOW THROUGH THE CUT AND LAYER OPACITY SETS HOW MUCH THE REST LETS THROUGH. INVERT " +
                "SWAPS CUT AND LAYER. STENCIL EDGE MAKES A SOFT PICTURE A HARD STENCIL; CUT MOVES THE LINE."
        })
    }

    /** The picture picker for the user's own silhouette, in a sheet. */
    private fun pickSilhouette(ctx: VFDContext) {
        ctx.sheet("vfd.silhouette") { scope ->
            VFDSilhouettePicker(onDone = { picked ->
                if (picked != null) {
                    changeFace(ctx) { s ->
                        s.copy(customMask = picked.mask, customRGB = picked.colours,
                               silhouette = BandFaceStyle.Silhouette.custom)
                    }
                }
                scope.dismiss()
            })
        }
    }

    /** The BASE COLOUR chips: VFDW.options geometry with one extra glyph slot after "[" holding a
     *  5 x 5 swatch of the chip's own colour (CUSTOM: the stored custom colour). The selected chip
     *  is the solid block with its name cut out and an unlit ring around the swatch. Taps
     *  "option:BASE COLOUR:<ITEM>". */
    fun baseChips(ctx: VFDContext, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val settings: VFDSettings = ctx.settings
        val items: List<String> = VFDSettings.baseItems
        val selected: Int = settings.baseIndex
        val adv: Int = VFDW.adv
        var x: Int = c
        var y: Int = top
        for ((i, item) in items.withIndex()) {
            var ow: Int = VFDText.width(count = VFDText.length(item) + 3)
            if (x > c && x + ow > c + w) {
                x = c
                y += VFDW.ctrlH + VFDW.gap
            }
            ow = minOf(ow, c + w - x)
            val shown: String = VFDText.fit(item, ow - 3 * adv)
            val fw: Int = VFDText.width(count = VFDText.length(shown) + 3)
            val ty: Int = y + VFDW.ctrlText
            if (i == selected) {
                fb.fill(x, y + 1, fw, VFDW.ctrlH - 2, VFDInk.highlight)
                fb.fill(x + adv - 1, ty, 7, 7, VFDInk.unlit)
                fb.text(x + 2 * adv, ty, shown, VFDSize.small, VFDInk.unlit)
            } else {
                fb.text(x, ty, "[", VFDSize.small, VFDInk.dim)
                fb.text(x + 2 * adv, ty, shown, VFDSize.small, VFDInk.text)
                fb.text(x + fw - 5, ty, "]", VFDSize.small, VFDInk.dim)
            }
            val swatch: Int = fb.rgb(settings.itemRGB(i))
            fb.fill(x + adv, ty + 1, 5, 5, swatch)
            val index: Int = i
            VFDW.tap(fb, x - VFDW.optGap / 2, y, ow + VFDW.optGap, VFDW.ctrlH, "option:BASE COLOUR:$item",
                     action = {
                         chooseBase(ctx, index)
                     })
            x += ow + VFDW.optGap
        }
        return y + VFDW.ctrlH + VFDW.gap
    }

    /** A preset applies at once; CUSTOM selects the stored custom colour and opens the picker. */
    fun chooseBase(ctx: VFDContext, index: Int) {
        val settings: VFDSettings = ctx.settings
        settings.selectBase(index)
        if (index >= VFDBase.presets.size) {
            ctx.pickColor("BASE COLOUR · CUSTOM", settings.customRGB) { rgb ->
                settings.selectCustom(rgb)
            }
        }
    }

    // MARK: - Transmission, scan filter, about

    /** settingsPowerNames: broadcast strength levels 0..3 (MagicStore.getTxPowerLevel). */
    private val powerNames: List<String> = listOf("MIN", "LOW", "MED", "MAX")
    private const val interleaveHint: String =
        "Alternates wake/command slices — lighter, good in-park. WAKE=slice, COMMAND=total window."
    private const val sustainedHint: String =
        "Sustained wake stream, then command stream — strongest wake. WAKE=wake length, COMMAND=command length."
    private const val strengthHint: String = "Lower = shorter range, fewer nearby bands react · default MAX"
    private const val filterHint: String =
        "Filter MagicBand/device noise out of the scan (default on); flip to see all raw."
    private const val sep: String = " · "
    private const val keepAwakeOnHint: String =
        "Streaming wake pings · the scan stays on · a send goes out for the command interval, then the pings resume."
    private const val keepAwakeOffHint: String =
        "Streams wake pings between sends so the band answers at once · stops the loops, the show and the playlist."

    /** TRANSMISSION SETTINGS (folds; chevron down when folded, up when open; the standard screen's
     *  UiPrefs flag): TX MODE, BROADCAST STRENGTH, WAKE SLICE / COMMAND BURST / STARLIGHT WAND. */
    private fun transmission(ctx: VFDContext, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val collapsed: Boolean = UiPrefs.isLabTransmissionSettingsCollapsed(ctx.context)
        var y: Int = disclosureHeader(fb, L, c, top, w, "TRANSMISSION SETTINGS", collapsed, action = {
            val folded: Boolean = UiPrefs.isLabTransmissionSettingsCollapsed(ctx.context)
            UiPrefs.saveLabTransmissionSettingsCollapsed(ctx.context, !folded)
            ctx.redraw()
        })
        if (collapsed) {
            return y
        }
        val store: MagicStore = ctx.store

        val interleave: Boolean = store.getTxInterleave()
        val mode: String = if (interleave) "TX MODE: INTERLEAVE" else "TX MODE: SUSTAINED"
        y = VFDW.toggle(fb, L, c, y, w, mode, interleave, name = "toggle:TX MODE", labelColor = VFDInk.highlight,
                        action = {
                            ctx.store.saveTxInterleave(!ctx.store.getTxInterleave())
                        })
        y = hint(fb, c, y, w, if (interleave) interleaveHint else sustainedHint)

        // KEEP BAND AWAKE: this phone streams wake pings between sends. Never greyed out: the
        // switch always takes the tap, and the line under it says what it does.
        val awake: Boolean = ctx.state.keepAwakeActive
        y = VFDW.toggle(fb, L, c, y, w, "KEEP BAND AWAKE", awake, name = "toggle:KEEP BAND AWAKE",
                        labelColor = if (awake) VFDInk.highlight else VFDInk.dim, action = {
                            val next: Boolean = !ctx.state.keepAwakeActive
                            if (next && !ctx.state.running) MagicMakerForegroundService.start(ctx.context)
                            MagicMakerForegroundService.setKeepAwake(ctx.context, next)
                        })
        y = hint(fb, c, y, w, if (awake) keepAwakeOnHint else keepAwakeOffHint)
        // What goes on air (PacketFilters): the same switches as the standard Settings screen.
        val wakeAll: Boolean = store.getWakeAllBands()
        y = VFDW.toggle(fb, L, c, y, w, "WAKE ALL BANDS", wakeAll, name = "toggle:WAKE ALL BANDS",
                        labelColor = if (wakeAll) VFDInk.highlight else VFDInk.dim, action = {
                            ctx.store.saveWakeAllBands(!ctx.store.getWakeAllBands())
                            ctx.redraw()
                        })
        val strip: Boolean = store.getStripCC03()
        y = VFDW.toggle(fb, L, c, y, w, "STRIP CC03", strip, name = "toggle:STRIP CC03",
                        labelColor = if (strip) VFDInk.highlight else VFDInk.dim, action = {
                            ctx.store.saveStripCC03(!ctx.store.getStripCC03())
                            ctx.redraw()
                        })
        val refire: Boolean = store.getRefireEverySend()
        y = VFDW.toggle(fb, L, c, y, w, "RE-FIRE EVERY SEND", refire, name = "toggle:RE-FIRE",
                        labelColor = if (refire) VFDInk.highlight else VFDInk.dim, action = {
                            ctx.store.saveRefireEverySend(!ctx.store.getRefireEverySend())
                            ctx.redraw()
                        })

        val power: Int = store.getTxPowerLevel()
        y = VFDW.options(fb, L, c, y, w, powerNames, selected = power, label = "BROADCAST STRENGTH",
                         columns = powerNames.size, onSelect = { level ->
                             ctx.store.saveTxPowerLevel(level)
                         })
        y = hint(fb, c, y, w, strengthHint)

        y = timingSlider(ctx, c, y, w, title = "WAKE SLICE MS", name = "slider:WAKE SLICE", key = "wakeSlice",
                         value = store.getWakeupPreambleMs(), low = TransmitTiming.MIN_WAKEUP_PRELUDE_MS,
                         high = TransmitTiming.MAX_WAKEUP_PRELUDE_MS, step = 50,
                         hintText = "Each wake/command slice in the 1:1 interleave · default " +
                             "${TransmitTiming.DEFAULT_WAKEUP_PRELUDE_MS}ms",
                         commit = { ms -> ctx.store.saveWakeupPreambleMs(ms) })
        y = timingSlider(ctx, c, y, w, title = "COMMAND BURST MS", name = "slider:COMMAND BURST",
                         key = "commandBurst", value = store.getCommandBurstMs(),
                         low = TransmitTiming.MIN_COMMAND_BURST_MS, high = TransmitTiming.MAX_COMMAND_BURST_MS,
                         step = 50,
                         hintText = "Total wake+command interleave window · default " +
                             "${TransmitTiming.COMMAND_BURST_MS}ms · global",
                         commit = { ms -> ctx.store.saveCommandBurstMs(ms) })
        // The standard slider has 18 inner stops over 250..5000 ms: one stop per 250 ms.
        y = timingSlider(ctx, c, y, w, title = "STARLIGHT WAND MS", name = "slider:STARLIGHT WAND",
                         key = "starlight", value = store.getStarlightBurstMs(),
                         low = TransmitTiming.MIN_STARLIGHT_BURST_MS, high = TransmitTiming.MAX_STARLIGHT_BURST_MS,
                         step = 250,
                         hintText = "On-air time for starlight wand TX · no band wakeup · default " +
                             "${TransmitTiming.STARLIGHT_BURST_MS}ms",
                         commit = { ms -> ctx.store.saveStarlightBurstMs(ms) })
        return y
    }

    /** SCAN FILTER: SHOW-CTRL / ALL RAW + switch (MagicStore.saveShowControlOnly, as the SCAN
     *  tab's filter chip), then the hint. */
    private fun scanFilter(ctx: VFDContext, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        var y: Int = VFDW.section(fb, L, c, top, w, "SCAN FILTER")
        val on: Boolean = ctx.store.getShowControlOnly()
        y = VFDW.toggle(fb, L, c, y, w, if (on) "SHOW-CTRL" else "ALL RAW", on, name = "toggle:SCAN FILTER",
                        labelColor = if (on) VFDInk.highlight else VFDInk.dim, action = {
                            ctx.store.saveShowControlOnly(!ctx.store.getShowControlOnly())
                        })
        return hint(fb, c, y, w, filterHint)
    }

    /** CLOUD DICTIONARY (Android only, the iPhone has no cloud sync): the token state, SET TOKEN (a
     *  prompt; the token is stored by PacketSync in its own prefs file, never shown or exported) and
     *  CLEAR, then the explanation. The standard screen's CloudTokenSettingsSection. */
    private fun cloud(ctx: VFDContext, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        var y: Int = VFDW.section(fb, L, c, top, w, "CLOUD DICTIONARY")
        val set: Boolean = ctx.cached("settings.cloudTokenSet", PacketSync.tokenRevision) {
            PacketSync.enteredToken(ctx.context).isNotBlank()
        }
        fb.textFit(c, y, cloudTokenStateText(set), w, VFDSize.small, if (set) VFDInk.highlight else VFDInk.dim)
        y += VFDW.line
        y = VFDW.buttons(fb, L, c, y, w, listOf("SET TOKEN", "CLEAR"), primary = if (set) null else 0,
                         enabled = listOf(true, set), onSelect = { index ->
                             if (index == 0) promptToken(ctx) else clearToken(ctx)
                         })
        return hint(fb, c, y, w, CLOUD_TOKEN_EXPLANATION)
    }

    /** "Cloud dictionary token" prompt (password keyboard: masked, no auto-capital, autocorrect or
     *  suggestions). Blank = no change. */
    private fun promptToken(ctx: VFDContext) {
        ctx.prompt("CLOUD DICTIONARY TOKEN", "GitHub token for ${BuildConfig.BACKUP_REPO}. Stays on this phone.",
                   keyboard = VFDKeyboard.password) { typed ->
            if (typed.isNotBlank()) {
                PacketSync.saveToken(ctx.context, typed)
                ctx.store.cloudSync(force = true)
                ctx.redraw()
            }
        }
    }

    private fun clearToken(ctx: VFDContext) {
        ctx.confirm("CLEAR CLOUD TOKEN", "Cloud sync stops on this phone until a token is entered again.",
                    confirmLabel = "CLEAR", destructive = true) {
            PacketSync.saveToken(ctx.context, "")
            ServiceState.setCloudSyncStatus("")
            ctx.redraw()
        }
    }

    /** ABOUT: MAGICMAKER v<version> (<build>). */
    private fun about(ctx: VFDContext, c: Int, top: Int, w: Int): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val y: Int = VFDW.section(fb, L, c, top, w, "ABOUT")
        fb.textFit(c, y, "MAGICMAKER " + appVersionText(), w, VFDSize.small, VFDInk.dim)
        return y + VFDW.line
    }

    /** "v1.3.13 (42)": the APK's version name (release builds carry the tag, already "v...") and
     *  version code. */
    private fun appVersionText(): String {
        val name: String = BuildConfig.VERSION_NAME.trim().ifEmpty { "?" }
        val shown: String = if (name.startsWith("v") || name.startsWith("V")) name else "v$name"
        return "$shown (${BuildConfig.VERSION_CODE})"
    }

    // MARK: drawing pieces

    /** TRANSMISSION SETTINGS: section() geometry with the up / down chevron (up when open); the
     *  whole line is the fold tap. */
    private fun disclosureHeader(fb: VFDFrameBuffer, L: VFDLayout, c: Int, top: Int, w: Int, title: String,
                                 collapsed: Boolean, action: () -> Unit): Int {
        var r: Int = top
        if (r > L.contentTop) {
            r += VFDW.sectionGap - VFDW.gap
        }
        if (collapsed) {
            VFDW.chevron(fb, c, r, false, VFDInk.dim)
        } else {
            VFDW.chevronUp(fb, c, r, VFDInk.dim)
        }
        val upperTitle: String = VFDW.upper(title)
        fb.textFit(c + 11, r, upperTitle, w - 11, VFDSize.small, VFDInk.highlight)
        fb.hline(c, r + 9, w, VFDInk.dim)
        VFDW.tap(fb, c, r - 3, w, 14, "section:$upperTitle", action = action)
        return r + VFDW.sectionH + VFDW.gap
    }

    /** A dim wrapped hint under a control (as given), 1 row lower: lines every `line` rows, then
     *  gap. Returns the next free row. */
    private fun hint(fb: VFDFrameBuffer, c: Int, y: Int, w: Int, s: String): Int {
        val lines: List<String> = wrapHint(s, w)
        if (lines.isEmpty()) return y
        for ((i, ln) in lines.withIndex()) {
            fb.text(c, y + 1 + i * VFDW.line, ln, VFDSize.small, VFDInk.dim)
        }
        return y + 1 + lines.size * VFDW.line + VFDW.gap
    }

    /** Word-wrap a hint whose clauses are joined by " · ": a clause that does not fit on the
     *  current line but fits a line of its own starts the next line; a longer clause is
     *  word-wrapped from where the line is. No line starts or ends with "·"; over-long words are
     *  hard-broken (settings.py wrap_hint). */
    private fun wrapHint(s: String, maxCols: Int): List<String> {
        val n: Int = VFDText.maxChars(maxCols)
        if (n <= 0) return emptyList()
        val sepLen: Int = VFDText.length(sep)
        val lines: MutableList<String> = ArrayList()
        var cur = ""
        for (clause in s.split(sep)) {
            val words: List<String> = clause.split(" ").filter { it.isNotEmpty() }
            if (words.isEmpty()) continue
            val text: String = words.joinToString(" ")
            val curLen: Int = VFDText.length(cur)
            val textLen: Int = VFDText.length(text)
            if (cur.isNotEmpty() && curLen + sepLen + textLen <= n) {
                cur += sep + text
                continue
            }
            if (cur.isNotEmpty() && textLen <= n) {
                lines.add(cur)
                cur = text
                continue
            }
            var first = true
            for (original in words) {
                val joint: String = if (first) sep else " "
                var word: IntArray = VFDText.scalars(original)
                val need: Int = VFDText.length(cur) + VFDText.length(joint) + word.size
                if (cur.isNotEmpty() && need <= n) {
                    cur += joint + original
                } else {
                    if (cur.isNotEmpty()) {
                        lines.add(cur)
                    }
                    while (word.size > n) {
                        lines.add(VFDText.string(word.copyOfRange(0, n)))
                        word = word.copyOfRange(n, word.size)
                    }
                    cur = VFDText.string(word)
                }
                first = false
            }
        }
        if (cur.isNotEmpty()) {
            lines.add(cur)
        }
        return lines
    }

    /** SettingSlider: the title (unit in it) and the value on the label row, [-] LED bar [+], the
     *  wrapped hint. [-] / [+] commit one step from the stored value; dragging the bar shows the
     *  value under the finger and commits it on release (as the standard slider's
     *  onValueChangeFinished). */
    private fun timingSlider(ctx: VFDContext, c: Int, top: Int, w: Int, title: String, name: String, key: String,
                             value: Int, low: Int, high: Int, step: Int, hintText: String,
                             commit: (Int) -> Unit): Int {
        val fb: VFDFrameBuffer = ctx.fb
        val L: VFDLayout = ctx.L
        val ui: VFDUIState = ctx.uiState("settings")
        val dragKey: String = "$key.dragging"
        val draftKey: String = "$key.draft"
        val lo: Double = low.toDouble()
        val hi: Double = high.toDouble()
        val stepD: Double = step.toDouble()
        val current: Double = value.toDouble()
        val dragging: Boolean = ui.bool(dragKey)
        val raw: Double = if (dragging) ui.double(draftKey, current) else current
        val shown: Double = snap(raw, lo, hi, stepD)
        val span: Double = hi - lo
        val frac: Double = if (span > 0) (shown - lo) / span else 0.0
        val valueText: String = shown.roundToInt().toString()
        val y: Int = VFDW.slider(fb, L, c, top, w, title, valueText, frac, name = name, canDec = current > lo,
                                 canInc = current < hi,
                                 onDec = {
                                     ui.setBool(dragKey, false)
                                     commit(milliseconds(snap(current - stepD, lo, hi, stepD)))
                                 },
                                 onInc = {
                                     ui.setBool(dragKey, false)
                                     commit(milliseconds(snap(current + stepD, lo, hi, stepD)))
                                 })
        // The bar's drag, over the slider's own bar hit.
        val barRow: Int = VFDW.groupTop(L, top) + VFDW.labelH
        val bx: Int = c + VFDW.stepW + 4
        val bw: Int = w - 2 * (VFDW.stepW + 4)
        VFDW.tap(fb, bx - 2, barRow, bw + 4, VFDW.ctrlH, "$name:bar", drag = { fraction: Double, ended: Boolean ->
            val width: Double = (bw + 4).toDouble()
            val barW: Double = maxOf(1, bw).toDouble()
            val pos: Double = (fraction * width - 2.0) / barW
            val f: Double = minOf(maxOf(pos, 0.0), 1.0)
            val ms: Double = lo + f * span
            if (ended) {
                ui.setBool(dragKey, false)
                commit(milliseconds(snap(ms, lo, hi, stepD)))
            } else {
                ui.setDouble(draftKey, ms)
                ui.setBool(dragKey, true)
            }
        })
        return hint(fb, c, y, w, hintText)
    }

    /** SettingSlider.snap: the nearest multiple of step, kept inside the range. */
    private fun snap(v: Double, low: Double, high: Double, step: Double): Double {
        if (!v.isFinite()) return low
        if (step <= 0) return minOf(maxOf(v, low), high)
        val steps: Double = Math.round(v / step).toDouble()
        return minOf(maxOf(steps * step, low), high)
    }

    /** Whole milliseconds (the standard slider commits ms.toInt()). */
    private fun milliseconds(value: Double): Int {
        if (!value.isFinite()) return 0
        return minOf(maxOf(value, -1_000_000.0), 1_000_000.0).toInt()
    }
}
