import SwiftUI

/// The main window (docs/mac.md § Windows and menus): the source-list sidebar, the open
/// folder, the Trash or a document, and the Agent column beside them.
struct MainWindow: View {
    @Environment(AppModel.self) private var app
    let library: LibraryModel
    @State private var state: WindowState
    @Environment(\.undoManager) private var undoManager
    @Environment(\.controlActiveState) private var activeState

    /// `state` is a fresh window's, or a test's place to start from.
    init(library: LibraryModel, state: WindowState = WindowState()) {
        self.library = library
        _state = State(initialValue: state)
    }

    var body: some View {
        // The sidebar steps aside for a document (`WindowState.columns`).
        NavigationSplitView(columnVisibility: $state.columns) {
            Sidebar(library: library, state: state)
                .navigationSplitViewColumnWidth(min: 200, ideal: 236, max: 320)
        } detail: {
            content
                .inspector(isPresented: $state.showsAgent) {
                    AgentColumn(library: library, state: state)
                        .inspectorColumnWidth(min: 320, ideal: 380, max: 560)
                }
        }
        .overlay {
            if state.showsSearch {
                SearchPalette(library: library, state: state)
            }
        }
        .environment(state)
        .focusedSceneValue(\.windowState, state)
        .onChange(of: state.place, initial: true) {
            if case .document(let id) = state.place {
                app.noteOpened(id)
            }
        }
        .sheet(isPresented: $state.showsAIConsent, onDismiss: { state.heldAction = nil }) {
            AIConsentSheet {
                state.heldAction?()
                state.heldAction = nil
            }
        }
        // The library's steps go on the undo manager of the main window in front: the Edit
        // menu, ⌘Z and ⇧⌘Z. The windows share the one library, so the key one takes it.
        .task(id: undoManager.map(ObjectIdentifier.init)) {
            if activeState == .key || library.undoManager == nil {
                library.undoManager = undoManager
            }
            state.library = library
        }
        .onChange(of: activeState) {
            if activeState == .key {
                library.undoManager = undoManager
            }
        }
        .onDisappear {
            undoManager?.removeAllActions(withTarget: library)
            if library.undoManager === undoManager {
                library.undoManager = nil
            }
        }
        // `files?folder=…` and `files?document=…` from outside the app.
        .onOpenURL { url in
            if let address = FilesAddress(url) {
                state.open(address, in: library)
            }
        }
        // The account is read when the window comes to the front, and again until it answers.
        .task(id: activeState == .inactive) {
            guard activeState != .inactive else { return }
            await app.loadMeUntilAnswered()
        }
        // Read when the window opens, the Trash with it. The reads every 2 s while a parse is
        // on its way are the app's (`AppModel.pollParses`): a document's own window may
        // outlive this one.
        .task { await library.load() }
    }

    @ViewBuilder
    private var content: some View {
        switch state.place {
        case .folder(let id):
            FilesView(library: library, folderID: id)
                .id(id)
        case .trash:
            TrashView(library: library)
        case .document(let id):
            DocumentScreen(documentID: id, library: library)
                .id(id)
        }
    }
}
