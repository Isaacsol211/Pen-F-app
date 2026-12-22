import Foundation
import Security
#if !targetEnvironment(macCatalyst)
import NetworkExtension
#endif

/// A camera's own Wi-Fi network: what the camera shows under its QR code.
struct CameraNetwork: Equatable, Sendable {
    var ssid: String
    var password: String
}

// MARK: - Joining (iPhone and iPad)

/// Joins the camera's network from inside the app (NEHotspotConfiguration, the Hotspot Configuration
/// capability). iOS asks once per network ("Shutterlink wants to join…"). On a Mac the user joins it in
/// System Settings, so this isn't offered there.
enum CameraWiFi {
    static let canJoin = !Platform.isMac

    #if DEBUG
    /// Request log ▸ Reconnect tests can switch it, to compare the two on a real camera.
    static var joinOnce: Bool {
        get { UserDefaults.standard.bool(forKey: "debug.joinOnce") }
        set { UserDefaults.standard.set(newValue, forKey: "debug.joinOnce") }
    }
    #else
    static let joinOnce = false
    #endif

    /// The Wi-Fi network the phone is on and whether it has a password; nil when iOS won't say
    /// (it tells apps only about networks they joined themselves, or with location access).
    static func current() async -> (ssid: String, secure: Bool)? {
        #if targetEnvironment(macCatalyst)
        return nil
        #else
        guard let network = await NEHotspotNetwork.fetchCurrent() else { return nil }
        return (network.ssid, network.isSecure)
        #endif
    }

    /// Removes a network Shutterlink added from iOS's own list (Forget on a camera), so the phone
    /// stops joining it by itself. Only networks this app added can be removed; others are left alone.
    static func remove(ssid: String) {
        #if !targetEnvironment(macCatalyst)
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
        #endif
    }

