import Foundation

// Checks BandFrameGenerator against the MagicBand+ firmware's own frames: golden.json (next to this
// file) holds, per E9 value, the MAIN and FADE frames the band's firmware generated when it was run
// under emulation (every effect the app ships + a random sweep of colour programs). Every vector
// must come out `exact` and frame-for-frame identical.
//   swiftc -O -swift-version 5 -o /tmp/bandcheck $(ls ios/MagicMaker/Core/*.swift | grep -v FirmwareCatalog) ios/BandFrameCheck/main.swift
//   /tmp/bandcheck ios/BandFrameCheck/golden.json

let path: String = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "ios/BandFrameCheck/golden.json"
guard let data = FileManager.default.contents(atPath: path),
      let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let vectors = root["vectors"] as? [[String: Any]] else {
    print("BAND: cannot read \(path)")
    exit(1)
}

func bytes(_ hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = hex.startIndex
    while i < hex.endIndex, let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) {
        out.append(UInt8(hex[i..<j], radix: 16) ?? 0)
        i = j
    }
    return out
}

func expected(_ any: Any?) -> [String] {
    guard let list = any as? [[Any]] else { return [] }
    return list.map { pair in
        let d: Int = (pair.first as? NSNumber)?.intValue ?? -1
        let h: String = pair.count > 1 ? (pair[1] as? String ?? "") : ""
        return "\(d) \(h)"
    }
}

func actual(_ frames: [BandFrame]) -> [String] {
    frames.map { "\($0.durationMs) " + $0.leds.map { $0.hex6 }.joined() }
}

var failures: Int = 0
for v in vectors {
    let hex: String = v["body"] as? String ?? ""
    let t: BandTimeline = BandFrameGenerator.timeline(body: bytes(hex), random: { 0 })
    let em: [String] = expected(v["main"])
    let ef: [String] = expected(v["fade"])
    let gm: [String] = actual(t.main)
    let gf: [String] = actual(t.fade)
    if !t.exact || gm != em || gf != ef {
        failures += 1
        if failures <= 20 {
            let firstMain = (0..<min(gm.count, em.count)).first { gm[$0] != em[$0] }.map { "main[\($0)] got \(gm[$0]) want \(em[$0])" }
            let firstFade = (0..<min(gf.count, ef.count)).first { gf[$0] != ef[$0] }.map { "fade[\($0)] got \(gf[$0]) want \(ef[$0])" }
            print("MISMATCH \(hex) exact=\(t.exact) main \(gm.count)/\(em.count) fade \(gf.count)/\(ef.count) "
                  + (firstMain ?? firstFade ?? "(lengths)"))
        }
    }
}
print("BAND: \(vectors.count - failures)/\(vectors.count) E9 effects frame-exact against the band firmware")
exit(failures == 0 ? 0 : 1)
