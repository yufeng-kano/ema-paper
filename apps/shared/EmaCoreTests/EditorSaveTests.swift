import Foundation
import Testing
@testable import EmaPaper

/// The editor's saves on a stub server (docs/ios-editor.md § Editing, *Saving*): the base
/// revision each save names, a 409 reading the copy again, a failure kept as unsaved work,
/// a reload during a save run after it, and the notes' `If-Match` and both copies.
@Suite struct EditorSaveTests {
    /// The server's copy, which the stub reads and writes as the API would.
    final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var _markdown: String
        private var _revision = "r1"
        private var _notes: String
        private var _notesRevision = "n1"
        var contentReads = 0
        var notesReads = 0
        var saves: [(base: String, markdown: String)] = []
        var notesSaves: [(ifMatch: String?, text: String)] = []
        /// What the next content saves answer, in order; an empty queue succeeds.
        var saveFailures: [Int] = []
        var notesConflictOnce = false
        /// What the text's reads answer while set.
        var readFailure: Int?
        var saveDelay: TimeInterval = 0
        /// How long a read of the text takes to answer, once counted.
        var readDelay: TimeInterval = 0

        init(markdown: String, notes: String = "") {
            _markdown = markdown
            _notes = notes
        }

        func locked<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }

        /// Another client's save: the copy moves on underneath the editor.
        func changeUnderneath(markdown: String? = nil, notes: String? = nil) {
            locked {
                if let markdown {
                    _markdown = markdown
                    _revision += "+"
                }
                if let notes {
                    _notes = notes
                    _notesRevision += "+"
                }
            }
        }

        var revision: String { locked { _revision } }

        func answer(_ request: URLRequest, _ body: Data) -> StubURLProtocol.Answer {
            switch (request.httpMethod ?? "", request.url!.path()) {
            case ("GET", "/v1/library/documents/34/doc.md"):
                let delay = locked {
                    contentReads += 1
                    return readDelay
                }
                if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                return locked {
                    if let readFailure {
                        return .json(#"{"error": {"type": "internal", "message": "Something broke"}}"#, status: readFailure)
                    }
                    return StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": "\"\(_revision)\""], body: Data(_markdown.utf8))
                }
            case ("GET", "/v1/library/documents/34/notes.md"):
                return locked {
                    notesReads += 1
                    return StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": "\"\(_notesRevision)\""], body: Data(_notes.utf8))
                }
            case ("PUT", "/v1/library/documents/34/doc.md"):
                if saveDelay > 0 { Thread.sleep(forTimeInterval: saveDelay) }
                let ifMatch = request.value(forHTTPHeaderField: "If-Match") ?? ""
                let base = ifMatch.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                let markdown = String(decoding: body, as: UTF8.self)
                return locked {
                    saves.append((base, markdown))
                    if !saveFailures.isEmpty {
                        let status = saveFailures.removeFirst()
                        return .json(#"{"error": {"type": "internal", "message": "Something broke"}}"#, status: status)
                    }
                    guard base == _revision else {
                        return .json(#"{"error": {"type": "revision_conflict", "message": "The document changed"}}"#, status: 409)
                    }
                    _markdown = markdown
                    _revision = "r\(saves.count + 1)"
                    return StubURLProtocol.Answer(headers: ["Content-Type": "application/json", "ETag": "\"\(_revision)\""], body: Data(#"{"revision": "\#(_revision)"}"#.utf8))
                }
            case ("PUT", "/v1/library/documents/34/notes.md"):
                return locked {
                    let ifMatch = request.value(forHTTPHeaderField: "If-Match")
                    notesSaves.append((ifMatch, String(decoding: body, as: UTF8.self)))
                    if notesConflictOnce {
                        notesConflictOnce = false
                        _notes = "theirs"
                        _notesRevision = "n2"
                        return .json(#"{"error": {"type": "revision_conflict", "message": "The notes changed"}}"#, status: 409)
                    }
                    guard ifMatch == "\"\(_notesRevision)\"" else {
                        return .json(#"{"error": {"type": "revision_conflict", "message": "The notes changed"}}"#, status: 409)
                    }
                    _notes = String(decoding: body, as: UTF8.self)
                    _notesRevision = "n\(notesSaves.count + 1)"
                    return StubURLProtocol.Answer(headers: ["Content-Type": "application/json", "ETag": "\"\(_notesRevision)\""], body: Data(#"{"revision": "\#(_notesRevision)"}"#.utf8))
                }
            case ("GET", "/api/skills"):
                return .json(#"{"skills": [{"name": "translate", "description": "Translate", "user_invocable": true}, {"name": "audit", "description": "", "user_invocable": false}]}"#)
            default:
                return .json(#"{"error": {"type": "not_found", "message": ""}}"#, status: 404)
            }
        }
    }

    @MainActor private static func model(_ server: Server) -> EditorModel {
        let (session, config) = StubURLProtocol.session { request, body in server.answer(request, body) }
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        let api = APIClient(config: config, session: session, tokens: tokens)
        // No save goes on a timer here: each test flushes when it means to.
        return EditorModel(
            documentID: 34, api: api, caches: AccountCaches(), userID: nil,
            defaults: UserDefaults(suiteName: UUID().uuidString)!, saveDelay: .seconds(3600)
        )
    }

    @Test @MainActor func aSaveNamesTheRevisionItWasMadeFromAndTheNextNamesTheNewOne() async {
        let server = Server(markdown: "# Title\n\nFirst paragraph.")
        let model = Self.model(server)
        await model.load()
        #expect(model.isEditable)
        #expect(model.skills.map(\.name) == ["translate"])
        #expect(model.canTranslate)

        model.document.edit("# Title\n\nFirst paragraph, edited.")
        #expect(model.document.isDirty)
        await model.document.flush()
        model.document.edit("# Title\n\nFirst paragraph, edited twice.")
        await model.document.flush()

        let saves = server.locked { server.saves }
        #expect(saves.map(\.base) == ["r1", "r2"])
        #expect(saves.last?.markdown == "# Title\n\nFirst paragraph, edited twice.")
        #expect(model.document.revision == "r3")
        #expect(!model.document.isDirty)
        #expect(model.document.failure == nil)
    }

    @Test @MainActor func anEditInPlaceRewritesOnlyItsBlockAndIsSaved() async {
        let server = Server(markdown: "<!-- page: 1 -->\n# Title\n\nKeep *this*  as   it is.\n\nChange me.")
        let model = Self.model(server)
        await model.load()
        let ref = BlockRef(file: .document, at: BlockAt(page: 0, index: 2))
        await model.open(ref)
        #expect(model.editing?.ref == ref)
        model.liveEdit("Changed.")
        await model.close()
        // The untouched paragraph keeps its odd spacing byte for byte.
        #expect(server.locked { server.saves.last?.markdown } == "<!-- page: 1 -->\n# Title\n\nKeep *this*  as   it is.\n\nChanged.")
        #expect(model.editing == nil)
    }

    /// No editor opens while a close's save is out: one opened on the text as it was would
    /// write back over the block action, Undo or Redo the close was made for.
    @Test @MainActor func noEditorOpensWhileACloseIsSaving() async throws {
        let server = Server(markdown: "<!-- page: 1 -->\n# Title\n\nFirst.\n\nSecond.")
        let model = Self.model(server)
        await model.load()
        let second = BlockRef(file: .document, at: BlockAt(page: 0, index: 2))
        await model.open(BlockRef(file: .document, at: BlockAt(page: 0, index: 1)))
        model.liveEdit("First, edited.")
        server.locked { server.saveDelay = 0.4 }
        let close = Task { await model.close() }
        for _ in 0..<200 where !model.document.isSaving {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.document.isSaving)
        await model.open(second)
        #expect(model.editing == nil)
        await close.value
        await model.open(second)
        #expect(model.editing?.ref == second)
    }

    @Test @MainActor func a409ReadsTheCopyAgainDropsTheDraftAndTheUndoStepsAndSaysSo() async {
        let server = Server(markdown: "# Title\n\nOne.\n\nTwo.")
        let model = Self.model(server)
        await model.load()
        server.changeUnderneath(markdown: "# Title\n\nOne.\n\nTwo.\n\nThe agent's.")

        await model.delete(.document, first: BlockAt(page: 0, index: 1), last: BlockAt(page: 0, index: 1))

        #expect(server.locked { server.saves.count } == 1)
        #expect(model.document.text == "# Title\n\nOne.\n\nTwo.\n\nThe agent's.")
        #expect(model.document.revision == server.revision)
        #expect(!model.document.isDirty)
        #expect(!model.canUndo)
        #expect(model.status?.text == String(localized: "editor.status.changed_underneath", table: "Core"))
        #expect(model.placed.count == 4)
    }

    /// A block action whose step a 409 dropped leaves the older notes step on top: the
    /// window's undo must not take it as the action's own.
    @Test @MainActor func aStepA409DroppedLeavesNoStepAfterTheCountTheActionStartedAt() async throws {
        let server = Server(markdown: "# Intro\n\nA passage worth keeping.\n\nTwo.", notes: "")
        let model = Self.model(server)
        await model.load()
        await model.quoteInNotes("A passage worth keeping.", at: BlockAt(page: 0, index: 1))
        let notesStep = try #require(model.lastUndoSerial)
        server.changeUnderneath(markdown: "# Intro\n\nA passage worth keeping.\n\nTwo.\n\nThe agent's.")

        let recorded = model.undoStepsRecorded
        await model.delete(.document, first: BlockAt(page: 0, index: 2), last: BlockAt(page: 0, index: 2))

        #expect(model.undoStepsRecorded > recorded)
        #expect(model.canUndo)
        #expect(model.lastUndoSerial == notesStep)
        #expect(model.lastUndoSerial.map { $0 > recorded } == false)
    }

    @Test @MainActor func aFailedSaveKeepsTheTextAsUnsavedWorkAndTheNextEditRetriesIt() async {
        let server = Server(markdown: "Text.")
        server.locked { server.saveFailures = [500] }
        let model = Self.model(server)
        await model.load()

        model.document.edit("Text, edited.")
        await model.document.flush()
        #expect(model.document.failure != nil)
        #expect(model.document.isDirty)
        #expect(model.document.text == "Text, edited.")
        #expect(model.document.revision == "r1")

        model.document.edit("Text, edited again.")
        await model.document.flush()
        #expect(model.document.failure == nil)
        #expect(!model.document.isDirty)
        let saves = server.locked { server.saves }
        #expect(saves.map(\.base) == ["r1", "r1"])
        #expect(saves.last?.markdown == "Text, edited again.")
    }

    /// Leaving while a save is out waits for it, and what was typed meanwhile goes after it
    /// even when that save failed: closing the document drops nothing.
    @Test @MainActor func leavingWhileASaveIsOutSendsWhatWasTypedMeanwhile() async throws {
        let server = Server(markdown: "Text.")
        server.locked {
            server.saveFailures = [500]
            server.saveDelay = 0.3
        }
        let model = Self.model(server)
        await model.load()

        model.document.edit("Text, edited.")
        let save = Task { await model.document.flush() }
        for _ in 0..<200 where !model.document.isSaving {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.document.isSaving)
        model.document.edit("Text, edited again.")
        await model.document.leave()
        await save.value

        #expect(server.locked { server.saves.map(\.markdown) } == ["Text, edited.", "Text, edited again."])
        #expect(!model.document.isDirty)
        #expect(model.document.failure == nil)
    }

    /// A read that fails is said, never a blank pane, and nothing is editable until one
    /// answers (docs/ios-editor.md § Routes).
    @Test @MainActor func aReadThatFailsSaysWhyAndTheNextOneOpensTheCopy() async {
        let server = Server(markdown: "# Title")
        server.locked { server.readFailure = 503 }
        let model = Self.model(server)
        await model.load()
        #expect(model.loadFailure != nil)
        #expect(!model.isEditable)
        #expect(model.document.text.isEmpty)

        server.locked { server.readFailure = nil }
        await model.reload()
        #expect(model.loadFailure == nil)
        #expect(model.isEditable)
        #expect(model.document.text == "# Title")
    }

    @Test @MainActor func aReloadWhileASaveIsOutRunsOnceTheSaveSettled() async throws {
        let server = Server(markdown: "Before.")
        let model = Self.model(server)
        await model.load()
        #expect(server.locked { server.contentReads } == 1)
        server.locked { server.saveDelay = 0.4 }

        model.document.edit("After.")
        let save = Task { await model.document.flush() }
        for _ in 0..<200 where !model.document.isSaving {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.document.isSaving)
        await model.reload()
        // Noted, not run: the save's revision is not known yet.
        #expect(server.locked { server.contentReads } == 1)

        await save.value
        #expect(server.locked { server.contentReads } == 2)
        #expect(model.document.revision == server.revision)
        #expect(model.document.text == "After.")
        #expect(!model.document.isDirty)
    }

    /// The notes saved while a read is out: the read answers the copy from before the save,
    /// which replaces neither the notes nor the revision the next save names.
    @Test @MainActor func aReadBegunBeforeASaveSettledLeavesWhatWasSaved() async throws {
        let server = Server(markdown: "Text.", notes: "Before.")
        let model = Self.model(server)
        await model.load()
        server.locked { server.readDelay = 0.4 }
        let read = Task { await model.reload() }
        // The notes' read has answered the copy from before the save, the text's is out.
        for _ in 0..<200 where server.locked({ server.notesReads }) < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(server.locked { server.notesReads } == 2)
        model.notes.edit("After.")
        await model.notes.flush()
        #expect(server.locked { server.notesSaves.count } == 1)
        await read.value
        #expect(model.notes.text == "After.")
        #expect(!model.notes.isDirty)
        #expect(model.notes.revision == "n2")
    }

    @Test @MainActor func aReloadReplacesOnlyWhatIsSavedAndTheUnsavedTextMeetsThe409() async {
        let server = Server(markdown: "Mine.")
        let model = Self.model(server)
        await model.load()
        model.document.edit("Mine, typed.")
        server.changeUnderneath(markdown: "Theirs.")

        await model.reload()
        #expect(model.document.text == "Mine, typed.")
        #expect(model.document.revision == "r1")

        await model.document.flush()
        #expect(server.locked { server.saves.first?.base } == "r1")
        // The 409 shows the copy the reader had not seen.
        #expect(model.document.text == "Theirs.")
    }

    @Test @MainActor func aBlockActionUndoesAndRedoesWithItsStatusNote() async {
        let server = Server(markdown: "A.\n\nB.\n\nC.")
        let model = Self.model(server)
        await model.load()

        await model.move(.document, first: BlockAt(page: 0, index: 0), last: BlockAt(page: 0, index: 0), down: true)
        #expect(model.document.text == "B.\n\nA.\n\nC.")
        #expect(model.status?.offersUndo == true)

        await model.undo()
        #expect(model.document.text == "A.\n\nB.\n\nC.")
        #expect(model.status?.text == String(localized: "editor.status.undone", table: "Core"))
        await model.redo()
        #expect(model.document.text == "B.\n\nA.\n\nC.")
        #expect(server.locked { server.saves.map(\.markdown) } == ["B.\n\nA.\n\nC.", "A.\n\nB.\n\nC.", "B.\n\nA.\n\nC."])

        // Typing makes the steps stale.
        await model.open(BlockRef(file: .document, at: BlockAt(page: 0, index: 2)))
        model.liveEdit("C, typed.")
        await model.close()
        #expect(!model.canUndo)
    }

    @Test @MainActor func quoteInNotesAddsTheExcerptOnceUnderItsSection() async {
        let server = Server(markdown: "# Intro\n\nA passage worth keeping.", notes: "")
        let model = Self.model(server)
        await model.load()

        await model.quoteInNotes("A passage worth keeping.", at: BlockAt(page: 0, index: 1))
        let heading = String(localized: "editor.excerpt.heading", table: "Core")
        #expect(model.notes.text == "## \(heading)\n\n> A passage worth keeping.\n\n[Intro](#intro)")
        #expect(model.markers[BlockAt(page: 0, index: 1)]?.count == 1)

        await model.quoteInNotes("A passage worth keeping.", at: BlockAt(page: 0, index: 1))
        #expect(model.status?.text == String(localized: "editor.status.already_in_notes", table: "Core"))
        #expect(server.locked { server.notesSaves.count } == 1)
        #expect(server.locked { server.notesSaves.first?.ifMatch } == "\"n1\"")
    }

    @Test @MainActor func aRefusedNotesSaveOffersBothCopiesAndKeepingMineSavesOverTheirs() async throws {
        let server = Server(markdown: "Text.", notes: "first")
        server.locked { server.notesConflictOnce = true }
        let model = Self.model(server)
        await model.load()

        model.notes.edit("mine")
        await model.notes.flush()
        let conflict = try #require(model.notes.conflict)
        #expect(conflict.mine == "mine")
        #expect(conflict.theirs == "theirs")

        await model.resolveNotes(conflict, keepingMine: true)
        let saves = server.locked { server.notesSaves }
        #expect(saves.map(\.ifMatch) == ["\"n1\"", "\"n2\""])
        #expect(saves.last?.text == "mine")
        #expect(!model.notes.isDirty)
        #expect(model.notes.conflict == nil)
    }

    /// Each file counts the times the server's copy replaced it, which a block action chosen
    /// before checks (docs/mac.md § Screens, *Document*): a reload counts only the file that
    /// changed, a 409 the document, the saved notes chosen over one's own the notes, and one's
    /// own kept nothing.
    @Test @MainActor func eachFileCountsTheCopiesThatReplacedIt() async throws {
        let server = Server(markdown: "One.", notes: "first")
        let model = Self.model(server)
        await model.load()
        var document = model.replacements(.document)
        var notes = model.replacements(.notes)

        server.changeUnderneath(notes: "second")
        await model.reload()
        #expect(model.replacements(.document) == document)
        #expect(model.replacements(.notes) > notes)
        notes = model.replacements(.notes)

        server.changeUnderneath(markdown: "Two.")
        await model.reload()
        #expect(model.replacements(.document) > document)
        #expect(model.replacements(.notes) == notes)
        document = model.replacements(.document)

        server.changeUnderneath(markdown: "Three.")
        model.document.edit("Mine.")
        await model.document.flush()
        try #require(model.document.text == "Three.")
        #expect(model.replacements(.document) > document)
        #expect(model.replacements(.notes) == notes)
        document = model.replacements(.document)

        server.locked { server.notesConflictOnce = true }
        model.notes.edit("mine")
        await model.notes.flush()
        let kept = try #require(model.notes.conflict)
        await model.resolveNotes(kept, keepingMine: true)
        #expect(model.notes.text == "mine")
        #expect(model.replacements(.notes) == notes)

        server.locked { server.notesConflictOnce = true }
        model.notes.edit("mine again")
        await model.notes.flush()
        let theirs = try #require(model.notes.conflict)
        await model.resolveNotes(theirs, keepingMine: false)
        #expect(model.notes.text == "theirs")
        #expect(model.replacements(.notes) > notes)
        #expect(model.replacements(.document) == document)
    }
}
