import UIKit

/// Keeps the app running until `operation` finishes, even if the app moves to
/// the background meanwhile. Use it for requests whose response must not be
/// lost to suspension once the server has acted on them.
enum BackgroundExecution {
    static func run<T>(
        named name: String,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        let assertion = await BackgroundAssertion(name: name)
        defer { Task { await assertion.end() } }
        return try await operation()
    }
}

@MainActor
private final class BackgroundAssertion {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
