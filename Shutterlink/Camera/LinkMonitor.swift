import Foundation
import Network

/// Notices when the connected camera can't be reached any more, for every brand, and keeps
/// `CameraModel.link` up to date (the rules are `LinkTracker`'s). Runs from connect to disconnect.
///
/// Live-view frames and answered requests are signs of life. When there are none for a moment, or the
/// phone's Wi-Fi changes, it probes the camera. It never probes during an exposure, a download or a
/// mode switch: the camera answers one request at a time, so those would look like a drop.
///
/// While the link is down it goes on probing, and the link is up again as soon as the camera answers.
@MainActor
final class LinkMonitor {
    private weak var camera: CameraModel?
    private var tracker = LinkTracker(now: Date())
    private var loop: Task<Void, Never>?
    private let wifi = NWPathMonitor(requiredInterfaceType: .wifi)

    init(camera: CameraModel) {
        self.camera = camera
        var first = true   // the monitor starts by reporting the path as it is
        wifi.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                if !first { self?.wifiChanged(path) }
                first = false
            }
        }
        wifi.start(queue: DispatchQueue(label: "shutterlink.link-monitor"))
        loop = Task { [weak self] in
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                // iOS had the app suspended: the silence says nothing about the camera.
                let slept = Date().timeIntervalSince(last) > 3
                last = Date()
                self.tick(afterSleep: slept)
            }
        }
    }

    func stop() {
        loop?.cancel()
        wifi.cancel()
    }

    /// A live-view frame arrived, or the camera answered a request.
    func heard() { update { $0.heard(at: Date()) } }

    /// A request sent at `sentAt` got no answer.
    func missed(sentAt: Date) {
        let off = offNetwork
        update { $0.missed(sentAt: sentAt, at: Date(), offNetwork: off) }
    }

    private var offNetwork: Bool { camera.map { NetworkInfo.isOff(networkOf: $0.connectionHost) } ?? false }

    /// The camera is doing something that keeps it from answering.
    private var resting: Bool {
        guard let camera else { return false }
        return camera.isShooting || camera.isSwitchingMode || camera.galleryLoading || camera.transfers > 0
    }

    private func wifiChanged(_ path: NWPath) {
        debugLog("link: Wi-Fi changed (\(path.status), \(NetworkInfo.wifiAddress() ?? "no address"))")
        #if DEBUG
        LinkTestLog.shared.wifiChanged()
        #endif
        tracker.networkChanged()
    }

    private func tick(afterSleep: Bool) {
        guard let camera, let driver = camera.driver else { return }
        if resting || afterSleep { update { $0.rest(at: Date()) } }
        // `networkChanged` may ask for a probe during an exposure: it waits for the end. A link that is
        // down is probed all the same (a shutter press then is only a request nobody hears).
        guard !resting || camera.link.isDown else { return }
        let off = offNetwork
        update { $0.dropStuckProbe(at: Date(), offNetwork: off) }
        guard tracker.probeDue(at: Date(), liveView: camera.liveViewRunning) else { return }
        let sent = Date()
        tracker.probeSent(at: sent)
        Task { [weak self] in
            let answered = await driver.probe()
            guard let self else { return }
            let off = !answered && self.offNetwork
            self.update { $0.probeReturned(sentAt: sent, answered: answered, at: Date(), offNetwork: off) }
        }
    }

    private func update(_ change: (inout LinkTracker) -> Void) {
        let before = tracker.state
        let lastHeard = tracker.lastHeard
        change(&tracker)
        guard tracker.state != before, let camera, camera.linkMonitor === self else { return }
        camera.link = tracker.state
        switch (before, tracker.state) {
        case (_, .reconnecting(let since)):
            debugLog("link: lost contact, last heard \(String(format: "%.1f", Date().timeIntervalSince(since))) s ago")
        case (.reconnecting, _):
            debugLog("link: the camera answers again after \(String(format: "%.1f", Date().timeIntervalSince(lastHeard))) s")
        default:
            debugLog("link: \(tracker.state)")
        }
        #if DEBUG
        LinkTestLog.shared.linkChanged(from: before, to: tracker.state, camera: camera)
        #endif
    }
}
