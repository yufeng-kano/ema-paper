import Foundation

// The settings' routes and payloads (docs/ios-settings.md § Code, docs/api.md § Account,
// § Agents, § Skills and subagents, § Memories, § Sandbox and billing). The app never
// calls a purchase route: checkout, the portal, redeem and the catalog are not here.

/// The settings' routes over the one `APIClient`. Every answer comes back with the bytes
/// it was read from, so a reader can keep them as they came (docs/ios.md § Caches).
struct SettingsAPI: Sendable {
    let api: APIClient

    // MARK: Plumbing

    /// The answer's body, with a JSON body sent when one is given. A `null` in `json` is
    /// sent as `null`: the API reads it as "restore the default" (docs/api.md).
    func body(_ method: String, _ path: String, json: [String: JSONValue]? = nil, query: [URLQueryItem] = []) async throws -> Data {
        var urlRequest = api.request(method, path, query: query)
        if let json {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = try JSONEncoder().encode(json)
        }
        return try await api.data(for: urlRequest).0
    }

    func decoded<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, json: [String: JSONValue]? = nil, query: [URLQueryItem] = []) async throws -> (T, Data) {
        let data = try await body(method, path, json: json, query: query)
        return (try APIClient.decoder.decode(type, from: data), data)
    }

    // MARK: Account

    func putPreferences(defaultView: String) async throws -> PreferencesAnswer {
        try await decoded(PreferencesAnswer.self, "PUT", "/api/me/preferences", json: ["default_view": .string(defaultView)]).0
    }

    // MARK: Agents

    func agents() async throws -> (AgentsAnswer, Data) {
        try await decoded(AgentsAnswer.self, "GET", "/api/agents")
    }

    /// A partial update: only the fields present change (docs/api.md § Agents).
    func putAgentSettings(_ agent: String, _ fields: [String: JSONValue]) async throws -> AgentSettings {
        try await decoded(AgentSettings.self, "PUT", "/api/agents/\(agent)/settings", json: fields).0
    }

    func chatModels() async throws -> (ChatModels, Data) {
        try await decoded(ChatModels.self, "GET", "/api/agents/chat/models")
    }

    func context(locale: String) async throws -> AgentContext {
        try await decoded(AgentContext.self, "GET", "/api/agents/chat/context", query: [URLQueryItem(name: "locale", value: locale)]).0
    }

    func memoryFile() async throws -> MemoryFile {
        try await decoded(MemoryFile.self, "GET", "/api/agents/chat/memory-file").0
    }

    func putMemoryFile(_ text: String) async throws -> String {
        struct Answer: Decodable { let text: String }
        return try await decoded(Answer.self, "PUT", "/api/agents/chat/memory-file", json: ["text": .string(text)]).0.text
    }

    // MARK: Memories

    func memories() async throws -> (MemoriesAnswer, Data) {
        try await decoded(MemoriesAnswer.self, "GET", "/api/memories")
    }

    func createMemory(_ fields: [String: JSONValue]) async throws -> MemoryItem {
        try await decoded(MemoryItem.self, "POST", "/api/memories", json: fields).0
    }

    func putMemory(_ id: Int, _ fields: [String: JSONValue]) async throws -> MemoryItem {
        try await decoded(MemoryItem.self, "PUT", "/api/memories/\(id)", json: fields).0
    }

    func deleteMemory(_ id: Int) async throws {
        _ = try await body("DELETE", "/api/memories/\(id)")
    }

    func deleteAllMemories() async throws {
        _ = try await body("DELETE", "/api/memories")
    }

    // MARK: Skills and subagents

    func skills() async throws -> (SkillsAnswer, Data) {
        try await decoded(SkillsAnswer.self, "GET", "/api/skills")
    }

    func subagents() async throws -> (SubagentsAnswer, Data) {
        try await decoded(SubagentsAnswer.self, "GET", "/api/subagents")
    }

    /// `kind` is `skills` or `subagents`: the two share one contract (docs/api.md).
    func createExtension(_ kind: String, _ fields: [String: JSONValue]) async throws {
        _ = try await body("POST", "/api/\(kind)", json: fields)
    }

    func putExtension(_ kind: String, name: String, _ fields: [String: JSONValue]) async throws {
        _ = try await body("PUT", "/api/\(kind)/\(Self.segment(name))", json: fields)
    }

    func deleteExtension(_ kind: String, name: String) async throws {
        _ = try await body("DELETE", "/api/\(kind)/\(Self.segment(name))")
    }

    /// A name as one path segment. A valid name needs no escaping; a stored one is escaped
    /// all the same rather than trusted.
    static func segment(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? name
    }

    // MARK: API keys

    func keys() async throws -> [APIKeySummary] {
        try await decoded(APIKeysAnswer.self, "GET", "/api/keys").0.keys
    }

    func createKey(name: String) async throws -> CreatedAPIKey {
        try await decoded(CreatedAPIKey.self, "POST", "/api/keys", json: ["name": .string(name)]).0
    }

    func revokeKey(_ id: Int) async throws {
        _ = try await body("DELETE", "/api/keys/\(id)")
    }

    // MARK: Sandbox and billing

    func billing() async throws -> (BillingAnswer, Data) {
        try await decoded(BillingAnswer.self, "GET", "/api/billing")
    }

    func sandbox() async throws -> (SandboxAnswer, Data) {
        try await decoded(SandboxAnswer.self, "GET", "/api/sandbox")
    }

    func stopSandbox() async throws {
        _ = try await body("POST", "/api/sandbox/stop")
    }

    func resetSandbox() async throws {
        _ = try await body("POST", "/api/sandbox/reset")
    }
}

