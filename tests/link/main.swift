// The lost-contact rules (Shutterlink/Camera/LinkState.swift). Run: scripts/test-link.sh
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

let start = Date(timeIntervalSince1970: 1_800_000_000)
func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

/// Plays a session in quarter-second ticks, as LinkMonitor does. `up` says whether the camera answers at a
/// given second (a probe is answered at once, or fails after `timeout`); `busy` when it's exposing.
/// Returns every state change with its time.
func play(_ seconds: Double, liveView: Bool = true, timeout: Double = 3, offNetwork: Bool = false,
          busy: (Double) -> Bool = { _ in false }, up: (Double) -> Bool) -> [(at: Double, state: LinkState)] {
    var link = LinkTracker(now: start)
    var changes: [(at: Double, state: LinkState)] = []
    var pending: (sent: Double, fails: Double)?
    var t = 0.0
    while t <= seconds {
        let before = link.state
        if busy(t) { link.rest(at: at(t)) } else if liveView, up(t) { link.heard(at: at(t)) }
        if let p = pending, t >= p.fails {
            pending = nil
            link.probeReturned(sentAt: at(p.sent), answered: false, at: at(t), offNetwork: offNetwork)
        }
        link.dropStuckProbe(at: at(t), offNetwork: offNetwork)
        if !busy(t) || link.state.isDown, link.probeDue(at: at(t), liveView: liveView) {
            link.probeSent(at: at(t))
            if up(t) { link.probeReturned(sentAt: at(t), answered: true, at: at(t), offNetwork: false) }
            else { pending = (t, t + timeout) }
        }
        if link.state != before { changes.append((t, link.state)) }
        t += 0.25
    }
    return changes
}
func firstDown(_ changes: [(at: Double, state: LinkState)]) -> Double? { changes.first { $0.state.isDown }?.at }

// Nothing wrong
check(play(120) { _ in true }.isEmpty, "steady live view never changes the link")
check(play(120, liveView: false) { _ in true }.isEmpty, "live view off: answered probes keep it up")
check(firstDown(play(60) { $0 < 10 || $0 > 13 }) == nil, "a 3 s hiccup isn't a drop")

// Drops
let drop = play(60) { $0 < 10 || $0 >= 30 }
check(firstDown(drop).map { $0 - 10 <= 8 } == true, "a drop shows within 8 s with live view on: \(drop)")
check(drop.map(\.state) == [.checking, .reconnecting(since: at(9.75)), .up], "checking, down since last heard, then up: \(drop)")
check(drop.last.map { $0.at - 30 <= 0.5 } == true, "frames bring it back at once")
let idle = play(60, liveView: false) { $0 < 10 || $0 >= 30 }
check(firstDown(idle).map { $0 - 10 <= 10 } == true, "within 10 s with live view off: \(idle)")
check(idle.last?.state == .up && idle.last!.at - 30 <= 6, "a probe brings it back with live view off")
let refused = play(60, timeout: 0) { $0 < 10 }
check(refused.count == 2 && refused[1].state.isDown && refused[1].at - refused[0].at >= 1, "probes that fail at once are a second apart: \(refused)")
let wrongWiFi = play(60, offNetwork: true) { $0 < 10 }
check(wrongWiFi.first?.state.isDown == true, "one miss is enough off the camera's Wi-Fi")

// Exposures, downloads and mode switches
check(play(60, busy: { $0 >= 10 && $0 < 41 }) { $0 < 10 || $0 >= 41 }.isEmpty, "a 30 s exposure isn't a drop")
let after = play(60, busy: { $0 >= 10 && $0 < 40 }) { $0 < 10 }
check(firstDown(after).map { $0 >= 40 && $0 <= 48 } == true, "a drop during an exposure shows once it's over: \(after)")
var down = LinkTracker(now: start)
down.missed(sentAt: at(5), at: at(8), offNetwork: true)
down.rest(at: at(9))
check(down.state == .reconnecting(since: start), "a shutter press while down doesn't bring the link up")

// Misses
var link = LinkTracker(now: start)
link.heard(at: at(10))
link.missed(sentAt: at(2), at: at(10.5), offNetwork: false)
check(link.state == .up, "a request that fails while frames arrive isn't a miss")
link.missed(sentAt: at(11), at: at(14), offNetwork: false)
link.missed(sentAt: at(11.2), at: at(14.2), offNetwork: false)
check(link.state == .checking, "two requests sent together are one miss")
link.missed(sentAt: at(14), at: at(17), offNetwork: false)
check(link.state == .reconnecting(since: at(10)), "the next one is a drop")

link = LinkTracker(now: start)
link.probeSent(at: at(2))
link.probeReturned(sentAt: at(2), answered: false, at: at(8), offNetwork: false)
link.missed(sentAt: at(5), at: at(8.01), offNetwork: false)
check(link.state == .checking, "a queued probe's failure, reported twice, is one miss")

// Probes
link = LinkTracker(now: start)
check(!link.probeDue(at: at(0.9), liveView: true), "no probe before the silence")
link.networkChanged()
check(link.probeDue(at: at(0.1), liveView: true), "a Wi-Fi change probes at once")
link.probeSent(at: at(0.1))
check(!link.probeDue(at: at(5), liveView: true), "one probe at a time")
link.dropStuckProbe(at: at(5), offNetwork: false)
check(link.state == .up, "a queued probe gets its time")
link.dropStuckProbe(at: at(6.1), offNetwork: false)
check(link.state == .checking && link.probeDue(at: at(6.1), liveView: true), "a stuck probe is a miss, and another goes out")
link.probeSent(at: at(6.1))
link.probeReturned(sentAt: at(0.1), answered: false, at: at(7), offNetwork: false)
check(link.state == .checking && !link.probeDue(at: at(8), liveView: true), "a stuck probe's late failure isn't counted again")
link.probeReturned(sentAt: at(0.1), answered: true, at: at(8), offNetwork: false)
check(link.state == .up, "but its late answer is a sign of life")

if failures == 0 { print("LinkState: all checks passed") } else { print("LinkState: \(failures) failed"); exit(1) }
