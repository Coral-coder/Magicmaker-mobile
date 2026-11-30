import Foundation

// Text helpers of the TX quick controls: the one-line ON AIR bar shown above the tab bar while
// something is being sent, and the library search. Foundation only; `TxQuick.selfCheck()`
// exercises them.

enum TxQuick {
    /// How long (seconds) the bar keeps showing a single send after it was asked for.
    static let lastSendSeconds: Double = 6.0

    /// What the transmitter is doing, as the ON AIR bar needs it.
    struct OnAirState: Equatable {
        /// The last single send is the packet on air right now.
        var transmitting: Bool = false
        /// The last send did not go out (no relay, or the relay refused it).
        var sendFailed: Bool = false
        var loopOn: Bool = false
        var loopLabel: String = ""
        var loopIntervalMs: Int = 0
        var loopWhenEffectEnds: Bool = false
        var wandLoopOn: Bool = false
        var wandLoopLabel: String = ""
        var wandLoopIntervalMs: Int = 0
        var showOn: Bool = false
        var showLabel: String = ""
        var playlistOn: Bool = false
        var playlistIndex: Int = -1
        var playlistCount: Int = 0
        var playlistLabel: String = ""
        var replayOn: Bool = false
        var replayProgress: Int = 0
        var replayTotal: Int = 0
        var lastLabel: String = ""
        /// Seconds since the last single send was asked for; negative = never.
        var lastAge: Double = -1
    }

    /// One decimal, as the loop interval reads elsewhere ("3.0").
    static func secondsText(_ ms: Int) -> String {
        let tenths: Int = (max(0, ms) + 50) / 100
        return "\(tenths / 10).\(tenths % 10)"
    }

    private static func named(_ label: String) -> String {
        let trimmed: String = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "none" { return "" }
        return trimmed.uppercased()
    }

    /// The bar's line in parts, so a long label can be shortened and the rest kept:
    /// "ON AIR: BLUE WAVE · LOOP 3.0 S" is lead "ON AIR", label "BLUE WAVE", tail "LOOP 3.0 S".
    struct OnAirLine: Equatable {
        var lead: String
        var label: String
        var tail: String

        var text: String {
            var rest: String = label
            if !tail.isEmpty {
                rest = rest.isEmpty ? tail : rest + " · " + tail
            }
            return rest.isEmpty ? lead : lead + ": " + rest
        }

        /// The line in at most `maxChars` characters: the label is cut (with …) before anything
        /// else is.
        func fitted(_ maxChars: Int) -> String {
            let full: String = text
            if maxChars <= 0 { return "" }
            if full.count <= maxChars { return full }
            let fixed: Int = lead.count + 2 + (tail.isEmpty ? 0 : 3 + tail.count)
            let room: Int = maxChars - fixed
            if !label.isEmpty && room >= 3 {
                let cut: String = String(label.prefix(room - 1)) + "…"
                return lead + ": " + (tail.isEmpty ? cut : cut + " · " + tail)
            }
            if maxChars == 1 { return "…" }
            return String(full.prefix(maxChars - 1)) + "…"
        }
    }

    private static func line(_ label: String, _ tail: String) -> OnAirLine {
        return OnAirLine(lead: "ON AIR", label: named(label), tail: tail)
    }

    /// Whether something keeps sending by itself (STOP has something to stop).
    static func running(_ s: OnAirState) -> Bool {
        return s.loopOn || s.wandLoopOn || s.showOn || s.playlistOn || s.replayOn
    }

    /// The bar's line as text, or nil when nothing is on air.
    static func onAirText(_ s: OnAirState) -> String? {
        return onAirLine(s)?.text
    }

    /// The bar's line, or nil when nothing is on air: a running loop, show, playlist or replay,
    /// else the single send going out or asked for in the last few seconds.
    static func onAirLine(_ s: OnAirState) -> OnAirLine? {
        if s.playlistOn {
            var tail: String = "PLAYLIST"
            if s.playlistCount > 0 && s.playlistIndex >= 0 {
                tail = "PLAYLIST \(min(s.playlistIndex + 1, s.playlistCount))/\(s.playlistCount)"
            }
            return line(s.playlistLabel, tail)
        }
        if s.showOn {
            return line(s.showLabel, "SHOW")
        }
        if s.loopOn {
            let tail: String = s.loopWhenEffectEnds ? "LOOP" : "LOOP " + secondsText(s.loopIntervalMs) + " S"
            return line(s.loopLabel, tail)
        }
        if s.wandLoopOn {
            return line(s.wandLoopLabel, "WAND LOOP " + secondsText(s.wandLoopIntervalMs) + " S")
        }
        if s.replayOn {
            if s.replayTotal > 0 {
                return line("", "REPLAY \(min(max(0, s.replayProgress), s.replayTotal))/\(s.replayTotal)")
            }
            return line("", "REPLAY")
        }
        let recent: Bool = s.lastAge >= 0 && s.lastAge < lastSendSeconds
        if s.transmitting || recent {
            let name: String = named(s.lastLabel)
            if name.isEmpty {
                return s.transmitting ? line("", "SENDING") : nil
            }
            if s.sendFailed {
                return OnAirLine(lead: "NOT SENT", label: name, tail: "")
            }
            return OnAirLine(lead: s.transmitting ? "ON AIR" : "SENT", label: name, tail: "")
        }
        return nil
    }

    // MARK: - Library search

