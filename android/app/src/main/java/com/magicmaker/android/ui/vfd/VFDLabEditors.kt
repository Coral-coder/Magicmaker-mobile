package com.magicmaker.android.ui.vfd

import com.magicmaker.android.core.BandCheck
import com.magicmaker.android.core.BandComposer
import com.magicmaker.android.core.BandEngine
import com.magicmaker.android.core.BandFrameGenerator
import com.magicmaker.android.core.BandMotion
import com.magicmaker.android.core.BandParam
import com.magicmaker.android.core.BandParams
import com.magicmaker.android.core.BandPattern
import com.magicmaker.android.core.BandStored
import com.magicmaker.android.core.BandTimeline
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.ui.vfd.VFDLabComposer.Extra
import com.magicmaker.android.ui.vfd.VFDLabScreen.Keys
import com.magicmaker.android.ui.vfd.VFDLabScreen.LabModel

/**
 * The Lab's picture editors in the VFD theme: gradients as strips of colour, patterns as cells and
 * bars, and a long effect in two parts (BUILD A LONG EFFECT). Port of the "gradients and patterns
 * as pictures, a long effect in two parts" part of ios/MagicMaker/VFD/VFDLabScreen.swift, plus the
 * pages that open over the body (openSubPage / closeSubPage / subPageHeader).
 */
internal object VFDLabEditors {
    /** A long effect's first part is kept on the band as Stored 1. */
    const val longEffectId: Int = 0x60

    private const val noRoom: String = "No room left in the packet for that — remove a step first"
    private const val neverSplit: String =
        "Programs that wait — scene sequences, wait steps (44–47, F1–FF) — are never split: a stored part does not carry on after a wait the way a packet does."

    private fun hex2(v: Int): String = "%02X".format(v and 0xFF)

    // MARK: - Caches

    /** The Lab packet's gradients, worked out once per packet. */
    private class Gradients(val hex: String, val a: List<Int>, val b: List<Int>, val rgb: List<List<Int>>)

    private var gradientCache: Gradients? = null

    private fun gradients(hex: String): Gradients {
        val have: Gradients? = gradientCache
        if (have != null && have.hex == hex) return have
        val made = Gradients(hex, BandComposer.gradient(hex, 0), BandComposer.gradient(hex, 1), BandComposer.rgbGradient(hex))
        gradientCache = made
        swatchCache.clear()
        return made
    }

    /** The Lab packet's two-part split and the verdict on part 2, worked out once per packet. */
    private class Splitting(
        val hex: String,
        val wakeAll: Boolean,
        val split: BandStored.Split?,
        val refusal: String,
        val check: BandCheck,
        val part1: List<String>,
        val part2: List<String>,
        val storeHex: String,
        val cut: Int,
        val overflows: Boolean,
    )

    private var splitCache: Splitting? = null

    private fun splitting(ctx: VFDContext, hex: String): Splitting {
        val wake: Boolean = VFDLabScreen.wakeAll(ctx)
        val have: Splitting? = splitCache
        if (have != null && have.hex == hex && have.wakeAll == wake) return have
        val parts: BandStored.Split? = BandStored.split(hex, longEffectId)
        val loc: BandComposer.Located? = BandComposer.locate(hex)
        val callLoc: BandComposer.Located? = if (parts == null) null else BandComposer.locate(parts.call)
        val made: Splitting = if (parts != null && loc != null && callLoc != null) {
            // Part 2 is "48 id" and then the steps from the cut on: the cut is that far from the end.
            val restBytes: Int = maxOf(0, callLoc.bodyLength - 4)
            val cut: Int = maxOf(2, loc.bodyLength - restBytes)
            Splitting(
                hex = hex,
                wakeAll = wake,
                split = parts,
                refusal = "",
                check = BandStored.check(parts.call, longEffectId, parts.store, wake),
                part1 = stepLines(hex, 2, cut),
                part2 = stepLines(parts.call, 2, callLoc.bodyLength),
                storeHex = BandStored.storePacket(parts.store, longEffectId, parts.call) ?: "",
                cut = cut,
                overflows = BandStored.overflowsSlot(hex),
            )
        } else {
            Splitting(hex, wake, null, BandStored.splitRefusal(hex, longEffectId) ?: "This program cannot be split.",
                      BandCheck.check(""), emptyList(), emptyList(), "", 2, false)
        }
        splitCache = made
        return made
    }

