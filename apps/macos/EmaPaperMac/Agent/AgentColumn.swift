import SwiftUI

/// What one window's Agent column keeps (docs/web.md § The Files page's Agent card,
/// *Remembered apart from the reader's*). The column's own state is not kept while the
/// inspector is closed, so the models live here, one store per window, and a closed column
/// keeps its conversation, its draft and its attachments.
@MainActor
@Observable
final class AgentStore {
    /// The library's conversations, from the folder open on Files; nil until the column
    /// first shows there.
    var library: AgentModel?
    /// The open document's conversations.
    var document: AgentModel?
    /// The *New Chat* requests already taken (`WindowState.newChatRequest`): one made while
    /// the column was closed is taken when it opens.
    var newChatsTaken = 0

    /// The stores by window, each with its window's state held weakly.
    private static var stores: [ObjectIdentifier: Entry] = [:]

    private struct Entry {
        weak var state: WindowState?
        let store: AgentStore
    }

    /// The store of `state`'s window, made the first time the column asks for it; it goes
    /// with the window: a closed window's store and its models are dropped the next time a
    /// column asks for one.
    static func of(_ state: WindowState) -> AgentStore {
        stores = stores.filter { $0.value.state != nil }
        if let entry = stores[ObjectIdentifier(state)] {
            return entry.store
        }
        let store = AgentStore()
        stores[ObjectIdentifier(state)] = Entry(state: state, store: store)
        return store
    }
}

/// The Agent beside the Files list or the document (docs/mac.md § Windows and menus,
/// § Screens, *Agent*; docs/ios-agent.md): on Files the library's conversations, sent with
/// the open folder, on a document the document's. It stands on the content's white, apart
/// from it by the inspector's hairline, the notes and the agent beside the document
/// (docs/mac.md § Design). Its items are the window toolbar's, over the column.
struct AgentColumn: View {
    @Environment(AppModel.self) private var app
    let library: LibraryModel
    let state: WindowState
    /// The document's ask this column last saw waiting (`WindowState.pendingAsk`).
    @State private var seenAsk: AgentAsk?

    private var store: AgentStore { AgentStore.of(state) }

    /// The conversations the window's place asks for. The Trash keeps the folder the
    /// library's conversations had (docs/web.md § The Files page's Agent card).
    private var wanted: AgentScope {
        switch state.place {
        case .document(let id): .document(id: id)
        case .folder(let id): .library(folderID: id)
        case .trash: store.library?.scope ?? .library(folderID: nil)
        }
    }

    /// The model shown: the document's for its document; the library's for any folder,
    /// including while the one for a newly opened folder loads.
    private var shown: AgentModel? {
        if wanted.isLibrary {
            return store.library
        }
        return store.document?.scope == wanted ? store.document : nil
    }

    /// The library's composer holds what a new folder's model could not take: an
    /// attachment, or a send on its way.
    private var libraryHeld: Bool {
        guard let model = store.library else { return false }
        return !model.attachments.isEmpty || model.attaching > 0 || model.isSending
    }

