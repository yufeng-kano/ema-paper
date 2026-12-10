import SwiftUI

private func kindTitle(_ kind: String) -> Text {
    switch kind {
    case "term": Text("settings.memory.kind.term")
    case "preference": Text("settings.memory.kind.preference")
    case "about": Text("settings.memory.kind.about")
    case "document": Text("settings.memory.kind.document")
    default: Text(verbatim: kind)
    }
}

private func filterTitle(_ kind: String?) -> LocalizedStringKey {
    switch kind {
    case "term"?: "settings.memory.filter.term"
    case "preference"?: "settings.memory.filter.preference"
    case "about"?: "settings.memory.filter.about"
    case "document"?: "settings.memory.filter.document"
    default: "settings.memory.filter.all"
    }
}

/// The chat agent's memory: the switch, the filter and search, the rows, and Pause and
/// Clear (docs/ios-settings.md § Agent, *Memory*).
struct SettingsMemorySections: View {
    let memories: MemoriesModel
    let agents: AgentSettingsModel
    let maxChars: Int?
    @State private var editing: SettingsMemoryEditing?
    @State private var deleting: MemoryItem?
    @State private var confirmsClear = false

    private var paused: Bool { agents.agent("chat")?.settings.memoryPaused ?? false }

    var body: some View {
        @Bindable var memories = memories
        Section {
            SettingsAgentToggle(model: agents, agentName: "chat", field: "memory_auto", keyPath: \.memoryAuto, title: "settings.memory.auto")
            if paused {
                Label("settings.memory.paused", systemImage: "pause.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach([nil] + MemoryItem.kinds.map(Optional.some), id: \.self) { kind in
                        Toggle(isOn: Binding(
                            get: { memories.filter == kind },
                            set: { if $0 { memories.filter = kind } }
                        )) {
                            HStack(spacing: 4) {
                                Text(filterTitle(kind))
                                Text(verbatim: memories.count(of: kind).formatted())
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.button)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("settings.memory.search", text: $memories.search)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
            }
            let shown = memories.shown
            if shown.isEmpty, memories.hasLoaded {
                Text(memories.memories.isEmpty ? LocalizedStringKey("settings.memory.empty") : LocalizedStringKey("settings.memory.no_match"))
                    .foregroundStyle(.secondary)
            }
            ForEach(shown) { item in
                MemoryRow(item: item)
                    .opacity(paused ? 0.5 : 1)
                    .swipeActions(edge: .trailing) {
                        Button("settings.memory.delete", role: .destructive) { deleting = item }
                        Button("settings.memory.edit") { editing = .existing(item) }
                    }
                    .swipeActions(edge: .leading) {
                        pinButton(item).tint(.orange)
                    }
                    .contextMenu {
                        pinButton(item)
                        Button("settings.memory.edit", systemImage: "pencil") { editing = .existing(item) }
                        Button("settings.memory.delete", systemImage: "trash", role: .destructive) { deleting = item }
                    }
            }
            // The editor and the delete question hang on a row that is always there: a
            // modifier on a section reaches each of its rows.
            Button("settings.memory.add", systemImage: "plus") { editing = .new }
                .sheet(item: $editing) { editing in
                    MemoryEditor(model: memories, editing: editing, maxChars: maxChars)
                }
                .confirmationDialog("settings.memory.delete.title", isPresented: Binding(
                    get: { deleting != nil },
                    set: { if !$0 { deleting = nil } }
                ), titleVisibility: .visible, presenting: deleting) { item in
                    Button("settings.memory.delete", role: .destructive) {
                        Task { await memories.delete(item.id) }
                    }
                    Button("action.cancel", role: .cancel) {}
                } message: { item in
                    Text("settings.memory.delete.message \(item.text)")
                }
        } header: {
            Text("settings.memory")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                SettingsErrorText(message: memories.error)
                Text("settings.memory.description")
                Text("settings.memory.translate_note")
                Text("settings.memory.reference_note")
            }
        }
        Section {
            Button(paused ? LocalizedStringKey("settings.memory.resume") : LocalizedStringKey("settings.memory.pause")) {
                let pause = !paused
                Task { await agents.setBool("chat", "memory_paused", pause, \.memoryPaused) }
            }
            .disabled(agents.agent("chat") == nil)
            Button("settings.memory.clear", role: .destructive) { confirmsClear = true }
                .disabled(memories.memories.isEmpty)
                .confirmationDialog("settings.memory.clear", isPresented: $confirmsClear, titleVisibility: .visible) {
                    Button("settings.memory.clear", role: .destructive) {
                        Task { await memories.clearAll() }
                    }
                    Button("action.cancel", role: .cancel) {}
                } message: {
                    Text("settings.memory.clear.message")
                }
        }
    }

    private func pinButton(_ item: MemoryItem) -> some View {
        Button(item.pinned ? LocalizedStringKey("settings.memory.unpin") : LocalizedStringKey("settings.memory.pin"),
               systemImage: item.pinned ? "pin.slash" : "pin") {
            Task { await memories.setPinned(item.id, !item.pinned) }
        }
    }
}

/// One memory: its kind, its text, its scope, when it changed, where it came from.
private struct MemoryRow: View {
    let item: MemoryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            kindTitle(item.kind)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.fill.tertiary, in: Capsule())
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if item.pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityLabel(Text("settings.memory.pinned"))
                }
                // Inline markdown, as the thread's memory card renders it.
                Text((try? AttributedString(markdown: item.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(item.text))
            }
            Text(verbatim: meta)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var meta: String {
        var parts = [
            item.documentID == nil
                ? String(localized: "settings.memory.scope.all")
                : String(localized: "settings.memory.scope.document \(item.documentName ?? "…")"),
            item.updatedAt.formatted(date: .abbreviated, time: .omitted),
        ]
        if let title = item.conversationTitle {
            parts.append(String(localized: "settings.memory.from \(title)"))
        }
        if item.pinned {
            parts.append(String(localized: "settings.memory.always_loaded"))
        }
        return parts.joined(separator: " · ")
    }
}

