import Foundation

// The payloads the app reads, named as the API names them (docs/api.md). Each type decodes
// only the fields a screen uses.

// MARK: Account

struct Me: Decodable, Sendable {
    struct User: Decodable, Sendable {
        let id: Int
        let email: String
        let name: String?
    }

    struct Limits: Decodable, Sendable {
        let uploadMaxBytes: Int
        let acceptedMediaTypes: [String]
        let markdownMediaTypes: [String]
        let attachmentMaxBytes: Int
        let attachmentsPerMessage: Int
        let attachmentExtensions: [String]
        let selectionMaxChars: Int
        /// How long the Trash keeps an item; 0 is for ever, nil an answer without it.
        let trashRetentionDays: Int?
        /// The caps the settings' editors count against (docs/ios-settings.md § Agent).
        var promptMaxChars: Int? = nil
        var instructionsMaxChars: Int? = nil
        var memoryMaxChars: Int? = nil
        /// The composer's: whole sections per message, a section heading's cap, a
        /// conversation title's cap, and how long before its cache expires the worker may
        /// compact a conversation (docs/ios-agent.md). Nil on an answer without them.
        var sectionsPerMessage: Int? = nil
        var sectionHeadingMaxChars: Int? = nil
        var conversationTitleMaxChars: Int? = nil
        var idleCompactLeadSeconds: Int? = nil
        /// The cap on a picture inserted into a document's text; nil an answer without it.
        var imageMaxBytes: Int? = nil
        /// The caps of an upload that is not converted (docs/web.md § Uploading): markdown's,
        /// and any other file's. Nil in an answer without them: the server is the judge.
        var markdownMaxBytes: Int? = nil
        var fileMaxBytes: Int? = nil
        /// What intake converts or files as markdown by extension, when the system names no
        /// type for a file.
        var acceptedExtensions: [String]? = nil
        var markdownExtensions: [String]? = nil

        enum CodingKeys: String, CodingKey {
            case uploadMaxBytes = "upload_max_bytes"
            case acceptedMediaTypes = "accepted_media_types"
            case markdownMediaTypes = "markdown_media_types"
            case attachmentMaxBytes = "attachment_max_bytes"
            case attachmentsPerMessage = "attachments_per_message"
            case attachmentExtensions = "attachment_extensions"
            case selectionMaxChars = "selection_max_chars"
            case trashRetentionDays = "trash_retention_days"
            case promptMaxChars = "prompt_max_chars"
            case instructionsMaxChars = "instructions_max_chars"
            case memoryMaxChars = "memory_max_chars"
            case sectionsPerMessage = "sections_per_message"
            case sectionHeadingMaxChars = "section_heading_max_chars"
            case conversationTitleMaxChars = "conversation_title_max_chars"
            case idleCompactLeadSeconds = "idle_compact_lead_seconds"
            case imageMaxBytes = "image_max_bytes"
            case markdownMaxBytes = "markdown_max_bytes"
            case fileMaxBytes = "file_max_bytes"
            case acceptedExtensions = "accepted_extensions"
            case markdownExtensions = "markdown_extensions"
        }
    }

    let user: User
    let plan: String
    let creditsRemaining: Double
    let chatMinCredits: Double
    let defaultView: String
    let limits: Limits
    /// The parse agent's switch: whether an uploaded PDF or image is converted on arrival
    /// or kept as a file. Nil in an answer without it, read as off, the server's default.
    var autoConvert: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case user, plan, limits
        case autoConvert = "auto_convert"
        case creditsRemaining = "credits_remaining"
        case chatMinCredits = "chat_min_credits"
        case defaultView = "default_view"
    }
}

// MARK: The library

struct Library: Codable, Sendable, Equatable {
    struct Folder: Codable, Sendable, Equatable, Identifiable {
        let id: Int
        let parentID: Int?
        let name: String
        let path: String
        /// On `GET /api/library`; nil on the data plane's `GET /v1/library`.
        var createdAt: Date? = nil

        enum CodingKeys: String, CodingKey {
            case id, name, path
            case parentID = "parent_id"
            case createdAt = "created_at"
        }
    }

    struct Document: Codable, Sendable, Equatable, Identifiable {
        let id: Int
        let folderID: Int?
        let name: String
        let path: String
        /// `pdf` or `image` for a parse, `markdown`, or `file`.
        let kind: String
        /// The parse's: `queued`, `running`, `succeeded` or `failed`; nil for the other kinds.
        let status: String?
        let mediaType: String?
        let pageCount: Int?
        /// How many of the parse's pages are done; nil for the other kinds.
        let pagesDone: Int?
        let sizeBytes: Int?
        let createdAt: Date?
        /// On `GET /v1/library/documents/{id}` and `GET /api/library`: whether `…/original`
        /// answers.
        let original: Bool?
        // What `GET /api/library` adds (docs/api.md § The library); nil on the data plane.
        /// For a failed parse, how many pages a retry sends.
        var failedPages: Int? = nil
        /// A running parse whose every page is done, waiting for its format check.
        var checking: Bool? = nil
        /// The document's re-convert while it is queued, running, or after it failed.
        var reconvert: Reconvert? = nil
        /// The model the parse ran on, and its error when it failed.
        var model: String? = nil
        var error: String? = nil
        /// Its share of the storage; nil while the workspace cannot be measured.
        var storageBytes: Int? = nil

        enum CodingKeys: String, CodingKey {
            case id, name, path, kind, status, original
            case folderID = "folder_id"
            case mediaType = "media_type"
            case pageCount = "page_count"
            case pagesDone = "pages_done"
            case sizeBytes = "size_bytes"
            case createdAt = "created_at"
            case failedPages = "failed_pages"
            case checking, reconvert, model, error
            case storageBytes = "storage_bytes"
        }

