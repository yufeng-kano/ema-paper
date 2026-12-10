#if !targetEnvironment(macCatalyst)
import SafariServices
#endif
import SwiftUI

/// A document: a switch between *Document*, *Notes* and *Original*, and the Agent as a sheet
/// on an iPhone and a column on an iPad (docs/ios.md § Screens). *Document* and *Notes* are
/// the native editor (docs/ios-editor.md).
struct DocumentView: View {
    let library: LibraryModel
    let documentID: Int
    /// Opens a folder or a document the agent linked to.
    var open: (FilesRoute) -> Void = { _ in }
    /// *Show in original* from the editor: the block's page and, for a figure, its
    /// `yxyx_norm1000` box (empty for any other block). The Originals part takes it; without
    /// it the Original view is opened.
    var onReveal: (@MainActor (_ page: Int, _ box: [Int]) -> Void)?
    @Environment(AppModel.self) private var app

    @State private var model: DocumentModel?
    @State private var editor: EditorModel?

    var body: some View {
        Group {
            if let model, let editor {
                OpenDocumentView(model: model, editor: editor, library: library, open: open, onReveal: onReveal)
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
                editor = EditorModel(documentID: document.id, api: app.api, caches: app.caches, userID: library.userID)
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
    let editor: EditorModel
    let library: LibraryModel
    let open: (FilesRoute) -> Void
    let onReveal: (@MainActor (_ page: Int, _ box: [Int]) -> Void)?
    @AppStorage("editor.notes.beside") private var notesBeside = false
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The view last shown, kept across documents and launches; empty before the first.
    @AppStorage("document.pane") private var lastPane = ""
    @State private var pane: DocumentPane?
    @State private var showsAgent = false
    @State private var link: LinkTarget?
    /// What the editor asked the agent for, until the agent's view takes it.
    @State private var pendingAsk: AgentAsk?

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

    /// What the editor asks of this screen (docs/ios-editor.md § Asking the agent, § Layout).
    private var hooks: EditorHooks {
        var hooks = EditorHooks(imageMaxBytes: app.me?.limits.imageMaxBytes)
        hooks.onAsk = { ask in
            // The agent's view puts it in the composer or sends it (docs/ios-agent.md § Asked
            // from the document).
            pendingAsk = ask
            showsAgent = true
        }
        // *Show in original* is absent on a markdown document.
        if model.document.kind != "markdown" {
            hooks.onReveal = { page, box in
                if let onReveal {
                    onReveal(page, box)
                } else if panes.contains(.original) {
                    // The jump lands in the Original view, with the way back to the text
                    // (docs/ios-originals.md § The jump).
                    let from = current ?? .document
                    pane = .original
                    OriginalController.of(model).reveal(page: page, box: box, back: OriginalController.Back(label: String(localized: "editor.back")) {
                        pane = from
                    })
                }
            }
        }
        return hooks
    }

    var body: some View {
        Group {
            switch current {
            case .document:
                EditorScreen(model: editor, file: .document, hooks: hooks)
            case .notes:
                EditorScreen(model: editor, file: .notes, hooks: hooks)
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
        // The View menu's panes and the Agent, and Find in the Original view (docs/mac.md
        // § The Mac shell).
        .commandTarget(current == .original ? [.showDocument, .showNotes, .showOriginal, .showAgent, .find] : [.showDocument, .showNotes, .showOriginal, .showAgent], isEnabled: { command in
            switch command {
            case .showDocument: panes.contains(.document)
            case .showNotes: panes.contains(.notes)
            case .showOriginal: panes.contains(.original)
            case .showAgent: model.document.hasText
            default: true
            }
        }, perform: { command in
            switch command {
            case .showDocument: pane = .document; lastPane = DocumentPane.document.rawValue
            case .showNotes: pane = .notes; lastPane = DocumentPane.notes.rawValue
            case .showOriginal: pane = .original; lastPane = DocumentPane.original.rawValue
            case .showAgent: showsAgent.toggle()
            case .find: OriginalController.of(model).showFind()
            default: break
            }
        })
        .modifier(AgentPresentation(isPresented: $showsAgent) { isSheet in
            AgentView(
                scope: .document(id: model.documentID),
                selection: model.selection,
                onChange: {
                    Task {
                        await model.load(withText: false)
                        await editor.reload()
                    }
                },
                onOpen: { showsAgent = false; open($0) },
                onSent: {
                    // The passage kept under the sheet went with the message.
                    if sizeClass == .compact {
                        model.selection = nil
                    }
                },
                onClose: { showsAgent = false },
                isSheet: isSheet,
                ask: $pendingAsk,
                sectionMarkdown: { editor.sectionMarkdown($0.id) },
                onSection: { anchor in
                    // An answer's section link opens the text at that section.
                    if panes.contains(.document) {
                        pane = .document
                    }
                    editor.locate(label: "", anchor: anchor, passage: nil)
                }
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
        .task { await model.load(withText: false) }
        // The row's state as the library's poll reads it: a parse that finishes opens.
        .onChange(of: library.library?.documents.first { $0.id == model.documentID }?.status) {
            Task {
                await model.load(withText: false)
                await editor.reload()
            }
        }
        // A locate from the notes, or an excerpt shown from the document, where the other
        // file is another pane.
        .onChange(of: editor.scrollRequest) { _, request in
            guard let request, let current else { return }
            let beside = sizeClass == .regular && notesBeside
            if request.ref.file == .notes, current == .document, !beside {
                pane = .notes
            } else if request.ref.file == .document, current == .notes {
                pane = .document
            }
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