// MARK: Payloads

struct PreferencesAnswer: Decodable, Sendable {
    let defaultView: String

    enum CodingKeys: String, CodingKey {
        case defaultView = "default_view"
    }
}

/// `GET /api/agents`.
struct AgentsAnswer: Decodable, Sendable {
    var agents: [AgentEntry]
}

struct AgentEntry: Decodable, Sendable, Identifiable, Equatable {
    struct BBox: Decodable, Sendable, Equatable {
        let family: String
        let format: String
    }

    let name: String
    let input: String
    let output: String
    let defaultPrompt: String
    let promptTokens: [String]
    let tools: [String]
    var settings: AgentSettings
    let bbox: BBox?

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, input, output, tools, settings, bbox
        case defaultPrompt = "default_prompt"
        case promptTokens = "prompt_tokens"
    }
}

/// One agent's settings, as `GET /api/agents` nests them and `PUT …/settings` answers them.
struct AgentSettings: Decodable, Sendable, Equatable {
    var model: String?
    var prompt: String?
    var effort: String?
    var instructions: String?
    var answerLanguage: String?
    var translateLanguage: String?
    var memoryAuto: Bool
    var memoryPaused: Bool
    var idleCompact: Bool
    /// A fact of the deployment on `parse`, not a setting.
    var fallbackModel: String?
    var autoFallback: Bool
    var autoCheck: Bool
    var autoConvert: Bool

    enum CodingKeys: String, CodingKey {
        case model, prompt, effort, instructions
        case answerLanguage = "answer_language"
        case translateLanguage = "translate_language"
        case memoryAuto = "memory_auto"
        case memoryPaused = "memory_paused"
        case idleCompact = "idle_compact"
        case fallbackModel = "fallback_model"
        case autoFallback = "auto_fallback"
        case autoCheck = "auto_check"
        case autoConvert = "auto_convert"
    }
}

/// `GET /api/agents/chat/context`: what a turn sends, part by part.
struct AgentContext: Decodable, Sendable {
    struct Part: Decodable, Sendable {
        let kind: String
        let text: String
        let chars: Int
        let own: Bool?
        let skills: Int?
        let count: Int?
        let paused: Bool?
    }

