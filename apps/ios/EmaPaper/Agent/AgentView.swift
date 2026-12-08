import SwiftUI
import UniformTypeIdentifiers

/// The conversation: messages, tool calls collapsed to one line each, the composer, Stop
/// while a turn runs, the model menu and the thread list (docs/ios.md § Screens, *Agent*).
struct AgentView: View {
    let scope: AgentScope
    /// The passage selected in the document view, which the next message carries.
    let selection: String?
    /// The agent changed what the screen behind shows.
    var onChange: () -> Void = {}
    /// A link of the agent's to a folder or a document of the library.
    var onOpen: (FilesRoute) -> Void = { _ in }
    /// A message went out, with the selection if there was one.
    var onSent: () -> Void = {}
    let onClose: () -> Void
    var isSheet = true
    /// The Agent tab's own screen: its bar is the tab's stack's, with the history at its
    /// left and a new conversation at its right, and the tab bar stays.
    var isTab = false
    @Environment(AppModel.self) private var app
    @State private var model: AgentModel?

    var body: some View {
        Group {
            if isSheet {
                NavigationStack {
                    conversation
                        .navigationTitle("agent.title")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("action.close", systemImage: "xmark", action: onClose)
                            }
                        }
                }
            } else if isTab {
                conversation
                    .navigationTitle(model?.detail?.conversation.title.flatMap { $0.isEmpty ? nil : Text($0) } ?? Text("agent.title"))
                    .navigationBarTitleDisplayMode(.inline)
            } else {
                // A column has no bar of its own: its controls join its host's, which
                // keeps its title and closes the column with the button that opened it.
                conversation
            }
        }
        // Made once: a tab switch away and back reads the lists again and keeps the
        // conversation and the draft.
        .task(id: scope) {
            if let model, model.scope == scope {
                await model.load()
                return
            }
            let made = AgentModel(scope: scope, api: app.api, caches: app.caches, userID: { [weak app] in app?.library?.userID })
            made.onChange = onChange
            model = made
            await made.load()
        }
    }
}

extension AgentView {
    @ViewBuilder private var conversation: some View {
        if let model {
            ConversationView(model: model, scope: scope, selection: selection, onOpen: onOpen, onSent: onSent, isTab: isTab)
        } else {
            ProgressView()
        }
    }
}

private struct ConversationView: View {
    @Bindable var model: AgentModel
    let scope: AgentScope
    let selection: String?
    let onOpen: (FilesRoute) -> Void
    let onSent: () -> Void
    /// The history is a sheet from the bar's left, rather than the bar's menu.
    let isTab: Bool
    @Environment(AppModel.self) private var app
    @State private var source: FileSource?
    @State private var link: URL?
    @State private var showsHistory = false
    /// The draft has the keyboard. A tap or a drag on the thread puts it away, so the tab
    /// bar it covers comes back.
    @FocusState private var composing: Bool

    /// The selection as a message may carry it: a document's, and within the server's cap.
    private var passage: String? {
        guard case .document = scope, let selection, let limits = app.me?.limits, selection.count <= limits.selectionMaxChars else {
            return nil
        }
        return selection
    }

