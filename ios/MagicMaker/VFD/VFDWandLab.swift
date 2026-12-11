import SwiftUI
import UIKit

/// WAND tab → LAB: guided experiments on wand-only codes (WandLab). One step at a time: PREV and
/// NEXT move and send, AGAIN repeats, the buttons under it record what the wand did. The log is
/// kept per wand and COPY puts it on the clipboard as text.
@MainActor
enum VFDWandLab {
    private static let experimentKey: String = "lab.experiment"
    private static let stepKey: String = "lab.step"
    private static let wandKey: String = "lab.wand"
    private static let noteKey: String = "lab.note"

    /// The Starlight frame to test with: the newest code heard from a wand (its serial, and the
    /// code itself as one step), else the app's template serial.
    private static func starlightBase(_ ctx: VFDContext) -> (serial: String, learned: String?) {
        var newest: MagicPacket? = nil
        for packet in ctx.store.learnedStarlightPackets() {
            if StarlightColors.isNewWandHex(packet.hex) { continue }
            if let kept = newest, kept.id >= packet.id { continue }
            newest = packet
        }
        if let packet = newest, let serial = WandLab.starlightSerial(of: packet.hex) {
            return (serial: serial, learned: packet.hex)
        }
        return (serial: WandLab.legacySerial, learned: nil)
    }

    private static func list(_ ctx: VFDContext, _ wand: Int) -> [WandLab.Experiment] {
        let base = starlightBase(ctx)
        return WandLab.experiments(wand: wand, serial: base.serial, learned: base.learned)
    }

    private static func current(_ ctx: VFDContext, _ ui: VFDUIState)
        -> (experiment: WandLab.Experiment, index: Int, wand: Int) {
        let wand: Int = min(max(0, ui.int(wandKey)), WandLab.wands.count - 1)
        let experiment: WandLab.Experiment = WandLab.experiment(ui.string(experimentKey), in: list(ctx, wand))
        let index: Int = min(max(0, ui.int(stepKey)), experiment.steps.count - 1)
        return (experiment: experiment, index: index, wand: wand)
    }

