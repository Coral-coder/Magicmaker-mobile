package com.magicmaker.android.ui.vfd

import com.magicmaker.android.core.BandBlocks
import com.magicmaker.android.core.BandCall
import com.magicmaker.android.core.BandCheck
import com.magicmaker.android.core.BandComposer
import com.magicmaker.android.core.BandControl
import com.magicmaker.android.core.BandControls
import com.magicmaker.android.core.BandEngine
import com.magicmaker.android.core.BandMotion
import com.magicmaker.android.core.BandMotionFact
import com.magicmaker.android.core.BandParam
import com.magicmaker.android.core.BandParams
import com.magicmaker.android.core.BandScenes
import com.magicmaker.android.core.BandStored
import com.magicmaker.android.core.BandVariations
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.core.LabPacketBuilder
import com.magicmaker.android.core.LabSummary
import com.magicmaker.android.core.PacketBuilder
import com.magicmaker.android.core.ProgramStep
import com.magicmaker.android.core.StarlightColors
import com.magicmaker.android.core.StepField
import com.magicmaker.android.ui.BandBuzzPlayer
import com.magicmaker.android.ui.vfd.VFDLabScreen.Keys
import com.magicmaker.android.ui.vfd.VFDLabScreen.LabLegend
import com.magicmaker.android.ui.vfd.VFDLabScreen.LabLine
import com.magicmaker.android.ui.vfd.VFDLabScreen.LabModel
import com.magicmaker.android.ui.vfd.VFDLabScreen.LabStepper
import kotlin.math.roundToInt

/**
 * The Lab's composer in the VFD theme (the packet builder: one packet, edited the way the band
 * reads it). Port of the "Composer", "Gallery", "All band controls" and "Motion in words, and
 * every engine parameter" parts of ios/MagicMaker/VFD/VFDLabScreen.swift: WHAT THE BAND WILL DO,
 * the eight numbered sections that fold to one row with a summary (LabSummary), swipe rows
 * (left = previous choice, right = next), in-row bars for a percent or a time, the galleries of
 * live band faces (every option tile plays its packet; a name wider than its tile runs past as a
 * ticker), the colour grid with ANY COLOUR, the colour slots with TOGETHER, scenes, STORED ON
 * BAND, ADD A STEP and the step menus.
 *
 * The band's verdict comes from the band engine (BandCheck); Android has no firmware runner.
 */
internal object VFDLabComposer {
    // MARK: - Caches (the Lab draws several times a frame)

    /** What the Lab draws about the packet on every frame, worked out once per packet. */
    internal class Facts(
        val hex: String,
        val wakeAll: Boolean,
        val check: BandCheck,
        val steps: List<ProgramStep>,
        val hasEffect: Boolean,
        val buzz: Int,
    )

    /** The last few packets' facts (the preview's packet can differ from the builder's while the
     *  hex field holds something half-typed). */
    private val factsCache: ArrayList<Facts> = ArrayList()

    fun facts(ctx: VFDContext, hex: String): Facts {
        val wake: Boolean = VFDLabScreen.wakeAll(ctx)
        for (have in factsCache) {
            if (have.hex == hex && have.wakeAll == wake) return have
        }
        val hasEffect: Boolean = BandComposer.locate(hex) != null
        val made = Facts(
            hex = hex,
            wakeAll = wake,
            check = BandCheck.check(hex, wake),
            steps = BandComposer.steps(hex),
            hasEffect = hasEffect,
            buzz = if (hasEffect) BandComposer.buzz(hex) else 0,
        )
        if (factsCache.size >= 4) factsCache.removeAt(0)
        factsCache.add(made)
        return made
    }

    /** The folded sections' summaries and the pinned bar's line for the Lab's packet. */
    internal class Summary(val hex: String, val rows: Map<String, String>, val line: String) {
        fun text(section: LabSummary.Section): String = rows[section.rawValue] ?: ""
    }

    private var summaryCache: Summary? = null

    fun summary(hex: String): Summary {
        val have: Summary? = summaryCache
        if (have != null && have.hex == hex) return have
        val rows: HashMap<String, String> = HashMap()
        for (section in LabSummary.Section.values()) {
            rows[section.rawValue] = LabSummary.text(section, hex)
        }
        val made = Summary(hex, rows, LabSummary.oneLine(hex))
        summaryCache = made
        return made
    }

    /** The parameter file and motion facts of the Lab's packet. */
    private class Params(val hex: String, val now: IntArray?, val list: List<BandMotionFact>)

    private var paramCache: Params? = null

    private fun params(hex: String): Params {
        val have: Params? = paramCache
        if (have != null && have.hex == hex) return have
        val loc: BandComposer.Located? = BandComposer.locate(hex)
        val made = Params(hex, if (loc == null) null else BandEngine.parameters(loc.body), BandMotion.facts(hex))
        paramCache = made
        return made
    }

    fun paramValues(hex: String): IntArray? = params(hex).now

    fun motionFactList(hex: String): List<BandMotionFact> = params(hex).list

    /** Something outside the packet changed what it does (a stored effect was sent or forgotten). */
    fun invalidate() {
        factsCache.clear()
        summaryCache = null
        paramCache = null
        tilesKey = ""
        VFDLabEditors.invalidate()
        VFDLabPinned.invalidate()
    }

    /** One thing to start from: a name and its packet. */
    internal class Start(val name: String, val hex: String)

    private const val helpStart: String =
        "Pick a whole effect to begin with. Every one here plays on the band. Then change anything below."
    private const val helpColours: String =
        "Which LEDs light and in what colour. The centre is LED 0; the corners go clockwise from top-right. Some effects bring their own colours and ignore these."
    private const val helpMotion: String =
        "What the colours do over time. Rotate and Shuffle move your colours; the built-ins are effects stored in the band. (Own colours) ignores the colours above."
    private const val helpTiming: String =
        "The band draws 30 frames a pass. Speed is how long each frame lasts, Plays is how many passes, Fade is the fade-out at the end."
    private const val helpBuzz: String =
        "The vibration pattern at the end of the program. The band has eleven; the times are the firmware's own. A band can have vibration switched off from the park app."
    private const val helpReach: String =
        "RANGE is how strong the signal must be for a band to react: every band, or only ones close to the transmitter. STAYS ENGAGED is how long the band keeps listening afterwards. REPEAT GUARD: bands ignore a packet whose marker they took in the last 5 s, so one broadcast plays once instead of restarting; RE-FIRE EVERY SEND (Settings) changes the marker on each send so sending again always plays."
    private const val helpParams: String =
        "The engine's own settings. Every effect works by setting these: what each LED shows, brightness, three oscillators, gradients, patterns. Set any of them here; a value can be fixed or FOLLOW an oscillator, a pattern or random."
    private const val helpSteps: String =
        "The program exactly as the band reads it, one row per instruction. Tap a row to change it, type its bytes, or remove it. The first two rows are the timing bytes."

    private const val noRoom: String = "No room left in the packet for that — remove a step first"

    private fun hex2(v: Int): String = "%02X".format(v and 0xFF)

    /** Hex digits of [typed], uppercased. */
    private fun hexDigits(typed: String): String = typed.uppercase().filter { it in "0123456789ABCDEF" }

    /** A menu label in capitals that keeps [tail] (" →", " ✓") when the row is too narrow for all
     *  of it: the head is cut with "…" instead. [swatch]: the row starts with a colour swatch. */
    fun menuLabel(ctx: VFDContext, head: String, tail: String, swatch: Boolean = false): String {
        val inner: Int = ctx.L.width - 8
        val room: Int = if (swatch) inner - 5 - 2 * VFDW.adv else inner - 4
        val upperHead: String = VFDW.upper(head)
        val whole: String = upperHead + tail
        if (VFDText.width(whole) <= room) return whole
        val headRoom: Int = room - VFDText.width(tail) - 1
        return VFDText.fit(upperHead, maxOf(0, headRoom)) + tail
    }

    private fun starts(extended: Boolean): List<Start> {
        val out: ArrayList<Start> = ArrayList()
        for (look in BandBlocks.looks) {
            out.add(Start(look.name, HexUtils.canonicalHex(look.hex).uppercase()))
        }
        out.add(Start("Wake ping only", HexUtils.canonicalHex(PacketBuilder.WAKEUP_PING).uppercase()))
        if (extended) {
            for (e in LabPacketBuilder.experiments) {
                out.add(Start("Experiment: " + e.name, HexUtils.canonicalHex(e.hex).uppercase()))
            }
        }
        return out
    }

    private val startList: List<Start> by lazy { starts(true) }

    // MARK: - Composer

    /** PACKET BUILDER, rebuilt on the band's own reading of the packet. */
    fun composerGroup(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, c: Int, top: Int, w: Int): Int {
        val hex: String = HexUtils.canonicalHex(m.built).uppercase()
        val f: Facts = facts(ctx, hex)
        var y: Int = checkCard(fb, f, hex, c, top, w)
        val msg: String? = m.state.loadMsg
        if (msg != null) {
            y = VFDLabScreen.note(fb, c, y, w, msg, VFDInk.highlight)
        }
        y = startSection(ctx, fb, L, m, hex, c, y, w)
        if (f.hasEffect) {
            y = coloursSection(ctx, fb, L, m, hex, c, y, w)
            y = motionSection(ctx, fb, L, m, hex, c, y, w)
            y = timingSection(ctx, fb, L, m, hex, c, y, w)
            y = buzzSection(ctx, fb, L, m, hex, c, y, w)
            y = reachSection(ctx, fb, L, m, hex, c, y, w)
            y = stepsSection(ctx, fb, L, m, f, hex, c, y, w)
            y = parametersSection(ctx, fb, L, m, hex, c, y, w)
        } else if (m.built.isNotBlank()) {
            y = VFDLabScreen.anatomy(ctx, fb, L, m, c, y, w)
        }
        return composerActions(ctx, fb, L, m, hex, c, y + 2, w)
    }

    private class Head(val y: Int, val open: Boolean)

