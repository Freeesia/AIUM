import Foundation

/// Stores credentials by item name. Each provider account has its own item.
struct CredentialStorage: Sendable {
    /// Identifies the underlying storage, see `ClaudeCodeTokenPersistence.id`.
    let id: String
    /// Names of all stored items, oldest first.
    let itemNames: @Sendable () throws -> [String]
    let loadItem: @Sendable (String) throws -> String?
    let saveItem: @Sendable (_ value: String, _ name: String) throws -> Void
    let deleteItem: @Sendable (String) throws -> Void

    static let keychain = keychain(service: "com.studiofreesia.aium")

    static func keychain(service: String) -> CredentialStorage {
        CredentialStorage(
            id: "keychain:\(service)",
            itemNames: { try KeychainHelper.accounts(service: service) },
            loadItem: { try KeychainHelper.load(service: service, account: $0) },
            saveItem: { try KeychainHelper.save($0, service: service, account: $1) },
            deleteItem: { try KeychainHelper.delete(service: service, account: $0) }
        )
    }

    /// Holds credentials until a sign-in has finished and the account they
    /// belong to is known. Also used by tests.
    static func inMemory() -> CredentialStorage {
        let items = InMemoryItems()
        return CredentialStorage(
            id: "memory:\(UUID().uuidString)",
            itemNames: { items.names },
            loadItem: { items.value(for: $0) },
            saveItem: { items.set($0, for: $1) },
            deleteItem: { items.set(nil, for: $0) }
        )
    }

    func load<T: Decodable>(_ type: T.Type, name: String) throws -> T? {
        guard let value = try loadItem(name) else { return nil }
        return try JSONDecoder().decode(type, from: Data(value.utf8))
    }

    func save<T: Encodable>(_ value: T, name: String) throws {
        try saveItem(String(decoding: JSONEncoder().encode(value), as: UTF8.self), name)
    }
}

private final class InMemoryItems: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(name: String, value: String)] = []

    var names: [String] {
        lock.withLock { items.map(\.name) }
    }

    func value(for name: String) -> String? {
        lock.withLock { items.first { $0.name == name }?.value }
    }

    func set(_ value: String?, for name: String) {
        lock.withLock {
            let index = items.firstIndex { $0.name == name }
            switch (index, value) {
            case (let index?, let value?): items[index].value = value
            case (let index?, nil): items.remove(at: index)
            case (nil, let value?): items.append((name, value))
            case (nil, nil): break
            }
        }
    }
}

extension AccountKey {
    var credentialItemName: String {
        isLegacy ? provider.credentialItemName : "\(provider.credentialItemName).\(slot)"
    }

    init?(provider: Provider, credentialItemName name: String) {
        let base = provider.credentialItemName
        if name == base {
            self.init(provider: provider)
        } else if name.hasPrefix(base + "."), name.count > base.count + 1 {
            self.init(provider: provider, slot: String(name.dropFirst(base.count + 1)))
        } else {
            return nil
        }
    }
}

private extension Provider {
    var credentialItemName: String {
        switch self {
        case .githubCopilot: GitHubOAuthConfig.keychainAccount
        case .codex: CodexOAuthConfig.keychainAccount
        case .claudeCode: ClaudeCodeOAuthConfig.keychainAccount
        }
    }
}
