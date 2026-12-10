import Foundation
import Observation

/// One file the editor saves, the document's text or its notes (docs/ios-editor.md
/// § Editing, *Saving*): the text being edited, the copy last read or saved and its
/// revision, a debounced save that names that revision, and what a refusal does.
@MainActor
@Observable
final class ContentSaver {
    /// What a 409 `revision_conflict` does: the document reads the copy again and drops the
    /// draft; the notes offer both copies.
    enum ConflictPolicy: Sendable {
        case reload, offer
    }

    /// Both copies of a save the server refused, for the reader to choose. Nothing was
    /// overwritten.
    struct Conflict: Identifiable, Equatable {
        let id = UUID()
        let mine: String
        let theirs: String
        let theirRevision: String
    }

    /// The text as the reader has it, unsaved work included.
    private(set) var text: String
    /// The text as last read or saved: what `revision` names.
    private(set) var saved: String
    /// Nil until the copy was read: there is nothing to save over before.
    private(set) var revision: String?
    private(set) var isSaving = false
    /// Why the last save failed; nil once one succeeds.
    private(set) var failure: String?
    var conflict: Conflict?

    var isDirty: Bool { text != saved }
    var isLoaded: Bool { revision != nil }

    let policy: ConflictPolicy
    /// Sends the text made from the revision named; answers the new revision.
    private let save: @MainActor (_ text: String, _ base: String) async throws -> String
    /// Reads this file's current copy and revision again.
    private let fetch: @MainActor () async throws -> (text: String, revision: String)
    /// How long after the last change a save goes.
    private let delay: Duration
    private var pending: Task<Void, Never>?
    /// The text changed while a save was out: another goes once it settles.
    private var again = false

    /// Heard after a 409 under `.reload`: the draft is gone and the copy read again.
    var onReloadedAfterConflict: @MainActor () -> Void = {}
    /// Heard each time a save settled, whatever its outcome.
    var onSettled: @MainActor () async -> Void = {}

    init(
        text: String = "",
        policy: ConflictPolicy,
        delay: Duration = .milliseconds(1200),
        save: @escaping @MainActor (_ text: String, _ base: String) async throws -> String,
        fetch: @escaping @MainActor () async throws -> (text: String, revision: String)
    ) {
        self.text = text
        saved = text
        self.policy = policy
        self.delay = delay
        self.save = save
        self.fetch = fetch
    }

    /// The copy as the server has it. Only what is saved is replaced: unsaved text stays, on
    /// the revision it was made from, so its next save meets the 409 rather than overwriting
    /// a copy the reader never saw.
    func receive(_ fresh: String, revision freshRevision: String) {
        if !isDirty || revision == nil {
            text = fresh
            saved = fresh
            revision = freshRevision
        }
    }

    /// A change typed or made by a block action: saved `delay` after the last one.
    func edit(_ new: String) {
        guard new != text else { return }
        text = new
        schedule()
    }

    /// A change saved at once (a block action, *Done*).
    func editNow(_ new: String) async {
        text = new
        pending?.cancel()
        pending = nil
        await flush()
    }

    private func schedule() {
        pending?.cancel()
        let delay = self.delay
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    /// Saves the unsaved text now, if there is any and the copy was read. A save already out
    /// is waited for; the text that changed meanwhile goes after it.
    func flush() async {
        guard isDirty, let base = revision else { return }
        guard !isSaving else {
            again = true
            return
        }
        isSaving = true
        let sending = text
        do {
            let fresh = try await save(sending, base)
            revision = fresh
            saved = sending
            failure = nil
        } catch let refusal as APIError where refusal.status == 409 && refusal.type == "revision_conflict" {
            await conflicted(sending: sending)
        } catch {
            // Kept as unsaved work: the next edit, or leaving, retries it.
            failure = error.localizedDescription
        }
        isSaving = false
        let more = again
        again = false
        await onSettled()
        if more, isDirty, failure == nil, conflict == nil {
            await flush()
        }
    }

    private func conflicted(sending: String) async {
        do {
            let (theirs, theirRevision) = try await fetch()
            switch policy {
            case .reload:
                text = theirs
                saved = theirs
                revision = theirRevision
                failure = nil
                onReloadedAfterConflict()
            case .offer:
                conflict = Conflict(mine: sending, theirs: theirs, theirRevision: theirRevision)
                failure = nil
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    /// The reader's choice between the two copies: theirs replaces the text, mine is saved
    /// again over the copy the reader has now seen.
    func resolve(_ conflict: Conflict, keepingMine: Bool) async {
        self.conflict = nil
        saved = conflict.theirs
        revision = conflict.theirRevision
        if keepingMine {
            text = conflict.mine
            await flush()
        } else {
            text = conflict.theirs
        }
    }

    /// Leaving the document: any unsaved text is tried once more.
    func leave() async {
        pending?.cancel()
        pending = nil
        await flush()
    }
}
