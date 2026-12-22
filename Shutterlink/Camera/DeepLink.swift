import Foundation

/// A `shutterlink://` link. Any web page or app can open one, so all it can do is show a screen: it
/// never connects, joins Wi-Fi, changes a setting or shoots.
///
///   shutterlink://preset/fireworks    Presets, opened at Fireworks
///
/// Has no UI of its own, so it can be tested alone (scripts/test-deep-link.sh).
enum DeepLink: Equatable {
    /// A one-tap recipe's id.
    case preset(String)

    /// Nil for anything but a link the app knows, with nothing added to it.
    init?(_ url: URL, presets: [String]) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "shutterlink", parts.host?.lowercased() == "preset",
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        var name = parts.path.lowercased()
        guard name.hasPrefix("/") else { return nil }
        name.removeFirst()
        if name.hasSuffix("/") { name.removeLast() }
        guard presets.contains(name) else { return nil }
        self = .preset(name)
    }

    /// What to do with a link to a preset.
    enum Action: Equatable {
        /// Keep it, and say it opens once the camera is connected.
        case wait
        case open
        /// The camera is exposing, filming or in the middle of a series: leave it be.
        case leaveBe
    }

    static func action(connected: Bool, busy: Bool) -> Action {
        !connected ? .wait : busy ? .leaveBe : .open
    }
}
