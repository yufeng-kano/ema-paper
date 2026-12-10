import Foundation
import Observation

/// One account's settings models (docs/ios-settings.md § Caches). A store is made for one
/// user id and dropped with it, so an answer that arrives for another account lands in a
/// store no view shows.
@MainActor
@Observable
final class SettingsStore {
    let userID: Int?
    let usage: UsageModel
    let agents: AgentSettingsModel
    let memories: MemoriesModel
    let extensions: ExtensionsModel
    let keys: APIKeysModel
    let preferences: PreferencesModel

    init(api: APIClient, caches: AccountCaches, userID: Int?) {
        self.userID = userID
        let settingsAPI = SettingsAPI(api: api)
        let cache = SettingsCache(caches: caches, userID: userID)
        usage = UsageModel(api: settingsAPI, cache: cache)
        agents = AgentSettingsModel(api: settingsAPI, cache: cache)
        memories = MemoriesModel(api: settingsAPI, cache: cache)
        extensions = ExtensionsModel(api: settingsAPI, cache: cache)
        keys = APIKeysModel(api: settingsAPI)
        preferences = PreferencesModel(api: settingsAPI)
    }
}

/// The settings' files in the account's cache folder, each kept as the API sent it. With
/// no user id nothing is read or kept. A cache is only shown; it decides nothing.
struct SettingsCache: Sendable {
    let caches: AccountCaches
    let userID: Int?

    static let billing = "settings/billing.json"
    static let sandbox = "settings/sandbox.json"
    static let agents = "settings/agents.json"
    static let chatModels = "settings/chat-models.json"
    static let memories = "settings/memories.json"
    static let skills = "settings/skills.json"
    static let subagents = "settings/subagents.json"

    func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let userID, let data = caches.read(name, userID: userID) else { return nil }
        return try? APIClient.decoder.decode(type, from: data)
    }

    func write(_ data: Data, _ name: String) {
        if let userID {
            caches.write(data, name, userID: userID)
        }
    }
}

/// What a settings model shows for a refusal or a failed read: the app's own words where
/// it has some (`APIError.errorDescription`), else the server's.
func settingsMessage(_ error: Error) -> String? {
    if error is CancellationError || (error as? URLError)?.code == .cancelled {
        return nil
    }
    return error.localizedDescription
}

/// A text's length as the server counts it: the trimmed text's code points.
func settingsLength(_ text: String) -> Int {
    text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
}

/// A text as an optional JSON string: empty, once trimmed, is `null`.
func settingsNullable(_ text: String) -> JSONValue {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .null : .string(text)
}

/// The reader's two preferences on `GET /api/me` (docs/ios-settings.md § Preferences).
@MainActor
@Observable
final class PreferencesModel {
    private let api: SettingsAPI
    /// Nil until `GET /api/me` answered.
    private(set) var autoConvert: Bool?
    private(set) var defaultView: String?
    private(set) var isSaving = false
    var error: String?

    init(api: SettingsAPI) {
        self.api = api
    }

    /// Takes `GET /api/me`'s values, unless a save is out: its answer decides.
    func sync(from me: Me?) {
        guard let me, !isSaving else { return }
        autoConvert = me.autoConvert ?? false
        defaultView = me.defaultView
    }

    /// Shows the switch at once and saves it; a refusal puts it back. True once saved.
    @discardableResult
    func setAutoConvert(_ on: Bool) async -> Bool {
        let before = autoConvert
        autoConvert = on
        isSaving = true
        defer { isSaving = false }
        do {
            let answer = try await api.putAgentSettings("parse", ["auto_convert": .bool(on)])
            autoConvert = answer.autoConvert
            error = nil
            return true
        } catch {
            autoConvert = before
            self.error = settingsMessage(error)
            return false
        }
    }

    @discardableResult
    func setDefaultView(_ view: String) async -> Bool {
        let before = defaultView
        defaultView = view
        isSaving = true
        defer { isSaving = false }
        do {
            defaultView = try await api.putPreferences(defaultView: view).defaultView
            error = nil
            return true
        } catch {
            defaultView = before
            self.error = settingsMessage(error)
            return false
        }
    }
}
