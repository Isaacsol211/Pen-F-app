import Foundation

/// Where someone stands with Shutterlink: the app is a free download with a 30-day free trial, then
/// one purchase unlocks it for good. Worked out from what the App Store says (see `AppUnlock`); kept
/// free of StoreKit so it can be tested on its own (scripts/test-unlock.sh).
enum UnlockState: Equatable {
    /// The lifetime unlock, or an early user who installed 1.0 when everything was free.
    case unlocked
    /// In the 30-day trial; `daysLeft` counts today, so the last day is 1.
    case trial(daysLeft: Int, ends: Date)
    case trialEnded
    /// Hasn't started the trial yet.
    case notStarted

    static let trialDays = 30

    /// The trial runs exactly 30 × 24 hours from when it was started (the trial purchase's date), so
    /// time zones and daylight saving don't move its end.
    static func trialEnd(from start: Date) -> Date {
        start.addingTimeInterval(TimeInterval(trialDays) * 86_400)
    }

    static func evaluate(unlocked: Bool, trialStart: Date?, now: Date) -> UnlockState {
        if unlocked { return .unlocked }
        guard let trialStart else { return .notStarted }
        let ends = trialEnd(from: trialStart)
        guard now < ends else { return .trialEnded }
        // A clock set back before the trial began doesn't add days: count from the start at most.
        let remaining = ends.timeIntervalSince(max(now, trialStart))
        return .trial(daysLeft: max(1, Int((remaining / 86_400).rounded(.up))), ends: ends)
    }

    /// Whether the App Store's record of the original install makes this an early user, who installed
    /// 1.0 when everything was free. Production only: in the sandbox (TestFlight, App Review, Xcode) the
    /// original version is always "1.0" or the current build, which says nothing about when someone
    /// first installed. iOS reports the original build number, the Mac the original version.
    static func isEarlyUser(production: Bool, originalAppVersion: String, isMac: Bool,
                            lastFreeBuild: Int, firstPaidMacVersion: String) -> Bool {
        guard production else { return false }
        if isMac { return originalAppVersion.compare(firstPaidMacVersion, options: .numeric) == .orderedAscending }
        return (Int(originalAppVersion) ?? .max) <= lastFreeBuild
    }

    var isUnlocked: Bool {
        switch self {
        case .unlocked, .trial: true
        case .trialEnded, .notStarted: false
        }
    }

    var trialUsed: Bool {
        switch self {
        case .trial, .trialEnded: true
        case .unlocked, .notStarted: false
        }
    }
}
