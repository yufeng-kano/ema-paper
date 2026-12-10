import Foundation

// The agent panel's routes and payloads beyond the chat basics of Models.swift
// (docs/api.md § Chat, § Agents, § Skills and subagents, § Memories; docs/ios-agent.md).

/// One of the reader's skills as the commands menu lists it (`GET /api/skills`).
struct ChatSkill: Decodable, Sendable, Equatable, Identifiable {
    let name: String
    let description: String
    let argumentHint: String?
    let userInvocable: Bool
    /// Works on a document: a library conversation does not offer it.
    let documentOnly: Bool

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, description
        case argumentHint = "argument_hint"
        case userInvocable = "user_invocable"
        case documentOnly = "document_only"
    }

    init(name: String, description: String, argumentHint: String?, userInvocable: Bool, documentOnly: Bool) {
        self.name = name
        self.description = description
        self.argumentHint = argumentHint
        self.userInvocable = userInvocable
        self.documentOnly = documentOnly
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        argumentHint = try container.decodeIfPresent(String.self, forKey: .argumentHint)
        userInvocable = try container.decodeIfPresent(Bool.self, forKey: .userInvocable) ?? false
        documentOnly = try container.decodeIfPresent(Bool.self, forKey: .documentOnly) ?? false
    }
}

struct ChatSkillList: Decodable, Sendable {
    let skills: [ChatSkill]
}

/// One of the reader's memories (`GET /api/memories`).
struct ChatMemory: Decodable, Sendable, Equatable, Identifiable {
    let id: Int
    let kind: String
    let text: String
    let documentID: Int?
    let documentName: String?
    let pinned: Bool
    let conversationTitle: String?
    /// The `tool_use_id` of the call that saved it: what a thread's memory line finds it by.
    let sourceRef: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, text, pinned
        case documentID = "document_id"
        case documentName = "document_name"
        case conversationTitle = "conversation_title"
        case sourceRef = "source_ref"
    }

    init(id: Int, kind: String, text: String, documentID: Int? = nil, documentName: String? = nil, pinned: Bool = false, conversationTitle: String? = nil, sourceRef: String? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.documentID = documentID
        self.documentName = documentName
        self.pinned = pinned
        self.conversationTitle = conversationTitle
        self.sourceRef = sourceRef
    }
}

struct ChatMemoryList: Decodable, Sendable {
    let memories: [ChatMemory]
}

/// `GET /api/sandbox`: of it the panel reads the workspace's storage.
struct SandboxInfo: Decodable, Sendable {
    struct Workspace: Decodable, Sendable {
        let bytes: Int64
        let quotaBytes: Int64

        enum CodingKeys: String, CodingKey {
            case bytes
            case quotaBytes = "quota_bytes"
        }
    }

    let workspace: Workspace?

    /// The workspace is at its storage: a send would be refused.
    var isFull: Bool {
        guard let workspace, workspace.quotaBytes > 0 else { return false }
        return workspace.bytes >= workspace.quotaBytes
    }
}

/// The chat agent's settings the panel reads beside the effort and the model: the
/// instructions the *Used* card shows and the idle compaction switch.
struct ChatAgentSettings: Decodable, Sendable, Equatable {
    let instructions: String?
    let idleCompact: Bool?

    enum CodingKeys: String, CodingKey {
        case instructions
        case idleCompact = "idle_compact"
    }
}

struct ChatAgentRegistry: Decodable, Sendable {
    struct Agent: Decodable, Sendable {
        let name: String
        let settings: ChatAgentSettings
    }

    let agents: [Agent]
}

/// `POST …/messages` and `…/edit`: the turn queued and the message stored.
struct SentTurn: Decodable, Sendable {
    let turnID: String
    let messageID: Int

    enum CodingKeys: String, CodingKey {
        case turnID = "turn_id"
        case messageID = "message_id"
    }
}

/// `POST /api/library/documents/{id}/revisions/{commit}/revert`: the commit the revert made.
struct RevertAnswer: Decodable, Sendable {
    let commit: String
}

/// A whole section as a message carries it: its heading and its markdown, null past the cap
/// so the agent reads it from the document (docs/chat.md § What a user message carries).
struct OutgoingSection: Encodable, Sendable, Equatable {
    let heading: String
    let text: String?

    enum CodingKeys: String, CodingKey {
        case heading, text
    }

    /// `text` goes as `null`, never left out.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(heading, forKey: .heading)
        try container.encode(text, forKey: .text)
    }
}

extension APIClient {
    /// `PUT /api/conversations/{id}` with one field: `title`, `model` or `version`.
    func updateConversation(_ id: Int, _ field: String, _ value: String) async throws -> Conversation {
        try await send("PUT", "/api/conversations/\(id)", json: [field: value])
    }

    /// A title the summary model writes: `/rename` with no name.
    func generateTitle(_ id: Int, locale: String) async throws -> Conversation {
        try await send("POST", "/api/conversations/\(id)/title", json: ["locale": locale])
    }

    func deleteConversation(_ id: Int) async throws {
        try await data(for: request("DELETE", "/api/conversations/\(id)"))
    }

    /// Sends a user message again with new text, as a version of it.
    func editMessage(conversation: Int, message: Int, text: String, locale: String) async throws -> SentTurn {
        try await send("POST", "/api/conversations/\(conversation)/messages/\(message)/edit", json: ["text": text, "locale": locale])
    }

    func skills() async throws -> [ChatSkill] {
        let list: ChatSkillList = try await get("/api/skills")
        return list.skills
    }

    func memories() async throws -> [ChatMemory] {
        let list: ChatMemoryList = try await get("/api/memories")
        return list.memories
    }

    /// Saves a memory again: a memory line's Undo of a forget, or its Save again.
    func createMemory(_ snapshot: MemorySnapshot, conversationID: Int?, sourceRef: String) async throws {
        let body: [String: JSONValue] = [
            "kind": .string(snapshot.kind),
            "text": .string(snapshot.text),
            "document_id": snapshot.documentID.map { .int(Int64($0)) } ?? .null,
            "pinned": .bool(snapshot.pinned),
            "conversation_id": conversationID.map { .int(Int64($0)) } ?? .null,
            "source_ref": .string(sourceRef),
        ]
        let _: JSONValue = try await send("POST", "/api/memories", json: body)
    }

    /// Writes the fields the `memory` tool writes back onto a row.
    func updateMemory(_ id: Int, to snapshot: MemorySnapshot) async throws {
        let body: [String: JSONValue] = [
            "kind": .string(snapshot.kind),
            "text": .string(snapshot.text),
            "document_id": snapshot.documentID.map { .int(Int64($0)) } ?? .null,
        ]
        let _: JSONValue = try await send("PUT", "/api/memories/\(id)", json: body)
    }

    func deleteMemory(_ id: Int) async throws {
        try await data(for: request("DELETE", "/api/memories/\(id)"))
    }

    /// Reverts a revision as a new one; the answer names the commit it made.
    func revert(document: Int, commit: String) async throws -> String {
        let answer: RevertAnswer = try await send("POST", "/api/library/documents/\(document)/revisions/\(commit)/revert", json: [String: String]())
        return answer.commit
    }

    func sandbox() async throws -> SandboxInfo {
        try await get("/api/sandbox")
    }

    func chatAgentSettings() async throws -> ChatAgentSettings? {
        let registry: ChatAgentRegistry = try await get("/api/agents")
        return registry.agents.first { $0.name == "chat" }?.settings
    }

    func saveIdleCompact(_ on: Bool) async throws {
        let _: JSONValue = try await send("PUT", "/api/agents/chat/settings", json: ["idle_compact": on])
    }
}