    /** The long effect's two parts as one timeline, kept between frames. */
    private var longHex: String = "-"
    private var longStore: ByteArray = ByteArray(0)
    private var longTimeline: BandTimeline? = null

    fun invalidate() {
        gradientCache = null
        splitCache = null
        longHex = "-"
        swatchCache.clear()
    }

    // MARK: - Pages over the body

    /** Open a page over the body from the top, remembering where the body was. */
    fun openSubPage(ctx: VFDContext, kind: String) {
        val ui: VFDUIState = VFDLabScreen.labUI(ctx)
        if (ui.string(Keys.gallery).isEmpty()) {
            ui.setInt(Keys.pageReturn, maxOf(0, ctx.scroll(Keys.region)))
        }
        ui.setString(Keys.gallery, kind)
        ctx.setScroll(Keys.region, 0)
    }

    /** Close the page and put the body back where it was. */
    fun closeSubPage(ctx: VFDContext) {
        val ui: VFDUIState = VFDLabScreen.labUI(ctx)
        ui.setString(Keys.gallery, "")
        ctx.setScroll(Keys.region, maxOf(0, ui.int(Keys.pageReturn)))
    }

    /** ← BACK and the page's title. Returns the next free row. */
    fun subPageHeader(ctx: VFDContext, fb: VFDFrameBuffer, c: Int, top: Int, w: Int, title: String): Int {
        val backEnd: Int = VFDLabScreen.ghostButton(fb, c, top, "← BACK", action = { closeSubPage(ctx) })
        fb.textFit(backEnd + 6, top + VFDW.ctrlText, VFDW.upper(title), c + w - backEnd - 6, VFDSize.small,
                   VFDInk.highlight)
        return top + VFDW.ctrlH + VFDW.gap + 2
    }

    // MARK: - Gradients as strips of colour

    /** A palette entry as a screen colour; null for "off" (1D) and the entries that are not a colour. */
    fun paletteSwatch(index: Int): VFDRGB? {
        if (index < 0 || index > 0x1C) return null
        return VFDColors.labSwatch(index)
    }

    private val swatchCache: HashMap<Int, List<VFDRGB?>> = HashMap()

    /** The colours a gradient selector value shows for this packet, in order. */
    private fun gradientSwatches(hex: String, selector: Int): List<VFDRGB?> {
        val cache: Gradients = gradients(hex)
        val value: Int = selector and 0xFF
        val have: List<VFDRGB?>? = swatchCache[value]
        if (have != null) return have
        val out: ArrayList<VFDRGB?> = ArrayList()
        if (value == 0x7F) {
            for (triple in cache.rgb) {
                if (triple.size != 3) continue
                val dark: Boolean = triple[0] == 0 && triple[1] == 0 && triple[2] == 0
                out.add(if (dark) null else VFDRGB(triple[0], triple[1], triple[2]))
            }
        } else {
            val entries: List<Int> = when (value) {
                0xFF -> cache.a
                0xFE -> cache.b
                else -> BandComposer.gradientColours(hex, value) ?: emptyList()
            }
            for (entry in entries) out.add(paletteSwatch(entry))
        }
        swatchCache[value] = out
        return out
    }

    /** Colours side by side across [w] cells; an "off" entry is an empty box. */
    private fun colourStrip(fb: VFDFrameBuffer, x: Int, y: Int, w: Int, h: Int, colours: List<VFDRGB?>) {
        val n: Int = colours.size
        if (n <= 0 || w <= 0) {
            fb.box(x, y, maxOf(1, w), h, VFDInk.dim)
            return
        }
        val spacing: Int = if (n <= 12) 1 else 0
        for ((k, colour) in colours.withIndex()) {
            val x0: Int = x + k * w / n
            val x1: Int = x + (k + 1) * w / n
            val bw: Int = maxOf(1, x1 - x0 - spacing)
            if (colour != null) {
                fb.fill(x0, y, bw, h, fb.rgb(colour))
            } else {
                fb.box(x0, y, bw, h, VFDInk.dim)
            }
        }
    }

