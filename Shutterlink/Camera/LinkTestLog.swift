#if DEBUG
import SwiftUI

/// Debug builds only: what happened to the camera's link, with times, kept between launches for the
/// tests on real cameras (Request log ▸ Reconnect tests).
@MainActor
@Observable
final class LinkTestLog {
    static let shared = LinkTestLog()
    private static let key = "debug.linkLog"

    private(set) var lines: [String] = UserDefaults.standard.stringArray(forKey: key) ?? [] {
        didSet { UserDefaults.standard.set(lines, forKey: Self.key) }
    }
    var drops: Int { lines.count { $0.contains(" LOST ") } }

    private init() {
        for (name, text) in [(UIApplication.didEnterBackgroundNotification, "app left the screen"),
                             (UIApplication.willEnterForegroundNotification, "app back on screen")] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { LinkTestLog.shared.add(text) }
            }
        }
    }

    func add(_ text: String, at date: Date = Date()) {
        let line = "\(date.formatted(.dateTime.month().day().hour().minute().second())) \(text)"
        debugLog("linktest: \(line)")
        lines = (lines + [line]).suffix(500)
    }

    func clear() { lines = [] }

    func linkChanged(from old: LinkState, to new: LinkState, camera: CameraModel) {
        switch (old, new) {
        case (_, .reconnecting(let since)):
            let silent = String(format: "%.1f", Date().timeIntervalSince(since))
            note("LOST contact, silent for \(silent) s, live view \(camera.liveViewRunning ? "on" : "off")")
        case (.reconnecting(let since), _):
            note("BACK after \(String(format: "%.1f", Date().timeIntervalSince(since))) s")
        default: break
        }
    }

    func wifiChanged() { note("Wi-Fi changed") }

    /// Adds `text` with the network iOS says the phone is on, which takes a moment to ask.
    private func note(_ text: String) {
        let date = Date()
        let app = UIApplication.shared.applicationState == .background ? "app in background" : "app on screen"
        let address = NetworkInfo.wifiAddress() ?? "no Wi-Fi address"
        Task {
            let ssid = await CameraWiFi.current()?.ssid ?? "unknown network"
            add("\(text) | \(ssid), \(address) | \(app) | joinOnce=\(CameraWiFi.joinOnce)", at: date)
        }
    }

    /// `CameraWiFi.join` for the saved network, without going through `CameraModel.join` (which only
    /// runs while disconnected).
    func joinAgain(_ network: CameraNetwork) async {
        add("JOIN \(network.ssid) called | joinOnce=\(CameraWiFi.joinOnce)")
        let started = Date()
        var result = "joined"
        do { try await CameraWiFi.join(network) } catch { result = "failed: \(error.localizedDescription)" }
        add("JOIN \(result) after \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
    }
}

/// Request log ▸ Reconnect tests.
struct LinkTestView: View {
    @Environment(CameraModel.self) private var camera
    @State private var joinOnce = CameraWiFi.joinOnce
    @State private var joining = false
    private var log: LinkTestLog { .shared }

    private var network: CameraNetwork? {
        camera.joinedNetwork ?? camera.savedCameras.lazy.compactMap { camera.savedNetwork(for: $0) }.first
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Link", value: camera.link.isDown ? "Lost" : "Up")
                LabeledContent("Saved network", value: network?.ssid ?? "none")
                Toggle("joinOnce", isOn: $joinOnce)
                    .onChange(of: joinOnce) { _, on in
                        CameraWiFi.joinOnce = on
                        log.add("joinOnce set to \(on)")
                    }
                if let network {
                    Button(joining ? "Joining…" : "Join again") {
                        joining = true
                        Task { await log.joinAgain(network); joining = false }
                    }
                    .disabled(joining)
                    Button("Remove the network from iOS") {
                        CameraWiFi.remove(ssid: network.ssid)
                        log.add("REMOVED \(network.ssid) from iOS")
                    }
                }
            } footer: { Text("joinOnce takes effect at the next join. Remove the network first, or iOS keeps the old setting.") }
            Section("\(log.drops) drops") {
                ForEach(Array(log.lines.enumerated().reversed()), id: \.offset) { Text($1).font(.footnote).textSelection(.enabled) }
            }
        }
        .navigationTitle("Reconnect tests")
        .toolbar {
            Button("Copy") { UIPasteboard.general.string = log.lines.joined(separator: "\n") }
            Button("Clear") { log.clear() }
        }
    }
}
#endif
