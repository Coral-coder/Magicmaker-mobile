import Foundation

/// The ON AIR bar of the VFD theme: one line just above the tab bar on every tab while something
/// is being sent or a loop, the show, the playlist or a replay runs ("ON AIR: LABEL · LOOP 3.0 S"),
/// with AGAIN and STOP. The renderer (VFDRenderer.compose) gives the screen a layout whose content
/// region ends `rows` rows higher while the bar shows, and draws the bar in those rows.
@MainActor
enum VFDOnAirBar {
    /// Rows of the bar: its rule, 2 rows of air, a control row, 1 row of air.
    static let rows: Int = 1 + 2 + VFDW.ctrlH + 1

    /// The bar in the last `rows` rows above the tab bar's rule of the full layout `L` (rows the
    /// screen did not get): the line on the left, AGAIN (send the last single packet again) and
    /// STOP (the loops, the show, the playlist and a replay) on the right.
    /// Taps "onair:AGAIN" and "onair:STOP".
    static func draw(_ fb: VFDFrameBuffer, _ L: VFDLayout, line: TxQuick.OnAirLine, running: Bool, canAgain: Bool,
                     tx: TxEngine) {
        while fb.clipDepth > 0 {
            fb.popClip()
        }
        let top: Int = L.contentBottom - VFDOnAirBar.rows
        fb.fill(0, top, fb.cols, VFDOnAirBar.rows, VFDInk.unlit)
        fb.hline(L.left, top, L.width, VFDInk.dim)
        let y: Int = top + 3
        var right: Int = L.left + L.width
        if running {
            let label: String = "STOP"
            let bw: Int = VFDText.width(label) + 10
            right -= bw
            VFDW.button(fb, L, right, y, bw, label, name: "onair:STOP", alarm: true, action: {
                tx.stopAll()
            })
            right -= 3
        }
        if canAgain {
            let label: String = "AGAIN"
            let bw: Int = VFDText.width(label) + 10
            right -= bw
            VFDW.button(fb, L, right, y, bw, label, name: "onair:AGAIN", action: {
                tx.resendLast()
            })
            right -= 3
        }
        let room: Int = right - 2 - L.left
        let chars: Int = VFDText.maxChars(room)
        if chars >= 4 {
            // A long label is shortened before the rest of the line is.
            fb.text(L.left, y + VFDW.ctrlText, VFDW.upper(line.fitted(chars)), .small, VFDInk.highlight)
        }
    }
}