    /** EVERY PARAMETER → Gradients, as pictures: gradient 1 and 2 each with the strip of colours
     *  its selector picks (tap: choose another), then YOUR GRADIENT A and B as colour blocks (tap
     *  a block: the colour grid). */
    fun gradientRows(ctx: VFDContext, fb: VFDFrameBuffer, hex: String, now: IntArray, c: Int, top: Int, w: Int): Int {
        var y: Int = top
        val idle: IntArray = BandEngine.defaultParameters
        val x: Int = c + 6
        val iw: Int = w - 6
        var n = 0
        for (id in listOf(0x0E, 0x0F)) {
            if (id >= now.size) continue
            val param: Int = id
            val value: Int = now[param]
            val set: Boolean = param < idle.size && value != idle[param]
            val rowH: Int = VFDW.ctrlH + 9
            val label: String = VFDText.fit(VFDW.upper("Gradient ${n + 1}: " + BandParams.selectorText(value)), iw - 12)
            fb.box(x, y, iw, rowH, VFDInk.dim)
            fb.text(x + 6, y + VFDW.ctrlText, label, VFDSize.small, if (set) VFDInk.highlight else VFDInk.text)
            colourStrip(fb, x + 4, y + VFDW.ctrlH - 1, iw - 8, 7, gradientSwatches(hex, value))
            val name: String = BandParams.name(param)
            VFDW.tap(fb, x, y, iw, rowH, "gradient:$param", action = {
                VFDLabComposer.paramMenu(ctx, hex, param)
            }, long = {
                VFDLabComposer.confirmReset(ctx, hex, param, null, name)
            })
            y += rowH + VFDW.gap
            n += 1
        }
        val cache: Gradients = gradients(hex)
        for (which in 0 until 2) {
            val index: Int = which
            val entries: List<Int> = if (index == 0) cache.a else cache.b
            if (entries.isEmpty()) continue
            val letter: String = if (index == 0) "A" else "B"
            val selector: Int = if (index == 0) 0xFF else 0xFE
            val users: ArrayList<String> = ArrayList()
            if (0x0E < now.size && now[0x0E] == selector) users.add("GRADIENT 1")
            if (0x0F < now.size && now[0x0F] == selector) users.add("GRADIENT 2")
            val count: Int = entries.size
            var head = "YOUR GRADIENT $letter · $count COLOUR"
            if (count != 1) head += "S"
            head += if (users.isEmpty()) " · NOT USED" else " · USED BY " + users.joinToString(" + ")
            fb.textFit(x, y + 1, head, iw, VFDSize.small, if (users.isEmpty()) VFDInk.text else VFDInk.highlight)
            y += VFDW.labelH + 1
            val gap = 3
            val bw: Int = (iw - 4 * gap) / 5
            val bh = 13
            for ((k, entry) in entries.withIndex()) {
                val position: Int = k
                val bx: Int = x + position * (bw + gap)
                val rgb: VFDRGB? = paletteSwatch(entry)
                if (rgb != null) {
                    fb.fill(bx, y, bw, bh, fb.rgb(rgb))
                } else {
                    fb.box(bx, y, bw, bh, VFDInk.dim)
                }
                val code: String = if (entry == 0x1D) "OFF" else hex2(entry)
                fb.text(VFDW.cx(bx, bw, code), y + bh + 2, code, VFDSize.small, VFDInk.text)
                VFDW.tap(fb, bx, y, bw, bh + 10, "gradient$letter:$position", action = {
                    openSubPage(ctx, "gradcolour:$index:$position")
                })
            }
            y += bh + 10 + VFDW.gap
            var bx: Int = x
            if (count < 5) {
                bx = VFDLabScreen.ghostButton(fb, bx, y, "ADD COLOUR", action = {
                    val next: List<Int> = entries + (entries.lastOrNull() ?: 0x1B)
                    applyGradient(ctx, hex, index, next, "Your gradient $letter: ${next.size} colours")
                }) + 4
            }
            if (count > 1) {
                VFDLabScreen.ghostButton(fb, bx, y, "REMOVE LAST", action = {
                    val next: List<Int> = entries.dropLast(1)
                    val plural: String = if (next.size == 1) "" else "s"
                    applyGradient(ctx, hex, index, next, "Your gradient $letter: ${next.size} colour$plural")
                })
            }
            y += VFDW.ctrlH + VFDW.gap
            if (users.isEmpty()) {
                VFDLabScreen.ghostButton(fb, x, y, "USE $letter AS GRADIENT 1", action = {
                    VFDLabComposer.setParam(ctx, hex, 0x0E, selector)
                })
                y += VFDW.ctrlH + VFDW.gap
            }
        }
        return y
    }