    struct Turn: Decodable, Sendable {
        let text: String
        let chars: Int
    }

    let parts: [Part]
    let turn: Turn
}

struct MemoryFile: Decodable, Sendable {
    let text: String
    let maxChars: Int

    enum CodingKeys: String, CodingKey {
        case text
        case maxChars = "max_chars"
    }
}

struct MemoriesAnswer: Decodable, Sendable {
    let memories: [MemoryItem]
}

struct MemoryItem: Decodable, Sendable, Identifiable, Equatable {
    let id: Int
    var kind: String
    var text: String
    var documentID: Int?
    let documentName: String?
    var pinned: Bool
    let conversationID: Int?
    let conversationTitle: String?
    let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, kind, text, pinned
        case documentID = "document_id"
        case documentName = "document_name"
        case conversationID = "conversation_id"
        case conversationTitle = "conversation_title"
        case updatedAt = "updated_at"
    }

    /// The memory kinds, in the order the list and the agent's block group them.
    static let kinds = ["term", "preference", "about", "document"]
}

struct SkillsAnswer: Decodable, Sendable {
    let skills: [Skill]
}

struct Skill: Decodable, Sendable, Identifiable, Equatable {
    struct Values: Decodable, Sendable, Equatable {
        let description: String
        let argumentHint: String
        let body: String
        let userInvocable: Bool
        let modelInvocable: Bool

        enum CodingKeys: String, CodingKey {
            case description, body
            case argumentHint = "argument_hint"
            case userInvocable = "user_invocable"
            case modelInvocable = "model_invocable"
        }
    }

    let name: String
    var description: String
    var argumentHint: String
    var body: String
    var userInvocable: Bool
    var modelInvocable: Bool
    let builtin: Bool
    let modified: Bool
    let `default`: Values?
    let documentOnly: Bool

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, description, body, builtin, modified, `default`
        case argumentHint = "argument_hint"
        case userInvocable = "user_invocable"
        case modelInvocable = "model_invocable"
        case documentOnly = "document_only"
    }
}

struct SubagentsAnswer: Decodable, Sendable {
    let subagents: [Subagent]
}

struct Subagent: Decodable, Sendable, Identifiable, Equatable {
    struct Values: Decodable, Sendable, Equatable {
        let description: String
        let model: String?
        let writes: Bool
        let tools: [String]
        let prompt: String
    }

    let name: String
    var description: String
    var model: String?
    var writes: Bool
    var tools: [String]
    var prompt: String
    let builtin: Bool
    let modified: Bool
    let `default`: Values?
    let documentOnly: Bool

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, description, model, writes, tools, prompt, builtin, modified, `default`
        case documentOnly = "document_only"
    }

    /// The tools a subagent may hold, in the API's order (docs/api.md § Skills and subagents).
    static let toolNames = ["view_page", "view_figure", "str_replace_based_edit_tool", "bash"]
}

struct APIKeysAnswer: Decodable, Sendable {
    let keys: [APIKeySummary]
}

struct APIKeySummary: Decodable, Sendable, Identifiable, Equatable {
    let id: Int
    let name: String
    let prefix: String
    let createdAt: Date
    let lastUsedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, name, prefix
        case createdAt = "created_at"
        case lastUsedAt = "last_used_at"
    }
}

/// `POST /api/keys`' answer: the only time the plaintext `key` is ever sent.
struct CreatedAPIKey: Decodable, Sendable, Identifiable, Equatable {
    let id: Int
    let name: String
    let prefix: String
    let key: String
}

/// `GET /api/billing`, of which the app reads the facts and none of what is on sale
/// (docs/ios-settings.md § Usage).
struct BillingAnswer: Decodable, Sendable, Equatable {
    struct Plan: Decodable, Sendable, Equatable {
        let id: String
        let name: String
        let credits: Double
        let storageBytes: Int64
        let sandbox: Bool
        let maxJobs: Int

