import Foundation

// An edited block back to markdown: the canonical serializer of `apps/web/app/lib/richdoc.ts`,
// ported over the app's own content model in place of TipTap's JSON (docs/web.md § Editing,
// *One parser, and only edited blocks are rewritten*). A block whose canonical form did not
// change is written as its original bytes; only a changed one takes this form.

struct InlineMarks: OptionSet, Hashable, Sendable {
    let rawValue: Int
    static let bold = InlineMarks(rawValue: 1)
    static let italic = InlineMarks(rawValue: 2)
    static let code = InlineMarks(rawValue: 4)
    static let superscript = InlineMarks(rawValue: 8)
    static let `subscript` = InlineMarks(rawValue: 16)
}

/// One piece of a text block's inline content, as an editor holds it.
enum InlineRun: Equatable, Sendable {
    case text(String, InlineMarks)
    case math(String, InlineMarks)
    case hardBreak
    /// A section link: one atom that keeps its source byte for byte.
    case sectionLink(src: String, label: String, anchor: String)
}

/// One block as an editor holds it.
indirect enum EditorNode: Equatable, Sendable {
    case paragraph([InlineRun])
    case heading(level: Int, [InlineRun])
    case list(ordered: Bool, start: Int, items: [[InlineRun]])
    /// Rows of cells, the header first; `src` is the table's source, whose rule row is kept.
    case table(rows: [[[InlineRun]]], src: String?)
    case blockMath(String)
    case codeBlock(language: String?, text: String)
    /// A shape with no editable form (a contents run, a figure, an image, a comment, a rule).
    case raw(String)
    case quote([EditorNode])
}

enum Canonical {
    // MARK: Markdown to content

    static func runs(_ segments: [InlineSegment], _ marks: InlineMarks = []) -> [InlineRun] {
        var runs: [InlineRun] = []
        for segment in segments {
            switch segment {
            case .text(let text):
                if !text.isEmpty { runs.append(.text(text, marks)) }
            case .math(let tex):
                runs.append(.math(tex, marks))
            case .strong(let inner, _):
                runs += self.runs(inner, marks.union(.bold))
            case .em(let inner, _):
                runs += self.runs(inner, marks.union(.italic))
            case .sup(let inner, _):
                runs += self.runs(inner, marks.union(.superscript))
            case .sub(let inner, _):
                runs += self.runs(inner, marks.union(.subscript))
            case .code(let text, _):
                if !text.isEmpty { runs.append(.text(text, marks.union(.code))) }
            case .br:
                runs.append(.hardBreak)
            case .cite(_, let label, let anchor, let src):
                runs.append(.sectionLink(src: src, label: label, anchor: anchor))
            }
        }
        return runs
    }

    static func runs(_ text: String, _ options: InlineOptions = InlineOptions()) -> [InlineRun] {
        runs(Inline.parseInline(text, options))
    }

    /// One parsed block as the node an editor holds (`blockNode`).
    static func node(_ block: ResultBlock, _ options: InlineOptions = InlineOptions()) -> EditorNode {
        switch block.kind {
        case .paragraph(let text):
            return .paragraph(runs(text, options))
        case .heading(let text, let level):
            return .heading(level: level, runs(text, options))
        case .list(let ordered, let items, let start):
            return .list(ordered: ordered, start: start ?? 1, items: items.map { runs($0, options) })
        case .quote(let blocks):
            let content = blocks.map { node($0, options) }
            return .quote(content.isEmpty ? [.paragraph([])] : content)
        case .table(let header, let rows):
            let width = max(header.count, rows.map(\.count).max() ?? 0, 1)
            let row: ([String]) -> [[InlineRun]] = { cells in
                (0..<width).map { column in column < cells.count ? runs(cells[column], options) : [] }
            }
            return .table(rows: [row(header)] + rows.map(row), src: block.src)
        case .math(let text):
            return .blockMath(text)
        case .code(let text, let lang):
            return .codeBlock(language: lang, text: text)
        case .toc, .figure, .image, .comment, .rule:
            return .raw(block.src)
        }
    }

