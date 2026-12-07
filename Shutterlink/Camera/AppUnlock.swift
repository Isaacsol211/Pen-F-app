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
/// - being an early user: anyone who first installed version 1.0 (builds 1–4), which had everything
///   free, keeps Shutterlink unlocked;
/// - testing in TestFlight while the App Store has no unlock product yet (before the in-app purchases
///   are set up in App Store Connect). Once the products exist, testers go through the real trial and
///   purchase in the sandbox.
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
    /// The App Store answered the products request (with or without products).
    private(set) var productsLoaded = false
    /// The purchases on this device have been read at least once since launch.
    private(set) var refreshed = false
    /// Where this copy came from: production, sandbox (TestFlight) or Xcode.
    private(set) var environment: AppStore.Environment?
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

    /// TestFlight before the unlock product exists in App Store Connect. Where the app came from and what
    /// the App Store last said are remembered, because the App Store can't be reached while the phone
    /// is on a camera's Wi-Fi; until it has said there is an unlock product, testers are unlocked.
    var testerUnlock: Bool {
        let source = environment ?? UserDefaults.standard.string(forKey: Self.environmentKey).map { AppStore.Environment(rawValue: $0) }
        guard source == .sandbox else { return false }
        if productsLoaded { return products[Self.unlockID] == nil }
        return UserDefaults.standard.object(forKey: Self.testerKey) as? Bool ?? true
    }
    private static let testerKey = "unlock.testerUnlock"
    private static let environmentKey = "unlock.environment"

    var isUnlocked: Bool {
        #if BETA
        // Public beta builds (archived with BETA, see the TestFlight upload script): everything is free.
        return true
        #endif
        #if DEBUG
        switch override {
        case "locked": return false
        case "trial", "store": break
        default: return true
        }
        #endif
        return state.isUnlocked || testerUnlock
    }

    /// For the ⋯ menu and the unlock screen.
    var statusText: String {
        #if BETA
        return "Everything unlocked for beta testers"
        #endif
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
            if testerUnlock { return "Unlocked for TestFlight testing" }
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
            productsLoaded = true
            if environment == .sandbox { UserDefaults.standard.set(products[Self.unlockID] == nil, forKey: Self.testerKey) }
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
        if let result = try? await AppTransaction.shared {
            // An unverified one still says where the app came from; early-user status needs a verified one.
            environment = result.unsafePayloadValue.environment
            UserDefaults.standard.set(environment?.rawValue, forKey: Self.environmentKey)
            if case .verified(let app) = result, !bought { earlyUser = Self.isEarlyUser(app) }
        }
        refreshed = true
    }

    /// Production installs only: in TestFlight and Xcode the original version is always "1.0" or the
    /// current build, which says nothing about when someone first installed the app.
    static func isEarlyUser(_ app: AppTransaction) -> Bool {
        guard app.environment == .production else { return false }
        #if targetEnvironment(macCatalyst)
        return app.originalAppVersion.compare(firstPaidVersion, options: .numeric) == .orderedAscending
        #else
        return (Int(app.originalAppVersion) ?? .max) <= lastFreeBuild
        #endif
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
