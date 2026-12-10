import SwiftUI

/// The document's *Document* or *Notes* view in the native editor (docs/ios-editor.md):
/// the column of blocks, and on an iPad or a Mac the notes beside it; the outline, find, the
/// way back, the status note and the notes' conflict.
struct EditorScreen: View {
    let model: EditorModel
    /// The pane the switch shows: `.document` or `.notes`.
    let file: UndoFile
    var hooks = EditorHooks()
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("editor.notes.beside") private var notesBeside = false
    @AppStorage("editor.notes.width") private var notesWidth = 320.0
    @State private var finds = false
    @State private var showsOutline = false
    @FocusState private var findFocused: Bool

    private var canBeside: Bool { sizeClass == .regular && file == .document }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                EditorPane(model: model, file: file, hooks: hooks)
                if canBeside, notesBeside {
                    NotesGrip(width: $notesWidth, total: geometry.size.width, hide: { notesBeside = false })
                    EditorPane(model: model, file: .notes, hooks: hooks)
                        .frame(width: min(max(240, notesWidth), max(240, geometry.size.width - 360)))
                        .background(Color(uiColor: .secondarySystemBackground).opacity(0.5))
                }
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if finds, file == .document {
                    findBar
                }
                // A copy that shows but could not be refreshed: read-only, saying why.
                if let failure = model.loadFailure, !model.text(file).isEmpty {
                    HStack(spacing: 8) {
                        Text("editor.load_failed").bold()
                        Text(failure).foregroundStyle(.secondary).lineLimit(1)
                        Button("action.retry") { Task { await model.reload() } }
                    }
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.top, 8)
                }
            }
        }
        .overlay {
            // Nothing to show: never a blank pane.
            if let failure = model.loadFailure, model.text(file).isEmpty {
                ContentUnavailableView {
                    Label("editor.load_failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("action.retry") { Task { await model.reload() } }
                }
            }
        }
        .overlay(alignment: .bottom) { bottomNotes }
        .toolbar { toolbar }
        .commandTarget(file == .document ? [.find, .showOutline] : [], isEnabled: { command in
            command == .find || model.outline.count >= 2
        }, perform: { command in
            if command == .find {
                finds = true
                findFocused = true
            } else {
                showsOutline = true
            }
        })
        .sheet(item: Binding(get: { model.notes.conflict }, set: { model.notes.conflict = $0 })) { conflict in
            NotesConflictSheet(conflict: conflict, model: model)
        }
        .task { await model.load() }
        .onDisappear { Task { await model.leave() } }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .secondaryAction) {
            if file == .document, model.outline.count >= 2 {
                // ⌃⌘O is the View menu's, which this screen claims below.
                Button("editor.outline", systemImage: "list.bullet.indent") { showsOutline = true }
                    .popover(isPresented: $showsOutline) {
                        OutlineList(model: model, hooks: hooks) { showsOutline = false }
                            .frame(minWidth: 300, minHeight: 360)
                            .presentationCompactAdaptation(.sheet)
                    }
            }
            if file == .document {
                // ⌘F is the Edit menu's, which this screen claims below.
                Button("editor.find", systemImage: "magnifyingglass") {
                    finds = true
                    findFocused = true
                }
            }
            if canBeside {
                Toggle(isOn: $notesBeside) {
                    Label("editor.notes.beside", systemImage: "sidebar.right")
                }
            }
            Button("editor.undo", systemImage: "arrow.uturn.backward") { Task { await model.undo() } }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndo || model.editing != nil)
            Button("editor.redo", systemImage: "arrow.uturn.forward") { Task { await model.redo() } }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo || model.editing != nil)
            if model.wayBack != nil {
                Button("editor.back", systemImage: "arrow.uturn.left") { model.back() }
                    .keyboardShortcut("[", modifiers: .command)
            }
        }
        if model.saver(file).isDirty, model.saver(file).failure != nil || !model.isEditable {
            ToolbarItem(placement: .status) {
                Text("editor.not_saved").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Find

    private var findBar: some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("editor.find.placeholder", text: $model.findQuery)
                .textFieldStyle(.plain)
                .focused($findFocused)
                .submitLabel(.search)
                .onSubmit { model.stepHit(forward: true) }
                .onKeyPress(.return, phases: .down) { press in
                    model.stepHit(forward: !press.modifiers.contains(.shift))
                    return .handled
                }
                .onKeyPress(.escape) {
                    closeFind()
                    return .handled
                }
            if !model.findQuery.isEmpty {
                Text(model.hits.isEmpty ? String(localized: "editor.find.none") : "\(model.currentHit + 1) / \(model.hits.count)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button("editor.find.previous", systemImage: "chevron.up") { model.stepHit(forward: false) }
                .labelStyle(.iconOnly)
                .disabled(model.hits.isEmpty)
            Button("editor.find.next", systemImage: "chevron.down") { model.stepHit(forward: true) }
                .labelStyle(.iconOnly)
                .disabled(model.hits.isEmpty)
            Button("editor.find.close", systemImage: "xmark") { closeFind() }
                .labelStyle(.iconOnly)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: .capsule)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .frame(maxWidth: 560)
    }

    private func closeFind() {
        finds = false
        model.findQuery = ""
    }

    // MARK: The way back and the status note

    @ViewBuilder
    private var bottomNotes: some View {
        VStack(spacing: 8) {
            if let failure = model.saver(file).failure, model.saver(file).isDirty {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.regularMaterial, in: .capsule)
            }
            if let note = model.status {
                HStack(spacing: 12) {
                    Text(note.text).font(.footnote)
                    if note.offersUndo, model.canUndo {
                        Button("editor.status.undo") { Task { await model.undo() } }
                            .font(.footnote.weight(.semibold))
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: .capsule)
                .transition(.opacity)
                .onTapGesture { model.dismissStatus() }
            }
            if file == .document, let way = model.wayBack {
                Button {
                    model.back()
                } label: {
                    Label(way.heading.map { String(localized: "editor.back.heading \($0)") } ?? String(localized: "editor.back.top"), systemImage: "arrow.uturn.left")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: .capsule)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 12)
        .animation(.default, value: model.status)
    }
}

/// The outline: the headings indented by level, the current section marked; a row jumps.
private struct OutlineList: View {
    let model: EditorModel
    let hooks: EditorHooks
    let close: () -> Void

    private var current: BlockAt? {
        model.topBlock.flatMap { Outline.sectionOf(model.outline, at: $0)?.at }
    }

    var body: some View {
        NavigationStack {
            List(model.outline, id: \.at) { entry in
                Button {
                    close()
                    model.jump(to: entry.at)
                } label: {
                    Text(verbatim: entry.plain)
                        .fontWeight(entry.at == current ? .semibold : .regular)
                        .foregroundStyle(entry.at == current ? Color.accentColor : .primary)
                        .padding(.leading, CGFloat(max(0, entry.level - 1)) * 14)
                        .lineLimit(2)
                }
                .contextMenu {
                    Button("editor.outline.add_context", systemImage: "plus.bubble") {
                        close()
                        hooks.onAsk(AgentAsk(selection: nil, section: AgentAsk.Section(id: entry.slug, title: entry.plain), command: nil, send: false))
                    }
                    if model.canTranslate {
                        Button("editor.outline.translate", systemImage: "character.book.closed") {
                            close()
                            hooks.onAsk(AgentAsk(selection: nil, section: AgentAsk.Section(id: entry.slug, title: entry.plain), command: "translate", send: true))
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("editor.outline")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The grip between the document and the notes beside it: dragged, it resizes the column
/// (240–560 pt, the document keeping 360); under 120 pt it hides; a double tap resets it.
private struct NotesGrip: View {
    @Binding var width: Double
    let total: CGFloat
    let hide: () -> Void
    @State private var start: Double?

    var body: some View {
        Rectangle()
            .fill(Color(uiColor: .separator))
            .frame(width: 1)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let base = start ?? width
                        start = base
                        width = base - value.translation.width
                    }
                    .onEnded { _ in
                        start = nil
                        if width < 120 {
                            width = 320
                            hide()
                        } else {
                            width = min(560, max(240, min(width, Double(total) - 360)))
                        }
                    }
            )
            .onTapGesture(count: 2) { width = 320 }
            .accessibilityLabel(Text("editor.notes.resize"))
    }
}

/// A notes save the server refused: both copies, for the reader to choose.
private struct NotesConflictSheet: View {
    let conflict: ContentSaver.Conflict
    let model: EditorModel

    var body: some View {
        NavigationStack {
            List {
                Section("notes.conflict.theirs") {
                    Text(conflict.theirs).font(.callout)
                    Button("notes.conflict.use_theirs") {
                        Task { await model.resolveNotes(conflict, keepingMine: false) }
                    }
                }
                Section("notes.conflict.mine") {
                    Text(conflict.mine).font(.callout)
                    Button("notes.conflict.keep_mine") {
                        Task { await model.resolveNotes(conflict, keepingMine: true) }
                    }
                }
            }
            .navigationTitle("notes.conflict.title")
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled()
    }
}