        var isParsing: Bool { status == "queued" || status == "running" }
        /// A running parse's pages done and its total, once it has counted them. Every page
        /// done while still running is its format check (docs/parsing.md § Format check).
        var progress: (done: Int, total: Int)? {
            guard status == "running", let pageCount, pageCount > 0 else { return nil }
            return (min(pagesDone ?? 0, pageCount), pageCount)
        }
        /// Whether `doc.md` answers: a parse that succeeded, or a markdown document.
        var hasText: Bool { kind == "markdown" || status == "succeeded" }
    }

    /// A document's re-convert, the same fields read from the new parse.
    struct Reconvert: Codable, Sendable, Equatable {
        let status: String
        let model: String?
        let pageCount: Int?
        let pagesDone: Int?
        let error: String?
        let failedPages: Int?
        let checking: Bool?

        enum CodingKeys: String, CodingKey {
            case status, model, error, checking
            case pageCount = "page_count"
            case pagesDone = "pages_done"
            case failedPages = "failed_pages"
        }
    }

    var folders: [Folder]
    var documents: [Document]
}

struct Trash: Decodable, Sendable {
    struct Item: Decodable, Sendable, Identifiable {
        let id: Int
        let kind: String
        let name: String
        /// Where Put Back returns the item, then its name: what `put_back` takes.
        let path: String
        let trashedAt: Date
        // What `GET /api/library`'s Trash adds; nil on the data plane.
        /// A folder's count of the documents inside it.
        var items: Int? = nil
        /// A document's share of the storage.
        var storageBytes: Int? = nil

        enum CodingKeys: String, CodingKey {
            case id, kind, name, path, items
            case trashedAt = "trashed_at"
            case storageBytes = "storage_bytes"
        }
    }

    let trash: [Item]
}

/// An organizing route's answer (docs/api.md § The library on the data plane).
struct Organized: Decodable, Sendable {
    let result: String
    let done: Int
    let failed: Int
    /// The undo record, sent back unchanged to `POST /v1/library/undo`.
    let undo: JSONValue?
}

/// `POST /v1/parse` with `folder`: the queued job's answer, or a cache hit's full result.
struct Filed: Decodable, Sendable {
    let documentID: Int?

    enum CodingKeys: String, CodingKey {
        case documentID = "document_id"
    }
}

// MARK: Chat

struct Conversation: Decodable, Sendable, Identifiable, Equatable {
    let id: Int
    let title: String?
    let model: String?
    let updatedAt: Date
    /// What the context ring reads (docs/chat.md § Compaction, *The cache clock and the
    /// context*); nil on an answer without them.
    var compactable: Bool? = nil
    var contextTokens: Int? = nil
    var contextWindow: Int? = nil
    var cacheWarmUntil: Date? = nil
    var recacheCredits: Double? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, model, compactable
        case updatedAt = "updated_at"
        case contextTokens = "context_tokens"
        case contextWindow = "context_window"
        case cacheWarmUntil = "cache_warm_until"
        case recacheCredits = "recache_credits"
    }
}

struct ConversationList: Decodable, Sendable {
    let conversations: [Conversation]
}

struct ConversationDetail: Decodable, Sendable {
    struct Message: Decodable, Sendable, Identifiable {
        let id: Int
        let role: String
        let content: [JSONValue]
        let turnID: String?

        enum CodingKeys: String, CodingKey {
            case id, role, content
            case turnID = "turn_id"
        }
    }

    struct Turn: Decodable, Sendable, Identifiable {
        let id: String
        let kind: String
        let status: String
        let error: String?
        /// Nil while the turn is unfinished, whatever its status says (docs/chat.md).
        let finishedAt: Date?
        /// What the turn cost, once settled; nil until then.
        var credits: Double? = nil
        /// The ids of the turns that are versions of one message, this one among them,
        /// oldest first; nil for a message with one version.
        var versions: [String]? = nil

        enum CodingKeys: String, CodingKey {
            case id, kind, status, error, credits, versions
            case finishedAt = "finished_at"
        }
    }

    let conversation: Conversation
    let messages: [Message]
    let turns: [Turn]
}

struct ChatModels: Decodable, Sendable {
    struct Model: Decodable, Sendable, Identifiable, Hashable {
        let id: String
        let name: String?
        /// The effort levels the model takes; nil for every level.
        let efforts: [String]?
    }

    let data: [Model]
    /// The model a conversation of the reader's starts on when they picked none, which
    /// their plan decides; nil with an empty list.
    let `default`: String?
}

/// `GET /api/agents`' answer, of which the app reads the chat agent's effort; a settings
/// save answers `Settings`.
struct AgentRegistry: Decodable, Sendable {
    struct Agent: Decodable, Sendable {
        let name: String
        let settings: Settings
    }

    struct Settings: Decodable, Sendable {
        let effort: String?
        /// The chat agent's saved model, which a conversation made with none runs on; null
        /// for the `default` of `GET /api/agents/chat/models`.
        let model: String?
    }

    let agents: [Agent]
}

/// `POST /api/attachments`' answer.
struct Attachment: Decodable, Sendable, Identifiable, Equatable {
    let id: String
    let name: String
    let kind: String
}

/// `POST /api/conversations/{id}/messages`' body.
struct OutgoingMessage: Encodable, Sendable {
    struct LibraryPlace: Encodable, Sendable {
        let folder_id: Int?
        let items: [JSONValue]
    }

    let text: String
    let selection: String?
    let attachments: [String]
    let library: LibraryPlace?
    let locale: String
    /// A skill's name, `compact` or `init`; nil for a plain message.
    var command: String? = nil
    /// The whole sections the message carries; nil for none.
    var sections: [OutgoingSection]? = nil
}
