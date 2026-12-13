import SwiftUI

/// A document in the main window's content (docs/mac.md § Windows and menus, *A document*).
/// Its toolbar's Back and Forward, which walk the window's history around it, are drawn by
/// the document's view, with the rest of the row.
struct DocumentScreen: View {
    @Environment(WindowState.self) private var state
    let documentID: Int
    let library: LibraryModel
    /// A test's own models; the screen makes them from the row otherwise.
    var models: DocumentModels?

    var body: some View {
        DocumentView(documentID: documentID, library: library, state: state, models: models)
    }
}

/// A document in a window of its own, from *Open in New Window* (docs/mac.md § Windows and
/// menus): the same screen, with a window state of its own for the Agent column beside it
/// and the AI notice. It publishes no window state to the menu bar, so Go's history and the
/// library's places stay the main window's; the View menu reaches it through
/// `DocumentCommands`.
struct DocumentWindow: View {
    let documentID: Int
    let library: LibraryModel
    var models: DocumentModels?
    @State private var state: WindowState

    init(documentID: Int, library: LibraryModel, models: DocumentModels? = nil) {
        self.documentID = documentID
        self.library = library
        self.models = models
        let state = WindowState()
        // The Agent column reads the place: this window's is its document.
        state.go(.document(documentID))
        state.isDocumentWindow = true
        _state = State(initialValue: state)
    }

    var body: some View {
        DocumentView(documentID: documentID, library: library, state: state, models: models)
            .inspector(isPresented: $state.showsAgent) {
                AgentColumn(library: library, state: state)
                    .inspectorColumnWidth(min: 320, ideal: 380, max: 560)
            }
            .environment(state)
            .sheet(isPresented: $state.showsAIConsent, onDismiss: { state.heldAction = nil }) {
                AIConsentSheet {
                    state.heldAction?()
                    state.heldAction = nil
                }
            }
            .frame(minWidth: 640, minHeight: 480)
            // The reader's Theme, which the main window's root applies to that window alone.
            .settingsAppearance()
    }
}

/// An open document's two models, made once from its row.
struct DocumentModels {
    let document: DocumentModel
    let editor: EditorModel
}

/// The panes of a document (docs/mac.md § Windows and menus, *A document*).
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

/// The document itself, once its row is known; its empty state once the library no longer
/// holds it. The toolbar is drawn here, not by the window: the open document's; else Back
/// and Forward, and in the gone state the name last known after them and the Agent toggle
/// (docs/mac.md § Windows and menus, *A document*). A document's own window has no Back and
/// Forward.
struct DocumentView: View {
    let documentID: Int
    let library: LibraryModel
    let state: WindowState
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var models: DocumentModels?

    init(documentID: Int, library: LibraryModel, state: WindowState, models: DocumentModels?) {
        self.documentID = documentID
        self.library = library
        self.state = state
        _models = State(initialValue: models)
    }

    var body: some View {
        Group {
            if library.library != nil, library.document(documentID) == nil {
                gone
            } else if let models {
                OpenDocumentView(model: models.document, editor: models.editor, library: library, state: state)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
                    .toolbar { DocumentHistory(state: state) }
            }
        }
        .toolbar(removing: .title)
        // Made once, when the row is known: the library's poll re-evaluates this view.
        .task(id: library.library == nil) {
            if models == nil, let document = library.document(documentID) {
                models = DocumentModels(
                    document: DocumentModel(document: document, api: app.api, caches: app.caches, userID: library.userID),
                    editor: EditorModel(documentID: document.id, api: app.api, caches: app.caches, userID: library.userID)
                )
            }
        }
    }

    /// The document left the library: trashed, or deleted for good. Where to look in the
    /// main window; Close in a document's own window, which has nowhere else to go. The name
    /// last known stays the title (docs/mac.md § Windows and menus, *A document*). The Agent
    /// column stays as it was, holding the Undo of a trash the Agent made: its toggle and
    /// View › Show Agent still show and hide it, in a document's own window too.
    private var gone: some View {
        let name = models?.document.document.name
        return StateSheet(systemImage: "doc.questionmark", title: Text("document.gone"), message: Text("document.gone.hint")) {
            if state.isDocumentWindow {
                Button("action.close") { dismiss() }
            } else {
                Button("document.gone.show_trash") { state.go(.trash) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        // The Window menu's name for it: the name last known, else what happened.
        .navigationTitle(name.map { Text(verbatim: $0) } ?? Text("document.gone"))
        .toolbar {
            DocumentHistory(state: state)
            if let name {
                ToolbarItem(placement: .navigation) {
                    DocumentTitle(name: name, isNotSaved: false)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            // At the toolbar's end, where the open document has it.
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: Bindable(state).showsAgent) {
                    Label("agent.title", systemImage: "bubble.left")
                }
                .help(Text("agent.title"))
            }
        }
        // Every other item waits for a document: no panes, find, zoom or export.
        .focusedSceneValue(\.documentCommands, DocumentCommands(toggleAgent: { state.showsAgent.toggle() }))
    }
}
