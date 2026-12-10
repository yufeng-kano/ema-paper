import Foundation
import Observation

/// What a conversation is about: one document, or the library from the folder that is open.
enum AgentScope: Hashable {
    case document(id: Int)
    case library(folderID: Int?)

    var isLibrary: Bool {
        if case .library = self { true } else { false }
    }

    var documentID: Int? {
        if case .document(let id) = self { id } else { nil }
    }
}

/// The conversation an Agent view opens on.
enum AgentOpening: Hashable {
    /// The one this device opened last in the scope, else the newest.
    case latest
    case conversation(Int)
    case new
}

/// A whole section in the composer, as an ask put it there.
struct ComposerSection: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    /// Its markdown as the screen behind gave it; nil when it gave none.
    let markdown: String?
}

/// The conversations of one scope and the one that is open (docs/ios-agent.md). A
/// document's and the library's are the same model over the two lists.
@MainActor
@Observable
final class AgentModel {
    let scope: AgentScope
    private let api: APIClient
    private let caches: AccountCaches
    /// The account the caches are read and written for, asked each time. Nil keeps nothing.
    private let currentUserID: @MainActor () -> Int?
    private var userID: Int? { currentUserID() }
    /// Called when the agent changed something the screen behind shows: an `edit` event, a
    /// library tool's result with its undo record, a file filed, a revert. Once per batch.
    var onChange: () -> Void = {}
    /// Called when a turn ended: the screen reads `GET /api/me` again for the credits.
    var onTurnEnd: () -> Void = {}
    /// How long a batch of events waits before `onChange`: the frames of one read come
    /// together, and a reopened replay reloads once, not once per change.
    @ObservationIgnored var changeDelay: Duration = .milliseconds(150)

    private(set) var conversations: [Conversation] = []
    private(set) var detail: ConversationDetail? {
        didSet { threadRevision += 1 }
    }
    /// The open conversation's events, every one since 0 on the branch it shows.
    private(set) var events = EventLog() {
        didSet { threadRevision += 1 }
    }
    /// The last event id this view holds for the open conversation; a stream reads from it.
    private(set) var lastEventID = 0
    /// Bumped when the branch changes under the same conversation (an edit, a version), so
    /// the view's stream task starts again from 0.
    private(set) var streamEpoch = 0
    @ObservationIgnored private var threadRevision = 0
    @ObservationIgnored private var builtCache: (revision: Int, built: ChatThread.Built)?
    private(set) var models: [ChatModels.Model] = []
    private var defaultModel: String?
    /// The chat agent's effort, which every turn reads: the reader's, not a conversation's.
    private(set) var effort: String?
    private var effortUserID: Int?
    private var savedEffort: String?
    private var effortPicks = 0
    /// The model a conversation made with none runs on.
    private(set) var agentModel: String?
    /// The model picked for a conversation not made yet.
    private(set) var pickedModel: String?
    /// The chat agent's instructions and idle compaction switch.
    private(set) var chatSettings: ChatAgentSettings?
    /// A conversation made for a first message the server then refused: the retry goes to it.
    private var madeConversationID: Int?
    private(set) var attachments: [Attachment] = []
    private(set) var attaching = 0
    private(set) var isSending = false
    private(set) var isLoading = false
    private var startedNew = false
    private var requestedID: Int?
    private(set) var loadFailed = false
    var error: String?
    /// Each agent message's measured height. Not observed: it redraws nothing.
    @ObservationIgnored var heights: [String: CGFloat] = [:]

    // The composer (docs/ios-agent.md § The composer).
    var draft = ""
    /// The command chip.
    var command: CommandOption?
    /// The document view's selection as the view passes it, capped or not.
    var reading: String? {
        didSet {
            // A new passage selected in the document replaces one an ask put there.
            if let reading, reading != oldValue {
                askedPassage = nil
            }
        }
    }
    /// The reading the reader removed from the composer: hidden until the selection changes.
    var dismissedReading: String?
    /// A passage an ask put in the composer: it stays until removed, sent or replaced.
    private(set) var askedPassage: String?
    private(set) var sections: [ComposerSection] = []
    /// A line the composer says once: a section the composer could not take.
    var notice: String?
    /// The account's answer, which the composer's caps and the credits notice read.
    var me: Me?

