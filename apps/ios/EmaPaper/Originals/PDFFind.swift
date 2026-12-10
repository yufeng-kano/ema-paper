import Foundation
import Observation
import PDFKit

/// A page's text folded for find, with each folded character's place in the page's own text
/// (docs/ios-originals.md § The PDF view, *Find*): compatibility mapping (NFKC) and lower
/// case per character, a run of whitespace as one space.
struct FoldedText: Equatable, Sendable {
    let characters: [Character]
    /// The UTF-16 range of the source each folded character came from: what
    /// `PDFPage.selection(for:)` takes.
    let origins: [Range<Int>]

    init(_ source: String) {
        var characters: [Character] = []
        var origins: [Range<Int>] = []
        var offset = 0
        for character in source {
            let length = character.utf16.count
            let place = offset..<(offset + length)
            offset += length
            for folded in Self.fold(character) {
                if folded.isWhitespace {
                    if characters.last != " " {
                        characters.append(" ")
                        origins.append(place)
                    }
                } else {
                    characters.append(folded)
                    origins.append(place)
                }
            }
        }
        self.characters = characters
        self.origins = origins
    }

    /// One character as find compares it: one or more characters (`ﬁ` is `f`, `i`).
    static func fold(_ character: Character) -> [Character] {
        if character.isWhitespace {
            return [" "]
        }
        return Array(String(character).precomposedStringWithCompatibilityMapping.lowercased())
    }

    /// A query folded as a page is, without its leading and trailing space.
    static func query(_ text: String) -> [Character] {
        var characters = FoldedText(text).characters[...]
        while characters.first == " " { characters.removeFirst() }
        while characters.last == " " { characters.removeLast() }
        return Array(characters)
    }

    /// Whether the page has no text to search.
    var isBlank: Bool { characters.allSatisfy { $0 == " " } }

    /// The query's hits, in order and never overlapping, as UTF-16 ranges of the source.
    func hits(of query: [Character]) -> [(location: Int, length: Int)] {
        guard !query.isEmpty, query.count <= characters.count else {
            return []
        }
        var hits: [(location: Int, length: Int)] = []
        var index = 0
        let last = characters.count - query.count
        while index <= last {
            if characters[index] == query[0], characters[index..<(index + query.count)].elementsEqual(query) {
                let start = origins[index].lowerBound
                let end = origins[index + query.count - 1].upperBound
                hits.append((start, end - start))
                index += query.count
            } else {
                index += 1
            }
        }
        return hits
    }
}

/// One hit: its page (0-based) and its UTF-16 range in that page's text.
struct FindHit: Equatable, Sendable, Comparable {
    let page: Int
    let location: Int
    let length: Int

    static func < (a: FindHit, b: FindHit) -> Bool {
        (a.page, a.location) < (b.page, b.location)
    }
}

/// The hits of one query and the current one (docs/ios-originals.md § The PDF view, *Find*).
/// Hits arrive page by page, in page order.
struct FindState: Equatable, Sendable {
    enum Counter: Equatable, Sendable {
        case idle
        case searching
        /// `n / total`, 1-based.
        case position(Int, Int)
        case noResults
        case noText
    }

    private(set) var hits: [FindHit] = []
    /// The index of the current hit in `hits`.
    private(set) var current: Int?
    private(set) var isSearching = false
    private(set) var hasNoText = false
    /// The first hit at or after this place becomes current.
    private var anchor: FindHit?

    var currentHit: FindHit? { current.map { hits[$0] } }

    /// A new search. `keeping` is the hit current before, for a query typed further: it stays
    /// current while it still matches, else the next one after it does. Otherwise the first
    /// hit at or after `anchorPage` does.
    mutating func begin(anchorPage: Int, keeping previous: FindHit?) {
        hits = []
        current = nil
        isSearching = true
        hasNoText = false
        anchor = previous.map { FindHit(page: $0.page, location: $0.location, length: 0) }
            ?? FindHit(page: anchorPage, location: 0, length: 0)
    }