    /** The head of a numbered section. Folded: one boxed row, a chevron, "3 MOTION" and the
     *  section's summary (LabSummary) at the right; a tap opens it. Open: the chevron and the title
     *  (a tap folds it) with a "?" at the right that folds the explanation in or out. Which
     *  sections are open is stored. Returns the next free row and whether the section is open. */
    private fun sectionHead(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, hex: String,
                            section: LabSummary.Section, c: Int, top: Int, w: Int, text: String): Head {
        val ui: VFDUIState = m.ui
        val id: String = section.rawValue
        val title: String = "${section.number} · " + section.title
        val toggle: () -> Unit = { VFDLabScreen.toggleSection(ctx, section) }
        if (!m.openSections.contains(id)) {
            val r: Int = top + VFDW.ctrlText
            fb.box(c, top, w, VFDW.ctrlH, VFDInk.dim)
            VFDW.chevron(fb, c + 4, r, true, VFDInk.dim)
            val end: Int = fb.text(c + 12, r, "${section.number} " + section.title, VFDSize.small, VFDInk.highlight)
            val room: Int = c + w - 4 - (end + 6)
            if (room >= VFDText.width(count = 4)) {
                val line: String = VFDText.fit(summary(hex).text(section), room)
                fb.textRight(c + w - 5, r, line, VFDSize.small, VFDInk.text)
            }
            VFDW.tap(fb, c, top, w, VFDW.ctrlH, "fold:$id", action = toggle)
            return Head(top + VFDW.ctrlH + VFDW.gap, false)
        }
        val mark = "?"
        val bw: Int = VFDText.width(mark) + 8
        val shown: String = if (section == LabSummary.Section.steps) "$title — TAP TO CHANGE" else title
        var y: Int = VFDW.label(fb, L, c + 11, top, w - 11 - bw - 6, shown, color = VFDInk.highlight)
        val row: Int = y - VFDW.labelH
        VFDW.chevron(fb, c, row, false, VFDInk.dim)
        VFDW.tap(fb, c, row - 3, w - bw - 8, 13, "fold:$id", action = toggle)
        val helpOpen: Boolean = ui.string(Keys.help) == id
        val x: Int = c + w - bw
        if (helpOpen) {
            fb.fill(x, row - 2, bw, 11, VFDInk.highlight)
            fb.text(x + 4, row, mark, VFDSize.small, VFDInk.unlit)
        } else {
            fb.box(x, row - 2, bw, 11, VFDInk.dim)
            fb.text(x + 4, row, mark, VFDSize.small, VFDInk.text)
        }
        VFDW.tap(fb, x - 6, row - 3, bw + 6, 13, "help:$id", action = {
            ui.setString(Keys.help, if (helpOpen) "" else id)
        })
        if (helpOpen) {
            y = VFDLabScreen.note(fb, c, y, w, text, VFDInk.text)
        }
        return Head(y, true)
    }

    /** WHAT THE BAND WILL DO: the verdict from the band's own engine, its cautions, the size. */
    private fun checkCard(fb: VFDFrameBuffer, f: Facts, hex: String, c: Int, top: Int, w: Int): Int {
        val check: BandCheck = f.check
        val bad: Boolean = check.level == BandCheck.Level.bad
        val ic: Int = c + 5
        val iw: Int = w - 10
        val y: Int = top + 1
        var r: Int = y + 4
        fb.text(ic, r, "WHAT THE BAND WILL DO", VFDSize.small, VFDInk.dim)
        r += VFDW.line + 1
        for (ln in VFDLabScreen.wrapLines(VFDW.upper(check.headline), iw - 4, maxLines = 3)) {
            if (bad) {
                VFDW.alarmText(fb, ic, r, ln)
            } else {
                fb.text(ic, r, ln, VFDSize.small, VFDInk.highlight)
            }
            r += VFDW.line
        }
        for (line in check.notes) {
            for (ln in VFDLabScreen.wrap(line, iw)) {
                fb.text(ic, r, ln, VFDSize.small, VFDInk.text)
                r += VFDW.line
            }
        }
        fb.text(ic, r, "${hex.length / 2} BYTES", VFDSize.small, VFDInk.dim)
        r += VFDW.line
        val bottom: Int = r - VFDW.line + 7 + 4
        var border: Int = if (check.level == BandCheck.Level.ok) VFDInk.highlight else VFDInk.dim
        if (bad) {
            border = if (fb.alarmInverted) VFDInk.highlight else VFDInk.alarm
        }
        fb.box(c, y, w, bottom - y + 1, border)
        return bottom + 1 + VFDW.gap
    }

    private fun startSection(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, hex: String, c: Int,
                             top: Int, w: Int): Int {
        val list: List<Start> = startList
        val selected: Int = list.indexOfFirst { it.hex == hex }
        val value: String = if (selected >= 0) list[selected].name else "Your own packet"
        val head: Head = sectionHead(ctx, fb, L, m, hex, LabSummary.Section.start, c, top, w, helpStart)
        if (!head.open) return head.y
        var y: Int = head.y
        VFDLabScreen.ghostButton(fb, c, y, "SEE THEM ALL PLAY", action = { openGallery(ctx, "looks") })
        y += VFDW.ctrlH + VFDW.gap
        return VFDLabScreen.pickerRow(fb, c, y, w, "LOOK", value, action = {
            val options: List<Pair<Int, String>> = VFDLabScreen.indexed(list.map { it.name })
            VFDLabScreen.openPicker(ctx, "START FROM", options, selected) { picked ->
                if (picked >= 0 && picked < list.size) {
                    VFDLabScreen.setPacket(ctx, list[picked].hex, "Started from " + list[picked].name)
                }
            }
        })
    }

    private fun coloursSection(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, hex: String, c: Int,
                               top: Int, w: Int): Int {
        val head: Head = sectionHead(ctx, fb, L, m, hex, LabSummary.Section.colours, c, top, w, helpColours)
        if (!head.open) return head.y
        var y: Int = head.y
        val layouts: List<BandComposer.Layout> = BandComposer.Layout.values().toList()
        val cur: BandComposer.Colours? = BandComposer.colours(hex)
        var layoutName: String = BandComposer.Layout.none.label
        var selected: Int = layouts.indexOf(BandComposer.Layout.none)
        var have: List<Int> = emptyList()
        if (cur != null) {
            have = cur.colours
            val layout: BandComposer.Layout? = cur.layout
            if (layout != null) {
                layoutName = layout.label
                selected = layouts.indexOf(layout)
            } else {
                layoutName = "Custom · ${cur.colours.size} colour" + (if (cur.colours.size == 1) "" else "s")
                selected = -1
            }
        }
        val layoutOptions: List<Pair<Int, String>> = VFDLabScreen.indexed(layouts.map { it.label })
        val layoutSeed: List<Int> = if (have.isEmpty()) listOf(0x1B, 0x15, 0x19, 0x16, 0x04) else have
        val applyLayout: (Int) -> String? = { picked ->
            if (picked < 0 || picked >= layouts.size) null else BandComposer.settingColours(hex, layouts[picked], layoutSeed)
        }
        val layoutStep: LabStepper = VFDLabScreen.stepper(ctx, "Layout", layoutOptions, selected, applyLayout)
        y = VFDLabScreen.pickerRow(fb, c, y, w, "LAYOUT", layoutName, hint = layoutStep.hint,
                                   swipeLeft = layoutStep.left, swipeRight = layoutStep.right, action = {
            openOptionGallery(ctx, "Layout", hex, layoutOptions, apply = applyLayout)
        })
        if (cur == null) return y
        val custom: Map<Int, BandComposer.SlotRGB> = BandComposer.customColours(hex)
        var k = 0
        for (field in cur.step.fields) {
            if (field.kind != StepField.Kind.palette) continue
            if (k >= cur.colours.size) break
            val current: Int = cur.colours[k]
            val slot: String = cur.layout?.slotLabel(k) ?: field.label
            var value: String = "#" + hex2(current)
            val s: Int? = BandComposer.slotOfColour(hex, k)
            val rgb: BandComposer.SlotRGB? = if (s == null) null else custom[s]
            if (rgb != null) {
                value = "RGB #" + BandComposer.displayHex(rgb)
            }
            val stepStart: Int = cur.step.start
            val fieldOffset: Int = field.offset
            y = VFDLabScreen.pickerRow(fb, c, y, w, slot, value, action = {
                openGallery(ctx, "colour:$stepStart:$fieldOffset")
            })
            k += 1
        }
        return y
    }

    private fun motionSection(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, hex: String, c: Int,
                              top: Int, w: Int): Int {
        val head: Head = sectionHead(ctx, fb, L, m, hex, LabSummary.Section.motion, c, top, w, helpMotion)
        if (!head.open) return head.y
        var y: Int = head.y
        VFDLabScreen.ghostButton(fb, c, y, "SEE EVERY MOTION PLAY", action = { openGallery(ctx, "motions") })
        y += VFDW.ctrlH + VFDW.gap
        val motion: BandComposer.Motion = ctx.cached("lab.motion", hex) { BandComposer.motion(hex) }
        y = VFDLabScreen.pickerRow(fb, c, y, w, "MOTION", BandBlocks.motionName(motion), action = {
            openGallery(ctx, "motions")
        })
        y = scenesRows(ctx, fb, hex, c, y, w)
        y = storedRow(ctx, fb, hex, c, y, w)
        y = VFDLabEditors.longEffectRow(ctx, fb, hex, c, y, w)
        return motionFacts(ctx, fb, hex, c, y, w)
    }

    /** A stored effect was sent to the band or forgotten: keep the list and redo the verdicts. */
    fun storedChanged(ctx: VFDContext) {
        ctx.store.saveStoredEffects(BandStored.snapshot())
        invalidate()
    }

    /** STORED ON BAND: send this program to the band to keep (opcode 14), and call a kept one
     *  from any packet - an effect longer than one packet. */
    private fun storedRow(ctx: VFDContext, fb: VFDFrameBuffer, hex: String, c: Int, top: Int, w: Int): Int {
        var known = 0
        for (id in BandStored.ids) {
            if (BandStored.known(id) != null) known += 1
        }
        return VFDLabScreen.pickerRow(fb, c, top, w, "STORED ON BAND", if (known == 0) "NONE YET" else "$known KEPT",
                                      action = {
            val items: ArrayList<VFDMenuItem> = ArrayList()
            for (ln in VFDLabScreen.wrap("The band can keep 17 program bytes and run them later like a built-in. Store this effect, then build a new packet that USES it and adds more.", ctx.L.width - 8)) {
                items.add(VFDMenuItem(ln, enabled = false) {})
            }
            for (id in BandStored.ids) {
                val slot: Int = id
                val slotName: String = BandStored.name(slot)
                val name: String = VFDW.upper(slotName)
                items.add(VFDMenuItem(menuLabel(ctx, "SEND THIS TO THE BAND AS $name", "")) {
                    val program: ByteArray? = BandStored.program(hex)
                    val store: String? = if (program == null) null else BandStored.storePacket(program, slot)
                    if (program == null || store == null) {
                        VFDLabScreen.setPacketMessage(ctx, "Too long to store: the band keeps 17 program bytes (colours + motion, without the buzz)")
                    } else {
                        VFDLabScreen.transmit(ctx, store, "Store $slotName")
                        BandStored.remember(slot, program)
                        storedChanged(ctx)
                        VFDLabScreen.setPacketMessage(ctx, "$slotName sent to the band — now USE it in any packet")
                    }
                })
                if (BandStored.known(slot) != null) {
                    items.add(VFDMenuItem(menuLabel(ctx, "USE $name IN THIS PACKET", "")) {
                        VFDLabScreen.setPacket(ctx, BandStored.callPacket(hex, slot),
                                               "This packet now runs $slotName — add steps after it")
                    })
                    items.add(VFDMenuItem(menuLabel(ctx, "FORGET $name", "")) {
                        BandStored.remember(slot, null)
                        storedChanged(ctx)
                        VFDLabScreen.setPacketMessage(ctx, "$slotName forgotten by the app (the band keeps it until it is overwritten)")
                    })
                }
            }
            items.add(VFDMenuItem(menuLabel(ctx, "BUILD A LONG EFFECT (TWO PARTS)", "")) {
                VFDLabEditors.openSubPage(ctx, "longeffect")
            })
            ctx.menu("STORED ON BAND", items, selected = null)
        })
    }