    // MARK: Content to markdown

    /// Plain text as markdown `parseInline` reads back as the same text. Walked by Unicode
    /// scalar, so a character outside the Basic Multilingual Plane is never split.
    static func escapeText(_ text: String, inTable: Bool) -> String {
        var out = ""
        let scalars = Array(text.unicodeScalars)
        func isWord(_ at: Int) -> Bool {
            guard scalars.indices.contains(at) else { return false }
            return Inline.wordChar.test(String(scalars[at]))
        }
        for (index, scalar) in scalars.enumerated() {
            let char = String(scalar)
            let next = index + 1 < scalars.count ? String(scalars[index + 1]) : nil
            switch char {
            case "\\":
                out += next == nil || Inline.escapable.test(next!) ? "\\\\" : "\\"
            case "*", "`":
                out += "\\" + char
            case "_":
                out += isWord(index - 1) && isWord(index + 1) ? "_" : "\\_"
            case "<" where scriptTagAt.test(String(String.UnicodeScalarView(scalars[index...]))):
                out += "\\<"
            case "|" where inTable:
                out += "\\|"
            default:
                out += char
            }
        }
        return out
    }

    private static let scriptTagAt = Pattern(#"^<(?:br\s*/?|sup|sub)>"#, caseInsensitive: true)
    private static let edgeSpace = Pattern(#"^(\s*)([\s\S]*?)(\s*)$"#)

    /// A run's markdown inside the markers of its marks.
    static func wrapMarks(_ markdown: String, _ marks: InlineMarks) -> String {
        var inner = markdown
        if marks.contains(.italic) { inner = "*\(inner)*" }
        if marks.contains(.bold) { inner = "**\(inner)**" }
        if marks.contains(.superscript) { inner = "<sup>\(inner)</sup>" }
        if marks.contains(.subscript) { inner = "<sub>\(inner)</sub>" }
        return inner
    }

    /// Stands in for a formula or a code span while the line's dollars are checked.
    private static let held = "\u{E000}"

    /// A textblock's inline content as one line of markdown (`serializeInline`).
    static func serializeInline(_ content: [InlineRun], inTable: Bool = false) -> String {
        var runs: [InlineRun] = []
        for run in content {
            if case .text(let text, let marks) = run, case .text(let last, let lastMarks) = runs.last, marks == lastMarks {
                runs[runs.count - 1] = .text(last + text, marks)
            } else {
                runs.append(run)
            }
        }
        var heldPieces: [String] = []
        func hold(_ markdown: String) -> String {
            heldPieces.append(markdown)
            return held
        }
        let pieces: [String] = runs.enumerated().map { index, run in
            switch run {
            case .hardBreak:
                return "<br>"
            case .sectionLink(let src, _, _):
                return hold(src)
            case .math(let raw, let marks):
                let latex = raw.jsTrimmed
                if latex.isEmpty { return "" }
                if !marks.isEmpty {
                    return wrapMarks(hold("$\(latex)$"), marks)
                }
                if index + 1 < runs.count, case .text(let nextText, _) = runs[index + 1], let first = nextText.unicodeScalars.first, ("0"..."9").contains(first) {
                    return hold("$\(latex)$\u{200B}")
                }
                return hold("$\(latex)$")
            case .text(let text, let marks):
                let match = edgeSpace.exec(text)
                let lead = match?[1] ?? ""
                let body = match?[2] ?? ""
                let trail = match?[3] ?? ""
                if body.isEmpty {
                    return escapeText(text, inTable: inTable)
                }
                var inner: String
                if marks.contains(.code), !body.contains("`"), !body.contains("\n") {
                    inner = hold("`\(inTable ? body.replacingOccurrences(of: "|", with: "\\|") : body)`")
                } else {
                    inner = escapeText(body, inTable: inTable)
                    if index + 1 < runs.count, case .math = runs[index + 1], trail.isEmpty, inner.jsEndsWith("$"), !Inline.isEscaped(inner, inner.jsLength - 1) {
                        inner = inner.jsDropLast(1) + "\\$"
                    }
                }
                return lead + wrapMarks(inner, marks.subtracting(.code)) + trail
            }
        }
        var line = pieces.reduce("") { out, piece in
            out.jsEndsWith("*") && piece.jsStartsWith("*") ? out + "\u{200B}" + piece : out + piece
        }
        var index = 0
        while index < line.jsLength {
            if line.jsUnit(index) == 36, !Inline.isEscaped(line, index), Inline.mathSpanAt(line, index) != nil {
                line = line.jsSlice(0, index) + "\\" + line.jsSlice(index)
                index += 1
            }
            index += 1
        }
        var next = 0
        return line.components(separatedBy: held).enumerated().map { offset, part in
            guard offset > 0 else { return part }
            defer { next += 1 }
            return (next < heldPieces.count ? heldPieces[next] : "") + part
        }
        .joined()
    }

    private static let lineStartsBlock = Pattern(#"^(#|>|[-+*]\s|\d{1,9}[.)]\s|\$\$|```|~~~|<!--|!\[)"#)
    private static let leadingDigits = Pattern(#"^\d{1,9}"#)
    private static let lastDot = Pattern(#"\.(?=[^.]*$)"#)

    /// A line with its leading characters escaped where they would start another block.
    static func escapeLineStart(_ line: String) -> String {
        let text = Markdown.readsAsTocRow(line) ? lastDot.replacingFirst(in: line) { _ in "\\." } : line
        if lineStartsBlock.test(text) || Markdown.thematicBreak.test(text) {
            if let marker = leadingDigits.exec(text) {
                return marker.whole + "\\" + text.jsSlice(marker.length)
            }
            return "\\" + text
        }
        return text
    }

    static func paragraphLine(_ content: [InlineRun]) -> String {
        escapeLineStart(serializeInline(content))
    }

    private static let captionBreaks = Pattern(#"\s*\n+\s*"#)
    private static let captionMarker = Pattern(#"^(#{1,6}|[-+*]|\d{1,9}[.)])\s+"#)

    /// A figure caption: one line, never starting another block.
    static func captionLine(_ markdown: String) -> String {
        let line = captionBreaks.replacingAll(in: markdown, with: " ").jsTrimmed
        return line.isEmpty ? "" : escapeLineStart(captionMarker.replacingFirst(in: line) { _ in "" })
    }

    /// A node inside a list item or a table cell as lines of inline markdown.
    static func inlineLines(_ node: EditorNode, inTable: Bool) -> [String] {
        switch node {
        case .paragraph(let content), .heading(_, let content):
            return [serializeInline(content, inTable: inTable)]
        case .blockMath(let latex):
            return [serializeInline([.math(captionBreaks.replacingAll(in: latex, with: " "), [])], inTable: inTable)]
        case .codeBlock(_, let text):
            return text.jsSplit("\n").map { serializeInline($0.isEmpty ? [] : [.text($0, .code)], inTable: inTable) }
        case .raw(let source):
            return [source]
        case .list(_, _, let items):
            return items.map { serializeInline($0, inTable: inTable) }
        case .quote(let nodes):
            return nodes.flatMap { inlineLines($0, inTable: inTable) }
        case .table(let rows, _):
            return rows.flatMap { $0 }.map { serializeInline($0, inTable: inTable) }
        }
    }

    static func serializeTable(_ rows: [[[InlineRun]]], src: String?) -> String {
        let cells = rows.map { row in row.map { serializeInline($0, inTable: true) } }
        let width = max(1, cells.map(\.count).max() ?? 0)
        func line(_ row: [String]) -> String {
            "| " + (0..<width).map { $0 < row.count ? row[$0] : "" }.joined(separator: " | ") + " |"
        }
        let header = cells.first ?? []
        return ([line(header), tableRule(src, width: width)] + cells.dropFirst().map(line)).joined(separator: "\n")
    }

    /// The table's own rule row while it has as many columns, plain `---` rules otherwise.
    static func tableRule(_ source: String?, width: Int) -> String {
        let rule = (source ?? "").jsSplit("\n").map(\.jsTrimmed).first { Markdown.isTableRule($0) }
        if let rule {
            var inner = rule
            if inner.jsStartsWith("|") { inner = inner.jsSlice(1) }
            if inner.jsEndsWith("|") { inner = inner.jsDropLast(1) }
            if inner.components(separatedBy: "|").count == width {
                return rule
            }
        }
        return "| " + Array(repeating: "---", count: width).joined(separator: " | ") + " |"
    }

    private static let fenceInCode = Pattern(#"^(\s*)(```|~~~|<!--\s*page:)"#, multiline: true)

    /// One block in its canonical markdown form; "" for one with nothing in it.
    static func serialize(_ node: EditorNode) -> String {
        switch node {
        case .paragraph(let content):
            return paragraphLine(content)
        case .heading(let level, let content):
            let text = serializeInline(content)
            return text.isEmpty ? "" : String(repeating: "#", count: level) + " " + text
        case .list(let ordered, let start, let items):
            let lines = items.map { serializeInline($0) }.filter { !$0.isEmpty }
            return lines.enumerated().map { index, item in
                if ordered { return "\(start + index). \(item)" }
                return Markdown.thematicBreak.test("- \(item)") ? "- \\\(item)" : "- \(item)"
            }
            .joined(separator: "\n")
        case .table(let rows, let src):
            return serializeTable(rows, src: src)
        case .blockMath(let raw):
            let latex = raw.jsTrimmed
            return latex.isEmpty ? "" : "$$\n\(latex)\n$$"
        case .codeBlock(let language, let text):
            let guarded = fenceInCode.replacingAll(in: text, with: "$1\u{200B}$2")
            return "```\(language ?? "")\n\(guarded)\n```"
        case .raw(let source):
            return source
        case .quote(let nodes):
            return quoteLines(nodes.map(serialize).filter { !$0.isEmpty }.joined(separator: "\n\n"))
        }
    }

    /// Markdown as a quote's lines: `> ` before each, `>` alone on a blank one.
    static func quoteLines(_ markdown: String) -> String {
        guard !markdown.isEmpty else { return "" }
        return markdown.jsSplit("\n").map { $0.isBlank ? ">" : "> \($0)" }.joined(separator: "\n")
    }

    /// A quote's content: its lines with `>` and one space removed.
    static func unquoted(_ src: String) -> String {
        src.jsSplit("\n").map { line in Markdown.quoteMarker.replacingFirst(in: line) { _ in "" } }.joined(separator: "\n")
    }

    /// The canonical form of a block as an editor would open it: what an unchanged block is
    /// compared by.
    static func canonical(_ block: ResultBlock, _ options: InlineOptions = InlineOptions()) -> String {
        serialize(node(block, options))
    }

    /// An edited block's markdown: its own bytes while its canonical form is unchanged.
    static func writeBack(_ edited: EditorNode, original: ResultBlock, _ options: InlineOptions = InlineOptions()) -> String {
        let fresh = serialize(edited)
        return fresh == canonical(original, options) ? original.src : fresh
    }

    // MARK: Turning a block into another

    /// A block's kind as *Turn into…* names it, or nil for the kinds that cannot be turned.
    static func kindName(_ block: ResultBlock) -> TurnKind? {
        switch block.kind {
        case .paragraph: .paragraph
        case .heading(_, let level): level >= 3 ? .subheading : .heading
        case .list(let ordered, _, _): ordered ? .numbered : .bulleted
        case .quote: .quote
        case .math: .formula
        case .code: .code
        default: nil
        }
    }

    private static func literalInline(_ text: String) -> [InlineRun] {
        var content: [InlineRun] = []
        for (index, line) in text.jsSplit("\n").enumerated() {
            if index > 0 { content.append(.hardBreak) }
            if !line.isEmpty { content.append(.text(line, [])) }
        }
        return content
    }

    private static func inlineRuns(_ block: ResultBlock) -> [[InlineRun]] {
        switch block.kind {
        case .paragraph(let text), .heading(let text, _):
            return [runs(text)]
        case .list(_, let items, _):
            return items.map { runs($0) }
        case .math(let text):
            let latex = captionBreaks.replacingAll(in: text, with: " ").jsTrimmed
            return [latex.isEmpty ? [] : [.math(latex, [])]]
        case .code(let text, _):
            return [literalInline(text)]
        default:
            return []
        }
    }

    private static func textAsWritten(_ block: ResultBlock) -> String {
        switch block.kind {
        case .paragraph(let text), .heading(let text, _), .code(let text, _):
            return text
        case .list(_, let items, _):
            return items.joined(separator: "\n")
        case .quote:
            return unquoted(block.src).jsTrimmed
        default:
            return block.src
        }
    }

    private static func convertParsed(_ block: ResultBlock, to: TurnKind) -> String? {
        guard let from = kindName(block), from != to else { return nil }
        switch to {
        case .quote:
            return quoteLines(block.src)
        case .code:
            return serialize(.codeBlock(language: nil, text: block.src))
        case .formula:
            var only: String?
            if case .paragraph(let text) = block.kind {
                let segments = Inline.parseInline(text).filter { segment in
                    if case .text(let value) = segment { return !value.isBlank }
                    return true
                }
                if segments.count == 1, case .math(let tex) = segments[0] {
                    only = tex
                }
            }
            return serialize(.blockMath(only ?? textAsWritten(block)))
        default:
            break
        }
        if case .quote(let inner) = block.kind {
            let content = unquoted(block.src).jsTrimmed
            if to == .paragraph {
                return content
            }
            return inner.filter { !$0.isComment }.map { convertParsed($0, to: to) ?? $0.src }.joined(separator: "\n\n")
        }
        let lines = inlineRuns(block)
        switch to {
        case .paragraph:
            return lines.map { serialize(.paragraph($0)) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        case .heading, .subheading:
            return lines.map { serialize(.heading(level: to == .heading ? 2 : 3, $0)) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        case .bulleted, .numbered:
            return serialize(.list(ordered: to == .numbered, start: 1, items: lines))
        default:
            return nil
        }
    }

    /// A block's source turned into another kind (`convertBlock`); nil when there is nothing
    /// to write.
    static func convertBlock(_ src: String, to: TurnKind) -> String? {
        let blocks = Markdown.parseBlocks(src)
        guard blocks.count == 1, let converted = convertParsed(blocks[0], to: to) else { return nil }
        return converted == src || converted.isBlank ? nil : converted
    }
}

/// What *Turn into…* offers, in its order.
enum TurnKind: String, CaseIterable, Sendable {
    case paragraph, heading, subheading, bulleted, numbered, quote, formula, code
}

extension Canonical {
    /// The `$…$` span a typed closing dollar completes (`inlineMathAtEnd`): `text` is the line
    /// up to and including that dollar, scanned as `parseInline` scans it.
    static func inlineMathAtEnd(_ text: String) -> (index: Int, tex: String)? {
        guard text.jsEndsWith("$") else { return nil }
        var scan = 0
        let length = text.jsLength
        while scan < length {
            let open = text.jsIndexOf("$", from: scan)
            if open == -1 { return nil }
            let span = Inline.isEscaped(text, open) ? nil : Inline.mathSpanAt(text, open)
            if let span {
                if open + span.length == length {
                    return text.jsUnit(open - 1) == 36 ? nil : (open, span.tex)
                }
                scan = open + span.length
            } else {
                scan = open + 1
            }
        }
        return nil
    }
}
