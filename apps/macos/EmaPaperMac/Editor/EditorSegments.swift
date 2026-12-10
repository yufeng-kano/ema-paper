import AppKit

/// One drawn piece of a file's text, in order: a block, the fold note under a collapsed
/// heading, the open editor in place of the blocks it holds, or the empty notes' faint line.
/// Every segment ends with one `\n`; blocks are set apart by paragraph spacing, never by
/// blank lines.
struct EditorSegment: Equatable {
    enum Role: Equatable {
        case block(BlockAt)
        case fold(BlockAt, count: Int)
        /// The open editor, at the block it opened on.
        case editor(BlockAt)
        case placeholder
    }

    var role: Role
    /// What it draws: two segments with one key draw the same text. The open editor's key
    /// is the key of the block it opened on, which it draws as it was read when it opens;
    /// from then on it holds what is typed (`EditorController.applyPlan`).
    var key: String
    /// Its length in the text, its `\n` included.
    var length: Int
    var block: ResultBlock?
    /// The file's first drawn block: a notes `##` there draws no hairline above it.
    var isFirst = false

    /// The block a click, a menu or the way back reaches through this segment.
    var at: BlockAt? {
        switch role {
        case .block(let at), .fold(let at, _), .editor(let at): at
        case .placeholder: nil
        }
    }
}

/// The segments a file draws and their text (docs/ios-editor.md § Reading). A pure function
/// of the model's blocks, folds and open editor, so the text and the model never disagree
/// about which range is which block. A prose block's text is exactly `ProseLines.string`
/// of its lines: a find hit's range and a click's caret are the block's start plus an offset.
@MainActor
struct EditorSegments {
    var type: ReaderType
    var dark: Bool
    /// The column's width: a contents row's page number is set against it.
    var column: CGFloat
    /// Whether a picture's request answered nothing.
    var failed: (String) -> Bool = { _ in false }
    /// Whether a picture came, as the editor remembers it: a plan reads no disk.
    var loaded: (String) -> Bool = { _ in false }
    var picturePath: (ResultBlock) -> String? = { _ in nil }
    var isEditable = false

    /// What every key starts with: a change of type, appearance or editability draws all
    /// anew.
    private var context: String { "\(type.file == .document ? "d" : "n")\(type.isColumn ? "c" : "")\(dark ? "D" : "L")" }

    /// The segments in order, each without its length (which `render` gives).
    func plan(placed: [PlacedBlock], folds: BlockRules.Folds, editing: EditorModel.Editing?, editorLength: Int) -> [EditorSegment] {
        var segments: [EditorSegment] = []
        var editorDrawn = false
        var first = true
        func editorSegment(_ editing: EditorModel.Editing) -> EditorSegment {
            EditorSegment(role: .editor(editing.ref.at), key: key(editing.original, first: first), length: editorLength, block: editing.original, isFirst: first)
        }
        for entry in placed {
            if let editing, !editorDrawn, entry.at >= editing.ref.at {
                segments.append(editorSegment(editing))
                editorDrawn = true
                first = false
            }
            if let editing, entry.at.page == editing.ref.at.page, entry.at.index >= editing.ref.at.index, entry.at.index < editing.ref.at.index + editing.span {
                continue
            }
            guard !folds.hidden.contains(entry.at), !entry.block.isComment else { continue }
            segments.append(EditorSegment(role: .block(entry.at), key: key(entry.block, first: first), length: 0, block: entry.block, isFirst: first))
            first = false
            if let count = folds.counts[entry.at] {
                segments.append(EditorSegment(role: .fold(entry.at, count: count), key: "\(context)|fold|\(entry.at.page).\(entry.at.index)|\(count)", length: 0))
            }
        }
        if let editing, !editorDrawn {
            segments.append(editorSegment(editing))
        }
        if segments.isEmpty, type.file == .notes {
            segments.append(EditorSegment(role: .placeholder, key: "\(context)|placeholder|\(isEditable)", length: 0))
        }
        return segments
    }

    /// A block's key: its source and what else changes how it draws.
    func key(_ block: ResultBlock, first: Bool) -> String {
        var key = "\(context)|b|"
        if first { key += "1" }
        switch block.kind {
        case .figure, .image:
            let path = picturePath(block)
            let state = path.map { loaded($0) ? "ok" : (failed($0) ? "x" : "…") } ?? "-"
            key += "|\(state)"
        case .toc:
            key += "|\(Int(column))"
        default:
            break
        }
        return key + "|" + block.src
    }

