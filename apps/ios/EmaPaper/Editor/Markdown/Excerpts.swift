import Foundation

// Excerpts: passages quoted in the notes and the links between the two
// (`apps/web/app/lib/excerpts.ts`; docs/web.md § Notes, *Excerpts*, *Locate*, *Backlink
// markers*). A passage is compared by its text — markdown removed, formulas as their TeX,
// spacing ignored — the same way everywhere, so a marker, a locate and the duplicate check
// never disagree.

struct ExcerptMatch: Equatable, Sendable {
    /// Where its quote starts in the notes, in UTF-16 offsets.
    var at: Int
    var passage: String
    var label: String
    var anchor: String
    /// The blocks its passage starts and ends in, nil when the document no longer holds it.
    var found: (start: BlockAt, end: BlockAt)?
    var heading: OutlineEntry?

    static func == (a: ExcerptMatch, b: ExcerptMatch) -> Bool {
        a.at == b.at && a.passage == b.passage && a.label == b.label && a.anchor == b.anchor
            && a.found?.start == b.found?.start && a.found?.end == b.found?.end && a.heading == b.heading
    }
}

enum Excerpts {
    static let headings = ["excerpts", "摘錄"]

    static func passageText(_ markdown: String) -> String {
        Inline.passageKey(Markdown.parseBlocks(markdown).map { Inline.blockPlain($0) }.filter { !$0.isEmpty }.joined(separator: " "))
    }

    /// The passage as an excerpt holds it: quotes unwrapped, figures and images as their
    /// captions; nil when nothing is left.
    static func passage(_ markdown: String) -> String? {
        var parts: [String] = []
        func take(_ block: ResultBlock) {
            switch block.kind {
            case .quote(let inner):
                inner.forEach(take)
            case .figure(_, _, _, let caption), .image(_, _, let caption):
                if let caption { parts.append(caption) }
            case .comment:
                break
            default:
                parts.append(block.src)
            }
        }
        Markdown.parseBlocks(markdown).forEach(take)
        let passage = parts.joined(separator: "\n\n").jsTrimmed
        return passage.isEmpty ? nil : passage
    }

    /// Blocks dragged from the document as the notes take them: every block whole, no marker.
    static func droppedBlocks(_ markdown: String) -> String? {
        let dropped = Markdown.parseBlocks(markdown).filter { !$0.isComment }.map(\.src).joined(separator: "\n\n").jsTrimmed
        return dropped.isEmpty ? nil : dropped
    }

    private static func linkText(_ text: String) -> String {
        text.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
    }

    /// An excerpt's markdown: the passage as a quote, then its section's link.
    static func markdown(passage: String, section: (text: String, slug: String)?, beginning: String) -> String {
        let link = section.map { "[\(linkText($0.text))](#\($0.slug))" } ?? "[\(linkText(beginning))](#)"
        return "\(Canonical.quoteLines(passage))\n\n\(link)"
    }

    struct Located {
        var block: ResultBlock
        var range: Range<Int>
    }

    static func located(_ markdown: String) -> [Located] {
        let blocks = Markdown.parseBlocks(markdown)
        return zip(blocks, Markdown.locateSources(markdown, blocks)).compactMap { block, range in
            range.map { Located(block: block, range: $0) }
        }
    }

    private static func isExcerptHeading(_ block: ResultBlock) -> Bool {
        guard case .heading(let text, 2) = block.kind else { return false }
        return headings.contains(Outline.headingKey(Inline.inlinePlain(text)))
    }

    struct Appended: Equatable {
        var notes: String
        var at: Int
        var duplicate: Bool
    }

    /// The notes with an excerpt added at the end of their Excerpts section, or under a new
    /// `heading` at the end; nothing added when a quote there already holds the passage.
    static func append(notes: String, passage: String, excerpt: String, heading: String) -> Appended {
        let blocks = located(notes)
        let key = passageText(passage)
        if !key.isEmpty, let existing = blocks.first(where: { entry in
            if case .quote = entry.block.kind { return passageText(Canonical.unquoted(entry.block.src)) == key }
            return false
        }) {
            return Appended(notes: notes, at: existing.range.lowerBound, duplicate: true)
        }
        if let section = blocks.firstIndex(where: { isExcerptHeading($0.block) }) {
            let extent = Markdown.sectionExtent(blocks.map(\.block), heading: section)
            let end = blocks[extent.upperBound - 1].range.upperBound
            return Appended(notes: notes.jsSlice(0, end) + "\n\n" + excerpt + notes.jsSlice(end), at: end + 2, duplicate: false)
        }
        let body = notes.jsTrimmedEnd
        let trailing = notes.jsSlice(body.jsLength)
        let lead = body.isEmpty ? "" : body + "\n\n"
        return Appended(notes: lead + heading + "\n\n" + excerpt + trailing, at: lead.jsLength + heading.jsLength + 2, duplicate: false)
    }