    /** SCENES: a looping sequence of looks, each held for a while. One row per scene (its hold),
     *  its colours under it, and + ADD SCENE. */
    private fun scenesRows(ctx: VFDContext, fb: VFDFrameBuffer, hex: String, c: Int, top: Int, w: Int): Int {
        var y: Int = top
        val scenes: List<BandScenes.Scene>? = ctx.cached("lab.scenes", hex) { BandScenes.scenes(hex) }
        if (scenes == null) {
            VFDLabScreen.ghostButton(fb, c, y, "MAKE A SCENE SEQUENCE", action = {
                val next: String? = BandScenes.starting(hex)
                if (next != null) {
                    VFDLabScreen.setPacket(ctx, next, "Two scenes that take turns — set each one's colours and time below")
                } else {
                    VFDLabScreen.setPacketMessage(ctx, "These colours are too long for a sequence — pick a simpler layout first")
                }
            })
            return y + VFDW.ctrlH + VFDW.gap
        }
        val body: ByteArray = ctx.cached("lab.scenes.body", hex) { BandComposer.locate(hex)?.body ?: ByteArray(0) }
        for ((n, scene) in scenes.withIndex()) {
            val index: Int = n
            val last: Boolean = n == scenes.size - 1
            val holds: ArrayList<Pair<Int, String>> = ArrayList()
            for (h in BandScenes.holdOptions) {
                val real: Int = BandScenes.roundedHold(h, last)
                if (holds.none { it.first == real }) {
                    holds.add(real to ("Hold " + BandScenes.holdText(real)))
                }
            }
            val holdChoices: List<Pair<Int, String>> = holds
            val holdStep: LabStepper = VFDLabScreen.stepper(ctx, "Scene ${n + 1}", holdChoices, scene.hold) { picked ->
                if (index < 0 || index >= scenes.size) {
                    null
                } else {
                    val edit: MutableList<BandScenes.Scene> = scenes.toMutableList()
                    edit[index] = edit[index].copy(hold = picked)
                    BandScenes.setting(hex, edit)
                }
            }
            y = VFDLabScreen.pickerRow(fb, c, y, w, "SCENE ${n + 1} OF ${scenes.size}",
                                       "HOLD " + BandScenes.holdText(scene.hold), hint = holdStep.hint,
                                       swipeLeft = holdStep.left, swipeRight = holdStep.right, action = {
                val options: ArrayList<Pair<Int, String>> = ArrayList(holdChoices)
                if (scenes.size > 1) options.add(-1 to "Remove this scene")
                openOptionGallery(ctx, "Scene ${index + 1}", hex, options) { picked ->
                    val edit: MutableList<BandScenes.Scene> = scenes.toMutableList()
                    if (picked == -1) {
                        edit.removeAt(index)
                    } else {
                        edit[index] = edit[index].copy(hold = picked)
                    }
                    BandScenes.setting(hex, edit)
                }
            })
            val step: ProgramStep? = ctx.cached("lab.scenes.step.$n", hex) { BandScenes.colourStep(hex, n) }
            if (step != null) {
                val stepStart: Int = step.start
                for (field in step.fields) {
                    if (field.kind != StepField.Kind.palette) continue
                    val offset: Int = field.offset
                    val at: Int = stepStart + offset
                    val code: String = if (at < body.size) "#" + hex2(body[at].toInt() and 0x1F) else ""
                    y = VFDLabScreen.pickerRow(fb, c + 6, y, w - 6, field.label, code, action = {
                        openGallery(ctx, "colour:$stepStart:$offset")
                    })
                }
            }
        }
        VFDLabScreen.ghostButton(fb, c, y, "+ ADD SCENE", action = {
            val edit: MutableList<BandScenes.Scene> = scenes.toMutableList()
            val tail: BandScenes.Scene? = scenes.lastOrNull()
            if (tail != null) {
                edit.add(BandScenes.Scene(BandScenes.variation(tail.colour), tail.hold))
            }
            val next: String? = BandScenes.setting(hex, edit)
            if (next != null) {
                VFDLabScreen.setPacket(ctx, next, "Scene ${edit.size} added")
            } else {
                VFDLabScreen.setPacketMessage(ctx, "No room: a sequence is 19 bytes at most — use one-colour scenes for up to six")
            }
        })
        return y + VFDW.ctrlH + VFDW.gap
    }

    /** One timing picker: [kind]'s options, the current one named, applied through [change]. */
    private fun timingPicker(ctx: VFDContext, fb: VFDFrameBuffer, c: Int, y: Int, w: Int, label: String,
                             kind: StepField.Kind, current: Int, hex: String, timing: BandComposer.Timing,
                             change: (BandComposer.Timing, Int) -> BandComposer.Timing): Int {
        val options: ArrayList<Pair<Int, String>> = ArrayList()
        var value = ""
        for (o in BandComposer.options(StepField(0, kind, label))) {
            options.add(o.value to o.label)
            if (o.value == current) value = o.label
        }
        if (value.isEmpty()) {
            value = if (kind == StepField.Kind.startDelay) "After " + BandComposer.seconds(current * 20) else "$current"
        }
        val choices: List<Pair<Int, String>> = options
        val apply: (Int) -> String? = { picked -> BandComposer.settingTiming(hex, change(timing, picked)) }
        val step: LabStepper = VFDLabScreen.stepper(ctx, label, choices, current, apply)
        return VFDLabScreen.pickerRow(fb, c, y, w, label, value, hint = step.hint, swipeLeft = step.left,
                                      swipeRight = step.right, action = {
            openOptionGallery(ctx, label, hex, choices, apply = apply)
        })
    }

    private fun timingSection(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, hex: String, c: Int,
                              top: Int, w: Int): Int {
        val head: Head = sectionHead(ctx, fb, L, m, hex, LabSummary.Section.timing, c, top, w, helpTiming)
        if (!head.open) return head.y
        var y: Int = head.y
        val t: BandComposer.Timing = BandComposer.timing(hex) ?: return y
        y = timingPicker(ctx, fb, c, y, w, "SPEED", StepField.Kind.speed, t.speed, hex, t) { x, v -> x.copy(speed = v) }
        y = timingPicker(ctx, fb, c, y, w, "PLAYS", StepField.Kind.repeats, t.repeats, hex, t) { x, v -> x.copy(repeats = v) }
        y = timingPicker(ctx, fb, c, y, w, "FADE", StepField.Kind.fade, t.fade, hex, t) { x, v -> x.copy(fade = v) }
        y = timingPicker(ctx, fb, c, y, w, "START", StepField.Kind.startDelay, t.startDelay, hex, t) { x, v ->
            x.copy(startDelay = v)
        }
        y = timingPicker(ctx, fb, c, y, w, "HOLD", StepField.Kind.hold, t.hold, hex, t) { x, v -> x.copy(hold = v) }
        return VFDLabScreen.note(fb, c, y + 1, w, VFDW.upper(t.summary), VFDInk.dim)
    }

    private fun buzzSection(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, hex: String, c: Int,
                            top: Int, w: Int): Int {
        val head: Head = sectionHead(ctx, fb, L, m, hex, LabSummary.Section.buzz, c, top, w, helpBuzz)
        if (!head.open) return head.y
        var y: Int = head.y
        val current: Int = facts(ctx, hex).buzz
        val buzzChoices: List<Pair<Int, String>> = BandBlocks.buzzOptions
        val buzzStep: LabStepper = VFDLabScreen.stepper(ctx, "Buzz", buzzChoices, current) { picked ->
            // The phone plays the pattern as it is stepped to, pulse for pulse.
            BandBuzzPlayer.play(ctx.context, picked)
            BandComposer.settingBuzz(hex, picked)
        }
        y = VFDLabScreen.pickerRow(fb, c, y, w, "BUZZ", BandBlocks.buzzLabel(current), hint = buzzStep.hint,
                                   swipeLeft = buzzStep.left, swipeRight = buzzStep.right, action = {
            VFDLabScreen.openPicker(ctx, "BUZZ", buzzChoices, current) { picked ->
                // The phone plays the pattern as it is picked, pulse for pulse.
                BandBuzzPlayer.play(ctx.context, picked)
                VFDLabScreen.setPacket(ctx, BandComposer.settingBuzz(hex, picked))
            }
        })
        if (current in 1..11) {
            VFDLabScreen.ghostButton(fb, c, y, "FEEL THIS BUZZ ON THE PHONE", action = {
                BandBuzzPlayer.play(ctx.context, current)
            })
            y += VFDW.ctrlH + VFDW.gap
        }
        return y
    }

    private class Reach(val dbm: Int?, val wake: Map<BandComposer.WakeField, Int>, val channel: Int)

    private fun reachSection(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, hex: String, c: Int,
                             top: Int, w: Int): Int {
        val head: Head = sectionHead(ctx, fb, L, m, hex, LabSummary.Section.reach, c, top, w, helpReach)
        if (!head.open) return head.y
        var y: Int = head.y
        val reach: Reach = ctx.cached("lab.reach", hex) {
            val wake: HashMap<BandComposer.WakeField, Int> = HashMap()
            for (f in BandComposer.WakeField.values()) {
                wake[f] = BandComposer.wakeValue(hex, f) ?: 0
            }
            Reach(BandComposer.rangeDbm(hex), wake, BandComposer.channel(hex))
        }
        // RANGE: how strong the signal must be (the wake record's strength byte).
        val dbm: Int? = reach.dbm
        val ranges: ArrayList<Pair<Int, String>> = ArrayList()
        ranges.add(0 to "No wake record")
        for (o in BandComposer.rangeOptions) ranges.add(o.dbm to o.label)
        var rangeName = "No wake record"
        if (dbm != null) {
            rangeName = "$dbm dBm"
            for (o in BandComposer.rangeOptions) {
                if (o.dbm == dbm) rangeName = o.label
            }
        }
        y = VFDLabScreen.pickerRow(fb, c, y, w, "RANGE", rangeName, action = {
            VFDLabScreen.openPicker(ctx, "RANGE", ranges, dbm ?: 0) { picked ->
                VFDLabScreen.setPacket(ctx, BandComposer.settingRange(hex, if (picked == 0) null else picked))
            }
        })
        if (dbm != null) {
            for (field in BandComposer.WakeField.values()) {
                val f: BandComposer.WakeField = field
                val now: Int = reach.wake[f] ?: 0
                val options: List<Pair<Int, String>> = f.options.map { it.value to it.label }
                y = VFDLabScreen.pickerRow(fb, c, y, w, f.label, VFDLabScreen.optionName(options, now), action = {
                    VFDLabScreen.openPicker(ctx, f.label, options, now) { picked ->
                        VFDLabScreen.setPacket(ctx, BandComposer.settingWake(hex, f, picked))
                    }
                })
            }
        }
        // REPEAT GUARD: the zero-length E0…E3 marker.
        val channel: Int = reach.channel
        val channels: List<Pair<Int, String>> =
            listOf(0 to "None", 1 to "Marker E1", 2 to "Marker E2", 3 to "Marker E3", 4 to "Marker E0")
        y = VFDLabScreen.pickerRow(fb, c, y, w, "REPEAT GUARD", VFDLabScreen.optionName(channels, channel), action = {
            VFDLabScreen.openPicker(ctx, "REPEAT GUARD", channels, channel) { picked ->
                VFDLabScreen.setPacket(ctx, BandComposer.settingChannel(hex, picked))
            }
        })
        return y
    }

