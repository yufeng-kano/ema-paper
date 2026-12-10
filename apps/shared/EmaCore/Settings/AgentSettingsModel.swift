import Foundation
import Observation

/// The Agent section's registry, the chat models, the saves of the agents' settings, the
/// memory file and what the chat agent receives (docs/ios-settings.md § Agent).
@MainActor
@Observable
final class AgentSettingsModel {
    private let api: SettingsAPI
    private let cache: SettingsCache
    private(set) var agents: [AgentEntry] = []
    private(set) var models: [ChatModels.Model] = []
    private(set) var defaultModel: String?
    private(set) var isLoading = false
    /// The registry could not be read and none was kept.
    private(set) var loadFailed = false
    /// The chat models could not be read: the picker shows the saved model alone.
    var modelsError: String?
    var error: String?
    /// Counts each agent's changes: an answer to an earlier one neither puts the settings
    /// back nor overwrites a later change.
    private var changes: [String: Int] = [:]

    private(set) var memoryFile: MemoryFile?
    var memoryFileError: String?
    private(set) var context: AgentContext?
    var contextError: String?

    /// The effort levels `PUT …/settings` takes, in the order the pickers list them.
    nonisolated static let effortLevels = ["low", "medium", "high", "xhigh", "max"]
    /// The languages the web offers for answers and translations (`agents.languages.*`).
    nonisolated static let languages = ["zh-TW", "zh-CN", "en", "ja", "ko", "fr", "de", "es"]

    init(api: SettingsAPI, cache: SettingsCache) {
        self.api = api
        self.cache = cache
        agents = cache.read(AgentsAnswer.self, SettingsCache.agents)?.agents ?? []
        if let cached = cache.read(ChatModels.self, SettingsCache.chatModels) {
            models = cached.data
            defaultModel = cached.default
        }
    }

    func agent(_ name: String) -> AgentEntry? {
        agents.first { $0.name == name }
    }

    /// The agents that are tabs: every one but `check`, whose settings are Parse's.
    var tabs: [AgentEntry] {
        agents.filter { $0.name != "check" }
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        async let registry: Void = loadAgents()
        async let catalog: Void = loadModels()
        _ = await (registry, catalog)
    }

    private func loadAgents() async {
        let seen = changes
        do {
            let (answer, data) = try await api.agents()
            cache.write(data, SettingsCache.agents)
            // A change saved while this read was out keeps what the reader picked.
            agents = answer.agents.map { fresh in
                if seen[fresh.name] != changes[fresh.name], let shown = agent(fresh.name) {
                    return shown
                }
                return fresh
            }
            loadFailed = false
            error = nil
        } catch {
            loadFailed = agents.isEmpty
            self.error = settingsMessage(error)
        }
    }

    private func loadModels() async {
        do {
            let (answer, data) = try await api.chatModels()
            models = answer.data
            defaultModel = answer.default
            cache.write(data, SettingsCache.chatModels)
            modelsError = nil
        } catch {
            modelsError = settingsMessage(error)
        }
    }

    // MARK: Saving

    /// Shows `apply` at once and saves `fields` of `agent`. A refusal puts the settings
    /// back, unless a later change of the same agent was made meanwhile. True once saved.
    @discardableResult
    func save(_ agentName: String, _ fields: [String: JSONValue], apply: (inout AgentSettings) -> Void) async -> Bool {
        guard let index = agents.firstIndex(where: { $0.name == agentName }) else { return false }
        let before = agents[index].settings
        apply(&agents[index].settings)
        let change = (changes[agentName] ?? 0) + 1
        changes[agentName] = change
        do {
            let stored = try await api.putAgentSettings(agentName, fields)
            if changes[agentName] == change, let index = agents.firstIndex(where: { $0.name == agentName }) {
                agents[index].settings = stored
            }
            error = nil
            return true
        } catch {
            if changes[agentName] == change, let index = agents.firstIndex(where: { $0.name == agentName }) {
                agents[index].settings = before
            }
            self.error = settingsMessage(error)
            return false
        }
    }

    func setBool(_ agentName: String, _ field: String, _ value: Bool, _ keyPath: WritableKeyPath<AgentSettings, Bool>) async {
        await save(agentName, [field: .bool(value)]) { $0[keyPath: keyPath] = value }
    }

    func setEffort(_ agentName: String, _ level: String) async {
        await save(agentName, ["effort": .string(level)]) { $0.effort = level }
    }

    func setModel(_ model: String) async {
        await save("chat", ["model": .string(model)]) { $0.model = model }
    }

    /// Writes `prompt`, `null` when the text is the agent's default or empty, so a later
    /// default reaches it (docs/agents.md § Per-agent settings).
    @discardableResult
    func savePrompt(_ agentName: String, _ text: String) async -> Bool {
        let isDefault = text.trimmingCharacters(in: .whitespacesAndNewlines) == agent(agentName)?.defaultPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: JSONValue = isDefault ? .null : settingsNullable(text)
        return await save(agentName, ["prompt": value]) { $0.prompt = value.string }
    }

    /// The instructions' Save: the two languages always (for the chat agent), and the
    /// instructions only when their text changed, in one `PUT`. Empty text is `null`.
    @discardableResult
    func saveInstructions(_ agentName: String, text: String, answerLanguage: String?, translateLanguage: String?) async -> Bool {
        guard let saved = agent(agentName)?.settings else { return false }
        var fields: [String: JSONValue] = [:]
        if agentName == "chat" {
            fields["answer_language"] = answerLanguage.map { JSONValue.string($0) } ?? .null
            fields["translate_language"] = translateLanguage.map { JSONValue.string($0) } ?? .null
        }
        let textChanged = text != (saved.instructions ?? "")
        if textChanged {
            fields["instructions"] = settingsNullable(text)
        }
        guard !fields.isEmpty else { return true }
        return await save(agentName, fields) { settings in
            if agentName == "chat" {
                settings.answerLanguage = answerLanguage
                settings.translateLanguage = translateLanguage
            }
            if textChanged {
                settings.instructions = settingsNullable(text).string
            }
        }
    }

    // MARK: The chat model

    /// The model the picker ticks: the saved one, else the catalog's default, else its
    /// first. A saved model the catalog no longer carries is still the current one.
    var currentModel: String? {
        agent("chat")?.settings.model ?? defaultModel ?? models.first?.id
    }

    /// The picker's rows: the catalog, and the saved model first when it is not in it.
    var modelChoices: [ChatModels.Model] {
        guard let current = currentModel, !models.contains(where: { $0.id == current }) else { return models }
        return [ChatModels.Model(id: current, name: nil, efforts: nil)] + models
    }

    // MARK: The memory file

    func loadMemoryFile() async {
        do {
            memoryFile = try await api.memoryFile()
            memoryFileError = nil
        } catch {
            memoryFileError = settingsMessage(error)
        }
    }

    /// A 409 is a turn that may be writing the file: the app's own words say so.
    @discardableResult
    func saveMemoryFile(_ text: String) async -> Bool {
        do {
            let stored = try await api.putMemoryFile(text)
            memoryFile = MemoryFile(text: stored, maxChars: memoryFile?.maxChars ?? Int.max)
            memoryFileError = nil
            return true
        } catch let refusal as APIError where refusal.status == 409 {
            memoryFileError = String(localized: "settings.memory_file.busy", table: "Core")
            return false
        } catch {
            memoryFileError = settingsMessage(error)
            return false
        }
    }

    // MARK: What the agent receives

    func loadContext(locale: String) async {
        do {
            context = try await api.context(locale: locale)
            contextError = nil
        } catch {
            contextError = settingsMessage(error)
        }
    }
}
