import Foundation

/// Whether the connected camera can still be reached. Kept beside `ConnectionPhase`, not in it: the
/// phase stays `.connected` through a drop, so the remote screen stays up.
enum LinkState: Equatable {
    case up
    /// One missed sign of life; not shown.
    case checking
    /// Lost contact, since the camera was last heard. The app only listens for it to answer again so
    /// far; it doesn't rejoin the Wi-Fi or set the connection up again yet.
    case reconnecting(since: Date)

    var isDown: Bool { if case .reconnecting = self { true } else { false } }
}

/// The rules that turn signs of life and missed ones into a `LinkState`, and say when to probe. Has no
/// clock, network or UI of its own, so it can be tested alone (scripts/test-link.sh); `LinkMonitor`
/// runs it.
struct LinkTracker {
    /// How long the camera may be silent before a probe: shorter with live view on, when frames should
    /// arrive many times a second.
    static let liveViewSilence: TimeInterval = 1
    static let idleSilence: TimeInterval = 3
    /// Between the starts of two probes: after a first miss (so two that fail at once don't make a drop
    /// out of one hiccup), and while the link is down.
    static let recheck: TimeInterval = 1
    static let retry: TimeInterval = 3
    /// A probe that hasn't come back by now is stuck behind another request, and counts as missed.
    static let probeLimit: TimeInterval = 6

    private(set) var state: LinkState = .up
    /// The last sign of life (or the end of the last rest).
    private(set) var lastHeard: Date
    /// When the request behind the last counted miss was sent.
    private var missSentAt: Date?
    private var missedAt = Date.distantPast
    private var probeSentAt: Date?
    private var probing = false
    private var probeAtOnce = false

    init(now: Date) { lastHeard = now }

    /// A live-view frame or a reply from the camera.
    mutating func heard(at now: Date) {
        lastHeard = max(lastHeard, now)
        missSentAt = nil
        state = .up
    }

    /// The camera is exposing, sending a file or switching modes: silence means nothing until it's done.
    /// A link that is already down stays down.
    mutating func rest(at now: Date) {
        guard !state.isDown else { return }
        heard(at: now)
    }

    /// The phone's Wi-Fi changed: probe without waiting for silence.
    mutating func networkChanged() { probeAtOnce = true }

    /// A request got no answer. Two in a row mean a drop, or one when the phone isn't on the camera's
    /// Wi-Fi any more (`offNetwork`).
    mutating func missed(sentAt: Date, at now: Date, offNetwork: Bool) {
        // Something else got through just now: the request failed for a reason of its own.
        guard !state.isDown, now.timeIntervalSince(lastHeard) >= 1 else { return }
        // Requests sent together, or failing together, are one miss (a probe is also reported by the HTTP client).
        if let missSentAt, !offNetwork,
           sentAt.timeIntervalSince(missSentAt) < Self.recheck || now.timeIntervalSince(missedAt) < 0.5 { return }
        if missSentAt != nil || offNetwork {
            state = .reconnecting(since: lastHeard)
        } else {
            missSentAt = sentAt
            missedAt = now
            state = .checking
        }
    }

    /// Whether to send a probe now. `probeSent` must follow when it is.
    func probeDue(at now: Date, liveView: Bool) -> Bool {
        guard !probing else { return false }
        if probeAtOnce { return true }
        let sinceProbe = probeSentAt.map(now.timeIntervalSince) ?? .infinity
        switch state {
        case .up: return now.timeIntervalSince(lastHeard) >= (liveView ? Self.liveViewSilence : Self.idleSilence)
        case .checking: return sinceProbe >= Self.recheck
        case .reconnecting: return sinceProbe >= Self.retry
        }
    }

    mutating func probeSent(at now: Date) {
        probing = true
        probeAtOnce = false
        probeSentAt = now
    }

    /// The probe sent at `sentAt` came back.
    mutating func probeReturned(sentAt: Date, answered: Bool, at now: Date, offNetwork: Bool) {
        let current = probing && sentAt == probeSentAt
        if current { probing = false }
        if answered { heard(at: now) } else if current { missed(sentAt: sentAt, at: now, offNetwork: offNetwork) }
    }

    /// Gives up on a probe that is stuck, counting it as missed.
    mutating func dropStuckProbe(at now: Date, offNetwork: Bool) {
        guard probing, let sent = probeSentAt, now.timeIntervalSince(sent) >= Self.probeLimit else { return }
        probing = false
        missed(sentAt: sent, at: now, offNetwork: offNetwork)
    }
}
