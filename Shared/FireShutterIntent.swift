// iPhone and iPad: Mac Catalyst has no controls, and the Watch has its own shutter.
#if os(iOS) && !targetEnvironment(macCatalyst)
import AppIntents

/// "Fire Shutter" for the control, the Action button, Siri and Shortcuts: takes a photo without opening
/// the app.
///
/// In both the app and the ShutterlinkControls extension, as the control has to name it, but it must run
/// in the app: only the app has the camera connection and the Local Network permission.
struct FireShutterIntent: AppIntent {
    static let title: LocalizedStringResource = "Fire Shutter"
    static let description = IntentDescription("Takes a photo on your camera without opening Shutterlink.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    /// Shooting without unlocking the phone is the point.
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if SHUTTERLINK_CONTROLS
        return .result(dialog: "Open Shutterlink to take a photo.")   // the app's copy runs, not this one
        #else
        let message = await CameraModel.shared.fireFromControl()
        return .result(dialog: IntentDialog(stringLiteral: message))
        #endif
    }
}
#endif
