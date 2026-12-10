import Foundation
import Observation

/// The reader's API keys (docs/ios-settings.md § API keys): listed and revoked. The app's
/// token cannot create one; only the signed-in web session does.
@MainActor
@Observable
final class APIKeysModel {
    private let api: SettingsAPI
    private(set) var keys: [APIKeySummary] = []
    private(set) var hasLoaded = false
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

    func revoke(_ id: Int) async {
        do {
            try await api.revokeKey(id)
            keys.removeAll { $0.id == id }
            error = nil
        } catch {
            self.error = settingsMessage(error)
        }
    }
}