    /** The program as the band reads it: one boxed row per step (its bytes, what it is, what it
     *  does). A tap opens the step's menu. */
    private fun stepsSection(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, f: Facts, hex: String,
                             c: Int, top: Int, w: Int): Int {
        val head: Head = sectionHead(ctx, fb, L, m, hex, LabSummary.Section.steps, c, top, w, helpSteps)
        if (!head.open) return head.y
        var y: Int = head.y
        val hexW: Int = VFDText.width("00000000") + 2
        val tx: Int = c + 4 + hexW + 6
        val tw: Int = c + w - tx - 4
        for ((index, step) in f.steps.withIndex()) {
            val shown: String = if (step.hex.isEmpty()) "—" else VFDLabScreen.fitMiddle(step.hex, hexW)
            var lines: List<String> = VFDLabScreen.wrapLines(step.detail, tw, maxLines = 3)
            if (lines.isEmpty()) lines = listOf("")
            val h: Int = 3 + VFDW.line + (lines.size - 1) * VFDW.line + 7 + 3
            if (VFDLabScreen.rowVisible(fb, y, h)) {
                fb.box(c, y, w, h, VFDInk.dim)
                fb.text(c + 4, y + 3, shown, VFDSize.small, VFDInk.text)
                fb.textFit(tx, y + 3, VFDW.upper(step.title), tw, VFDSize.small, VFDInk.highlight)
                var r: Int = y + 3 + VFDW.line
                for (ln in lines) {
                    fb.text(tx, r, ln, VFDSize.small, VFDInk.dim)
                    r += VFDW.line
                }
                val at: Int = index
                VFDW.tap(fb, c, y, w, h, "step:$index", action = { stepMenu(ctx, hex, at) })
            }
            y += h + 2
        }
        return y + VFDW.gap
    }

    /** ADD A STEP and, after a change, UNDO. */
    private fun composerActions(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, hex: String, c: Int,
                                y: Int, w: Int): Int {
        var x: Int = c
        if (facts(ctx, hex).hasEffect) {
            val lab = "ADD A STEP"
            val bw: Int = VFDText.width(lab) + 12
            VFDW.button(fb, L, c, y, bw, lab, action = { addStepMenu(ctx, hex) })
            x = c + bw + 4
        }
        val before: String = m.undoHex
        if (before.isNotEmpty() && before != hex) {
            x = VFDLabScreen.ghostButton(fb, x, y, "UNDO", action = { VFDLabScreen.undoPacket(ctx) }) + 4
        }
        var row: Int = y
        if (facts(ctx, hex).hasEffect) {
            // Android only: the iPhone offers MORE LIKE THIS on its IMAGINE tab.
            val lab = "MORE LIKE THIS"
            if (x > c && x + VFDText.width(lab) + 12 > c + w) {
                x = c
                row += VFDW.ctrlH + VFDW.gap
            }
            VFDLabScreen.ghostButton(fb, x, row, lab, action = { openVariations(ctx, hex) })
        }
        return row + VFDW.ctrlH + VFDW.gap
    }

    /** How many variations MORE LIKE THIS makes (as the iPhone's). */
    private const val variationCount: Int = 12

    /** MORE LIKE THIS: variations of the Lab's packet (BandVariations) as a gallery of live band
     *  faces, each named after what changed; a tap takes one as the Lab's packet. */
    private fun openVariations(ctx: VFDContext, hex: String) {
        val made: List<BandVariations.Made> = BandVariations.of(hex, variationCount)
        if (made.isEmpty()) {
            VFDLabScreen.setPacketMessage(ctx, "Nothing to vary in this packet")
            return
        }
        val options: List<Pair<Int, String>> = made.mapIndexed { i, v -> i to v.label }
        openOptionGallery(ctx, "More like this", hex, options,
                          note = "Variations of this packet. Tap one to take it; UNDO brings this one back.",
                          extras = listOf(Extra("MAKE NEW ONES") { openVariations(ctx, hex) })) { k ->
            made.getOrNull(k)?.hex
        }
    }

    private fun addStepMenu(ctx: VFDContext, hex: String) {
        val items: ArrayList<VFDMenuItem> = ArrayList()
        for (choice in BandBlocks.addableSteps) {
            val bytes: ByteArray = choice.bytes
            val name: String = choice.name
            items.add(VFDMenuItem(menuLabel(ctx, name, "")) {
                val next: String? = BandComposer.appendingStep(hex, bytes)
                if (next != null) {
                    VFDLabScreen.setPacket(ctx, next, "Added $name")
                } else {
                    VFDLabScreen.setPacketMessage(ctx, "No room for another step (31 bytes at most)")
                }
            })
        }
        ctx.menu("ADD A STEP", items, selected = null)
    }

    /** The step's current form in [hex] (steps are found again by position after every edit). */
    private fun stepAt(hex: String, index: Int): ProgramStep? = BandComposer.steps(hex).getOrNull(index)

    /** Rows of a field's menu and which of them is the current value (an index into [items]). */
    private class MenuRows(val items: List<VFDMenuItem>, val current: Int?)

    private fun promptByte(ctx: VFDContext, title: String, message: String, now: Int, done: (Int, String) -> Unit) {
        ctx.prompt(VFDW.upper(title), message, text = hex2(maxOf(0, now)), keyboard = VFDKeyboard.hex) { typed ->
            val digits: String = hexDigits(typed).take(2)
            val value: Int? = if (digits.length == 2) digits.toIntOrNull(16) else null
            if (value != null) done(value, digits)
        }
    }

    /** A step's menu: what it is now, then each part it has (one part: its choices directly),
     *  TYPE ITS BYTES, REMOVE. */
    private fun stepMenu(ctx: VFDContext, hex: String, index: Int) {
        val step: ProgramStep = stepAt(hex, index) ?: return
        val items: ArrayList<VFDMenuItem> = ArrayList()
        var selected: Int? = null
        items.add(VFDMenuItem(menuLabel(ctx, "NOW " + step.hex.ifEmpty { "—" } + " · " + step.detail, ""),
                              enabled = false) {})
        val only: StepField? = step.fields.firstOrNull()
        if (step.fields.size == 1 && only != null && only.kind != StepField.Kind.value &&
            only.kind != StepField.Kind.palette) {
            val rows: MenuRows = stepFieldRows(ctx, hex, step, only)
            val cur: Int? = rows.current
            if (cur != null) selected = items.size + cur
            items.addAll(rows.items)
        } else {
            for (field in step.fields) {
                val f: StepField = field
                val v: Int = BandComposer.value(hex, step, f) ?: 0
                var caption: String = hex2(v)
                var swatch: VFDRGB? = null
                for (o in BandComposer.options(f)) {
                    if (o.value == v) caption = o.label
                }
                val pid: Int? = f.param
                if (pid != null) caption = BandParams.valueText(pid, v)
                if (f.kind == StepField.Kind.palette) swatch = VFDColors.labSwatch(v)
                val label: String = menuLabel(ctx, f.label + ": " + caption, " →", swatch = swatch != null)
                items.add(VFDMenuItem(label, rgb = swatch) { stepFieldMenu(ctx, hex, index, f) })
            }
        }
        if (step.length > 0) {
            items.add(VFDMenuItem(menuLabel(ctx, "TYPE ITS BYTES…", "")) {
                ctx.prompt(VFDW.upper(step.title), "Hex bytes for this step. The band's verdict updates at once.",
                           text = step.hex, keyboard = VFDKeyboard.hex) { typed ->
                    val digits: String = hexDigits(typed)
                    if (digits.isNotEmpty() && digits.length % 2 == 0) {
                        val bytes: ByteArray = hexBytes(digits)
                        if (bytes.isNotEmpty()) {
                            val next: String? = BandComposer.replacingStep(hex, step, bytes)
                            if (next != null) {
                                VFDLabScreen.setPacket(ctx, next)
                            } else {
                                VFDLabScreen.setPacketMessage(ctx, "That does not fit (31 bytes at most)")
                            }
                        }
                    }
                }
            })
        }
        if (step.start >= 2 && step.length > 0) {
            items.add(VFDMenuItem("REMOVE THIS STEP", destructive = true) {
                VFDLabScreen.setPacket(ctx, BandComposer.removingStep(hex, step), "Removed " + step.title)
            })
        }
        ctx.menu(VFDW.upper(step.title), items, selected = selected)
    }

    /** Plain hex digits (an even count) as bytes. */
    private fun hexBytes(digits: String): ByteArray {
        val out = ByteArray(digits.length / 2)
        for (i in out.indices) {
            out[i] = (digits.substring(2 * i, 2 * i + 2).toIntOrNull(16) ?: return ByteArray(0)).toByte()
        }
        return out
    }

    /** One part of a step: its choices (a colour with its swatch, the current one ticked), or a
     *  prompt for a plain value. */
    private fun stepFieldMenu(ctx: VFDContext, hex: String, index: Int, field: StepField) {
        val step: ProgramStep = stepAt(hex, index) ?: return
        if (field.kind == StepField.Kind.palette) {
            openGallery(ctx, "colour:${step.start}:${field.offset}")
            return
        }
        val fieldOptions: List<BandComposer.Option> = BandComposer.options(field)
        val typeByte: () -> Unit = {
            promptByte(ctx, field.label, "One byte, two hex digits (00–FF).", BandComposer.value(hex, step, field) ?: 0) { value, _ ->
                VFDLabScreen.setPacket(ctx, BandComposer.setting(hex, step, field, value))
            }
        }
        if (field.kind == StepField.Kind.value && field.param != null && fieldOptions.isNotEmpty()) {
            openOptionGallery(ctx, field.label, hex, fieldOptions.map { it.value to it.label },
                              extras = listOf(Extra("TYPE A BYTE…", typeByte))) { value ->
                BandComposer.setting(hex, step, field, value)
            }
            return
        }
        if (field.kind == StepField.Kind.value) {
            typeByte()
            return
        }
        if (fieldOptions.isEmpty() || field.kind == StepField.Kind.buzz) {
            // A buzz cannot be shown as lights: it stays a list.
            val rows: MenuRows = stepFieldRows(ctx, hex, step, field)
            val items: ArrayList<VFDMenuItem> = ArrayList(rows.items)
            items.add(VFDMenuItem("← BACK") { stepMenu(ctx, hex, index) })
            ctx.menu(VFDW.upper(step.title + " · " + field.label), items, selected = rows.current)
            return
        }
        openOptionGallery(ctx, step.title + " · " + field.label, hex, fieldOptions.map { it.value to it.label }) { value ->
            BandComposer.setting(hex, step, field, value)
        }
    }