    private fun applyGradient(ctx: VFDContext, hex: String, which: Int, colours: List<Int>, msg: String) {
        val next: String? = BandComposer.settingGradient(hex, which, colours)
        if (next != null) {
            VFDLabScreen.setPacket(ctx, next, msg)
        } else {
            VFDLabScreen.setPacketMessage(ctx, "No room left in the packet for that gradient — remove a step first")
        }
    }

    /** The colour grid for one block of YOUR GRADIENT A / B: the 29 palette colours and OFF. */
    fun gradientColourPage(ctx: VFDContext, fb: VFDFrameBuffer, m: LabModel, kind: String, c: Int, top: Int,
                           w: Int): Int {
        val hex: String = HexUtils.canonicalHex(m.built).uppercase()
        val parts: List<String> = kind.split(":")
        val which: Int = parts.getOrNull(1)?.toIntOrNull() ?: 0
        val position: Int = parts.getOrNull(2)?.toIntOrNull() ?: 0
        val letter: String = if (which == 0) "A" else "B"
        var y: Int = subPageHeader(ctx, fb, c, top, w, "GRADIENT $letter · COLOUR ${position + 1}")
        val cache: Gradients = gradients(hex)
        val entries: List<Int> = if (which == 0) cache.a else cache.b
        if (position < 0 || position >= entries.size) {
            return VFDLabScreen.note(fb, c, y, w, "That colour is no longer in the gradient.")
        }
        colourStrip(fb, c, y, w, 9, entries.map { paletteSwatch(it) })
        y += 9 + VFDW.gap + 2
        val current: Int = entries[position]
        val cols = 8
        val gap = 3
        val bw: Int = (w - (cols - 1) * gap) / cols
        val bh: Int = bw + 10
        for (i in 0 until 0x1E) {
            val picked: Int = i
            val x: Int = c + (i % cols) * (bw + gap)
            val ty: Int = y + (i / cols) * (bh + gap)
            val code: String = if (i == 0x1D) "OFF" else hex2(i)
            val rgb: VFDRGB? = paletteSwatch(i)
            if (rgb != null) {
                fb.fill(x, ty, bw, bw, fb.rgb(rgb))
            } else {
                fb.box(x, ty, bw, bw, VFDInk.dim)
            }
            if (i == current) {
                fb.box(x - 1, ty - 1, bw + 2, bh + 1, VFDInk.highlight)
            }
            fb.text(VFDW.cx(x, bw, code), ty + bw + 2, code, VFDSize.small,
                    if (i == current) VFDInk.highlight else VFDInk.text)
            VFDW.tap(fb, x, ty, bw, bh, "gradcolour:$i", action = {
                val next: MutableList<Int> = entries.toMutableList()
                next[position] = picked
                closeSubPage(ctx)
                applyGradient(ctx, hex, which, next, "Your gradient $letter colour ${position + 1} = $code")
            })
        }
        val rows: Int = (0x1E + cols - 1) / cols
        return y + rows * (bh + gap) + VFDW.gap
    }

    private val selectorOptions: HashMap<Int, List<BandComposer.Option>> = HashMap()

