import Foundation
import Observation

/// What a conversation is about: one document, or the library from the folder that is open.
enum AgentScope: Hashable {
    case document(id: Int)
    case library(folderID: Int?)
}

/// The conversation an Agent view opens on.
enum AgentOpening: Hashable {
    /// The one continued last, as the sheet and the column do.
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
    /// Called when the agent changed something the screen behind shows: an `edit` event, or
    /// a library tool's result that carries an undo record.
    var onChange: () -> Void = {}

    private(set) var conversations: [Conversation] = []
    private(set) var detail: ConversationDetail?
    private(set) var live: [String: LiveTurn] = [:]
    /// The last event id this view holds for the open conversation; a stream reads from it.
    private(set) var lastEventID = 0
    private(set) var models: [ChatModels.Model] = []
    /// The model picked for a conversation not made yet.
    private(set) var pickedModel: String?
    /// A conversation made for a first message the server then refused: the retry goes to it.
    private var madeConversationID: Int?
    private(set) var attachments: [Attachment] = []
    private(set) var attaching = 0
    private(set) var isSending = false
    private(set) var isLoading = false
    /// The library steps the reader took back, by tool call.
    private(set) var undone: Set<String> = []
    var draft = ""
    var error: String?

    init(scope: AgentScope, api: APIClient) {
        self.scope = scope
        self.api = api
    }

    private var listPath: String {
        switch scope {
        case .document(let id): "/api/library/documents/\(id)/conversations"
        case .library: "/api/library/conversations"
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
        detail?.conversation.model ?? pickedModel
    }

    var canSend: Bool {
        !isSending && liveTurnID == nil && attaching == 0
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    /// The lists, and the conversation `opening` names when none is open.
    func load(opening: AgentOpening = .latest) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let list: ConversationList = try await api.get(listPath)
            conversations = list.conversations
            if detail == nil {
                switch opening {
                case .latest:
                    if let latest = conversations.first {
                        await open(latest.id)
                    }
                case .conversation(let id): await open(id)
                case .new: break
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
        // The menu is hidden when the list cannot be read; a send still names no model.
        if let offered: ChatModels = try? await api.get("/api/agents/chat/models") {
            models = offered.data
        }
    }

    func open(_ id: Int) async {
        do {
            let opened: ConversationDetail = try await api.get("/api/conversations/\(id)")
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
        } catch {
            self.error = error.localizedDescription
        }
    }

    func startNew() {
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
            let _: JSONValue = try await api.send(
                "POST", "/api/conversations/\(id)/messages",
                json: OutgoingMessage(text: text, selection: passage, attachments: files.map(\.id), library: place, locale: locale)
            )
            madeConversationID = nil
            pickedModel = nil
            await open(id)
            if let list: ConversationList = try? await api.get(listPath) {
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
            pickedModel = model
            return
        }
        do {
            let _: Conversation = try await api.send("PUT", "/api/conversations/\(id)", json: ["model": model])
            await open(id)
        } catch {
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

    /// The bytes of an image attached to a stored message.
    func attachedImage(messageID: Int, index: Int) async -> Data? {
        guard let id = detail?.conversation.id else { return nil }
        return try? await api.data(for: api.request("GET", "/api/conversations/\(id)/messages/\(messageID)/attachments/\(index)")).0
    }
}
