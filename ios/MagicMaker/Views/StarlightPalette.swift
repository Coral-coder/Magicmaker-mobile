import Foundation

// The Starlight glow palette, shared by the iPhone app and the Apple Watch so both render a band's
// LED colours identically. Pure (no SwiftUI), compiled into the MagicMaker and MagicMakerWatch
// targets; it is deliberately NOT a Core file, so it stays out of the Linux parity module.

/// The wand glow colour of starlight palette index `index` (its low 5 bits) as sRGB channels 0...1.
/// `starlightGlowColor` draws it; the VFD theme lights cells in it (`VFDColors.starlightGlow`); the
/// band preview and the watch's MAGICBAND+ face light their LEDs in it (`BandLedColor.palette`).
/// The band's own palette, indices 0x00...0x1C, as the colours the effects mean (0xRRGGBB).
private let starlightPaletteRGB: [UInt32] = [
    0x64c8ff, 0x4489ff, 0x1050fd, 0x2800ff, 0x0000ff, 0xb74dff,
    0xd799ff, 0x6009e3, 0xaf00ff, 0xf361f3, 0xc336c3, 0xc10bc1,
    0xff00e8, 0xff00c8, 0xff000a, 0xff8205, 0xffa020, 0xff8c05,
    0xffff00, 0xff6400, 0xff3200, 0xff0000, 0x00ffff, 0x32ffc8,
    0x00c878, 0x00ff00, 0x6eff00, 0xe6e6ff, 0xffffff,
]

func starlightGlowRGB(_ index: Int) -> (red: Double, green: Double, blue: Double) {
    let i = index & 0x1F
    if i < starlightPaletteRGB.count {
        let v = starlightPaletteRGB[i]
        return (red: Double((v >> 16) & 0xFF) / 255.0, green: Double((v >> 8) & 0xFF) / 255.0, blue: Double(v & 0xFF) / 255.0)
    }
    switch i {
    case 0x1D: return (red: 0.31, green: 0.31, blue: 0.31)   // off
    case 0x1E: return (red: 0.81, green: 0.58, blue: 0.85)   // the band's own colour
    default: return (red: 0.7, green: 0.53, blue: 1)         // random
    }
}
