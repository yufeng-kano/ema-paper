import Foundation

/// The library's undo and redo stacks (docs/ios.md § Screens, *Files*, *Undo*): each step is
/// an undo record as an organizing answer gave it, or as the app wrote it for a new folder or
/// document, kept unread and sent back unchanged. At most `limit` steps; a new step empties
/// the redo stack, as every undo stack does.
struct FileHistory: Sendable {
    static let limit = 50

    struct Step: Equatable, Sendable {
        /// What was done: `new_folder`, `new_document`, `move`, `rename`, `copy`, `trash` or
        /// `put_back`. It names the step in the Edit menu.
        let tool: String
        /// The record `POST /v1/library/undo` takes.
        let record: JSONValue
        /// This step, apart from an equal one: trashing an item again records the same record.
        var id = UUID()

        /// Equal when they do the same.
        static func == (lhs: Step, rhs: Step) -> Bool {
            lhs.tool == rhs.tool && lhs.record == rhs.record
        }
    }

    private(set) var undoSteps: [Step] = []
    private(set) var redoSteps: [Step] = []

    var canUndo: Bool { !undoSteps.isEmpty }
    var canRedo: Bool { !redoSteps.isEmpty }

    mutating func record(_ step: Step) {
        undoSteps.append(step)
        if undoSteps.count > Self.limit {
            undoSteps.removeFirst(undoSteps.count - Self.limit)
        }
        redoSteps = []
    }

    /// The step an undo replays, taken off the stack: the top one, or the very step a window's
    /// menu named wherever it sits, nil once it is gone (the server replays any record and refuses
    /// only what changed since). It goes on the redo stack only once the server did it
    /// (`undone`); a step that failed is dropped, never retried.
    mutating func takeUndo(_ named: Step? = nil) -> Step? {
        guard let named else { return undoSteps.popLast() }
        return undoSteps.lastIndex { $0.id == named.id }.map { undoSteps.remove(at: $0) }
    }

    mutating func undone(_ step: Step) {
        redoSteps.append(step)
    }

    mutating func takeRedo(_ named: Step? = nil) -> Step? {
        guard let named else { return redoSteps.popLast() }
        return redoSteps.lastIndex { $0.id == named.id }.map { redoSteps.remove(at: $0) }
    }

    /// A redone step can be undone again; the redo stack below it stays.
    mutating func redone(_ step: Step) {
        undoSteps.append(step)
        if undoSteps.count > Self.limit {
            undoSteps.removeFirst(undoSteps.count - Self.limit)
        }
    }

    /// The record the app writes for rows it made through a route that answers none (a new
    /// folder or document): the shape the server's own records take for a copy, which an
    /// undo sends to the Trash and a redo puts back (docs/mcp.md § The organizing tools).
    static func appeared(_ items: [LibraryItem]) -> JSONValue {
        .object([
            "type": .string("appear"),
            "items": .array(items.map { item in
                .object(["kind": .string(item.isFolder ? "folder" : "file"), "id": .int(Int64(item.id))])
            }),
        ])
    }

    /// The rows an `appear` record names: what a copy, a paste or a duplicate made, which the
    /// list then selects.
    static func appearedItems(_ record: JSONValue?) -> [LibraryItem] {
        guard let record, record["type"]?.string == "appear" else { return [] }
        return (record["items"]?.array ?? []).compactMap { item in
            guard case .int(let id)? = item["id"] else { return nil }
            return item["kind"]?.string == "folder" ? .folder(Int(id)) : .document(Int(id))
        }
    }
}