enum SettingsMemoryEditing: Identifiable {
    case new
    case existing(MemoryItem)

    var id: String {
        switch self {
        case .new: "new"
        case .existing(let item): "memory-\(item.id)"
        }
    }
}

/// The memory editor: the text, the kind and, for a memory of one document, its scope.
private struct MemoryEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: MemoriesModel
    let editing: SettingsMemoryEditing
    let maxChars: Int?
    @State private var text = ""
    @State private var kind = "preference"
    @State private var everyDocument = false
    @State private var isSaving = false
    @State private var error: String?

    private var existing: MemoryItem? {
        if case .existing(let item) = editing { item } else { nil }
    }

    private var isOver: Bool { maxChars.map { settingsLength(text) > $0 } ?? false }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("settings.memory.text", text: $text, axis: .vertical)
                        .lineLimit(3...10)
                } footer: {
                    HStack(alignment: .top) {
                        SettingsErrorText(message: error)
                        Spacer()
                        SettingsCharCount(count: settingsLength(text), max: maxChars)
                    }
                }
                Section {
                    Picker("settings.memory.kind", selection: $kind) {
                        ForEach(MemoryItem.kinds, id: \.self) { kind in
                            kindTitle(kind).tag(kind)
                        }
                    }
                    if let item = existing, item.documentID != nil {
                        Picker("settings.memory.scope", selection: $everyDocument) {
                            Text("settings.memory.scope.document \(item.documentName ?? "…")").tag(false)
                            Text("settings.memory.scope.all").tag(true)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(existing == nil ? LocalizedStringKey("settings.memory.add") : LocalizedStringKey("settings.memory.edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("action.save") { save() }
                        .disabled(isSaving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isOver)
                }
            }
            .onAppear {
                if let item = existing {
                    text = item.text
                    kind = item.kind
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func save() {
        isSaving = true
        Task {
            let saved: Bool
            if let item = existing {
                saved = await model.edit(item.id, kind: kind, text: text, everyDocument: everyDocument)
            } else {
                saved = await model.add(kind: kind, text: text)
            }
            isSaving = false
            if saved {
                dismiss()
            } else {
                error = model.error
            }
        }
    }
}