    /** Every choice of a gradient selector as a strip of its colours, one under the other, so the
     *  36 built-in gradients can be compared. A tap takes it. */
    fun gradientStripsPage(ctx: VFDContext, fb: VFDFrameBuffer, m: LabModel, kind: String, c: Int, top: Int,
                           w: Int): Int {
        val hex: String = HexUtils.canonicalHex(m.built).uppercase()
        val parts: List<String> = kind.split(":")
        val id: Int = parts.getOrNull(1)?.toIntOrNull() ?: 0x0E
        var y: Int = subPageHeader(ctx, fb, c, top, w, BandParams.name(id) + " — TAP ONE")
        val values: IntArray? = VFDLabComposer.paramValues(hex)
        val now: Int = if (values != null && id >= 0 && id < values.size) values[id] else -1
        val labelW = 44
        val rowH: Int = VFDW.ctrlH
        val options: List<BandComposer.Option> = selectorOptions.getOrPut(id) { BandParams.options(id) }
        for (option in options) {
            val value: Int = option.value
            if (VFDLabScreen.rowVisible(fb, y, rowH)) {
                val short: String = if (value == 0xFF) {
                    "YOURS A"
                } else if (value == 0xFE) {
                    "YOURS B"
                } else if (value == 0x7F) {
                    "RGB"
                } else if (value and 0x80 != 0) {
                    "${(value and 0x7F) + 1}"
                } else {
                    "PALETTE"
                }
                val selected: Boolean = value == now
                fb.box(c, y, w, rowH, if (selected) VFDInk.highlight else VFDInk.dim)
                fb.textFit(c + 4, y + VFDW.ctrlText, short, labelW - 6, VFDSize.small,
                           if (selected) VFDInk.highlight else VFDInk.text)
                colourStrip(fb, c + labelW, y + 2, w - labelW - 3, rowH - 4, gradientSwatches(hex, value))
                val said: String = option.label
                VFDW.tap(fb, c, y, w, rowH, "gradstrip:$value", action = {
                    closeSubPage(ctx)
                    val next: String? = BandMotion.setting(hex, id, value)
                    if (next != null) {
                        VFDLabScreen.setPacket(ctx, next, BandParams.name(id) + " = " + said)
                    } else {
                        VFDLabScreen.setPacketMessage(ctx, noRoom)
                    }
                })
            }
            y += rowH + VFDW.gap
        }
        return y + VFDW.gap
    }

    // MARK: - Patterns as cells

    private val levelParams: List<BandParam> by lazy { BandParams.all.filter { it.kind == BandParam.Kind.level } }

    /** True when some level in the parameter file follows sequence [which] (hard or smooth). */
    internal fun patternFollowed(now: IntArray, which: Int): Boolean {
        val hard: Int = 0x80 or BandPattern.driver(which)
        val smooth: Int = hard + 1
        for (p in levelParams) {
            if (p.id >= now.size) continue
            if (now[p.id] == hard || now[p.id] == smooth) return true
        }
        return false
    }

    /** EVERY PARAMETER → Sequences, as pictures: each bit pattern is a row of on/off cells (tap a
     *  cell to flip it), each value list a row of level bars (tap one for its level). */
    fun patternRows(ctx: VFDContext, fb: VFDFrameBuffer, hex: String, now: IntArray, c: Int, top: Int, w: Int): Int {
        var y: Int = top
        val x: Int = c + 6
        val iw: Int = w - 6
        val perRow = 8
        val gap = 2
        val cw: Int = maxOf(4, (iw - (perRow - 1) * gap) / perRow)
        val ch = 13
        val pitch: Int = ch + 2
        val maxCells = 48
        for (which in 0 until 4) {
            val seq: Int = which
            val name: String = BandPattern.names.getOrNull(seq) ?: "Sequence"
            val length: Int = BandPattern.length(now, seq)
            val followed: Boolean = patternFollowed(now, seq)
            var head: String = VFDW.upper(name) + " · $length STEP"
            if (length != 1) head += "S"
            if (!followed) head += " · NOTHING FOLLOWS IT"
            fb.textFit(x, y + 1, head, iw, VFDSize.small, if (followed) VFDInk.highlight else VFDInk.text)
            y += VFDW.labelH + 1
            if (length == 0) {
                y = VFDLabScreen.note(fb, x, y, iw, "Length 0: set its length below to give it steps.")
                continue
            }
            val shown: Int = minOf(length, maxCells)
            val isBits: Boolean = BandPattern.isBits(seq)
            val bits: List<Boolean> = if (isBits) BandPattern.bits(now, seq) else emptyList()
            val levels: List<Int> = if (isBits) emptyList() else BandPattern.values(now, seq)
            for (i in 0 until shown) {
                val step: Int = i
                val bx: Int = x + (i % perRow) * (cw + gap)
                val by: Int = y + (i / perRow) * pitch
                val editable: Boolean = BandPattern.editable(now, seq, step)
                if (isBits) {
                    val on: Boolean = step < bits.size && bits[step]
                    if (on) {
                        fb.fill(bx, by, cw, ch, if (editable) VFDInk.highlight else VFDInk.dim)
                    } else {
                        fb.box(bx, by, cw, ch, VFDInk.dim)
                    }
                    if (editable) {
                        VFDW.tap(fb, bx, by, cw, ch, "bit:$seq:$step", action = {
                            val next: String? = BandPattern.togglingBit(hex, seq, step)
                            if (next != null) {
                                VFDLabScreen.setPacket(ctx, next, name + ": step ${step + 1} " + (if (on) "off" else "on"))
                            } else {
                                VFDLabScreen.setPacketMessage(ctx, noRoom)
                            }
                        })
                    }
                } else {
                    val level: Int = if (step < levels.size) levels[step] else 0
                    val bar: Int = (level * (ch - 2) + 254) / 255
                    fb.box(bx, by, cw, ch, VFDInk.dim)
                    if (bar > 0) {
                        fb.fill(bx + 1, by + ch - 1 - bar, cw - 2, bar, if (editable) VFDInk.highlight else VFDInk.dim)
                    }
                    if (editable) {
                        VFDW.tap(fb, bx, by, cw, ch, "level:$seq:$step", action = {
                            patternLevelMenu(ctx, hex, seq, step, level)
                        })
                    }
                }
            }
            y += ((shown + perRow - 1) / perRow) * pitch + VFDW.gap
            if (length > shown) {
                y = VFDLabScreen.note(fb, x, y, iw, "+ ${length - shown} more steps (shown: the first $shown).")
            }
            if (!followed) {
                val driver: Int = BandPattern.driver(seq)
                VFDLabScreen.ghostButton(fb, x, y, "BRIGHTNESS FOLLOWS IT", action = {
                    VFDLabComposer.setParam(ctx, hex, 0x37, 0x80 or driver)
                })
                y += VFDW.ctrlH + VFDW.gap
            }
        }
        return VFDLabScreen.note(fb, x, y, iw, "Tap a cell to change it. A bright cell is on; a bar is a level. Speed, length and where the data sits are the rows below.")
    }

