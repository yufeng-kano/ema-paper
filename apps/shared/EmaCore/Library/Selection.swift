import Foundation

/// A row of the library, as a selection, a drag and the undo records name it: a folder and
/// a document may share an id, so the kind is part of the key.
enum LibraryItem: Hashable, Codable, Sendable {
    case folder(Int)
    case document(Int)

    var isFolder: Bool {
        if case .folder = self { true } else { false }
    }

    var id: Int {
        switch self {
        case .folder(let id), .document(let id): id
        }
    }
}

extension Trash.Item {
    /// The Trash row's key: its id and whether it is a folder.
    var key: LibraryItem { kind == "folder" ? .folder(id) : .document(id) }
}

/// The selection of a list, as Finder keeps it (docs/web.md § Files — the library, *A click
/// selects; a double click opens* and *The keyboard is Finder's*). `rows` is always the list
/// in the order it shows. The list's own selection binding drives clicks on the Mac; these
/// are the rules the keys and the menus apply on top, and what the tests hold.
struct RowSelection: Equatable, Sendable {
    var selected: Set<LibraryItem> = []
    /// The row a ⇧-click or ⇧↑↓ extends from: the one clicked or moved to last.
    var anchor: LibraryItem?

    /// A click: alone it selects the row; ⌘ adds or removes it; ⇧ selects the run from the
    /// anchor, which stays.
    mutating func click(_ item: LibraryItem, in rows: [LibraryItem], command: Bool = false, shift: Bool = false) {
        // ⇧↑↓ go on from the row clicked last.
        lead = item
        if shift, let anchor {
            selected = Set(Self.range(rows, from: anchor, to: item))
            return
        }
        if command {
            if selected.contains(item) {
                selected.remove(item)
            } else {
                selected.insert(item)
            }
        } else {
            selected = [item]
        }
        anchor = item
    }

    /// ↑ (−1) or ↓ (+1): the next row alone, or with ⇧ the run from the anchor to it. With
    /// nothing selected, ↓ starts at the first row and ↑ at the last.
    mutating func step(_ delta: Int, in rows: [LibraryItem], extend: Bool = false) {
        guard !rows.isEmpty else { return }
        let focus = extend ? (lead ?? anchor) : (delta > 0 ? lastSelected(in: rows) : firstSelected(in: rows))
        let target: LibraryItem
        if let focus, let index = rows.firstIndex(of: focus) {
            target = rows[min(max(index + delta, 0), rows.count - 1)]
        } else {
            target = delta > 0 ? rows[0] : rows[rows.count - 1]
        }
        if extend, let anchor, rows.contains(anchor) {
            selected = Set(Self.range(rows, from: anchor, to: target))
            lead = target
        } else {
            selected = [target]
            anchor = target
            lead = target
        }
    }

    /// Home and End: the first or the last row, or with ⇧ the run to it.
    mutating func jump(toEnd: Bool, in rows: [LibraryItem], extend: Bool = false) {
        guard let target = toEnd ? rows.last : rows.first else { return }
        if extend, let anchor, rows.contains(anchor) {
            selected = Set(Self.range(rows, from: anchor, to: target))
        } else {
            selected = [target]
            anchor = target
        }
        lead = target
    }

    mutating func selectAll(_ rows: [LibraryItem]) {
        selected = Set(rows)
        anchor = rows.first
        lead = rows.last
    }

    mutating func select(_ items: [LibraryItem]) {
        selected = Set(items)
        anchor = items.first
        lead = items.last
    }

    mutating func clear() {
        selected = []
        anchor = nil
        lead = nil
    }

    /// Drops what the list no longer shows: a row trashed, moved away or filtered out.
    mutating func keep(only rows: [LibraryItem]) {
        let shown = Set(rows)
        selected.formIntersection(shown)
        if let anchor, !shown.contains(anchor) {
            self.anchor = nil
        }
        if let lead, !shown.contains(lead) {
            self.lead = nil
        }
    }

    /// The rows a menu acts on when it opens on `item`: the selection when the row is in it,
    /// else that row alone, which the menu then selects (Finder's right-click).
    func target(of item: LibraryItem) -> Set<LibraryItem> {
        selected.contains(item) ? selected : [item]
    }

    /// The selection in list order.
    func ordered(in rows: [LibraryItem]) -> [LibraryItem] {
        rows.filter(selected.contains)
    }

    /// The end of a ⇧-extended run, which the next ⇧↑↓ moves.
    private var lead: LibraryItem?

    private func firstSelected(in rows: [LibraryItem]) -> LibraryItem? { rows.first(where: selected.contains) }
    private func lastSelected(in rows: [LibraryItem]) -> LibraryItem? { rows.last(where: selected.contains) }

    /// The rows from `from` to `to`, both included, in list order; `to` alone when `from` is
    /// gone from the list, nothing when `to` is.
    static func range(_ rows: [LibraryItem], from: LibraryItem, to: LibraryItem) -> [LibraryItem] {
        guard let end = rows.firstIndex(of: to) else { return [] }
        guard let start = rows.firstIndex(of: from) else { return [to] }
        return Array(rows[min(start, end)...max(start, end)])
    }
}

/// Typing a name's first letters selects the first row starting with them, case and width
/// ignored, begun again after a second's pause (docs/web.md § Files, *The keyboard is
/// Finder's*).
struct TypeAhead: Sendable {
    static let pause: TimeInterval = 1
    private(set) var typed = ""
    private var last: Date?

    /// What has been typed so far once `characters` are added at `now`.
    mutating func type(_ characters: String, at now: Date = .now) -> String {
        if let last, now.timeIntervalSince(last) > Self.pause {
            typed = ""
        }
        typed += characters
        last = now
        return typed
    }

    /// The first row, in list order, whose name starts with `prefix`.
    static func match(_ rows: [(item: LibraryItem, name: String)], prefix: String) -> LibraryItem? {
        guard !prefix.isEmpty else { return nil }
        return rows.first { $0.name.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }?.item
    }
}

/// How much of a name a rename selects when it opens: a document's name up to its
/// extension, a folder's whole name (Finder's choice). A leading dot is a name, not an
/// extension.
func renameSelectionEnd(_ name: String, isFolder: Bool) -> String.Index {
    guard !isFolder, let dot = name.lastIndex(of: "."), dot != name.startIndex else {
        return name.endIndex
    }
    return dot
}

/// The folder ids a folder may not be moved into: itself and everything under it.
func subtree(of root: Int, in folders: [Library.Folder]) -> Set<Int> {
    var found: Set<Int> = [root]
    var frontier = [root]
    while let current = frontier.popLast() {
        for child in folders where child.parentID == current && !found.contains(child.id) {
            found.insert(child.id)
            frontier.append(child.id)
        }
    }
    return found
}
