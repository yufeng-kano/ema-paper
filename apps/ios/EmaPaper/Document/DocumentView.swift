#if !targetEnvironment(macCatalyst)
import SafariServices
#endif
import SwiftUI

/// A document: a switch between *Document*, *Notes* and *Original*, and the Agent as a sheet
/// on an iPhone and a column on an iPad (docs/ios.md § Screens).
struct DocumentView: View {
    let library: LibraryModel
    let documentID: Int
    /// Opens a folder or a document the agent linked to.
    var open: (FilesRoute) -> Void = { _ in }
    @Environment(AppModel.self) private var app

    @State private var model: DocumentModel?

    var body: some View {
        Group {
            if let model {
                OpenDocumentView(model: model, library: library, open: open)
            } else if library.library?.documents.contains(where: { $0.id == documentID }) == false {
                ContentUnavailableView("document.gone", systemImage: "doc.questionmark")
            } else {
                ProgressView()
            }
        }
        // Made once, when the row is known: the library's poll re-evaluates this view.
        .task(id: library.library == nil) {
            if model == nil, let document = library.library?.documents.first(where: { $0.id == documentID }) {
                model = DocumentModel(document: document, api: app.api, caches: app.caches, userID: library.userID)
            }
        }
    }
}

enum DocumentPane: String, CaseIterable, Identifiable {
    case document, notes, original
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .document: "document.pane.document"
        case .notes: "document.pane.notes"
        case .original: "document.pane.original"
        }
    }
}

private struct OpenDocumentView: View {
    let model: DocumentModel
    let library: LibraryModel
    let open: (FilesRoute) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The view last shown, kept across documents and launches; empty before the first.
    @AppStorage("document.pane") private var lastPane = ""
    @State private var pane: DocumentPane?
    @State private var showsAgent = false
    @State private var link: LinkTarget?
    /// Whether the reader page has drawn the text: a long document takes the page a moment.
    @State private var isDrawn = false

    struct LinkTarget: Identifiable {
        let url: URL
        var id: URL { url }
    }

    /// The document's row as the library's poll last read it, else as it was opened.
    private var row: Library.Document {
        library.library?.documents.first { $0.id == model.documentID } ?? model.document
    }

    /// The panes this document has: text and notes for a parse that succeeded and a
    /// markdown document, the original where the server keeps one, the bytes for a file.
    /// None while the parse runs: it opens once every page is done, as on the web.
    private var panes: [DocumentPane] {
        if row.isParsing {
            return []
        }
        var panes: [DocumentPane] = model.document.hasText ? [.document, .notes] : []
        if model.document.kind == "file" || model.document.original ?? (model.document.kind != "markdown") {
            panes.append(.original)
        }
        return panes
    }

    /// The pane shown: the one picked, else the one last shown, else `default_view` of
    /// `GET /api/me` the first time (docs/ios.md § Screens, *Document*).
    private var current: DocumentPane? {
        let preferred = pane ?? DocumentPane(rawValue: lastPane) ?? (app.me?.defaultView == "original" ? .original : .document)
        return panes.contains(preferred) ? preferred : panes.first
    }