    /// The query as it is matched: trimmed, lower case.
    static func normalized(_ query: String) -> String {
        return query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Whether a library row matches: every word of the query is in its label, or the query
    /// (spaces left out) is part of its hex.
    static func matches(label: String, hex: String, query: String) -> Bool {
        let q: String = normalized(query)
        if q.isEmpty { return true }
        let name: String = label.lowercased()
        var all: Bool = true
        var any: Bool = false
        for word in q.split(separator: " ") {
            any = true
            if !name.contains(word) {
                all = false
                break
            }
        }
        if any && all { return true }
        let digits: String = q.filter { (ch: Character) -> Bool in ch != " " }
        if digits.count >= 2 && digits.allSatisfy({ (ch: Character) -> Bool in ch.isHexDigit }) {
            return hex.lowercased().contains(digits)
        }
        return false
    }

    /// "12 FOUND" / "1 FOUND" / "NONE FOUND".
    static func foundText(_ count: Int) -> String {
        return count <= 0 ? "NONE FOUND" : "\(count) FOUND"
    }

    // MARK: - Self check

    /// One line per failure; empty = pass.
    static func selfCheck() -> [String] {
        var fails: [String] = []
        func expect(_ ok: Bool, _ what: String) {
            if !ok { fails.append(what) }
        }
        expect(secondsText(3000) == "3.0" && secondsText(500) == "0.5" && secondsText(15250) == "15.3", "seconds text")

        var s: OnAirState = OnAirState()
        expect(onAirText(s) == nil && !running(s), "idle: no bar")
        s.lastLabel = "Rainbow"
        s.lastAge = 1.0
        expect(onAirText(s) == "SENT: RAINBOW", "recent send: \(onAirText(s) ?? "nil")")
        s.transmitting = true
        expect(onAirText(s) == "ON AIR: RAINBOW", "sending: \(onAirText(s) ?? "nil")")
        s.sendFailed = true
        expect(onAirText(s) == "NOT SENT: RAINBOW", "a send that did not go out: \(onAirText(s) ?? "nil")")
        s.sendFailed = false
        s.transmitting = false
        s.lastAge = lastSendSeconds + 0.1
        expect(onAirText(s) == nil, "an old send leaves the bar")
        s.lastAge = -1
        s.transmitting = true
        s.lastLabel = ""
        expect(onAirText(s) == "ON AIR: SENDING", "sending with no label")
        s.transmitting = false

        s.loopOn = true
        s.loopLabel = "Blue wave"
        s.loopIntervalMs = 3000
        expect(onAirText(s) == "ON AIR: BLUE WAVE · LOOP 3.0 S", "loop: \(onAirText(s) ?? "nil")")
        expect(running(s), "a loop runs")
        s.loopWhenEffectEnds = true
        expect(onAirText(s) == "ON AIR: BLUE WAVE · LOOP", "loop by effect length")
        s.loopLabel = "none"
        expect(onAirText(s) == "ON AIR: LOOP", "loop with no packet named")
        s.showOn = true
        s.showLabel = "Sparkle"
        expect(onAirText(s) == "ON AIR: SPARKLE · SHOW", "the show wins over the loop")
        s.playlistOn = true
        s.playlistIndex = 2
        s.playlistCount = 6
        s.playlistLabel = "Finale"
        expect(onAirText(s) == "ON AIR: FINALE · PLAYLIST 3/6", "playlist: \(onAirText(s) ?? "nil")")
        if let long = onAirLine(s) {
            expect(long.fitted(100) == long.text, "a line that fits is not cut")
            expect(long.fitted(27) == "ON AIR: FIN… · PLAYLIST 3/6", "the label is cut first: " + long.fitted(27))
            expect(long.fitted(10) == "ON AIR: F…", "then the rest: " + long.fitted(10))
            expect(long.fitted(0) == "" && long.fitted(1) == "…", "no room")
        } else {
            fails.append("no line for a playlist")
        }
        expect(OnAirLine(lead: "SENT", label: "A LONG EFFECT NAME", tail: "").fitted(12) == "SENT: A LON…", "a send's label is cut")
        var w: OnAirState = OnAirState()
        w.wandLoopOn = true
        w.wandLoopLabel = "Red"
        w.wandLoopIntervalMs = 1500
        expect(onAirText(w) == "ON AIR: RED · WAND LOOP 1.5 S", "wand loop")
        var r: OnAirState = OnAirState()
        r.replayOn = true
        r.replayProgress = 4
        r.replayTotal = 20
        expect(onAirText(r) == "ON AIR: REPLAY 4/20" && running(r), "replay")

        expect(matches(label: "Blue Wave", hex: "8301E905", query: ""), "empty query matches")
        expect(matches(label: "Blue Wave", hex: "8301E905", query: " wave "), "label, any case")
        expect(matches(label: "Blue Wave", hex: "8301E905", query: "wave blue"), "every word")
        expect(!matches(label: "Blue Wave", hex: "8301E905", query: "wave red"), "a missing word")
        expect(matches(label: "Blue Wave", hex: "8301E905", query: "e905"), "hex")
        expect(matches(label: "Blue Wave", hex: "8301E905", query: "83 01 e9"), "hex with spaces")
        expect(!matches(label: "Blue Wave", hex: "8301E905", query: "ffff"), "no match")
        expect(!matches(label: "Blue Wave", hex: "8301E905", query: "9"), "one hex digit is not a hex search")
        expect(foundText(0) == "NONE FOUND" && foundText(12) == "12 FOUND", "found text")
        return fails
    }
}
