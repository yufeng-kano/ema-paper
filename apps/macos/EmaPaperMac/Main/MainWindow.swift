import SwiftUI

/// The main window (docs/mac.md § Windows and menus): the source-list sidebar, the open
/// folder, the Trash or a document, and the Agent column beside them.
struct MainWindow: View {
    @Environment(AppModel.self) private var app
    let library: LibraryModel
    @State private var state: WindowState
    @State private var columns = NavigationSplitViewVisibility.all
    @Environment(\.undoManager) private var undoManager
    @Environment(\.controlActiveState) private var activeState

    /// `state` is a fresh window's, or a test's place to start from.
    init(library: LibraryModel, state: WindowState = WindowState()) {
        self.library = library
        _state = State(initialValue: state)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar(library: library, state: state)
                .navigationSplitViewColumnWidth(min: 200, ideal: 236, max: 320)
        } detail: {
            content
                .inspector(isPresented: $state.showsAgent) {
                    AgentColumn(library: library, state: state)
                        .inspectorColumnWidth(min: 320, ideal: 380, max: 560)
                }
        }
        .environment(state)
        .focusedSceneValue(\.windowState, state)
        .sheet(isPresented: $state.showsAIConsent, onDismiss: { state.heldAction = nil }) {
            AIConsentSheet {
                state.heldAction?()
                state.heldAction = nil
            }
        }
        // The library's steps go on the window's undo manager: the Edit menu, ⌘Z and ⇧⌘Z.
        .task(id: undoManager.map(ObjectIdentifier.init)) {
            library.undoManager = undoManager
            state.library = library
        }
        .onDisappear { undoManager?.removeAllActions(withTarget: library) }
        // `files?folder=…` and `files?document=…` from outside the app.
        .onOpenURL { url in
            switch FilesAddress(url) {
            case .folder(let id): state.go(.folder(library.folder(id ?? -1) == nil ? nil : id))
            case .document(let id): state.go(.document(id))
            case nil: break
            }
        }
        // The account is read when the window comes to the front, and again until it answers.
        .task(id: activeState == .inactive) {
            guard activeState != .inactive else { return }
            await app.loadMeUntilAnswered()
        }
        .task { await library.loadTrash() }
        // The library is read again every 2 s while any parse or re-convert is on its way.
        .task(id: library.isParsing) {
            await library.load()
            while library.isParsing, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await library.load()
            }
        }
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
