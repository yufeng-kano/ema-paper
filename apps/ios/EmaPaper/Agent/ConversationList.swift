import SwiftUI

/// The scope's conversations, the newest first, the open one ticked, with *New chat*; each
/// row's context menu and swipe hold Rename and Delete (docs/ios-agent.md § Conversations).
struct ConversationHistory: View {
    let model: AgentModel
    let onPick: (Int) -> Void
    let onNew: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: Conversation?
    @State private var typedTitle = ""
    @State private var deleting: Conversation?

    private var titleMax: Int { app.me?.limits.conversationTitleMaxChars ?? 80 }

    private func title(_ conversation: Conversation) -> String {
        model.title(of: conversation) ?? String(localized: "agent.untitled")
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.conversations) { conversation in
                    Button {
                        onPick(conversation.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: title(conversation))
                                    .lineLimit(2)
                                    .foregroundStyle(.primary)
                                Text(conversation.updatedAt, format: .relative(presentation: .named))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if conversation.id == model.conversation?.id {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(title(conversation))
                    .contextMenu { actions(conversation) }
                    .swipeActions(edge: .trailing) {
                        Button("agent.delete", systemImage: "trash", role: .destructive) { deleting = conversation }
                        Button("action.rename", systemImage: "pencil") { startRenaming(conversation) }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if model.conversations.isEmpty {
                    ContentUnavailableView("agent.history.empty", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .navigationTitle("agent.history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.close", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("agent.new", systemImage: "square.and.pencil", action: onNew)
                }
            }
            .alert("agent.rename.title", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("agent.rename.label", text: $typedTitle)
                    .onChange(of: typedTitle) { _, typed in
                        if typed.count > titleMax {
                            typedTitle = String(typed.prefix(titleMax))
                        }
                    }
                Button("action.cancel", role: .cancel) { renaming = nil }
                Button("action.rename") {
                    if let conversation = renaming {
                        let name = typedTitle
                        Task { await model.rename(conversation: conversation.id, to: name) }
                    }
                    renaming = nil
                }
            }
            .confirmationDialog(
                "agent.delete.title",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible,
                presenting: deleting
            ) { conversation in
                Button("agent.delete", role: .destructive) {
                    Task { await model.delete(conversation: conversation.id) }
                }
            } message: { conversation in
                Text(model.scope.isLibrary
                     ? String(localized: "agent.delete.confirm.library \(title(conversation))")
                     : String(localized: "agent.delete.confirm \(title(conversation))"))
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private func actions(_ conversation: Conversation) -> some View {
        Button("action.rename", systemImage: "pencil") { startRenaming(conversation) }
        Button("agent.delete", systemImage: "trash", role: .destructive) { deleting = conversation }
    }

    private func startRenaming(_ conversation: Conversation) {
        typedTitle = model.title(of: conversation) ?? ""
        renaming = conversation
    }
}