    /// The lab from row `top` to `bottom` (the controls panel starts there).
    static func draw(_ ctx: VFDContext, _ ui: VFDUIState, _ fb: VFDFrameBuffer, top: Int, bottom: Int) {
        let L: VFDLayout = ctx.L
        let c: Int = L.left
        let w: Int = L.width
        let now = current(ctx, ui)
        let step: WandLab.Step = now.experiment.steps[now.index]
        let log: [String: String] = WandLab.loadLog()
        fb.pushClip(0, top, fb.cols, max(0, bottom - top))
        var y: Int = top + 2

        y = VFDW.options(fb, L, c, y, w, WandLab.wands, selected: now.wand, label: "Testing on", name: "lab.wand",
                         columns: 2, onSelect: { (index: Int) in
                             ui.setInt(wandKey, index)
                             ui.setString(experimentKey, "")
                             ui.setInt(stepKey, 0)
                         })
        y = VFDW.field(fb, L, c, y, w, "Experiment", now.experiment.title, name: "field:EXPERIMENT", action: {
            VFDWandLab.pickExperiment(ctx, ui)
        })
        for lineText in VFDText.wrap(VFDW.upper(now.experiment.question), w).prefix(2) {
            fb.text(c, y + 1, lineText, .small, VFDInk.dim)
            y += VFDW.line
        }
        y += 2
        let position: String = "STEP " + String(now.index + 1) + "/" + String(now.experiment.steps.count) + " · " + step.label
        fb.textFit(c, y, position, w, .small, VFDInk.highlight)
        y += VFDW.line
        for lineText in VFDText.wrap("LOOK FOR: " + VFDW.upper(step.expect), w).prefix(2) {
            fb.text(c, y, lineText, .small, VFDInk.text)
            y += VFDW.line
        }
        var codeText: String = step.hexes.count == 1 ? String(step.hexes[0].dropFirst(4))
                                                     : String(step.hexes.count) + " PACKETS BACK TO BACK"
        // When the step is one New Wand code, say in a word where it sits and how much of it we
        // understand — the "what are we sending" read, at a glance. TRY A CODE opens the full table.
        if step.hexes.count == 1, let code = WandCodeExplorer.newWandCode(of: step.hexes[0]) {
            codeText += "  ·  " + WandCodeExplorer.summary(code: code)
        }
        fb.textFit(c, y, codeText, w, .small, VFDInk.dim)
        y += VFDW.line
        let wandOnly: Bool = step.hexes.allSatisfy { (hex: String) -> Bool in WandLab.bandIgnores(hex) }
        let bandLine: String = now.experiment.bandNote ?? (wandOnly ? "WAND ONLY · BANDS IGNORE THIS" : "BANDS PLAY THIS TOO")
        fb.textFit(c, y, bandLine, w, .small, wandOnly ? VFDInk.dim : VFDInk.highlight)
        y += VFDW.line + 2

        y = VFDW.buttons(fb, L, c, y, w, ["< Prev", "Again", "Next >"], primary: 2, onSelect: { (index: Int) in
            if index == 0 {
                VFDWandLab.move(ctx, ui, -1)
            } else if index == 1 {
                VFDWandLab.send(ctx, ui)
            } else {
                VFDWandLab.move(ctx, ui, 1)
            }
        })
        let saw: String = log[WandLab.entryKey(wand: now.wand, experiment: now.experiment.id, step: now.index)] ?? ""
        fb.textFit(c, y + 1, saw.isEmpty ? "WHAT DID THE WAND DO?" : "LOGGED: " + VFDW.upper(saw), w, .small,
                   saw.isEmpty ? VFDInk.dim : VFDInk.highlight)
        y += VFDW.line + 2
        let first: [String] = Array(WandLab.results.prefix(4))
        let second: [String] = Array(WandLab.results.dropFirst(4)) + ["Note…"]
        y = VFDW.buttons(fb, L, c, y, w, first, gap: 2, onSelect: { (index: Int) in
            VFDWandLab.record(ctx, ui, first[index])
        })
        y = VFDW.buttons(fb, L, c, y, w, second, gap: 2, onSelect: { (index: Int) in
            if index == second.count - 1 {
                VFDWandLab.askNote(ctx, ui)
            } else {
                VFDWandLab.record(ctx, ui, second[index])
            }
        })
        let copyLabel: String = "Copy log (" + String(log.count) + ")"
        y = VFDW.buttons(fb, L, c, y, w, ["Try a code…", "Decode…", copyLabel, "Clear log"], gap: 2, onSelect: { (index: Int) in
            if index == 0 {
                VFDWandLab.askCode(ctx, ui)
            } else if index == 1 {
                VFDWandLab.decodeCurrent(ctx, ui)
            } else if index == 2 {
                let base = VFDWandLab.starlightBase(ctx)
                UIPasteboard.general.string = WandLab.export(WandLab.loadLog(), serial: base.serial, learned: base.learned)
                ui.setString(noteKey, "LOG COPIED - PASTE IT ANYWHERE")
            } else {
                VFDWandLab.askClear(ctx, ui)
            }
        })
        let note: String = ui.string(noteKey)
        if !note.isEmpty {
            fb.textFit(c, y + 1, note, w, .small, VFDInk.highlight)
        }
        fb.popClip()
    }

    // MARK: Actions (from taps only)

    private static func pickExperiment(_ ctx: VFDContext, _ ui: VFDUIState) {
        var items: [VFDMenuItem] = []
        let wand: Int = min(max(0, ui.int(wandKey)), WandLab.wands.count - 1)
        for item in list(ctx, wand) {
            let id: String = item.id
            items.append(VFDMenuItem(item.title + " (" + String(item.steps.count) + ")", action: {
                ui.setString(experimentKey, id)
                ui.setInt(stepKey, 0)
                ui.setString(noteKey, "")
            }))
        }
        ctx.menu(title: "Wand experiment", items: items)
    }

