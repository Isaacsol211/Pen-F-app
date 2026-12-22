import AppIntents

/// "Connect to Camera" for Shortcuts, Siri and the Action button. It opens the app and connects,
/// waiting up to 30 s while iOS rejoins the camera's Wi-Fi.
struct ConnectCameraIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect to Camera"
    static let description = IntentDescription("Opens Shutterlink and connects to your camera over its Wi-Fi.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        CameraModel.shared.connectFromShortcut()
        return .result()
    }
}

struct ShutterlinkShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ConnectCameraIntent(),
                    phrases: [
                        "Connect to my camera with \(.applicationName)",
                        "Connect \(.applicationName)",
                    ],
                    shortTitle: "Connect to Camera",
                    systemImageName: "camera.aperture")
        #if !targetEnvironment(macCatalyst)
        AppShortcut(intent: FireShutterIntent(),
                    phrases: [
                        "Take a photo with \(.applicationName)",
                        "Fire \(.applicationName)",
                    ],
                    shortTitle: "Fire Shutter",
                    systemImageName: "camera.shutter.button")
        #endif
    }
}