        enum CodingKeys: String, CodingKey {
            case id, name, credits, sandbox
            case storageBytes = "storage_bytes"
            case maxJobs = "max_jobs"
        }

        var isFree: Bool { id == "free" }
    }

    struct Subscription: Decodable, Sendable, Equatable {
        let status: String
        let planID: String
        let periodEnd: Date?
        let cancelAtPeriodEnd: Bool

        enum CodingKeys: String, CodingKey {
            case status
            case planID = "plan_id"
            case periodEnd = "period_end"
            case cancelAtPeriodEnd = "cancel_at_period_end"
        }

        var isLive: Bool { status == "active" || status == "trialing" }
    }

    struct Period: Decodable, Sendable, Equatable {
        let start: Date?
        let end: Date?
        let granted: Double
        let spent: Double
        let remaining: Double
        /// `subscription`, `grant` or `free`.
        let source: String
    }

    struct Pack: Decodable, Sendable, Equatable, Identifiable {
        let id: String
        let credits: Double
        let spent: Double
        let remaining: Double
        /// `paid` or `refunded`.
        let status: String
        let active: Bool
        let purchasedAt: Date?
        let expiresAt: Date?

        enum CodingKeys: String, CodingKey {
            case id, credits, spent, remaining, status, active
            case purchasedAt = "purchased_at"
            case expiresAt = "expires_at"
        }
    }

    struct Packs: Decodable, Sendable, Equatable {
        let remaining: Double
        let expiresAt: Date?
        let items: [Pack]

        enum CodingKeys: String, CodingKey {
            case remaining, items
            case expiresAt = "expires_at"
        }
    }

    struct PlanGrant: Decodable, Sendable, Equatable {
        let planID: String
        let daysBanked: Int
        let periodEnd: Date?

        enum CodingKeys: String, CodingKey {
            case planID = "plan_id"
            case daysBanked = "days_banked"
            case periodEnd = "period_end"
        }
    }

    struct ChatRate: Decodable, Sendable, Equatable {
        let input: Double
        let cacheRead: Double
        let cacheWrite: Double
        let output: Double

        enum CodingKeys: String, CodingKey {
            case input, output
            case cacheRead = "cache_read"
            case cacheWrite = "cache_write"
        }
    }

    struct Rates: Decodable, Sendable, Equatable {
        let parsePerPage: Double
        let webSearchPerCall: Double?
        let chat: [String: ChatRate]

        enum CodingKeys: String, CodingKey {
            case chat
            case parsePerPage = "parse_per_page"
            case webSearchPerCall = "web_search_per_call"
        }
    }

    let plan: Plan
    let subscription: Subscription?
    let period: Period
    let packs: Packs
    let planGrant: PlanGrant?
    let creditsAvailable: Double
    let rates: Rates
    /// False when Pay could not be reached, nil with Pay unconfigured.
    let payReachable: Bool?

    enum CodingKeys: String, CodingKey {
        case plan, subscription, period, packs, rates
        case planGrant = "plan_grant"
        case creditsAvailable = "credits_available"
        case payReachable = "pay_reachable"
    }
}

/// `GET /api/sandbox`.
struct SandboxAnswer: Decodable, Sendable, Equatable {
    struct Workspace: Decodable, Sendable, Equatable {
        let bytes: Int64
        let quotaBytes: Int64
        let filesBytes: Int64
        let trashBytes: Int64
        let historyBytes: Int64

        enum CodingKeys: String, CodingKey {
            case bytes
            case quotaBytes = "quota_bytes"
            case filesBytes = "files_bytes"
            case trashBytes = "trash_bytes"
            case historyBytes = "history_bytes"
        }
    }

    /// `stopped`, `running` or `unavailable`.
    let state: String
    let lastUsedAt: Date?
    let granted: Bool
    let workspace: Workspace

    enum CodingKeys: String, CodingKey {
        case state, granted, workspace
        case lastUsedAt = "last_used_at"
    }
}
