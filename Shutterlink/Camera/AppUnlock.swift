import Foundation
import StoreKit

/// Shutterlink is a free download with a 30-day free trial; after that, one purchase unlocks it for
/// good. Connecting to a camera needs the trial or the unlock (`CameraModel.mayConnect`), and the
/// Apple Watch remote follows the iPhone (WatchBridge asks this).
///
/// Unlocked by any of:
/// - the lifetime unlock (non-consumable, shared across iPhone, iPad and Mac by universal purchase);
/// - the 30-day trial: a free non-consumable, the App Review guideline 3.1.1 way to try an app sold by
///   a one-time purchase. It runs from its purchase date and ends by itself, without a charge;
/// - being an early user: anyone whose App Store-signed record says they first installed version 1.0
///   (builds 1–4), which had everything free, keeps Shutterlink unlocked. Production installs only.
///
/// Nothing else unlocks a Release build: TestFlight, public beta (BETA) and App Review copies all run
/// in the App Store sandbox and go through the same trial and purchase, so the reviewer sees and can
/// complete both, and testers hit the same block after 30 days. Nothing saved on the device (defaults,
/// launch arguments) is read in a Release build; only DEBUG has an override.
@MainActor
@Observable
final class AppUnlock {
    static let shared = AppUnlock()

    static let unlockID = "com.apexcommerce.shutterlink.unlock"
    static let trialID = "com.apexcommerce.shutterlink.trial30"
    static var trialDays: Int { UnlockState.trialDays }
    /// iOS reports the original install as its build number (CFBundleVersion). 1.0 shipped as builds 1–4.
    static let lastFreeBuild = 4
    /// The Mac reports the original install as its version. The Mac app first ships in 1.1.
    static let firstPaidVersion = "1.1"

    private(set) var purchased = false
    private(set) var trialStarted: Date?
    private(set) var earlyUser = false
    private(set) var products: [String: Product] = [:]
    /// The purchases on this device have been read at least once since launch.
    private(set) var refreshed = false
    private(set) var busy = false
    var message: String?

    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var firstRefresh: Task<Void, Never>?
    #if DEBUG
    /// Builds from Xcode or the Mac are unlocked. `-unlock locked|trial` pins a state to try the
    /// unlock screen; `-unlock store` uses the App Store logic (e.g. with Shutterlink.storekit).
    @ObservationIgnored private let override = UserDefaults.standard.string(forKey: "unlock")
    #endif

    var state: UnlockState {
        UnlockState.evaluate(unlocked: purchased || earlyUser, trialStart: trialStarted, now: Date())
    }
    var trialEnds: Date? { trialStarted.map(UnlockState.trialEnd) }
    var inTrial: Bool { if case .trial = state { true } else { false } }
    var trialUsed: Bool { trialStarted != nil }

    var isUnlocked: Bool {
        #if DEBUG
        switch override {
        case "locked": return false
        case "trial", "store": break
        default: return true
        }
        #endif
        return state.isUnlocked
    }

    /// For the ⋯ menu and the unlock screen.
    var statusText: String {
        #if DEBUG
        switch override {
        case "locked", "store", "trial": break
        default: return "Unlocked (developer build)"
        }
        #endif
        if earlyUser && !purchased { return "Unlocked: thanks for being an early user" }
        switch state {
        case .unlocked: return "Unlocked"
        case .trial(let days, _):
            return days == 1 ? "Free trial: last day" : "Free trial: \(days) days left"
        case .trialEnded, .notStarted:
            return trialUsed ? "Free trial ended" : "Free for \(Self.trialDays) days"
        }
    }

    var priceText: String? { products[Self.unlockID]?.displayPrice }

    /// Starts listening for purchases (including ones finished on another device) and reads the
    /// current state. Called once at launch.
    func start() {
        guard updates == nil else { return }
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
                await self?.refresh()
            }
        }
        firstRefresh = Task { await refresh() }
        Task { await loadProducts() }
    }

    /// Waits for the purchases to be read once after launch, so a camera tapped straight away isn't
    /// turned away before they're known. StoreKit keeps them on the device, so this works offline
    /// (on the camera's Wi-Fi) too.
    func ready() async {
        if refreshed { return }
        if firstRefresh == nil { start() }
        await firstRefresh?.value
    }

    func loadProducts() async {
        do {
            let list = try await Product.products(for: [Self.unlockID, Self.trialID])
            products = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
            if list.isEmpty { debugLog("unlock: the App Store returned no products") }
        } catch {
            debugLog("unlock: products: \(error.localizedDescription)")
        }
    }

    func refresh() async {
        var bought = false
        var trial: Date?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result, transaction.revocationDate == nil else { continue }
            switch transaction.productID {
            case Self.unlockID: bought = true
            // The trial runs from the first time it was taken on this Apple Account.
            case Self.trialID: trial = transaction.originalPurchaseDate
            default: break
            }
        }
        purchased = bought
        trialStarted = trial
        #if DEBUG
        if override == "trial" { trialStarted = Date().addingTimeInterval(-6 * 86_400) }
        #endif
        // Early-user status needs an App Store-signed (verified) record.
        if !bought, case .verified(let app)? = try? await AppTransaction.shared { earlyUser = Self.isEarlyUser(app) }
        refreshed = true
    }

    static func isEarlyUser(_ app: AppTransaction) -> Bool {
        UnlockState.isEarlyUser(production: app.environment == .production, originalAppVersion: app.originalAppVersion,
                                isMac: Platform.isMac, lastFreeBuild: lastFreeBuild, firstPaidMacVersion: firstPaidVersion)
    }

    func buy() async { await purchase(Self.unlockID) }
    func startTrial() async { await purchase(Self.trialID) }

    /// "Restore purchase": asks the App Store for this Apple Account's purchases.
    func restore() async {
        busy = true
        defer { busy = false }
        message = nil
        do {
            try await AppStore.sync()
            await refresh()
            message = switch state {
            case .unlocked: "Shutterlink is unlocked."
            case .trial: "Your free trial is restored. Shutterlink hasn't been bought on this Apple Account."
            case .trialEnded, .notStarted: "No Shutterlink purchase found for this Apple Account."
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func purchase(_ id: String) async {
        guard let product = products[id] else {
            message = "The App Store isn't answering. Check the internet connection and try again."
            await loadProducts()
            return
        }
        busy = true
        defer { busy = false }
        message = nil
        do {
            switch try await product.purchase() {
            case .success(let result):
                guard case .verified(let transaction) = result else {
                    message = "The App Store couldn't confirm the purchase."
                    return
                }
                await transaction.finish()
                await refresh()
            case .pending:
                message = "Waiting for approval (Ask to Buy). Shutterlink unlocks once it's approved."
            default: break   // the user cancelled
            }
        } catch {
            message = error.localizedDescription
        }
    }
}
