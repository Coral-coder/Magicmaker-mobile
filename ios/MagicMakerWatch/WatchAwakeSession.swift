import WatchKit

// Keeps the MAGICBAND+ page in front while it is open: a mindfulness extended-runtime session
// (WKBackgroundModes "mindfulness") stops watchOS returning to the clock when the wrist drops, so
// the page keeps listening and playing; the screen still dims to always-on as the system requires.
// A session lasts up to an hour; it is restarted while the page stays open.
final class WatchAwakeSession: NSObject, WKExtendedRuntimeSessionDelegate {
    private var session: WKExtendedRuntimeSession?
    private var wanted: Bool = false

    func start() {
        wanted = true
        guard session == nil else { return }
        let s = WKExtendedRuntimeSession()
        s.delegate = self
        session = s
        s.start()
    }

    func stop() {
        wanted = false
        session?.invalidate()
        session = nil
    }

    func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {}

    func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {}

    func extendedRuntimeSession(_ extendedRuntimeSession: WKExtendedRuntimeSession,
                                didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
                                error: Error?) {
        DispatchQueue.main.async {
            if self.session === extendedRuntimeSession { self.session = nil }
            if self.wanted && reason == .sessionInProgress { return }
            if self.wanted { self.start() }   // expired after its hour: keep the page awake
        }
    }
}
