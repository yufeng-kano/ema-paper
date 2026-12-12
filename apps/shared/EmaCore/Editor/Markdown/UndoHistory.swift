import Foundation

// The block actions' own undo (`UndoHistory`, `diffSpans` in `apps/web/app/lib/blocks.ts`;
// docs/web.md § Editing, *Undo and the status note*). It keeps spans of UTF-16 code units and
// hashes of the texts, never copies of a document that may be megabytes long.

enum UndoFile: Sendable, Equatable {
    case document, notes
}

/// One change: at `at`, `removed` was replaced by `inserted`, in UTF-16 code units.
struct UndoSpan: Equatable, Sendable {
    var at: Int
    var removed: [UInt16]
    var inserted: [UInt16]
}

enum UndoSpans {
    private static let separatorReach = 4

    /// The spans that turn `before` into `after`: one span between the common head and tail,
    /// or, when that span is a run moved past another, its removal and its insertion.
    static func diff(_ before: [UInt16], _ after: [UInt16]) -> [UndoSpan] {
        guard before != after else { return [] }
        let shortest = min(before.count, after.count)
        var head = 0
        while head < shortest, before[head] == after[head] {
            head += 1
        }
        var tail = 0
        while tail < shortest - head, before[before.count - 1 - tail] == after[after.count - 1 - tail] {
            tail += 1
        }
        let removed = Array(before[head..<(before.count - tail)])
        let inserted = Array(after[head..<(after.count - tail)])
        if removed.count == inserted.count, !removed.isEmpty {
            for back in 0...min(separatorReach, head) {
                for forward in 0...min(separatorReach, tail) {
                    let start = head - back
                    let from = Array(before[start..<(before.count - tail + forward)])
                    let to = Array(after[start..<(after.count - tail + forward)])
                    guard let turn = rotation(from, to) else { continue }
                    if turn <= from.count - turn {
                        let run = Array(from[0..<turn])
                        return [
                            UndoSpan(at: start, removed: run, inserted: []),
                            UndoSpan(at: start + from.count - turn, removed: [], inserted: run),
                        ]
                    }
                    let run = Array(from[turn...])
                    return [
                        UndoSpan(at: start + turn, removed: run, inserted: []),
                        UndoSpan(at: start, removed: [], inserted: run),
                    ]
                }
            }
        }
        return [UndoSpan(at: head, removed: removed, inserted: inserted)]
    }

    /// The `k` for which `to` is `from` rotated left by `k`, or nil.
    static func rotation(_ from: [UInt16], _ to: [UInt16]) -> Int? {
        guard from.count == to.count, from.count >= 2 else { return nil }
        let count = from.count
        for k in 1..<count where from[k] == to[0] {
            var same = true
            for offset in 0..<count where from[(k + offset) % count] != to[offset] {
                same = false
                break
            }
            if same { return k }
        }
        return nil
    }

    static func apply(_ text: [UInt16], _ spans: [UndoSpan]) -> [UInt16] {
        spans.reduce(text) { out, span in
            Array(out[0..<span.at]) + span.inserted + Array(out[(span.at + span.removed.count)...])
        }
    }

    static func revert(_ text: [UInt16], _ spans: [UndoSpan]) -> [UInt16] {
        spans.reversed().reduce(text) { out, span in
            Array(out[0..<span.at]) + span.removed + Array(out[(span.at + span.inserted.count)...])
        }
    }

    /// The stretches of the resulting text an undo or a redo put back: what to select.
    static func restoredRanges(_ spans: [UndoSpan], redo: Bool) -> [Range<Int>] {
        let ranges = spans.compactMap { span -> Range<Int>? in
            let back = redo ? span.inserted : span.removed
            return back.isEmpty ? nil : span.at..<(span.at + back.count)
        }
        if !ranges.isEmpty { return ranges }
        return spans.prefix(1).map { $0.at..<$0.at }
    }

    /// The blocks a stretch of the file holds, by position in `placed`: each at least half
    /// inside a range, or holding all of it; the block at an empty range's point otherwise.
    static func blocks(in markdown: String, _ placed: [PlacedBlock], ranges: [Range<Int>]) -> [Int] {
        let spans = zip(placed, Markdown.locateSources(markdown, placed.map(\.block))).map { entry, span in
            entry.block.isComment ? nil : span
        }
        var found = Set<Int>()
        for range in ranges {
            var held: [Int] = []
            for (index, span) in spans.enumerated() {
                guard let span else { continue }
                let overlap = min(span.upperBound, range.upperBound) - max(span.lowerBound, range.lowerBound)
                let within = span.lowerBound <= range.lowerBound && range.upperBound <= span.upperBound
                if overlap > 0, overlap * 2 >= span.count || within {
                    held.append(index)
                }
            }
            if held.isEmpty, let point = spans.firstIndex(where: { $0 != nil && $0!.upperBound > range.lowerBound }) {
                held = [point]
            }
            found.formUnion(held)
        }
        return found.sorted()
    }
}

/// The stack itself: at most `limit` steps across the document and the notes.
struct UndoHistory: Sendable {
    struct Step: Sendable, Equatable {
        var file: UndoFile
        var spans: [UndoSpan]
        var before: String
        var after: String
        /// Its place in the order steps were recorded, from 1.
        var serial = 0
    }

    struct Result: Equatable {
        var file: UndoFile
        var text: String
        var ranges: [Range<Int>]
    }

    private(set) var done: [Step] = []
    private(set) var undone: [Step] = []
    /// Every step recorded, never lowered: the last step's `serial`.
    private(set) var recorded = 0
    let limit: Int

    init(limit: Int = 50) {
        self.limit = limit
    }

    /// The text's length and a hash of it: what *exactly what the action left* is checked by.
    static func hash(_ units: [UInt16]) -> String {
        var hasher = Hasher()
        hasher.combine(units)
        return "\(units.count):\(hasher.finalize())"
    }

    var canUndo: Bool { !done.isEmpty }
    var canRedo: Bool { !undone.isEmpty }

    /// A block action: `before` became `after`. A new action ends every redo.
    mutating func record(_ file: UndoFile, before: String, after: String) {
        let from = Array(before.utf16)
        let to = Array(after.utf16)
        let spans = UndoSpans.diff(from, to)
        guard !spans.isEmpty else { return }
        recorded += 1
        done.append(Step(file: file, spans: spans, before: Self.hash(from), after: Self.hash(to), serial: recorded))
        if done.count > limit {
            done.removeFirst()
        }
        undone = []
    }

    /// A change to `file` that was not a block action: every step on it is stale.
    mutating func clear(_ file: UndoFile) {
        done.removeAll { $0.file == file }
        undone.removeAll { $0.file == file }
    }

    mutating func undo(_ current: (UndoFile) -> String) -> Result? {
        while let step = done.last {
            let text = Array(current(step.file).utf16)
            if Self.hash(text) != step.after {
                clear(step.file)
                continue
            }
            done.removeLast()
            undone.append(step)
            return Result(file: step.file, text: String(decoding: UndoSpans.revert(text, step.spans), as: UTF16.self), ranges: UndoSpans.restoredRanges(step.spans, redo: false))
        }
        return nil
    }

    mutating func redo(_ current: (UndoFile) -> String) -> Result? {
        while let step = undone.last {
            let text = Array(current(step.file).utf16)
            if Self.hash(text) != step.before {
                clear(step.file)
                continue
            }
            undone.removeLast()
            done.append(step)
            return Result(file: step.file, text: String(decoding: UndoSpans.apply(text, step.spans), as: UTF16.self), ranges: UndoSpans.restoredRanges(step.spans, redo: true))
        }
        return nil
    }
}
