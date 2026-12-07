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

// Early users (1.0 had everything free): only an App Store production record counts. TestFlight, App
// Review and Xcode run in the sandbox, where the original version says nothing, so they never qualify.
func early(_ production: Bool, _ version: String, mac: Bool = false) -> Bool {
    UnlockState.isEarlyUser(production: production, originalAppVersion: version, isMac: mac,
                            lastFreeBuild: 4, firstPaidMacVersion: "1.1")
}
check(early(true, "4"), "production install of 1.0 (4) is an early user")
check(early(true, "1"), "production install of 1.0 (1) is an early user")
check(!early(true, "5"), "first installed build 5: not an early user")
check(!early(true, "16"), "first installed 2.0 (16): not an early user")
check(!early(false, "1"), "sandbox (TestFlight, App Review) never counts, even as build 1")
check(!early(false, "4"), "sandbox build 4 doesn't count")
check(!early(true, "garbage"), "an unreadable version doesn't count")
check(early(true, "1.0", mac: true), "Mac first installed 1.0 is an early user")
check(!early(true, "1.1", mac: true), "Mac first installed 1.1 is not")
check(!early(false, "1.0", mac: true), "Mac sandbox never counts")

// After the trial there's no way round the purchase: the only inputs are the store's own records.
check(!UnlockState.evaluate(unlocked: false, trialStart: at(-31), now: start).isUnlocked, "a tester 31 days in is locked")

if failures == 0 { print("UnlockState: all checks passed") } else { print("UnlockState: \(failures) failed"); exit(1) }
