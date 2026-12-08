import SwiftUI

/// The Agent tab: the conversation read last, with the history at the bar's left and a new
/// conversation at its right, as Claude's app opens (docs/ios.md § Screens, *Agent*).
struct AgentListView: View {
    let library: LibraryModel
    @State private var path: [FilesRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            AgentView(
                scope: .library(folderID: nil), selection: nil,
                onChange: { Task { await library.load() } },
                onOpen: { path.append($0) },
                onClose: {},
                isSheet: false, isTab: true
            )
            .navigationDestination(for: FilesRoute.self) { route in
                switch route {
                case .folder(let id): FolderView(library: library, folderID: id, open: { path.append($0) })
                case .document(let id): DocumentView(library: library, documentID: id, open: { path.append($0) })
                case .trash: TrashView(library: library)
                }
            }
        }
    }
}