    private fun stepFieldRows(ctx: VFDContext, hex: String, step: ProgramStep, field: StepField): MenuRows {
        val now: Int = BandComposer.value(hex, step, field) ?: -1
        val items: ArrayList<VFDMenuItem> = ArrayList()
        var current: Int? = null
        for (o in BandComposer.options(field)) {
            val isCurrent: Boolean = o.value == now
            if (isCurrent && current == null) current = items.size
            val swatch: VFDRGB? = if (field.kind == StepField.Kind.palette) VFDColors.labSwatch(o.value) else null
            val label: String = menuLabel(ctx, o.label, if (isCurrent) " ✓" else "", swatch = swatch != null)
            val value: Int = o.value
            items.add(VFDMenuItem(label, rgb = swatch) {
                if (field.kind == StepField.Kind.buzz) {
                    BandBuzzPlayer.play(ctx.context, value)
                }
                VFDLabScreen.setPacket(ctx, BandComposer.setting(hex, step, field, value))
            })
        }
        return MenuRows(items, current)
    }

    private class PreviewParts(val text: String, val colours: List<Int>?)

    /** The preview's text column for a packet with an effect: the band's verdict, what it is made
     *  of, the buzz, the colours. */
    fun composerPreviewLines(ctx: VFDContext, hex: String, tw: Int, time: Double): List<LabLine> {
        val f: Facts = facts(ctx, hex)
        val out: ArrayList<LabLine> = ArrayList()
        out.add(LabLine("TAP BAND TO SEND", VFDInk.dim, emptyList(), false))
        val bad: Boolean = f.check.level == BandCheck.Level.bad
        for (ln in VFDLabScreen.wrapLines(VFDW.upper(f.check.headline), tw, maxLines = 2)) {
            out.add(LabLine(ln, if (bad) VFDInk.alarm else VFDInk.highlight, emptyList(), false))
        }
        val parts: PreviewParts = ctx.cached("lab.preview.parts", hex) {
            val cur: BandComposer.Colours? = BandComposer.colours(hex)
            val layout: String = cur?.layout?.label ?: (if (cur == null) "Own colours" else "Custom colours")
            PreviewParts(layout + " · " + BandBlocks.motionName(BandComposer.motion(hex)), cur?.colours)
        }
        for (ln in VFDLabScreen.wrapLines(VFDW.upper(parts.text), tw, maxLines = 2)) {
            out.add(LabLine(ln, VFDInk.dim, emptyList(), false))
        }
        if (f.buzz > 0) {
            val on: Boolean = VFDColors.buzzOn(time)
            out.add(LabLine(VFDW.upper(BandBlocks.buzzLabel(f.buzz)), if (on) VFDInk.highlight else VFDInk.dim,
                            emptyList(), false))
        }
        val colours: List<Int>? = parts.colours
        if (colours != null) {
            val items: ArrayList<LabLegend> = ArrayList()
            val seen: HashSet<Int> = HashSet()
            for (idx in colours) {
                if (!seen.add(idx)) continue
                val name: String = VFDW.upper(StarlightColors.nameFor(idx))
                items.add(LabLegend(if (idx == 0x1D) null else VFDColors.labSwatch(idx), name))
            }
            if (items.isNotEmpty()) {
                out.add(LabLine("", VFDInk.text, items, true))
            }
        }
        return out
    }

    // MARK: - Gallery (live band faces to pick from)

    /** A button over an option gallery's tiles. */
    internal class Extra(val label: String, val action: () -> Unit)

    /** A picker shown as live band faces: one tile per choice, each playing the packet with that
     *  choice made. Built once when it opens. */
    private object OptionGallery {
        var title: String = ""
        var note: String = ""
        var tiles: List<Start> = emptyList()
        var messages: List<String> = emptyList()
        var extras: List<Extra> = emptyList()
        /** A 00...7F value to drag: its reading at any position and what to do on release. */
        var sliderText: ((Int) -> String)? = null
        var sliderValue: Int = 0
        var sliderCommit: ((Int) -> Unit)? = null
    }

    /** Open a picker as a gallery: every option is a tile that plays [hex] with the option applied.
     *  Options that do not fit in the packet are left out. */
    @Suppress("UNUSED_PARAMETER")
    fun openOptionGallery(ctx: VFDContext, title: String, hex: String, options: List<Pair<Int, String>>,
                          note: String = "", extras: List<Extra> = emptyList(), apply: (Int) -> String?) {
        val g = OptionGallery
        g.title = VFDW.upper(title)
        g.note = note
        g.extras = extras
        g.sliderText = null
        g.sliderCommit = null
        val tiles: ArrayList<Start> = ArrayList()
        val messages: ArrayList<String> = ArrayList()
        for (o in options) {
            val made: String = apply(o.first) ?: continue
            tiles.add(Start(o.second, HexUtils.canonicalHex(made).uppercase()))
            messages.add(title + ": " + o.second)
        }
        g.tiles = tiles
        g.messages = messages
        openGallery(ctx, "options")
    }

    /** Give the open option gallery a 00…7F bar to drag. */
    private fun optionSlider(value: Int, text: (Int) -> String, commit: (Int) -> Unit) {
        val g = OptionGallery
        g.sliderValue = value
        g.sliderText = text
        g.sliderCommit = commit
    }

    fun openGallery(ctx: VFDContext, kind: String) {
        VFDLabScreen.labUI(ctx).setString(Keys.gallery, kind)
    }

    private var tilesKey: String = ""
    private var tilesList: List<Start> = emptyList()

    /** The gallery's tiles: the starting looks, or this packet with each motion applied. */
    private fun galleryTiles(kind: String, hex: String, extended: Boolean): List<Start> {
        val key: String = kind + "|" + hex + "|" + (if (extended) "x" else "s")
        if (tilesKey == key) return tilesList
        val out: ArrayList<Start> = ArrayList()
        if (kind == "motions") {
            for (ch in BandBlocks.motions) {
                val h: String = BandComposer.settingMotion(hex, ch.motion) ?: continue
                var own = false
                val motion: BandComposer.Motion = ch.motion
                if (motion is BandComposer.Motion.builtIn) {
                    own = !(BandBlocks.builtIn(motion.id)?.usesColours ?: true)
                }
                out.add(Start(if (own) ch.name + " (own colours)" else ch.name, HexUtils.canonicalHex(h).uppercase()))
            }
        } else {
            out.addAll(startList)
        }
        tilesKey = key
        tilesList = out
        return out
    }

    private val quickColours: List<String> = listOf(
        "FF0000", "FF4000", "FF8800", "FFD000", "80FF00", "00FF60", "00FFD0", "0090FF", "4020FF", "A000FF",
        "FF00C0", "FF6090", "FFB0A0", "FFFFFF", "606060",
    )

    /** A slot colour as the screen colour the band shows for it. */
    fun slotColour(c: BandComposer.SlotRGB): VFDRGB {
        val d: Triple<Double, Double, Double> = BandComposer.led(c).display()
        return VFDColors.rgb(d.first, d.second, d.third)
    }

    private class ColourTarget(
        val step: ProgramStep?,
        val field: StepField?,
        /** The colour slot this byte fills, when it is the leading colour step. */
        val slot: Int?,
        val customNow: BandComposer.SlotRGB?,
        val current: Int,
        val quick: List<Pair<String, BandComposer.SlotRGB>>,
    )

    private fun colourTarget(ctx: VFDContext, hex: String, kind: String): ColourTarget {
        return ctx.cached("lab.colour.target", "$hex|$kind") {
            val parts: List<String> = kind.split(":")
            val stepStart: Int = parts.getOrNull(1)?.toIntOrNull() ?: -1
            val fieldOffset: Int = parts.getOrNull(2)?.toIntOrNull() ?: -1
            var target: ProgramStep? = null
            var field: StepField? = null
            for (s in facts(ctx, hex).steps) {
                if (s.start != stepStart) continue
                target = s
                for (f in s.fields) {
                    if (f.offset == fieldOffset && f.kind == StepField.Kind.palette) field = f
                }
            }
            var slot: Int? = null
            var customNow: BandComposer.SlotRGB? = null
            var current: Int = -1
            val step: ProgramStep? = target
            val which: StepField? = field
            if (step != null && which != null) {
                // The colour slot this byte fills, when it is the leading colour step: ANY COLOUR
                // goes there.
                val lead: BandComposer.Colours? = BandComposer.colours(hex)
                if (lead != null && lead.step.start == step.start) {
                    var k = 0
                    for (f in step.fields) {
                        if (f.kind != StepField.Kind.palette) continue
                        if (f.offset == which.offset) slot = BandComposer.slotOfColour(hex, k)
                        k += 1
                    }
                }
                val s: Int? = slot
                customNow = if (s == null) null else BandComposer.customColours(hex)[s]
                current = if (customNow == null) (BandComposer.value(hex, step, which) ?: -1) else -1
            }
            val quick: ArrayList<Pair<String, BandComposer.SlotRGB>> = ArrayList()
            for (q in quickColours + "200800") {
                val rgb: BandComposer.SlotRGB = BandComposer.slotRGB(q) ?: continue
                quick.add(q to rgb)
            }
            ColourTarget(step, which, slot, customNow, current, quick)
        }
    }

    private val slotScreenColours: HashMap<BandComposer.SlotRGB, VFDRGB> = HashMap()

    /** [slotColour], remembered (it runs the engine). */
    fun slotColourCached(c: BandComposer.SlotRGB): VFDRGB {
        val have: VFDRGB? = slotScreenColours[c]
        if (have != null) return have
        if (slotScreenColours.size > 400) slotScreenColours.clear()
        val made: VFDRGB = slotColour(c)
        slotScreenColours[c] = made
        return made
    }

