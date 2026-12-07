// The free trial and unlock rules (Shutterlink/Camera/UnlockState.swift). Run: scripts/test-unlock.sh
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

let start = Date(timeIntervalSince1970: 1_800_000_000)
let day: TimeInterval = 86_400
func at(_ days: Double) -> Date { start.addingTimeInterval(days * day) }

check(UnlockState.evaluate(unlocked: false, trialStart: nil, now: start) == .notStarted, "no trial yet")
check(!UnlockState.notStarted.isUnlocked, "not started is locked")
check(UnlockState.evaluate(unlocked: true, trialStart: nil, now: start) == .unlocked, "bought without trial")
check(UnlockState.evaluate(unlocked: true, trialStart: at(-400), now: start) == .unlocked, "bought after trial ended")

let end = UnlockState.trialEnd(from: start)
check(end == at(30), "trial is 30 × 24 h")
check(UnlockState.evaluate(unlocked: false, trialStart: start, now: start) == .trial(daysLeft: 30, ends: end), "first moment: 30 days")
check(UnlockState.evaluate(unlocked: false, trialStart: start, now: at(0.5)) == .trial(daysLeft: 30, ends: end), "half a day in: still 30")
check(UnlockState.evaluate(unlocked: false, trialStart: start, now: at(1)) == .trial(daysLeft: 29, ends: end), "one day in: 29")
check(UnlockState.evaluate(unlocked: false, trialStart: start, now: at(29.99)) == .trial(daysLeft: 1, ends: end), "last day: 1")
check(UnlockState.evaluate(unlocked: false, trialStart: start, now: at(29.99)).isUnlocked, "last day is unlocked")
check(UnlockState.evaluate(unlocked: false, trialStart: start, now: end) == .trialEnded, "ends exactly at 30 days")
check(!UnlockState.evaluate(unlocked: false, trialStart: start, now: at(45)).isUnlocked, "after the trial: locked")
check(UnlockState.evaluate(unlocked: false, trialStart: start, now: at(45)).trialUsed, "after the trial: trial used")
check(UnlockState.evaluate(unlocked: false, trialStart: start, now: at(-5)) == .trial(daysLeft: 30, ends: end),
      "clock set back before the start gives no extra days")

if failures == 0 { print("UnlockState: all checks passed") } else { print("UnlockState: \(failures) failed"); exit(1) }
