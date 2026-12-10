import Foundation

// The document as blocks: `apps/web/app/lib/markdown.ts`, ported rule for rule
// (docs/web.md § Result viewer, *The document*; docs/ios-editor.md § One parser, the web's).
// Deliberately not a general markdown parser, and flat as the web's is: a nested list is one
// level, a quote one level, and a fence is closed by any fence.

/// One line of a contents page. `title + leader + page` is the source line exactly.
struct TocEntry: Equatable, Sendable {
    var title: String
    var leader: String
    var page: String?
}

/// What a block is, with what it was read as.
enum BlockKind: Equatable, Sendable {
    /// `level` is the source depth; the document draws `#`–`##` as one size (`h2`) and
    /// `###`–`######` as another (`h3`).
    case heading(text: String, level: Int)
    case paragraph(text: String)
    case list(ordered: Bool, items: [String], start: Int?)
    case math(text: String)
    case code(text: String, lang: String?)
    case table(header: [String], rows: [[String]])
    /// `page` is the one its placeholder names, which it keeps wherever the block moves.
    case figure(id: String, page: Int, bbox: [Int], caption: String?)
    /// A picture the reader inserted: `name` is the stored file, never a URL.
    case image(alt: String, name: String, caption: String?)
    case toc(entries: [TocEntry])
    /// A run of `>` lines, its content read as blocks of their own, one level deep.
    case quote(blocks: [ResultBlock])
    /// An HTML comment that is not a page marker: kept, drawn as nothing.
    case comment
    /// A thematic break, a page's footnote rule.
    case rule
}

/// A block and `src`, the exact lines it was read from: what an editor opens and what
/// `serializeDocument` writes back, so an edit touches nothing around it.
struct ResultBlock: Equatable, Sendable {
    var kind: BlockKind
    var src: String

    /// The web's `kind` name: `h2`, `h3`, `p`, `list`, `math`, `code`, `table`, `fig`, `img`,
    /// `toc`, `quote`, `comment`, `hr`.
    var kindName: String {
        switch kind {
        case .heading(_, let level): level >= 3 ? "h3" : "h2"
        case .paragraph: "p"
        case .list: "list"
        case .math: "math"
        case .code: "code"
        case .table: "table"
        case .figure: "fig"
        case .image: "img"
        case .toc: "toc"
        case .quote: "quote"
        case .comment: "comment"
        case .rule: "hr"
        }
    }

    var isHeading: Bool {
        if case .heading = kind { return true }
        return false
    }

    var headingLevel: Int? {
        if case .heading(_, let level) = kind { return level }
        return nil
    }

    var isComment: Bool { kind == .comment }

    /// A figure's or an image's caption.
    var caption: String? {
        switch kind {
        case .figure(_, _, _, let caption), .image(_, _, let caption): caption
        default: nil
        }
    }
}

/// One page of blocks. `unmarked` is text ahead of any marker, written back without one, so a
/// markdown document never gains a page it did not have.
struct PageBlocks: Equatable, Sendable {
    var page: Int
    var blocks: [ResultBlock]
    var unmarked = false
}

/// Where a block sits: indices into the parsed pages and that page's blocks.
struct BlockAt: Hashable, Sendable, Comparable {
    var page: Int
    var index: Int

    static func < (a: BlockAt, b: BlockAt) -> Bool {
        a.page < b.page || (a.page == b.page && a.index < b.index)
    }
}

struct PlacedBlock: Equatable, Sendable {
    var at: BlockAt
    var block: ResultBlock
}

enum Markdown {
    // MARK: Shapes

