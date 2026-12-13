import SwiftUI

/// The scope's conversations as a popover under the title (docs/web.md § The agent panel,
/// *Conversations*; docs/ios-agent.md § Conversations): the one continued last first, a
/// check on the open one, *New Conversation* fixed at the foot. The rows are the app's
/// (docs/mac.md § Design, *Rows*): 13 pt, a rounded `RowHover` on the active row. The
/// pointer and the keys share that one active row: ↑ and ↓, Home and End move between the
/// rows and the foot and bring the row into view, Return opens the active one, and Escape is
/// the popover's own; the pointer never scrolls the list. A row's
/// **⋯**, drawn on the active row, and its context menu hold Rename, which edits the title
/// in place, and Delete, which asks first.
struct AgentConversationList: View {
    let model: AgentModel
    let onPick: (Int) -> Void
    let onNew: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// The row under the pointer or the one the keys reached; none until either picks one.
    @State private var active: Stop?
    @State private var renaming: Int?
    @State private var typedTitle = ""
    @FocusState private var renameFocused: Bool
    /// The list holds the keys while the popover shows, and again once a rename ends.
    @FocusState private var listFocused: Bool
    @State private var deleting: Conversation?

    /// What the keys move between: each row by its conversation, then *New Conversation*.
    enum Stop: Hashable {
        case row(Int)
        case foot
    }

    private var titleMax: Int { app.me?.limits.conversationTitleMaxChars ?? 80 }

    private func title(_ conversation: Conversation) -> String {
        model.title(of: conversation) ?? String(localized: "agent.untitled")
    }

    var body: some View {
        // The keys scroll the list to the row they reach; the pointer never scrolls it.
        ScrollViewReader { proxy in
            content
                .onKeyPress(keys: [.upArrow, .downArrow, .home, .end, .return]) { press in
                    key(press.key, proxy)
                }
        }
    }

    private var content: some View {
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
                        .buttonStyle(AgentLinkButtonStyle())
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
                    Image(systemName: "plus.bubble")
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
                .background(active == .foot ? Color.rowHover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover(.foot, $0) }
            .padding(5)
        }
        .frame(width: 300)
        // The popover's content takes the keys, with no focus ring around all of it.
        .focusable()
        .focusEffectDisabled()
        .focused($listFocused)
        // Escape closes the popover, back to the title; a focused list would take it otherwise.
        .onExitCommand { dismiss() }
        .onAppear { listFocused = true }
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
    /// tooltip, and **⋯** while it is the active row; a field while it is renamed.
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
                    .onExitCommand {
                        renaming = nil
                        listFocused = true
                    }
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
                if active == .row(conversation.id) {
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
        .background(active == .row(conversation.id) ? Color.rowHover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hover(.row(conversation.id), $0) }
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

    /// Keeps the typed title; a blank field changes nothing. The keys go back to the list.
    private func commitRename(_ conversation: Conversation) {
        renaming = nil
        listFocused = true
        let name = typedTitle
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name != model.title(of: conversation) else { return }
        Task { await model.rename(conversation: conversation.id, to: name) }
    }

    /// The pointer makes the row it enters the active one, and leaving it, none. It never
    /// scrolls the list: a row cut at the list's edge stays under the pointer to be clicked.
    private func hover(_ stop: Stop, _ inside: Bool) {
        if inside {
            active = stop
        } else if active == stop {
            active = nil
        }
    }

    /// The web's keys (docs/web.md § The agent panel, *Conversations*): ↓ goes to the next
    /// stop, the first row when none is active; ↑ to the one before, the foot when none is;
    /// Home and End to the first and the last; the row reached comes into view. Return opens
    /// the active row while it is still listed, or starts a conversation on the foot. While a
    /// row is renamed the keys are its field's.
    private func key(_ key: KeyEquivalent, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard renaming == nil else { return .ignored }
        let stops = model.conversations.map { Stop.row($0.id) } + [.foot]
        let at = active.flatMap { stops.firstIndex(of: $0) }
        switch key {
        case .downArrow:
            active = stops[at.map { min($0 + 1, stops.count - 1) } ?? 0]
        case .upArrow:
            active = stops[at.map { max($0 - 1, 0) } ?? stops.count - 1]
        case .home:
            active = stops[0]
        case .end:
            active = .foot
        case .return:
            switch active {
            case .row(let id) where model.conversations.contains(where: { $0.id == id }): onPick(id)
            case .foot: onNew()
            default: return .ignored
            }
            return .handled
        default:
            return .ignored
        }
        // By the conversation's id, which a lazy stack finds before it has built the row.
        if case .row(let id) = active {
            proxy.scrollTo(id)
        }
        return .handled
    }
}