    private static func send(_ ctx: VFDContext, _ ui: VFDUIState) {
        let now = current(ctx, ui)
        let step: WandLab.Step = now.experiment.steps[now.index]
        let label: String = "Wand lab " + step.label
        if step.hexes.count == 1 {
            ctx.tx.transmit(hex: step.hexes[0], label: label)
        } else {
            ctx.tx.transmitSequence(step.hexes, label: label)
        }
    }

    /// PREV / NEXT: move (stopping at the ends) and send the step landed on.
    private static func move(_ ctx: VFDContext, _ ui: VFDUIState, _ delta: Int) {
        let now = current(ctx, ui)
        let next: Int = min(max(0, now.index + delta), now.experiment.steps.count - 1)
        ui.setInt(stepKey, next)
        ui.setString(noteKey, "")
        send(ctx, ui)
    }

    private static func record(_ ctx: VFDContext, _ ui: VFDUIState, _ result: String) {
        let now = current(ctx, ui)
        let log: [String: String] = WandLab.record(WandLab.loadLog(), wand: now.wand, experiment: now.experiment.id,
                                                   step: now.index, result: result)
        WandLab.saveLog(log)
        ui.setString(noteKey, "")
    }

    private static func askNote(_ ctx: VFDContext, _ ui: VFDUIState) {
        ctx.prompt(title: "What did the wand do?", text: "", onDone: { (text: String) in
            VFDWandLab.record(ctx, ui, text)
        })
    }

    /// TRY A CODE: any 3-digit code, sent at once and logged under its own line when noted.
    private static func askCode(_ ctx: VFDContext, _ ui: VFDUIState) {
        ctx.prompt(title: "Wand code", message: "Three hex digits, for example F15 (red) or E95", text: "",
                   onDone: { (text: String) in
            guard let code = WandLab.parseCode(text) else {
                ui.setString(noteKey, "NOT A 3-DIGIT HEX CODE")
                return
            }
            ctx.tx.transmit(hex: WandLab.hex(code: code), label: "Wand code " + String(format: "%03X", code))
            ui.setString(noteKey, "SENT " + WandLab.describe(code: code) + " · " + WandCodeExplorer.summary(code: code))
            VFDWandLab.showDecode(ctx, ui, code: code)
        })
    }

    /// DECODE: the current step's code read field by field, if the step is one New Wand code.
    private static func decodeCurrent(_ ctx: VFDContext, _ ui: VFDUIState) {
        let now = current(ctx, ui)
        let step: WandLab.Step = now.experiment.steps[now.index]
        if step.hexes.count == 1, let code = WandCodeExplorer.newWandCode(of: step.hexes[0]) {
            showDecode(ctx, ui, code: code)
        } else {
            ui.setString(noteKey, "THIS STEP IS NOT ONE NEW WAND CODE")
        }
    }

    /// The field-by-field readout for one code: a menu of its fields, each tappable to read what
    /// that field means on the note line, with the whole packet's framing shown too.
    private static func showDecode(_ ctx: VFDContext, _ ui: VFDUIState, code: Int) {
        var items: [VFDMenuItem] = []
        for field in WandCodeExplorer.fields(code: code) {
            let head: String = field.name + " " + field.hex + " · " + field.confidence.rawValue
            let meaning: String = field.meaning
            items.append(VFDMenuItem(head, action: {
                ui.setString(noteKey, VFDW.upper(field.name + ": " + meaning))
            }))
        }
        ctx.menu(title: VFDW.upper(WandCodeExplorer.summary(code: code)), items: items)
    }

    private static func askClear(_ ctx: VFDContext, _ ui: VFDUIState) {
        ctx.confirm(title: "CLEAR THE WAND LOG?", message: "Every recorded result is removed.",
                    confirmLabel: "CLEAR", destructive: true) {
            WandLab.saveLog([:])
            ui.setString(noteKey, "LOG CLEARED")
        }
    }
}
