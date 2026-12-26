import Foundation

/// The demo camera's settings: what each mode lets you change, and what the camera picks by itself.
/// The lists and the rules for what is settable are the PEN-F's, as in mock-camera/mock_penf.py. Kept
/// free of UIKit so it can be tested on its own (scripts/test-demo.sh).
struct DemoSettings: Equatable {
    private(set) var values: [String: String] = [
        "takemode": "S", "drivemode": "normal", "focalvalue": "2.8", "expcomp": "0.0",
        "shutspeedvalue": "60", "isospeedvalue": "Auto", "wbvalue": "0", "colortone": "natural",
    ]
    /// How far the picture is from a normal exposure, in stops.
    private(set) var stops = 0.0
    /// The sensitivity in use, also when ISO is on Auto.
    private(set) var iso = 400.0

    static let shutters = ["livecomp", "livetime", "livebulb", "60\"", "50\"", "40\"", "30\"", "25\"", "20\"", "15\"", "13\"", "10\"",
                           "8\"", "6\"", "5\"", "4\"", "3.2\"", "2.5\"", "2\"", "1.6\"", "1.3\"", "1\"", "1.3", "1.6", "2", "2.5", "3",
                           "4", "5", "6", "8", "10", "13", "15", "20", "25", "30", "40", "50", "60", "80", "100", "125", "160",
                           "200", "250", "320", "400", "500", "640", "800", "1000", "1250", "1600", "2000", "2500", "3200",
                           "4000", "5000", "6400", "8000"]
    static let options: [String: [String]] = [
        "takemode": ["iAuto", "P", "A", "S", "M", "movie"],
        "drivemode": ["normal", "lowvib-normal", "silent-normal", "continuous-H", "continuous-L"],
        "focalvalue": ["1.8", "2.0", "2.2", "2.5", "2.8", "3.2", "3.5", "4.0", "4.5", "5.0", "5.6", "6.3", "7.1", "8.0",
                       "9.0", "10", "11", "13", "14", "16", "18", "20", "22"],
        "expcomp": (-15...15).map { $0 == 0 ? "0.0" : String(format: "%+.1f", Double($0) / 3) },
        "shutspeedvalue": shutters,
        "isospeedvalue": ["Auto", "Low", "200", "250", "320", "400", "500", "640", "800", "1000", "1250", "1600", "2000",
                          "2500", "3200", "4000", "5000", "6400", "8000", "10000", "12800", "16000", "20000", "25600"],
        "wbvalue": ["0", "18", "16", "17", "20", "35", "23"],
        "colortone": ["i_finish", "vivid", "natural", "flat", "monotone"],
    ]

    init() { meter() }

    func isSettable(_ name: String) -> Bool {
        let mode = values["takemode"] ?? ""
        return switch name {
        case "focalvalue": ["A", "M"].contains(mode)
        case "shutspeedvalue": ["S", "M"].contains(mode)
        case "expcomp": !["M", "iAuto"].contains(mode)
        case "isospeedvalue", "wbvalue", "colortone": mode != "iAuto"
        default: true
        }
    }

    /// False when the camera wouldn't take it: not in this mode, or not one of its values.
    mutating func set(_ name: String, to value: String) -> Bool {
        guard isSettable(name), Self.options[name]?.contains(value) == true else { return false }
        values[name] = value
        meter()
        return true
    }

    var aperture: Double { Double(values["focalvalue"] ?? "") ?? 2.8 }
    /// Seconds the shutter is set to; nil for Live Composite, Live Time and Live Bulb.
    var seconds: Double? { PropertyFormat.seconds(fromShutter: values["shutspeedvalue"] ?? "") }

    /// Stops from normal once an open-ended exposure has run this long. Live Composite only adds new
    /// light, so it stays as it was.
    func stops(afterOpen elapsed: Double) -> Double {
        guard values["shutspeedvalue"] != "livecomp" else { return 0 }
        return Self.light(aperture, elapsed, iso) - Self.scene
    }

    // MARK: - Metering

    /// The scene, a harbour at dusk, is right at f/2.8, 1/60 s, ISO 400.
    private static let scene = light(2.8, 1.0 / 60, 400)
    private static let autoISO = 200.0...6400.0
    private static let lens = 1.8...22.0
    private static let speeds = (1.0 / 8000)...60.0

    private static func light(_ f: Double, _ t: Double, _ iso: Double) -> Double { log2(t * iso / (f * f)) }
    private static func clamp(_ x: Double, _ r: ClosedRange<Double>) -> Double { min(max(x, r.lowerBound), r.upperBound) }

    /// Works out what the camera picks in this mode, and how bright the picture comes out.
    private mutating func meter() {
        let mode = values["takemode"] ?? "P"
        let compensation = mode == "iAuto" ? 0 : Double(values["expcomp"] ?? "") ?? 0
        let wanted = Self.scene + compensation
        let auto = mode == "iAuto" || values["isospeedvalue"] == "Auto"
        let fixed = values["isospeedvalue"] == "Low" ? 100 : Double(values["isospeedvalue"] ?? "") ?? 400
        /// The Auto ISO that gives the wanted exposure at this aperture and speed.
        func iso(_ f: Double, _ t: Double) -> Double { auto ? Self.clamp(exp2(wanted) * f * f / t, Self.autoISO) : fixed }

        switch mode {
        case "M", "S":
            // Live Composite, Time and Bulb have no length to meter for: the picture stays as it is.
            guard let t = seconds else {
                self.iso = auto ? 200 : fixed
                stops = 0
                return
            }
            var f = aperture
            if mode == "S" {
                self.iso = iso(2.8, t)
                f = Self.clamp(sqrt(t * self.iso / exp2(wanted)), Self.lens)
                values["focalvalue"] = Self.nearest(f, in: Self.options["focalvalue"] ?? []) { Double($0) }
            } else {
                self.iso = iso(f, t)
            }
            // EV does nothing in M with a fixed ISO, as on the camera.
            stops = Self.light(f, t, self.iso) - Self.scene
        default:
            let f = mode == "A" ? aperture : 4
            self.iso = iso(f, 1.0 / 60)
            let t = Self.clamp(exp2(wanted) * f * f / self.iso, Self.speeds)
            values["focalvalue"] = Self.nearest(f, in: Self.options["focalvalue"] ?? []) { Double($0) }
            values["shutspeedvalue"] = Self.nearest(t, in: Self.shutters) { PropertyFormat.seconds(fromShutter: $0) }
            stops = Self.light(f, t, self.iso) - Self.scene
        }
    }

    private static func nearest(_ target: Double, in options: [String], _ number: (String) -> Double?) -> String {
        options.compactMap { option in number(option).map { (option, abs(log2($0 / target))) } }
            .min { $0.1 < $1.1 }?.0 ?? ""
    }
}
