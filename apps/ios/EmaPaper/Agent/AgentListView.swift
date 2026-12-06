import SwiftUI

/// The Agent tab: the library's conversations, the newest first, and a new one a tap away
/// (docs/ios.md § Screens, *Agent*).
struct AgentListView: View {
    let library: LibraryModel
    @Environment(AppModel.self) private var app
    @State private var path: [Route] = []
    /// Nil until the list has been read once.
    @State private var conversations: [Conversation]?
    @State private var error: String?

    enum Route: Hashable {
        case thread(AgentOpening)
        /// A folder or a document the agent linked to.
        case files(FilesRoute)
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(conversations ?? []) { conversation in
                        NavigationLink(value: Route.thread(.conversation(conversation.id))) {
                            VStack(alignment: .leading, spacing: 2) {
                                (conversation.title.flatMap { $0.isEmpty ? nil : Text($0) } ?? Text("agent.untitled"))
                                    .lineLimit(2)
                                Text(conversation.updatedAt, format: .relative(presentation: .named))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listSectionSeparator(.hidden, edges: .top)
            }
            .listStyle(.plain)
            .overlay {
                if let conversations {
                    if conversations.isEmpty {
                        ContentUnavailableView {
                            Label("agent.empty", systemImage: "sparkles")
                        } description: {
                            Text("agent.empty.library")
                        } actions: {
                            Button("agent.new") { path.append(.thread(.new)) }
                        }
                    }
                } else if let error {
                    ContentUnavailableView {
                        Label("error.title", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("action.retry") { Task { await load() } }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("agent.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("agent.new", systemImage: "square.and.pencil") { path.append(.thread(.new)) }
                }
            }
            .refreshable { await load() }
            // Read again on the way back from a conversation: it may be new, or renamed.
            .task(id: path.isEmpty) {
                if path.isEmpty {
                    await load()
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .thread(let opening):
                    AgentView(
                        scope: .library(folderID: nil), selection: nil,
                        onChange: { Task { await library.load() } },
                        onOpen: { path.append(.files($0)) },
                        onClose: {},
                        isSheet: false, opening: opening
                    )
                case .files(.folder(let id)): FolderView(library: library, folderID: id, open: { path.append(.files($0)) })
                case .files(.document(let id)): DocumentView(library: library, documentID: id, open: { path.append(.files($0)) })
                case .files(.trash): TrashView(library: library)
                }
            }
        }
    }

    private func load() async {
        do {
            let list: ConversationList = try await app.api.get("/api/library/conversations")
            conversations = list.conversations
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
