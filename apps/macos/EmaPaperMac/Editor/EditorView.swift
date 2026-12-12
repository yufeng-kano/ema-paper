import SwiftUI

/// What the editor asks of the document around it (docs/ios-editor.md).
struct EditorHooks {
    /// *Ask the Agent*, *Translate*, a skill run on a block or a selection.
    var onAsk: @MainActor (AgentAsk) -> Void = { _ in }
    /// *Show in Original*: the block's page and, for a figure, its `yxyx_norm1000` box;
    /// empty for any other block.
    var onReveal: (@MainActor (_ page: Int, _ box: [Int]) -> Void)?
    /// Whether the document kept its original: *Show in Original* is disabled without one.
    var hasOriginal = true
    /// Bring the other file into sight, where it is another pane.
    var showNotes: @MainActor () -> Void = {}
    var showDocument: @MainActor () -> Void = {}
    /// The cap on an inserted picture, from `GET /api/me`.
    var imageMaxBytes: Int?
}

/// The document's or the notes' text in the native editor (docs/mac.md § Screens,
/// *Document*; docs/ios-editor.md): an `NSTextView` on TextKit 2 at the web's measure and
/// type, read and edited in place through `model`. It follows `model.scrollRequest`, shows
/// `model.hits` for `model.findQuery`, reports `model.topBlock`, and draws the way back, the
/// status note, a failed read and the notes' conflict. The document's toolbar owns the find
/// field, the outline and the panes.
///
/// Two of these share one model while the notes stand beside the document: the status note
/// and the way back are the document's while it shows, the notes' conflict is the notes'.
struct EditorView: View {
    let model: EditorModel
    /// `.document` or `.notes`.
    let file: UndoFile
    var hooks = EditorHooks()
    @AppStorage(ReaderMargins.storageKey) private var margins = ReaderMargins.standard.rawValue
    @State private var presence = EditorPresence.shared

    /// Whether this view draws the status note and the way back: the document's while it
    /// shows, else the notes'.
    private var ownsStatus: Bool {
        file == .document || !presence.shows(.document, of: model)
    }

