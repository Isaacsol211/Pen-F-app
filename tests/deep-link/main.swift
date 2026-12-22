import Foundation

// Tests for DeepLink.swift, run by scripts/test-deep-link.sh.

var failures = 0
func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition { failures += 1; print("FAIL line \(line): \(what)") }
}
let presets = ["moon", "fireworks"]
func link(_ text: String) -> DeepLink? { URL(string: text).flatMap { DeepLink($0, presets: presets) } }

check(link("shutterlink://preset/fireworks") == .preset("fireworks"), "the event's link")
check(link("shutterlink://preset/fireworks/") == .preset("fireworks"), "trailing slash")
check(link("SHUTTERLINK://Preset/Fireworks") == .preset("fireworks"), "capitals")
check(link("shutterlink://preset/fireworks?ct=event") == .preset("fireworks"), "a campaign tag changes nothing")
check(link("shutterlink://preset/moon") == .preset("moon"), "another preset")

for bad in ["shutterlink://", "shutterlink://preset", "shutterlink://preset/", "shutterlink://preset//",
            "shutterlink://preset/unknown", "shutterlink://preset/fireworks/apply", "shutterlink://preset//fireworks",
            "shutterlink://shoot", "shutterlink://connect/fireworks", "shutterlink:preset/fireworks",
            "shutterlink:///fireworks", "https://preset/fireworks", "other://preset/fireworks",
            "shutterlink://user@preset/fireworks", "shutterlink://preset:80/fireworks", "shutterlink://preset/../fireworks"] {
    check(link(bad) == nil, "ignored: \(bad)")
}

check(DeepLink.action(connected: false, busy: false) == .wait, "waits for the camera")
check(DeepLink.action(connected: true, busy: false) == .open, "opens")
check(DeepLink.action(connected: true, busy: true) == .leaveBe, "never interrupts an exposure")

print(failures == 0 ? "DeepLink: all checks passed" : "DeepLink: \(failures) failed")
exit(failures == 0 ? 0 : 1)
