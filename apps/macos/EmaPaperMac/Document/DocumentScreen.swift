import SwiftUI

/// A document in the main window's content (docs/mac.md § Screens, *Document*).
struct DocumentScreen: View {
    @Environment(WindowState.self) private var state
    let documentID: Int
    let library: LibraryModel

    var body: some View {
        DocumentView(documentID: documentID, library: library)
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
                ToolbarItem(placement: .primaryAction) {
                    Button("agent.title", systemImage: "bubble.left") { state.showsAgent.toggle() }
                }
            }
    }
}

/// A document in a window of its own, from *Open in New Window*.
struct DocumentWindow: View {
    let documentID: Int
    let library: LibraryModel

    var body: some View {
        DocumentView(documentID: documentID, library: library)
            .frame(minWidth: 640, minHeight: 480)
    }
}

/// The document itself: its text, notes and original (built in its own step).
struct DocumentView: View {
    let documentID: Int
    let library: LibraryModel

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text(verbatim: library.document(documentID)?.name ?? "")
                .font(.headline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle(library.document(documentID)?.name ?? "")
    }
}
