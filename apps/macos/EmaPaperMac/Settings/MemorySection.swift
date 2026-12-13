import SwiftUI

/// A memory's kind, as its tag and the editor's picker say it.
private func kindTitle(_ kind: String) -> Text {
    switch kind {
    case "term": Text("settings.memory.kind.term")
    case "preference": Text("settings.memory.kind.preference")
    case "about": Text("settings.memory.kind.about")
    case "document": Text("settings.memory.kind.document")
    default: Text(verbatim: kind)
    }
}

/// The chat agent's memory (docs/ios-settings.md § Agent, *Memory*; web.md § The Agent
/// section): the switch, the filter and search, the rows with Pin, Edit and Delete, Add
/// Memory, and Pause and Clear.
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
            SettingsAgentToggle(model: agents, agentName: "chat", field: "memory_auto", keyPath: \.memoryAuto, title: "settings.memory.auto", detail: "settings.memory.description")
            if paused {
                Label("settings.memory.paused", systemImage: "pause.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            // The segmented filter beside the search where both fit, above it where they
            // don't, and a menu where the segments alone are wider than the pane.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    filterPicker.pickerStyle(.segmented).fixedSize()
                    Spacer(minLength: 8)
                    searchField.frame(width: 160)
                }
                VStack(alignment: .leading, spacing: 8) {
                    filterPicker.pickerStyle(.segmented).fixedSize()
                    searchField
                }
                HStack(spacing: 12) {
                    filterPicker.pickerStyle(.menu).fixedSize()
                    Spacer(minLength: 8)
                    searchField.frame(width: 160)
                }
            }
            let shown = memories.shown
            if shown.isEmpty, memories.hasLoaded {
                Text(memories.memories.isEmpty ? LocalizedStringKey("settings.memory.empty") : LocalizedStringKey("settings.memory.no_match"))
                    .foregroundStyle(.secondary)
            }
            ForEach(shown) { item in
                SettingsMemoryRow(item: item) {
                    Task { await memories.setPinned(item.id, !item.pinned) }
                } edit: {
                    editing = .existing(item)
                } delete: {
                    deleting = item
                }
                .opacity(paused ? 0.5 : 1)
            }
            // The editor and the questions hang on a row that is always there: a modifier on
            // a section reaches each of its rows.
            HStack {
                Button("settings.memory.add", systemImage: "plus") { editing = .new }
                Spacer()
                Button(paused ? LocalizedStringKey("settings.memory.resume") : LocalizedStringKey("settings.memory.pause")) {
                    let pause = !paused
                    Task { await agents.setBool("chat", "memory_paused", pause, \.memoryPaused) }
                }
                .disabled(agents.agent("chat") == nil)
                SettingsDestructiveButton(title: "settings.memory.clear") { confirmsClear = true }
                    .disabled(memories.memories.isEmpty)
            }
            .sheet(item: $editing) { editing in
                SettingsMemoryEditor(model: memories, editing: editing, maxChars: maxChars)
            }
            .confirmationDialog("settings.memory.delete.title", isPresented: Binding(
                get: { deleting != nil },
                set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { item in
                Button("settings.memory.delete", role: .destructive) {
                    Task { await memories.delete(item.id) }
                }
                Button("action.cancel", role: .cancel) {}
            } message: { item in
                Text("settings.memory.delete.message \(item.text)")
            }
            .confirmationDialog("settings.memory.clear", isPresented: $confirmsClear) {
                Button("settings.memory.clear", role: .destructive) {
                    Task { await memories.clearAll() }
                }
                Button("action.cancel", role: .cancel) {}
            } message: {
                Text("settings.memory.clear.message")
            }
        } header: {
            Text("settings.memory")
                .settingsHeader()
        } footer: {
            VStack(alignment: .leading, spacing: 3) {
                SettingsErrorText(message: memories.error)
                Text("settings.memory.translate_note")
                Text("settings.memory.reference_note")
            }
            .settingsFooter()
        }
    }

    private var filterPicker: some View {
        @Bindable var memories = memories
        return Picker("settings.memory.kind", selection: $memories.filter) {
            ForEach([nil] + MemoryItem.kinds.map(Optional.some), id: \.self) { kind in
                Text(verbatim: "\(filterTitle(kind)) \(memories.count(of: kind).formatted())").tag(kind)
            }
        }
        .labelsHidden()
    }

    /// AppKit's search field: the glass, the clear button and the system's look.
    private var searchField: some View {
        @Bindable var memories = memories
        return ToolbarSearchField(text: $memories.search, prompt: String(localized: "settings.memory.search"), width: nil)
    }

    private func filterTitle(_ kind: String?) -> String {
        switch kind {
        case "term"?: String(localized: "settings.memory.filter.term")
        case "preference"?: String(localized: "settings.memory.filter.preference")
        case "about"?: String(localized: "settings.memory.filter.about")
        case "document"?: String(localized: "settings.memory.filter.document")
        default: String(localized: "settings.memory.filter.all")
        }
    }
}

