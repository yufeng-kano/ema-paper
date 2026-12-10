import SwiftUI
import UniformTypeIdentifiers

/// The conversation: the thread with its step groups and cards, the composer, Stop while a
/// turn runs, the model sheet and the conversation list (docs/ios.md § Screens, *Agent*;
/// docs/ios-agent.md).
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
    /// What the screen behind asks the composer for (docs/ios-agent.md § Asked from the
    /// document). The view handles it once and sets it back to nil.
    var ask: Binding<AgentAsk?> = .constant(nil)
    /// A section's markdown, from its heading to the next heading of the same or a higher
    /// level, for an asked section; nil sends the section without its text.
    var sectionMarkdown: (AgentAsk.Section) -> String? = { _ in nil }
    /// An answer's section or block link: its anchor, for the document to scroll to.
    var onSection: (String) -> Void = { _ in }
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
                    .navigationTitle(model?.conversation.flatMap { model?.title(of: $0) }.map { Text(verbatim: $0) } ?? Text("agent.title"))
                    .navigationBarTitleDisplayMode(.inline)
            } else {
                // A column has no bar of its own: its controls join its host's.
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
            let app = app
            let made = AgentModel(scope: scope, api: app.api, caches: app.caches, userID: { [weak app] in app?.library?.userID })
            made.onChange = onChange
            made.onTurnEnd = { [weak app] in
                Task { await app?.loadMe() }
            }
            made.me = app.me
            model = made
            await made.load()
        }
    }

    @ViewBuilder private var conversation: some View {
        if let model {
            ConversationView(
                model: model, scope: scope, selection: selection, ask: ask, sectionMarkdown: sectionMarkdown,
                onOpen: onOpen, onSection: onSection, onSent: onSent, isTab: isTab
            )
        } else {
            ProgressView()
        }
    }
}

private struct ConversationView: View {
    @Bindable var model: AgentModel
    let scope: AgentScope
    let selection: String?
    let ask: Binding<AgentAsk?>
    let sectionMarkdown: (AgentAsk.Section) -> String?
    let onOpen: (FilesRoute) -> Void
    let onSection: (String) -> Void
    let onSent: () -> Void
    let isTab: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var source: FileSource?
    @State private var link: URL?
    @State private var showsHistory = false
    /// The thread keeps the last line in view while this holds (docs/ios-agent.md
    /// § Following a live turn).
    @State private var following = true
    @State private var position = ScrollPosition(edge: .bottom)
    @FocusState private var composing: Bool

    private var locale: String { Bundle.main.preferredLocalizations.first ?? "en" }

    private var context: ThreadContext {
        ThreadContext(
            model: model, scope: scope, onLink: open, onSection: onSection,
            onExpand: { following = false }, locale: locale
        )
    }

