import SwiftUI

/// A document in the main window's content (docs/mac.md § Windows and menus, *A document*):
/// Back and Forward walk the window's history around it.
struct DocumentScreen: View {
    @Environment(WindowState.self) private var state
    let documentID: Int
    let library: LibraryModel
    /// A test's own models; the screen makes them from the row otherwise.
    var models: DocumentModels?

    var body: some View {
        DocumentView(documentID: documentID, library: library, state: state, models: models)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    ControlGroup {
                        Button("menu.back", systemImage: "chevron.left") { state.back() }
                            .disabled(!state.canGoBack)
                        Button("menu.forward", systemImage: "chevron.right") { state.forward() }
                            .disabled(!state.canGoForward)
                    }
                    .controlGroupStyle(.navigation)
                }
            }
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
/// holds it.
struct DocumentView: View {
    let documentID: Int
    let library: LibraryModel
    let state: WindowState
    @Environment(AppModel.self) private var app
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
                ContentUnavailableView("document.gone", systemImage: "doc.questionmark")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
            } else if let models {
                OpenDocumentView(model: models.document, editor: models.editor, library: library, state: state)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
            }
        }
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
}
