import SwiftUI
import UIKit

/// One block as it reads (docs/ios-editor.md § Reading). Prose is a text view; the other
/// kinds are SwiftUI.
struct BlockContent: View {
    let block: ResultBlock
    let model: EditorModel
    let file: UndoFile
    var highlights: [(range: NSRange, current: Bool)] = []
    var actions = SelectionActions()
    var onTap: (Int) -> Void = { _ in }

    private var style: ProseStyle { .body(file) }

    var body: some View {
        if let lines = ProseLines.lines(block, EditorModel.options(file)) {
            ProseTextView(
                text: ProseRenderer.attributed(lines, style: style), style: style,
                highlights: highlights, actions: actions, onTap: onTap,
                onCite: { label, anchor in
                    model.locate(label: label, anchor: anchor, passage: nil)
                }
            )
        } else {
            switch block.kind {
            case .math(let tex):
                MathBlockView(tex: tex, size: style.bodySize)
                    .contentShape(Rectangle())
                    .onTapGesture { onTap(0) }
            case .code(let text, _):
                ScrollView(.horizontal) {
                    Text(verbatim: text)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(12)
                }
                .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 8))
                .onTapGesture { onTap(0) }
            case .table(let header, let rows):
                TableBlockView(header: header, rows: rows, style: style)
                    .onTapGesture { onTap(0) }
            case .figure(_, _, _, let caption), .image(_, _, let caption):
                FigureBlockView(block: block, caption: caption, model: model, style: style)
                    .onTapGesture { onTap(0) }
            case .toc(let entries):
                TocBlockView(entries: entries)
                    .onTapGesture { onTap(0) }
            case .quote(let blocks):
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 1.5).fill(.quaternary).frame(width: 3)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(blocks.enumerated()), id: \.offset) { _, inner in
                            BlockContent(block: inner, model: model, file: file, onTap: onTap)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            case .rule:
                Rectangle().fill(.quaternary).frame(width: 80, height: 1).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            case .comment, .paragraph, .heading, .list:
                EmptyView()
            }
        }
    }
}

/// A display formula centred in a box that scrolls sideways only; its `\tag` at the right.
/// One that fails shows its source verbatim in mono.
struct MathBlockView: View {
    let tex: String
    let size: CGFloat

    var body: some View {
        if let rendered = MathRenderer.render(tex, size: size * 1.1, color: .label, display: true) {
            HStack(spacing: 8) {
                ScrollView(.horizontal) {
                    Image(uiImage: rendered.image)
                        .accessibilityLabel(Text(verbatim: tex))
                        .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .frame(maxWidth: .infinity)
                if let tag = rendered.tag, !tag.isEmpty {
                    Text(verbatim: "(\(tag))")
                        .font(.system(size: size))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        } else {
            ScrollView(.horizontal) {
                Text(verbatim: tex)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }
}

struct TableBlockView: View {
    let header: [String]
    let rows: [[String]]
    let style: ProseStyle

    private var width: Int { max(header.count, rows.map(\.count).max() ?? 0, 1) }

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                row(header, isHeader: true)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, cells in
                    Divider()
                    row(cells, isHeader: false)
                }
            }
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(.quaternary) }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func row(_ cells: [String], isHeader: Bool) -> some View {
        GridRow {
            ForEach(0..<width, id: \.self) { column in
                let cell = column < cells.count ? cells[column] : ""
                let marks: InlineMarks = isHeader ? .bold : []
                let runs = Canonical.runs(cell).map { run -> InlineRun in
                    if case .text(let text, let own) = run { return .text(text, own.union(marks)) }
                    return run
                }
                ProseTextView(text: ProseRenderer.attributed([ProseLine(style: LineStyle(kind: .paragraph), runs: runs)], style: style), style: style)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(minWidth: 60, alignment: .leading)
            }
        }
    }
}

/// A figure or an inserted image, from the data plane; the dashed frame where its picture
/// is not there. The caption is the line under the placeholder and nothing else.
struct FigureBlockView: View {
    let block: ResultBlock
    let caption: String?
    let model: EditorModel
    let style: ProseStyle
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: min(image.size.width, 900), maxHeight: 640)
                        .frame(maxWidth: .infinity)
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .foregroundStyle(.tertiary)
                        .frame(height: 160)
                        .overlay {
                            if !failed { ProgressView() }
                        }
                }
            }
            .accessibilityLabel(Text(caption.map { Inline.inlinePlain($0) } ?? BlockRules.name(block, .localized)))
            if let caption, !caption.isBlank {
                let small = ProseStyle(file: style.file, bodySize: style.bodySize * 0.88)
                ProseTextView(text: ProseRenderer.attributed([ProseLine(style: LineStyle(kind: .paragraph), runs: Canonical.runs(caption))], style: small), style: small)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: model.picturePath(block)) {
            guard let path = model.picturePath(block) else {
                failed = true
                return
            }
            image = await model.picture(path)
            failed = image == nil
        }
    }
}

/// A contents run: a row per line, the leader drawn.
struct TocBlockView: View {
    let entries: [TocEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: Inline.inlinePlain(entry.title))
                    if let page = entry.page {
                        Text(verbatim: String(repeating: ". ", count: 40))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: page).monospacedDigit()
                    }
                }
            }
        }
        .font(.callout)
    }
}