    // The commands menu.
    private(set) var skills: [ChatSkill] = []
    private(set) var skillsLoaded = false
    private(set) var skillsLoading = false
    private var skillsRequest = 0

    // Cards, steps and lines.
    /// Each diff card's state after the reader acted on it, by tool call.
    private(set) var cardStates: [String: CardState] = [:]
    var cardError: String?
    /// The library steps the reader took back, by tool call, and the refusals by tool call.
    private(set) var undone: Set<String> = []
    private(set) var undoErrors: [String: String] = [:]
    private(set) var undoPending: Set<String> = []
    /// The reader's memories as last read; nil until they are.
    private(set) var memories: [ChatMemory]?
    /// The memory lines whose own Undo removed the row they saved.
    private(set) var memoryUndone: Set<String> = []
    private(set) var memoryPending: Set<String> = []
    /// When the panel first saw each subagent start, since events carry no time.
    private(set) var subagentStarts: [String: Date] = [:]
    /// The groups, steps, cards and summaries the reader opened, by key: kept while items
    /// are rebuilt on every frame.
    var expanded: Set<String> = []
    /// The workspace is at its storage (`GET /api/sandbox`).
    private(set) var storageFull = false
    private(set) var storage: SandboxInfo.Workspace?
    /// Titles shown before the server's answer, by conversation.
    private(set) var titleOverrides: [Int: String] = [:]

    // Editing a sent message.
    private(set) var editingMessageID: Int?
    var editText = ""
    private(set) var editError: String?
    private(set) var isSavingEdit = false

    @ObservationIgnored private var changeScheduled = false
    @ObservationIgnored private var memoriesScheduled = false

    init(scope: AgentScope, api: APIClient, caches: AccountCaches = AccountCaches(), userID: @escaping @MainActor () -> Int? = { nil }) {
        self.scope = scope
        self.api = api
        self.caches = caches
        currentUserID = userID
    }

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
    /// `effort`'s values, in the order the menu lists them.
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

    private func read<T: Decodable>(_ type: T.Type, _ path: String, keepingAs name: String?) async throws -> T {
        let (data, _) = try await api.data(for: api.request("GET", path))
        let answer = try APIClient.decoder.decode(type, from: data)
        if let name {
            keep(data, name)
        }
        return answer
    }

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

    // MARK: The thread

    /// The thread as the record and the events draw it, built once per change.
    var thread: ChatThread.Built {
        _ = detail
        _ = events
        if let builtCache, builtCache.revision == threadRevision {
            return builtCache.built
        }
        let built = detail.map { ChatThread.build($0, events: events) } ?? ChatThread.Built()
        builtCache = (threadRevision, built)
        return built
    }

    var items: [ThreadItem] { thread.items }

    /// The turn the conversation is still answering, by `finished_at`, not by its status.
    var liveTurnID: String? {
        detail?.turns.last { $0.finishedAt == nil }?.id
    }

    var conversation: Conversation? { detail?.conversation }

    /// A conversation's title as the reader sees it: a rename not yet answered first.
    func title(of conversation: Conversation) -> String? {
        let title = titleOverrides[conversation.id] ?? conversation.title
        return title.flatMap { $0.isEmpty ? nil : $0 }
    }

    func versions(ofTurn turnID: String) -> [String]? {
        detail?.turns.first { $0.id == turnID }?.versions
    }

    var modelID: String? {
        detail?.conversation.model ?? pickedModel ?? agentModel
    }

    var effortChoices: [String] {
        models.first { $0.id == modelID }?.efforts ?? Self.effortLevels
    }

    var turnEffort: String? {
        guard let effort else { return nil }
        let choices = effortChoices
        return choices.contains(effort) || choices.isEmpty ? effort : choices[0]
    }

