import SwiftUI

/// The editor of a block that is not prose (docs/ios-editor.md § Editing, *The editor*): a
/// TeX field over a live preview for a formula, a plain field for code, a grid of the cells'
/// markdown for a table, the caption of a figure or an image, and the source itself for the
/// rest. Each hands its markdown to `EditorModel.liveEdit`; ⌘↩ and Done finish.
struct BoxEditor: View {
    let editing: EditorModel.Editing
    let model: EditorModel
    let close: () -> Void

    var body: some View {
        Group {
            switch editing.original.kind {
            case .math(let tex):
                MathEditor(tex: tex, original: editing.original, model: model, close: close)
            case .code(let text, let lang):
                CodeEditor(text: text, language: lang, original: editing.original, model: model, close: close)
            case .table(let header, let rows):
                TableEditor(header: header, rows: rows, original: editing.original, model: model, close: close)
            case .figure(_, _, _, let caption), .image(_, _, let caption):
                CaptionEditor(caption: caption ?? "", original: editing.original, model: model, close: close)
            default:
                SourceEditor(source: editing.original.src, model: model, close: close)
            }
        }
        .padding(12)
        .frame(minWidth: 360, maxWidth: 640)
    }
}

/// Finishes an editor: ⌘↩ and the button.
private struct DoneButton: View {
    let close: () -> Void

    var body: some View {
        Button("editor.done", action: close)
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(.borderedProminent)
    }
}

private struct MathEditor: View {
    @State var tex: String
    let original: ResultBlock
    let model: EditorModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("editor.math.source").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $tex)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .frame(minHeight: 60, maxHeight: 220)
            HStack {
                Spacer()
                DoneButton(close: close)
            }
        }
        .onChange(of: tex) {
            model.liveEdit(Canonical.writeBack(.blockMath(tex), original: original))
        }
    }
}

private struct CodeEditor: View {
    @State var text: String
    let language: String?
    let original: ResultBlock
    let model: EditorModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .frame(minHeight: 80, maxHeight: 400)
            DoneButton(close: close)
        }
        .onChange(of: text) {
            model.liveEdit(Canonical.writeBack(.codeBlock(language: language, text: text), original: original))
        }
    }
}

/// A table: its cells' markdown in a grid, a row and a column to add.
private struct TableEditor: View {
    @State private var cells: [[String]]
    let original: ResultBlock
    let model: EditorModel
    let close: () -> Void

    init(header: [String], rows: [[String]], original: ResultBlock, model: EditorModel, close: @escaping () -> Void) {
        let width = max(header.count, rows.map(\.count).max() ?? 0, 1)
        let pad: ([String]) -> [String] = { row in (0..<width).map { $0 < row.count ? row[$0] : "" } }
        _cells = State(initialValue: [pad(header)] + rows.map(pad))
        self.original = original
        self.model = model
        self.close = close
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal) {
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(cells.indices, id: \.self) { row in
                        GridRow {
                            ForEach(cells[row].indices, id: \.self) { column in
                                TextField("", text: $cells[row][column], axis: .vertical)
                                    .textFieldStyle(.roundedBorder)
                                    .fontWeight(row == 0 ? .semibold : .regular)
                                    .frame(minWidth: 90, maxWidth: 260)
                            }
                        }
                    }
                }
            }
            HStack {
                Button("editor.table.add_row", systemImage: "plus") {
                    cells.append(Array(repeating: "", count: cells.first?.count ?? 1))
                }
                Button("editor.table.add_column", systemImage: "plus") {
                    for row in cells.indices { cells[row].append("") }
                }
                Spacer()
                DoneButton(close: close)
            }
        }
        .onChange(of: cells) {
            let rows = cells.map { row in row.map { Canonical.runs($0) } }
            model.liveEdit(Canonical.writeBack(.table(rows: rows, src: original.src), original: original))
        }
    }
}

/// A figure's or an image's caption: one line under its placeholder.
private struct CaptionEditor: View {
    @State var caption: String
    let original: ResultBlock
    let model: EditorModel
    let close: () -> Void

    var body: some View {
        HStack {
            TextField("editor.caption", text: $caption, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .onSubmit(close)
            DoneButton(close: close)
        }
        .onChange(of: caption) {
            let placeholder = original.src.jsSplit("\n").first ?? original.src
            let line = Canonical.captionLine(caption)
            model.liveEdit(caption == (original.caption ?? "") ? original.src : (line.isEmpty ? placeholder : "\(placeholder)\n\(line)"))
        }
    }
}

/// A block with no editor of its own (a contents run, a quote holding a formula or code):
/// its source, byte for byte.
private struct SourceEditor: View {
    @State var source: String
    let model: EditorModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextEditor(text: $source)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .frame(minHeight: 60, maxHeight: 400)
            DoneButton(close: close)
        }
        .onChange(of: source) { model.liveEdit(source) }
    }
}