    /// One page's hits, after every earlier page's.
    mutating func add(_ pageHits: [FindHit]) {
        for hit in pageHits {
            hits.append(hit)
            if current == nil, let anchor, !(hit < anchor) {
                current = hits.count - 1
            }
        }
    }

    /// Every page is read: with no hit current yet, the file's first is, as a wrap.
    mutating func finish(anyText: Bool) {
        isSearching = false
        hasNoText = !anyText
        if current == nil, !hits.isEmpty {
            current = 0
        }
    }

    mutating func next() {
        guard !hits.isEmpty else { return }
        current = current.map { ($0 + 1) % hits.count } ?? 0
    }

    mutating func previous() {
        guard !hits.isEmpty else { return }
        current = current.map { ($0 - 1 + hits.count) % hits.count } ?? hits.count - 1
    }

    mutating func clear() {
        self = FindState()
    }

    var counter: Counter {
        if hasNoText {
            return .noText
        }
        if let current {
            return .position(current + 1, hits.count)
        }
        if isSearching {
            return .searching
        }
        return hits.isEmpty && anchor != nil ? .noResults : .idle
    }

    var canStep: Bool { !hits.isEmpty && !hasNoText }
}

/// Find over a whole `PDFDocument`: its pages' text read once, in page order, a page at a
/// time, and kept while the document is open.
@MainActor
@Observable
final class PDFFind {
    var isPresented = false
    var query = ""
    private(set) var state = FindState()
    /// Bumped when the current hit changes, for the view to scroll to it.
    private(set) var step = 0

    @ObservationIgnored private weak var document: PDFDocument?
    @ObservationIgnored private var texts: [FoldedText?] = []
    @ObservationIgnored private var lastQuery: [Character] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    func attach(_ document: PDFDocument) {
        guard self.document !== document else { return }
        task?.cancel()
        self.document = document
        texts = Array(repeating: nil, count: document.pageCount)
        lastQuery = []
        state.clear()
    }

    /// Searches for `query`, from `anchorPage` (0-based).
    func search(_ text: String, anchorPage: Int) {
        let folded = FoldedText.query(text)
        guard folded != lastQuery || folded.isEmpty else { return }
        task?.cancel()
        let typedFurther = !lastQuery.isEmpty && folded.starts(with: lastQuery)
        let keeping = typedFurther ? state.currentHit : nil
        lastQuery = folded
        guard !folded.isEmpty, let document else {
            state.clear()
            step += 1
            return
        }
        state.begin(anchorPage: anchorPage, keeping: keeping)
        let count = document.pageCount
        if texts.count != count {
            texts = Array(repeating: nil, count: count)
        }
        task = Task { [weak self] in
            var lastBreak = ContinuousClock.now
            for index in 0..<count {
                guard let self, !Task.isCancelled, let document = self.document else { return }
                if self.texts[index] == nil {
                    self.texts[index] = FoldedText(document.page(at: index)?.string ?? "")
                }
                let before = self.state.current
                self.state.add(self.texts[index]!.hits(of: folded).map {
                    FindHit(page: index, location: $0.location, length: $0.length)
                })
                if before != self.state.current {
                    self.step += 1
                }
                // The run loop turns between pages, so typing and scrolling stay smooth.
                if ContinuousClock.now - lastBreak > .milliseconds(12) {
                    try? await Task.sleep(for: .milliseconds(1))
                    lastBreak = ContinuousClock.now
                }
            }
            guard let self, !Task.isCancelled else { return }
            let before = self.state.current
            self.state.finish(anyText: self.texts.contains { $0?.isBlank == false })
            if before != self.state.current {
                self.step += 1
            }
        }
    }

    func next() {
        state.next()
        step += 1
    }

    func previous() {
        state.previous()
        step += 1
    }

    /// Closes the bar and clears the hits; the text read stays.
    func close() {
        task?.cancel()
        isPresented = false
        query = ""
        lastQuery = []
        state.clear()
        step += 1
    }
}
