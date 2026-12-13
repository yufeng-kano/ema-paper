import SwiftUI

/// Back and Forward at the head of a document's toolbar, in the system's glass as the Files
/// toolbar has them (docs/mac.md § Windows and menus). A document's own window has no
/// history of its own to walk and leaves them out.
struct DocumentHistory: ToolbarContent {
    let state: WindowState

    var body: some ToolbarContent {
        if !state.isDocumentWindow {
            ToolbarItemGroup(placement: .navigation) {
                ControlGroup {
                    Button("menu.back", systemImage: "chevron.left") { state.back() }
                        .disabled(!state.canGoBack)
                        .help(Text("menu.back"))
                    Button("menu.forward", systemImage: "chevron.right") { state.forward() }
                        .disabled(!state.canGoForward)
                        .help(Text("menu.forward"))
                }
                .controlGroupStyle(.navigation)
            }
        }
    }
}

/// The document's title in its toolbar (docs/mac.md § Windows and menus, *A document*): the
/// name at 13 pt semibold, then *Not saved* in the secondary colour while a save fails or
/// the copy is not yet editable (docs/web.md § Result viewer, *The header*). A long name
/// gives way in its middle past 260 pt, keeping the extension and the pane switch's room in
/// a window of the usual size; its tooltip is the whole name.
struct DocumentTitle: View {
    let name: String
    let isNotSaved: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: name)
                .truncationMode(.middle)
                .frame(maxWidth: 260, alignment: .leading)
                .help(Text(verbatim: name))
            if isNotSaved {
                Text("editor.not_saved")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
        .padding(.leading, 4)
        // Room before the pane switch, which follows it.
        .padding(.trailing, 6)
        .fixedSize()
    }
}

/// The notes beside the document, at its leading edge as the web's card stands
/// (docs/web.md § Notes; docs/ios-editor.md § Layout): a slim head with their name over the
/// notes' editor, on the document's white. The name is a section header (docs/mac.md
/// § Design, *Type*), in line with the notes' text, which the column pads by 20 pt. The
/// toolbar's Notes Beside and ⌃⌘N hide them. The white stops at the toolbar, which stays
/// one surface over the notes and the document.
struct NotesColumn: View {
    let editor: EditorModel
    let hooks: EditorHooks

    /// The head's height: its hairline lies under it, on to the grip's line.
    static let headHeight: CGFloat = 34

    var body: some View {
        VStack(spacing: 0) {
            Text("document.pane.notes")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .frame(height: Self.headHeight)
            Divider()
            EditorView(model: editor, file: .notes, hooks: hooks)
        }
        .background(Color(nsColor: .textBackgroundColor), ignoresSafeAreaEdges: [])
    }
}

/// The grip between the notes and the document: dragged, it resizes the column (240–560 pt,
/// the document keeping 360), holding at those bounds under the pointer; under 120 pt it
/// hides; a double click resets it to 320 (docs/ios-editor.md § Layout). A drag starts from
/// the width drawn, which a narrower pane holds under the one kept, so the column follows
/// the pointer from its first point. Its line has 3 pt on either side to take the pointer,
/// on the notes' white, and the head's hairline runs on across the leading 3 pt to meet it.
struct NotesGrip: View {
    @Binding var width: Double
    let total: CGFloat
    let hide: () -> Void
    @State private var start: Double?

    /// The column's width for `width` in a pane `total` wide: drawn while the grip is
    /// dragged, and kept when it is let go.
    static func clamped(_ width: Double, total: CGFloat) -> Double {
        min(560, max(240, min(width, Double(total) - 360)))
    }

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .padding(.horizontal, 3)
            .background(alignment: .topLeading) {
                // The head's room, then a divider as the head's own, one tone with it.
                VStack(spacing: 0) {
                    Color.clear.frame(height: NotesColumn.headHeight)
                    Divider()
                }
                .frame(width: 3)
            }
            .background(Color(nsColor: .textBackgroundColor), ignoresSafeAreaEdges: [])
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let base = start ?? Self.clamped(width, total: total)
                        start = base
                        // The notes stand at the leading edge: a drag to the right widens them.
                        width = base + value.translation.width
                    }
                    .onEnded { _ in
                        start = nil
                        if width < 120 {
                            width = 320
                            hide()
                        } else {
                            width = Self.clamped(width, total: total)
                        }
                    }
            )
            .onTapGesture(count: 2) { width = 320 }
            .accessibilityLabel(Text("editor.notes.resize"))
    }
}

/// The outline: the headings indented by level, the current section's row highlighted; a
/// row jumps there and keeps the way back (docs/ios-editor.md § The outline, folds and the
/// way back). Rows as docs/mac.md § Design has them: 13 pt, a rounded highlight on hover.
/// The popover is as tall as its rows, up to 360 pt.
struct OutlineList: View {
    let editor: EditorModel
    let hooks: EditorHooks
    let close: () -> Void

    private var current: BlockAt? {
        editor.topBlock.flatMap { Outline.sectionOf(editor.outline, at: $0)?.at }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("editor.outline")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 2)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(editor.outline, id: \.at) { entry in
                        Button {
                            close()
                            editor.jump(to: entry.at)
                        } label: {
                            Text(verbatim: entry.plain)
                                .font(.system(size: 13, weight: entry.at == current ? .medium : .regular))
                                .lineLimit(2)
                                .padding(.leading, CGFloat(max(0, entry.level - 1)) * 14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .rowHover(selected: entry.at == current)
                        .contextMenu {
                            Button("editor.outline.add_context") {
                                close()
                                hooks.onAsk(AgentAsk(selection: nil, section: AgentAsk.Section(id: entry.slug, title: entry.plain), command: nil, send: false))
                            }
                            if editor.canTranslate {
                                Button("editor.outline.translate") {
                                    close()
                                    hooks.onAsk(AgentAsk(selection: nil, section: AgentAsk.Section(id: entry.slug, title: entry.plain), command: "translate", send: true))
                                }
                            }
                        }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 300)
    }
}
