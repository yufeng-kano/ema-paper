import SwiftUI
import UIKit

/// The editor open on one block, drawn where the block was (docs/ios-editor.md § Editing):
/// the line editor for prose, a TeX field over a live preview for a formula, a plain field
/// for code, a grid for a table, a caption field for a figure or an image, and the source
/// itself for the rest. Each hands its markdown to `EditorModel.liveEdit`.
struct BlockEditor: View {
    let editing: EditorModel.Editing
    let model: EditorModel
    var actions = SelectionActions()
    var onAsk: @MainActor (AgentAsk) -> Void = { _ in }
    var onPickImage: () -> Void = {}

    var body: some View {
        let block = editing.original
        let options = EditorModel.options(editing.ref.file)
        Group {
            if let lines = ProseLines.lines(block, options) {
                ProseEditor(editing: editing, lines: lines, model: model, actions: actions, onAsk: onAsk, onPickImage: onPickImage)
            } else {
                switch block.kind {
                case .math(let tex):
                    MathEditor(tex: tex, original: block, model: model)
                case .code(let text, let lang):
                    CodeEditor(text: text, language: lang, original: block, model: model)
                case .table(let header, let rows):
                    TableEditor(header: header, rows: rows, original: block, model: model)
                case .figure(_, _, _, let caption), .image(_, _, let caption):
                    CaptionEditor(caption: caption ?? "", original: block, model: model)
                default:
                    SourceEditor(source: block.src, model: model)
                }
            }
        }
        .padding(6)
        .background(Color.accentColor.opacity(0.06), in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(0.35)) }
    }
}

/// The line editor over paragraphs, headings, items and quote lines, with the slash menu.
private struct ProseEditor: View {
    let editing: EditorModel.Editing
    let lines: [ProseLine]
    let model: EditorModel
    let actions: SelectionActions
    let onAsk: @MainActor (AgentAsk) -> Void
    let onPickImage: () -> Void
    @State private var text: NSAttributedString?
    @State private var version = 0
    @State private var slash: String?

    private var style: ProseStyle { .body(editing.ref.file) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProseTextView(
                text: text ?? ProseRenderer.attributed(lines, style: style), style: style,
                isEditable: true, caret: editing.caret, version: version, actions: actions,
                onChange: { changed in
                    model.liveEdit(ProseLines.markdown(ProseRenderer.lines(changed), original: editing.original, EditorModel.options(editing.ref.file)))
                },
                onEnd: {
                    // Escape closes an open slash menu first.
                    if slash != nil {
                        slash = nil
                    } else {
                        Task { await model.close() }
                    }
                },
                model: model,
                onSlash: { slash = $0 },
                onSlashReturn: {
                    guard let query = slash, let first = SlashMenu.choices(query: query, skills: model.skills.map(\.name)).first else { return false }
                    apply(first)
                    return true
                }
            )
            if let slash {
                SlashMenu(query: slash, skills: model.skills.map(\.name)) { choice in
                    apply(choice)
                }
            }
        }
    }

    /// A conversion turns the slash's line into an empty line of its kind in place; a
    /// formula, code or a table replaces the block and opens in its own editor.
    private func apply(_ choice: SlashMenu.Choice) {
        slash = nil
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
                let fresh = ProseRenderer.attributed([ProseLine(style: line, runs: [])], style: style)
                text = fresh
                version += 1
                model.liveEdit("")
                return
            }
            let template: String
            switch item {
            case .formula: template = "$$\n\n$$"
            case .code: template = "```\n\n```"
            case .table: template = "|  |  |\n| --- | --- |\n|  |  |"
            default:
                // An image: the pickers, the line written where this block was.
                model.liveEdit("")
                onPickImage()
                Task { await model.close() }
                return
            }
            model.liveEdit(template)
            let ref = editing.ref
            Task {
                await model.close()
                await model.open(ref)
            }
        case .skill(let name):
            model.liveEdit("")
            Task { await model.close() }
            onAsk(AgentAsk(selection: nil, section: nil, command: name, send: true))
        }
    }
}

/// The slash menu: the conversions and the skills, filtered by what follows the slash.
struct SlashMenu: View {
    enum Choice {
        case convert(BlockRules.SlashItem)
        case skill(String)
    }

    let query: String
    let skills: [String]
    let choose: (Choice) -> Void