    var body: some View {
        EditorTextHost(model: model, file: file, hooks: hooks, inputs: EditorInputs(model: model, file: file, margins: ReaderMargins(stored: margins)))
            .overlay(alignment: .top) {
                // A copy that shows but could not be refreshed: read-only, saying why.
                if let failure = model.loadFailure, !model.text(file).isEmpty {
                    HStack(spacing: 8) {
                        Text(file == .document ? "editor.load_failed" : "notes.load_failed").bold()
                        Text(verbatim: failure).foregroundStyle(.secondary).lineLimit(1)
                        Button("action.retry") { Task { await model.reload() } }
                            .controlSize(.small)
                    }
                    .modifier(PanePill())
                    .padding(.top, 8)
                }
            }
            .overlay {
                // Nothing to show: never a blank pane.
                if let failure = model.loadFailure, model.text(file).isEmpty {
                    StateSheet(systemImage: "exclamationmark.triangle", title: Text(file == .document ? "editor.load_failed" : "notes.load_failed"), message: Text(verbatim: failure)) {
                        Button("action.retry") { Task { await model.reload() } }
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                }
            }
            .overlay(alignment: .bottom) { bottomNotes }
            .sheet(item: Binding(get: { file == .notes ? model.notes.conflict : nil }, set: { model.notes.conflict = $0 })) { conflict in
                NotesConflictSheet(conflict: conflict, model: model)
            }
            .onChange(of: model.notes.conflict) {
                // The notes draw their conflict: the document brings them into sight.
                if file == .document, model.notes.conflict != nil, !presence.shows(.notes, of: model) {
                    hooks.showNotes()
                }
            }
            .onAppear { presence.appear(file, of: model) }
            .task {
                if file == .document || !model.isLoaded {
                    await model.load()
                }
            }
            .onDisappear {
                presence.disappear(file, of: model)
                Task { await model.leave() }
            }
    }

    // MARK: The way back and the status note

    /// Each on the pane's pill (`PanePill`), as the original's page indicator and way back,
    /// at most the pane's width less 32 pt.
    @ViewBuilder
    private var bottomNotes: some View {
        VStack(spacing: 8) {
            // Why this pane's file failed to save; the toolbar says *Not saved* after the name.
            if model.saver(file).isDirty, let failure = model.saver(file).failure {
                Label {
                    Text(verbatim: failure)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .modifier(PanePill())
            }
            if ownsStatus, let note = model.status {
                HStack(spacing: 12) {
                    Text(verbatim: note.text)
                    if note.offersUndo, model.canUndo {
                        Button("editor.status.undo") {
                            Task {
                                // An open editor writes back over the file as it opened:
                                // written back and closed before the undo, never after.
                                await model.close()
                                await model.undo()
                            }
                        }
                            .buttonStyle(.link)
                            .fontWeight(.semibold)
                    }
                }
                .modifier(PanePill())
                .transition(.opacity)
                .onTapGesture { model.dismissStatus() }
            }
            if file == .document, let way = model.wayBack {
                let title = way.heading.map { String(localized: "editor.back.heading \($0)") } ?? String(localized: "editor.back.top")
                Button {
                    model.back()
                } label: {
                    // One line, cut in the middle so the closing quote stays; the whole text
                    // is its tooltip.
                    Label(title, systemImage: "arrow.uturn.left")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .modifier(PanePill())
                }
                .buttonStyle(.plain)
                .help(title)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .animation(.default, value: model.status)
    }
}

/// Which files of a model show now, so the two editors of one document agree on who draws
/// what they share.
@MainActor
@Observable
final class EditorPresence {
    static let shared = EditorPresence()
    private var showing: [ObjectIdentifier: [UndoFile: Int]] = [:]

    func shows(_ file: UndoFile, of model: EditorModel) -> Bool {
        (showing[ObjectIdentifier(model)]?[file] ?? 0) > 0
    }

    func appear(_ file: UndoFile, of model: EditorModel) {
        showing[ObjectIdentifier(model), default: [:]][file, default: 0] += 1
    }

    func disappear(_ file: UndoFile, of model: EditorModel) {
        showing[ObjectIdentifier(model), default: [:]][file, default: 1] -= 1
        if showing[ObjectIdentifier(model)]?.values.allSatisfy({ $0 <= 0 }) == true {
            showing[ObjectIdentifier(model)] = nil
        }
    }
}

/// The text view, made once and updated with the model's state.
private struct EditorTextHost: NSViewRepresentable {
    let model: EditorModel
    let file: UndoFile
    let hooks: EditorHooks
    let inputs: EditorInputs

    func makeCoordinator() -> EditorController {
        EditorController(model: model, file: file, hooks: hooks)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.update(model: model, hooks: hooks, inputs: inputs)
    }

    /// An editor never outlives the text that holds what was typed in it: what its pause
    /// still holds is handed on and it closes, its popover with it, so a later view of the
    /// file draws the edit.
    static func dismantleNSView(_ view: NSScrollView, coordinator: EditorController) {
        coordinator.flushEditor()
        coordinator.editor.popover?.close()
        if coordinator.editing != nil {
            let model = coordinator.model
            Task { await model.close() }
        }
    }

    /// Fills what it is offered. Left to AppKit, its ideal size would be the text view's frame
    /// of the moment, which a window hosting it then took as its own.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// A notes save the server refused: both copies side by side, for the reader to choose
/// (docs/ios.md § The document view; docs/mac.md § Screens, *Document*). The choices stand
/// together at the sheet's foot; Return takes the saved copy, so nothing is overwritten on
/// a reflex.
struct NotesConflictSheet: View {
    let conflict: ContentSaver.Conflict
    let model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("notes.conflict.title").font(.system(size: 17, weight: .semibold))
            HStack(alignment: .top, spacing: 16) {
                copy("notes.conflict.theirs", conflict.theirs)
                copy("notes.conflict.mine", conflict.mine)
            }
            HStack(spacing: 12) {
                Spacer()
                Button("notes.conflict.keep_mine") { Task { await model.resolveNotes(conflict, keepingMine: true) } }
                Button("notes.conflict.use_theirs") { Task { await model.resolveNotes(conflict, keepingMine: false) } }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 680, height: 420)
        .interactiveDismissDisabled()
    }

    private func copy(_ title: LocalizedStringKey, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            ScrollView {
                Text(verbatim: text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(.separator) }
        }
        .frame(maxWidth: .infinity)
    }
}