    var body: some View {
        let thread = model.thread
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                let context = context
                ForEach(Array(thread.items.enumerated()), id: \.element.id) { index, item in
                    ThreadRow(item: item, context: context)
                        // What the agent no longer sees, above the latest compaction.
                        .opacity(index < thread.dimBefore ? 0.5 : 1)
                }
                if !thread.items.isEmpty {
                    Text("agent.disclaimer")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollDismissesKeyboard(.immediately)
        // A drag stops the following at once; it resumes when the thread rests at its end.
        .onScrollPhaseChange { _, phase, context in
            if phase == .interacting {
                following = false
            } else if phase == .idle {
                let geometry = context.geometry
                following = geometry.visibleRect.maxY >= geometry.contentSize.height - 32
            }
        }
        // What arrives keeps the last line in view while following.
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
            if following {
                position.scrollTo(edge: .bottom)
            }
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { old, new in
            // The keyboard came up: what stood at the foot stays there.
            if new < old, following {
                position.scrollTo(edge: .bottom)
            }
        }
        .overlay {
            if thread.items.isEmpty && !model.isLoading {
                if model.loadFailed {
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
                    .allowsHitTesting(false)
                }
            }
        }
        .simultaneousGesture(TapGesture().onEnded { composing = false })
        .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { drag in
            if abs(drag.translation.height) > 12 { composing = false }
        })
        .refreshable { await model.load() }
        .safeAreaBar(edge: .bottom) {
            Composer(model: model, source: $source, composing: $composing, locale: locale) {
                follow()
                onSent()
            }
        }
        .toolbar {
            if isTab {
                ToolbarItem(placement: .topBarLeading) {
                    Button("agent.history", systemImage: "line.3.horizontal") { showsHistory = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("agent.new", systemImage: "square.and.pencil") { startNew() }
                        .disabled(model.detail == nil)
                }
            } else {
                ToolbarItem(placement: .primaryAction) {
                    Button("agent.threads", systemImage: "list.bullet") { showsHistory = true }
                }
            }
        }
        .sheet(isPresented: $showsHistory) {
            ConversationHistory(model: model) { id in
                showsHistory = false
                follow()
                Task { await model.open(id) }
            } onNew: {
                showsHistory = false
                startNew()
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
        .sheet(item: Binding(get: { link.map(WebLink.init) }, set: { link = $0?.url })) { target in
            SafariView(url: target.url).ignoresSafeArea()
        }
        .alert("error.title", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("action.ok", role: .cancel) {}
        } message: {
            Text(model.error ?? "")
        }
        // The events of the open conversation: its replay, then its live tail while a turn
        // is unfinished, only while this view shows.
        .task(id: StreamKey(conversation: model.detail?.conversation.id, turn: model.liveTurnID, epoch: model.streamEpoch)) {
            await model.stream()
        }
        // Around the idle compaction window, while nothing runs.
        .task(id: IdleKey(conversation: model.detail?.conversation.id, warm: model.conversation?.cacheWarmUntil, live: model.liveTurnID != nil)) {
            await model.watchIdleCompaction()
        }
        .onChange(of: selection, initial: true) { _, passage in
            model.reading = passage
        }
        .onChange(of: app.me?.creditsRemaining, initial: true) {
            model.me = app.me
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await model.refreshStatus() }
            }
        }
        .onChange(of: model.detail?.conversation.id) { follow() }
        .onChange(of: ask.wrappedValue, initial: true) { _, asked in
            guard let asked else { return }
            ask.wrappedValue = nil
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

    private struct WebLink: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private func follow() {
        following = true
        position.scrollTo(edge: .bottom)
    }

    private func startNew() {
        model.startNew()
        composing = true
    }

    /// An ask from the screen behind: into the composer, or sent at once by its rules.
    private func handle(_ asked: AgentAsk) {
        switch model.apply(asked, sectionMarkdown: sectionMarkdown) {
        case .send:
            // Nothing goes to a model before the reader agreed: the ask waits in the composer.
            guard app.hasAIConsent else {
                composing = true
                return
            }
            Task {
                if await model.send(locale: locale, onlyAsked: true) {
                    follow()
                    onSent()
                }
            }
        case .focus:
            composing = true
        case .keep, .full:
            break
        }
    }

    /// A web link opens in Safari's view. A link to the library, which the agent writes as
    /// `/files?folder=<id>` or `/files?document=<id>`, opens the folder or the document.
    private func open(_ url: URL) {
        if url.scheme == "https" || url.scheme == "http" {
            #if targetEnvironment(macCatalyst)
            UIApplication.shared.open(url)
            #else
            link = url
            #endif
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

/// The models and the effort, as Claude's app's model sheet has them: the offered models,
/// the current one ticked, and an *Effort* row that opens the five levels.
struct ModelSheet: View {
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
func effortName(_ level: String) -> String {
    switch level {
    case "low": String(localized: "agent.effort.low")
    case "medium": String(localized: "agent.effort.medium")
    case "high": String(localized: "agent.effort.high")
    case "xhigh": String(localized: "agent.effort.xhigh")
    case "max": String(localized: "agent.effort.max")
    default: level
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