    /// What the filter matches, conversions first: Return takes the first.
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
                            Text(item.title)
                            Spacer()
                            Text(verbatim: item.markdown).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if !matchedSkills.isEmpty {
                Text("editor.slash.skills").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 6)
                ForEach(matchedSkills, id: \.self) { name in
                    Button { choose(.skill(name)) } label: {
                        Text(verbatim: name).padding(.horizontal, 10).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: 320, alignment: .leading)
        .padding(.bottom, 6)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
    }
}

extension BlockRules.SlashItem {
    var title: String {
        if let kind = turnKind { return kind.title }
        switch self {
        case .table: return String(localized: "editor.kind.table")
        default: return String(localized: "editor.kind.image")
        }
    }
}

/// Finishes an editor: ⌘↩ and the button.
private struct DoneButton: View {
    let model: EditorModel
    var flush: () -> Void

    var body: some View {
        Button("editor.done") {
            flush()
            Task { await model.close() }
        }
        .keyboardShortcut(.return, modifiers: .command)
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
    }
}

/// A display formula: the TeX over a live preview.
private struct MathEditor: View {
    @State var tex: String
    let original: ResultBlock
    let model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("editor.math.source").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $tex)
                .font(.system(.callout, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .frame(minHeight: 60, maxHeight: 220)
                .scrollContentBackground(.hidden)
            if !tex.isBlank {
                MathBlockView(tex: tex, size: ProseStyle.body(.document).bodySize)
            }
            HStack {
                Spacer()
                DoneButton(model: model, flush: write)
            }
        }
        .onChange(of: tex) { write() }
        .onKeyPress(.escape) {
            write()
            Task { await model.close() }
            return .handled
        }
    }

    private func write() {
        model.liveEdit(Canonical.writeBack(.blockMath(tex), original: original))
    }
}

private struct CodeEditor: View {
    @State var text: String
    let language: String?
    let original: ResultBlock
    let model: EditorModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextEditor(text: $text)
                .font(.system(.callout, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .frame(minHeight: 80, maxHeight: 400)
                .scrollContentBackground(.hidden)
            DoneButton(model: model, flush: write)
        }
        .onChange(of: text) { write() }
        .onKeyPress(.escape) {
            write()
            Task { await model.close() }
            return .handled
        }
    }

    private func write() {
        model.liveEdit(Canonical.writeBack(.codeBlock(language: language, text: text), original: original))
    }
}

/// A table: its cells' markdown in a grid, a row and a column to add.
private struct TableEditor: View {
    @State private var cells: [[String]]
    let original: ResultBlock
    let model: EditorModel

    init(header: [String], rows: [[String]], original: ResultBlock, model: EditorModel) {
        let width = max(header.count, rows.map(\.count).max() ?? 0, 1)
        let pad: ([String]) -> [String] = { row in (0..<width).map { $0 < row.count ? row[$0] : "" } }
        _cells = State(initialValue: [pad(header)] + rows.map(pad))
        self.original = original
        self.model = model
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
                DoneButton(model: model, flush: write)
            }
            .controlSize(.small)
        }
        .onChange(of: cells) { write() }
    }

    private func write() {
        let rows = cells.map { row in row.map { Canonical.runs($0) } }
        model.liveEdit(Canonical.writeBack(.table(rows: rows, src: original.src), original: original))
    }
}

/// A figure's or an image's caption: one line under its placeholder.
private struct CaptionEditor: View {
    @State var caption: String
    let original: ResultBlock
    let model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FigureBlockView(block: ResultBlock(kind: original.kind, src: original.src), caption: nil, model: model, style: .body(.document))
            HStack {
                TextField("editor.caption", text: $caption, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { write(); Task { await model.close() } }
                DoneButton(model: model, flush: write)
            }
        }
        .onChange(of: caption) { write() }
    }

    private func write() {
        let placeholder = original.src.jsSplit("\n").first ?? original.src
        let line = Canonical.captionLine(caption)
        let markdown = line.isEmpty ? placeholder : "\(placeholder)\n\(line)"
        model.liveEdit(caption == (original.caption ?? "") ? original.src : markdown)
    }
}

/// A block with no editor of its own (a contents run, a quote holding a formula or code):
/// its source, byte for byte.
private struct SourceEditor: View {
    @State var source: String
    let model: EditorModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextEditor(text: $source)
                .font(.system(.callout, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .frame(minHeight: 60, maxHeight: 400)
                .scrollContentBackground(.hidden)
            DoneButton(model: model) { model.liveEdit(source) }
        }
        .onChange(of: source) { model.liveEdit(source) }
    }
}
