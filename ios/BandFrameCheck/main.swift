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
exit(failures == 0 && total > 8000 ? 0 : 1)
