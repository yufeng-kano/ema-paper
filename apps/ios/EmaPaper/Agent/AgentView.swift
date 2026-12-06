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
    /// The conversation it opens on. One named or new is a screen pushed in the Agent tab:
    /// its bar is the stack's, and the list it came from is the thread list.
    var opening = AgentOpening.latest
    @Environment(AppModel.self) private var app
    @State private var model: AgentModel?

    private var isPushed: Bool { opening != .latest }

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
            } else if isPushed {
                conversation
                    .navigationTitle(model?.detail?.conversation.title.flatMap { $0.isEmpty ? nil : Text($0) } ?? Text("agent.new"))
                    .navigationBarTitleDisplayMode(.inline)
                    // The composer has the bottom of the screen, as in Messages.
                    .toolbarVisibility(.hidden, for: .tabBar)
            } else {
                // A column has no bar of its own: its controls join its host's, which
                // keeps its title and closes the column with the button that opened it.
                conversation
            }
        }
        .task(id: scope) {
            let made = AgentModel(scope: scope, api: app.api)
            made.onChange = onChange
            model = made
            await made.load(opening: opening)
        }
    }
}

extension AgentView {
    @ViewBuilder private var conversation: some View {
        if let model {
            ConversationView(model: model, scope: scope, selection: selection, onOpen: onOpen, onSent: onSent, showsModelName: isSheet || isPushed, showsThreads: !isPushed)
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
    /// Under the bar's title, where the bar is the conversation's own.
    let showsModelName: Bool
    let showsThreads: Bool
    @Environment(AppModel.self) private var app
    @State private var source: FileSource?
    @State private var link: URL?

    /// The model the next turn runs on, by the catalog's name for it where it gives one:
    /// the conversation's, or the reader's pick. With neither the server chooses, and the
    /// bar says so rather than guess which.
    private var modelName: String {
        guard let id = model.modelID else {
            return model.models.isEmpty ? "" : String(localized: "agent.model.default")
        }
        return model.models.first { $0.id == id }?.name ?? id
    }

    /// The selection as a message may carry it: a document's, and within the server's cap.
    private var passage: String? {
        guard case .document = scope, let selection, let limits = app.me?.limits, selection.count <= limits.selectionMaxChars else {
            return nil
        }
        return selection
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(model.items) { item in
                    ThreadRow(item: item, model: model, scope: scope, onLink: open)
                }
                if model.liveTurnID != nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if model.items.isEmpty && !model.isLoading {
                ContentUnavailableView(
                    "agent.empty", systemImage: "sparkles",
                    description: scope.isLibrary ? Text("agent.empty.library") : Text("agent.empty.document")
                )
            }
        }
        .safeAreaBar(edge: .bottom) { Composer(model: model, passage: passage, source: $source, onSent: onSent) }
        // A bar of the conversation's own names the model under its title; a column's bar
        // is its host's.
        .navigationSubtitle(showsModelName ? modelName : "")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !model.models.isEmpty {
                    Menu("agent.model", systemImage: "cpu") {
                        Picker("agent.model", selection: Binding(get: { model.modelID ?? "" }, set: { id in Task { await model.pick(model: id) } })) {
                            ForEach(model.models) { offered in
                                Text(offered.name ?? offered.id).tag(offered.id)
                            }
                        }
                    }
                    // A move is refused while the conversation answers.
                    .disabled(model.liveTurnID != nil)
                }
                if showsThreads {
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

/// The composer: the credits once they run low, the selection, the attachments, the draft,
/// and Send or Stop. A view of its own, so typing redraws it and not the thread.
private struct Composer: View {
    @Bindable var model: AgentModel
    let passage: String?
    @Binding var source: FileSource?
    let onSent: () -> Void
    @Environment(AppModel.self) private var app
    @State private var showsAIConsent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The credits show once they are under what a message needs.
            if let me = app.me, me.creditsRemaining < me.chatMinCredits {
                Label("agent.credits_low \(me.creditsRemaining.formatted(.number.precision(.fractionLength(0...2))))", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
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
                            .background(.quaternary, in: Capsule())
                        }
                        if model.attaching > 0 {
                            ProgressView()
                        }
                    }
                }
            }
            // The system's glass, as the bars above it are: no chrome of the app's own.
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    Menu("agent.attach", systemImage: "paperclip") {
                        FileSourceButtons(source: $source)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .disabled(app.me == nil)
                    TextField("agent.placeholder", text: $model.draft, axis: .vertical)
                        .lineLimit(1...6)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
                    if model.liveTurnID != nil {
                        Button("agent.stop", systemImage: "stop.fill") {
                            Task { await model.stop() }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                    } else {
                        Button("agent.send", systemImage: "arrow.up") {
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
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                        .disabled(!model.canSend)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .sheet(isPresented: $showsAIConsent) { AIConsentSheet() }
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
    let onLink: (URL) -> Void
    @State private var height: CGFloat = 24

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
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        // The reader's own message, as Messages draws one.
                        .background(.blue, in: RoundedRectangle(cornerRadius: 18))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant(let markdown):
            // Drawn by the document view's renderer, as tall as its text.
            ReaderView(
                markdown: documentID.map { ReaderURL.rewrite(markdown, documentID: $0) } ?? markdown,
                mode: .message,
                onHeight: { height = max($0, 1) },
                onLink: onLink
            )
            .frame(height: height)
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
