import SwiftUI

// The Lab's packet builder (standard theme), rebuilt on the band's own reading of a packet
// (BandComposer / BandCheck / BandBlocks): one packet, a verdict that is always on screen, the
// simple controls (look, colours, motion, timing, buzz, who gets it) and under them every step of
// the program, each one editable. Explanations sit behind the "?" of each section.
//
// Nothing here transmits; every change hands the whole new packet to `onChange`.

struct LabComposerPanel: View {
    /// The Lab's packet (the hex field).
    let hex: String
    let extended: Bool
    let savedSerial: String
    /// The whole packet after a change, and a few words on what changed.
    let onChange: (String, String) -> Void
    /// Send a packet other than the one being built (a "store on the band" packet): hex, label.
    var onSendOther: ((String, String) -> Void)? = nil

    @State private var undo: String = ""
    @State private var help: String = ""
    @State private var gallery: LabGalleryRequest? = nil
    @State private var editing: LabStepTarget? = nil
    @State private var adding: Bool = false
    @State private var message: String? = nil
    @State private var paramGroup: BandParam.Group? = nil
    @State private var typingParam: Int? = nil
    @State private var typingSlot: Int? = nil
    @State private var typedByte: String = ""

    private var packet: String { HexUtils.canonicalHex(hex).uppercased() }