/// The slash menu: the conversions and the skills, filtered by what follows the slash
/// (docs/ios-editor.md § Editing, *The slash menu*). Return takes the first.
struct SlashMenu: View {
    enum Choice {
        case convert(BlockRules.SlashItem)
        case skill(String)
    }

    let query: String
    let skills: [String]
    let choose: (Choice) -> Void

    static func choices(query: String, skills: [String]) -> [Choice] {
        BlockRules.matchSlash(BlockRules.SlashItem.allCases, query).map { .convert($0) }
            + BlockRules.matchSkills(skills, query).map { .skill($0) }
    }

    var body: some View {
        let items = BlockRules.matchSlash(BlockRules.SlashItem.allCases, query)
        let matchedSkills = BlockRules.matchSkills(skills, query)
        VStack(alignment: .leading, spacing: 0) {
            if !items.isEmpty {
                Text("editor.slash.convert").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 6)
                ForEach(items, id: \.self) { item in
                    Button { choose(.convert(item)) } label: {
                        HStack {
                            Text(verbatim: item.title)
                            Spacer()
                            Text(verbatim: item.markdown).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if !matchedSkills.isEmpty {
                Text("editor.slash.skills").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 6)
                ForEach(matchedSkills, id: \.self) { name in
                    Button { choose(.skill(name)) } label: {
                        Text(verbatim: name).padding(.horizontal, 10).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(width: 280, alignment: .leading)
        .padding(.bottom, 6)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(.separator) }
    }
}

extension EditorController {
    /// Shows or hides the slash menu as the editor's one paragraph reads `/…`.
    func reportSlash() {
        guard let range = editorRange, let storage = textView.textStorage else { return hideSlash() }
        let lines = ProseRenderer.lines(storage.attributedSubstring(from: range))
        guard lines.count == 1, lines[0].style == LineStyle(kind: .paragraph), let query = BlockRules.slashQuery(lines[0].runs.map(ProseLines.text).joined()) else {
            return hideSlash()
        }
        editor.slash = query
        let view = NSHostingView(rootView: SlashMenu(query: query, skills: model.skills.map(\.name)) { [weak self] choice in
            self?.applySlash(choice)
        })
        editor.slashView?.removeFromSuperview()
        let size = view.fittingSize
        let anchor = rects(NSRange(location: range.location, length: max(1, range.length))).first ?? .zero
        view.frame = CGRect(x: textView.textContainerOrigin.x, y: anchor.maxY + 4, width: size.width, height: size.height)
        textView.addSubview(view)
        editor.slashView = view
    }

    func hideSlash() {
        editor.slash = nil
        editor.slashView?.removeFromSuperview()
        editor.slashView = nil
    }

    /// A conversion turns the slash's line into an empty line of its kind in place; a
    /// formula, code or a table replaces the block and opens in its own editor.
    func applySlash(_ choice: SlashMenu.Choice) {
        guard let editing, let range = editorRange else { return }
        hideSlash()
        switch choice {
        case .convert(let item):
            let line: LineStyle?
            switch item {
            case .paragraph: line = LineStyle(kind: .paragraph)
            case .heading: line = LineStyle(kind: .heading(2))
            case .subheading: line = LineStyle(kind: .heading(3))
            case .bulleted: line = LineStyle(kind: .bullet)
            case .numbered: line = LineStyle(kind: .numbered(1))
            case .quote: line = LineStyle(kind: .paragraph, quoted: true)
            default: line = nil
            }
            if let line {
                editor.emptyStyle = line
                let fresh = NSAttributedString(string: line.marker, attributes: [.emaMarker: true, .emaLine: line.encoded])
                replaceInEditor(range, with: fresh, caret: range.location + fresh.length)
                cleanTypingAttributes()
                return
            }
            let template: String
            switch item {
            case .formula: template = "$$\n\n$$"
            case .code: template = "```\n\n```"
            case .table: template = "|  |  |\n| --- | --- |\n|  |  |"
            default:
                // An image: the panel, the line written where this block was.
                dropSlashLine()
                model.liveEdit("")
                let at = editing.ref.at
                let since = model.replacements(file)
                Task {
                    await model.close()
                    applyPlan()
                    let place = model.placed(file).last { $0.at < at }?.at
                    pickImage(near: place, after: true, since: since)
                }
                return
            }
            dropSlashLine()
            model.liveEdit(template)
            let ref = editing.ref
            Task {
                await model.close()
                applyPlan()
                await model.open(ref)
                showBoxEditor()
            }
        case .skill(let name):
            dropSlashLine()
            model.liveEdit("")
            Task {
                await model.close()
                applyPlan()
            }
            hooks.onAsk(AgentAsk(selection: nil, section: nil, command: name, send: true))
        }
    }

    /// The `/…` line a choice replaces is never handed on: neither its pause nor the close
    /// writes it back over what the choice wrote.
    private func dropSlashLine() {
        editor.pending?.cancel()
        editor.pending = nil
        model.editorFlush = nil
    }
}
