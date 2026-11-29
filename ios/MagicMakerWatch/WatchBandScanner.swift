import Combine
import CoreBluetooth
import Foundation

// The watch's own Bluetooth receiver for the MAGICBAND+ page: it scans for BLE advertisements the
// way a MagicBand+ does, pulls Disney's 0x0183 effect packets straight off the air, decodes them
// on-device (the shared HexUtils + DisneyTlv + BandEffectModel, identical to the iPhone), and
// publishes the last effect that lights the band so the page can play it on the five LEDs.
//
// watchOS only scans while the app is in the foreground, and scanning with no service filter (the
// only way to receive manufacturer-data-only adverts) is a foreground-only API — so this runs while
// the MAGICBAND+ page is open and stops when it leaves. Needs NSBluetoothAlwaysUsageDescription.
@MainActor
final class WatchBandScanner: NSObject, ObservableObject, CBCentralManagerDelegate {
    /// What the band is playing: the last received effect's exact frames (BandFrameGenerator) and
    /// when it started; nil until an effect is heard. The page goes dark once it has played out.
    @Published private(set) var play: WatchBandPlay?
    /// A short human status: "SCANNING…", "TURN ON BLUETOOTH", "ALLOW BLUETOOTH", "BLUETOOTH OFF".
    @Published private(set) var stateText: String = "STARTING…"
    /// True once the radio is powered on and a scan is running.
    @Published private(set) var scanning: Bool = false

    private var central: CBCentralManager?
    private var wantScan: Bool = false

    /// Called when the MAGICBAND+ page appears.
    func start() {
        wantScan = true
        if central == nil {
            // Created on demand so opening the page is what first prompts for Bluetooth.
            central = CBCentralManager(delegate: self, queue: .main, options: nil)
        } else {
            beginScanIfReady()
        }
    }

    /// Called when the page disappears: stop the radio work (watchOS won't scan in the background).
    func stop() {
        wantScan = false
        central?.stopScan()
        scanning = false
    }

    private func beginScanIfReady() {
        guard wantScan, let central, central.state == .poweredOn, !scanning else { return }
        // No service filter: Disney effect packets are manufacturer data with no service UUID, so
        // they only arrive from an unfiltered (foreground) scan. Duplicates on, so a repeating
        // broadcast keeps re-triggering the face.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        scanning = true
        stateText = "SCANNING…"
    }

    // MARK: - CBCentralManagerDelegate (main queue)

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                self.beginScanIfReady()
            case .poweredOff:
                self.scanning = false
                self.stateText = "TURN ON BLUETOOTH"
            case .unauthorized:
                self.scanning = false
                self.stateText = "ALLOW BLUETOOTH"
            case .unsupported:
                self.scanning = false
                self.stateText = "NO BLUETOOTH"
            default:
                self.scanning = false
                self.stateText = "BLUETOOTH…"
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard let hex = Self.extractHex(from: advertisementData) else { return }
        // The band's own frames for this packet; packets with no E9 effect (pings, wands) light nothing.
        guard let timeline = BandFrameGenerator.timeline(fromHex: hex) else { return }
        let key: String = HexUtils.canonicalHex(hex)
        Task { @MainActor in
            self.receive(key: key, timeline: timeline, model: BandEffectModel.from(hex))
        }
    }

    /// A repeated broadcast of the effect already playing does not restart it (the band ignores the
    /// duplicate); a new effect, or the same one after it has played out, starts from frame 0.
    private func receive(key: String, timeline: BandTimeline, model: BandEffectModel) {
        let now = Date()
        if let current = play, current.key == key,
           now.timeIntervalSince(current.start) * 1000 < Double(current.timeline.totalMs) {
            return
        }
        play = WatchBandPlay(key: key, timeline: timeline, model: model, start: now)
    }

    /// The best Disney payload in one advertisement, as canonical hex — the same extraction the
    /// iPhone's BleCentral uses (HexUtils), so the watch decodes identically.
    nonisolated private static func extractHex(from advertisementData: [String: Any]) -> String? {
        var manufacturer: [UInt8]? = nil
        if let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            manufacturer = [UInt8](mfg)
        }
        var serviceData: [[UInt8]] = []
        if let entries = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            for key in entries.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                if let value = entries[key] { serviceData.append([UInt8](value)) }
            }
        }
        var serviceUUIDs: [[UInt8]] = []
        if let uuids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            for uuid in uuids { serviceUUIDs.append([UInt8](uuid.data)) }
        }
        let candidates = HexUtils.extractDisneyCandidates(
            manufacturerData: manufacturer, serviceData: serviceData,
            serviceUUIDBytes: serviceUUIDs, localName: nil)
        if candidates.isEmpty { return nil }
        return HexUtils.bestDisneyHex(candidates: candidates)
    }
}

/// One received effect being played on the watch face.
struct WatchBandPlay: Equatable {
    let key: String
    let timeline: BandTimeline
    let model: BandEffectModel
    let start: Date
}