    var body: some View {
        let p: String = packet
        let check: BandCheck = BandCheck.check(p, wakeAll: PacketFilters.wakeAllEnabled)
        let hasEffect: Bool = BandComposer.locate(p) != nil
        VStack(alignment: .leading, spacing: 10) {
            checkCard(check, p)
            if let msg = message {
                Text(msg.uppercased()).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.cyan)
            }
            startSection(p)
            if hasEffect {
                coloursSection(p)
                motionSection(p)
                timingSection(p)
                buzzSection(p)
                reachSection(p)
                stepsSection(p)
                parametersSection(p)
            } else if !p.isEmpty {
                LabPacketAnatomyView(hex: p, extended: extended, savedSerial: savedSerial, builderType: .raw,
                                     onEdit: { edited, title in apply(edited, "Edited " + title) })
            }
            actionRow(p, hasEffect)
        }
        .sheet(item: $gallery) { request in
            LabGallerySheet(request: request, onPick: { tile in
                gallery = nil
                apply(tile.hex, tile.change)
            }, onCancel: { gallery = nil })
        }
        .sheet(item: $editing) { target in
            LabStepEditorSheet(packet: target.packet, index: target.index, onApply: { edited, what in
                editing = nil
                apply(edited, what)
            }, onCancel: { editing = nil })
        }
        .alert("TYPE A BYTE", isPresented: Binding(get: { typingParam != nil }, set: { on in if !on { typingParam = nil } })) {
            TextField("00–FF", text: $typedByte)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Button("SET") {
                let digits: String = String(typedByte.uppercased().filter { "0123456789ABCDEF".contains($0) }.prefix(2))
                if let id = typingParam, digits.count == 2, let v = Int(digits, radix: 16) { setParam(packet, id, v, slot: typingSlot) }
                typingParam = nil
            }
            Button("CANCEL", role: .cancel) { typingParam = nil }
        } message: {
            Text("Two hex digits. 00–7F is a fixed amount, 80 and up follows a driver.")
        }
        .confirmationDialog("ADD A STEP", isPresented: $adding, titleVisibility: .visible) {
            ForEach(BandBlocks.addableSteps.indices, id: \.self) { i in
                Button(BandBlocks.addableSteps[i].name) {
                    let choice = BandBlocks.addableSteps[i]
                    if let next = BandComposer.appendingStep(packet, choice.bytes) {
                        apply(next, "Added " + choice.name)
                    } else {
                        message = "No room for another step (31 bytes at most)"
                    }
                }
            }
        }
    }

    private func apply(_ edited: String?, _ what: String) {
        guard let next = edited else {
            message = "That change does not fit in the packet"
            return
        }
        let now: String = packet
        let clean: String = HexUtils.canonicalHex(next).uppercased()
        if clean.isEmpty || clean == now { return }
        undo = now
        message = what
        onChange(clean, what)
    }

    // MARK: - Verdict

    private func checkCard(_ check: BandCheck, _ p: String) -> some View {
        let tone: Color = check.level == .bad ? MMTheme.error : (check.level == .ok ? MMTheme.cyan : MMTheme.amber)
        return VStack(alignment: .leading, spacing: 3) {
            Text("WHAT THE BAND WILL DO").font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
            Text(check.headline.uppercased())
                .font(MMTheme.techHeader())
                .foregroundStyle(tone)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(check.notes.indices, id: \.self) { i in
                Text(check.notes[i])
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(MMTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("\(p.count / 2) BYTES").font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(tone.opacity(0.7), lineWidth: 1))
    }

    // MARK: - Section header with its "?"

    private func header(_ title: String, _ id: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.cyan)
                Spacer(minLength: 0)
                Button {
                    help = help == id ? "" : id
                } label: {
                    Image(systemName: help == id ? "questionmark.circle.fill" : "questionmark.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(MMTheme.cyanDim)
                        .frame(width: 30, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if help == id {
                Text(text)
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(MMTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A row that opens an attached dropdown list of choices: "LABEL  value ⌄".
    private func choiceRow(_ label: String, _ value: String, _ options: [(value: Int, label: String)], _ current: Int,
                           _ pick: @escaping (Int) -> Void) -> some View {
        let dropdownOpts: [MMAttachedDropdownOption] = options.enumerated().map { (i: Int, opt: (value: Int, label: String)) in
            MMAttachedDropdownOption(id: "c-\(i)-\(opt.value)", title: opt.label, selected: opt.value == current) {
                pick(opt.value)
            }
        }
        return MMAttachedDropdown(options: dropdownOpts) {
            HStack(spacing: 6) {
                Text(label.uppercased()).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                Text(value.uppercased())
                    .font(MMTheme.techLabel(10))
                    .foregroundStyle(MMTheme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(MMTheme.cyanDim)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 32)
            .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(MMTheme.panelLine, lineWidth: 1))
        }
    }

    // MARK: - 1 Start

    private func startSection(_ p: String) -> some View {
        let tiles: [LabGalleryTile] = LabComposerPanel.startTiles(extended)
        let current: LabGalleryTile? = tiles.first(where: { $0.hex == p })
        return VStack(alignment: .leading, spacing: 6) {
            header("1 · START FROM", "start", "Pick a whole effect to begin with. Every tile is playing exactly what the band would show. Then change anything below.")
            Button {
                gallery = LabGalleryRequest(id: "looks", title: "START FROM", tiles: tiles, selectedHex: p)
            } label: {
                HStack(spacing: 10) {
                    LabBandTile(hex: p).frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text((current?.name ?? "Your own packet").uppercased())
                            .font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.textPrimary)
                        Text("TAP TO BROWSE \(tiles.count) LOOKS").font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.cyanDim)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "square.grid.2x2").foregroundStyle(MMTheme.cyanDim)
                }
                .padding(8)
                .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(MMTheme.panelLine, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    static func startTiles(_ extended: Bool) -> [LabGalleryTile] {
        var out: [LabGalleryTile] = BandBlocks.looks.map {
            LabGalleryTile(name: $0.name, hex: HexUtils.canonicalHex($0.hex).uppercased(), change: "Started from " + $0.name)
        }
        out.append(LabGalleryTile(name: "Wake ping only", hex: HexUtils.canonicalHex(PacketBuilder.wakeupPing).uppercased(),
                                  change: "Started from the wake ping"))
        if extended {
            for e in LabPacketBuilder.experiments {
                out.append(LabGalleryTile(name: "Experiment: " + e.name, hex: HexUtils.canonicalHex(e.hex).uppercased(),
                                          change: "Started from an experiment"))
            }
        }
        return out
    }

    // MARK: - 2 Colours

    private func coloursSection(_ p: String) -> some View {
        let cur = BandComposer.colours(p)
        let layouts: [BandComposer.Layout] = BandComposer.Layout.allCases
        let options: [(value: Int, label: String)] = layouts.indices.map { (value: $0, label: layouts[$0].label) }
        var layoutName: String = BandComposer.Layout.none.label
        var selected: Int = layouts.firstIndex(of: .none) ?? -1
        if let now = cur {
            if let layout = now.layout {
                layoutName = layout.label
                selected = layouts.firstIndex(of: layout) ?? -1
            } else {
                layoutName = "Custom · \(now.colours.count) colour" + (now.colours.count == 1 ? "" : "s")
                selected = -1
            }
        }
        let have: [Int] = cur?.colours ?? []
        let custom: [Int: BandComposer.SlotRGB] = BandComposer.customColours(p)
        let fields: [StepField] = (cur?.step.fields ?? []).filter { $0.kind == .palette }
        return VStack(alignment: .leading, spacing: 6) {
            header("2 · COLOURS", "colours", "Which LEDs light and in what colour. The centre is LED 0; the corners go clockwise from top-right. Some effects bring their own colours and ignore these.")
            choiceRow("Layout", layoutName, options, selected) { picked in
                guard picked >= 0, picked < layouts.count else { return }
                let seed: [Int] = have.isEmpty ? [0x1B, 0x15, 0x19, 0x16, 0x04] : have
                apply(BandComposer.settingColours(p, layouts[picked], seed), "Layout: " + layouts[picked].label)
            }
            if let now = cur {
                ForEach(fields.indices, id: \.self) { k in
                    if k < now.colours.count {
                        let slot: String = now.layout?.slotLabel(k) ?? fields[k].label
                        let target: Int? = BandComposer.slotOfColour(p, k)
                        let rgb: BandComposer.SlotRGB? = target.flatMap { custom[$0] }
                        LabPaletteStrip(label: slot, selected: now.colours[k], custom: rgb, onAny: target == nil ? nil : { typed in
                            guard let t = target, let value = BandComposer.slotRGB(displayHex: typed) else {
                                message = "A colour is six hex digits, like FF8800"
                                return
                            }
                            if let next = BandComposer.settingCustomColour(p, t, value) {
                                apply(next, slot + ": any colour #" + BandComposer.displayHex(value))
                            } else {
                                message = "No room left in the packet for an RGB colour — remove a step first"
                            }
                        }) { picked in
                            var base: String = p
                            if let t = target, rgb != nil { base = BandComposer.settingCustomColour(p, t, nil) ?? p }
                            apply(BandComposer.setting(base, now.step, fields[k], to: picked), slot + ": " + BandBlocks.colourLabel(picked))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3 Motion

    private func motionSection(_ p: String) -> some View {
        let motion: BandComposer.Motion = BandComposer.motion(p)
        return VStack(alignment: .leading, spacing: 6) {
            header("3 · MOTION", "motion", "What the colours do over time. Each tile plays this packet with that motion. Rotate and Shuffle move your colours; the built-ins are effects stored in the band, and the ones marked OWN COLOURS ignore yours.")
            Button {
                var tiles: [LabGalleryTile] = []
                for ch in BandBlocks.motions {
                    guard let h = BandComposer.settingMotion(p, ch.motion) else { continue }
                    var own: Bool = false
                    if case .builtIn(let id) = ch.motion { own = !(BandBlocks.builtIn(id)?.usesColours ?? true) }
                    tiles.append(LabGalleryTile(name: own ? ch.name + " · own colours" : ch.name, hex: h, change: "Motion: " + ch.name))
                }
                gallery = LabGalleryRequest(id: "motions", title: "MOTION", tiles: tiles, selectedHex: p)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles").foregroundStyle(MMTheme.cyanDim).frame(width: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(BandBlocks.motionName(motion).uppercased())
                            .font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.textPrimary).lineLimit(1)
                        Text("TAP TO SEE EVERY MOTION PLAY").font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.cyanDim)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "square.grid.2x2").foregroundStyle(MMTheme.cyanDim)
                }
                .padding(8)
                .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(MMTheme.panelLine, lineWidth: 1))
            }
            .buttonStyle(.plain)
            scenesRows(p)
            storedRow(p)
            motionFacts(p)
        }
    }

    /// STORED ON BAND: keep this program on the band (opcode 14) and call a kept one from any packet.
    @ViewBuilder
    private func storedRow(_ p: String) -> some View {
        if let sendOther = onSendOther {
            let opts: [MMAttachedDropdownOption] = storedDropdownOptions(p, sendOther: sendOther)
            MMAttachedDropdown(options: opts) {
                HStack {
                    Text("STORED ON BAND").font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                    Spacer(minLength: 4)
                    Text("KEEP 17 BYTES ON THE BAND · CALL THEM LATER").font(MMTheme.techLabel(8)).foregroundStyle(MMTheme.cyanDim)
                    Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(MMTheme.cyanDim)
                }
                .padding(.horizontal, 8).padding(.vertical, 8)
                .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(MMTheme.panelLine, lineWidth: 0.5))
            }
        }
    }

    private func storedDropdownOptions(_ p: String, sendOther: @escaping (String, String) -> Void) -> [MMAttachedDropdownOption] {
        var opts: [MMAttachedDropdownOption] = []
        for id in BandStored.ids {
            opts.append(MMAttachedDropdownOption(id: "store-\(id)", title: "Send this to the band as " + BandStored.name(id)) {
                guard let program = BandStored.program(p), let store = BandStored.storePacket(program, id: id) else {
                    message = "Too long to store: the band keeps 17 program bytes (colours + motion, without the buzz)"
                    return
                }
                sendOther(store, "Store " + BandStored.name(id))
                BandStored.remember(id, program)
                message = BandStored.name(id) + " sent to the band — now use it in any packet"
            })
            if BandStored.known(id) != nil {
                opts.append(MMAttachedDropdownOption(id: "use-\(id)", title: "Use " + BandStored.name(id) + " in this packet") {
                    apply(BandStored.callPacket(p, id: id), "This packet now runs " + BandStored.name(id) + " — add steps after it")
                })
                opts.append(MMAttachedDropdownOption(id: "forget-\(id)", title: "Forget " + BandStored.name(id), destructive: true) {
                    BandStored.remember(id, nil)
                    message = BandStored.name(id) + " forgotten by the app"
                })
            }
        }
        return opts
    }

    private func sceneOptions(last: Bool, removable: Bool) -> [(value: Int, label: String)] {
        var out: [(value: Int, label: String)] = []
        for h in BandScenes.holdChoices(last: last) { out.append((value: h, label: "Hold " + BandScenes.holdText(h))) }
        if removable { out.append((value: -1, label: "Remove this scene")) }
        return out
    }

    /// SCENES: a looping sequence of looks, each held for a while.
    @ViewBuilder
    private func scenesRows(_ p: String) -> some View {
        if let scenes = BandScenes.scenes(p) {
            ForEach(scenes.indices, id: \.self) { n in
                let last: Bool = n == scenes.count - 1
                let options: [(value: Int, label: String)] = sceneOptions(last: last, removable: scenes.count > 1)
                choiceRow("Scene \(n + 1) of \(scenes.count)", "Hold " + BandScenes.holdText(scenes[n].hold), options, scenes[n].hold) { picked in
                    var edit: [BandScenes.Scene] = scenes
                    if picked == -1 { edit.remove(at: n) } else { edit[n].hold = picked }
                    apply(BandScenes.setting(p, edit), picked == -1 ? "Scene removed" : "Scene \(n + 1): hold " + BandScenes.holdText(picked))
                }
                if let step = BandScenes.colourStep(p, n) {
                    let fields: [StepField] = step.fields.filter { $0.kind == .palette }
                    ForEach(fields.indices, id: \.self) { k in
                        LabPaletteStrip(label: "Scene \(n + 1) · " + fields[k].label, selected: BandComposer.value(p, step, fields[k]) ?? 0) { picked in
                            apply(BandComposer.setting(p, step, fields[k], to: picked), "Scene \(n + 1): " + BandBlocks.colourLabel(picked))
                        }
                    }
                }
            }
            Button {
                var edit: [BandScenes.Scene] = scenes
                if let tail = scenes.last { edit.append(BandScenes.Scene(colour: BandScenes.variation(of: tail.colour), hold: tail.hold)) }
                if let next = BandScenes.setting(p, edit) {
                    apply(next, "Scene \(edit.count) added")
                } else {
                    message = "No room: a sequence is 19 bytes at most — use one-colour scenes for up to six"
                }
            } label: {
                Text("+ ADD SCENE").font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.cyan)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(MMTheme.cyanDim, lineWidth: 1))
            }
            .buttonStyle(.plain)
        } else {
            Button {
                if let next = BandScenes.starting(p) {
                    apply(next, "Two scenes that take turns — set each one's colours and time below")
                } else {
                    message = "These colours are too long for a sequence — pick a simpler layout first"
                }
            } label: {
                Text("MAKE A SCENE SEQUENCE").font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.cyan)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(MMTheme.cyanDim, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Parameters

    private func setParam(_ p: String, _ id: Int, _ value: Int, slot: Int? = nil, knob: String = "") {
        if let next = BandMotion.setting(p, id, arg: slot, to: value) {
            apply(next, (knob.isEmpty ? BandParams.name(id) : knob) + " = " + BandParams.valueText(id, value))
        } else {
            message = "No room left in the packet for that — remove a step first"
        }
    }

    /// One engine parameter as an attached dropdown of its choices: "NAME  value".
    private func paramRow(_ p: String, _ id: Int, _ value: Int, set: Bool, slot: Int? = nil, knob: String = "") -> some View {
        let options = BandParams.options(id)
        var dropdownOpts: [MMAttachedDropdownOption] = options.enumerated().map { (i: Int, opt: (value: Int, label: String)) in
            MMAttachedDropdownOption(id: "p-\(id)-\(i)-\(opt.value)", title: opt.label, selected: opt.value == value) {
                setParam(p, id, opt.value, slot: slot, knob: knob)
            }
        }
        dropdownOpts.append(MMAttachedDropdownOption(id: "p-\(id)-type", title: "Type a byte…") {
            typedByte = String(format: "%02X", value)
            typingSlot = slot
            typingParam = id
        })
        return MMAttachedDropdown(options: dropdownOpts) {
            HStack(alignment: .top, spacing: 6) {
                Text((slot == nil ? BandParams.name(id) : "KNOB · " + knob).uppercased())
                    .font(MMTheme.techLabel(9)).foregroundStyle(set ? MMTheme.cyan : MMTheme.textDim)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Text(BandParams.valueText(id, value))
                    .font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textPrimary)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(MMTheme.cyanDim)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MMTheme.panel.opacity(set ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(MMTheme.panelLine, lineWidth: 0.5))
        }
    }

    /// What the motion sets up, in words: one row per parameter it changed.
    private func motionFacts(_ p: String) -> some View {
        let facts: [BandMotionFact] = BandMotion.facts(p)
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(facts.indices, id: \.self) { i in
                paramRow(p, facts[i].param, facts[i].value, set: true, slot: facts[i].arg, knob: facts[i].arg == nil ? "" : facts[i].name)
            }
        }
    }

    private func parametersSection(_ p: String) -> some View {
        let loc = BandComposer.locate(p)
        let now: [Int] = loc.flatMap { BandEngine.parameters(body: $0.body) } ?? []
        let idle: [Int] = BandEngine.defaultParameters
        let groups: [BandParam.Group] = BandParam.Group.allCases.filter { $0 != .internalState }
        return VStack(alignment: .leading, spacing: 4) {
            header("8 · EVERY PARAMETER", "params", "The engine's own settings. Every effect works by setting these: what each LED shows, brightness, three oscillators, gradients, patterns. Set any of them here; a value can be fixed or FOLLOW an oscillator, a pattern or random.")
            if !now.isEmpty {
                ForEach(groups, id: \.self) { g in
                    let params: [BandParam] = BandParams.inGroup(g).filter { $0.id < now.count }
                    let changed: Int = params.filter { now[$0.id] != idle[$0.id] }.count
                    Button {
                        paramGroup = paramGroup == g ? nil : g
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: paramGroup == g ? "minus" : "plus")
                                .font(.system(size: 9, weight: .bold)).foregroundStyle(MMTheme.cyanDim).frame(width: 14)
                            Text(g.rawValue.uppercased()).font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.textPrimary)
                            Spacer(minLength: 0)
                            Text(changed > 0 ? "\(changed) SET" : "\(params.count)")
                                .font(MMTheme.techLabel(9)).foregroundStyle(changed > 0 ? MMTheme.cyan : MMTheme.textDim)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if paramGroup == g {
                        ForEach(params.indices, id: \.self) { i in
                            paramRow(p, params[i].id, now[params[i].id], set: now[params[i].id] != idle[params[i].id])
                        }
                    }
                }
            }
        }
    }

    // MARK: - 4 Timing

    private func timingRow(_ p: String, _ t: BandComposer.Timing, _ label: String, _ kind: StepField.Kind, _ current: Int,
                           _ change: @escaping (inout BandComposer.Timing, Int) -> Void) -> some View {
        let options = BandComposer.options(StepField(offset: 0, kind: kind, label: label))
        var value: String = options.first(where: { $0.value == current })?.label ?? ""
        if value.isEmpty {
            value = kind == .startDelay ? "After " + BandComposer.seconds(current * 20) : "\(current)"
        }
        return choiceRow(label, value, options, current) { picked in
            var next: BandComposer.Timing = t
            change(&next, picked)
            apply(BandComposer.settingTiming(p, next), label + " changed")
        }
    }

    private func timingSection(_ p: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header("4 · TIMING", "timing", "The band draws 30 frames a pass. Speed is how long each frame lasts, Plays is how many passes, Fade is the fade-out at the end, Start delays the beginning, Hold keeps the last image into the fade.")
            if let t = BandComposer.timing(p) {
                timingRow(p, t, "Speed", .speed, t.speed) { $0.speed = $1 }
                timingRow(p, t, "Plays", .repeats, t.repeats) { $0.repeats = $1 }
                timingRow(p, t, "Fade", .fade, t.fade) { $0.fade = $1 }
                timingRow(p, t, "Start", .startDelay, t.startDelay) { $0.startDelay = $1 }
                timingRow(p, t, "Hold", .hold, t.hold) { $0.hold = $1 }
                Text(t.summary.uppercased()).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
            }
        }
    }

    // MARK: - 5 Buzz, 6 reach

    private func buzzSection(_ p: String) -> some View {
        let current: Int = BandComposer.buzz(p)
        let options: [(value: Int, label: String)] = BandBlocks.buzzOptions
        return VStack(alignment: .leading, spacing: 6) {
            header("5 · BUZZ", "buzz", "The vibration pattern at the end of the program. The band has eleven; the times are the firmware's own. A band can have vibration switched off from the park app.")
            choiceRow("Buzz", BandBlocks.buzzLabel(current), options, current) { picked in
                BandBuzzPlayer.play(picked)
                apply(BandComposer.settingBuzz(p, picked), BandBlocks.buzzLabel(picked))
            }
            if current >= 1 && current <= 11 {
                Button { BandBuzzPlayer.play(current) } label: {
                    Text("FEEL THIS BUZZ ON THE PHONE").font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.cyan)
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(MMTheme.cyanDim, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func reachSection(_ p: String) -> some View {
        let dbm: Int? = BandComposer.rangeDbm(p)
        var ranges: [(value: Int, label: String)] = [(0, "No wake record")]
        for o in BandComposer.rangeOptions { ranges.append((o.dbm, o.label)) }
        let rangeName: String = dbm.map { now in BandComposer.rangeOptions.first(where: { $0.dbm == now })?.label ?? "\(now) dBm" } ?? "No wake record"
        let channel: Int = BandComposer.channel(p)
        let guards: [(value: Int, label: String)] = [(0, "None"), (1, "Marker E1"), (2, "Marker E2"), (3, "Marker E3"), (4, "Marker E0")]
        let fields: [BandComposer.WakeField] = dbm == nil ? [] : BandComposer.WakeField.allCases
        return VStack(alignment: .leading, spacing: 6) {
            header("6 · WHO GETS IT", "reach", "RANGE is how strong the signal must be for a band to react: every band, or only ones close to the transmitter. STAYS ENGAGED is how long the band keeps listening afterwards. REPEAT GUARD: bands ignore a packet whose marker they took in the last 5 s, so one broadcast plays once instead of restarting; RE-FIRE EVERY SEND (Settings) changes the marker on each send so sending again always plays.")
            choiceRow("Range", rangeName, ranges, dbm ?? 0) { picked in
                apply(BandComposer.settingRange(p, picked == 0 ? nil : picked), "Range changed")
            }
            ForEach(fields, id: \.self) { f in
                let now: Int = BandComposer.wakeValue(p, f) ?? 0
                choiceRow(f.label, f.options.first(where: { $0.value == now })?.label ?? "\(now)", f.options, now) { picked in
                    apply(BandComposer.settingWake(p, f, picked), f.label + " changed")
                }
            }
            choiceRow("Repeat guard", guards.first(where: { $0.value == channel })?.label ?? "?", guards, channel) { picked in
                apply(BandComposer.settingChannel(p, picked), picked == 0 ? "No repeat guard" : "Repeat guard set")
            }
        }
    }

    // MARK: - 7 Steps

    private func stepsSection(_ p: String) -> some View {
        let steps: [ProgramStep] = BandComposer.steps(p)
        return VStack(alignment: .leading, spacing: 4) {
            header("7 · EVERY STEP — TAP TO CHANGE", "steps", "The program exactly as the band reads it, one row per instruction. Tap a row to change it, type its bytes, or remove it. The first two rows are the timing bytes.")
            ForEach(steps.indices, id: \.self) { i in
                Button {
                    editing = LabStepTarget(id: "\(i):" + p, packet: p, index: i)
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text(steps[i].hex.isEmpty ? "—" : steps[i].hex)
                            .font(MMTheme.techLabel(9))
                            .foregroundStyle(MMTheme.cyan)
                            .frame(width: 74, alignment: .leading)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(steps[i].title.uppercased()).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textPrimary)
                            Text(steps[i].detail)
                                .font(MMTheme.techLabel(8))
                                .foregroundStyle(MMTheme.textDim)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "pencil").font(.system(size: 9)).foregroundStyle(MMTheme.cyanDim)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func actionRow(_ p: String, _ hasEffect: Bool) -> some View {
        HStack(spacing: 8) {
            if hasEffect {
                Button { adding = true } label: {
                    Text("ADD A STEP").font(MMTheme.techLabel()).frame(minHeight: 30)
                }
                .buttonStyle(.bordered)
                .tint(MMTheme.cyan)
            }
            if !undo.isEmpty && undo != p {
                Button {
                    let before: String = undo
                    apply(before, "Undid the last change")
                } label: {
                    Text("UNDO").font(MMTheme.techLabel()).frame(minHeight: 30)
                }
                .buttonStyle(.bordered)
                .tint(MMTheme.cyanDim)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - A band face playing one packet

/// A small band face that plays `hex` exactly as the band would (its frames, repeats, fade), on a loop.
/// Drawn in the SETTINGS → BAND DISPLAY look, from the shared timeline cache and clock (BandLoopFace).
struct LabBandTile: View {
    let hex: String

    init(hex: String) {
        self.hex = hex
    }

    var body: some View {
        BandLoopFace(hex: hex, cells: 29)
            .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - Gallery

struct LabGalleryTile: Equatable {
    let name: String
    let hex: String
    /// What picking it is called in the builder's message line.
    let change: String
}

struct LabGalleryRequest: Identifiable {
    let id: String
    let title: String
    let tiles: [LabGalleryTile]
    let selectedHex: String
}

/// A grid of live band faces, one per choice. Tap one to take it.
private struct LabGallerySheet: View {
    let request: LabGalleryRequest
    let onPick: (LabGalleryTile) -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                    ForEach(request.tiles.indices, id: \.self) { i in
                        tile(request.tiles[i])
                    }
                }
                .padding(12)
            }
            .background(MMTheme.navy)
            .mmFullWidth()
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("CLOSE") { onCancel() } }
            }
        }
    }

    private func tile(_ t: LabGalleryTile) -> some View {
        let selected: Bool = t.hex == request.selectedHex
        return Button {
            onPick(t)
        } label: {
            VStack(spacing: 4) {
                LabBandTile(hex: t.hex).frame(height: 76)
                Text(t.name.uppercased())
                    .font(MMTheme.techLabel(8))
                    .foregroundStyle(selected ? MMTheme.cyan : MMTheme.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .top)
            }
            .padding(6)
            .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? MMTheme.cyan : MMTheme.panelLine, lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Palette strip

/// One colour of the packet: a block in its true colour with its hex code. A tap opens the band's
/// 32 palette entries as a grid of colour blocks, each with its code.
struct LabPaletteStrip: View {
    let label: String
    let selected: Int
    /// The slot's any-colour value, when it has one (it then wins over the palette colour).
    var custom: BandComposer.SlotRGB? = nil
    /// Set an any-colour value from "RRGGBB"; nil hides the any-colour controls.
    var onAny: ((String) -> Void)? = nil
    let onPick: (Int) -> Void

    @State private var picking: Bool = false
    @State private var typed: String = ""
    @State private var wheel: Color = .orange

    private static let quick: [String] = ["FF0000", "FF4000", "FF8800", "FFD000", "80FF00", "00FF60", "00FFD0", "0090FF",
                                          "4020FF", "A000FF", "FF00C0", "FF6090", "FFB0A0", "FFFFFF", "606060", "200800"]

    private static func colour(_ rgb: BandComposer.SlotRGB) -> Color {
        let d = BandComposer.led(rgb).display
        return Color(red: d.r, green: d.g, blue: d.b)
    }

    private static func hex(_ c: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        func h(_ v: CGFloat) -> String { String(format: "%02X", max(0, min(255, Int((v * 255).rounded())))) }
        return h(r) + h(g) + h(b)
    }

    var body: some View {
        Button { picking = true } label: {
            HStack(spacing: 8) {
                if let rgb = custom {
                    RoundedRectangle(cornerRadius: 4).fill(LabPaletteStrip.colour(rgb)).frame(width: 30, height: 30)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(MMTheme.panelLine, lineWidth: 0.5))
                } else {
                    LabColourBlock(index: selected, size: 30, ringed: false)
                }
                Text((custom.map { label + " · RGB #" + BandComposer.displayHex($0) } ?? label).uppercased()).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                Spacer(minLength: 0)
                Image(systemName: "square.grid.3x3").font(.system(size: 11)).foregroundStyle(MMTheme.cyanDim)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 40)
            .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(MMTheme.panelLine, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $picking) {
            VStack(alignment: .leading, spacing: 10) {
                Text(label.uppercased()).font(MMTheme.techHeader()).foregroundStyle(MMTheme.cyan)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 6) {
                    ForEach(0..<32, id: \.self) { i in
                        Button {
                            picking = false
                            onPick(i)
                        } label: {
                            LabColourBlock(index: i, size: nil, ringed: custom == nil && i == selected)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let any = onAny {
                    Text("ANY COLOUR").font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.cyan)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 6) {
                        ForEach(LabPaletteStrip.quick, id: \.self) { q in
                            Button {
                                picking = false
                                any(q)
                            } label: {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(BandComposer.slotRGB(displayHex: q).map { LabPaletteStrip.colour($0) } ?? Color.black)
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(MMTheme.panelLine, lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    HStack(spacing: 8) {
                        TextField("RRGGBB", text: $typed)
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .padding(8)
                            .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 5))
                            .foregroundStyle(MMTheme.textPrimary)
                        Button("USE") {
                            picking = false
                            any(typed)
                        }
                        .font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.cyan)
                        ColorPicker("", selection: $wheel, supportsOpacity: false).labelsHidden()
                        Button("USE WHEEL") {
                            picking = false
                            any(LabPaletteStrip.hex(wheel))
                        }
                        .font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.cyan)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(MMTheme.navy)
            .presentationDetents([.height(onAny == nil ? 300 : 500)])
        }
    }
}

/// A palette entry as a block of its true colour with its two-digit hex code on it.
struct LabColourBlock: View {
    let index: Int
    /// Fixed side, or nil to fill the width (square).
    let size: CGFloat?
    let ringed: Bool

    var body: some View {
        let special: Bool = index >= 0x1D
        let fill: Color = index == 0x1D ? Color(red: 0.08, green: 0.12, blue: 0.2) : starlightGlowColor(index)
        let code: String = index == 0x1D ? "OFF" : (index == 0x1E ? "OWN" : (index == 0x1F ? "RND" : String(format: "%02X", index)))
        RoundedRectangle(cornerRadius: 4)
            .fill(special ? Color(red: 0.08, green: 0.12, blue: 0.2) : fill)
            .aspectRatio(1, contentMode: .fit)
            .frame(width: size, height: size)
            .overlay(
                Text(code)
                    .font(.system(size: special ? 8 : 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(LabColourBlock.ink(index))
            )
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(ringed ? Color.white : MMTheme.panelLine, lineWidth: ringed ? 2.5 : 0.5))
    }

    /// Black on a light block, white on a dark one.
    static func ink(_ index: Int) -> Color {
        if index >= 0x1D { return .white }
        let c = starlightGlowRGB(index)
        let luma: Double = 0.299 * c.red + 0.587 * c.green + 0.114 * c.blue
        return luma > 0.6 ? .black : .white
    }
}

// MARK: - Step editor

struct LabStepTarget: Identifiable {
    let id: String
    let packet: String
    let index: Int
}

/// One step of the program: every part it has with the right control, its raw bytes, and REMOVE.
/// The sheet keeps its own copy of the packet so several parts can be changed before APPLY, with
/// the band's verdict shown for the packet as it would be.
private struct LabStepEditorSheet: View {
    let index: Int
    let original: String
    let onApply: (String, String) -> Void
    let onCancel: () -> Void

    @State private var draft: String
    @State private var typed: String = ""
    @State private var problem: String? = nil

    init(packet: String, index: Int, onApply: @escaping (String, String) -> Void, onCancel: @escaping () -> Void) {
        self.index = index
        self.original = packet
        self.onApply = onApply
        self.onCancel = onCancel
        _draft = State(initialValue: packet)
    }

    private var step: ProgramStep? {
        let steps: [ProgramStep] = BandComposer.steps(draft)
        return index >= 0 && index < steps.count ? steps[index] : nil
    }

    var body: some View {
        let check: BandCheck = BandCheck.check(draft, wakeAll: PacketFilters.wakeAllEnabled)
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        LabBandTile(hex: draft).frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(check.headline.uppercased())
                                .font(MMTheme.techLabel(9))
                                .foregroundStyle(check.level == .bad ? MMTheme.error : MMTheme.cyan)
                                .fixedSize(horizontal: false, vertical: true)
                            if let s = step {
                                Text(s.detail).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                if let s = step {
                    ForEach(s.fields.indices, id: \.self) { k in
                        fieldSection(s, s.fields[k])
                    }
                    Section("ITS BYTES") {
                        TextField(s.hex, text: $typed)
                            .font(MMTheme.techLabel())
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.characters)
                        Button("USE THESE BYTES") { useTyped(s) }
                        if let p = problem {
                            Text(p).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.error)
                        }
                    }
                    if s.start >= 2 && s.length > 0 {
                        Section {
                            Button("REMOVE THIS STEP", role: .destructive) {
                                if let next = BandComposer.removingStep(draft, s) {
                                    onApply(next, "Removed " + s.title)
                                }
                            }
                        }
                    }
                }
            }
            .mmFullWidth()
            .navigationTitle((step?.title ?? "STEP").uppercased())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("CANCEL") { onCancel() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("APPLY") { onApply(draft, "Changed " + (step?.title ?? "a step")) }
                        .disabled(draft == original)
                }
            }
            .onAppear { typed = step?.hex ?? "" }
        }
    }

    @ViewBuilder private func fieldSection(_ s: ProgramStep, _ f: StepField) -> some View {
        let current: Int = BandComposer.value(draft, s, f) ?? 0
        Section(f.label.uppercased()) {
            switch f.kind {
            case .palette:
                LabPaletteStrip(label: f.label, selected: current) { picked in set(s, f, picked) }
            case .value:
                LabByteField(value: current) { v in set(s, f, v) }
            default:
                let options = BandComposer.options(f)
                let currentLabel: String = options.first(where: { $0.value == current })?.label ?? String(format: "%02X", current)
                let dropdownOpts: [MMAttachedDropdownOption] = options.enumerated().map { (i: Int, opt: (value: Int, label: String)) in
                    MMAttachedDropdownOption(id: "sf-\(i)-\(opt.value)", title: opt.label, selected: opt.value == current) {
                        set(s, f, opt.value)
                    }
                }
                MMAttachedDropdown(options: dropdownOpts) {
                    HStack(spacing: 6) {
                        Text(f.label.uppercased()).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                        Spacer(minLength: 4)
                        Text(currentLabel.uppercased()).font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.textPrimary)
                        Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(MMTheme.cyanDim)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
            }
        }
    }

    private func set(_ s: ProgramStep, _ f: StepField, _ value: Int) {
        if let next = BandComposer.setting(draft, s, f, to: value) {
            draft = next
            typed = step?.hex ?? typed
            problem = nil
        }
    }

    private func useTyped(_ s: ProgramStep) {
        let digits: String = typed.uppercased().filter { "0123456789ABCDEF".contains($0) }
        if digits.isEmpty || digits.count % 2 != 0 {
            problem = "Type whole bytes: two hex digits each."
            return
        }
        guard let next = BandComposer.replacingStep(draft, s, with: HexUtils.hexToBytes(digits)) else {
            problem = "That does not fit (31 bytes at most)."
            return
        }
        draft = next
        problem = nil
    }
}

/// One byte as two hex digits, with − and +.
private struct LabByteField: View {
    let value: Int
    let onChange: (Int) -> Void

    @State private var text: String = ""

    var body: some View {
        HStack(spacing: 10) {
            Button { onChange(max(0, value - 1)) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.plain)
            TextField("00", text: $text)
                .font(MMTheme.techLabel())
                .frame(width: 44)
                .multilineTextAlignment(.center)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.characters)
                .onSubmit { commit() }
            Button { onChange(min(255, value + 1)) } label: { Image(systemName: "plus.circle") }
                .buttonStyle(.plain)
            Text("= \(value)").font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
            Spacer(minLength: 0)
            Button("SET") { commit() }.font(MMTheme.techLabel(9))
        }
        .onAppear { text = String(format: "%02X", value) }
        .onChange(of: value) { _, v in text = String(format: "%02X", v) }
    }

    private func commit() {
        let digits: String = String(text.uppercased().filter { "0123456789ABCDEF".contains($0) }.prefix(2))
        if let v = Int(digits, radix: 16) { onChange(v) }
    }
}
