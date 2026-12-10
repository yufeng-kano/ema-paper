import Foundation
import Observation

/// The reader's API keys (docs/ios-settings.md § API keys). A created key's plaintext is
/// held here alone, in memory, until the reader dismisses it: never cached, logged or
/// kept in the app's settings, and never read back from the server, which sends it once.
@MainActor
@Observable
final class APIKeysModel {
    private let api: SettingsAPI
    private(set) var keys: [APIKeySummary] = []
    private(set) var hasLoaded = false
    /// The key just created, with its plaintext; nil once dismissed.
    private(set) var revealed: CreatedAPIKey?
    private(set) var isCreating = false
    var error: String?

    init(api: SettingsAPI) {
        self.api = api
    }

    func load() async {
        do {
            keys = try await api.keys()
            hasLoaded = true
            error = nil
        } catch {
            self.error = settingsMessage(error)
        }
    }

    /// Creates a key and reveals its plaintext once. True once created.
    @discardableResult
    func create(name: String) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isCreating else { return false }
        isCreating = true
        defer { isCreating = false }
        do {
            revealed = try await api.createKey(name: name)
            error = nil
            await load()
            return true
        } catch {
            self.error = settingsMessage(error)
            return false
        }
    }

    /// Forgets the plaintext: it cannot be shown again.
    func dismissReveal() {
        revealed = nil
    }

    func revoke(_ id: Int) async {
        do {
            try await api.revokeKey(id)
            keys.removeAll { $0.id == id }
            if revealed?.id == id {
                revealed = nil
            }
            error = nil
        } catch {
            self.error = settingsMessage(error)
        }
    }
}
