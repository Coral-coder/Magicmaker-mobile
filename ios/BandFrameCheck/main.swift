import Foundation

// Checks BandEngine (through BandFrameGenerator) against the MagicBand+ firmware's own frames.
// vectors.txt.gz (next to this file) holds 8,241 E9 values run through the band firmware under
// emulation: every effect the app ships plus random and structured fuzz. One line per vector:
//   <body hex> <main>|<fade>      runs "count*durationMs*rrggbb x5" comma-separated
//   <body hex> -                  the band ignores this body
// Every vector must match frame for frame (durations included).
//   gunzip -c ios/BandFrameCheck/vectors.txt.gz > /tmp/vectors.txt
//   swiftc -O -swift-version 5 -o /tmp/bandcheck $(ls ios/MagicMaker/Core/*.swift | grep -v FirmwareCatalog) ios/BandFrameCheck/main.swift
//   /tmp/bandcheck /tmp/vectors.txt

let path: String = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/vectors.txt"
guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
    print("BAND: cannot read \(path)")
    exit(1)
}

func bytes(_ hex: Substring) -> [UInt8] {
    var out: [UInt8] = []
    var i = hex.startIndex
    while i < hex.endIndex, let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) {
        out.append(UInt8(hex[i..<j], radix: 16) ?? 0)
        i = j
    }
    return out
}

func runs(_ frames: [BandFrame]) -> String {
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

var total: Int = 0
var failures: Int = 0
for line in text.split(separator: "\n") {
    let parts = line.split(separator: " ", maxSplits: 1)
    guard parts.count == 2 else { continue }
    total += 1
    let want: String = String(parts[1])
    let got: String
    if let t = BandFrameGenerator.timeline(body: bytes(parts[0])) {
        got = runs(t.main) + "|" + runs(t.fade)
    } else {
        got = "-"
    }
    if got != want {
        failures += 1
        if failures <= 20 { print("MISMATCH \(parts[0])\n  got  \(got.prefix(160))\n  want \(want.prefix(160))") }
    }
}
print("BAND: \(total - failures)/\(total) E9 effects frame-exact against the band firmware")

// EffectFingerprint (the TX library's duplicate check): every set of these effects that shares a
// key must play the same frames on the firmware, and the vibration byte must keep two packets apart.
var byKey: [String: [String]] = [:]
var wantOf: [String: String] = [:]
var dedupeFailures: Int = 0
for line in text.split(separator: "\n") {
    let parts = line.split(separator: " ", maxSplits: 1)
    guard parts.count == 2, parts[0].count % 2 == 0, parts[0].count / 2 <= 0xFF else { continue }
    let body: String = String(parts[0]).uppercased()
    let hex: String = "8301E100E9" + String(format: "%02X", body.count / 2) + body
    wantOf[hex] = String(parts[1])
    if let k = EffectFingerprint.key(hex: hex) {
        if String(parts[1]) == "-" {
            dedupeFailures += 1
            if dedupeFailures <= 20 { print("DEDUPE-MISMATCH keyed a body the band ignores: \(body)") }
        }
        byKey[k, default: []].append(hex)
    }
}
var shared: Int = 0
for (_, hexes) in byKey where hexes.count > 1 {
    shared += hexes.count
    let first: String = wantOf[hexes[0]] ?? ""
    for h in hexes.dropFirst() where wantOf[h] != first {
        dedupeFailures += 1
        if dedupeFailures <= 20 { print("DEDUPE-MISMATCH \(hexes[0]) and \(h) share a key but play differently") }
    }
}
let buzz4: String = "8301E100E90C00410F5A595A940F1B488BB4"
let buzz0: String = "8301E100E90C00410F5A595A940F1B488BB0"
if let a = EffectFingerprint.key(hex: buzz4), let b = EffectFingerprint.key(hex: buzz0), a == b {
    dedupeFailures += 1
    print("DEDUPE-MISMATCH vibration B4 and B0 share a key")
}
if EffectFingerprint.key(hex: buzz4) != EffectFingerprint.key(hex: buzz4.lowercased()) {
    dedupeFailures += 1
    print("DEDUPE-MISMATCH the same packet gave two keys")
}
let rows: [MagicPacket] = [
    MagicPacket(id: 1, hex: buzz4, label: "a", category: .animation, typeInfo: "e90c", simKey: "a"),
    MagicPacket(id: 2, hex: buzz0, label: "b", category: .animation, typeInfo: "e90c", simKey: "b"),
    MagicPacket(id: 3, hex: buzz4, label: "c", category: .animation, typeInfo: "e90c", simKey: "c"),
]
print("DEDUPE: E90C lime green packet " + (EffectFingerprint.key(hex: buzz4) == nil ? "has no key (exact matches only)" : "has a key"))
let d = EffectFingerprint.dedupe(rows) { $0.id == 3 ? 1 : 0 }
if EffectFingerprint.key(hex: buzz4) != nil && (d.kept.map({ $0.id }) != [2, 3] || d.merged != [1: 3]) {
    dedupeFailures += 1
    print("DEDUPE-MISMATCH dedupe kept \(d.kept.map { $0.id }) merged \(d.merged)")
}
print("DEDUPE: \(shared) of \(byKey.values.reduce(0) { $0 + $1.count }) keyed effects share a key with another, \(dedupeFailures) problems")
exit(failures == 0 && total > 8000 && dedupeFailures == 0 ? 0 : 1)
