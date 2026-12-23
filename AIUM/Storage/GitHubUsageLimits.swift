import Foundation

/// Manually entered monthly allowances of one GitHub account. The billing
/// report returns usage only, and accounts can be on different plans.
struct GitHubUsageLimits: @unchecked Sendable {
    enum Kind: String, CaseIterable {
        case aiCredits = "github_ai_credit_monthly_limit"
        case premiumRequests = "github_premium_request_monthly_limit"
    }

    let slot: String
    private let defaults: UserDefaults

    init(slot: String = AccountKey.legacySlot, defaults: UserDefaults = .standard) {
        self.slot = slot
        self.defaults = defaults
    }

    /// The monthly allowance, or 0 when none is set.
    func value(_ kind: Kind) -> Double {
        defaults.double(forKey: key(kind))
    }

    func set(_ value: Double, for kind: Kind) {
        defaults.set(value, forKey: key(kind))
    }

    /// Takes over limits entered before limits were stored per account.
    func inheritLegacyLimits() {
        for kind in Kind.allCases where defaults.object(forKey: key(kind)) == nil {
            guard let legacy = defaults.object(forKey: kind.rawValue) as? Double else { continue }
            set(legacy, for: kind)
        }
    }

    private func key(_ kind: Kind) -> String {
        slot == AccountKey.legacySlot ? kind.rawValue : "\(kind.rawValue).\(slot)"
    }
}