    var body: some View {
        Group {
            switch current {
            case .document:
                if let markdown = model.markdown {
                    ReaderView(
                        markdown: markdown, mode: .document,
                        onDrawn: { isDrawn = true },
                        onSelection: { model.selectionChanged(to: $0, keepingLast: showsAgent && sizeClass == .compact) },
                        onLink: { url in
                            // Web links only: no other scheme is Safari's to open.
                            if url.scheme == "https" || url.scheme == "http" {
                                link = LinkTarget(url: url)
                            }
                        }
                    )
                    .ignoresSafeArea(edges: .bottom)
                    .overlay {
                        if !isDrawn {
                            ProgressView()
                        }
                    }
                    // The page is made anew each time this view comes back.
                    .onDisappear { isDrawn = false }
                } else {
                    ProgressView()
                }
            case .notes:
                NotesView(model: model)
            case .original:
                OriginalView(model: model)
            case nil:
                // A parse that has no text yet, or failed.
                if !row.isParsing, model.document.status == "failed" {
                    ContentUnavailableView("document.failed", systemImage: "exclamationmark.triangle", description: Text("document.failed.hint"))
                } else {
                    ContentUnavailableView {
                        Label("document.converting", systemImage: "hourglass")
                    } description: {
                        Text("document.converting.hint")
                    } actions: {
                        if let progress = row.progress {
                            ProgressView(value: Double(progress.done), total: Double(progress.total)) {
                                if progress.done < progress.total {
                                    Text("document.progress \(progress.done) \(progress.total)")
                                } else {
                                    Text("files.state.checking")
                                }
                            }
                            .frame(maxWidth: 280)
                        }
                    }
                }
            }
        }
        .navigationTitle(model.document.name)
        .navigationBarTitleDisplayMode(.inline)
        // The bottom bar is the switch between the views here.
        .toolbarVisibility(.hidden, for: .tabBar)
        .toolbar {
            if panes.count > 1 {
                // In the bottom bar, where the title stays visible above it and nothing a
                // view adds to the top bar moves it.
                ToolbarItem(placement: .bottomBar) {
                    Picker("document.pane", selection: Binding(get: { current ?? .document }, set: { pane = $0; lastPane = $0.rawValue })) {
                        ForEach(panes) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                // The segmented control is glass already: the bar adds none around it.
                .sharedBackgroundVisibility(.hidden)
            }
            if model.document.hasText {
                ToolbarItem(placement: .primaryAction) {
                    Button("agent.title", systemImage: "sparkles") { showsAgent.toggle() }
                }
            }
        }
        .modifier(AgentPresentation(isPresented: $showsAgent) { isSheet in
            AgentView(
                scope: .document(id: model.documentID),
                selection: model.selection,
                onChange: { Task { await model.load() } },
                onOpen: { showsAgent = false; open($0) },
                onSent: {
                    // The passage kept under the sheet went with the message.
                    if sizeClass == .compact {
                        model.selection = nil
                    }
                },
                onClose: { showsAgent = false },
                isSheet: isSheet
            )
        })
        // The passage kept under the sheet goes when the sheet does. Beside the column the
        // page's own selection is followed throughout.
        .onChange(of: showsAgent) {
            if !showsAgent, sizeClass == .compact {
                model.selection = nil
            }
        }
        .sheet(item: $link) { target in
            SafariView(url: target.url).ignoresSafeArea()
        }
        .alert("error.title", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("action.ok", role: .cancel) {}
        } message: {
            Text(model.error ?? "")
        }
        .task { await model.load() }
        // The row's state as the library's poll reads it: a parse that finishes opens.
        .onChange(of: library.library?.documents.first { $0.id == model.documentID }?.status) {
            Task { await model.load() }
        }
    }
}

/// A link opens here, never in the document's view.
#if targetEnvironment(macCatalyst)
/// The Mac has no Safari view (docs/mac.md § Platform): the link opens in the default
/// browser, and the sheet that asked for this view closes at once.
struct SafariView: View {
    let url: URL
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .onAppear {
                openURL(url)
                dismiss()
            }
    }
}
#else
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
#endif

/// Plain markdown in a `TextEditor`, saved with `If-Match`.
private struct NotesView: View {
    @Bindable var model: DocumentModel
    @FocusState private var isEditing: Bool

    var body: some View {
        TextEditor(text: $model.notes)
            .font(.body)
            .padding(.horizontal, 12)
            .focused($isEditing)
            // Nothing is typed before the notes are read: a save needs the ETag they came with.
            .disabled(!model.notesAreLoaded)
            .overlay(alignment: .topLeading) {
                if model.notesAreLoaded, model.notes.isEmpty {
                    // Where the editor's own first line starts.
                    Text("notes.placeholder")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 17)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if model.notesFailedToLoad {
                    ContentUnavailableView {
                        Label("notes.load_failed", systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("action.retry") { Task { await model.loadNotes() } }
                    }
                } else if !model.notesAreLoaded {
                    ProgressView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("action.save") { Task { await model.saveNotes() } }
                        .disabled(!model.notesAreLoaded || !model.notesAreDirty || model.isSavingNotes)
                }
                // Puts the keyboard away: it covers the switch between the views.
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("action.done") { isEditing = false }
                }
            }
            .sheet(item: $model.conflict) { conflict in
                NavigationStack {
                    List {
                        Section("notes.conflict.theirs") {
                            Text(conflict.theirs).font(.callout)
                            Button("notes.conflict.use_theirs") {
                                Task { await model.resolve(conflict, keepingMine: false) }
                            }
                        }
                        Section("notes.conflict.mine") {
                            Text(conflict.mine).font(.callout)
                            Button("notes.conflict.keep_mine") {
                                Task { await model.resolve(conflict, keepingMine: true) }
                            }
                        }
                    }
                    .navigationTitle("notes.conflict.title")
                    .navigationBarTitleDisplayMode(.inline)
                }
                .interactiveDismissDisabled()
            }
    }
}