    // MARK: Text

    /// A segment's text, its `\n` included. The open editor's is `typed`, the text typed in
    /// it, when it holds any: drawn anew at this type and appearance, never as it opened.
    func render(_ segment: EditorSegment, typed: NSAttributedString? = nil) -> NSAttributedString {
        let out = NSMutableAttributedString()
        switch segment.role {
        case .block, .editor:
            if let typed {
                let text = NSMutableAttributedString(attributedString: typed)
                ProseRenderer.restyle(text, type: type, dark: dark)
                if segment.isFirst { Self.dropSectionRule(text, at: 0) }
                out.append(text)
            } else if let block = segment.block {
                out.append(render(block, first: segment.isFirst))
            }
        case .fold(_, let count):
            out.append(chrome(String(localized: "editor.fold.note \(count)"), link: segment.at.map { "\(Self.foldScheme):\($0.page).\($0.index)" }, size: type.foldNote))
        case .placeholder:
            out.append(chrome(String(localized: "editor.notes.placeholder"), link: isEditable ? "\(Self.newScheme):" : nil, size: type.body, faint: true))
        }
        // The line break keeps its paragraph's look and none of its last run's own.
        let last = out.length > 0 ? out.attributes(at: out.length - 1, effectiveRange: nil) : [:]
        let kept: [NSAttributedString.Key] = [.paragraphStyle, .font, .foregroundColor, .emaLine, .emaQuoted, .emaSectionRule]
        out.append(NSAttributedString(string: "\n", attributes: last.filter { kept.contains($0.key) }))
        return out
    }

    static let foldScheme = "emapaper-fold"
    static let newScheme = "emapaper-new"

    /// The first block opens no section: the line at `location` loses a notes `##`'s hairline
    /// and the room over it.
    static func dropSectionRule(_ text: NSMutableAttributedString, at location: Int) {
        guard location < text.length, text.attribute(.emaSectionRule, at: location, effectiveRange: nil) != nil else { return }
        let paragraph = (text.string as NSString).paragraphRange(for: NSRange(location: location, length: 0))
        text.removeAttribute(.emaSectionRule, range: paragraph)
        if let style = (text.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
            style.paragraphSpacingBefore = 0
            text.addAttribute(.paragraphStyle, value: style, range: paragraph)
        }
    }

