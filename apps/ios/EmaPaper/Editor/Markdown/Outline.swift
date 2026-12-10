import Foundation

// The document's sections: its headings, their slugs, and the anchors a link names a block
// by (`documentOutline`, `findHeading`, `blockAnchor`, `resolveAnchor` in
// `apps/web/app/lib/markdown.ts`).

struct OutlineEntry: Equatable, Sendable {
    var at: BlockAt
    /// The `#…` depth the source wrote.
    var level: Int
    /// The heading's markdown as the document has it.
    var text: String
    /// Its text with the markdown removed.
    var plain: String
    /// `plain` spacing-collapsed and lower-cased, what a link's text is matched by.
    var key: String
    /// Its GitHub-style anchor, a repeat numbered (`intro-1`).
    var slug: String
}

enum Outline {
    static func headingKey(_ plain: String) -> String {
        Inline.collapse(plain).lowercased()
    }

    private static let slugDropped = Pattern(#"[^\p{L}\p{M}\p{N}\p{Pc}\- ]"#)

    /// GitHub's anchor: lower case, all but letters, digits, `_`, `-` and spaces dropped,
    /// each space a hyphen.
    static func slug(_ plain: String) -> String {
        slugDropped.replacingAll(in: plain.lowercased(), with: "").replacingOccurrences(of: " ", with: "-")
    }

    static func entries(_ pages: [PageBlocks]) -> [OutlineEntry] {
        var outline: [OutlineEntry] = []
        var repeats: [String: Int] = [:]
        for (pageIndex, page) in pages.enumerated() {
            for (index, block) in page.blocks.enumerated() {
                guard case .heading(let text, let level) = block.kind else { continue }
                let plain = Inline.inlinePlain(text)
                let base = Self.slug(plain)
                let seen = repeats[base, default: 0]
                repeats[base] = seen + 1
                outline.append(OutlineEntry(
                    at: BlockAt(page: pageIndex, index: index), level: level, text: text, plain: plain,
                    key: headingKey(plain), slug: seen > 0 ? "\(base)-\(seen)" : base
                ))
            }
        }
        return outline
    }

    private static func anchorKey(_ anchor: String) -> String {
        (anchor.removingPercentEncoding ?? anchor).jsTrimmed.lowercased()
    }

    /// The heading a section link points to: by its text, else by its slug.
    static func findHeading(_ outline: [OutlineEntry], label: String, anchor: String) -> OutlineEntry? {
        let key = headingKey(label)
        if !key.isEmpty, let byText = outline.first(where: { $0.key == key }) {
            return byText
        }
        let slug = anchorKey(anchor)
        return slug.isEmpty ? nil : outline.first { $0.slug == slug }
    }

    /// The section a block sits in: the last heading before it, or the block itself.
    static func sectionOf(_ outline: [OutlineEntry], at: BlockAt) -> OutlineEntry? {
        var found: OutlineEntry?
        for entry in outline {
            if entry.at == at { return entry }
            if !(entry.at < at) { break }
            found = entry
        }
        return found
    }

    /// A block's anchor, as *Copy link to block* writes it: a heading's slug; any other block's
    /// section slug, `~`, and its first words.
    static func blockAnchor(_ pages: [PageBlocks], at: BlockAt, outline: [OutlineEntry]? = nil) -> String {
        guard pages.indices.contains(at.page), pages[at.page].blocks.indices.contains(at.index) else { return "" }
        let block = pages[at.page].blocks[at.index]
        let outline = outline ?? entries(pages)
        var section = ""
        for entry in outline {
            if entry.at == at { return entry.slug }
            if !(entry.at < at) { break }
            section = entry.slug
        }
        let words = Inline.firstWords(Inline.blockPlain(block))
        return words.isEmpty ? section : "\(section)~\(words)"
    }

    /// Where a block anchor leads: the first block in its section starting with its words,
    /// else such a block anywhere, else the section's heading.
    static func resolveAnchor(_ pages: [PageBlocks], anchor: String) -> BlockAt? {
        let outline = entries(pages)
        let placed = Markdown.placed(pages)
        let tilde = anchor.firstIndex(of: "~")
        let slug = (tilde.map { String(anchor[..<$0]) } ?? anchor).jsTrimmed.lowercased()
        let key = tilde.map { Inline.passageKey(String(anchor[anchor.index(after: $0)...])) } ?? ""
        let heading = slug.isEmpty ? nil : outline.first { $0.slug == slug }
        let headingAt = heading.flatMap { entry in placed.firstIndex { $0.at == entry.at } }
        if !key.isEmpty {
            func starts(_ index: Int) -> Bool {
                let block = placed[index].block
                return !block.isComment && Inline.passageKey(Inline.blockPlain(block)).hasPrefix(key)
            }
            var range: Range<Int>?
            if let headingAt {
                range = Markdown.sectionExtent(placed.map(\.block), heading: headingAt)
            } else if slug.isEmpty {
                range = 0..<(placed.firstIndex { $0.block.isHeading } ?? placed.count)
            }
            if let range, let found = range.first(where: starts) {
                return placed[found].at
            }
            if let found = placed.indices.first(where: starts) {
                return placed[found].at
            }
        }
        return headingAt.map { placed[$0].at }
    }
}