    var body: some View {
        Group {
            if let model = shown {
                AgentPanel(model: model, library: library, state: state, store: store)
                    .id(ObjectIdentifier(model))
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: wanted) { await take(wanted) }
        // A folder change held back by an attachment goes through once it is sent or removed.
        .onChange(of: libraryHeld) { _, held in
            if !held, wanted.isLibrary, store.library?.scope != wanted {
                Task { await take(wanted) }
            }
        }
        // An ask is the document's that showed when it was made: one not yet taken goes when
        // the window moves, and when the column closes. One made since is the next column's.
        .onChange(of: state.pendingAsk, initial: true) { _, ask in seenAsk = ask }
        .onChange(of: state.place) { state.pendingAsk = nil }
        .onDisappear {
            if state.pendingAsk == seenAsk {
                state.pendingAsk = nil
            }
        }
    }

    /// Makes or reuses the model for `scope` and reads its lists again, as a tab switch
    /// back does on iOS.
    private func take(_ scope: AgentScope) async {
        let store = store
        switch scope {
        case .document:
            if let model = store.document, model.scope == scope {
                await model.load()
                return
            }
            let made = make(scope)
            store.document = made
            await made.load()
        case .library:
            guard let current = store.library else {
                let made = make(scope)
                store.library = made
                await made.load()
                return
            }
            if current.scope == scope {
                await current.load()
                return
            }
            await moveLibrary(from: current, to: scope)
        }
    }

    /// The window opened another folder. The model's folder is fixed, so a model for the
    /// new one takes over the draft, the command, the open conversation, an open edit and
    /// the model picked for a new conversation, once it has read them; the old one shows
    /// meanwhile. Attachments cannot move between models, so while the composer holds any
    /// the old folder stays until they are sent or removed.
    private func moveLibrary(from current: AgentModel, to scope: AgentScope) async {
        guard !libraryHeld else { return }
        let next = make(scope)
        next.expanded = current.expanded
        var opened = current.detail?.conversation.id
        await next.load(opening: opened.map { .conversation($0) } ?? .new)
        // The reader can pick another conversation, or start a new one, on the old model while
        // the new one reads: the new one follows until both show the same.
        while true {
            // A held move runs in a task of its own, which a folder change does not cancel: the
            // window may want yet another folder by now.
            guard !Task.isCancelled, store.library === current, wanted == scope, !libraryHeld else { return }
            let shown = current.detail?.conversation.id
            if shown == opened {
                break
            }
            opened = shown
            if let shown {
                await next.open(shown)
            } else {
                next.startNew()
            }
        }
        // What was typed while the new model read its lists.
        next.draft = current.draft
        next.command = current.command
        next.notice = current.notice
        for case .user(let message) in next.items.map(\.kind) where message.messageID == current.editingMessageID {
            next.beginEdit(message)
            next.editText = current.editText
        }
        store.library = next
        // On the draft alone: on a conversation the pick is the conversation's, saved at once.
        if next.detail == nil, let picked = current.pickedModel {
            await next.pick(model: picked)
        }
    }

    private func make(_ scope: AgentScope) -> AgentModel {
        let made = AgentModel(scope: scope, api: app.api, caches: app.caches, userID: { [weak app] in app?.library?.userID })
        // The state weakly: the store that holds this model must not keep its window's alive.
        made.onChange = { [library, weak state] in
            Task { await library.load() }
            // The document beside, read again when the agent edited it.
            if case .document(let id) = scope, let link = state?.documentLink, link.documentID == id {
                link.reload()
            }
        }
        made.onTurnEnd = { [weak app] in
            Task { await app?.loadMe() }
        }
        made.me = app.me
        // A *New Chat* asked while the column was closed: the draft, set before the first
        // load can show the latest conversation it kept and stream it.
        if state.newChatRequest != store.newChatsTaken {
            store.newChatsTaken = state.newChatRequest
            made.startNew()
        }
        return made
    }
}

/// One scope's conversation in the column: the thread and the composer, and in the window's
/// toolbar the title with the conversation list and *New Conversation* (docs/mac.md
/// § Windows and menus, *The Agent*).
struct AgentPanel: View {
    @Bindable var model: AgentModel
    let library: LibraryModel
    let state: WindowState
    let store: AgentStore
    @Environment(AppModel.self) private var app
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.openWindow) private var openWindow
    @State private var showsList = false
    /// The list opened from the toolbar's overflow menu, where the title has no view to stand
    /// under: it opens from the column instead.
    @State private var showsListFromColumn = false
    /// The title stands in the toolbar; false while the toolbar has sent it to its overflow.
    /// Were it ever false with the title shown, the list would still open, from the column.
    @State private var titleShown = false
    /// Bumped to give the composer's field focus.
    @State private var focusRequest = 0
    /// Bumped to bring the thread to its end and follow it again.
    @State private var followRequest = 0
    @State private var dropTargeted = false

    private var locale: String { Bundle.main.preferredLocalizations.first ?? "en" }

