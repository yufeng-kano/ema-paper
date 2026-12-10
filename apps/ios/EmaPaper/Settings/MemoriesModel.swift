import Foundation
import Observation

/// The chat agent's memories: the list, its filter and search, and each change
/// (docs/ios-settings.md § Agent, *Memory*).
@MainActor
@Observable
final class MemoriesModel {
    private let api: SettingsAPI
    private let cache: SettingsCache
    private(set) var memories: [MemoryItem] = []
    private(set) var hasLoaded = false
    /// A kind, or nil for every kind.
    var filter: String?
    var search = ""
    var error: String?

    init(api: SettingsAPI, cache: SettingsCache) {
        self.api = api
        self.cache = cache
        if let cached = cache.read(MemoriesAnswer.self, SettingsCache.memories) {
            memories = cached.memories
            hasLoaded = true
        }
    }

    func load() async {
        do {
            let (answer, data) = try await api.memories()
            memories = answer.memories
            cache.write(data, SettingsCache.memories)
            hasLoaded = true
            error = nil
        } catch {
            self.error = settingsMessage(error)
        }
    }

    // MARK: What the list shows

    /// Sorted by kind, then pinned first, then the most recently changed.
    static func ordered(_ items: [MemoryItem]) -> [MemoryItem] {
        items.sorted { a, b in
            let kindA = MemoryItem.kinds.firstIndex(of: a.kind) ?? MemoryItem.kinds.count
            let kindB = MemoryItem.kinds.firstIndex(of: b.kind) ?? MemoryItem.kinds.count
            if kindA != kindB { return kindA < kindB }
            if a.pinned != b.pinned { return a.pinned }
            return a.updatedAt > b.updatedAt
        }
    }

    /// The memories the chips and the search let through, in the list's order.
    var shown: [MemoryItem] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return Self.ordered(memories.filter { item in
            (filter == nil || item.kind == filter)
                && (query.isEmpty || item.text.localizedStandardContains(query))
        })
    }

    func count(of kind: String?) -> Int {
        kind.map { kind in memories.filter { $0.kind == kind }.count } ?? memories.count
    }

    // MARK: Changes

    /// Pins or unpins at once; a refusal puts it back.
    func setPinned(_ id: Int, _ pinned: Bool) async {
        guard let index = memories.firstIndex(where: { $0.id == id }) else { return }
        let before = memories[index].pinned
        memories[index].pinned = pinned
        do {
            replace(try await api.putMemory(id, ["pinned": .bool(pinned)]))
            error = nil
        } catch {
            if let index = memories.firstIndex(where: { $0.id == id }) {
                memories[index].pinned = before
            }
            self.error = settingsMessage(error)
        }
    }

    /// Saves the editor's fields. `everyDocument` widens a memory of one document to every
    /// document (`document_id: null`). True once saved; a refusal is left in `error`.
    @discardableResult
    func edit(_ id: Int, kind: String, text: String, everyDocument: Bool) async -> Bool {
        var fields: [String: JSONValue] = ["kind": .string(kind), "text": .string(text)]
        if everyDocument {
            fields["document_id"] = .null
        }
        do {
            replace(try await api.putMemory(id, fields))
            error = nil
            return true
        } catch {
            self.error = settingsMessage(error)
            return false
        }
    }

    /// A new memory of the reader's own, for every document.
    @discardableResult
    func add(kind: String, text: String) async -> Bool {
        do {
            let made = try await api.createMemory(["kind": .string(kind), "text": .string(text)])
            memories.insert(made, at: 0)
            error = nil
            return true
        } catch {
            self.error = settingsMessage(error)
            return false
        }
    }

    func delete(_ id: Int) async {
        do {
            try await api.deleteMemory(id)
            memories.removeAll { $0.id == id }
            error = nil
        } catch {
            self.error = settingsMessage(error)
        }
    }

    /// *Clear all memories*; the memory switches stay as they are.
    func clearAll() async {
        do {
            try await api.deleteAllMemories()
            memories = []
            error = nil
        } catch {
            self.error = settingsMessage(error)
        }
    }

    private func replace(_ item: MemoryItem) {
        if let index = memories.firstIndex(where: { $0.id == item.id }) {
            memories[index] = item
        }
    }
}