    /// The rows that close a finished turn's answer: an agent's message with no other after
    /// it before the reader's next one. Copy and Share go under them, as in Claude's app.
    private var answerEnds: Set<String> {
        let items = model.items
        var ends: Set<String> = []
        var lastAnswer: String?
        for item in items {
            switch item.kind {
            case .assistant: lastAnswer = item.id
            case .user:
                if let lastAnswer { ends.insert(lastAnswer) }
                lastAnswer = nil
            default: break
            }
        }
        if let lastAnswer, model.liveTurnID == nil, !model.isSending {
            ends.insert(lastAnswer)
        }
        return ends
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                let ends = answerEnds
                ForEach(model.items) { item in
                    ThreadRow(item: item, model: model, scope: scope, endsAnswer: ends.contains(item.id), onLink: open)
                }
                if model.liveTurnID != nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !model.items.isEmpty {
                    Text("agent.disclaimer")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical)
        }
        .defaultScrollAnchor(.bottom)
        // Any drag on the thread puts the keyboard away, as in Claude's app: waiting for the
        // finger to reach the keyboard left the reader with no way back to the tab bar.
        .scrollDismissesKeyboard(.immediately)
        .overlay {
            if model.items.isEmpty && !model.isLoading {
                if model.loadFailed {
                    // Nothing was read and nothing kept: not the same as no conversations.
                    ContentUnavailableView {
                        Label("error.title", systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("action.retry") { Task { await model.load() } }
                    }
                } else {
                    ContentUnavailableView(
                        "agent.empty", systemImage: "sparkles",
                        description: scope.isLibrary ? Text("agent.empty.library") : Text("agent.empty.document")
                    )
                    // A drag or a tap on the empty state reaches the scroll view under it,
                    // which puts the keyboard away.
                    .allowsHitTesting(false)
                }
            }
        }
        // Beside the rows' own buttons and links and the overlay's Retry, which still act on
        // the same tap. The drag is for a thread too short to scroll, where the scroll view
        // reports none.
        .simultaneousGesture(TapGesture().onEnded { composing = false })
        .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { drag in
            if abs(drag.translation.height) > 12 { composing = false }
        })
        .refreshable { await model.load() }
        .safeAreaBar(edge: .bottom) { Composer(model: model, passage: passage, source: $source, composing: $composing, onSent: onSent) }
        .toolbar {
            if isTab {
                ToolbarItem(placement: .topBarLeading) {
                    Button("agent.history", systemImage: "line.3.horizontal") { showsHistory = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("agent.new", systemImage: "square.and.pencil") { model.startNew() }
                        .disabled(model.detail == nil)
                }
            } else {
                ToolbarItem(placement: .primaryAction) {
                    Menu("agent.threads", systemImage: "list.bullet") {
                        Button("agent.new", systemImage: "square.and.pencil") { model.startNew() }
                        Section {
                            ForEach(model.conversations) { conversation in
                                Button {
                                    Task { await model.open(conversation.id) }
                                } label: {
                                    if conversation.id == model.detail?.conversation.id {
                                        Label(title(conversation), systemImage: "checkmark")
                                    } else {
                                        Text(title(conversation))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showsHistory) {
            ConversationHistory(model: model) { id in
                showsHistory = false
                Task { await model.open(id) }
            }
        }
        .filePickers(
            source: $source,
            contentTypes: (app.me?.limits.attachmentExtensions ?? []).compactMap { UTType(filenameExtension: String($0.dropFirst())) },
            onPick: { picked in
                guard let limits = app.me?.limits else { return }
                Task { await model.attach(picked, limits: limits) }
            },
            onError: { model.error = $0 }
        )
        .sheet(item: Binding(get: { link.map(DocumentLink.init) }, set: { link = $0?.url })) { target in
            SafariView(url: target.url).ignoresSafeArea()
        }
        .alert("error.title", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("action.ok", role: .cancel) {}
        } message: {
            Text(model.error ?? "")
        }
        // The stream is open only while this view shows and a turn is unfinished.
        .task(id: StreamKey(conversation: model.detail?.conversation.id, turn: model.liveTurnID)) {
            await model.stream()
        }
    }

    private struct StreamKey: Equatable {
        let conversation: Int?
        let turn: String?
    }

    private struct DocumentLink: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private func title(_ conversation: Conversation) -> String {
        conversation.title.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "agent.untitled")
    }

    /// A web link opens in Safari's view. A link to the library, which the agent writes as
    /// `/files?folder=<id>` or `/files?document=<id>`, opens the folder or the document.
    private func open(_ url: URL) {
        if url.scheme == "https" || url.scheme == "http" {
            link = url
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard url.scheme == ReaderURL.scheme, url.path() == "/files" else { return }
        if let id = query.first(where: { $0.name == "document" })?.value.flatMap(Int.init) {
            onOpen(.document(id))
        } else if let id = query.first(where: { $0.name == "folder" })?.value.flatMap(Int.init) {
            onOpen(.folder(id))
        }
    }
}

/// The composer: the credits once they run low, the selection, the attachments, then one
/// rounded field holding the draft, Attach, the model chip and Send or Stop, as Claude's
/// app has it. A view of its own, so typing redraws it and not the thread.
private struct Composer: View {
    @Bindable var model: AgentModel
    let passage: String?
    @Binding var source: FileSource?
    var composing: FocusState<Bool>.Binding
    let onSent: () -> Void
    @Environment(AppModel.self) private var app
    @State private var showsAIConsent = false
    @State private var showsModels = false

    /// The model the next turn runs on, by the catalog's name for it where it gives one:
    /// the conversation's, the reader's pick, or the agent's saved model. With none the
    /// server chooses, and the chip says so rather than guess which.
    private var modelName: String {
        guard let id = model.modelID else {
            return String(localized: "agent.model.default")
        }
        return model.models.first { $0.id == id }?.name ?? id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The credits show once they are under what a message needs.
            if let me = app.me, me.creditsRemaining < me.chatMinCredits {
                Label("agent.credits_low \(me.creditsRemaining.formatted(.number.precision(.fractionLength(0...2))))", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
            }
            VStack(alignment: .leading, spacing: 10) {
                if let passage {
                    Label {
                        Text(passage).lineLimit(2)
                    } icon: {
                        Image(systemName: "text.quote")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("agent.selection"))
                }
                if !model.attachments.isEmpty || model.attaching > 0 {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(model.attachments) { attachment in
                                HStack(spacing: 4) {
                                    Image(systemName: attachment.kind == "image" ? "photo" : "doc")
                                    Text(attachment.name).lineLimit(1)
                                    Button("agent.attach.remove", systemImage: "xmark.circle.fill") {
                                        Task { await model.remove(attachment) }
                                    }
                                    .labelStyle(.iconOnly)
                                }
                                .font(.footnote)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.fill.tertiary, in: Capsule())
                            }
                            if model.attaching > 0 {
                                ProgressView()
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                TextField("agent.placeholder", text: $model.draft, axis: .vertical)
                    .focused(composing)
                    .lineLimit(1...6)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                HStack(spacing: 8) {
                    Menu {
                        FileSourceButtons(source: $source)
                    } label: {
                        Image(systemName: "plus")
                            .font(.body.weight(.medium))
                            .frame(width: 36, height: 36)
                            .background(.fill.tertiary, in: Circle())
                    }
                    .accessibilityLabel(Text("agent.attach"))
                    .disabled(app.me == nil)
                    if !model.models.isEmpty || model.turnEffort != nil {
                        // A sheet, as Claude's app has, not a menu: a menu over the keyboard
                        // loses the taps on its rows that overlap the composer.
                        Button {
                            composing.wrappedValue = false
                            showsModels = true
                        } label: {
                            HStack(spacing: 4) {
                                Text(modelName)
                                if let effort = model.turnEffort {
                                    Text(effortName(effort))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(.fill.tertiary, in: Capsule())
                        }
                        .accessibilityLabel(Text("agent.model"))
                        .accessibilityValue(model.turnEffort.map { Text("agent.model.value \(modelName) \(effortName($0))") } ?? Text(modelName))
                    }
                    Spacer(minLength: 0)
                    if model.liveTurnID != nil {
                        Button {
                            Task { await model.stop() }
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.body)
                                .foregroundStyle(Color(uiColor: .systemBackground))
                                .frame(width: 36, height: 36)
                                .background(Color(uiColor: .label), in: Circle())
                        }
                        .accessibilityLabel(Text("agent.stop"))
                    } else {
                        Button {
                            // Nothing goes to a model before the reader agreed to it.
                            guard app.hasAIConsent else {
                                showsAIConsent = true
                                return
                            }
                            Task {
                                if await model.send(selection: passage, locale: Bundle.main.preferredLocalizations.first ?? "en") {
                                    onSent()
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color(uiColor: .systemBackground))
                                .frame(width: 36, height: 36)
                                .background(Color(uiColor: .label), in: Circle())
                        }
                        .accessibilityLabel(Text("agent.send"))
                        .disabled(!model.canSend)
                        .opacity(model.canSend ? 1 : 0.3)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(10)
            // The system's glass, as the bars above it are: no chrome of the app's own.
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .sheet(isPresented: $showsAIConsent) { AIConsentSheet() }
        .sheet(isPresented: $showsModels) { ModelSheet(model: model) }
    }
}

/// The models and the effort, as Claude's app's model sheet has them: the offered models,
/// the current one ticked, and an *Effort* row that opens the five levels.
private struct ModelSheet: View {
    let model: AgentModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !model.models.isEmpty {
                    Section {
                        ForEach(model.models) { offered in
                            Button {
                                Task { await model.pick(model: offered.id) }
                                dismiss()
                            } label: {
                                HStack {
                                    Text(offered.name ?? offered.id)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if offered.id == model.modelID {
                                        Image(systemName: "checkmark").foregroundStyle(.tint)
                                    }
                                }
                            }
                            .tint(.primary)
                            // A move is refused while the conversation answers; the effort
                            // is read at the next turn, so it stays open.
                            .disabled(model.liveTurnID != nil)
                        }
                    }
                }
                if let effort = model.turnEffort {
                    Section {
                        NavigationLink {
                            EffortList(model: model)
                        } label: {
                            LabeledContent {
                                Text(effortName(effort))
                            } label: {
                                Label("agent.effort", systemImage: "gauge.with.dots.needle.50percent")
                            }
                        }
                    }
                }
            }
            .navigationTitle("agent.model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        // Tall enough that the effort row shows under a catalog of six or seven models.
        .presentationDetents([.fraction(0.75), .large])
    }
}

/// The levels the current model takes, the one a turn would ask for ticked; a pick goes
/// back to the models.
private struct EffortList: View {
    let model: AgentModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let current = model.turnEffort ?? ""
        let choices = model.effortChoices
        List(choices.contains(current) || current.isEmpty ? choices : choices + [current], id: \.self) { level in
            Button {
                // The level ticked is the one turns already ask for: picking it saves nothing,
                // so a model that takes fewer levels does not rewrite the reader's.
                if level != current {
                    Task { await model.pick(effort: level) }
                }
                dismiss()
            } label: {
                HStack {
                    Text(effortName(level))
                        .foregroundStyle(.primary)
                    Spacer()
                    if level == current {
                        Image(systemName: "checkmark").foregroundStyle(.tint)
                    }
                }
            }
            .tint(.primary)
        }
        .navigationTitle("agent.effort")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A level's name from the String Catalog; a level the app does not know shows as the
/// server wrote it.
private func effortName(_ level: String) -> String {
    switch level {
    case "low": String(localized: "agent.effort.low")
    case "medium": String(localized: "agent.effort.medium")
    case "high": String(localized: "agent.effort.high")
    case "xhigh": String(localized: "agent.effort.xhigh")
    case "max": String(localized: "agent.effort.max")
    default: level
    }
}

/// The history of the scope's conversations, the newest first: a row opens its conversation
/// in the view the history came from.
private struct ConversationHistory: View {
    let model: AgentModel
    let onPick: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(model.conversations) { conversation in
                Button {
                    onPick(conversation.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            (conversation.title.flatMap { $0.isEmpty ? nil : Text($0) } ?? Text("agent.untitled"))
                                .lineLimit(2)
                                .foregroundStyle(.primary)
                            Text(conversation.updatedAt, format: .relative(presentation: .named))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if conversation.id == model.detail?.conversation.id {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if model.conversations.isEmpty {
                    ContentUnavailableView("agent.history.empty", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .navigationTitle("agent.history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private extension AgentScope {
    var isLibrary: Bool {
        if case .library = self { true } else { false }
    }
}

private struct ThreadRow: View {
    let item: ThreadItem
    let model: AgentModel
    let scope: AgentScope
    /// The last agent message of a finished turn's answer: Copy and Share go under it.
    let endsAnswer: Bool
    let onLink: (URL) -> Void
    @State private var height: CGFloat
    @State private var copied = false

    init(item: ThreadItem, model: AgentModel, scope: AgentScope, endsAnswer: Bool, onLink: @escaping (URL) -> Void) {
        self.item = item
        self.model = model
        self.scope = scope
        self.endsAnswer = endsAnswer
        self.onLink = onLink
        _height = State(initialValue: item.id.hasPrefix("live-") ? 24 : model.heights[item.id] ?? 24)
    }

    var body: some View {
        switch item.kind {
        case .user(let messageID, let text, let selection, let files):
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(Array(files.enumerated()), id: \.offset) { _, file in
                    if let index = file.imageIndex {
                        AttachedImage(model: model, messageID: messageID, index: index, name: file.name)
                    } else {
                        Label(file.name, systemImage: "doc").font(.footnote)
                    }
                }
                if let selection {
                    Label {
                        Text(selection).lineLimit(3)
                    } icon: {
                        Image(systemName: "text.quote")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                if !text.isEmpty {
                    Text(text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        // The reader's own message, as Claude's app draws one.
                        .background(.fill.secondary, in: RoundedRectangle(cornerRadius: 20))
                }
            }
            .padding(.leading, 48)
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant(let markdown):
            VStack(alignment: .leading, spacing: 8) {
                // Drawn by the document view's renderer, as tall as its text.
                ReaderView(
                    markdown: documentID.map { ReaderURL.rewrite(markdown, documentID: $0) } ?? markdown,
                    mode: .message,
                    onHeight: {
                        height = max($0, 1)
                        // A live row's id is reused by the next turn: only a stored one is kept.
                        if !item.id.hasPrefix("live-") {
                            model.heights[item.id] = height
                        }
                    },
                    onLink: onLink
                )
                .frame(height: height)
                if endsAnswer {
                    HStack(spacing: 20) {
                        Button("agent.copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                            UIPasteboard.general.string = markdown
                            copied = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copied = false
                            }
                        }
                        ShareLink(item: markdown) {
                            Label("agent.share", systemImage: "square.and.arrow.up")
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.body)
                    .foregroundStyle(.secondary)
                }
            }
        case .tool(let tool):
            HStack(spacing: 8) {
                switch tool.status {
                case .pending: ProgressView().controlSize(.small)
                case .done: Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
                }
                // What the tool does, in the reader's language; a tool the app does not
                // know keeps the name the server gave it.
                Group {
                    if Self.knownTools.contains(tool.name) {
                        // Joined, not interpolated: an interpolation would be read as a format.
                        Text(LocalizedStringKey("agent.tool." + tool.name)).font(.footnote)
                    } else {
                        Text(verbatim: tool.name).font(.footnote.monospaced())
                    }
                }
                .foregroundStyle(.secondary)
                .lineLimit(1)
                Spacer()
                // A library tool's step, taken back with the record it came with.
                if let step = tool.library {
                    if model.undone.contains(item.id) {
                        Text("agent.undone").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Button("action.undo") {
                            Task { await model.undo(toolID: item.id, step: step) }
                        }
                        .font(.footnote)
                    }
                }
            }
        case .outcome(.cancelled):
            Label("agent.stopped", systemImage: "stop.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .outcome(.failed(let error)):
            Label(failure(error), systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }

    private var documentID: Int? {
        if case .document(let id) = scope { id } else { nil }
    }

    /// The tools of docs/chat.md § Tools, each with an `agent.tool.<name>` in the catalog.
    private static let knownTools: Set<String> = [
        "bash", "str_replace_based_edit_tool", "view_page", "view_figure", "skill", "subagent", "memory",
        "web_search", "search_papers", "read_url", "download_file", "convert_file", "insert_image",
        "list_files", "new_folder", "move", "rename", "copy", "trash", "put_back", "new_document",
    ]

    /// The worker's error is written for its log: the thread says what to do instead.
    private func failure(_ error: String) -> LocalizedStringKey {
        switch error {
        case "out_of_credits": "error.insufficient_credits"
        case "storage_full": "error.storage_full"
        default: "agent.failed"
        }
    }
}

/// An image attached to a stored message, asked for by its block's index.
private struct AttachedImage: View {
    let model: AgentModel
    let messageID: Int
    let index: Int
    let name: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 200, maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel(Text(name))
            } else {
                Label(name, systemImage: "photo").font(.footnote)
            }
        }
        .task {
            image = await model.attachedImage(messageID: messageID, index: index).flatMap(UIImage.init(data:))
        }
    }
}

/// Where the Agent shows beside a view: a sheet at a compact width, a column at a regular
/// one (docs/ios.md § Screens). It is built only while it shows.
///
/// The column is laid out here rather than by `inspector`: inside a split view's detail
/// an inspector leaves the detail's bar empty.
struct AgentPresentation<Agent: View>: ViewModifier {
    @Binding var isPresented: Bool
    @ViewBuilder let agent: (_ isSheet: Bool) -> Agent
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content
            if isPresented, sizeClass != .compact {
                Divider()
                agent(false).frame(width: 400)
            }
        }
        .sheet(isPresented: Binding(get: { isPresented && sizeClass == .compact }, set: { isPresented = $0 })) {
            agent(true)
        }
    }
}