    /** The colour grid: the band's 32 palette entries as blocks in their true colour with their
     *  hex code, 8 to a row. A tap sets the colour byte the grid was opened for. */
    private fun colourPage(ctx: VFDContext, fb: VFDFrameBuffer, m: LabModel, kind: String, c: Int, top: Int,
                           w: Int): Int {
        val hex: String = HexUtils.canonicalHex(m.built).uppercase()
        val ui: VFDUIState = m.ui
        var y: Int = top
        val backEnd: Int = VFDLabScreen.ghostButton(fb, c, y, "← BACK", action = { ui.setString(Keys.gallery, "") })
        fb.textFit(backEnd + 6, y + VFDW.ctrlText, "PICK A COLOUR", c + w - backEnd - 6, VFDSize.small, VFDInk.highlight)
        y += VFDW.ctrlH + VFDW.gap + 2
        val t: ColourTarget = colourTarget(ctx, hex, kind)
        val step: ProgramStep? = t.step
        val which: StepField? = t.field
        if (step == null || which == null) {
            return VFDLabScreen.note(fb, c, y, w, "That colour is no longer in the packet.")
        }
        val slot: Int? = t.slot
        val customNow: BandComposer.SlotRGB? = t.customNow
        val current: Int = t.current
        val cols = 8
        val gap = 3
        val bw: Int = (w - (cols - 1) * gap) / cols
        val bh: Int = bw + 10
        for (i in 0 until 32) {
            val x: Int = c + (i % cols) * (bw + gap)
            val ty: Int = y + (i / cols) * (bh + gap)
            val code: String = hex2(i)
            if (i == 0x1D) {
                fb.box(x, ty, bw, bw, VFDInk.dim)
            } else if (i == 0x1E || i == 0x1F) {
                fb.box(x, ty, bw, bw, VFDInk.text)
                val mark: String = if (i == 0x1E) "OWN" else "RND"
                fb.textFit(x + 2, ty + (bw - 7) / 2, mark, bw - 4, VFDSize.small, VFDInk.text)
            } else {
                fb.fill(x, ty, bw, bw, fb.rgb(VFDColors.labSwatch(i)))
            }
            if (i == current) {
                fb.box(x - 1, ty - 1, bw + 2, bh + 1, VFDInk.highlight)
            }
            fb.text(VFDW.cx(x, bw, code), ty + bw + 2, code, VFDSize.small,
                    if (i == current) VFDInk.highlight else VFDInk.text)
            val picked: Int = i
            VFDW.tap(fb, x, ty, bw, bh, "colour:$i", action = {
                ui.setString(Keys.gallery, "")
                // A palette colour replaces an any-colour value on the same slot.
                var base: String = hex
                if (slot != null && customNow != null) {
                    base = BandComposer.settingCustomColour(hex, slot, null) ?: hex
                }
                VFDLabScreen.setPacket(ctx, BandComposer.setting(base, step, which, picked))
            })
        }
        y += 4 * (bh + gap) + VFDW.gap
        val target: Int = slot ?: return y
        // ANY COLOUR: an RGB outside the palette, written straight into the colour slot.
        val nowHex: String = if (customNow == null) "" else ctx.cached("lab.colour.now", customNow) {
            BandComposer.displayHex(customNow)
        }
        val applyAny: (BandComposer.SlotRGB, String) -> Unit = { rgb, said ->
            ui.setString(Keys.gallery, "")
            val next: String? = BandComposer.settingCustomColour(hex, target, rgb)
            if (next != null) {
                VFDLabScreen.setPacket(ctx, next, said)
            } else {
                VFDLabScreen.setPacketMessage(ctx, "No room left in the packet for an RGB colour — remove a step first")
            }
        }
        y = VFDLabScreen.pickerRow(fb, c, y, w, "ANY COLOUR", if (nowHex.isEmpty()) "TYPE RRGGBB" else "#$nowHex",
                                   action = {
            ctx.prompt("ANY COLOUR", "Six hex digits, RRGGBB — like FF8800. The band shows the nearest it can.",
                       text = nowHex, keyboard = VFDKeyboard.hex) { typed ->
                val rgb: BandComposer.SlotRGB? = BandComposer.slotRGB(typed)
                if (rgb == null) {
                    VFDLabScreen.setPacketMessage(ctx, "A colour is six hex digits, like FF8800")
                } else {
                    applyAny(rgb, "Any colour #" + BandComposer.displayHex(rgb))
                }
            }
        })
        val qh: Int = bw
        for ((i, pair) in t.quick.withIndex()) {
            val x: Int = c + (i % cols) * (bw + gap)
            val ty: Int = y + (i / cols) * (qh + gap)
            val q: String = pair.first
            val rgb: BandComposer.SlotRGB = pair.second
            fb.fill(x, ty, bw, qh, fb.rgb(slotColourCached(rgb)))
            if (customNow == rgb) fb.box(x - 1, ty - 1, bw + 2, qh + 2, VFDInk.highlight)
            VFDW.tap(fb, x, ty, bw, qh, "anycolour:$i", action = { applyAny(rgb, "Any colour #$q") })
        }
        return y + ((t.quick.size + cols - 1) / cols) * (qh + gap) + VFDW.gap
    }

    /** A gallery tile's face is 29 cells square. */
    private const val tileFace: Int = 29

    /** The ticker of a tile whose name does not fit: cells a second. */
    private const val tickerSpeed: Double = 18.0

    /** How far a ticker of [labelWidth] cells has run at [time]: 0 until period - 1, where the
     *  period is the label and a 14-cell gap. */
    internal fun tickerShift(time: Double, labelWidth: Int): Int {
        val period: Int = labelWidth + 14
        if (period <= 0 || time.isNaN() || time.isInfinite()) return 0
        return Math.floorMod((time * tickerSpeed).toLong(), period.toLong()).toInt()
    }

    /** The whole body while a gallery is open: ← BACK, then a grid of tiles, each a small band face
     *  playing its packet and its name. A tap takes the tile. */
    fun galleryPage(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, kind: String, c: Int, top: Int,
                    w: Int): Int {
        if (kind.startsWith("colour:")) return colourPage(ctx, fb, m, kind, c, top, w)
        if (kind == "longeffect") return VFDLabEditors.longEffectPage(ctx, fb, L, m, c, top, w)
        if (kind == VFDLabPinned.compareKind) return VFDLabPinned.comparePage(ctx, fb, L, m, c, top, w)
        if (kind.startsWith("gradcolour:")) return VFDLabEditors.gradientColourPage(ctx, fb, m, kind, c, top, w)
        if (kind.startsWith("gradstrips:")) return VFDLabEditors.gradientStripsPage(ctx, fb, m, kind, c, top, w)
        val hex: String = HexUtils.canonicalHex(m.built).uppercase()
        val ui: VFDUIState = m.ui
        var y: Int = top
        val backEnd: Int = VFDLabScreen.ghostButton(fb, c, y, "← BACK", action = { ui.setString(Keys.gallery, "") })
        val og = OptionGallery
        val isOptions: Boolean = kind == "options"
        val title: String = if (isOptions) {
            og.title + " — TAP ONE"
        } else if (kind == "motions") {
            "MOTION — TAP ONE"
        } else {
            "START FROM — TAP ONE"
        }
        fb.textFit(backEnd + 6, y + VFDW.ctrlText, title, c + w - backEnd - 6, VFDSize.small, VFDInk.highlight)
        y += VFDW.ctrlH + VFDW.gap + 2
        if (isOptions) {
            if (og.note.isNotEmpty()) y = VFDLabScreen.note(fb, c, y, w, og.note)
            val reading: ((Int) -> String)? = og.sliderText
            val commit: ((Int) -> Unit)? = og.sliderCommit
            if (reading != null && commit != null) {
                // Drag the bar; the value is applied when the finger lifts.
                val dragging: Boolean = ui.bool(Keys.optSliderDrag)
                val shown: Int = if (dragging) ui.int(Keys.optSliderValue) else og.sliderValue
                fb.textFit(c, y, VFDW.upper("SLIDE: " + reading(shown)), w, VFDSize.small, VFDInk.highlight)
                y += VFDW.labelH
                val frac: Double = maxOf(0, minOf(0x7F, shown)).toDouble() / 127.0
                fb.ledBar(c, y, w, frac, marker = true, zone = Pair(0.0, frac))
                fb.tap(c, y - 6, w, VFDW.tapRows, "slider:OPTION:bar", drag = { fraction: Double, ended: Boolean ->
                    val v: Int = maxOf(0, minOf(0x7F, (minOf(maxOf(fraction, 0.0), 1.0) * 127.0).roundToInt()))
                    if (ended) {
                        ui.setBool(Keys.optSliderDrag, false)
                        commit(v)
                    } else {
                        ui.setInt(Keys.optSliderValue, v)
                        ui.setBool(Keys.optSliderDrag, true)
                    }
                })
                y += VFDFrameBuffer.ledBarH + 3 + VFDW.gap
            }
            for (extra in og.extras) {
                val run: () -> Unit = extra.action
                VFDLabScreen.ghostButton(fb, c, y, extra.label, action = {
                    ui.setString(Keys.gallery, "")
                    run()
                })
                y += VFDW.ctrlH + VFDW.gap
            }
        }
        val tiles: List<Start> = if (isOptions) og.tiles else galleryTiles(kind, hex, m.extended)
        val face: Int = tileFace
        val cols: Int = maxOf(2, minOf(4, w / 62))
        val gap = 4
        val tileW: Int = (w - (cols - 1) * gap) / cols
        val tileH: Int = 4 + face + 3 + 2 * VFDW.line + 2
        for ((index, tile) in tiles.withIndex()) {
            val col: Int = index % cols
            val row: Int = index / cols
            val x: Int = c + col * (tileW + gap)
            val ty: Int = y + row * (tileH + gap)
            // Only the tiles on screen are drawn and animated.
            if (!VFDLabScreen.rowVisible(fb, ty, tileH)) continue
            val selected: Boolean = tile.hex == hex
            fb.box(x, ty, tileW, tileH, if (selected) VFDInk.highlight else VFDInk.dim)
            val fx: Int = x + (tileW - face) / 2
            val fy: Int = ty + 4
            // The same face as the big one at the top, at tile size.
            VFDLabFaces.smallFace(fb, fx, fy, VFDLabFaces.leds(tile.hex, ctx.time), face)
            // The name on one line; a name wider than the tile runs past as a ticker.
            val label: String = VFDW.upper(tile.name)
            val ink: Int = if (selected) VFDInk.highlight else VFDInk.text
            val room: Int = tileW - 6
            val r: Int = fy + face + 3 + VFDW.line / 2
            val lw: Int = VFDText.width(label)
            if (lw <= room) {
                fb.text(x + 3 + (room - lw) / 2, r, label, VFDSize.small, ink)
            } else {
                val period: Int = lw + 14
                val shift: Int = tickerShift(ctx.time, lw)
                fb.pushClip(x + 3, r - 1, room, VFDW.line + 1)
                fb.text(x + 3 - shift, r, label, VFDSize.small, ink)
                fb.text(x + 3 - shift + period, r, label, VFDSize.small, ink)
                fb.popClip()
            }
            val picked: Start = tile
            val said: String = if (isOptions && index < og.messages.size) {
                og.messages[index]
            } else if (kind == "motions") {
                "Motion: " + picked.name
            } else {
                "Started from " + picked.name
            }
            VFDW.tap(fb, x, ty, tileW, tileH, "tile:$index", action = {
                ui.setString(Keys.gallery, "")
                VFDLabScreen.setPacket(ctx, picked.hex, said)
            })
        }
        fb.wantsAnimation = true
        val rows: Int = (tiles.size + cols - 1) / cols
        return y + rows * (tileH + gap) + VFDW.gap
    }

    // MARK: - All band controls (reference + insert), above the presets

