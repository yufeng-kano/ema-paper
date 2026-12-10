import SwiftUI

/// What the editor asks of the document around it (docs/ios-editor.md).
struct EditorHooks {
    /// *Ask the Agent*, *Translate*, a skill run on a block or a selection.
    var onAsk: @MainActor (AgentAsk) -> Void = { _ in }
    /// *Show in Original*: the block's page and, for a figure, its `yxyx_norm1000` box;
    /// empty for any other block.
    var onReveal: (@MainActor (_ page: Int, _ box: [Int]) -> Void)?
    /// Bring the other file into sight, where it is another pane.
    var showNotes: @MainActor () -> Void = {}
    var showDocument: @MainActor () -> Void = {}
    /// The cap on an inserted picture, from `GET /api/me`.
    var imageMaxBytes: Int?
}

/// The document's or the notes' text in the native editor (docs/mac.md § Screens,
/// *Document*): an `NSTextView` on TextKit 2 (built in its own step). It reads and edits
/// `model`, follows `model.scrollRequest` and shows `model.hits` for `model.findQuery`; the
/// document's toolbar owns the find field, the outline and the panes.
struct EditorView: View {
    let model: EditorModel
    /// `.document` or `.notes`.
    let file: UndoFile
    var hooks = EditorHooks()

    var body: some View {
        ScrollView {
            Text(verbatim: model.text(file))
                .textSelection(.enabled)
                .frame(maxWidth: 720, alignment: .leading)
                .padding(40)
                .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task { await model.load() }
    }
}
