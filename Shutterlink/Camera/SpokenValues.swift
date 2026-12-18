import Foundation

/// What VoiceOver says for a camera setting: the words a photographer would say out loud, not the
/// glyphs on screen. "F4" is read as "aperture f 4", "1/250" as "shutter 1 250th of a second", "+0.7"
/// as "exposure compensation plus 0.7 stops".
extension PropertyFormat {
    /// The setting's name as it is spoken ("Exposure compensation", not "EV").
    static func spokenTitle(_ name: String) -> String {
        switch name {
        case "takemode": "Mode"
        case "focalvalue": "Aperture"
        case "shutspeedvalue": "Shutter speed"
        case "isospeedvalue": "ISO"
        case "expcomp": "Exposure compensation"
        case "wbvalue": "White balance"
        case "drivemode": "Drive"
        case "quality": "Image quality"
        case "colorphase": "Hue"
        case "exposemovie": "Movie exposure mode"
        default: title(for: name)
        }
    }

    /// "Aperture, f 4": the title and the spoken value, for a label that names both.
    static func spokenSetting(_ name: String, _ value: String) -> String {
        let title = spokenTitle(name), said = spoken(name, value)
        // "ISO 400" and "Auto ISO" already name the setting.
        return said.localizedCaseInsensitiveContains(title) ? said : "\(title), \(said)"
    }

    /// The value alone, in words. Takes either the camera's raw value ("250", "4.0", "+0.7") or what the
    /// screen shows for it ("1/250", "f/4", "F4", "ISO 400", "LC").
    static func spoken(_ name: String, _ value: String) -> String {
        let v = value.trimmingCharacters(in: .whitespaces)
        switch name {
        case "takemode", "exposemovie":
            return spokenMode(v)
        case "focalvalue":
            var number = v
            if number.lowercased().hasPrefix("f/") { number.removeFirst(2) } else if number.first == "F" || number.first == "f" { number.removeFirst() }
            guard let f = Double(number) else { return v }
            return "f " + trimmed(f)
        case "shutspeedvalue":
            return spokenShutter(v)
        case "isospeedvalue":
            let number = v.replacingOccurrences(of: "ISO", with: "").trimmingCharacters(in: .whitespaces)
            switch number.lowercased() {
            case "auto", "a": return "Auto ISO"
            case "iauto", "i_iso": return "Intelligent auto ISO"
            case "low", "l": return "ISO low"
            case "high", "h": return "ISO high"
            default: return Double(number) != nil ? "ISO \(number)" : display(name, v)
            }
        case "expcomp":
            let number = v.replacingOccurrences(of: "±", with: "").replacingOccurrences(of: "−", with: "-")
            guard let ev = Double(number) else { return v }
            if ev == 0 { return "0" }
            let size = trimmed(abs(ev))
            return (ev > 0 ? "plus " : "minus ") + size + (abs(ev) == 1 ? " stop" : " stops")
        case "wbvalue":
            let full = whiteBalance[v] ?? display(name, v)
            switch full {
            case "AWB", "Auto": return "Auto"
            case "Incand.": return "Incandescent"
            case "Fluor.": return "Fluorescent"
            case "Underw.": return "Underwater"
            case "Kelvin", "Custom K", "K": return "Custom colour temperature"
            default:
                if full.hasPrefix("OT ") { return "One-touch " + full.dropFirst(3) }
                if full.hasSuffix("K"), let kelvin = Int(full.dropLast()) { return "\(kelvin) kelvin" }
                return full
            }
        case "drivemode":
            return display(name, v)
                .replacingOccurrences(of: "Cont.", with: "Continuous")
                .replacingOccurrences(of: "Cont ", with: "Continuous ")
        default:
            return display(name, v)
        }
    }

    private static func spokenMode(_ value: String) -> String {
        switch value.lowercased() {
        case "iauto", "auto": "Intelligent auto"
        case "p": "P, program"
        case "a": "A, aperture priority"
        case "s": "S, shutter priority"
        case "m": "M, manual"
        case "art": "Art filter"
        case "movie", "video": "Video"
        case "b", "bulb": "Bulb"
        default: value
        }
    }

    private static func spokenShutter(_ value: String) -> String {
        switch value.lowercased() {
        case "lc", "livecomp", "live comp": return "Live Composite"
        case "lt", "livetime", "live time": return "Live Time"
        case "lb", "livebulb", "live bulb": return "Live Bulb"
        case "bulb": return "Bulb"
        case "time": return "Time"
        default: break
        }
        // 60" (or 60s) is whole seconds; 1/250 (or the raw 250) is a fraction of one.
        if value.hasSuffix("\"") || value.hasSuffix("s"), let s = Double(value.dropLast()) {
            return seconds(s)
        }
        var denominator = value.hasSuffix("s") ? String(value.dropLast()) : value
        if denominator.hasPrefix("1/") { denominator.removeFirst(2) }
        guard let d = Double(denominator), d > 0 else { return value }
        if d.rounded() == d, d >= 10 {
            return "1 \(Int(d))\(ordinalSuffix(Int(d))) of a second"
        }
        return seconds(1 / d)
    }

    private static func seconds(_ s: Double) -> String {
        let precision = s < 1 ? 100.0 : 10.0
        let rounded = (s * precision).rounded() / precision
        return rounded == 1 ? "1 second" : "\(trimmed(rounded)) seconds"
    }

    /// "250th", "2nd", "3rd": read by VoiceOver as an ordinal, so 1 250th is "one two-hundred-fiftieth".
    private static func ordinalSuffix(_ n: Int) -> String {
        if (11...13).contains(n % 100) { return "th" }
        switch n % 10 {
        case 1: return "st"
        case 2: return "nd"
        case 3: return "rd"
        default: return "th"
        }
    }

    /// 4.0 → "4", 5.6 → "5.6".
    private static func trimmed(_ x: Double) -> String {
        x.rounded() == x ? String(Int(x)) : String(format: "%g", x)
    }
}