    /** ALL BAND CONTROLS: a collapsible section listing every instruction the band understands,
     *  grouped by family; tap a family to open it, tap a control to read it and ADD IT to the
     *  effect being built. Placed above MY PRESETS. */
    fun controlsSection(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, c: Int, top: Int, w: Int): Int {
        val ui: VFDUIState = m.ui
        val open: Boolean = ui.bool(Keys.controlsOpen)
        var y: Int = VFDW.section(fb, L, c, top, w, "ALL BAND CONTROLS", count = BandControls.all.size,
                                  collapsed = !open, name = "section:CONTROLS", action = {
                                      ui.toggleBool(Keys.controlsOpen)
                                  })
        if (!open) return y
        val canAdd: Boolean = facts(ctx, HexUtils.canonicalHex(m.built).uppercase()).hasEffect
        if (!canAdd) {
            y = VFDLabScreen.note(fb, c, y, w, "Build or load an effect above to add controls to it.", VFDInk.highlight)
        }
        val openFamily: String = ui.string(Keys.controlsFamily)
        for (family in BandControl.Family.values()) {
            val expanded: Boolean = openFamily == family.rawValue
            val controls: List<BandControl> = controlsByFamily[family] ?: emptyList()
            val famName: String = family.rawValue
            y = VFDLabScreen.pickerRow(fb, c, y, w, (if (expanded) "- " else "+ ") + famName, "${controls.size}", action = {
                ui.setString(Keys.controlsFamily, if (expanded) "" else famName)
            })
            if (expanded) {
                for (control in controls) {
                    if (VFDLabScreen.rowVisible(fb, y, VFDW.ctrlH)) {
                        val ctl: BandControl = control
                        val mark: String = if (control.caution.isEmpty()) "" else " ⚠"
                        val label: String = menuLabel(ctx, control.hex + "  " + control.name + mark, "")
                        fb.box(c + 6, y, w - 6, VFDW.ctrlH, VFDInk.dim)
                        fb.textFit(c + 12, y + VFDW.ctrlText, VFDW.upper(label), w - 18, VFDSize.small, VFDInk.text)
                        VFDW.tap(fb, c + 6, y, w - 6, VFDW.ctrlH, "control:" + control.id, action = {
                            controlMenu(ctx, ctl)
                        })
                    }
                    y += VFDW.ctrlH + VFDW.gap
                }
            }
        }
        return y + VFDW.gap
    }

    private val controlsByFamily: Map<BandControl.Family, List<BandControl>> by lazy {
        BandControl.Family.values().associateWith { BandControls.inFamily(it) }
    }

    /** One control's menu: what it is, its format and bytes, then ADD TO PACKET. */
    private fun controlMenu(ctx: VFDContext, control: BandControl) {
        val items: ArrayList<VFDMenuItem> = ArrayList()
        items.add(VFDMenuItem(menuLabel(ctx, control.family.rawValue + " · " + control.hex, ""), enabled = false) {})
        for (ln in VFDLabScreen.wrap(control.doc, ctx.L.width - 8)) {
            items.add(VFDMenuItem(ln, enabled = false) {})
        }
        items.add(VFDMenuItem(menuLabel(ctx, "FORMAT: " + control.format, ""), enabled = false) {})
        if (control.caution.isNotEmpty()) {
            for (ln in VFDLabScreen.wrap("⚠ " + control.caution, ctx.L.width - 8)) {
                items.add(VFDMenuItem(ln, enabled = false) {})
            }
        }
        val hex: String = VFDLabScreen.builtHex(ctx)
        val canAdd: Boolean = BandComposer.locate(hex) != null
        val bytes: ByteArray = control.bytes
        val name: String = control.name
        items.add(VFDMenuItem(if (canAdd) "ADD TO PACKET" else "BUILD AN EFFECT FIRST", enabled = canAdd) {
            val next: String? = BandComposer.appendingStep(hex, bytes)
            if (next != null) {
                VFDLabScreen.setPacket(ctx, next, "Added $name")
            } else {
                VFDLabScreen.setPacketMessage(ctx, "No room for another step (31 bytes at most)")
            }
        })
        ctx.menu(VFDW.upper(control.name), items, selected = null)
    }

    // MARK: - Motion in words, and every engine parameter

    /** What the motion sets up, one tappable row per engine parameter it changed. */
    private fun motionFacts(ctx: VFDContext, fb: VFDFrameBuffer, hex: String, c: Int, top: Int, w: Int): Int {
        val list: List<BandMotionFact> = motionFactList(hex)
        if (list.isEmpty()) return top
        var y: Int = top
        val ui: VFDUIState = VFDLabScreen.labUI(ctx)
        for (fact in list) {
            val id: Int = fact.param
            val slot: Int? = fact.arg
            // A percent or a time gets a bar to drag in the row; a tap still opens its choices.
            val slider: Boolean = w >= 150 && LabSummary.hasSlider(id, fact.value)
            val key = "f:$id:${slot ?: -1}"
            val shown: Int = if (slider) rowSliderShown(ui, key, fact.value) else fact.value
            val words: String = if (shown == fact.value) fact.text else BandParams.valueText(id, shown)
            val textW: Int = w - 8 - (if (slider) VFDLabScreen.ROW_BAR + 6 else 0)
            val lines: List<String> = VFDLabScreen.wrapLines(
                VFDW.upper((if (slot == null) "" else "KNOB · ") + fact.name + ": " + words), textW, maxLines = 2)
            val h: Int = maxOf(2 + lines.size * VFDW.line + 1, if (slider) VFDW.ctrlH + 1 else 0)
            var r: Int = y + 2
            for (ln in lines) {
                fb.text(c + 4, r, ln, VFDSize.small, if (slot == null) VFDInk.text else VFDInk.highlight)
                r += VFDW.line
            }
            fb.vline(c, y + 1, h - 2, VFDInk.dim)
            val knob: String = fact.name
            VFDW.tap(fb, c, y, w, h, "fact:$id:${slot ?: -1}", action = {
                paramMenu(ctx, hex, id, slot, knob)
            }, long = {
                confirmReset(ctx, hex, id, slot, knob)
            })
            if (slider) {
                rowSlider(ctx, fb, ui, c + w - VFDLabScreen.ROW_BAR - 2, y + (h - VFDW.ctrlH) / 2, VFDLabScreen.ROW_BAR,
                          key, hex, id, slot, fact.value, knob, open = { paramMenu(ctx, hex, id, slot, knob) })
            }
            y += h
        }
        return y + VFDW.gap
    }

    private val ledNames: List<String> = listOf("CENTRE", "TOP-R", "BOT-R", "BOT-L", "TOP-L")

    private class SlotRow(val colour: VFDRGB, val line: String, val shown: Boolean)

    /** The colour slots of [hex] as rows: each slot's colour, its #RRGGBB and which LEDs show it. */
    private fun slotRows(ctx: VFDContext, hex: String, now: IntArray): List<SlotRow> {
        return ctx.cached("lab.slots", hex) {
            val out: ArrayList<SlotRow> = ArrayList()
            for ((index, sc) in BandComposer.slots(hex).withIndex()) {
                val users: ArrayList<String> = ArrayList()
                for (led in 0 until 5) {
                    if (0x10 + led >= now.size) continue
                    val src: Int = now[0x10 + led]
                    // A source of 00-04 is the slot itself; 05-09 reads it through its pointer.
                    var shows: Int = -1
                    if (src <= 4) {
                        shows = src
                    } else if (src <= 9 && 0x15 + (src - 5) < now.size) {
                        shows = now[0x15 + (src - 5)]
                    }
                    if (shows == index) users.add(ledNames[led])
                }
                val who: String = if (users.isEmpty()) "NOT SHOWN" else users.joinToString(" ")
                out.add(SlotRow(slotColourCached(sc), "SLOT ${index + 1} #" + BandComposer.displayHex(sc) + " · " + who,
                                users.isNotEmpty()))
            }
            out
        }
    }

    private val groupParams: Map<BandParam.Group, List<BandParam>> by lazy {
        BandParam.Group.values().associateWith { BandParams.inGroup(it) }
    }

    /** EVERY PARAMETER: the engine's whole parameter file by group; a row per parameter with its
     *  value in words. A tap opens its choices. */
    private fun parametersSection(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, hex: String, c: Int,
                                  top: Int, w: Int): Int {
        val ui: VFDUIState = m.ui
        val head: Head = sectionHead(ctx, fb, L, m, hex, LabSummary.Section.params, c, top, w, helpParams)
        if (!head.open) return head.y
        var y: Int = head.y
        val now: IntArray = paramValues(hex) ?: return y
        val idle: IntArray = BandEngine.defaultParameters
        val openGroup: String = ui.string(Keys.paramGroup)
        for (group in BandParam.Group.values()) {
            if (group == BandParam.Group.internalState) continue
            val params: List<BandParam> = groupParams[group] ?: emptyList()
            var changed = 0
            for (p in params) {
                if (p.id < now.size && p.id < idle.size && now[p.id] != idle[p.id]) changed += 1
            }
            val expanded: Boolean = openGroup == group.rawValue
            val name: String = group.rawValue
            val tail: String = if (changed > 0) "$changed SET" else "${params.size}"
            y = VFDLabScreen.pickerRow(fb, c, y, w, (if (expanded) "- " else "+ ") + name, tail, action = {
                ui.setString(Keys.paramGroup, if (expanded) "" else name)
            })
            if (!expanded) continue
            if (group == BandParam.Group.slots) {
                // Each slot is ONE colour: a block per slot, then all five side by side, and which
                // LEDs show it.
                val rows: List<SlotRow> = slotRows(ctx, hex, now)
                for ((index, row) in rows.withIndex()) {
                    fb.box(c + 6, y, w - 6, VFDW.ctrlH, VFDInk.dim)
                    fb.fill(c + 8, y + 2, 14, VFDW.ctrlH - 4, fb.rgb(row.colour))
                    fb.text(c + 26, y + VFDW.ctrlText, VFDText.fit(row.line, w - 34), VFDSize.small,
                            if (row.shown) VFDInk.highlight else VFDInk.dim)
                    VFDW.tap(fb, c + 6, y, w - 6, VFDW.ctrlH, "slot:$index", action = { slotMenu(ctx, hex, index) })
                    y += VFDW.ctrlH + VFDW.gap
                }
                if (rows.isNotEmpty()) {
                    fb.text(c + 6, y + 1, "TOGETHER", VFDSize.small, VFDInk.dim)
                    val x0: Int = c + 6 + VFDText.width("TOGETHER") + 6
                    val bw: Int = maxOf(6, (c + w - x0) / 5)
                    for ((n, row) in rows.withIndex()) {
                        fb.fill(x0 + n * bw, y, bw, 9, fb.rgb(row.colour))
                    }
                    y += 9 + VFDW.gap + 2
                }
                continue
            }
            if (group == BandParam.Group.gradients) {
                // The gradients as strips of colour; their position and spread stay rows below.
                y = VFDLabEditors.gradientRows(ctx, fb, hex, now, c, y, w)
            }
            if (group == BandParam.Group.sequences) {
                // The patterns as cells and bars; speed, length and data rows stay below.
                y = VFDLabEditors.patternRows(ctx, fb, hex, now, c, y, w)
            }
            for (p in params) {
                if (p.id >= now.size) continue
                val id: Int = p.id
                // Drawn as pictures above: the two selectors and your gradients' ten colours.
                if (group == BandParam.Group.gradients && (id == 0x0E || id == 0x0F || id in 0x1A..0x23)) continue
                if (VFDLabScreen.rowVisible(fb, y, VFDW.ctrlH)) {
                    val set: Boolean = id < idle.size && now[id] != idle[id]
                    // A percent or a time gets a bar to drag in the row; a tap still opens its choices.
                    val slider: Boolean = w >= 150 && LabSummary.hasSlider(id, now[id])
                    val key = "p:$id"
                    val shown: Int = if (slider) rowSliderShown(ui, key, now[id]) else now[id]
                    val labelW: Int = w - 18 - (if (slider) VFDLabScreen.ROW_BAR + 6 else 0)
                    val label: String = VFDText.fit(VFDW.upper(p.name + ": " + BandParams.valueText(id, shown)), labelW)
                    fb.box(c + 6, y, w - 6, VFDW.ctrlH, VFDInk.dim)
                    fb.text(c + 12, y + VFDW.ctrlText, label, VFDSize.small, if (set) VFDInk.highlight else VFDInk.text)
                    val paramName: String = p.name
                    VFDW.tap(fb, c + 6, y, w - 6, VFDW.ctrlH, "param:$id", action = {
                        paramMenu(ctx, hex, id)
                    }, long = {
                        confirmReset(ctx, hex, id, null, paramName)
                    })
                    if (slider) {
                        rowSlider(ctx, fb, ui, c + w - VFDLabScreen.ROW_BAR - 4, y, VFDLabScreen.ROW_BAR, key, hex, id, null,
                                  now[id], paramName, open = { paramMenu(ctx, hex, id) })
                    }
                }
                y += VFDW.ctrlH + VFDW.gap
            }
        }
        return y + VFDW.gap
    }

