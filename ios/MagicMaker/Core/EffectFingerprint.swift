import Foundation

// What a packet does on a band, as a string key, so the TX library can show packets that do the
// same thing once even when their bytes (and names) differ: bytes after a Stop, a colour byte the
// engine reads the same way, a header that gives the same timing.
//
// Two packets share a key only when all of this matches:
//   - every record other than the E9 effect, byte for byte (channel, band id, wake ping, ...);
//   - the lights: BandEngine's frames, pre-delay and repeat count (BandEngine is frame-exact
//     against the band firmware for 8,241 effects: ios/BandFrameCheck);
//   - the vibration and temporary-brightness steps, byte for byte and in order (the light frames
//     don't carry them).
// A packet gets no key (it is only ever matched by its exact hex) when it is not a clean Disney
// payload with one E9 effect the band plays, or when its program depends on anything the frames
// can't show the same way on every band: randomness, a band match, conditions, waits on a
// condition, tap tempo, effects stored on the band, or the band's own colour. Built-in effects
// it calls are run, and count only when the run used none of those.
//
// Pure Foundation (iOS, watchOS, Linux).
enum EffectFingerprint {
    /// Step titles (BandProgramDecoder) whose effect differs from band to band or run to run.
    static let unsureTitles: Set<String> = [
        "Band match", "Condition", "Wait until", "Cancel wait", "Resume now", "Tap tempo",
        "Store effect",
    ]
    /// Steps judged by running them instead (BandEngine.sameOnEveryBand): a built-in effect or a
    /// pick that uses no random number gives the same frames everywhere.
    static let runTitles: Set<String> = ["Call effect", "Pick from list"]
    /// Step titles that do something the light frames don't show.
    static let sideTitles: Set<String> = ["Vibration", "Temporary brightness"]

    private static let lock = NSLock()
    /// Canonical hex -> key, "" for none.
    private static var memo: [String: String] = [:]
    private static let maxMemo = 30000

    /// The key of `hex`, or nil when the packet can only be matched by its exact bytes.
    static func key(hex: String) -> String? {
        let canonical: String = HexUtils.canonicalHex(hex)
        if canonical.isEmpty { return nil }
        lock.lock()
        if let hit = memo[canonical] {
            lock.unlock()
            return hit.isEmpty ? nil : hit
        }
        lock.unlock()
        let built: String = make(canonical) ?? ""
        lock.lock()
        if memo.count >= maxMemo { memo.removeAll(keepingCapacity: true) }
        memo[canonical] = built
        lock.unlock()
        return built.isEmpty ? nil : built
    }

    /// Everything but the light frames: nil when the packet gets no key. Cheap (no rendering), so
    /// a library can be bucketed with it before any packet is rendered.
    static func outline(hex: String) -> (rest: String, sides: String, body: [UInt8])? {
        guard let parsed = DisneyTlv.parse(HexUtils.canonicalHex(hex)), parsed.exact else { return nil }
        var effect: DisneyTlv.Record? = nil
        var rest: [String] = []
        for record in parsed.records {
            if record.legacyStarlight || record.truncated { return nil }
            if record.type == DisneyTlv.typeEffect {
                if effect != nil { return nil }
                effect = record
                rest.append("E9")
            } else {
                rest.append(record.typeHex() + record.lengthHex() + record.valueHex())
            }
        }
        guard let body = effect?.value, body.count >= 3 else { return nil }
        var sides: [String] = []
        for step in BandProgramDecoder.explain(body: body) {
            let title: String = step.title
            if unsureTitles.contains(title) { return nil }
            let text: String = (title + " " + step.detail).lowercased()
            if text.contains("stored on the band") { return nil }
            if !runTitles.contains(title) && (text.contains("random") || text.contains("own colour")) { return nil }
            if sideTitles.contains(title) { sides.append(step.hex) }
        }
        return (rest: rest.joined(separator: "."), sides: sides.joined(separator: "."), body: body)
    }

    /// The key from scratch (no memo).
    static func make(_ canonical: String) -> String? {
        guard let o = outline(hex: canonical) else { return nil }
        guard let t = BandFrameGenerator.timeline(body: o.body) else { return nil }
        guard BandEngine.sameOnEveryBand(body: o.body) == true else { return nil }
        return o.rest + "|" + o.sides + "|" + String(t.preDelayMs) + "|" + String(t.repeats) + "|"
            + runs(t.main) + "|" + runs(t.fade)
    }

    /// Frames as "count*ms*rrggbb x5" runs (the same form as ios/BandFrameCheck's vectors).
    static func runs(_ frames: [BandFrame]) -> String {
        var out: [(Int, Int, String)] = []
        for f in frames {
            let h: String = f.leds.map { $0.hex6 }.joined()
            if let last = out.last, last.1 == f.durationMs, last.2 == h {
                out[out.count - 1].0 += 1
            } else {
                out.append((1, f.durationMs, h))
            }
        }
        return out.map { "\($0.0)*\($0.1)*\($0.2)" }.joined(separator: ",")
    }

    /// Packets that do the same thing, each shown once. `rank` picks which row of a group stays
    /// (higher wins, the earlier row on a tie); every other row stays stored, only hidden here.
    /// Returns the rows kept, in their order, and each hidden row's id -> the id kept for it.
    static func dedupe(_ all: [MagicPacket], rank: (MagicPacket) -> Int) -> (kept: [MagicPacket], merged: [Int64: Int64]) {
        // Bucket by everything but the frames first, so only packets that could match get rendered.
        var bucketSize: [String: Int] = [:]
        var outlines: [String?] = []
        outlines.reserveCapacity(all.count)
        for packet in all {
            if let o = outline(hex: packet.hex) {
                let b: String = o.rest + "|" + o.sides
                outlines.append(b)
                bucketSize[b, default: 0] += 1
            } else {
                outlines.append(nil)
            }
        }
        var keep: [Bool] = Array(repeating: true, count: all.count)
        var keptAt: [String: Int] = [:]
        var hiddenBy: [Int: String] = [:]
        for i in 0..<all.count {
            guard let b = outlines[i], (bucketSize[b] ?? 0) > 1, let k = key(hex: all[i].hex) else { continue }
            if let j = keptAt[k] {
                if rank(all[i]) > rank(all[j]) {
                    keep[j] = false
                    hiddenBy[j] = k
                    keptAt[k] = i
                } else {
                    keep[i] = false
                    hiddenBy[i] = k
                }
            } else {
                keptAt[k] = i
            }
        }
        if hiddenBy.isEmpty { return (kept: all, merged: [:]) }
        var kept: [MagicPacket] = []
        kept.reserveCapacity(all.count - hiddenBy.count)
        for i in 0..<all.count where keep[i] { kept.append(all[i]) }
        var merged: [Int64: Int64] = [:]
        for (i, k) in hiddenBy {
            if let j = keptAt[k] { merged[all[i].id] = all[j].id }
        }
        return (kept: kept, merged: merged)
    }
}
