import Foundation

// One link's transport (PROTOCOL §9, §16.3), a port of Android's LinkChannel: framing (one
// fragmenter for TX, one reassembler for RX, both fresh for each session), an outbox of whole
// messages with exactly one ATT frame in flight, stall detection and bounds. The iPhone sends no
// replayed events, so there is one lane. Single-threaded on the node's queue. Foundation only.

/// The GATT side of one link.
protocol SyncFrameLink: AnyObject {
    var id: String { get }
    /// The negotiated ATT MTU (23..517).
    var mtu: Int { get }
    /// Send one ATT value (at most mtu - 3 bytes). False = not accepted now (try again on
    /// `onFrameSent`/after a short wait).
    func writeFrame(_ frame: [UInt8]) -> Bool
    /// End the session (the owner then reports link-down to the node).
    func close(reason: String, retryMs: Int64?)
}

final class SyncLinkChannel: SyncNodeLink {
    static let stallMs: Int64 = 5000
    static let busyRetryMs: Int64 = 20
    static let closeFlushMs: Int64 = 1000
    static let outboxCap: Int = 256
    static let badFrameErrMs: Int64 = 10_000

    private struct Out {
        let type: UInt8
        let bytes: [UInt8]
        let live: Bool
    }

    private let link: SyncFrameLink
    private let sched: SyncNodeScheduler
    private let onMessageCb: ([UInt8]) -> Void
    private var fragmenter: SyncFragmenter = SyncFragmenter()
    private var reassembler: SyncReassembler
    private var outbox: [Out] = []
    private var frames: [[UInt8]] = []
    private var current: Out?
    private var stall: SyncCancellable?
    private var retry: SyncCancellable?
    private var closing: String?
    private var closeRetryMs: Int64?
    private var closeTimer: SyncCancellable?
    private(set) var closed: Bool = false
    private var lastBadFrameErr: Int64 = Int64.min / 4

    private(set) var framesSent: Int = 0
    private(set) var framesReceived: Int = 0
    private(set) var messagesSent: Int = 0
    private(set) var messagesReceived: Int = 0
    private(set) var badFrames: Int = 0

    init(link: SyncFrameLink, sched: SyncNodeScheduler, maxMsg: Int = SyncConst.phoneMaxMsg,
         onMessage: @escaping ([UInt8]) -> Void) {
        self.link = link
        self.sched = sched
        self.reassembler = SyncReassembler(maxMsg: maxMsg)
        self.onMessageCb = onMessage
    }

    var id: String {
        return link.id
    }

    var mtu: Int {
        return link.mtu
    }

    var pendingLive: Int {
        var n: Int = 0
        for o in outbox where o.live {
            n += 1
        }
        if current?.live == true {
            n += 1
        }
        return n
    }

    // MARK: - Outbound

    func send(type: UInt8, bytes: [UInt8]) {
        if closed || closing != nil {
            return
        }
        outbox.append(Out(type: type, bytes: bytes, live: type == SyncMsgType.rec && SyncLinkChannel.isLiveRec(bytes)))
        if outbox.count > SyncLinkChannel.outboxCap {
            closeNow("outbox")
            return
        }
        pump()
    }

    func disconnect(reason: String, retryMs: Int64?) {
        if closed || closing != nil {
            return
        }
        closing = reason
        closeRetryMs = retryMs
        closeTimer = sched.at(sched.now() + SyncLinkChannel.closeFlushMs) { [weak self] in
            self?.closeNow(reason)
        }
        pump()
    }

    /// The peripheral can take another write-without-response.
    func onFrameSent() {
        pump()
    }

    /// The link went away under us (no flush).
    func linkLost() {
        if closed {
            return
        }
        closed = true
        cancelTimers()
        outbox.removeAll()
        frames.removeAll()
    }

    /// Writes frames until the radio refuses one (then waits for `onFrameSent` or a short retry).
    /// A refusal that lasts `stallMs` closes the link.
    private func pump() {
        while !closed {
            if frames.isEmpty {
                current = nil
                if outbox.isEmpty {
                    if let c = closing {
                        closeNow(c)
                    }
                    return
                }
                let next: Out = outbox.removeFirst()
                current = next
                let m: Int = max(SyncConst.mtuMin, min(SyncConst.mtuMax, link.mtu))
                frames = fragmenter.fragment(next.bytes, mtu: m)
                messagesSent += 1
                continue
            }
            if !link.writeFrame(frames[0]) {
                if stall == nil {
                    stall = sched.at(sched.now() + SyncLinkChannel.stallMs) { [weak self] in
                        self?.closeNow("stall")
                    }
                }
                if retry == nil {
                    retry = sched.at(sched.now() + SyncLinkChannel.busyRetryMs) { [weak self] in
                        self?.retry = nil
                        self?.pump()
                    }
                }
                return
            }
            stall?.cancel()
            stall = nil
            frames.removeFirst()
            framesSent += 1
        }
    }

    private func closeNow(_ reason: String) {
        if closed {
            return
        }
        closed = true
        cancelTimers()
        outbox.removeAll()
        frames.removeAll()
        link.close(reason: reason, retryMs: closeRetryMs)
    }

    private func cancelTimers() {
        stall?.cancel()
        stall = nil
        retry?.cancel()
        retry = nil
        closeTimer?.cancel()
        closeTimer = nil
    }

    // MARK: - Inbound

    /// One received ATT value.
    func onFrame(_ frame: [UInt8]) {
        if closed {
            return
        }
        framesReceived += 1
        for ev in reassembler.feed(frame) {
            switch ev {
            case .deliver(let msg):
                messagesReceived += 1
                onMessageCb(msg)
                if closed {
                    return
                }
            case .badFrame:
                badFrames += 1
                let now: Int64 = sched.now()
                if now - lastBadFrameErr >= SyncLinkChannel.badFrameErrMs {
                    lastBadFrameErr = now
                    sendErr(SyncErrorCode.badFrame, refType: nil)
                }
            case .errTooBig(let ref):
                sendErr(SyncErrorCode.tooBig, refType: ref >= 1 ? ref : nil)
            case .errProto:
                sendErr(SyncErrorCode.proto, refType: nil)
            }
        }
    }

    private func sendErr(_ code: UInt8, refType: UInt8?) {
        var f: [String: SyncValue] = ["code": .int(Int64(code))]
        if let r = refType {
            f["refType"] = .int(Int64(r))
        }
        if let b = try? SyncMessageCodec.encode(type: SyncMsgType.err, fields: f) {
            send(type: SyncMsgType.err, bytes: b)
        }
    }

    /// A REC whose reqId TLV (0x02) is 0.
    static func isLiveRec(_ b: [UInt8]) -> Bool {
        if b.isEmpty || b[0] != SyncMsgType.rec {
            return false
        }
        var i: Int = 1
        while i + 1 < b.count {
            let tag: UInt8 = b[i]
            let len: Int = Int(b[i + 1])
            if tag == 0x02 {
                return len == 1 && i + 2 < b.count && b[i + 2] == 0
            }
            if tag > 0x02 {
                return false
            }
            i += 2 + len
        }
        return false
    }
}
