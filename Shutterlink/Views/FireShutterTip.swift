import SwiftUI

/// Tells people about the Fire Shutter control: once, on the remote screen from the second connection on,
/// and any time from the ⋯ menu ("Shoot from the Lock Screen").
enum FireShutterTip {
    static let seenKey = "seenFireShutterTip"
    static let connectionsKey = "connections"

    /// Only in builds that carry the control: the ShutterlinkControls extension, which the Mac app hasn't.
    static let isAvailable: Bool = {
        guard let plugIns = Bundle.main.builtInPlugInsURL else { return false }
        return FileManager.default.fileExists(atPath: plugIns.appending(path: "ShutterlinkControls.appex").path)
    }()

    static func countConnection() {
        let defaults = UserDefaults.standard
        defaults.set(defaults.integer(forKey: connectionsKey) + 1, forKey: connectionsKey)
    }
}

/// The one-time card over the live view, among the banners.
struct FireShutterTipCard: View {
    @AppStorage(FireShutterTip.seenKey) private var seen = false
    @AppStorage(FireShutterTip.connectionsKey) private var connections = 0
    @State private var showSteps = false

    var body: some View {
        if FireShutterTip.isAvailable, !seen, connections >= 2 {
            HStack(spacing: 10) {
                Button { showSteps = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "camera.shutter.button").foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Shoot without opening the app").font(.footnote.weight(.semibold))
                            Text("Show me how").font(.footnote).foregroundStyle(Theme.accent)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Button { withAnimation(.snappy) { seen = true } } label: {
                    Image(systemName: "xmark").frame(width: Theme.target, height: Theme.target).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .foregroundStyle(Theme.text)
            .padding(.leading, 14)
            .padding(.vertical, 4)
            .surface(.regular.tint(Theme.accent.opacity(0.18)), in: .rect(cornerRadius: 16))
            .padding(.horizontal, 12)
            .dPanelCover(isPresented: Binding(get: { showSteps }, set: { showSteps = $0; if !$0 { seen = true } }),
                         title: "Shoot without opening the app") { FireShutterSteps() }
        }
    }
}

/// Where to add the control.
struct FireShutterSteps: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Fire the shutter from \(Self.isPhone ? "the Action button, Control Center or the Lock Screen" : "Control Center"). Shutterlink connects and shoots in the background.")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 4)
                if Self.isPhone {
                    SectionLabel("Action button (iPhone 15 Pro and later)")
                    NoteRow("Settings ▸ Action Button ▸ swipe to Controls ▸ Choose a Control ▸ search for Shutterlink ▸ Fire Shutter")
                }
                SectionLabel("Control Center")
                NoteRow("Swipe down from the top right corner ▸ + ▸ Add a Control ▸ Shutterlink ▸ Fire Shutter")
                if Self.isPhone {
                    SectionLabel("Lock Screen")
                    NoteRow("Hold the Lock Screen ▸ Customize ▸ Lock Screen ▸ remove a button at the bottom ▸ + ▸ Fire Shutter")
                }
                NoteRow("Your \(Platform.device) needs to be on the camera's Wi-Fi. Shutterlink can't join it while the app is closed.", color: Theme.tertiary)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
    }

    private static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
}
