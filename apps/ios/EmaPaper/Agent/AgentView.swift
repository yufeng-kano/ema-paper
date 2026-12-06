import SwiftUI

enum AgentScope: Hashable {
    case document(id: Int)
    case library(folderID: Int?)
}

struct AgentView: View {
    let scope: AgentScope
    let selection: String?
    let onClose: () -> Void

    var body: some View {
        EmptyView()
    }
}