    /** One parameter's menu: what it is, its value now, the choices, TYPE A BYTE. */
    fun paramMenu(ctx: VFDContext, hex: String, id: Int, slot: Int? = null, knob: String = "") {
        val p: BandParam = BandParams.param(id) ?: return
        val title: String = if (slot == null) p.name else knob
        val now: Int = BandMotion.value(hex, id) ?: -1
        val doc: String = if (slot == null) {
            p.doc
        } else {
            "A knob of the built-in effect this packet calls (argument ${slot + 1}). " + p.doc
        }
        val options: List<Pair<Int, String>> = BandParams.options(id).map { it.value to it.label }
        val typeByte: () -> Unit = {
            promptByte(ctx, title, "One byte, two hex digits. 00–7F fixed, 80+ follows a driver.", now) { value, _ ->
                setParam(ctx, hex, id, value, slot, title)
            }
        }
        val extras: ArrayList<Extra> = ArrayList()
        val isLevel: Boolean = p.kind == BandParam.Kind.level
        val isPeriod: Boolean = LabSummary.isPeriod(id)
        // After a slide or a typed number the picker opens again on the new packet.
        val applyAndStay: (Int) -> Unit = { value ->
            val next: String? = BandMotion.setting(hex, id, slot, value)
            if (next == null) {
                VFDLabScreen.setPacketMessage(ctx, noRoom)
            } else {
                VFDLabScreen.setPacket(ctx, next, title + " = " + BandParams.valueText(id, value))
                paramMenu(ctx, HexUtils.canonicalHex(next).uppercase(), id, slot, knob)
            }
        }
        if (isLevel && isPeriod) {
            extras.add(Extra("TYPE SECONDS…") {
                ctx.prompt(VFDW.upper(title), "Seconds for one cycle, 0.2 to 25.4.",
                           text = "%.1f".format(java.util.Locale.US, maxOf(1, now and 0x7F).toDouble() * 0.2),
                           keyboard = VFDKeyboard.decimal) { typed ->
                    val sec: Double? = typed.replace(",", ".").trim().toDoubleOrNull()
                    if (sec != null && !sec.isNaN() && !sec.isInfinite()) {
                        applyAndStay(maxOf(1, minOf(0x7F, (sec / 0.2).roundToInt())))
                    }
                }
            })
        } else if (isLevel) {
            extras.add(Extra("TYPE A PERCENT…") {
                ctx.prompt(VFDW.upper(title), "0 to 100.", text = "${maxOf(0, now and 0x7F) * 100 / 0x7F}",
                           keyboard = VFDKeyboard.number) { typed ->
                    val pct: Int? = typed.filter { it.isDigit() }.take(6).toIntOrNull()
                    if (pct != null) {
                        applyAndStay(maxOf(0, minOf(0x7F, (minOf(100, pct) * 0x7F + 50) / 100)))
                    }
                }
            })
        }
        if (p.kind == BandParam.Kind.selector && slot == null) {
            // The same choices as strips of their colours, one under the other.
            extras.add(Extra("COMPARE AS COLOUR STRIPS") { VFDLabEditors.openSubPage(ctx, "gradstrips:$id") })
        }
        extras.add(Extra("TYPE A BYTE…", typeByte))
        openOptionGallery(ctx, title, hex, options,
                          note = "NOW " + hex2(maxOf(0, now)) + " · " + BandParams.valueText(id, maxOf(0, now)) + ". " + doc,
                          extras = extras) { value ->
            BandMotion.setting(hex, id, slot, value)
        }
        if (isLevel) {
            optionSlider(if (now in 0 until 0x80) now else 0x40, { v -> BandParams.valueText(id, v) }, applyAndStay)
        }
    }

    /** One colour slot's picker: quick colours and the palette as live tiles, or TYPE RRGGBB. */
    private fun slotMenu(ctx: VFDContext, hex: String, slot: Int) {
        val choices: ArrayList<BandComposer.SlotRGB> = ArrayList()
        val options: ArrayList<Pair<Int, String>> = ArrayList()
        for (q in quickColours + "000000") {
            val rgb: BandComposer.SlotRGB = BandComposer.slotRGB(q) ?: continue
            options.add(choices.size to "#$q")
            choices.add(if (q == "000000") BandComposer.SlotRGB(0, 0, 0) else rgb)
        }
        for (i in 0 until 0x1D) {
            val rgb: BandComposer.SlotRGB = BandComposer.paletteSlot(i) ?: continue
            if (choices.contains(rgb)) continue
            options.add(choices.size to ("PALETTE " + hex2(i)))
            choices.add(rgb)
        }
        val now: List<BandComposer.SlotRGB> = BandComposer.slots(hex)
        val nowHex: String = if (slot < now.size) BandComposer.displayHex(now[slot]) else ""
        val typeIt: () -> Unit = {
            ctx.prompt("COLOUR SLOT ${slot + 1}", "Six hex digits, RRGGBB — like FF8800.", text = nowHex,
                       keyboard = VFDKeyboard.hex) { typed ->
                val rgb: BandComposer.SlotRGB? = BandComposer.slotRGB(typed)
                if (rgb == null) {
                    VFDLabScreen.setPacketMessage(ctx, "A colour is six hex digits, like FF8800")
                } else {
                    val next: String? = BandComposer.settingSlot(hex, slot, rgb)
                    if (next != null) {
                        VFDLabScreen.setPacket(ctx, next, "Colour slot ${slot + 1} = #" + BandComposer.displayHex(rgb))
                    } else {
                        VFDLabScreen.setPacketMessage(ctx, noRoom)
                    }
                }
            }
        }
        openOptionGallery(ctx, "Colour slot ${slot + 1}", hex, options,
                          note = "NOW #$nowHex. One colour: red, green and blue together.",
                          extras = listOf(Extra("TYPE RRGGBB…", typeIt))) { k ->
            if (k < 0 || k >= choices.size) null else BandComposer.settingSlot(hex, slot, choices[k])
        }
    }

    /** The value an in-row bar shows: the one under the finger while its row is being dragged. */
    private fun rowSliderShown(ui: VFDUIState, key: String, value: Int): Int {
        if (ui.string(Keys.rowSlider) == key) {
            return maxOf(0, minOf(0x7F, ui.int(Keys.rowSliderValue, value)))
        }
        return value
    }

    /** A slim bar in a row for a percent or a time (00...7F): it follows the finger and the value
     *  is applied when the finger lifts (BandMotion.setting); a tap on it runs [open], as a tap on
     *  the rest of the row does. Tap "rowslider:<key>". */
    private fun rowSlider(ctx: VFDContext, fb: VFDFrameBuffer, ui: VFDUIState, x: Int, y: Int, bw: Int, key: String,
                          hex: String, id: Int, slot: Int?, value: Int, name: String, open: () -> Unit) {
        val shown: Int = rowSliderShown(ui, key, value)
        val frac: Double = LabSummary.sliderFraction(shown)
        val barY: Int = y + VFDMath.floorDiv(VFDW.ctrlH - VFDFrameBuffer.ledBarH, 2) + 1
        fb.ledBar(x, barY, bw, frac, marker = true, zone = Pair(0.0, frac))
        VFDW.tap(fb, x, y, bw, VFDW.ctrlH, "rowslider:$key", action = open, drag = { fraction: Double, ended: Boolean ->
            val v: Int = LabSummary.sliderValue(id, fraction)
            if (!ended) {
                ui.setInt(Keys.rowSliderValue, v)
                ui.setString(Keys.rowSlider, key)
            } else {
                ui.setString(Keys.rowSlider, "")
                if (v != value) {
                    val next: String? = BandMotion.setting(hex, id, slot, v)
                    if (next != null) {
                        VFDLabScreen.setPacket(ctx, next, name + " = " + BandParams.valueText(id, v))
                    } else {
                        VFDLabScreen.setPacketMessage(ctx, noRoom)
                    }
                }
            }
        })
    }

    /** Press and hold a setting: a popup offers to put it back to its idle value. */
    fun confirmReset(ctx: VFDContext, hex: String, id: Int, slot: Int?, name: String) {
        val defaults: IntArray = BandEngine.defaultParameters
        val idle: Int = if (slot == null) (if (id < defaults.size) defaults[id] else 0) else BandCall.idleArgument
        ctx.confirm("RESET " + VFDW.upper(name) + "?", "Back to " + BandParams.valueText(id, idle) + ".",
                    confirmLabel = "RESET", destructive = true) {
            val next: String? = BandMotion.resetting(hex, id, slot)
            if (next != null) {
                VFDLabScreen.setPacket(ctx, next, "$name reset")
            } else {
                VFDLabScreen.setPacketMessage(ctx, "Could not reset $name in this packet")
            }
        }
    }

    fun setParam(ctx: VFDContext, hex: String, id: Int, value: Int, slot: Int? = null, knob: String = "") {
        val next: String? = BandMotion.setting(hex, id, slot, value)
        if (next != null) {
            VFDLabScreen.setPacket(ctx, next, (if (slot == null) BandParams.name(id) else knob) + " = " +
                BandParams.valueText(id, value))
        } else {
            VFDLabScreen.setPacketMessage(ctx, "No room left in the packet for that (31 bytes at most) — remove a step first")
        }
    }
}