    static func join(_ network: CameraNetwork) async throws {
        #if targetEnvironment(macCatalyst)
        throw CameraError("Join the camera's Wi-Fi in System Settings ▸ Wi-Fi.")
        #else
        let ssid = network.ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ssid.isEmpty else { throw CameraError("Type the camera's Wi-Fi name first.") }
        let configuration = network.password.isEmpty
            ? NEHotspotConfiguration(ssid: ssid)
            : NEHotspotConfiguration(ssid: ssid, passphrase: network.password, isWEP: false)
        // Kept (not join-once) so iOS treats it like a network joined in Settings: join-once networks
        // drop 15 s after the app leaves the screen, which would end a Watch-triggered shoot.
        configuration.joinOnce = joinOnce
        do {
            try await NEHotspotConfigurationManager.shared.apply(configuration)
            try await waitUntilOn(ssid, withPassword: !network.password.isEmpty)
        } catch let error as NSError where error.domain == NEHotspotConfigurationErrorDomain {
            switch NEHotspotConfigurationError(rawValue: error.code) {
            case .alreadyAssociated:
                return
            case .userDenied:
                throw CameraError("You chose not to join \(ssid). Tap the camera again and choose Join.")
            case .invalidWPAPassphrase:
                throw CameraError("That password isn't one Wi-Fi accepts (8–63 characters). Check it on the camera.")
            case .invalidSSID:
                throw CameraError("\"\(ssid)\" isn't a Wi-Fi name iOS accepts. Check it on the camera.")
            case .applicationIsNotInForeground:
                throw CameraError("Shutterlink can only join the camera's Wi-Fi while it's on screen.")
            default:
                let reason = error.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                let check = network.password.isEmpty ? "" : " Check the password matches the one the camera shows."
                throw CameraError("iOS couldn't join \(ssid) (\(reason)).\(check) Or join it in Settings ▸ Wi-Fi instead.")
            }
        }
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    /// `apply` can report success while iOS stays on the network it was on (seen with a PEN-F, home
    /// Wi-Fi on the same 192.168.0.x range). Waits until iOS says it's on the camera's network and has
    /// an address there, so the first request doesn't go to the home network.
    /// iOS doesn't report a wrong password to the app: the join just never happens. With a password
    /// given, that's the likeliest cause, so the message leads with it.
    private static func waitUntilOn(_ ssid: String, withPassword: Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        var lastSeen: String?
        var everAnswered = false
        while Date() < deadline {
            let current = await NEHotspotNetwork.fetchCurrent()
            if let current { everAnswered = true; lastSeen = current.ssid }
            if current?.ssid == ssid, NetworkInfo.wifiAddress() != nil {
                debugLog("wifi: on \(ssid) at \(NetworkInfo.wifiAddress() ?? "?")")
                // A moment for the camera to see the new client before the first request.
                try? await Task.sleep(for: .seconds(1))
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        debugLog("wifi: still not on \(ssid) after 20 s (current: \(lastSeen ?? "unknown"))")
        guard everAnswered else { return }   // iOS wouldn't say which network it's on: try anyway.
        if withPassword {
            throw CameraError("iOS couldn't join \(ssid). The password may be wrong: check it against the one the camera shows (it can change after a firmware update or a Wi-Fi reset on the camera) and that the camera's Wi-Fi is still on, then try again.")
        }
        // Newer LUMIX firmware (S9 1.3+, GH5 II 1.4+) always sets a password, so an empty one can't join.
        let typePassword = " If the camera shows a password, type it in too."
        if let lastSeen {
            throw CameraError("iOS stayed on \(lastSeen) instead of joining \(ssid). Check the camera's Wi-Fi is still on, then try again, or join it in Settings ▸ Wi-Fi.\(typePassword)")
        }
        throw CameraError("iOS didn't join \(ssid). Check the camera's Wi-Fi is still on, then try again, or join it in Settings ▸ Wi-Fi.\(typePassword)")
    }
    #endif
}

// MARK: - The QR code on the camera's screen

/// Reads a camera's Wi-Fi QR code. Cameras show the network name and password both as text and as a
/// QR code, but most brands don't document the code's contents, so this reads the formats that are
/// known and otherwise leaves the user to type what the camera shows under the code.
enum WiFiQRCode {
    /// The brand a code's format gives away (Olympus' OIS codes, Sony's W01 codes).
    static func brand(for text: String) -> CameraBrand? {
        let upper = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper.hasPrefix("OIS") { return .olympus }
        if upper.hasPrefix("W01:") { return .sony }
        return nil
    }

    static func parse(_ text: String) -> CameraNetwork? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The common Wi-Fi QR format: WIFI:S:<name>;T:WPA;P:<password>;;
        if trimmed.uppercased().hasPrefix("WIFI:") {
            let fields = fields(in: String(trimmed.dropFirst(5)))
            guard let ssid = fields["S"], !ssid.isEmpty else { return nil }
            return CameraNetwork(ssid: ssid, password: fields["P"] ?? "")
        }
        // Olympus / OM System: OIS1,<name>,<password> (PEN-F), and on bodies with Bluetooth an OIS3 code
        // with short version fields and the Bluetooth name and passcode around them. Every field is
        // scrambled (see `olympusDecode`). The layout isn't the same on every body (an E-PL10's code put a
        // "3" where the name was expected), so the code is read by shape: one- and two-character fields are
        // versions, the name is the field that reads <model>-P-<serial> (else the first long field), and
        // the password is the long field after it.
        if trimmed.uppercased().hasPrefix("OIS") {
            let long = trimmed.split(separator: ",", omittingEmptySubsequences: false).dropFirst()
                .map { olympusDecode(String($0)).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count > 2 }
            guard let name = long.firstIndex(where: { $0.contains("-P-") }) ?? (long.isEmpty ? nil : 0),
                  name + 1 < long.count else { return nil }
            return CameraNetwork(ssid: long[name], password: long[name + 1])
        }
        // Sony bodies: W01:S:<name>;P:<password>;C:<model>;M:<MAC>; with the name given without its
        // DIRECT- prefix. Not yet checked on a real Sony camera; the fields stay editable.
        if trimmed.uppercased().hasPrefix("W01:") {
            let fields = fields(in: String(trimmed.dropFirst(4)))
            guard var ssid = fields["S"], !ssid.isEmpty, let password = fields["P"] else { return nil }
            if !ssid.uppercased().hasPrefix("DIRECT-") { ssid = "DIRECT-" + ssid }
            return CameraNetwork(ssid: ssid, password: password)
        }
        return nil
    }

    /// A code's layout without its contents, for the request log and problem reports (the code holds the
    /// camera's Wi-Fi password): "OIS3,3,1,<17>,<8>,<12>,<6>" gives each field's length and shows only the
    /// type and one- or two-digit fields (versions); other codes give their type and length.
    static func shape(of text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.uppercased().hasPrefix("OIS") else {
            return "\(trimmed.prefix { $0 != ":" && $0 != "," }.prefix(12)) code, \(trimmed.count) characters"
        }
        let fields = trimmed.split(separator: ",", omittingEmptySubsequences: false).enumerated().map { index, field in
            if index == 0 { return field.count <= 4 ? String(field) : "\(field.prefix(4))<\(field.count - 4)>" }
            return field.count <= 2 && field.allSatisfy(\.isNumber) ? String(field) : "<\(field.count)>"
        }
        return fields.joined(separator: ",") + " code"
    }

    /// Olympus scrambles the name and password by mirroring each character in this alphabet (first ↔
    /// last, second ↔ second-to-last…). Worked out from a real PEN-F's code against the name and password
    /// it shows (PEN-F-P-BHNA17694 → GRI1Q1G1UOIV-YZW%, 50703650 → $/Y/*Z$/). Only the `+` (the slot
    /// paired with "2") hasn't been seen yet; characters outside the alphabet are kept as they are.
    private static let olympusAlphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ$%*+-/")

    static func olympusDecode(_ text: String) -> String {
        let last = olympusAlphabet.count - 1
        return String(text.map { character in
            guard let index = olympusAlphabet.firstIndex(of: character) else { return character }
            return olympusAlphabet[last - index]
        })
    }

    /// `K:value;K:value;` with `\` escaping `;`, `:`, `,`, `"` and `\`.
    private static func fields(in text: String) -> [String: String] {
        var result: [String: String] = [:]
        var key = "", value = "", readingKey = true, escaped = false
        func finish() {
            if !key.isEmpty, result[key] == nil { result[key] = value }
            key = ""; value = ""; readingKey = true
        }
        for character in text {
            if escaped {
                if readingKey { key.append(character) } else { value.append(character) }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == ";" {
                finish()
            } else if character == ":" && readingKey {
                readingKey = false
            } else if readingKey {
                key.append(character)
            } else {
                value.append(character)
            }
        }
        finish()
        return result
    }
}

// MARK: - Saved passwords

/// Camera Wi-Fi passwords, in the Keychain on this device, keyed by network name.
enum CameraWiFiPasswords {
    /// The Keychain item for `ssid`, plus `extra` attributes.
    private static func item(_ ssid: String, _ extra: [String: Any] = [:]) -> CFDictionary {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "com.apexcommerce.shutterlink.camera-wifi",
                                   kSecAttrAccount as String: ssid]
        return base.merging(extra) { $1 } as CFDictionary
    }

    static func save(_ password: String, for ssid: String) {
        delete(for: ssid)
        let status = SecItemAdd(item(ssid, [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                            kSecValueData as String: Data(password.utf8)]), nil)
        if status != errSecSuccess { debugLog("keychain: couldn't save the password for \(ssid) (\(status))") }
    }

    static func password(for ssid: String) -> String? {
        var result: CFTypeRef?
        guard SecItemCopyMatching(item(ssid, [kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]),
                                  &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func delete(for ssid: String) { SecItemDelete(item(ssid)) }
}

// MARK: - Joining, then connecting

extension CameraModel {
    /// Joins `network`, showing progress like a connection does. Returns false (with `lastError` set)
    /// when iOS couldn't join it.
    func join(_ network: CameraNetwork) async -> Bool {
        guard CameraWiFi.canJoin, phase == .disconnected else { return true }
        phase = .connecting
        lastError = nil
        status = "Joining \(network.ssid)…"
        debugLog("wifi: joining \(network.ssid)")
        defer {
            phase = .disconnected
            status = nil
        }
        do {
            try await CameraWiFi.join(network)
            joinedNetwork = network
            return true
        } catch {
            debugLog("wifi: \(error.localizedDescription)")
            lastError = error.localizedDescription
            return false
        }
    }

    /// The Add a camera sheet's Connect: joins the typed or scanned network first when there is one.
    func joinAndConnect() async {
        guard await mayConnect() else { return }
        let network = CameraNetwork(ssid: wifiSSID.trimmingCharacters(in: .whitespacesAndNewlines),
                                    password: wifiPassword)
        guard CameraWiFi.canJoin, !network.ssid.isEmpty else {
            await connect()
            return
        }
        guard await join(network) else { return }
        await connect(waitingUntil: Date().addingTimeInterval(30))
    }

    /// The network saved with this camera, if Shutterlink joined it before.
    func savedNetwork(for saved: SavedCamera) -> CameraNetwork? {
        guard CameraWiFi.canJoin, let ssid = saved.ssid, !ssid.isEmpty else { return nil }
        return CameraNetwork(ssid: ssid, password: CameraWiFiPasswords.password(for: ssid) ?? "")
    }

    /// Fills Add a camera from a scanned QR code. Returns false when the code isn't one Shutterlink reads.
    func applyScannedCode(_ text: String) -> Bool {
        // The request log shows the code's layout (so a brand's format can be added from a real camera),
        // never the code itself: it holds the camera's Wi-Fi password, and the log can be copied.
        let network = WiFiQRCode.parse(text)
        appendLog(LogEntry(date: Date(), method: "QR", path: "\(WiFiQRCode.shape(of: text)) (contents hidden)",
                           status: network == nil ? nil : 200, millis: 0,
                           summary: network.map { "Wi-Fi \($0.ssid)" } ?? "not a code Shutterlink reads yet"))
        guard let network else { return false }
        wifiSSID = network.ssid
        wifiPassword = network.password
        if let brand = WiFiQRCode.brand(for: text) { setBrand(brand) }
        return true
    }

    /// Scan to connect: reads the code, joins the camera's Wi-Fi and connects, all in one go. Codes
    /// that don't say the brand use automatic detection. Returns false when the code isn't readable.
    func connectFromScannedCode(_ text: String) -> Bool {
        guard phase == .disconnected else { return false }
        if WiFiQRCode.brand(for: text) == nil { setBrand(nil) }
        guard applyScannedCode(text) else { return false }
        Task { await joinAndConnect() }
        return true
    }
}
