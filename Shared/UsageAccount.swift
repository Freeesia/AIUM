import Foundation

/// Identifies one signed-in account of a provider on this device.
///
/// The slot names the Keychain item that holds the account's credentials and
/// tags the account's cached usage, so both stay together even when the
/// provider does not report an account ID.
struct AccountKey: Hashable, Identifiable, Sendable {
    /// Slot of the account that was signed in before AIUM supported several
    /// accounts per provider. Its Keychain item and cached usage keep their
    /// original names, so no migration is needed.
    static let legacySlot = "default"

    let provider: Provider
    let slot: String

    init(provider: Provider, slot: String = AccountKey.legacySlot) {
        self.provider = provider
        self.slot = slot
    }

    init?(id: String) {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let provider = Provider(rawValue: parts[0]) else { return nil }
        self.init(provider: provider, slot: parts[1])
    }

    var id: String { "\(provider.rawValue):\(slot)" }
    var isLegacy: Bool { slot == Self.legacySlot }
}

enum AccountNames {
    /// Returns a distinct label for each account of one provider. Unnamed
    /// accounts are numbered by position, repeated names by occurrence.
    static func resolve(_ accounts: [(key: AccountKey, name: String?)]) -> [AccountKey: String] {
        var occurrences: [String: Int] = [:]
        var result: [AccountKey: String] = [:]
        for (index, account) in accounts.enumerated() {
            let trimmed = account.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = trimmed.isEmpty
                ? String.localizedStringWithFormat(String(localized: "Account %lld"), Int64(index + 1))
                : trimmed
            let count = (occurrences[name] ?? 0) + 1
            occurrences[name] = count
            result[account.key] = count == 1 ? name : "\(name) (\(count))"
        }
        return result
    }
}

extension UsageSnapshot {
    var accountKey: AccountKey {
        AccountKey(provider: provider, slot: accountSlot ?? AccountKey.legacySlot)
    }
}

extension Sequence where Element == UsageSnapshot {
    /// Accounts of a provider that have cached usage, in stored order.
    func accounts(for provider: Provider) -> [AccountKey] {
        var seen = Set<AccountKey>()
        return map(\.accountKey).filter { $0.provider == provider && seen.insert($0).inserted }
    }

    func displayName(for account: AccountKey) -> String? {
        lazy.filter { $0.accountKey == account }.compactMap(\.displayName).first
    }

    func accountNames(for provider: Provider) -> [AccountKey: String] {
        AccountNames.resolve(accounts(for: provider).map { ($0, displayName(for: $0)) })
    }
}
