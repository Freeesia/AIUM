import Foundation

/// Keeps an uncertain reset attempt associated with its account, including
/// after the sheet closes or the app restarts. Retrying must reuse its ID.
@MainActor
final class CodexResetRequestStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func requestID(for confirmation: CodexUsageResetConfirmation) -> UUID {
        let key = key(for: confirmation)
        if let saved = defaults.string(forKey: key), let id = UUID(uuidString: saved) {
            return id
        }
        let id = UUID()
        defaults.set(id.uuidString, forKey: key)
        return id
    }

    func clear(for confirmation: CodexUsageResetConfirmation) {
        defaults.removeObject(forKey: key(for: confirmation))
    }

    /// Members of one ChatGPT workspace share its account ID, so the local
    /// account is part of the key too.
    private func key(for confirmation: CodexUsageResetConfirmation) -> String {
        let key = "codex_pending_usage_reset.\(confirmation.accountId)"
        return confirmation.account.isLegacy ? key : "\(key).\(confirmation.account.slot)"
    }
}
