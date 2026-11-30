import SwiftUI

enum VolumeShutterKey {
    /// More ▸ "Volume buttons take a picture" (off until turned on).
    static let enabled = "volumeShutter"
}

#if !targetEnvironment(macCatalyst)
import AVFoundation
import MediaPlayer

/// More ▸ "Volume buttons take a picture": while the camera screen shows and the camera is ready to
/// shoot, a press of either volume button (or a Bluetooth selfie remote, which sends volume up) is one
/// press of the shutter. The volume goes back to where it was after each press.
///
/// iOS only sends its camera-button events (AVCaptureEventInteraction) to apps running the phone's
/// own camera, which this app doesn't, so this watches the output volume instead. The hidden
/// MPVolumeView keeps iOS from showing its volume pop-up meanwhile.
struct VolumeShutter: UIViewRepresentable {
    var isActive: Bool
    var press: () -> Void

    func makeUIView(context: Context) -> VolumeButtonView { VolumeButtonView() }

    func updateUIView(_ view: VolumeButtonView, context: Context) {
        view.press = press
        view.isActive = isActive
    }

    static func dismantleUIView(_ view: VolumeButtonView, coordinator: ()) {
        view.isActive = false
    }
}

final class VolumeButtonView: UIView {
    var press: () -> Void = {}
    var isActive = false {
        didSet { if isActive != oldValue { isActive ? start() : stop() } }
    }

    /// Off screen but in the window: that's what keeps the volume pop-up away.
    private let volumeView = MPVolumeView(frame: CGRect(x: -3000, y: -3000, width: 10, height: 10))
    private var observation: NSKeyValueObservation?
    /// The volume to return to after each press.
    private var baseline: Float = 0.5
    /// The volume before this started, when it had to move off the top or bottom.
    private var original: Float?
    private var lastPress = Date.distantPast

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func start() {
        addSubview(volumeView)
        // Activating the audio session can block for a while: not on the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.ambient, options: [.mixWithOthers])
            try? session.setActive(true)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isActive, self.observation == nil else { return }
                self.watch(session)
            }
        }
    }

    private func watch(_ session: AVAudioSession) {
        baseline = session.outputVolume
        // At full volume "up" changes nothing (and at zero, "down"), so neither could be seen: move
        // one step in, and back when this stops.
        let step: Float = 1 / 16
        if baseline > 1 - step / 2 || baseline < step / 2 {
            original = baseline
            baseline = baseline > 0.5 ? 1 - step : step
            setVolume(baseline)
        }
        observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            DispatchQueue.main.async { self?.volumeChanged(to: value) }
        }
    }

    private func stop() {
        observation?.invalidate()
        observation = nil
        guard let original else {
            volumeView.removeFromSuperview()
            return
        }
        setVolume(original)
        self.original = nil
        // The slider has to be in the window while it puts the volume back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            if self?.isActive == false { self?.volumeView.removeFromSuperview() }
        }
    }

    private func volumeChanged(to value: Float) {
        guard isActive, abs(value - baseline) > 0.001 else { return }  // our own reset coming back
        // Holding a button repeats; one picture per press.
        if Date().timeIntervalSince(lastPress) > 0.35 {
            lastPress = Date()
            press()
        }
        setVolume(baseline)
    }

    private func setVolume(_ value: Float) {
        guard let slider = volumeView.subviews.lazy.compactMap({ $0 as? UISlider }).first else { return }
        // The slider ignores a change made in the same pass as the press that moved it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { slider.value = value }
    }
}
#endif
