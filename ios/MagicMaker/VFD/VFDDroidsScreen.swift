import SwiftUI

/// DROIDS tab in the VFD theme. The droid scanner, controls and beacon broadcaster are not drawn on
/// the VFD grid; this stub shows a couple of live readings and opens the standard DROIDS screen in a
/// sheet, like the other tabs not yet drawn on the grid.
@MainActor
enum VFDDroidsScreen: VFDScreen {
    static let title: String = "DROIDS"

    static func headerRight(_ ctx: VFDContext) -> (text: String, action: () -> Void)? {
        return nil
    }

    static func draw(_ ctx: VFDContext) -> Int? {
        return VFDStub.draw(ctx, tab: "droids", label: "DROIDS", readings: [
            (key: "BLE", value: VFDStub.value(ctx.scan.bluetoothStatus)),
            (key: "RELAY", value: ctx.vm.remoteLinkReady ? "LINK" : "—"),
        ])
    }
}