    /** One step of a value list: levels as live tiles, or TYPE A BYTE. */
    private fun patternLevelMenu(ctx: VFDContext, hex: String, which: Int, step: Int, now: Int) {
        val name: String = BandPattern.names.getOrNull(which) ?: "Value list"
        val title = "$name step ${step + 1}"
        val options: ArrayList<Pair<Int, String>> = ArrayList()
        for (v in listOf(0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0, 0xE0, 0xFF)) {
            options.add(v to ("${v * 100 / 255} % (" + hex2(v) + ")"))
        }
        val shownNow: Int = maxOf(0, now)
        val nowText: String = "NOW " + hex2(shownNow) + " · ${shownNow * 100 / 255} %."
        val typeByte: () -> Unit = {
            ctx.prompt(VFDW.upper(title), "One byte, two hex digits: 00 is dark, FF is full.", text = hex2(maxOf(0, now)),
                       keyboard = VFDKeyboard.hex) { typed ->
                val digits: String = typed.uppercase().filter { it in "0123456789ABCDEF" }.take(2)
                val value: Int? = if (digits.length == 2) digits.toIntOrNull(16) else null
                if (value != null) {
                    val next: String? = BandPattern.settingValue(hex, which, step, value)
                    if (next != null) {
                        VFDLabScreen.setPacket(ctx, next, "$title = $digits")
                    } else {
                        VFDLabScreen.setPacketMessage(ctx, noRoom)
                    }
                }
            }
        }
        VFDLabComposer.openOptionGallery(ctx, title, hex, options,
                                         note = "$nowText The level this step gives whatever follows the list.",
                                         extras = listOf(Extra("TYPE A BYTE…", typeByte))) { value ->
            BandPattern.settingValue(hex, which, step, value)
        }
    }

    // MARK: - A long effect in two parts

    /** Under STORED ON BAND: BUILD A LONG EFFECT, called out when this packet is too long to send. */
    fun longEffectRow(ctx: VFDContext, fb: VFDFrameBuffer, hex: String, c: Int, top: Int, w: Int): Int {
        var y: Int = top
        val tooLong: Boolean = ctx.cached("lab.toolong", hex) { HexUtils.legacyAdvertiseRejectReason(hex) != null }
        VFDLabScreen.ghostButton(fb, c, y, "BUILD A LONG EFFECT", action = { openSubPage(ctx, "longeffect") })
        y += VFDW.ctrlH + VFDW.gap
        if (tooLong) {
            y = VFDLabScreen.note(fb, c, y, w, "TOO LONG FOR ONE PACKET — BUILD A LONG EFFECT SENDS IT IN TWO PARTS.",
                                  VFDInk.highlight)
        }
        return y
    }

