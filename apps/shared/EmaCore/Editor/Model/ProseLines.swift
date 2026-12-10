import Foundation

/// How one line of prose is drawn and read back: a paragraph, a heading, a list item, each
/// possibly inside a quote (docs/ios-editor.md § Editing, *The editor*).
struct LineStyle: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case paragraph
        case heading(Int)
        case bullet
        case numbered(Int)
    }

    var kind: Kind
    var quoted = false

    var isItem: Bool {
        switch kind {
        case .bullet, .numbered: true
        default: false
        }
    }

    /// The marker drawn before an item's text: part of the text views' string, read back as
    /// the item's kind and never as its words.
    var marker: String {
        switch kind {
        case .bullet: "•\u{2002}"
        case .numbered(let number): "\(number).\u{2002}"
        default: ""
        }
    }

    /// As the text attribute stores it.
    var encoded: String {
        let base: String
        switch kind {
        case .paragraph: base = "p"
        case .heading(let level): base = "h\(level)"
        case .bullet: base = "b"
        case .numbered(let number): base = "n\(number)"
        }
        return quoted ? "q" + base : base
    }

    init(kind: Kind, quoted: Bool = false) {
        self.kind = kind
        self.quoted = quoted
    }

    init?(encoded: String) {
        var text = Substring(encoded)
        quoted = text.hasPrefix("q")
        if quoted { text = text.dropFirst() }
        guard let first = text.first else { return nil }
        let number = Int(text.dropFirst())
        switch first {
        case "p": kind = .paragraph
        case "h": kind = .heading(min(6, max(1, number ?? 2)))
        case "b": kind = .bullet
        case "n": kind = .numbered(number ?? 1)
        default: return nil
        }
    }
}

struct ProseLine: Equatable, Sendable {
    var style: LineStyle
    var runs: [InlineRun]
}

/// A block as lines of prose, and lines read back as markdown in the canonical form. The
/// reading view and the editor draw the same lines, so an offset in one is the same place in
/// the other, and find counts in the same string.
enum ProseLines {
    /// The object replacement character a formula is drawn as.
    static let attachment = "\u{FFFC}"
    /// A `<br>` inside a line.
    static let lineBreak = "\u{2028}"

    /// The block's lines, or nil for a block that is not prose (a formula, code, a table, a
    /// figure, a contents run, a quote holding any of those).
    static func lines(_ block: ResultBlock, _ options: InlineOptions = InlineOptions()) -> [ProseLine]? {
        switch block.kind {
        case .paragraph(let text):
            return [ProseLine(style: LineStyle(kind: .paragraph), runs: Canonical.runs(text, options))]
        case .heading(let text, let level):
            return [ProseLine(style: LineStyle(kind: .heading(level)), runs: Canonical.runs(text, options))]
        case .list(let ordered, let items, let start):
            return items.enumerated().map { index, item in
                ProseLine(style: LineStyle(kind: ordered ? .numbered((start ?? 1) + index) : .bullet), runs: Canonical.runs(item, options))
            }
        case .quote(let blocks):
            if blocks.isEmpty {
                return [ProseLine(style: LineStyle(kind: .paragraph, quoted: true), runs: [])]
            }
            var lines: [ProseLine] = []
            for inner in blocks {
                switch inner.kind {
                case .paragraph, .heading, .list:
                    for var line in self.lines(inner, options) ?? [] {
                        line.style.quoted = true
                        lines.append(line)
                    }
                default:
                    return nil
                }
            }
            return lines
        default:
            return nil
        }
    }

    static func text(_ run: InlineRun) -> String {
        switch run {
        case .text(let text, _): text
        case .math: attachment
        case .hardBreak: lineBreak
        case .sectionLink(_, let label, _): label
        }
    }

    /// The string the lines draw: each line its marker and its runs, lines apart by `\n`.
    static func string(_ lines: [ProseLine]) -> String {
        lines.map { line in line.style.marker + line.runs.map(text).joined() }.joined(separator: "\n")
    }

    /// What find matches in a block that is not prose: its words, formulas left out.
    static func findText(_ block: ResultBlock) -> String {
        func plain(_ text: String) -> String {
            Canonical.runs(text).map { run in
                if case .text(let value, _) = run { return value }
                return ""
            }
            .joined()
        }
        switch block.kind {
        case .code(let text, _):
            return text
        case .table(let header, let rows):
            return ([header] + rows).flatMap { $0 }.map(plain).joined(separator: "\n")
        case .figure(_, _, _, let caption), .image(_, _, let caption):
            return caption.map(plain) ?? ""
        case .toc(let entries):
            return entries.map { plain($0.title) + " " + ($0.page ?? "") }.joined(separator: "\n")
        case .quote(let blocks):
            return blocks.map { lines($0).map(string) ?? findText($0) }.joined(separator: "\n")
        case .paragraph, .heading, .list:
            return lines(block).map(string) ?? ""
        case .math, .comment, .rule:
            return ""
        }
    }

    // MARK: Reading back

    /// The nodes the lines make: consecutive items of one kind a list, consecutive quoted
    /// lines a quote, every other line a block of its own. An empty paragraph is none.
    static func nodes(_ lines: [ProseLine]) -> [EditorNode] {
        var nodes: [EditorNode] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.style.quoted {
                var inner: [ProseLine] = []
                while index < lines.count, lines[index].style.quoted {
                    var plain = lines[index]
                    plain.style.quoted = false
                    inner.append(plain)
                    index += 1
                }
                let content = self.nodes(inner)
                nodes.append(.quote(content.isEmpty ? [.paragraph([])] : content))
                continue
            }
            switch line.style.kind {
            case .paragraph:
                nodes.append(.paragraph(line.runs))
                index += 1
            case .heading(let level):
                nodes.append(.heading(level: level, line.runs))
                index += 1
            case .bullet, .numbered:
                let ordered: Bool
                let start: Int
                if case .numbered(let number) = line.style.kind {
                    ordered = true
                    start = number
                } else {
                    ordered = false
                    start = 1
                }
                var items: [[InlineRun]] = []
                while index < lines.count, !lines[index].style.quoted, lines[index].style.isItem {
                    let isNumbered: Bool
                    if case .numbered = lines[index].style.kind { isNumbered = true } else { isNumbered = false }
                    guard isNumbered == ordered else { break }
                    items.append(lines[index].runs)
                    index += 1
                }
                nodes.append(.list(ordered: ordered, start: start, items: items))
            }
        }
        return nodes
    }

    /// The lines as markdown: one block of them its own bytes while its canonical form is
    /// the block's as opened; several blocks (Enter made new ones) each in canonical form.
    /// "" when nothing is left.
    static func markdown(_ lines: [ProseLine], original: ResultBlock?, _ options: InlineOptions = InlineOptions()) -> String {
        let nodes = Self.nodes(lines)
        if nodes.count == 1, let original {
            return Canonical.writeBack(nodes[0], original: original, options)
        }
        let parts = nodes.map(Canonical.serialize).filter { !$0.isEmpty }
        if parts.count == 1, let original, parts[0] == Canonical.canonical(original, options) {
            return original.src
        }
        return parts.joined(separator: "\n\n")
    }
}