    private var title: String {
        guard let conversation = model.conversation else { return String(localized: "agent.new") }
        return model.title(of: conversation) ?? String(localized: "agent.untitled")
    }

    /// The document beside, when this is its conversation; nil in the library.
    private var documentLink: DocumentLink? {
        guard case .document(let id) = model.scope, let link = state.documentLink, link.documentID == id else { return nil }
        return link
    }

    var body: some View {
        let link = documentLink
        VStack(spacing: 0) {
            AgentThreadView(
                model: model,
                followRequest: followRequest,
                locale: locale,
                afterConsent: afterConsent,
                addToNotes: link.flatMap { $0.hasNotes() ? $0.addToNotes : nil }
            )
            .overlay(alignment: .bottom) {
                if let editor = link?.editor {
                    AgentEditorNotes(editor: editor)
                }
            }
            .popover(isPresented: $showsListFromColumn, attachmentAnchor: .point(.top), arrowEdge: .top) { conversationList }
            AgentComposer(
                model: model,
                library: library,
                focusRequest: focusRequest,
                onSend: { send() },
                onCompact: {
                    afterConsent { Task { await model.compactNow(locale: locale) } }
                }
            )
        }
        .environment(\.openURL, OpenURLAction(handler: open))
        .toolbar { toolbar }
        // Files dropped anywhere on the column are attached; rows of the library carry no
        // bytes and attach nothing.
        .dropDestination(for: LibraryDrop.self) { drops, _ in
            let files = drops.compactMap { drop -> PickedFile? in
                if case .file(let file) = drop { file } else { nil }
            }
            guard !files.isEmpty else { return false }
            model.attachFiles(files, me: app.me)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                dropZone
            }
        }
        // The events of the open conversation: its replay, then its live tail while a turn
        // is unfinished, only while the column shows.
        .task(id: StreamKey(conversation: model.detail?.conversation.id, turn: model.liveTurnID, epoch: model.streamEpoch)) {
            await model.stream()
        }
        // Around the idle compaction window, while nothing runs.
        .task(id: IdleKey(conversation: model.detail?.conversation.id, warm: model.conversation?.cacheWarmUntil, live: model.liveTurnID != nil)) {
            await model.watchIdleCompaction()
        }
        .onChange(of: app.me?.creditsRemaining, initial: true) {
            model.me = app.me
        }
        // The notice's facts are read again when the window comes to the front.
        .onChange(of: activeState) { _, active in
            if active == .key {
                Task { await model.refreshStatus() }
            }
        }
        .onChange(of: model.detail?.conversation.id) { followRequest += 1 }
        // *New Chat* ⌥⌘N, also one made while the column was closed.
        .onChange(of: state.newChatRequest, initial: true) { _, request in
            guard request != store.newChatsTaken else { return }
            store.newChatsTaken = request
            startNew()
        }
        // What a document asked for, once the conversation it goes to has been read: only by
        // the document's own conversations, beside it.
        .onChange(of: AskKey(ask: state.pendingAsk, ready: !model.isLoading), initial: true) { _, key in
            guard let asked = key.ask, key.ready, case .document(let id) = model.scope, state.place == .document(id) else { return }
            state.pendingAsk = nil
            handle(asked)
        }
    }

    private struct StreamKey: Equatable {
        let conversation: Int?
        let turn: String?
        let epoch: Int
    }

    private struct IdleKey: Equatable {
        let conversation: Int?
        let warm: Date?
        let live: Bool
    }

    private struct AskKey: Equatable {
        let ask: AgentAsk?
        let ready: Bool
    }

    // MARK: The toolbar

    /// Declared in the inspector's content: the title with a chevron, which opens the
    /// conversation list, and *New Conversation*. In a document's own window the system
    /// stands them over the column, in the toolbar's part for the inspector. In the main
    /// window, whose inspector is inside the split view's detail, they follow the detail's
    /// own items, the Agent toggle last. The column has no head of its own; the Agent toggle
    /// and View › Show Agent close it. A closed inspector leaves what its content declared in
    /// the toolbar, so the items are there only while the column shows.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if state.showsAgent {
            ToolbarItem {
                // The button's own title, *Conversations*, is what the toolbar's overflow menu
                // lists; the style draws the conversation's title, cut short past 220 pt.
                Button("agent.threads") {
                    if titleShown {
                        showsList.toggle()
                    } else {
                        showsListFromColumn.toggle()
                    }
                }
                .buttonStyle(AgentTitleButtonStyle(title: title))
                .onAppear { titleShown = true }
                .onDisappear { titleShown = false }
                .help(Text("agent.threads"))
                .accessibilityLabel(Text("agent.threads"))
                .accessibilityValue(Text(verbatim: title))
                .popover(isPresented: $showsList, arrowEdge: .bottom) { conversationList }
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible)
            ToolbarItem {
                Button("agent.new", systemImage: "plus.bubble") { startNew() }
                    .help(Text("agent.new"))
            }
        }
    }

    /// The conversations as the title's popover lists them.
    private var conversationList: some View {
        AgentConversationList(model: model) { id in
            showsList = false
            showsListFromColumn = false
            followRequest += 1
            Task { await model.open(id) }
        } onNew: {
            showsList = false
            showsListFromColumn = false
            startNew()
        }
    }

    /// While files are dragged over the column: a dashed accent outline over all of it,
    /// with the kinds it takes and the size cap.
    private var dropZone: some View {
        VStack(spacing: 6) {
            Image(systemName: "paperclip")
                .font(.system(size: 22))
            Text("agent.drop")
                .font(.system(size: 13, weight: .semibold))
            if let limits = app.me?.limits {
                Text("agent.drop.detail \(limits.attachmentExtensions.joined(separator: " ")) \(Int64(limits.attachmentMaxBytes).formatted(.byteCount(style: .file)))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(.tint)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background.opacity(0.9))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
        .padding(8)
        .allowsHitTesting(false)
    }

    // MARK: Actions

    /// The draft (docs/web.md § The agent panel, *Conversations*): the thread closes onto an
    /// empty one and the composer keeps what it holds. Asked while the first load runs (the
    /// column opened by *New Chat*), it also keeps that load from opening the latest.
    private func startNew() {
        model.startNew()
        focusRequest += 1
    }

    /// Sends what the composer holds.
    private func send(onlyAsked: Bool = false) {
        guard model.canSend else { return }
        let model = model
        let locale = locale
        afterConsent {
            Task {
                if await model.send(locale: locale, onlyAsked: onlyAsked) {
                    followRequest += 1
                }
            }
        }
    }

    /// Runs what goes to a model, a send, *Compact now* or an edited message saved, once the
    /// reader agreed to the AI notice, which the window asks first (docs/ios.md § Screens,
    /// *The AI notice*).
    private func afterConsent(_ go: @escaping () -> Void) {
        if app.hasAIConsent {
            go()
        } else {
            state.heldAction = go
            state.showsAIConsent = true
        }
    }

    /// An ask from the document: into the composer, or sent at once by its rules
    /// (docs/ios-agent.md § Asked from the document), a section with its text as the
    /// document beside has it.
    private func handle(_ asked: AgentAsk) {
        let link = documentLink
        switch model.apply(asked, sectionMarkdown: { link?.sectionMarkdown($0) }) {
        case .send:
            // Before the reader agreed, the ask waits in the composer.
            guard app.hasAIConsent else {
                focusRequest += 1
                return
            }
            send(onlyAsked: true)
        case .focus:
            focusRequest += 1
        case .keep, .full:
            break
        }
    }

    /// A link in an answer: the web opens in the browser; `/files?folder=` and
    /// `/files?document=`, the two the agent writes (docs/web.md § The Files page's Agent
    /// card, *Links to the library*), are followed by `follow`.
    private func open(_ url: URL) -> OpenURLAction.Result {
        if url.scheme == "https" || url.scheme == "http" {
            return .systemAction
        }
        if url.scheme == AgentInline.sectionScheme {
            documentLink?.showSection(AgentInline.anchor(ofSection: url))
            return .handled
        }
        guard let place = Self.place(for: url, in: library) else { return .discarded }
        Self.follow(place, from: state) { openWindow(id: "document", value: $0) }
        return .handled
    }

    /// Takes the window where a link of the agent's to the library goes. A document's own
    /// window stays on its document, whose conversations its column shows: another document
    /// opens in a window of its own, as *Open in New Window* does, and a folder, which only
    /// the main window shows, is not followed.
    static func follow(_ place: WindowState.Place, from state: WindowState, openDocument: (Int) -> Void) {
        guard state.isDocumentWindow else {
            state.go(place)
            return
        }
        if case .document(let id) = place, place != state.place {
            openDocument(id)
        }
    }

    /// Where a link of the agent's to the library takes the window, as `MainWindow` opens an
    /// address: a folder the library does not hold is *All Files*. Nil for any other link.
    static func place(for url: URL, in library: LibraryModel) -> WindowState.Place? {
        switch FilesAddress(url) {
        case .folder(let id): .folder(id.flatMap { library.folder($0) == nil ? nil : $0 })
        case .document(let id): .document(id)
        case nil: nil
        }
    }
}

/// The column's title in the toolbar: the conversation's title, semibold and cut short, with a
/// chevron that says it opens the list.
private struct AgentTitleButtonStyle: ButtonStyle {
    let title: String

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: 220, alignment: .leading)
        .contentShape(Rectangle())
        .opacity(configuration.isPressed ? 0.6 : 1)
        // The button's own title, *Conversations*, drawn clear behind the conversation's: with
        // it the toolbar's overflow menu lists the item as *Conversations*; without it, and with
        // only an accessibility label, the menu took the conversation's title
        // (AgentScreenTests.filesWithAgentAtMinimumSize).
        .background { configuration.label.opacity(0) }
    }
}