/// One memory: its kind with a pin after it when pinned, its text, its scope, when it
/// changed, the conversation it came from, and the three actions, also in its context menu.
/// The pin stands in the kind's line, not before the text, so every text starts at the same
/// edge.
private struct SettingsMemoryRow: View {
    let item: MemoryItem
    let pin: () -> Void
    let edit: () -> Void
    let delete: () -> Void

    private var pinTitle: LocalizedStringKey {
        item.pinned ? "settings.memory.unpin" : "settings.memory.pin"
    }

    private var meta: String {
        var parts = [
            item.documentID == nil
                ? String(localized: "settings.memory.scope.all")
                : String(localized: "settings.memory.scope.document \(item.documentName ?? "…")"),
            item.updatedAt.settingsDay,
        ]
        if let title = item.conversationTitle {
            parts.append(String(localized: "settings.memory.from \(title)"))
        }
        if item.pinned {
            parts.append(String(localized: "settings.memory.always_loaded"))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    // Words, at the meta line's size: only the pin after it is a 10 pt mark.
                    kindTitle(item.kind)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.chip, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    if item.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("settings.memory.pinned"))
                    }
                }
                // Inline markdown, as the thread's memory card renders it.
                Text((try? AttributedString(markdown: item.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(item.text))
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: meta)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button(action: pin) {
                    Image(systemName: item.pinned ? "pin.slash" : "pin")
                }
                .help(Text(pinTitle))
                .accessibilityLabel(Text(pinTitle))
                Button(action: edit) {
                    Image(systemName: "pencil")
                }
                .help(Text("settings.memory.edit"))
                .accessibilityLabel(Text("settings.memory.edit"))
                Button(action: delete) {
                    Image(systemName: "trash")
                }
                .help(Text("settings.memory.delete"))
                .accessibilityLabel(Text("settings.memory.delete"))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button(pinTitle, systemImage: item.pinned ? "pin.slash" : "pin", action: pin)
            Button("settings.memory.edit", systemImage: "pencil", action: edit)
            Button("settings.memory.delete", systemImage: "trash", role: .destructive, action: delete)
        }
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
/// *Add Memory* opens it empty, for every document.
struct SettingsMemoryEditor: View {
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
    /// Nothing differs from the memory edited. `everyDocument` is on only once a memory of
    /// one document was set to every document.
    private var isUnchanged: Bool {
        guard let item = existing else { return false }
        return text == item.text && kind == item.kind && !everyDocument
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(existing == nil ? LocalizedStringKey("settings.memory.add") : LocalizedStringKey("settings.memory.edit_title"))
                .settingsSheetTitle()
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("settings.memory.text")
                        TextEditor(text: $text)
                            .font(.system(size: 13))
                            .settingsEditorBox(placeholder: nil, isEmpty: text.isEmpty, height: 80)
                        HStack {
                            Spacer()
                            SettingsCharCount(count: settingsLength(text), max: maxChars)
                        }
                    }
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
                } footer: {
                    SettingsErrorText(message: error)
                }
            }
            .formStyle(.grouped)
            // The sheet is as tall as the form, but a window's height is whole points: the
            // form may be a fraction of a point taller than its frame, which is no reason to
            // show a scroller. The editor keeps its own (`settingsEditorBox`).
            .scrollIndicators(.never)
            Divider()
            HStack {
                Spacer()
                Button("action.cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("action.save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || isUnchanged || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isOver)
            }
            .settingsSheetFoot()
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(isSaving)
        .onAppear {
            if let item = existing {
                text = item.text
                kind = item.kind
            }
        }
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
