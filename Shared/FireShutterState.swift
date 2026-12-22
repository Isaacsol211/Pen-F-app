import Foundation
#if os(iOS) && !targetEnvironment(macCatalyst)
import WidgetKit
#endif

// What the Fire Shutter control shows, shared by the app (which writes it) and the ShutterlinkControls
// widget extension (which draws it). Has nothing of `CameraModel` in it, so the extension can compile it.
// The rules are tested by scripts/test-fire-shutter.sh.

enum FireShutterState: Codable, Equatable {
    case idle
    case connecting(cameraName: String?)
    case firing
    /// A long exposure is still running on the camera.
    case exposing(until: Date)
    case done(message: String)
    case failed(message: String)

    /// Under the symbol in Control Center.
    var title: String {
        switch self {
        case .idle: "Fire Shutter"
        case .connecting: "Connecting…"
        case .firing: "Firing…"
        case .exposing: "Exposing"
        case .done(let message), .failed(let message): message
        }
    }

    /// The short status line; nil when the title says it all.
    var status: String? {
        switch self {
        case .idle, .firing, .exposing: nil
        case .connecting(let name): name
        case .done(let message), .failed(let message): message
        }
    }

    var symbol: String {
        switch self {
        case .idle: "camera.shutter.button"
        case .connecting: "wifi"
        case .firing: "camera.shutter.button.fill"
        case .exposing: "timer"
        case .done: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }
}

/// The state with when it was saved, so it can wear off by itself.
struct SavedFireShutterState: Codable, Equatable {
    var state: FireShutterState
    var at: Date

    /// How long "Shot taken" and "Camera not found" stay.
    static let resultStays: TimeInterval = 6
    /// A press takes 25 s at most; anything older means iOS ended the app part way.
    static let pressLimit: TimeInterval = 30

    func current(now: Date) -> FireShutterState {
        let age = now.timeIntervalSince(at)
        switch state {
        case .idle: return .idle
        // The clock was set back: don't let it stick.
        case _ where age < -1: return .idle
        case .connecting, .firing: return age < Self.pressLimit ? state : .idle
        case .exposing(let until): return now < until ? state : .idle
        case .done, .failed: return age < Self.resultStays ? state : .idle
        }
    }
}

enum FireShutterStore {
    static let appGroup = "group.com.apexcommerce.shutterlink"
    /// The control's kind (`FireShutterControl`).
    static let controlKind = "com.apexcommerce.shutterlink.fire-shutter"
    private static let key = "fireShutter.state"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }

    static func save(_ state: FireShutterState) {
        defaults?.set(try? JSONEncoder().encode(SavedFireShutterState(state: state, at: Date())), forKey: key)
        reload()
    }

    static func current(now: Date) -> FireShutterState {
        guard let data = defaults?.data(forKey: key),
              let saved = try? JSONDecoder().decode(SavedFireShutterState.self, from: data) else { return .idle }
        return saved.current(now: now)
    }

    /// Asks the system to read the state again. It may hold this back when asked often.
    static func reload() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        ControlCenter.shared.reloadControls(ofKind: controlKind)
        #endif
    }
}