    /// Blocks put into the notes before or after the block nearest a place, one blank line on
    /// each side; at the end when neither neighbour is left. Nil when nothing is left to add.
    static func insertBlocks(notes: String, near: Markdown.PlaceNear, markdown: String) -> String? {
        guard let blocks = droppedBlocks(markdown) else { return nil }
        let all = located(notes)
        guard let found = Markdown.nearestBlock(all.map(\.block.src), near) else {
            let body = notes.jsTrimmedEnd
            return (body.isEmpty ? "" : body + "\n\n") + blocks + notes.jsSlice(body.jsLength)
        }
        let entry = all[found.index]
        let at = found.after ? entry.range.upperBound : entry.range.lowerBound
        let head = notes.jsSlice(0, at).jsTrimmedEnd
        let rest = notes.jsSlice(at)
        let tail = rest.jsTrimmedStart
        return (head.isEmpty ? "" : head + "\n\n") + blocks + (tail.isEmpty ? rest : "\n\n" + tail)
    }

    // MARK: Excerpts and the document

    /// The one section link a paragraph is: an excerpt's link line.
    static func linkLine(_ block: ResultBlock) -> (label: String, anchor: String)? {
        guard case .paragraph(let text) = block.kind else { return nil }
        let segments = Inline.parseInline(text, InlineOptions(cites: true)).filter { segment in
            if case .text(let value) = segment { return !value.isBlank }
            return true
        }
        guard segments.count == 1, case .cite(_, let label, let anchor, _) = segments[0] else { return nil }
        return (label, anchor)
    }

    struct PassageIndex {
        var placed: [PlacedBlock]
        var keys: [String]

        init(_ pages: [PageBlocks]) {
            placed = Markdown.placed(pages)
            keys = placed.map { $0.block.isComment ? "" : Inline.passageKey(Inline.blockPlain($0.block)) }
        }
    }

    static func locate(in index: PassageIndex, passage: String, heading: OutlineEntry?) -> (start: BlockAt, end: BlockAt)? {
        let key = passageText(passage)
        guard !key.isEmpty else { return nil }
        func search(_ range: Range<Int>) -> (start: BlockAt, end: BlockAt)? {
            var text = ""
            var owner: [Int] = []
            for block in range {
                text += index.keys[block]
                owner += Array(repeating: block, count: index.keys[block].jsLength)
            }
            let at = text.jsIndexOf(key)
            guard at != -1 else { return nil }
            return (index.placed[owner[at]].at, index.placed[owner[at + key.jsLength - 1]].at)
        }
        if let heading, let at = index.placed.firstIndex(where: { $0.at == heading.at }) {
            let extent = Markdown.sectionExtent(index.placed.map(\.block), heading: at)
            if let found = search(at..<extent.upperBound) {
                return found
            }
        }
        return search(0..<index.placed.count)
    }

    static func locatePassage(_ pages: [PageBlocks], passage: String, heading: OutlineEntry?) -> (start: BlockAt, end: BlockAt)? {
        locate(in: PassageIndex(pages), passage: passage, heading: heading)
    }

    /// Every excerpt in the notes, matched against the document.
    static func match(notes: String, pages: [PageBlocks], outline: [OutlineEntry]) -> [ExcerptMatch] {
        let blocks = located(notes)
        var matches: [ExcerptMatch] = []
        var index: PassageIndex?
        for (position, entry) in blocks.enumerated() {
            guard case .quote = entry.block.kind, position + 1 < blocks.count, let link = linkLine(blocks[position + 1].block) else { continue }
            let passage = Canonical.unquoted(entry.block.src)
            let heading = link.anchor.isEmpty ? nil : Outline.findHeading(outline, label: link.label, anchor: link.anchor)
            if index == nil { index = PassageIndex(pages) }
            matches.append(ExcerptMatch(
                at: entry.range.lowerBound, passage: passage, label: link.label, anchor: link.anchor,
                found: locate(in: index!, passage: passage, heading: heading), heading: heading
            ))
        }
        return matches
    }

    /// The markers the matches put on the document: on the block each passage ends in, in the
    /// notes' order.
    static func markers(_ matches: [ExcerptMatch]) -> [BlockAt: [ExcerptMatch]] {
        var markers: [BlockAt: [ExcerptMatch]] = [:]
        for match in matches {
            if let found = match.found {
                markers[found.end, default: []].append(match)
            }
        }
        return markers
    }

    /// Whether a section link in the notes leads anywhere.
    static func linkResolves(_ pages: [PageBlocks], _ outline: [OutlineEntry], label: String, anchor: String, passage: String?) -> Bool {
        if anchor.isEmpty { return true }
        if anchor.contains("~") {
            return Outline.resolveAnchor(pages, anchor: anchor.removingPercentEncoding ?? anchor) != nil
        }
        if Outline.findHeading(outline, label: label, anchor: anchor) != nil { return true }
        return passage.map { locatePassage(pages, passage: $0, heading: nil) != nil } ?? false
    }
}