/// The document's status note, and why its notes failed to save, at the thread's foot while
/// no pane of the text shows them, as on the Original, where *Add to Notes* leaves the pane
/// as it is (docs/mac.md § Windows and menus, *The Agent*): on the pane's pill, as the editor
/// draws them, with the note's Undo.
private struct AgentEditorNotes: View {
    let editor: EditorModel
    @State private var presence = EditorPresence.shared

    var body: some View {
        if !presence.shows(.document, of: editor), !presence.shows(.notes, of: editor) {
            VStack(spacing: 8) {
                if editor.notes.isDirty, let failure = editor.notes.failure {
                    Label {
                        Text(verbatim: failure)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .modifier(PanePill())
                }
                if let note = editor.status {
                    HStack(spacing: 12) {
                        Text(verbatim: note.text)
                        if note.offersUndo, editor.canUndo {
                            Button("editor.status.undo") {
                                Task {
                                    // An open block is written back before the undo, never after.
                                    await editor.close()
                                    await editor.undo()
                                }
                            }
                            .buttonStyle(AgentLinkButtonStyle())
                            .fontWeight(.semibold)
                        }
                    }
                    .modifier(PanePill())
                    .transition(.opacity)
                    .onTapGesture { editor.dismissStatus() }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .animation(.default, value: editor.status)
        }
    }
}

/// A link of the column: the link style, in the accent as every link is (docs/mac.md
/// § Design), where the style alone draws the system's link colour; in the tertiary colour
/// while disabled, which a tint alone would not show.
struct AgentLinkButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(.link)
            .foregroundStyle(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
    }
}

/// A bare icon button of the column: the symbol alone in the secondary colour, the row's
/// hover behind it and the pressed fill while held (docs/mac.md § Design, *Rows*, *Hover
/// and pointer*). The title keeps the button's label for VoiceOver.
struct AgentIconButtonStyle: ButtonStyle {
    /// The square it fills: 24 pt in the composer, smaller under a message and an answer.
    var size: CGFloat = 24
    var symbolSize: CGFloat = 13
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: symbolSize))
            .foregroundStyle(isEnabled ? .secondary : .quaternary)
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            .rowHover(selected: configuration.isPressed)
    }
}
