import SwiftUI

/// The notes beside the document, at its leading edge as the web's card stands
/// (docs/web.md § Notes; docs/ios-editor.md § Layout): their name and a button that hides
/// them, over the notes' editor.
struct NotesColumn: View {
    let editor: EditorModel
    let hooks: EditorHooks
    let hide: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("document.pane.notes")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("action.close", systemImage: "sidebar.leading", action: hide)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help(Text("action.close"))
            }
            .padding(.horizontal, 16)
            .frame(height: 36)
            Divider()
            EditorView(model: editor, file: .notes, hooks: hooks)
        }
        .background(Color(nsColor: .windowBackgroundColor))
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

/// The outline: the headings indented by level, the current section marked; a row jumps
/// there and keeps the way back (docs/ios-editor.md § The outline, folds and the way back).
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
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 6)
            List(editor.outline, id: \.at) { entry in
                Button {
                    close()
                    editor.jump(to: entry.at)
                } label: {
                    Text(verbatim: entry.plain)
                        .font(.system(size: 13, weight: entry.at == current ? .semibold : .regular))
                        .foregroundStyle(entry.at == current ? Color.accentColor : .primary)
                        .padding(.leading, CGFloat(max(0, entry.level - 1)) * 14)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
            .listStyle(.plain)
        }
        .frame(width: 300, height: 360)
    }
}
