import Foundation
import Observation

/// What a conversation is about: one document, or the library from the folder that is open.
enum AgentScope: Hashable {
    case document(id: Int)
    case library(folderID: Int?)
}

/// The conversation an Agent view opens on.
enum AgentOpening: Hashable {
    /// The one this device opened last in the scope, else the newest.
    case latest
    case conversation(Int)
    case new
}

/// The conversations of one scope and the one that is open (docs/ios.md § The agent view).
/// A document's and the library's are the same model over the two lists.
@MainActor
@Observable
final class AgentModel {
    let scope: AgentScope
    private let api: APIClient
    private let caches: AccountCaches
    /// The account the caches are read and written for, asked each time: it is known only
    /// once `GET /api/me` answered after a sign-in. Nil keeps nothing.
    private let currentUserID: @MainActor () -> Int?
    private var userID: Int? { currentUserID() }
    /// Called when the agent changed something the screen behind shows: an `edit` event, or
    /// a library tool's result that carries an undo record.
    var onChange: () -> Void = {}

    private(set) var conversations: [Conversation] = []
    private(set) var detail: ConversationDetail?
    private(set) var live: [String: LiveTurn] = [:]
    /// The last event id this view holds for the open conversation; a stream reads from it.
    private(set) var lastEventID = 0
    private(set) var models: [ChatModels.Model] = []
    private var defaultModel: String?
    /// The chat agent's effort, which every turn reads: the reader's, not a conversation's.
    /// Nil until read, and the menu then leaves it out.
    private(set) var effort: String?
    /// The account `effort` is of, and the level the server last confirmed for it.
    private var effortUserID: Int?
    private var savedEffort: String?
    /// Counts the picks: a read or a save answered after a later pick is dropped.
    private var effortPicks = 0
    /// The model a conversation made with none runs on: the chat agent's saved model (the
    /// web's pick), or with none saved the models' `default`, which the plan decides
    /// (docs/api.md, the agent settings).
    /// Nil until the agents are read, and when the saved one is no longer offered.
    private(set) var agentModel: String?
    /// The model picked for a conversation not made yet.
    private(set) var pickedModel: String?
    /// A conversation made for a first message the server then refused: the retry goes to it.
    private var madeConversationID: Int?
    private(set) var attachments: [Attachment] = []
    private(set) var attaching = 0
    private(set) var isSending = false
    private(set) var isLoading = false
    /// The reader asked for a new conversation: a reload does not open another under it.
    private var startedNew = false
    /// The conversation asked for last: an answer for another, or after New, is dropped.
    private var requestedID: Int?
    /// The list could not be read and none was kept: the screen offers Retry, not "empty".
    private(set) var loadFailed = false
    /// The library steps the reader took back, by tool call.
    private(set) var undone: Set<String> = []
    var draft = ""
    var error: String?
    /// Each agent message's measured height, so a row the list makes again draws at its
    /// height at once rather than growing into it. Not observed: it redraws nothing.
    @ObservationIgnored var heights: [String: CGFloat] = [:]

    init(scope: AgentScope, api: APIClient, caches: AccountCaches = AccountCaches(), userID: @escaping @MainActor () -> Int? = { nil }) {
        self.scope = scope
        self.api = api
        self.caches = caches
        currentUserID = userID
    }

    /// A request the view stopped waiting for, by leaving: not the reader's to hear about.
    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private var listPath: String {
        switch scope {
        case .document(let id): "/api/library/documents/\(id)/conversations"
        case .library: "/api/library/conversations"
        }
    }

    // MARK: Caches (docs/ios.md § Caches)

    private var scopeName: String {
        switch scope {
        case .document(let id): "document-\(id)"
        case .library: "library"
        }
    }

    private var listCacheName: String { "chat/conversations-\(scopeName).json" }
    private var lastOpenedCacheName: String { "chat/last-\(scopeName)" }
    private static let modelsCacheName = "chat/models.json"
    private static let effortCacheName = "chat/effort"
    /// `effort`'s values, in the order the menu lists them. The API lists none: these are
    /// the levels `PUT /api/agents/{agent}/settings` accepts (docs/api.md), and a level
    /// read that is not among them is still shown.
    static let effortLevels = ["low", "medium", "high", "xhigh", "max"]
    private static func detailCacheName(_ id: Int) -> String { "chat/conversation-\(id).json" }