    // MARK: The composer's state

    /// The passage the next message carries: one an ask put there, else the document's
    /// reading unless the reader removed it. A library conversation carries none.
    var selection: String? {
        guard !scope.isLibrary else { return nil }
        if let askedPassage {
            return askedPassage
        }
        guard let reading, !reading.isEmpty, reading != dismissedReading else { return nil }
        return reading
    }

    var selectionTooLong: Bool {
        ComposerRules.passageTooLong(selection, max: me?.limits.selectionMaxChars)
    }

    /// The balance is under what a send needs.
    var creditsBlocked: Bool {
        guard let me else { return false }
        return me.creditsRemaining < me.chatMinCredits
    }

    /// A send that would be refused: said above the composer, Send disabled.
    var blocked: Bool { creditsBlocked || storageFull }

    var isRenameCommand: Bool {
        command?.group == .builtin && command?.name == ComposerRules.renameCommand
    }

    var canSend: Bool {
        guard !isSending, liveTurnID == nil, attaching == 0 else { return false }
        if isRenameCommand {
            return detail != nil
        }
        return !blocked && !selectionTooLong
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || command != nil || !attachments.isEmpty)
    }

    /// Removes the selection chip: an asked passage goes, a reading hides until it changes.
    func removeSelection() {
        if askedPassage != nil {
            askedPassage = nil
        } else {
            dismissedReading = reading
        }
    }

    func removeSection(_ id: String) {
        sections.removeAll { $0.id == id }
    }

    /// The commands the menu lists, the skills read last first.
    var commandOptions: [CommandOption] {
        ComposerRules.skillCommands(skills, library: scope.isLibrary) + ComposerRules.builtinCommands(conversationOpen: detail != nil)
    }

    func pick(command option: CommandOption) {
        if option.group == .builtin && option.name == ComposerRules.newCommand {
            draft = ""
            startNew()
            return
        }
        command = option
        // The `/term` typed was the command.
        if ComposerRules.commandQuery(draft) != nil {
            draft = ""
        }
    }

    /// Reads the reader's skills, each time the menu opens; the latest read is the one shown.
    func loadSkills() async {
        skillsRequest += 1
        let request = skillsRequest
        skillsLoading = true
        defer {
            if request == skillsRequest {
                skillsLoading = false
                skillsLoaded = true
            }
        }
        do {
            let listed = try await api.skills()
            guard request == skillsRequest else { return }
            skills = listed
            // A command an ask set before the list came is described from it now.
            if let command, command.group == .skill, command.description.isEmpty,
               let found = ComposerRules.skillCommands(listed, library: scope.isLibrary).first(where: { $0.name == command.name }) {
                self.command = found
            }
        } catch where Self.isCancellation(error) {
        } catch {
            if request == skillsRequest {
                notice = error.localizedDescription
            }
        }
    }

    // MARK: Asks (docs/ios-agent.md § Asked from the document)

    /// Puts what the screen behind asked for in the composer and says what the ask does. The
    /// caller sends at once on `.send`, with `onlyAsked`.
    func apply(_ ask: AgentAsk, sectionMarkdown: (AgentAsk.Section) -> String?) -> ComposerRules.AskOutcome {
        let held = ComposerRules.Held(
            draft: draft, command: command != nil, selection: askedPassage != nil,
            sections: sections.map(\.id), attachments: !attachments.isEmpty || attaching > 0
        )
        let limits = me?.limits
        let outcome = ComposerRules.decide(
            ask, held: held, running: liveTurnID != nil || isSending,
            sectionsMax: limits?.sectionsPerMessage, passageMax: limits?.selectionMaxChars
        )
        if outcome == .full {
            notice = String(localized: "agent.sections.too_many \(limits?.sectionsPerMessage ?? 0)", table: "Core")
            return .full
        }
        if let passage = ask.selection {
            askedPassage = passage
        }
        if let section = ask.section, !sections.contains(where: { $0.id == section.id }) {
            sections.append(ComposerSection(id: section.id, title: section.title, markdown: sectionMarkdown(section)))
        }
        if let name = ask.command {
            command = commandOptions.first { $0.name == name } ?? CommandOption(name: name, description: "", hint: "", group: .skill)
            if !skillsLoaded {
                Task { await loadSkills() }
            }
        }
        return outcome
    }

    // MARK: Loading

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
            titleOverrides = [:]
            loadFailed = false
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
        if let offered = try? await read(ChatModels.self, "/api/agents/chat/models", keepingAs: Self.modelsCacheName) {
            models = offered.data
            defaultModel = offered.default
        }
        let picks = effortPicks
        // One read of the agents: the effort and the model, the instructions and the switch.
        let agents = try? await api.data(for: api.request("GET", "/api/agents")).0
        let chat = agents.flatMap { try? APIClient.decoder.decode(AgentRegistry.self, from: $0) }?.agents.first { $0.name == "chat" }
        if let settings = agents.flatMap({ try? APIClient.decoder.decode(ChatAgentRegistry.self, from: $0) })?.agents.first(where: { $0.name == "chat" })?.settings {
            chatSettings = settings
        }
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
        await refreshStatus()
    }

    /// What the notice and the memory lines read: the storage and the memories. The view
    /// also calls it when the app comes to the front.
    func refreshStatus() async {
        if let sandbox = try? await api.sandbox() {
            storageFull = sandbox.isFull
            storage = sandbox.workspace
        }
        await loadMemories()
    }

    func loadMemories() async {
        if let read = try? await api.memories() {
            memories = read
        }
    }

    func open(_ id: Int) async {
        if detail?.conversation.id != id {
            pickedModel = nil
            madeConversationID = nil
            if let kept = cached(ConversationDetail.self, Self.detailCacheName(id)) {
                resetEvents()
                detail = kept
            }
        }
        lastOpenedID = id
        startedNew = false
        requestedID = id
        do {
            let (data, _) = try await api.data(for: api.request("GET", "/api/conversations/\(id)"))
            let opened = try APIClient.decoder.decode(ConversationDetail.self, from: data)
            guard requestedID == id, !startedNew else { return }
            if opened.turns.allSatisfy({ $0.finishedAt != nil }) {
                keep(data, Self.detailCacheName(id))
            }
            if detail?.conversation.id != id {
                resetEvents()
            }
            detail = opened
        } catch where Self.isCancellation(error) {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The events go with the branch they were read for.
    private func resetEvents() {
        events = EventLog()
        lastEventID = 0
        streamEpoch += 1
    }

    func startNew() {
        startedNew = true
        requestedID = nil
        detail = nil
        resetEvents()
        editingMessageID = nil
        // `/rename` names an open conversation: on the draft its chip goes.
        if isRenameCommand {
            command = nil
        }
    }

    // MARK: Sending

    /// What one send takes from the composer, put back when the server refuses it.
    private struct Taken {
        var draft: String
        var command: CommandOption?
        var attachments: [Attachment] = []
        var askedPassage: String?
        var sections: [ComposerSection] = []
    }

    /// Sends what the composer holds (docs/ios-agent.md § The composer). `onlyAsked` is an
    /// ask's send: the document's reading does not go with it. True when it was taken.
    @discardableResult
    func send(locale: String, onlyAsked: Bool = false) async -> Bool {
        guard canSend else { return false }
        // The command: the chip, else a draft typed whole as `/name args`.
        var picked = command
        var arguments = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if picked == nil, let typed = ComposerRules.typedCommand(draft, options: commandOptions) {
            picked = typed.option
            arguments = typed.arguments
        }
        if let picked, picked.group == .builtin {
            switch picked.name {
            case ComposerRules.renameCommand:
                return await rename(arguments, locale: locale)
            case ComposerRules.newCommand:
                draft = ""
                command = nil
                startNew()
                return true
            default:
                break
            }
        }
        let compacting = picked?.group == .builtin && picked?.name == ComposerRules.compactCommand
        let initializing = picked?.group == .builtin && picked?.name == ComposerRules.initCommand
        // `/compact` and `/init` take no passage, section or attachment: those stay.
        let bare = compacting || initializing
        let passage = bare || scope.isLibrary ? nil : (onlyAsked ? askedPassage : selection)
        let text = picked == nil ? draft : arguments
        var taken = Taken(draft: draft, command: command)
        draft = ""
        command = nil
        if !bare {
            taken.attachments = attachments
            attachments = []
            taken.sections = sections
            sections = []
            if passage != nil, passage == askedPassage {
                taken.askedPassage = askedPassage
                askedPassage = nil
            }
        }
        let limits = me?.limits
        let sent = taken.sections.map {
            OutgoingSection(
                heading: ComposerRules.sectionHeading($0.title, max: limits?.sectionHeadingMaxChars),
                text: ComposerRules.sectionText($0.markdown, max: limits?.selectionMaxChars)
            )
        }
        isSending = true
        defer { isSending = false }
        do {
            var id = detail?.conversation.id ?? madeConversationID
            if id == nil {
                let made: Conversation = try await api.send("POST", listPath, json: [String: String]())
                id = made.id
                madeConversationID = made.id
            }
            guard let id else { return false }
            if let pickedModel {
                let _: Conversation = try await api.send("PUT", "/api/conversations/\(id)", json: ["model": pickedModel])
            }
            var place: OutgoingMessage.LibraryPlace?
            if case .library(let folderID) = scope, !compacting {
                place = .init(folder_id: folderID, items: [])
            }
            let message = OutgoingMessage(
                text: text, selection: passage, attachments: taken.attachments.map(\.id), library: place, locale: locale,
                command: picked?.name, sections: sent.isEmpty ? nil : sent
            )
            let _: JSONValue = try await api.send("POST", "/api/conversations/\(id)/messages", json: message)
            madeConversationID = nil
            pickedModel = nil
            // A reading that went is spent: the next message does not carry it again.
            if passage != nil, passage == reading {
                dismissedReading = reading
            }
            await open(id)
            if let list = try? await read(ConversationList.self, listPath, keepingAs: listCacheName) {
                conversations = list.conversations
            }
            return true
        } catch {
            draft = draft.isEmpty ? taken.draft : "\(taken.draft)\n\(draft)"
            command = taken.command ?? command
            attachments = taken.attachments + attachments
            sections = taken.sections + sections.filter { section in !taken.sections.contains { $0.id == section.id } }
            if let passage = taken.askedPassage, askedPassage == nil {
                askedPassage = passage
            }
            self.error = error.localizedDescription
            // The turn in the way may be one this view did not know of.
            if (error as? APIError)?.status == 409, let id = detail?.conversation.id {
                await open(id)
            }
            return false
        }
    }

    /// `/rename`: a name renames, none asks the summary model for a title. No message goes.
    private func rename(_ name: String, locale: String) async -> Bool {
        guard let id = detail?.conversation.id else { return false }
        isSending = true
        defer { isSending = false }
        let ok: Bool
        if name.isEmpty {
            do {
                _ = try await api.generateTitle(id, locale: locale)
                ok = true
            } catch {
                self.error = error.localizedDescription
                ok = false
            }
        } else {
            ok = await rename(conversation: id, to: name)
        }
        guard ok else { return false }
        if draft.trimmingCharacters(in: .whitespacesAndNewlines) == name || command == nil {
            draft = ""
        }
        if isRenameCommand {
            command = nil
        }
        await open(id)
        if let list = try? await read(ConversationList.self, listPath, keepingAs: listCacheName) {
            conversations = list.conversations
            titleOverrides = [:]
        }
        return true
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

    func pick(model: String) async {
        guard let id = detail?.conversation.id else {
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

    /// The ring card's switch: the agent's idle compaction, saved at once, back when refused.
    func setIdleCompact(_ on: Bool) async {
        let before = chatSettings
        chatSettings = ChatAgentSettings(instructions: before?.instructions, idleCompact: on)
        do {
            try await api.saveIdleCompact(on)
        } catch {
            chatSettings = before
            self.error = error.localizedDescription
        }
    }

    /// The ring card's *Compact now*: `/compact` as the composer would send it, the draft
    /// and the chips left as they are.
    func compactNow(locale: String) async {
        guard let id = detail?.conversation.id, liveTurnID == nil, !isSending, detail?.conversation.compactable == true else { return }
        isSending = true
        defer { isSending = false }
        do {
            let message = OutgoingMessage(text: "", selection: nil, attachments: [], library: nil, locale: locale, command: ComposerRules.compactCommand)
            let _: JSONValue = try await api.send("POST", "/api/conversations/\(id)/messages", json: message)
            await open(id)
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: The stream

    /// Reads the open conversation's events: the replay from the last id held, then the
    /// live tail while a turn is unfinished, reconnecting after a drop with a wait that
    /// doubles up to 30 s. The caller runs this only while the view shows.
    func stream() async {
        guard let id = detail?.conversation.id else { return }
        var wait = 1.0
        repeat {
            var ended = false
            do {
                for try await event in api.events("/api/conversations/\(id)/events", after: lastEventID) {
                    if receive(event) {
                        ended = true
                    }
                    wait = 1
                }
                // A New Chat or another conversation opened while the replay arrived: the
                // record read now would put the conversation left back on the screen.
                guard !Task.isCancelled, detail?.conversation.id == id else { return }
                // The server ends the stream once no turn is unfinished: the record has it.
                if ended || liveTurnID != nil {
                    await open(id)
                    onTurnEnd()
                    await refreshStatus()
                }
                if liveTurnID == nil {
                    return
                }
            } catch {
                if Task.isCancelled || error is SignedOutError {
                    return
                }
            }
            if liveTurnID != nil {
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 30)
            }
        } while liveTurnID != nil && !Task.isCancelled
    }

    /// Applies one frame. True when it ended a turn the record still lists unfinished.
    @discardableResult
    func receive(_ event: SSEEvent) -> Bool {
        if let id = event.id.flatMap(Int.init) {
            // An event already held is not applied twice, whatever a reconnect replays.
            guard id > lastEventID else { return false }
            lastEventID = id
        }
        guard let data = try? JSONDecoder().decode(JSONValue.self, from: Data(event.data.utf8)), data["turn_id"]?.string != nil else {
            return false
        }
        let frame = ChatEvent(event: event.event, data: data)
        events.append(frame)
        switch frame.event {
        case "edit":
            scheduleChange()
        case "tool_result":
            let name = data["name"]?.string
            let filed = name == "convert_file" || (name == "download_file" && data["is_error"]?.bool != true)
            if filed || data["library"].map({ !$0.isNull }) == true {
                scheduleChange()
            }
        case "tool_use" where frame.parent == nil && data["name"]?.string == "subagent":
            if let id = data["id"]?.string, subagentStarts[id] == nil {
                subagentStarts[id] = Date()
            }
        case "memory":
            applyMemoryEvent(frame)
        default:
            break
        }
        if frame.isTurnEnd, let turnID = frame.turnID {
            // No record open, after a New Chat: there is nothing to read again.
            return detail?.turns.contains { $0.id == turnID && $0.finishedAt == nil } ?? false
        }
        return false
    }

    private func scheduleChange() {
        guard !changeScheduled else { return }
        changeScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: self?.changeDelay ?? .zero)
            guard let self else { return }
            changeScheduled = false
            onChange()
        }
    }

    /// The memories as a `memory` event leaves them, at once, and read again after.
    private func applyMemoryEvent(_ frame: ChatEvent) {
        guard let line = ChatThread.memoryLines([frame]).first else { return }
        if var list = memories {
            let snapshot = line.memory
            switch line.action {
            case .saved where !list.contains(where: { $0.id == snapshot.id }):
                list.append(ChatMemory(id: snapshot.id, kind: snapshot.kind, text: snapshot.text, documentID: snapshot.documentID, pinned: snapshot.pinned, sourceRef: line.toolUseID))
            case .updated:
                list = list.map { row in
                    row.id == snapshot.id
                        ? ChatMemory(id: row.id, kind: snapshot.kind, text: snapshot.text, documentID: snapshot.documentID, documentName: row.documentName, pinned: row.pinned, conversationTitle: row.conversationTitle, sourceRef: row.sourceRef)
                        : row
                }
            case .forgotten:
                list.removeAll { $0.id == snapshot.id }
            default:
                break
            }
            memories = list
        }
        guard !memoriesScheduled else { return }
        memoriesScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self else { return }
            memoriesScheduled = false
            await loadMemories()
        }
    }

    /// Reads the open conversation again around the idle compaction window, while no turn
    /// runs and the switch is on (docs/ios-agent.md § The model pill and the context ring).
    func watchIdleCompaction() async {
        while !Task.isCancelled {
            guard liveTurnID == nil, chatSettings?.idleCompact != false, let conversation = detail?.conversation,
                  let warm = conversation.cacheWarmUntil else { return }
            let lead = TimeInterval(me?.limits.idleCompactLeadSeconds ?? 360)
            let now = Date()
            if now > warm.addingTimeInterval(60) {
                return
            }
            let opensAt = warm.addingTimeInterval(-lead + 5)
            let delay = opensAt > now ? opensAt.timeIntervalSince(now) : 60
            try? await Task.sleep(for: .seconds(delay))
            if Task.isCancelled {
                return
            }
            await open(conversation.id)
        }
    }

    // MARK: Cards and lines

    /// Revert, or Apply again: reverts the commit the card's state names, which makes a new
    /// one the next press reverts in turn. A document's route, after the turn.
    func toggle(_ card: EditCard) async {
        guard case .document(let documentID) = scope, liveTurnID == nil else { return }
        let state = cardStates[card.toolUseID] ?? CardState()
        guard let target = state.target(for: card), !state.pending else { return }
        var pending = state
        pending.pending = true
        cardStates[card.toolUseID] = pending
        cardError = nil
        do {
            let made = try await api.revert(document: documentID, commit: target)
            cardStates[card.toolUseID] = state.toggled(made: made)
            onChange()
        } catch {
            cardStates[card.toolUseID] = state
            cardError = error.localizedDescription
        }
    }

    /// Takes a library tool's step back with its undo record, as it came. A refusal is said
    /// under the step, which offers no Undo again.
    func undo(toolID: String, step: JSONValue) async {
        guard !undoPending.contains(toolID), !undone.contains(toolID), undoErrors[toolID] == nil else { return }
        undoPending.insert(toolID)
        defer { undoPending.remove(toolID) }
        do {
            let _: Organized = try await api.send("POST", "/v1/library/undo", json: ["step": step])
            undone.insert(toolID)
            onChange()
        } catch {
            undoErrors[toolID] = error.localizedDescription
        }
    }

    /// A memory line's action, by the state its memory is in now.
    func act(on line: MemoryLine) async {
        guard !memoryPending.contains(line.toolUseID) else { return }
        let state = ChatThread.memoryLineState(line, memories: memories, undoneHere: memoryUndone.contains(line.toolUseID))
        memoryPending.insert(line.toolUseID)
        defer { memoryPending.remove(line.toolUseID) }
        let conversationID = detail?.conversation.id
        do {
            switch state {
            case .saved(let row):
                try await api.deleteMemory(row.id)
                memoryUndone.insert(line.toolUseID)
            case .unsaved, .removed, .forgotten:
                try await api.createMemory(line.memory, conversationID: conversationID, sourceRef: line.toolUseID)
                memoryUndone.remove(line.toolUseID)
            case .updated(let row):
                guard let previous = line.previous else { return }
                try await api.updateMemory(row.id, to: previous)
            case .reverted(let row):
                try await api.updateMemory(row.id, to: line.memory)
            case .restored(let row):
                try await api.deleteMemory(row.id)
            case .loading, .elsewhere, .changed:
                return
            }
        } catch {
            self.error = error.localizedDescription
        }
        await loadMemories()
    }

    // MARK: Editing a sent message, versions

    func beginEdit(_ message: UserMessage) {
        editingMessageID = message.messageID
        editText = message.text
        editError = nil
    }

    func cancelEdit() {
        editingMessageID = nil
        editError = nil
    }

    func canSaveEdit(_ message: UserMessage) -> Bool {
        !isSavingEdit && liveTurnID == nil
            && (!editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || message.command != nil || !message.attachments.isEmpty)
    }

    /// Sends the message again with the new text, as a version of it; the record then shows
    /// the new branch and its turn is followed as a send's. A refusal keeps the editor open.
    @discardableResult
    func saveEdit(_ message: UserMessage, locale: String) async -> Bool {
        guard let id = detail?.conversation.id, canSaveEdit(message) else { return false }
        isSavingEdit = true
        editError = nil
        defer { isSavingEdit = false }
        do {
            _ = try await api.editMessage(conversation: id, message: message.messageID, text: editText, locale: locale)
            editingMessageID = nil
            resetEvents()
            await open(id)
            return true
        } catch {
            editError = error.localizedDescription
            return false
        }
    }

    /// The pager: shows another version of a message, down to the newest turn under it.
    func showVersion(_ turnID: String) async {
        guard let id = detail?.conversation.id, liveTurnID == nil else { return }
        do {
            _ = try await api.updateConversation(id, "version", turnID)
            resetEvents()
            await open(id)
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Conversations

    /// Renames a conversation: the new title shows at once, the server's cleaned one when it
    /// answers, and the old one comes back when it is refused. A blank name changes nothing.
    @discardableResult
    func rename(conversation id: Int, to name: String) async -> Bool {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        let before = titleOverrides[id]
        titleOverrides[id] = title
        do {
            let renamed = try await api.updateConversation(id, "title", title)
            titleOverrides[id] = renamed.title ?? title
            return true
        } catch {
            titleOverrides[id] = before
            self.error = String(localized: "agent.rename.failed \(error.localizedDescription)", table: "Core")
            return false
        }
    }

    /// Deletes a conversation; the open one gives way to the first left, or a new one.
    func delete(conversation id: Int) async {
        do {
            try await api.deleteConversation(id)
        } catch let refusal as APIError where refusal.status == 409 {
            error = String(localized: "agent.delete.busy", table: "Core")
            return
        } catch {
            self.error = error.localizedDescription
            return
        }
        conversations.removeAll { $0.id == id }
        if let userID {
            caches.remove(Self.detailCacheName(id), userID: userID)
        }
        if detail?.conversation.id == id {
            if let next = conversations.first {
                await open(next.id)
            } else {
                startNew()
            }
        }
        if let list = try? await read(ConversationList.self, listPath, keepingAs: listCacheName) {
            conversations = list.conversations
        }
    }

    // MARK: Attachments

    func attach(_ picked: PickedFile, limits: Me.Limits) async {
        defer { try? FileManager.default.removeItem(at: picked.url) }
        guard attachments.count + attaching < limits.attachmentsPerMessage else {
            error = String(localized: "agent.attach.too_many \(limits.attachmentsPerMessage)", table: "Core")
            return
        }
        guard limits.attachmentExtensions.contains(".\(picked.url.pathExtension.lowercased())") else {
            error = String(localized: "agent.attach.unsupported", table: "Core")
            return
        }
        let size = (try? picked.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= limits.attachmentMaxBytes else {
            error = String(localized: "upload.too_large \(Int64(limits.attachmentMaxBytes).formatted(.byteCount(style: .file)))", table: "Core")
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
