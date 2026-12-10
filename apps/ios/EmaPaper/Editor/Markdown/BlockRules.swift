import Foundation

// The block rules that need no view: a block's name, what *Ask* and *Translate* say they act
// on, what a collapsed section hides, the rows a move steps over, and the slash menu's
// conversions (`apps/web/app/lib/blocks.ts`, `apps/web/app/lib/slash.ts`).

/// The words a name is built from, in the reader's language.
struct NameText: Sendable {
    var formula: String
    var formulaTag: @Sendable (String) -> String
    var quoted: @Sendable (String) -> String
    var figure: @Sendable (String) -> String
    var figureBare: String
    var image: @Sendable (String) -> String
    var imageBare: String
}

enum AskKind: Sendable {
    case paragraph, section, formula, block
}

enum BlockRules {
    private static let nameChars = 24
    private static let headingNameChars = 60
    private static let tag = Pattern(#"\\tag\*?\{([^}]*)\}"#)

    /// Words cut to `chars` code points, at a space where there is one, with an ellipsis.
    static func cutWords(_ text: String, _ chars: Int) -> String {
        let points = Array(text.unicodeScalars)
        guard points.count > chars else { return text }
        let head = String(String.UnicodeScalarView(points.prefix(chars)))
        if let space = head.lastIndex(of: " "), space > head.startIndex {
            return String(head[..<space]).jsTrimmedEnd + "…"
        }
        return head.jsTrimmedEnd + "…"
    }

    /// The `\tag` of a formula, trimmed.
    static func formulaTag(_ tex: String) -> String? {
        tag.exec(tex)?[1]?.jsTrimmed
    }

    /// A block's name, as the handle's label and a move say it (`blockName`).
    static func name(_ block: ResultBlock, _ text: NameText, _ options: InlineOptions = InlineOptions()) -> String {
        switch block.kind {
        case .math(let tex):
            if let tag = formulaTag(tex), !tag.isEmpty { return text.formulaTag(tag) }
            return text.formula
        case .figure(_, _, _, let caption):
            let words = caption.map { Inline.inlinePlain($0, options) } ?? ""
            return words.isEmpty ? text.figureBare : text.figure(cutWords(Inline.firstWords(words), nameChars))
        case .image(_, _, let caption):
            let words = caption.map { Inline.inlinePlain($0, options) } ?? ""
            return words.isEmpty ? text.imageBare : text.image(cutWords(Inline.firstWords(words), nameChars))
        default:
            let words = Inline.blockPlain(block, options)
            if block.isHeading {
                return text.quoted(cutWords(words, headingNameChars))
            }
            return text.quoted(cutWords(Inline.firstWords(words), nameChars))
        }
    }

    static func askKind(_ block: ResultBlock) -> AskKind {
        switch block.kind {
        case .paragraph: .paragraph
        case .heading: .section
        case .math: .formula
        default: .block
        }
    }

    /// Whether `/translate` has prose to translate in a block.
    static func translatable(_ block: ResultBlock) -> Bool {
        switch block.kind {
        case .paragraph, .heading, .list, .quote: true
        case .figure(_, _, _, let caption), .image(_, _, let caption): caption != nil
        default: false
        }
    }

    // MARK: Folds

    /// What the collapsed headings hide, by place, and each drawn fold's count of hidden
    /// blocks, comments not counted.
    struct Folds: Equatable, Sendable {
        var hidden: Set<BlockAt> = []
        var counts: [BlockAt: Int] = [:]
    }

    /// The folds the collapsed slugs make. A heading inside a collapsed section is hidden with
    /// it, its own fold not drawn.
    static func folds(_ placed: [PlacedBlock], _ outline: [OutlineEntry], collapsed: Set<String>) -> Folds {
        var folds = Folds()
        guard !collapsed.isEmpty else { return folds }
        let slugs = Dictionary(outline.map { ($0.at, $0.slug) }, uniquingKeysWith: { first, _ in first })
        let blocks = placed.map(\.block)
        for (index, entry) in placed.enumerated() {
            guard let slug = slugs[entry.at], collapsed.contains(slug), !folds.hidden.contains(entry.at) else { continue }
            let extent = Markdown.sectionExtent(blocks, heading: index)
            var count = 0
            for inner in extent {
                folds.hidden.insert(placed[inner].at)
                if !placed[inner].block.isComment { count += 1 }
            }
            folds.counts[entry.at] = count
        }
        return folds
    }

    /// The visible rows: a block not hidden, a comment never one, a collapsed heading standing
    /// for its whole section (`last` its last hidden block).
    struct Row: Equatable, Sendable {
        var first: BlockAt
        var last: BlockAt
    }

    static func rows(_ placed: [PlacedBlock], _ folds: Folds) -> [Row] {
        var rows: [Row] = []
        for entry in placed where !folds.hidden.contains(entry.at) && !entry.block.isComment {
            if folds.counts[entry.at] != nil, let extentEnd = lastHidden(after: entry.at, placed, folds) {
                rows.append(Row(first: entry.at, last: extentEnd))
            } else {
                rows.append(Row(first: entry.at, last: entry.at))
            }
        }
        return rows
    }

    private static func lastHidden(after heading: BlockAt, _ placed: [PlacedBlock], _ folds: Folds) -> BlockAt? {
        guard let index = placed.firstIndex(where: { $0.at == heading }) else { return nil }
        var last: BlockAt?
        var cursor = index + 1
        while cursor < placed.count, folds.hidden.contains(placed[cursor].at) {
            last = placed[cursor].at
            cursor += 1
        }
        return last
    }

    /// Where a run moved one visible row up or down lands: before the row above, after the
    /// row below (its whole fold). Nil at the document's edge.
    static func moveTarget(_ rows: [Row], run: (first: BlockAt, last: BlockAt), down: Bool) -> (target: BlockAt, after: Bool)? {
        if down {
            guard let row = rows.first(where: { $0.first > run.last }) else { return nil }
            return (row.last, true)
        }
        guard let row = rows.last(where: { $0.last < run.first }) else { return nil }
        return (row.first, false)
    }

    // MARK: Fold memory

    static let foldMemoryLimit = 100

    struct FoldMemoryEntry: Codable, Equatable, Sendable {
        var slugs: [String]
        var at: Double
    }

    /// The folds of the most recent documents, the oldest forgotten past `limit`.
    static func remember(_ memory: [String: FoldMemoryEntry], id: String, slugs: Set<String>, now: Double, limit: Int = foldMemoryLimit) -> [String: FoldMemoryEntry] {
        var memory = memory
        if slugs.isEmpty {
            memory[id] = nil
        } else {
            memory[id] = FoldMemoryEntry(slugs: slugs.sorted(), at: now)
        }
        if memory.count > limit {
            let kept = memory.sorted { $0.value.at > $1.value.at }.prefix(limit)
            memory = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        return memory
    }

    /// The folds after an edit: each slug moves to its heading's new slug, its heading found
    /// again by its source, the nearest in order of the headings with that source; one whose
    /// heading is gone is dropped.
    static func followFolds(_ collapsed: Set<String>, before: [OutlineEntry], beforePages: [PageBlocks], after: [OutlineEntry], afterPages: [PageBlocks]) -> Set<String> {
        func source(_ entry: OutlineEntry, _ pages: [PageBlocks]) -> String {
            pages[entry.at.page].blocks[entry.at.index].src
        }
        var result: Set<String> = []
        for (order, entry) in before.enumerated() where collapsed.contains(entry.slug) {
            let src = source(entry, beforePages)
            let candidates = after.enumerated().filter { source($0.element, afterPages) == src }
            if let best = candidates.min(by: { abs($0.offset - order) < abs($1.offset - order) }) {
                result.insert(best.element.slug)
            }
        }
        return result
    }

    // MARK: The slash menu

    enum SlashItem: String, CaseIterable, Sendable {
        case paragraph, heading, subheading, bulleted, numbered, quote, formula, code, table, image

        var keywords: [String] {
            switch self {
            case .paragraph: ["paragraph", "text", "plain", "段落", "文字", "內文"]
            case .heading: ["heading", "h2", "title", "標題", "大標題"]
            case .subheading: ["subheading", "heading", "h3", "小標題", "標題", "子標題"]
            case .bulleted: ["bulleted", "bullet", "list", "ul", "項目清單", "清單", "列表"]
            case .numbered: ["numbered", "ordered", "list", "ol", "編號清單", "清單", "編號"]
            case .quote: ["quote", "blockquote", "citation", "引用", "引言"]
            case .formula: ["formula", "math", "equation", "latex", "tex", "公式", "數學", "方程式"]
            case .code: ["code", "codeblock", "pre", "程式碼", "程式", "代碼"]
            case .table: ["table", "grid", "表格", "表"]
            case .image: ["image", "picture", "photo", "img", "圖片", "圖像", "影像", "插圖", "照片"]
            }
        }

        /// The markdown drawn beside it where a shortcut sits.
        var markdown: String {
            switch self {
            case .heading: "##"
            case .subheading: "###"
            case .bulleted: "-"
            case .numbered: "1."
            case .quote: ">"
            case .formula: "$$"
            case .code: "```"
            default: ""
            }
        }

        var turnKind: TurnKind? { TurnKind(rawValue: rawValue) }
    }

    /// The filter a line's text is while the menu is open: what follows its slash, lower case.
    static func slashQuery(_ text: String) -> String? {
        guard let first = text.first, first == "/" || first == "／" else { return nil }
        return String(text.dropFirst()).lowercased()
    }

    static func opensSlash(_ text: String) -> Bool {
        text == "/" || text == "／"
    }

    static func matchSlash(_ items: [SlashItem], _ query: String) -> [SlashItem] {
        let term = query.jsTrimmed.lowercased()
        return term.isEmpty ? items : items.filter { item in item.keywords.contains { $0.hasPrefix(term) } }
    }

    /// The skills a filter matches, by name prefix, as the composer's command menu matches.
    static func matchSkills(_ names: [String], _ query: String) -> [String] {
        let term = query.jsTrimmed.lowercased()
        return term.isEmpty ? names : names.filter { $0.lowercased().hasPrefix(term) }
    }
}