    /// A line of the editor's own, never the document's text: no find, no copy.
    private func chrome(_ text: String, link: String?, size: CGFloat, faint: Bool = false) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = type.gap
        style.minimumLineHeight = (size * 1.6).rounded()
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size),
            .foregroundColor: faint ? NSColor.tertiaryLabelColor : NSColor.secondaryLabelColor,
            .paragraphStyle: style,
        ]
        if let link, let url = URL(string: link) {
            attributes[.link] = url
        }
        return NSAttributedString(string: text, attributes: attributes)
    }

    func render(_ block: ResultBlock, first: Bool) -> NSAttributedString {
        let options = EditorModel.options(type.file)
        if let lines = ProseLines.lines(block, options) {
            let text = ProseRenderer.attributed(lines, type: type, dark: dark)
            if first { Self.dropSectionRule(text, at: 0) }
            return text
        }
        switch block.kind {
        case .math(let tex):
            return boxed(.math(tex: tex, type: type, dark: dark))
        case .code(let text, _):
            return boxed(.code(text: text, type: type))
        case .table(let header, let rows):
            return boxed(.table(header: header, rows: rows, type: type, dark: dark))
        case .figure(_, _, _, let caption), .image(_, _, let caption):
            let path = picturePath(block)
            let isFigure: Bool
            if case .figure = block.kind { isFigure = true } else { isFigure = false }
            let out = NSMutableAttributedString(attributedString: boxed(.picture(path: path, figure: isFigure, failed: path.map(failed) ?? true)))
            if let caption, !caption.isBlank {
                let text = ProseRenderer.attributed([ProseLine(style: LineStyle(kind: .paragraph), runs: Canonical.runs(caption, options))], type: type.cell(type.caption), dark: dark)
                let all = NSRange(location: 0, length: text.length)
                text.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: all)
                text.enumerateAttribute(.paragraphStyle, in: all) { value, range, _ in
                    guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
                    style.alignment = .center
                    style.paragraphSpacing = type.gap
                    text.addAttribute(.paragraphStyle, value: style, range: range)
                }
                // The picture sits `--space-2` above its caption.
                setSpacing(out, 8)
                out.append(NSAttributedString(string: "\n", attributes: out.attributes(at: 0, effectiveRange: nil)))
                out.append(text)
            }
            return out
        case .toc(let entries):
            return toc(entries)
        case .quote(let blocks):
            return quote(blocks)
        case .rule:
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = 1
            style.maximumLineHeight = 1
            style.paragraphSpacing = type.gap
            return NSAttributedString(string: "\u{200B}", attributes: [.font: NSFont.systemFont(ofSize: 1), .paragraphStyle: style, .emaRule: true])
        case .comment, .paragraph, .heading, .list:
            return NSAttributedString()
        }
    }

    /// A box on a line of its own, the gap under it.
    private func boxed(_ box: BlockBox) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = type.gap
        style.alignment = .left
        return NSAttributedString(string: ProseLines.attachment, attributes: [
            .attachment: BlockAttachment(box),
            .font: NSFont.systemFont(ofSize: 1),
            .paragraphStyle: style,
        ])
    }

    private func setSpacing(_ text: NSMutableAttributedString, _ spacing: CGFloat) {
        let all = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.paragraphStyle, in: all) { value, range, _ in
            guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
            style.paragraphSpacing = spacing
            text.addAttribute(.paragraphStyle, value: style, range: range)
        }
    }

    /// A contents run: a row per line, the title left, the page right on a tab the leader
    /// is drawn over (`MdBlock.vue`, `.md-toc`).
    private func toc(_ entries: [TocEntry]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let options = EditorModel.options(type.file)
        for (index, entry) in entries.enumerated() {
            if index > 0 { out.append(NSAttributedString(string: "\n")) }
            let start = out.length
            let title = ProseRenderer.attributed([ProseLine(style: LineStyle(kind: .paragraph), runs: Canonical.runs(entry.title, options))], type: type, dark: dark)
            out.append(title)
            if let page = entry.page {
                var attributes = title.length > 0 ? title.attributes(at: title.length - 1, effectiveRange: nil) : [:]
                attributes[.attachment] = nil
                attributes[.emaMath] = nil
                attributes[.emaLeader] = true
                out.append(NSAttributedString(string: "\t", attributes: attributes))
                attributes[.emaLeader] = nil
                let number = ProseRenderer.attributed([ProseLine(style: LineStyle(kind: .paragraph), runs: Canonical.runs(page))], type: type, dark: dark)
                number.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: type.body, weight: .regular), range: NSRange(location: 0, length: number.length))
                out.append(number)
            }
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = (type.body * type.lineHeight).rounded()
            style.paragraphSpacing = index == entries.count - 1 ? type.gap : 4
            style.tabStops = [NSTextTab(textAlignment: .right, location: max(40, column - 1))]
            style.headIndent = 0
            out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: out.length - start))
        }
        return out
    }

    /// A quote holding a formula, code or a table: its blocks inset behind the bar, the prose
    /// ones as quoted lines.
    private func quote(_ blocks: [ResultBlock]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let inner = blocks.filter { !$0.isComment }
        for (index, block) in inner.enumerated() {
            if index > 0 { out.append(NSAttributedString(string: "\n", attributes: out.attributes(at: out.length - 1, effectiveRange: nil))) }
            let start = out.length
            if var lines = ProseLines.lines(block, EditorModel.options(type.file)) {
                for index in lines.indices { lines[index].style.quoted = true }
                out.append(ProseRenderer.attributed(lines, type: type, dark: dark))
            } else {
                out.append(render(block, first: false))
            }
            let range = NSRange(location: start, length: out.length - start)
            out.addAttribute(.emaQuoted, value: true, range: range)
            out.enumerateAttribute(.paragraphStyle, in: range) { value, run, _ in
                guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
                if style.headIndent < type.quoteIndent {
                    style.headIndent += type.quoteIndent
                    style.firstLineHeadIndent += type.quoteIndent
                }
                if index < inner.count - 1, NSMaxRange(run) == NSMaxRange(range) {
                    style.paragraphSpacing = type.quoteGap
                }
                out.addAttribute(.paragraphStyle, value: style, range: run)
            }
        }
        return out
    }
}
