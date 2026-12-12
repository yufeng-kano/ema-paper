import SwiftUI

/// The scope's conversations as a popover under the title (docs/web.md § The agent panel,
/// *Conversations*; docs/ios-agent.md § Conversations): the one continued last first, a
/// check on the open one, *New Conversation* fixed at the foot. The rows are the app's
/// (docs/mac.md § Design, *Rows*): 13 pt, a rounded `RowHover` under the pointer. A row's
/// **⋯**, drawn under the pointer, and its context menu hold Rename, which edits the title
/// in place, and Delete, which asks first.
struct AgentConversationList: View {
    let model: AgentModel
    let onPick: (Int) -> Void
    let onNew: () -> Void
    @Environment(AppModel.self) private var app
    @State private var hovered: Int?
    @State private var renaming: Int?
    @State private var typedTitle = ""
    @FocusState private var renameFocused: Bool
    @State private var deleting: Conversation?

    private var titleMax: Int { app.me?.limits.conversationTitleMaxChars ?? 80 }

    private func title(_ conversation: Conversation) -> String {
        model.title(of: conversation) ?? String(localized: "agent.untitled")
    }

    var body: some View {
        VStack(spacing: 0) {
            if !model.conversations.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.conversations) { conversation in
                            row(conversation)
                        }
                    }
                    .padding(5)
                }
                .frame(maxHeight: 340)
                .fixedSize(horizontal: false, vertical: model.conversations.count < 10)
            } else if model.isLoading {
                Text("agent.loading")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            if model.loadFailed {
                HStack {
                    Text("error.title").foregroundStyle(.secondary)
                    Spacer()
                    Button("action.retry") { Task { await model.load() } }
                        .buttonStyle(.link)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            if !model.conversations.isEmpty || model.loadFailed || model.isLoading {
                Divider()
            }
            Button(action: onNew) {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 15)
                        .accessibilityHidden(true)
                    Text("agent.new")
                        .font(.system(size: 13))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .contentShape(Rectangle())
                .rowHover()
            }
            .buttonStyle(.plain)
            .padding(5)
        }
        .frame(width: 300)
        // The list is read again each time it opens.
        .task { await model.load() }
        .confirmationDialog(
            "agent.delete.title",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { conversation in
            Button("agent.delete", role: .destructive) {
                Task { await model.delete(conversation: conversation.id) }
            }
            Button("action.cancel", role: .cancel) {}
        } message: { conversation in
            Text(model.scope.isLibrary
                 ? String(localized: "agent.delete.confirm.library \(title(conversation))")
                 : String(localized: "agent.delete.confirm \(title(conversation))"))
        }
    }

    /// One line: the check on the open one, the title cut with an ellipsis and whole in its
    /// tooltip, and **⋯** under the pointer; a field while it is renamed.
    private func row(_ conversation: Conversation) -> some View {
        let isOpen = conversation.id == model.conversation?.id
        return HStack(spacing: 6) {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .semibold))
                .opacity(isOpen ? 1 : 0)
                .frame(width: 15)
            if renaming == conversation.id {
                TextField("agent.rename.label", text: $typedTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($renameFocused)
                    .onChange(of: typedTitle) { _, typed in
                        if typed.count > titleMax {
                            typedTitle = String(typed.prefix(titleMax))
                        }
                    }
                    .onSubmit { commitRename(conversation) }
                    .onExitCommand { renaming = nil }
                    .onChange(of: renameFocused) { _, focused in
                        // A click elsewhere keeps what the field holds.
                        if !focused, renaming == conversation.id {
                            commitRename(conversation)
                        }
                    }
            } else {
                Text(verbatim: title(conversation))
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if hovered == conversation.id {
                    Menu {
                        actions(conversation)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel(Text("agent.conversation.more"))
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(hovered == conversation.id ? Color.rowHover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                hovered = conversation.id
            } else if hovered == conversation.id {
                hovered = nil
            }
        }
        .onTapGesture {
            guard renaming != conversation.id else { return }
            onPick(conversation.id)
        }
        .contextMenu { actions(conversation) }
        .help(title(conversation))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private func actions(_ conversation: Conversation) -> some View {
        Button("action.rename") {
            typedTitle = model.title(of: conversation) ?? ""
            renaming = conversation.id
            renameFocused = true
        }
        Button("agent.delete", role: .destructive) { deleting = conversation }
    }

    /// Keeps the typed title; a blank field changes nothing.
    private func commitRename(_ conversation: Conversation) {
        renaming = nil
        let name = typedTitle
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name != model.title(of: conversation) else { return }
        Task { await model.rename(conversation: conversation.id, to: name) }
    }
}