    /** The steps of body bytes [from, to) of [hex], one line each: "TITLE · BYTES". */
    private fun stepLines(hex: String, from: Int, to: Int): List<String> {
        val out: ArrayList<String> = ArrayList()
        for (s in BandComposer.steps(hex)) {
            if (s.start >= from && s.start < to) {
                out.add(VFDW.upper(s.title) + " · " + s.hex.uppercase())
            }
        }
        return out
    }

    /** BUILD A LONG EFFECT: the program cut in two at a step boundary. Part 1 is stored on the band
     *  as Stored 1, part 2 is the packet that runs it and then the rest. Both halves, the band
     *  engine's verdict, SEND PART 1 (STORE) and SEND PART 2. */
    fun longEffectPage(ctx: VFDContext, fb: VFDFrameBuffer, L: VFDLayout, m: LabModel, c: Int, top: Int, w: Int): Int {
        val hex: String = HexUtils.canonicalHex(m.built).uppercase()
        val id: Int = longEffectId
        val slotName: String = BandStored.name(id)
        var y: Int = subPageHeader(ctx, fb, c, top, w, "BUILD A LONG EFFECT")
        val msg: String? = m.state.loadMsg
        if (msg != null) {
            y = VFDLabScreen.note(fb, c, y, w, msg, VFDInk.highlight)
        }
        val intro: String = "One packet carries only so much. The band can keep 17 program bytes as $slotName" +
            ": part 1 goes there, part 2 is a packet that runs $slotName" +
            " and then the rest. Send part 1, let it finish, then send part 2."
        y = VFDLabScreen.note(fb, c, y, w, intro, VFDInk.text)
        val cache: Splitting = splitting(ctx, hex)
        val parts: BandStored.Split? = cache.split
        if (parts == null) {
            y = VFDLabScreen.note(fb, c, y, w, VFDW.upper("Cannot split this one"), VFDInk.highlight)
            y = VFDLabScreen.note(fb, c, y, w, cache.refusal, VFDInk.text)
            return VFDLabScreen.note(fb, c, y, w, neverSplit)
        }
        val firstBytes: Int = cache.cut - 2
        val storeHex: String = cache.storeHex
        val callHex: String = parts.call
        val known: ByteArray? = BandStored.known(id)
        val sent: Boolean = known != null && known.contentEquals(parts.store)
        val ic: Int = c + 5
        val iw: Int = w - 10

        // Part 1.
        var r: Int = y + 4
        fb.text(ic, r, VFDText.fit("PART 1 · KEPT ON THE BAND AS " + VFDW.upper(slotName), iw), VFDSize.small, VFDInk.dim)
        r += VFDW.line + 1
        for (ln in cache.part1) {
            fb.text(ic, r, VFDText.fit(ln, iw), VFDSize.small, VFDInk.text)
            r += VFDW.line
        }
        val storeFits: Boolean = storeHex.isNotEmpty() &&
            ctx.cached("lab.long.fits", storeHex) { HexUtils.legacyAdvertiseRejectReason(storeHex) == null }
        val storeLine: String = "$firstBytes OF ${BandStored.size} BYTES · PACKET ${storeHex.length / 2} BYTES · " +
            (if (storeFits) "PLAYS NOTHING BY ITSELF" else "TOO LONG TO SEND")
        for (ln in VFDLabScreen.wrap(storeLine, iw)) {
            fb.text(ic, r, ln, VFDSize.small, if (storeFits) VFDInk.highlight else VFDInk.text)
            r += VFDW.line
        }
        fb.box(c, y, w, r - y + 3, if (sent) VFDInk.highlight else VFDInk.dim)
        y = r + 3 + VFDW.gap

        // Part 2, with the engine's verdict once part 1 is on the band.
        val check: BandCheck = cache.check
        r = y + 4
        fb.text(ic, r, VFDText.fit("PART 2 · THE PACKET THAT RUNS IT", iw), VFDSize.small, VFDInk.dim)
        r += VFDW.line + 1
        for (ln in cache.part2) {
            fb.text(ic, r, VFDText.fit(ln, iw), VFDSize.small, VFDInk.text)
            r += VFDW.line
        }
        for (ln in VFDLabScreen.wrapLines(VFDW.upper(check.headline), iw - 4, maxLines = 3)) {
            fb.text(ic, r, ln, VFDSize.small, VFDInk.highlight)
            r += VFDW.line
        }
        for (line in check.notes) {
            for (ln in VFDLabScreen.wrap(line, iw)) {
                fb.text(ic, r, ln, VFDSize.small, VFDInk.text)
                r += VFDW.line
            }
        }
        fb.text(ic, r, "${callHex.length / 2} BYTES · WITH PART 1 STORED", VFDSize.small, VFDInk.dim)
        r += VFDW.line
        fb.box(c, y, w, r - y + 3, if (check.plays) VFDInk.highlight else VFDInk.dim)
        y = r + 3 + VFDW.gap

        // The two parts playing together, as the band will show them.
        if (check.plays) {
            val face = 29
            VFDLabFaces.smallFace(fb, c, y, longEffectLeds(callHex, id, parts.store, ctx.time), face)
            var tr: Int = y + 4
            for (ln in VFDLabScreen.wrap("BOTH PARTS TOGETHER, AS THE BAND PLAYS THEM", w - face - 8)) {
                fb.text(c + face + 8, tr, ln, VFDSize.small, VFDInk.text)
                tr += VFDW.line
            }
            fb.wantsAnimation = true
            y += face + VFDW.gap + 2
        }

        if (cache.overflows) {
            y = VFDLabScreen.note(fb, c, y, w, "This program is over ${BandStored.slotBytes} bytes: sent whole it would overflow the band's program slot and not play as written. In two parts each fits.")
        }
        val status: String = if (sent) {
            "PART 1 IS ON THE BAND (AS FAR AS THE APP KNOWS). NOW SEND PART 2."
        } else {
            "SEND PART 1 FIRST. THE BAND SHOWS NOTHING FOR IT."
        }
        y = VFDLabScreen.note(fb, c, y, w, status, VFDInk.highlight)
        val lab1 = "SEND PART 1 (STORE)"
        val bw1: Int = VFDText.width(lab1) + 12
        VFDW.button(fb, L, c, y, bw1, lab1, primary = !sent, enabled = storeFits, action = {
            VFDLabScreen.transmit(ctx, storeHex, "Long effect part 1 · store $slotName")
            BandStored.remember(id, parts.store)
            VFDLabComposer.storedChanged(ctx)
            VFDLabScreen.setPacketMessage(ctx, "Part 1 sent to the band as $slotName — wait for the send to finish, then SEND PART 2")
        })
        y += VFDW.ctrlH + VFDW.gap + 1
        val lab2 = "SEND PART 2"
        val bw2: Int = VFDText.width(lab2) + 12
        VFDW.button(fb, L, c, y, bw2, lab2, primary = sent, enabled = check.plays, action = {
            VFDLabScreen.transmit(ctx, callHex, "Long effect part 2")
            val said: String = if (sent) {
                "Part 2 sent — the band runs $slotName and then the rest"
            } else {
                "Part 2 sent — it only plays on a band that already holds part 1"
            }
            VFDLabScreen.setPacketMessage(ctx, said)
        })
        y += VFDW.ctrlH + VFDW.gap + 1
        if (sent) {
            VFDLabScreen.ghostButton(fb, c, y, "KEEP PART 2 AS THE LAB'S PACKET", action = {
                closeSubPage(ctx)
                VFDLabScreen.setPacket(ctx, callHex, "This packet now runs $slotName and then the rest — SAVE it to send it again (send part 1 again if the band lost it)")
            })
            y += VFDW.ctrlH + VFDW.gap
        }
        y = VFDLabScreen.note(fb, c, y, w, "The two packets carry different repeat guards, so the band takes part 2 right after part 1. The band keeps $slotName until another effect is stored over it.")
        return VFDLabScreen.note(fb, c, y, w, neverSplit)
    }

    /** The five LEDs of the call packet at [time] with part 1 taken as stored (null = off). The
     *  timeline is worked out once per packet. */
    private fun longEffectLeds(callHex: String, id: Int, store: ByteArray, time: Double): List<VFDRGB?> {
        if (longHex != callHex || !longStore.contentEquals(store)) {
            longHex = callHex
            longStore = store
            longTimeline = BandStored.assuming(id, store) { BandFrameGenerator.timeline(callHex) }
        }
        return VFDLabFaces.leds(longTimeline, time)
    }
}