    static let pageMarker = Pattern(#"^<!--\s*page:\s*(\d+)\s*-->$"#)
    static let figureLine = Pattern(#"^!\[([^\]\n]*)\]\(\s*sightread://p(\d+)/(-?\d+),(-?\d+),(-?\d+),(-?\d+)\s*\)$"#)
    static let imageLine = Pattern(#"^!\[([^\]\n]*)\]\(\s*figures/(img-[0-9a-f]{16}\.(?:png|jpg))\s*\)$"#)
    static let headingLine = Pattern(#"^(#{1,6})\s+(.*)$"#)
    static let commentLine = Pattern(#"^<!--.*-->$"#)
    static let listItem = Pattern(#"^([-*+]|\d{1,9}[.)])\s+(.*)$"#)
    static let thematicBreak = Pattern(#"^(?:(?:-[ \t]*){3,}|(?:\*[ \t]*){3,}|(?:_[ \t]*){3,})$"#)
    static let texLike = Pattern(#"[\\^_{}=]"#)
    static let tocPage = #"(?:\*\*|__)?(?:\d+|[ivxlcdm]+)(?:\*\*|__)?"#
    static let tocLeader = Pattern(#"^(.*?\S)(\s*(?:\.\s*){4,})("# + tocPage + #")$"#, caseInsensitive: true)
    static let tocBare = Pattern(#"^(.*?\S)(\s+)((?:\*\*|__)?\d+(?:\*\*|__)?)$"#)
    static let codeFence = Pattern(#"^(?:```|~~~)\s*([^\s`]*)\s*$"#)
    static let tableRule = Pattern(#"^\|?[\s|:-]+\|[\s|:-]*$"#)
    static let quoteMarker = Pattern(#"^\s*> ?"#)
    static let indentedLine = Pattern(#"^\s+\S"#)

    struct MathFence: Equatable {
        let open: String
        let close: String
    }

    static let dollars = MathFence(open: "$$", close: "$$")
    static let brackets = MathFence(open: #"\["#, close: #"\]"#)

    /// The fence a line opens display math with, or nil (`mathFence`): `$$` alone, `$$x = 1$$`,
    /// or `$$x` whose closer comes later, but not `$$x$$ where…`; `\[` alone, or a line its
    /// first `\]` ends around TeX — so `\[87\]` and `\[87] A. Author` stay prose.
    static func mathFence(_ line: String) -> MathFence? {
        if line.jsStartsWith(dollars.open) {
            let again = line.jsIndexOf(dollars.close, from: dollars.open.jsLength)
            return again == -1 || (again == line.jsLength - dollars.close.jsLength && again > dollars.open.jsLength) ? dollars : nil
        }
        if line == brackets.open {
            return brackets
        }
        let close = line.jsIndexOf(brackets.close, from: brackets.open.jsLength)
        let inner = line.jsSlice(brackets.open.jsLength, line.jsLength - brackets.close.jsLength)
        return line.jsStartsWith(brackets.open) && close == line.jsLength - brackets.close.jsLength && close >= brackets.open.jsLength && texLike.test(inner)
            ? brackets : nil
    }

    /// Whether a line would be read as a contents row.
    static func readsAsTocRow(_ line: String) -> Bool {
        tocLeader.test(line)
    }

    static func tocEntries(_ rows: [String]) -> [TocEntry]? {
        guard rows.contains(where: { tocLeader.test($0) }) else { return nil }
        return rows.map { row in
            if let match = tocLeader.exec(row) ?? tocBare.exec(row) {
                return TocEntry(title: match[1] ?? "", leader: match[2] ?? "", page: match[3])
            }
            return TocEntry(title: row, leader: "", page: nil)
        }
    }

    static func isTableRule(_ line: String) -> Bool {
        tableRule.test(line) && line.contains("-")
    }

    static func isTableStart(_ line: String, _ next: String) -> Bool {
        line.contains("|") && isTableRule(next)
    }

    static func isOrdered(_ marker: String) -> Bool {
        !["-", "*", "+"].contains(marker)
    }

    static func isQuoteLine(_ line: String, quoted: Bool) -> Bool {
        !quoted && line.jsStartsWith(">")
    }

    /// Every line that starts a block of its own, so a paragraph knows where to stop.
    static func startsBlock(_ line: String, _ next: String = "", quoted: Bool = false) -> Bool {
        line.isEmpty
            || isQuoteLine(line, quoted: quoted)
            || thematicBreak.test(line)
            || mathFence(line) != nil
            || codeFence.test(line)
            || isTableStart(line, next)
            || line.jsStartsWith("#")
            || listItem.test(line)
            || (!quoted && (figureLine.test(line) || imageLine.test(line)))
            || commentLine.test(line)
    }

    /// Splits a table row on the pipes that separate columns, never on an escaped `\|`.
    static func splitRow(_ line: String) -> [String] {
        let trimmedStart = Pattern(#"^\s*\|"#).replacingFirst(in: line) { _ in "" }
        let trimmed = Pattern(#"(?<!\\)\|\s*$"#).replacingFirst(in: trimmedStart) { _ in "" }
        var cells: [String] = []
        var current = ""
        var previous: Character?
        for char in trimmed {
            if char == "|", previous != "\\" {
                cells.append(current)
                current = ""
            } else {
                current.append(char)
            }
            previous = char
        }
        cells.append(current)
        return cells.map { $0.jsTrimmed.replacingOccurrences(of: #"\|"#, with: "|") }
    }

    // MARK: Parsing

    /// The document grouped by page marker; text before the first marker is an unmarked page 1.
    static func parse(_ markdown: String) -> [PageBlocks] {
        parsePages(markdown, quoted: false)
    }

    /// Every block in reading order, page markers crossed.
    static func parseBlocks(_ markdown: String) -> [ResultBlock] {
        parse(markdown).flatMap(\.blocks)
    }

    static func parseQuoted(_ content: String) -> [ResultBlock] {
        parsePages(content, quoted: true).flatMap(\.blocks)
    }

    static func lines(of markdown: String) -> [String] {
        markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").jsSplit("\n")
    }

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    private static func parsePages(_ markdown: String, quoted: Bool) -> [PageBlocks] {
        var pages: [PageBlocks] = []
        let lines = Self.lines(of: markdown)
        /// The index of the page being filled, nil before the first.
        var current: Int?

        func page() -> Int {
            if let current { return current }
            pages.append(PageBlocks(page: 1, blocks: [], unmarked: true))
            current = pages.count - 1
            return current!
        }
        func push(_ kind: BlockKind, _ src: String) {
            pages[page()].blocks.append(ResultBlock(kind: kind, src: src))
        }
        func source(_ from: Int, _ to: Int) -> String {
            lines[from...to].joined(separator: "\n")
        }
        func line(_ at: Int) -> String {
            at < lines.count ? lines[at] : ""
        }

        var index = 0
        while index < lines.count {
            defer { index += 1 }
            let text = line(index).jsTrimmed
            let first = index

            if !quoted, let marker = pageMarker.exec(text) {
                let number = Int(marker[1] ?? "") ?? 1
                if let at = current, pages[at].page == number {
                    pages[at].unmarked = false
                } else {
                    pages.append(PageBlocks(page: number, blocks: []))
                    current = pages.count - 1
                }
                continue
            }
            if text.isEmpty {
                continue
            }
            if isQuoteLine(text, quoted: quoted) {
                var content: [String] = []
                var cursor = index
                while cursor < lines.count, isQuoteLine(line(cursor).jsTrimmed, quoted: false) {
                    content.append(quoteMarker.replacingFirst(in: line(cursor)) { _ in "" })
                    cursor += 1
                }
                index = cursor - 1
                push(.quote(blocks: parseQuoted(content.joined(separator: "\n"))), source(first, index))
                continue
            }
            if commentLine.test(text) {
                push(.comment, source(first, index))
                continue
            }
            if thematicBreak.test(text) {
                push(.rule, source(first, index))
                continue
            }

            let figure = quoted ? nil : figureLine.exec(text)
            let image = quoted || figure != nil ? nil : imageLine.exec(text)
            if figure != nil || image != nil {
                let target = page()
                let next = line(index + 1).jsTrimmed
                let captioned = !next.isEmpty && !startsBlock(next, line(index + 2).jsTrimmed, quoted: quoted)
                if captioned {
                    index += 1
                }
                let caption = captioned ? next : nil
                if let figure {
                    let figures = pages[target].blocks.filter { $0.kindName == "fig" }.count
                    let id = (figure[1] ?? "").isEmpty ? "fig\(figures + 1)" : figure[1]!
                    let box = (3...6).map { Int(figure[$0] ?? "") ?? 0 }
                    push(.figure(id: id, page: Int(figure[2] ?? "") ?? 1, bbox: box, caption: caption), source(first, index))
                } else if let image {
                    push(.image(alt: image[1] ?? "", name: image[2] ?? "", caption: caption), source(first, index))
                }
                continue
            }

            if let fence = codeFence.exec(text) {
                var rows: [String] = []
                var cursor = index + 1
                while cursor < lines.count, !codeFence.test(line(cursor).jsTrimmed), !pageMarker.test(line(cursor).jsTrimmed) {
                    rows.append(line(cursor).jsTrimmedEnd)
                    cursor += 1
                }
                index = codeFence.test(line(cursor).jsTrimmed) && cursor < lines.count ? cursor : cursor - 1
                let lang = fence[1] ?? ""
                push(.code(text: rows.joined(separator: "\n"), lang: lang.isEmpty ? nil : lang), source(first, index))
                continue
            }

            if let fence = mathFence(text) {
                let opening = text.jsSlice(fence.open.jsLength)
                if opening.jsEndsWith(fence.close) {
                    push(.math(text: opening.jsDropLast(fence.close.jsLength).jsTrimmed), source(first, index))
                    continue
                }
                var rows: [String] = opening.isBlank ? [] : [opening.jsTrimmed]
                var cursor = index + 1
                var closed = false
                while cursor < lines.count, !pageMarker.test(line(cursor).jsTrimmed) {
                    let row = line(cursor).jsTrimmedEnd
                    if row.jsEndsWith(fence.close) {
                        let last = row.jsDropLast(fence.close.jsLength).jsTrimmedEnd
                        if !last.isBlank {
                            rows.append(last)
                        }
                        closed = true
                        break
                    }
                    rows.append(row)
                    cursor += 1
                }
                index = closed ? cursor : cursor - 1
                push(.math(text: rows.joined(separator: "\n")), source(first, index))
                continue
            }

            if let heading = headingLine.exec(text) {
                push(.heading(text: (heading[2] ?? "").jsTrimmed, level: (heading[1] ?? "").jsLength), source(first, index))
                continue
            }

            if let item = listItem.exec(text) {
                let marker = item[1] ?? ""
                let ordered = isOrdered(marker)
                let start = ordered ? Int(marker.prefix { $0.isASCII && $0.isNumber }) : nil
                var items: [String] = []
                var cursor = index
                while cursor < lines.count {
                    let raw = line(cursor)
                    let trimmed = raw.jsTrimmed
                    if thematicBreak.test(trimmed) {
                        break
                    }
                    if let match = listItem.exec(trimmed) {
                        if isOrdered(match[1] ?? "") != ordered {
                            break
                        }
                        items.append((match[2] ?? "").jsTrimmed)
                        cursor += 1
                        continue
                    }
                    let continues = !items.isEmpty
                        && indentedLine.test(raw)
                        && !startsBlock(trimmed, line(cursor + 1).jsTrimmed, quoted: quoted)
                    if !continues {
                        break
                    }
                    items[items.count - 1] += " \(trimmed)"
                    cursor += 1
                }
                index = cursor - 1
                push(.list(ordered: ordered, items: items, start: start.flatMap { $0 == 1 ? nil : $0 }), source(first, index))
                continue
            }

            if isTableStart(text, line(index + 1).jsTrimmed) {
                var rows: [[String]] = []
                var cursor = index
                while cursor < lines.count {
                    let row = line(cursor).jsTrimmed
                    if !row.contains("|") {
                        break
                    }
                    if !isTableRule(row) {
                        rows.append(splitRow(row))
                    }
                    cursor += 1
                }
                index = cursor - 1
                push(.table(header: rows.first ?? [], rows: Array(rows.dropFirst())), source(first, index))
                continue
            }

            var paragraph = [text]
            var cursor = index + 1
            while cursor < lines.count {
                let next = line(cursor).jsTrimmed
                if startsBlock(next, line(cursor + 1).jsTrimmed, quoted: quoted) {
                    break
                }
                paragraph.append(next)
                cursor += 1
            }
            index = cursor - 1
            let src = source(first, index)
            if !quoted, let entries = tocEntries(paragraph) {
                push(.toc(entries: entries), src)
            } else {
                push(.paragraph(text: paragraph.joined(separator: " ")), src)
            }
        }
        return pages
    }

    // MARK: Back to markdown

    static func marker(_ page: Int) -> String { "<!-- page: \(page) -->" }

    /// The document as the one string the API stores: each page's marker over its blocks,
    /// blocks and pages one blank line apart, no newline at the end. A blank block is none.
    static func serialize(_ pages: [PageBlocks]) -> String {
        pages.map { page -> String in
            let blocks = page.blocks.map(\.src).filter { !$0.isBlank }
            if page.unmarked {
                return blocks.joined(separator: "\n\n")
            }
            let marker = Self.marker(page.page)
            return blocks.isEmpty ? marker : "\(marker)\n\(blocks.joined(separator: "\n\n"))"
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }

    /// `markdown` with blocks' sources replaced, each addressed in `markdown`'s own parse.
    static func replaceSources(_ markdown: String, _ edits: [(at: BlockAt, src: String)]) -> String {
        guard !edits.isEmpty else { return markdown }
        var pages = parse(markdown)
        for edit in edits where pages.indices.contains(edit.at.page) && pages[edit.at.page].blocks.indices.contains(edit.at.index) {
            pages[edit.at.page].blocks[edit.at.index].src = edit.src
        }
        return serialize(pages)
    }

    /// `markdown` with a new block on its last page: how text comes back to an empty document.
    static func appendSource(_ markdown: String, _ src: String) -> String {
        var pages = parse(markdown)
        let block = ResultBlock(kind: .paragraph(text: src), src: src)
        if pages.isEmpty {
            pages.append(PageBlocks(page: 1, blocks: [block], unmarked: true))
        } else {
            pages[pages.count - 1].blocks.append(block)
        }
        return serialize(pages)
    }

    // MARK: Runs across pages

    static func placed(_ pages: [PageBlocks]) -> [PlacedBlock] {
        pages.enumerated().flatMap { pageIndex, page in
            page.blocks.enumerated().map { PlacedBlock(at: BlockAt(page: pageIndex, index: $0.offset), block: $0.element) }
        }
    }

    /// Where each block has its source in `markdown`, in UTF-16 offsets; nil for one not
    /// found. A block is found only on whole lines, each after the last one found.
    static func locateSources(_ markdown: String, _ blocks: [ResultBlock]) -> [Range<Int>?] {
        let length = markdown.jsLength
        func lineBreak(_ at: Int) -> Bool {
            let unit = markdown.jsUnit(at)
            return unit == 10 || unit == 13
        }
        func wholeLines(_ start: Int, _ end: Int) -> Bool {
            (start == 0 || lineBreak(start - 1)) && (end == length || lineBreak(end))
        }
        var cursor = 0
        return blocks.map { block in
            let srcLength = block.src.jsLength
            var start = markdown.jsIndexOf(block.src, from: cursor)
            while start != -1, !wholeLines(start, start + srcLength) {
                start = markdown.jsIndexOf(block.src, from: start + 1)
            }
            guard start != -1 else { return nil }
            cursor = start + srcLength
            return start..<cursor
        }
    }

    /// The blocks a heading's section holds, `[start, end)` in `placed`: to the next heading of
    /// the same or a higher level.
    static func sectionExtent(_ blocks: [ResultBlock], heading: Int) -> Range<Int> {
        let level = blocks.indices.contains(heading) ? (blocks[heading].headingLevel ?? 0) : 0
        var end = heading + 1
        while end < blocks.count {
            if let next = blocks[end].headingLevel, next <= level {
                break
            }
            end += 1
        }
        return (heading + 1)..<max(heading + 1, end)
    }

    /// A whole section's markdown, as a message carries it: the heading's source through the
    /// last block before the next heading of its level, comments left out.
    static func sectionSource(_ pages: [PageBlocks], at: BlockAt) -> String? {
        let placed = Self.placed(pages)
        guard let index = placed.firstIndex(where: { $0.at == at }), placed[index].block.isHeading else { return nil }
        let extent = sectionExtent(placed.map(\.block), heading: index)
        let parts = placed[extent].map(\.block).filter { !$0.isComment && !$0.src.isBlank }.map(\.src)
        return ([placed[index].block.src] + parts).joined(separator: "\n\n")
    }

    // MARK: Moving and inserting

    struct Moved: Equatable {
        var markdown: String
        var first: BlockAt
        var last: BlockAt
    }

    /// Where blocks placed before or after `aimed` land: at it, or past it and its comments.
    private static func landingIndex(_ blocks: [ResultBlock], aimed: Int, after: Bool) -> Int {
        var at = aimed
        if after {
            at += 1
            while at < blocks.count, blocks[at].isComment {
                at += 1
            }
        }
        return at
    }

    /// The run from `from` to `to` moved before or after `target` (`moveBlocks`): a splice, the
    /// markers left where they were, a comment travelling with the block before it. Nil when
    /// the run is not one, the target is inside it, or nothing would change.
    static func moveBlocks(_ markdown: String, from: BlockAt, to: BlockAt, target: BlockAt, after: Bool) -> Moved? {
        let pages = parse(markdown)
        let placed = Self.placed(pages)
        guard
            let first = placed.firstIndex(where: { $0.at == from }),
            var last = placed.firstIndex(where: { $0.at == to }),
            let aim = placed.firstIndex(where: { $0.at == target }),
            last >= first
        else { return nil }
        while last + 1 < placed.count, placed[last + 1].block.isComment, placed[last + 1].at.page == placed[last].at.page {
            last += 1
        }
        if aim >= first, aim <= last {
            return nil
        }
        let moving = Set(placed[first...last].map(\.at))
        let movingBlocks = placed[first...last].map(\.block)
        var rest = pages
        // The aimed block's index among its page's staying blocks.
        let aimedAt = placed[aim].at
        var aimedIndex = 0
        for pageIndex in rest.indices {
            var kept: [ResultBlock] = []
            for (index, block) in pages[pageIndex].blocks.enumerated() where !moving.contains(BlockAt(page: pageIndex, index: index)) {
                if pageIndex == aimedAt.page, index == aimedAt.index {
                    aimedIndex = kept.count
                }
                kept.append(block)
            }
            rest[pageIndex].blocks = kept
        }
        let landing = landingIndex(rest[aimedAt.page].blocks, aimed: aimedIndex, after: after)
        rest[aimedAt.page].blocks.insert(contentsOf: movingBlocks, at: landing)
        let next = serialize(rest)
        if next == serialize(pages) {
            return nil
        }
        return Moved(markdown: next, first: BlockAt(page: aimedAt.page, index: landing), last: BlockAt(page: aimedAt.page, index: landing + movingBlocks.count - 1))
    }

    /// The blocks `src` holds inserted before or after `target`, at the end of the last page
    /// without one, at the end of the target's page past its last block. Markers in `src` are
    /// left out. Nil when `src` holds no block.
    static func insertBlocks(_ markdown: String, target: BlockAt?, after: Bool, src: String) -> Moved? {
        let adding = parseBlocks(src)
        guard !adding.isEmpty else { return nil }
        var pages = parse(markdown)
        let host: Int
        let at: Int
        if let target, pages.indices.contains(target.page) {
            host = target.page
            at = pages[host].blocks.indices.contains(target.index)
                ? landingIndex(pages[host].blocks, aimed: target.index, after: after)
                : pages[host].blocks.count
        } else {
            if pages.isEmpty {
                pages.append(PageBlocks(page: 1, blocks: [], unmarked: true))
            }
            host = pages.count - 1
            at = pages[host].blocks.count
        }
        pages[host].blocks.insert(contentsOf: adding, at: at)
        return Moved(markdown: serialize(pages), first: BlockAt(page: host, index: at), last: BlockAt(page: host, index: at + adding.count - 1))
    }

    /// A place between blocks held by its neighbours' markdown, found again after edits.
    struct PlaceNear: Equatable, Sendable {
        var after: String?
        var before: String?
        var gap: Int
        var preferBefore = false
    }

    static func placeNear(_ markdown: String, target: BlockAt?, after: Bool) -> PlaceNear {
        let placed = Self.placed(parse(markdown))
        let gap: Int
        if let target {
            let edge = BlockAt(page: target.page, index: target.index + (after ? 1 : 0))
            gap = placed.filter { $0.at < edge }.count
        } else {
            gap = placed.count
        }
        let opensPage = target != nil
            && placed.indices.contains(gap) && placed[gap].at.page == target!.page
            && !(placed.indices.contains(gap - 1) && placed[gap - 1].at.page == target!.page)
        return PlaceNear(
            after: placed.indices.contains(gap - 1) ? placed[gap - 1].block.src : nil,
            before: placed.indices.contains(gap) ? placed[gap].block.src : nil,
            gap: gap,
            preferBefore: opensPage
        )
    }

    /// Which of `srcs` a place is beside now: the block it followed, else the one it preceded
    /// (the preferred side first), of several alike the nearest; nil when neither is left.
    static func nearestBlock(_ srcs: [String], _ near: PlaceNear) -> (index: Int, after: Bool)? {
        func nearest(_ src: String?, offset: Int) -> Int {
            guard let src else { return -1 }
            var best = -1
            var bestDistance = Int.max
            for (index, entry) in srcs.enumerated() {
                let distance = abs(index + offset - near.gap)
                if entry.jsTrimmed == src.jsTrimmed, distance < bestDistance {
                    best = index
                    bestDistance = distance
                }
            }
            return best
        }
        for after in near.preferBefore ? [false, true] : [true, false] {
            let index = after ? nearest(near.after, offset: 1) : nearest(near.before, offset: 0)
            if index != -1 {
                return (index, after)
            }
        }
        return nil
    }

    static func findPlace(_ markdown: String, _ near: PlaceNear) -> (target: BlockAt?, after: Bool) {
        let placed = Self.placed(parse(markdown))
        guard let found = nearestBlock(placed.map(\.block.src), near) else {
            return (nil, true)
        }
        return (placed[found.index].at, found.after)
    }

    /// The line an uploaded image is written as.
    static func insertedImageLine(fileName: String, path: String) -> String {
        var alt = Pattern(#"\.[^.]*$"#).replacingFirst(in: fileName) { _ in "" }
        alt = Pattern(#"[\[\]\n\r]"#).replacingAll(in: alt, with: " ")
        alt = Pattern(#"\s+"#).replacingAll(in: alt, with: " ").jsTrimmed
        alt = String(String.UnicodeScalarView(alt.unicodeScalars.prefix(80)))
        return "![\(alt.isEmpty ? "image" : alt)](\(path))"
    }
}
