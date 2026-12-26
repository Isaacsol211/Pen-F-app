// The demo camera's settings and picture (Shutterlink/Camera/DemoSettings.swift, DemoScene.swift).
// Run: scripts/test-demo.sh [folder], which also writes the test pictures to `folder`.
import CoreImage
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}
/// The settings after some changes, from A mode unless they pick another.
func settings(_ changes: KeyValuePairs<String, String>) -> DemoSettings {
    var s = DemoSettings()
    _ = s.set("takemode", to: "A")
    for (name, value) in changes { check(s.set(name, to: value), "\(name) = \(value) refused") }
    return s
}
func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.05) -> Bool { abs(a - b) <= tolerance }

// What each mode lets you change.
var s = DemoSettings()
check(near(s.stops, 0), "starts on a normal exposure")
check(s.isSettable("shutspeedvalue"), "starts with a shutter dial that turns")
check(s.set("shutspeedvalue", to: "500") && near(s.stops, 0) && s.values["focalvalue"] == "2.8", "the first turn keeps the exposure")
s = settings([:])
check(s.set("focalvalue", to: "8.0") && !s.set("shutspeedvalue", to: "250"), "A: aperture only")
check(!s.set("focalvalue", to: "1.0"), "a value the lens doesn't have")
check(!s.set("artfilter", to: "popart"), "a setting it doesn't have")
s = settings(["takemode": "S"])
check(!s.set("focalvalue", to: "8.0") && s.set("shutspeedvalue", to: "250"), "S: shutter only")
s = settings(["takemode": "M"])
check(!s.isSettable("expcomp") && s.isSettable("focalvalue") && s.isSettable("shutspeedvalue"), "M: both, no EV")
s = settings(["takemode": "iAuto"])
check(!s.isSettable("isospeedvalue") && !s.isSettable("expcomp"), "iAuto: nothing")

// The camera keeps the exposure where it can.
for f in ["1.8", "5.6", "22"] { check(near(settings(["focalvalue": f]).stops, 0), "A at f/\(f) is exposed right") }
check(near(settings(["expcomp": "+2.0"]).stops, 2) && near(settings(["expcomp": "-1.3"]).stops, -1.3), "EV shifts the picture")
s = settings(["isospeedvalue": "200", "focalvalue": "8.0"])
check((s.seconds ?? 0) > 0.2, "a small aperture at low ISO is slow: \(s.values["shutspeedvalue"] ?? "")")
s = settings(["takemode": "S", "shutspeedvalue": "8000"])
check(s.stops < -1 && s.values["focalvalue"] == "1.8" && s.iso == 6400, "1/8000 runs out of light: \(s.stops)")
s = settings(["takemode": "M", "isospeedvalue": "400", "focalvalue": "2.8", "shutspeedvalue": "60"])
check(near(s.stops, 0), "M at the metered settings")
check(s.set("shutspeedvalue", to: "250") && near(s.stops, -2.06), "M: two stops faster is darker: \(s.stops)")
s = settings(["takemode": "M", "isospeedvalue": "200", "shutspeedvalue": "livecomp"])
check(s.seconds == nil && s.stops == 0 && s.stops(afterOpen: 600) == 0, "Live Composite doesn't burn out")
check(s.set("shutspeedvalue", to: "livebulb") && s.stops(afterOpen: 10) > 5, "Bulb gets brighter")
check(s.set("takemode", to: "A") && s.seconds != nil, "back in A the shutter is timed again")

// The picture follows the settings.
let folder = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
let scene = DemoScene()
/// Mean brightness, and mean red minus blue, of a JPEG.
func measure(_ jpeg: Data) -> (light: Double, warmth: Double, colour: Double) {
    let image = CIImage(data: jpeg)!
    let mean = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
    var p = [UInt8](repeating: 0, count: 4)
    CIContext().render(mean, toBitmap: &p, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    let (r, g, b) = (Double(p[0]), Double(p[1]), Double(p[2]))
    return ((r + g + b) / 3, r - b, abs(r - g) + abs(g - b))
}
@discardableResult
func shoot(_ name: String, _ s: DemoSettings, focus: Double = 0, time: Double = 0.1, live: Bool = false) -> Data {
    let jpeg = scene.jpeg(DemoLook(s, focus: focus), at: time, live: live) ?? Data()
    check(jpeg.starts(with: [0xFF, 0xD8]), "\(name): no picture")
    if let folder { try? jpeg.write(to: folder.appendingPathComponent(name + ".jpg")) }
    return jpeg
}
let normal = shoot("normal", DemoSettings())
let size = CIImage(data: normal)!.extent.size
check(size == CGSize(width: 1600, height: 1200), "photo is \(size)")
check(CIImage(data: shoot("live", DemoSettings(), live: true))!.extent.size == CGSize(width: 640, height: 480), "live view size")
let bright = measure(shoot("ev+2", settings(["expcomp": "+2.0"]))), dark = measure(shoot("ev-2", settings(["expcomp": "-2.0"])))
let plain = measure(normal)
check(bright.light > plain.light + 25 && dark.light < plain.light - 15, "EV: \(dark.light) \(plain.light) \(bright.light)")
let shade = measure(shoot("wb-shade", settings(["wbvalue": "16"]))), bulb = measure(shoot("wb-incandescent", settings(["wbvalue": "20"])))
check(shade.warmth > plain.warmth + 5 && bulb.warmth < plain.warmth - 5, "WB: \(bulb.warmth) \(plain.warmth) \(shade.warmth)")
check(measure(shoot("monotone", settings(["colortone": "monotone"]))).colour < 3, "monotone has no colour")
// Detail survives as JPEG bytes: a wide aperture blurs the town, a slow shutter the pinwheel.
let small = shoot("f16", settings(["focalvalue": "16"])), wide = shoot("f1.8", settings(["focalvalue": "1.8"]))
check(small != wide, "aperture changes the picture")
let base: KeyValuePairs = ["takemode": "S", "isospeedvalue": "Auto"]
var fast = settings(base), slow = settings(base)
check(fast.set("shutspeedvalue", to: "1000") && slow.set("shutspeedvalue", to: "4"), "S speeds")
check(shoot("1-1000", fast) != shoot("1-4", slow), "shutter changes the picture")
shoot("focus-town", settings(["focalvalue": "1.8"]), focus: 1)
var high = settings(["takemode": "M", "focalvalue": "8.0", "isospeedvalue": "25600"])
check(high.set("shutspeedvalue", to: "500"), "500")
let grainy = shoot("iso25600", high)
check(Double(grainy.count) > Double(normal.count) * 1.3, "ISO 25600 is noisy: \(grainy.count) against \(normal.count) bytes")
check(near(measure(grainy).light, plain.light, 14), "noise leaves the brightness alone: \(measure(grainy).light) against \(plain.light)")
var composite = settings(["takemode": "M", "isospeedvalue": "200"])
check(composite.set("shutspeedvalue", to: "livecomp"), "livecomp")
shoot("livecomp", composite)

// Live view keeps up: 20 frames a second.
let began = Date()
for i in 0..<60 { autoreleasepool { _ = scene.jpeg(DemoLook(DemoSettings(), focus: 0), at: Double(i) / 20, live: true) } }
let perFrame = Date().timeIntervalSince(began) / 60 * 1000
print(String(format: "live view: %.1f ms a frame", perFrame))
check(perFrame < 40, "too slow for live view")

print(failures == 0 ? "All demo camera tests passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
