import SwiftUI

/// The Agent beside the Files list or the document (docs/mac.md § Windows and menus): the
/// library's conversation or the document's (built in its own step).
struct AgentColumn: View {
    let library: LibraryModel
    let state: WindowState

    var body: some View {
        ContentUnavailableView {
            Label("agent.title", systemImage: "bubble.left")
        }
    }
}
