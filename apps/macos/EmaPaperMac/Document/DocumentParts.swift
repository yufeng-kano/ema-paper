import SwiftUI

/// Back and Forward at the head of a document's title row, bare as the Files title row has
/// them (docs/mac.md § Design, *The title row*). A document's own window has no history of
/// its own to walk and leaves them out.
struct DocumentHistory: ToolbarContent {
    let state: WindowState

    var body: some ToolbarContent {
        if !state.isDocumentWindow {
            ToolbarItemGroup(placement: .navigation) {
                ControlGroup {
                    Button("menu.back", systemImage: "chevron.left") { state.back() }
                        .disabled(!state.canGoBack)
                    Button("menu.forward", systemImage: "chevron.right") { state.forward() }
                        .disabled(!state.canGoForward)
                }
                .controlGroupStyle(.navigation)
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}

/// The document's title in its title row (docs/mac.md § Design, *The title row*): the name
/// at 13 pt semibold, More as its ⋯ menu beside it, then *Not saved* in the secondary colour
/// while a save fails or the copy is not yet editable (docs/web.md § Result viewer, *The
/// header*). A long name gives way in its middle past 220 pt, keeping the extension and the
/// pane switch's room in a window of the usual size; its tooltip is the whole name.
struct DocumentTitle<Actions: View>: View {
    let name: String
    let isNotSaved: Bool
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: name)
                .truncationMode(.middle)
                .frame(maxWidth: 220, alignment: .leading)
                .help(Text(verbatim: name))
            Menu(content: actions) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(Text("originals.more"))
            .help(Text("originals.more"))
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
        // At its own width wherever it stands: a short name keeps the ⋯ beside it.
        .fixedSize()
    }
}

/// The notes beside the document, at its leading edge as the web's card stands
/// (docs/web.md § Notes; docs/ios-editor.md § Layout): a slim head with their name and a
/// button that hides them, over the notes' editor, on the document's white.
struct NotesColumn: View {
    let editor: EditorModel
    let hooks: EditorHooks
    let hide: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("document.pane.notes")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: hide) {
                    Image(systemName: "sidebar.leading")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .rowHover()
                .accessibilityLabel(Text("action.close"))
                .help(Text("action.close"))
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .frame(height: 34)
            Divider()
            EditorView(model: editor, file: .notes, hooks: hooks)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

/// The grip between the notes and the document: dragged, it resizes the column (240–560 pt,
/// the document keeping 360); under 120 pt it hides; a double click resets it to 320
/// (docs/ios-editor.md § Layout).
struct NotesGrip: View {
    @Binding var width: Double
    let total: CGFloat
    let hide: () -> Void
    @State private var start: Double?

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let base = start ?? width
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
                            width = min(560, max(240, min(width, Double(total) - 360)))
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