    private func cached<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let userID, let data = caches.read(name, userID: userID) else { return nil }
        return try? APIClient.decoder.decode(type, from: data)
    }

    private func keep(_ data: Data, _ name: String) {
        if let userID {
            caches.write(data, name, userID: userID)
        }
    }

    /// Reads `path`, keeps its bytes under `name` and decodes them.
    private func read<T: Decodable>(_ type: T.Type, _ path: String, keepingAs name: String?) async throws -> T {
        let (data, _) = try await api.data(for: api.request("GET", path))
        let answer = try APIClient.decoder.decode(type, from: data)
        if let name {
            keep(data, name)
        }
        return answer
    }

    /// The conversation this device opened last in the scope.
    private var lastOpenedID: Int? {
        get {
            guard let userID, let data = caches.read(lastOpenedCacheName, userID: userID) else { return nil }
            return Int(String(decoding: data, as: UTF8.self))
        }
        set {
            guard let userID else { return }
            if let newValue {
                caches.write(Data(String(newValue).utf8), lastOpenedCacheName, userID: userID)
            } else {
                caches.remove(lastOpenedCacheName, userID: userID)
            }
        }
    }

    /// The conversation `opening` names, from the list as it stands.
    private func target(_ opening: AgentOpening) -> Int? {
        switch opening {
        case .latest:
            if let last = lastOpenedID, conversations.contains(where: { $0.id == last }) {
                return last
            }
            return conversations.first?.id
        case .conversation(let id): return id
        case .new: return nil
        }
    }

    var items: [ThreadItem] {
        detail.map { ChatThread.items($0, live: live) } ?? []
    }

    /// The turn the conversation is still answering, by `finished_at`, not by its status.
    var liveTurnID: String? {
        detail?.turns.last { $0.finishedAt == nil }?.id
    }

    var modelID: String? {
        detail?.conversation.model ?? pickedModel ?? agentModel
    }

    /// The levels the current model takes: its `efforts`, else every level.
    var effortChoices: [String] {
        models.first { $0.id == modelID }?.efforts ?? Self.effortLevels
    }

    /// The level a turn would ask for: the reader's, or the model's first when it takes
    /// fewer (docs/billing.md § Models). Nil until the reader's is read.
    var turnEffort: String? {
        guard let effort else { return nil }
        let choices = effortChoices
        return choices.contains(effort) || choices.isEmpty ? effort : choices[0]
    }

    var canSend: Bool {
        !isSending && liveTurnID == nil && attaching == 0
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    /// The lists, and the conversation `opening` names when none is open; the one open is
    /// read again. What was kept shows first, while the fresh answers load.
    func load(opening: AgentOpening = .latest) async {
        isLoading = true
        defer { isLoading = false }
        if conversations.isEmpty, let list = cached(ConversationList.self, listCacheName) {
            conversations = list.conversations
        }
        if models.isEmpty, let offered = cached(ChatModels.self, Self.modelsCacheName) {
            models = offered.data
            defaultModel = offered.default
        }
        let account = userID
        if effortUserID != account {
            effortUserID = account
            effort = account.flatMap { caches.read(Self.effortCacheName, userID: $0) }.map { String(decoding: $0, as: UTF8.self) }
            savedEffort = effort
            agentModel = nil
        }
        if detail == nil, !startedNew, let id = target(opening), let kept = cached(ConversationDetail.self, Self.detailCacheName(id)) {
            detail = kept
        }
        do {
            let list = try await read(ConversationList.self, listPath, keepingAs: listCacheName)
            conversations = list.conversations
            loadFailed = false
            // A kept copy of a conversation deleted since gives way to the one `opening` names.
            if let shown = detail?.conversation.id, !conversations.contains(where: { $0.id == shown }) {
                startNew()
                startedNew = false
            }
            if let id = detail?.conversation.id ?? (startedNew ? nil : target(opening)) {
                await open(id)
            }
        } catch where Self.isCancellation(error) {
        } catch {
            loadFailed = conversations.isEmpty
            self.error = error.localizedDescription
        }
        // The menu is hidden when the list cannot be read; a send still names no model.
        if let offered = try? await read(ChatModels.self, "/api/agents/chat/models", keepingAs: Self.modelsCacheName) {
            models = offered.data
            defaultModel = offered.default
        }
        let picks = effortPicks
        let chat = (try? await read(AgentRegistry.self, "/api/agents", keepingAs: nil))?.agents.first { $0.name == "chat" }
        if let chat, account == effortUserID {
            let saved = chat.settings.model ?? defaultModel
            agentModel = models.contains { $0.id == saved } ? saved : nil
        }
        if let saved = chat?.settings.effort, picks == effortPicks, account == effortUserID {
            effort = saved
            savedEffort = saved
            if let account {
                caches.write(Data(saved.utf8), Self.effortCacheName, userID: account)
            }
        }
    }

    func open(_ id: Int) async {
        if detail?.conversation.id != id {
            // A pick made for a conversation not started is not another's.
            pickedModel = nil
            madeConversationID = nil
            // The copy kept shows at once when another conversation is picked.
            if let kept = cached(ConversationDetail.self, Self.detailCacheName(id)) {
                live = [:]
                lastEventID = 0
                undone = []
                detail = kept
            }
        }
        lastOpenedID = id
        startedNew = false
        requestedID = id
        do {
            let (data, _) = try await api.data(for: api.request("GET", "/api/conversations/\(id)"))
            let opened = try APIClient.decoder.decode(ConversationDetail.self, from: data)
            // The reader moved on while this was out: New, or another conversation.
            guard requestedID == id, !startedNew else { return }
            // Kept only once no turn is unfinished: a copy mid-turn would show Stop later.
            if opened.turns.allSatisfy({ $0.finishedAt != nil }) {
                keep(data, Self.detailCacheName(id))
            }
            if detail?.conversation.id != id {
                live = [:]
                lastEventID = 0
                undone = []
            }
            detail = opened
            // A finished turn is drawn from the record alone.
            for turn in opened.turns where turn.finishedAt != nil {
                live[turn.id] = nil
            }
        } catch where Self.isCancellation(error) {
        } catch {
            self.error = error.localizedDescription
        }
    }

    func startNew() {
        startedNew = true
        requestedID = nil
        detail = nil
        live = [:]
        lastEventID = 0
        undone = []
    }

    /// Sends the draft, with the document view's selection when there is one. The
    /// conversation is made only to send its first message.
    /// True when the message was taken.
    @discardableResult
    func send(selection: String?, locale: String) async -> Bool {
        guard canSend else { return false }
        isSending = true
        defer { isSending = false }
        // Taken before the first wait, so what is typed or attached while this is out stays
        // for the next message. A refusal puts them back.
        let text = draft
        let files = attachments
        draft = ""
        attachments = []
        do {
            var id = detail?.conversation.id ?? madeConversationID
            if id == nil {
                let made: Conversation = try await api.send("POST", listPath, json: [String: String]())
                id = made.id
                madeConversationID = made.id
            }
            guard let id else { return false }
            // The pick as it is now: a retry after a refusal carries a pick changed since.
            if let pickedModel {
                let _: Conversation = try await api.send("PUT", "/api/conversations/\(id)", json: ["model": pickedModel])
            }
            var place: OutgoingMessage.LibraryPlace?
            var passage: String?
            switch scope {
            case .document: passage = selection
            case .library(let folderID): place = .init(folder_id: folderID, items: [])
            }
            // `/compact`, alone or with a focus after it, is the one command the app sends.
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let compact = files.isEmpty && (words == "/compact" || words.hasPrefix("/compact "))
            let message = compact
                ? OutgoingMessage(text: String(words.dropFirst("/compact".count)).trimmingCharacters(in: .whitespaces), selection: nil, attachments: [], library: nil, locale: locale, command: "compact")
                : OutgoingMessage(text: text, selection: passage, attachments: files.map(\.id), library: place, locale: locale)
            let _: JSONValue = try await api.send("POST", "/api/conversations/\(id)/messages", json: message)
            madeConversationID = nil
            pickedModel = nil
            await open(id)
            if let list = try? await read(ConversationList.self, listPath, keepingAs: listCacheName) {
                conversations = list.conversations
            }
            return true
        } catch {
            draft = draft.isEmpty ? text : "\(text)\n\(draft)"
            attachments = files + attachments
            self.error = error.localizedDescription
            return false
        }
    }

    /// Stop: the turn winds down after its current tool call, and its terminal event ends it.
    func stop() async {
        guard let id = detail?.conversation.id else { return }
        do {
            try await api.data(for: api.request("POST", "/api/conversations/\(id)/cancel"))
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Moves the conversation to `model` for its later turns, or keeps the pick for one not
    /// made yet.
    func pick(model: String) async {
        guard let id = detail?.conversation.id else {
            // The model the agent runs anyway is no pick: the conversation keeps following it.
            pickedModel = model == agentModel ? nil : model
            return
        }
        do {
            let _: Conversation = try await api.send("PUT", "/api/conversations/\(id)", json: ["model": model])
            await open(id)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Saves the reader's effort, which the next turn reads. The menu ticks it at once, and
    /// goes back to the one before when the save is refused.
    func pick(effort level: String) async {
        effortPicks += 1
        let pick = effortPicks
        let account = effortUserID
        effort = level
        do {
            let answer: AgentRegistry.Settings = try await api.send("PUT", "/api/agents/chat/settings", json: ["effort": level])
            guard account == effortUserID else { return }
            let saved = answer.effort ?? level
            savedEffort = saved
            if let account {
                caches.write(Data(saved.utf8), Self.effortCacheName, userID: account)
            }
            if pick == effortPicks {
                effort = saved
            }
        } catch {
            guard account == effortUserID, pick == effortPicks else { return }
            effort = savedEffort
            self.error = error.localizedDescription
        }
    }

    /// Reads the open conversation's events while a turn is unfinished: from the last event
    /// id held, reconnecting after a drop with a wait that doubles up to 30 s. The caller
    /// runs this only while the view shows, and cancels it when it does not.
    func stream() async {
        guard let id = detail?.conversation.id else { return }
        var wait = 1.0
        while liveTurnID != nil, !Task.isCancelled {
            do {
                for try await event in api.events("/api/conversations/\(id)/events", after: lastEventID) {
                    receive(event)
                    wait = 1
                }
                // The server ends the stream once no turn is unfinished: the record has it.
                await open(id)
            } catch {
                if Task.isCancelled || error is SignedOutError {
                    return
                }
            }
            if liveTurnID != nil {
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 30)
            }
        }
    }

    func receive(_ event: SSEEvent) {
        if let id = event.id.flatMap(Int.init) {
            // An event already held is not applied twice, whatever a reconnect replays.
            guard id > lastEventID else { return }
            lastEventID = id
        }
        guard let data = try? JSONDecoder().decode(JSONValue.self, from: Data(event.data.utf8)),
              let turnID = data["turn_id"]?.string else { return }
        // A replay from the start passes the finished turns again: the record draws those.
        if detail?.turns.contains(where: { $0.id == turnID && $0.finishedAt != nil }) == true {
            return
        }
        live[turnID, default: LiveTurn()].apply(event: event.event, data: data)
        if event.event == "edit" || (event.event == "tool_result" && data["library"].map { !$0.isNull } == true) {
            onChange()
        }
    }

    /// Takes a library tool's step back with its undo record, as it came.
    func undo(toolID: String, step: JSONValue) async {
        do {
            let _: Organized = try await api.send("POST", "/v1/library/undo", json: ["step": step])
            undone.insert(toolID)
            onChange()
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Attachments

    /// Uploads one attachment for the next message, under the server's own limits.
    func attach(_ picked: PickedFile, limits: Me.Limits) async {
        defer { try? FileManager.default.removeItem(at: picked.url) }
        guard attachments.count + attaching < limits.attachmentsPerMessage else {
            error = String(localized: "agent.attach.too_many \(limits.attachmentsPerMessage)")
            return
        }
        guard limits.attachmentExtensions.contains(".\(picked.url.pathExtension.lowercased())") else {
            error = String(localized: "agent.attach.unsupported")
            return
        }
        let size = (try? picked.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= limits.attachmentMaxBytes else {
            error = String(localized: "upload.too_large \(Int64(limits.attachmentMaxBytes).formatted(.byteCount(style: .file)))")
            return
        }
        attaching += 1
        defer { attaching -= 1 }
        do {
            let (body, contentType) = try await Multipart.body(fields: [], file: picked.url, filename: picked.name, mediaType: picked.mediaType)
            defer { try? FileManager.default.removeItem(at: body) }
            var request = api.request("POST", "/api/attachments")
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            let (data, _) = try await api.upload(request, fromFile: body)
            attachments.append(try APIClient.decoder.decode(Attachment.self, from: data))
        } catch {
            self.error = error.localizedDescription
        }
    }

    func remove(_ attachment: Attachment) async {
        attachments.removeAll { $0.id == attachment.id }
        _ = try? await api.data(for: api.request("DELETE", "/api/attachments/\(attachment.id)"))
    }

    /// The bytes of an image attached to a stored message, which never change once sent.
    func attachedImage(messageID: Int, index: Int) async -> Data? {
        guard let id = detail?.conversation.id else { return nil }
        let name = "chat/attachments/\(id)-\(messageID)-\(index)"
        if let userID, let data = caches.read(name, userID: userID) {
            return data
        }
        guard let data = try? await api.data(for: api.request("GET", "/api/conversations/\(id)/messages/\(messageID)/attachments/\(index)")).0 else {
            return nil
        }
        keep(data, name)
        return data
    }
}
