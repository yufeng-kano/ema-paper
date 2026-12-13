import Foundation
import Testing
@testable import EmaPaper

/// The Files screen's logic (docs/ios.md § Screens, *Files* and *Upload*): the control
/// plane's library read, the selection, the undo stack, batch operations, copy and paste,
/// the upload queue and the addresses. Every request goes to a stub.
enum FilesFixture {
    /// `GET /api/library` as the API writes it (docs/api.md § The library). A folder and a
    /// document of the Trash share id 9.
    static let library = """
        {"folders": [{"id": 12, "parent_id": null, "name": "DL", "created_at": "2026-11-30T08:00:00Z"},
                     {"id": 15, "parent_id": 12, "name": "DINO", "created_at": "2026-12-01T08:00:00Z"},
                     {"id": 16, "parent_id": null, "name": "Reading", "created_at": "2026-12-02T08:00:00Z"}],
         "documents": [
           {"id": 34, "folder_id": 15, "name": "iBOT.pdf", "job_id": "j1", "storage_bytes": 5000, "status": "failed",
            "kind": "pdf", "model": "m-1", "page_count": 21, "pages_done": 18, "size_bytes": 4194304, "error": null,
            "created_at": "2026-12-01T08:00:00.123456Z", "failed_pages": 3, "checking": false, "reconvert": null,
            "view": null, "original": true, "media_type": null},
           {"id": 35, "folder_id": null, "name": "ideas.md", "job_id": null, "storage_bytes": 12, "status": null,
            "kind": "markdown", "model": null, "page_count": null, "pages_done": null, "size_bytes": null, "error": null,
            "created_at": "2026-12-06T08:00:00Z", "failed_pages": null, "checking": false, "reconvert": null,
            "view": null, "original": null, "media_type": null},
           {"id": 36, "folder_id": 12, "name": "paper.pdf", "job_id": "j2", "storage_bytes": 9000, "status": "succeeded",
            "kind": "pdf", "model": "m-1", "page_count": 10, "pages_done": 10, "size_bytes": 8000, "error": null,
            "created_at": "2026-12-06T08:00:00Z", "failed_pages": null, "checking": false,
            "reconvert": {"status": "running", "model": "m-2", "page_count": 10, "pages_done": 4, "error": null,
                          "failed_pages": null, "checking": false},
            "view": "markdown", "original": true, "media_type": null},
           {"id": 37, "folder_id": 12, "name": "scan.png", "job_id": null, "storage_bytes": 2048, "status": null,
            "kind": "file", "model": null, "page_count": null, "pages_done": null, "size_bytes": 2048, "error": null,
            "created_at": "2026-12-07T08:00:00Z", "failed_pages": null, "checking": false, "reconvert": null,
            "view": null, "original": null, "media_type": "image/png"}],
         "trash": {"folders": [{"id": 9, "parent_id": 12, "name": "old", "trashed_at": "2026-12-05T08:00:00Z", "origin": ["DL"], "items": 2}],
                   "documents": [{"id": 9, "folder_id": null, "name": "draft.md", "kind": "markdown", "storage_bytes": 12,
                                  "trashed_at": "2026-12-06T08:00:00Z", "origin": []}]}}
        """

    static let limits = """
        {"upload_max_bytes": 100, "accepted_media_types": ["application/pdf", "image/png", "text/markdown"],
         "accepted_extensions": [".pdf", ".png", ".md"], "markdown_media_types": ["text/markdown"],
         "markdown_extensions": [".md", ".markdown"], "markdown_max_bytes": 50, "file_max_bytes": 200,
         "attachment_max_bytes": 1, "attachments_per_message": 1, "attachment_extensions": [], "selection_max_chars": 1,
         "trash_retention_days": 30}
        """

    /// A model on a stub that answers `GET /api/library` with `library` and the rest with
    /// `handler`, recording every request's path and body.
    @MainActor
    static func model(
        recording sent: Locked<[(path: String, method: String, body: Data)]> = Locked([]),
        _ handler: @escaping @Sendable (URLRequest, Data) -> StubURLProtocol.Answer? = { _, _ in nil }
    ) -> LibraryModel {
        let (session, config) = StubURLProtocol.session { request, body in
            let path = request.url!.path()
            sent.withLock { $0.append((path, request.httpMethod ?? "GET", body)) }
            if let answer = handler(request, body) {
                return answer
            }
            if path == "/api/library" {
                return .json(library)
            }
            return .json(#"{"error": {"type": "invalid_request", "message": "No such thing"}}"#, status: 404)
        }
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        let caches = AccountCaches(
            cachesRoot: .temporaryDirectory.appending(path: UUID().uuidString),
            originalsRoot: .temporaryDirectory.appending(path: UUID().uuidString)
        )
        return LibraryModel(api: APIClient(config: config, session: session, tokens: tokens), caches: caches, cachedUserID: nil)
    }

    static func json(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    static func organized(_ undo: String) -> StubURLProtocol.Answer {
        .json(#"{"result": "Done.", "done": 1, "failed": 0, "undo": \#(undo)}"#)
    }
}

@Suite struct ControlLibraryTests {
    @Test func rowsGetTheDataPlanesPathsAndTheParseState() throws {
        let answer = try APIClient.decoder.decode(ControlLibrary.self, from: Data(FilesFixture.library.utf8))
        let library = answer.library()
        #expect(library.folders.map(\.path) == ["DL", "DL/DINO", "Reading"])
        #expect(library.folders.map(\.createdAt) == [
            try Date("2026-11-30T08:00:00Z", strategy: .iso8601), try Date("2026-12-01T08:00:00Z", strategy: .iso8601),
            try Date("2026-12-02T08:00:00Z", strategy: .iso8601),
        ])
        let paths = Dictionary(uniqueKeysWithValues: library.documents.map { ($0.id, $0.path) })
        #expect(paths == [34: "DL/DINO/iBOT.pdf", 35: "ideas.md", 36: "DL/paper.pdf", 37: "DL/scan.png"])
        let failed = try #require(library.documents.first { $0.id == 34 })
        #expect(failed.failedPages == 3 && failed.original == true && failed.storageBytes == 5000)
        let reconverting = try #require(library.documents.first { $0.id == 36 })
        #expect(reconverting.isReconverting && !reconverting.isParsing && reconverting.reconvert?.model == "m-2")
        #expect(try #require(library.documents.first { $0.id == 37 }).isConvertible)
        #expect(!failed.isConvertible)
    }

    /// The Trash, newest first, each item's path its origin and its name: what `put_back`
    /// takes. A folder and a document with the same id are two rows.
    @Test func theTrashListsWhatPutBackTakes() throws {
        let answer = try APIClient.decoder.decode(ControlLibrary.self, from: Data(FilesFixture.library.utf8))
        let trash = answer.trashItems()
        #expect(trash.map(\.path) == ["draft.md", "DL/old"])
        #expect(trash.map(\.key) == [.document(9), .folder(9)])
        #expect(trash[1].items == 2 && trash[0].storageBytes == 12)
    }

    /// A folder whose parent is missing, or a cycle, still gets a path rather than a hang.
    @Test func aBrokenTreeStillEnds() throws {
        let payload = #"{"folders": [{"id": 1, "parent_id": 2, "name": "a"}, {"id": 2, "parent_id": 1, "name": "b"}], "documents": [], "trash": {"folders": [], "documents": []}}"#
        let library = try APIClient.decoder.decode(ControlLibrary.self, from: Data(payload.utf8)).library()
        #expect(library.folders.map(\.path) == ["b/a", "a/b"])
    }

    @Test @MainActor func aServerWithoutTheControlPlaneIsReadOnTheDataPlane() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = FilesFixture.model(recording: sent) { request, _ in
            switch request.url!.path() {
            // 403, not 401: a 401 would refresh the token first, against a stub with no token route.
            case "/api/library": return .json(#"{"error": {"type": "auth", "message": "No."}}"#, status: 403)
            case "/v1/library": return .json(#"{"folders": [{"id": 12, "parent_id": null, "name": "DL", "path": "DL"}], "documents": []}"#)
            case "/v1/library/trash": return .json(#"{"trash": [{"id": 3, "kind": "file", "name": "x", "path": "DL/x", "trashed_at": "2026-12-05T08:00:00Z"}]}"#)
            default: return nil
            }
        }
        await model.load()
        #expect(model.error == nil)
        #expect(model.dataPlaneOnly)
        #expect(model.folders(in: nil).map(\.name) == ["DL"])
        #expect(model.trash.map(\.path) == ["DL/x"])
        await model.load()
        // Remembered: the control plane is not asked again.
        #expect(sent.withLock { $0 }.filter { $0.path == "/api/library" }.count == 1)
    }
}

@Suite struct RowSelectionTests {
    let rows: [LibraryItem] = [.folder(1), .folder(2), .document(1), .document(2), .document(3)]

    @Test func aClickSelectsAloneAndCommandClickToggles() {
        var selection = RowSelection()
        selection.click(.folder(2), in: rows)
        #expect(selection.selected == [.folder(2)])
        selection.click(.document(2), in: rows, command: true)
        #expect(selection.selected == [.folder(2), .document(2)])
        selection.click(.folder(2), in: rows, command: true)
        #expect(selection.selected == [.document(2)])
        selection.click(.document(1), in: rows)
        #expect(selection.selected == [.document(1)])
    }

    /// ⇧-click selects the run from the row clicked last, which stays the anchor.
    @Test func shiftClickSelectsTheRunFromTheAnchor() {
        var selection = RowSelection()
        selection.click(.folder(2), in: rows)
        selection.click(.document(2), in: rows, shift: true)
        #expect(selection.ordered(in: rows) == [.folder(2), .document(1), .document(2)])
        selection.click(.folder(1), in: rows, shift: true)
        #expect(selection.ordered(in: rows) == [.folder(1), .folder(2)])
    }

    @Test func arrowsMoveAndShiftArrowsExtend() {
        var selection = RowSelection()
        selection.step(1, in: rows)
        #expect(selection.selected == [.folder(1)])
        selection.step(1, in: rows)
        selection.step(1, in: rows, extend: true)
        selection.step(1, in: rows, extend: true)
        #expect(selection.ordered(in: rows) == [.folder(2), .document(1), .document(2)])
        // Back up past the anchor: the run turns round it.
        selection.step(-1, in: rows, extend: true)
        selection.step(-1, in: rows, extend: true)
        selection.step(-1, in: rows, extend: true)
        #expect(selection.ordered(in: rows) == [.folder(1), .folder(2)])
        // A plain arrow from a run starts again from its end.
        selection.step(-1, in: rows)
        #expect(selection.selected == [.folder(1)])
        selection.step(-1, in: rows)
        #expect(selection.selected == [.folder(1)])
        selection.jump(toEnd: true, in: rows, extend: true)
        #expect(selection.selected == Set(rows))
    }

    /// A menu on a row in the selection acts on all of it; on another row, on that row.
    @Test func aMenuActsOnTheSelectionOrOnItsRow() {
        var selection = RowSelection()
        selection.selectAll([.folder(1), .document(1)])
        #expect(selection.target(of: .document(1)) == [.folder(1), .document(1)])
        #expect(selection.target(of: .document(3)) == [.document(3)])
    }

    @Test func rowsThatLeaveTheListLeaveTheSelection() {
        var selection = RowSelection()
        selection.click(.folder(1), in: rows)
        selection.click(.document(3), in: rows, command: true)
        selection.keep(only: [.document(3)])
        #expect(selection.selected == [.document(3)])
        #expect(selection.anchor == .document(3))
        #expect(RowSelection.range(rows, from: .folder(9), to: .document(1)) == [.document(1)])
        #expect(RowSelection.range(rows, from: .folder(1), to: .folder(9)).isEmpty)
    }

    @Test func typingSelectsTheFirstNameStartingWithIt() {
        let named: [(item: LibraryItem, name: String)] = [(.folder(1), "Deep learning"), (.document(1), "DINO.pdf"), (.document(2), "dino-v2.pdf")]
        var typeAhead = TypeAhead()
        let start = Date(timeIntervalSince1970: 0)
        #expect(TypeAhead.match(named, prefix: typeAhead.type("d", at: start)) == .folder(1))
        #expect(TypeAhead.match(named, prefix: typeAhead.type("i", at: start.addingTimeInterval(0.4))) == .document(1))
        #expect(typeAhead.typed == "di")
        #expect(TypeAhead.match(named, prefix: typeAhead.type("NO-", at: start.addingTimeInterval(0.8))) == .document(2))
        // After a pause, typing starts again.
        #expect(typeAhead.type("r", at: start.addingTimeInterval(3)) == "r")
        #expect(TypeAhead.match(named, prefix: "r") == nil)
    }

    @Test func aRenameSelectsTheNameBeforeItsExtension() {
        let name = "DINO v2.pdf"
        #expect(String(name[..<renameSelectionEnd(name, isFolder: false)]) == "DINO v2")
        #expect(renameSelectionEnd("Papers.2026", isFolder: true) == "Papers.2026".endIndex)
        #expect(renameSelectionEnd(".env", isFolder: false) == ".env".endIndex)
        #expect(renameSelectionEnd("README", isFolder: false) == "README".endIndex)
    }
}

@Suite struct FileHistoryTests {
    private func step(_ n: Int) -> FileHistory.Step {
        FileHistory.Step(tool: "move", record: .object(["n": .int(Int64(n))]))
    }

    @Test func undoAndRedoWalkTheStacksAndANewStepEndsTheRedos() {
        var history = FileHistory()
        history.record(step(1))
        history.record(step(2))
        let undone = history.takeUndo()
        #expect(undone == step(2))
        history.undone(step(2))
        #expect(history.canRedo)
        let redone = history.takeRedo()
        #expect(redone == step(2))
        history.redone(step(2))
        #expect(history.undoSteps == [step(1), step(2)])
        _ = history.takeUndo()
        history.undone(step(2))
        history.record(step(3))
        #expect(!history.canRedo)
        #expect(history.undoSteps == [step(1), step(3)])
    }

    @Test func itKeepsTheLastFiftySteps() {
        var history = FileHistory()
        for n in 1...60 {
            history.record(step(n))
        }
        #expect(history.undoSteps.count == FileHistory.limit)
        #expect(history.undoSteps.first == step(11))
    }

    /// The record the app writes for a new folder or document is the server's own shape,
    /// and reads back as the rows it names.
    @Test func anAppearRecordNamesItsRows() {
        let record = FileHistory.appeared([.folder(4), .document(7)])
        #expect(record == .object(["type": .string("appear"), "items": .array([
            .object(["kind": .string("folder"), "id": .int(4)]),
            .object(["kind": .string("file"), "id": .int(7)]),
        ])]))
        #expect(FileHistory.appearedItems(record) == [.folder(4), .document(7)])
        #expect(FileHistory.appearedItems(.object(["type": .string("trash"), "items": .array([])])).isEmpty)
    }
}

@Suite(.serialized) struct LibraryOperationTests {
    @Test @MainActor func aBatchGoesToTheTrashInOneCallAndUndoAndRedoReplayItsRecord() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let record = #"{"type": "trash", "items": [{"kind": "file", "id": 34}, {"kind": "folder", "id": 16}]}"#
        let model = FilesFixture.model(recording: sent) { request, _ in
            switch request.url!.path() {
            case "/v1/library/trash": FilesFixture.organized(record)
            case "/v1/library/undo": FilesFixture.organized("null")
            default: nil
            }
        }
        await model.load()
        await model.trash([.document(34), .folder(16)])
        #expect(model.error == nil)
        #expect(model.note?.undoable == true)
        let trash = try #require(sent.withLock { $0 }.first { $0.path == "/v1/library/trash" })
        #expect(try FilesFixture.json(trash.body) == .object(["paths": .array([.string("DL/DINO/iBOT.pdf"), .string("Reading")])]))
        #expect(model.history.undoSteps.count == 1)

        await model.undo()
        #expect(model.history.canRedo && !model.history.canUndo)
        await model.redo()
        #expect(model.history.canUndo && !model.history.canRedo)
        let replays = try sent.withLock { $0 }.filter { $0.path == "/v1/library/undo" }.map { try FilesFixture.json($0.body) }
        let original = try FilesFixture.json(Data(record.utf8))
        #expect(replays == [.object(["step": original]), .object(["step": original, "redo": .bool(true)])])
    }

    /// A step the server refuses, because the library changed elsewhere, is dropped with
    /// its message and never offered again.
    @Test @MainActor func aRefusedUndoIsDropped() async throws {
        let model = FilesFixture.model { request, _ in
            switch request.url!.path() {
            case "/v1/library/move": FilesFixture.organized(#"{"type": "move", "moves": [{"item": {"kind": "file", "id": 35}, "from": null, "to": 12, "fromName": "ideas.md", "toName": "ideas.md"}]}"#)
            case "/v1/library/undo": .json(#"{"error": {"type": "invalid_request", "message": "It was moved since."}}"#, status: 409)
            default: nil
            }
        }
        await model.load()
        await model.move([.document(35)], to: 12)
        #expect(model.history.canUndo)
        await model.undo()
        #expect(model.error == "It was moved since.")
        #expect(!model.history.canUndo && !model.history.canRedo)
    }

    /// The Edit menu's actions take back only the step they name: once the server refused a
    /// step, its redo does nothing rather than redo the step under it.
    @Test @MainActor func aMenuActionWhoseStepWasDroppedDoesNothing() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let undos = Locked(0)
        let model = FilesFixture.model(recording: sent) { request, _ in
            switch request.url!.path() {
            case "/v1/library/move": FilesFixture.organized(#"{"type": "move", "moves": [{"item": {"kind": "file", "id": 35}, "from": null, "to": 12, "fromName": "ideas.md", "toName": "ideas.md"}]}"#)
            case "/v1/library/trash": FilesFixture.organized(#"{"type": "trash", "items": [{"kind": "file", "id": 34}]}"#)
            case "/v1/library/undo":
                // The first undo goes; the second is refused.
                undos.withLock { $0 += 1; return $0 } == 1
                    ? FilesFixture.organized("null")
                    : .json(#"{"error": {"type": "invalid_request", "message": "It was moved since."}}"#, status: 409)
            default: nil
            }
        }
        let manager = UndoManager()
        manager.groupsByEvent = false
        model.undoManager = manager
        await model.load()
        manager.beginUndoGrouping()
        await model.move([.document(35)], to: 12)
        manager.endUndoGrouping()
        manager.beginUndoGrouping()
        await model.trash([.document(34)])
        manager.endUndoGrouping()
        // The trash goes back; the move is refused and dropped.
        manager.undo()
        for _ in 0..<100 where !model.history.canRedo {
            try await Task.sleep(for: .milliseconds(10))
        }
        manager.undo()
        // The step leaves the stack as it is sent; the refusal comes after.
        for _ in 0..<100 where model.error == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.error == "It was moved since.")
        #expect(model.history.redoSteps.map(\.tool) == ["trash"])
        // The menu's Redo names the move, which is gone: nothing is redone.
        #expect(manager.redoActionName == LibraryModel.actionName("move"))
        manager.redo()
        try await Task.sleep(for: .milliseconds(200))
        let redos = try sent.withLock { $0 }.filter { $0.path == "/v1/library/undo" }.map { try FilesFixture.json($0.body) }.filter { $0["redo"] != nil }
        #expect(redos.isEmpty)
        #expect(model.history.redoSteps.map(\.tool) == ["trash"])
    }

    /// ⌘Z then ⇧⌘Z before the undo is answered: the redo waits for it and then goes, so
    /// neither key is lost.
    @Test @MainActor func aRedoPressedBeforeItsUndoIsAnsweredWaitsForIt() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = FilesFixture.model(recording: sent) { request, _ in
            switch request.url!.path() {
            case "/v1/library/trash":
                return FilesFixture.organized(#"{"type": "trash", "items": [{"kind": "file", "id": 34}]}"#)
            case "/v1/library/undo":
                // Slow enough that the redo is pressed while the undo is out.
                Thread.sleep(forTimeInterval: 0.2)
                return FilesFixture.organized("null")
            default:
                return nil
            }
        }
        let manager = UndoManager()
        manager.groupsByEvent = false
        model.undoManager = manager
        await model.load()
        manager.beginUndoGrouping()
        await model.trash([.document(34)])
        manager.endUndoGrouping()
        manager.undo()
        manager.redo()
        for _ in 0..<200 where sent.withLock({ $0 }).filter({ $0.path == "/v1/library/undo" }).count < 2 || !model.history.canUndo {
            try await Task.sleep(for: .milliseconds(10))
        }
        let replays = try sent.withLock { $0 }.filter { $0.path == "/v1/library/undo" }.map { try FilesFixture.json($0.body) }
        #expect(replays.map { $0["redo"] != nil } == [false, true])
        #expect(model.history.undoSteps.map(\.tool) == ["trash"])
        #expect(!model.history.canRedo)
    }

    /// A model whose trash route answers a record naming the document it was sent (ideas.md
    /// is 35, the rest 34), and whose rename and undo routes answer.
    @MainActor static func twoWindowModel(_ sent: Locked<[(path: String, method: String, body: Data)]>) -> LibraryModel {
        FilesFixture.model(recording: sent) { request, body in
            switch request.url!.path() {
            case "/v1/library/trash":
                let id = String(decoding: body, as: UTF8.self).contains("ideas.md") ? 35 : 34
                return FilesFixture.organized(#"{"type": "trash", "items": [{"kind": "file", "id": \#(id)}]}"#)
            case "/v1/library/rename":
                return FilesFixture.organized(#"{"type": "rename", "items": [{"kind": "file", "id": 36, "from": "paper.pdf", "to": "p.pdf"}]}"#)
            case "/v1/library/undo":
                return FilesFixture.organized("null")
            default:
                return nil
            }
        }
    }

    /// Steps made in two windows, each on its own undo manager: ⌘Z in the first takes back
    /// the first's step under the second's, after the second closed, and its redo goes back.
    @Test @MainActor func undoInAWindowTakesBackItsOwnStepUnderAnotherWindows() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = Self.twoWindowModel(sent)
        let first = UndoManager(), second = UndoManager()
        first.groupsByEvent = false
        second.groupsByEvent = false
        await model.load()
        model.undoManager = first
        first.beginUndoGrouping()
        await model.trash([.document(34)])
        first.endUndoGrouping()
        model.undoManager = second
        second.beginUndoGrouping()
        await model.trash([.document(35)])
        second.endUndoGrouping()

        // The second window closes, and the first is key again.
        second.removeAllActions(withTarget: model)
        model.undoManager = first
        first.undo()
        for _ in 0..<200 where !model.history.canRedo {
            try await Task.sleep(for: .milliseconds(10))
        }
        let undone = sent.withLock { $0 }.filter { $0.path == "/v1/library/undo" }.map { String(decoding: $0.body, as: UTF8.self) }
        #expect(undone.count == 1)
        #expect(undone.first?.contains("34") == true)
        #expect(model.history.undoSteps.count == 1)
        #expect(model.history.redoSteps.count == 1)

        first.redo()
        for _ in 0..<200 where model.history.undoSteps.count < 2 || sent.withLock({ $0 }).filter({ $0.path == "/v1/library/undo" }).count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.history.undoSteps.count == 2)
        #expect(sent.withLock { $0 }.filter { $0.path == "/v1/library/undo" }.count == 2)
    }

    /// The same item trashed twice records two equal steps. Once the note took back the
    /// second, its menu entry does nothing: it never takes back the first in its place.
    @Test @MainActor func aMenuEntryForAStepTakenBackDoesNotTakeAnEqualOne() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = Self.twoWindowModel(sent)
        let first = UndoManager(), second = UndoManager()
        first.groupsByEvent = false
        second.groupsByEvent = false
        await model.load()
        model.undoManager = first
        for _ in 0..<2 {
            first.beginUndoGrouping()
            await model.trash([.document(34)])
            first.endUndoGrouping()
        }
        #expect(model.history.undoSteps.count == 2)
        #expect(model.history.undoSteps[0] == model.history.undoSteps[1])

        // The note's Undo from the second window takes back the second trash directly.
        model.undoManager = second
        model.undoFromNote()
        for _ in 0..<200 where !model.history.canRedo {
            try await Task.sleep(for: .milliseconds(10))
        }
        // The first window's ⌘Z fires that step's entry, which finds it gone.
        model.undoManager = first
        first.undo()
        try await Task.sleep(for: .milliseconds(300))
        #expect(sent.withLock { $0 }.filter { $0.path == "/v1/library/undo" }.count == 1)
        #expect(model.history.undoSteps.count == 1)
    }

    /// The note's *Undo* takes back the step it reports, through another window's stack too,
    /// and the note goes at the next step recorded.
    @Test @MainActor func theNotesUndoTakesBackItsStepAndGoesAtTheNextStep() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = Self.twoWindowModel(sent)
        let first = UndoManager(), second = UndoManager()
        first.groupsByEvent = false
        second.groupsByEvent = false
        await model.load()
        model.undoManager = first
        first.beginUndoGrouping()
        await model.trash([.document(34)])
        first.endUndoGrouping()
        model.undoManager = second
        second.beginUndoGrouping()
        await model.trash([.document(35)])
        second.endUndoGrouping()
        #expect(model.note?.undoable == true)

        // The first window is key again: the note still takes back the second's step.
        model.undoManager = first
        model.undoFromNote()
        for _ in 0..<500 where model.history.undoSteps.count > 1 || !sent.withLock({ $0.contains { $0.path == "/v1/library/undo" } }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let undone = sent.withLock { $0 }.filter { $0.path == "/v1/library/undo" }.map { String(decoding: $0.body, as: UTF8.self) }
        #expect(undone.count == 1)
        #expect(undone.first?.contains("35") == true)
        #expect(first.canUndo)

        // A trash's note, then a rename: the note goes, and its Undo with it.
        first.beginUndoGrouping()
        await model.trash([.document(35)])
        first.endUndoGrouping()
        #expect(model.note?.undoable == true)
        first.beginUndoGrouping()
        let renamed = await model.rename(.document(36), to: "p.pdf")
        first.endUndoGrouping()
        #expect(renamed)
        #expect(model.note == nil)
    }

    /// A row already in the destination, and a folder into its own subtree, are left out:
    /// nothing is sent for them.
    @Test @MainActor func aMoveLeavesOutWhatCannotMove() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = FilesFixture.model(recording: sent) { request, _ in
            request.url!.path() == "/v1/library/move" ? FilesFixture.organized("null") : nil
        }
        await model.load()
        await model.move([.folder(12), .document(36), .document(35)], to: 15)
        let moves = sent.withLock { $0 }.filter { $0.path == "/v1/library/move" }
        #expect(moves.count == 1)
        #expect(try FilesFixture.json(moves[0].body) == .object(["paths": .array([.string("DL/paper.pdf"), .string("ideas.md")]), "to": .string("DL/DINO")]))
        await model.move([.document(36)], to: 12)
        #expect(sent.withLock { $0 }.filter { $0.path == "/v1/library/move" }.count == 1)
    }

    /// ⌘C keeps rows; ⌘V copies them into the open folder, selects the copies and keeps the
    /// clipboard; ⌥⌘V moves them and empties it.
    @Test @MainActor func copyPasteAndMoveHere() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = FilesFixture.model(recording: sent) { request, _ in
            switch request.url!.path() {
            case "/v1/library/copy": FilesFixture.organized(#"{"type": "appear", "items": [{"kind": "file", "id": 60}, {"kind": "file", "id": 61}]}"#)
            case "/v1/library/move": FilesFixture.organized("null")
            default: nil
            }
        }
        await model.load()
        model.copyToClipboard([.document(35), .document(37)])
        #expect(model.note?.undoable == false)
        let copies = await model.paste(into: 16)
        #expect(copies == [.document(60), .document(61)])
        #expect(model.made?.items == copies)
        #expect(model.clipboard.count == 2)
        let copy = try #require(sent.withLock { $0 }.first { $0.path == "/v1/library/copy" })
        #expect(try FilesFixture.json(copy.body) == .object(["paths": .array([.string("ideas.md"), .string("DL/scan.png")]), "to": .string("Reading")]))

        await model.moveHere(into: nil)
        #expect(model.clipboard.isEmpty)
        let move = try #require(sent.withLock { $0 }.first { $0.path == "/v1/library/move" })
        // ideas.md is already at the top: only the other row moves.
        #expect(try FilesFixture.json(move.body) == .object(["paths": .array([.string("DL/scan.png")]), "to": .string("/")]))
    }

    /// ⌘D copies each row into its own folder: rows of two folders, two copies.
    @Test @MainActor func duplicateCopiesEachRowIntoItsOwnFolder() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = FilesFixture.model(recording: sent) { request, _ in
            request.url!.path() == "/v1/library/copy" ? FilesFixture.organized(#"{"type": "appear", "items": [{"kind": "file", "id": 70}]}"#) : nil
        }
        await model.load()
        await model.duplicate([.document(36), .document(35), .document(37)])
        let copies = try sent.withLock { $0 }.filter { $0.path == "/v1/library/copy" }.map { try FilesFixture.json($0.body) }
        #expect(copies == [
            .object(["paths": .array([.string("DL/paper.pdf"), .string("DL/scan.png")]), "to": .string("DL")]),
            .object(["paths": .array([.string("ideas.md")]), "to": .string("/")]),
        ])
        #expect(model.history.undoSteps.count == 2)
    }

    /// New Folder makes the folder at once through the control plane, which answers no
    /// record: the app writes one, and an undo sends the folder to the Trash by its id.
    @Test @MainActor func aNewFolderIsUndoneByTheRecordTheAppWrote() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = FilesFixture.model(recording: sent) { request, _ in
            switch request.url!.path() {
            case "/api/library/folders": .json(#"{"id": 80, "name": "New folder (2)", "parent_id": 12}"#, status: 201)
            case "/v1/library/undo": FilesFixture.organized("null")
            default: nil
            }
        }
        await model.load()
        let made = await model.newFolder(in: 12)
        #expect(made == .folder(80))
        #expect(model.made?.renaming == .folder(80))
        let create = try #require(sent.withLock { $0 }.first { $0.path == "/api/library/folders" })
        #expect(create.method == "POST")
        #expect(try FilesFixture.json(create.body)["parent_id"] == .int(12))
        await model.undo()
        let undo = try #require(sent.withLock { $0 }.first { $0.path == "/v1/library/undo" })
        #expect(try FilesFixture.json(undo.body) == .object(["step": FileHistory.appeared([.folder(80)])]))
    }

    /// Delete Immediately takes each item by its kind and id; Empty Trash is one call.
    @Test @MainActor func theTwoDeletes() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = FilesFixture.model(recording: sent) { request, _ in
            request.httpMethod == "DELETE" ? StubURLProtocol.Answer(status: 204) : nil
        }
        await model.load()
        await model.deleteForGood(model.trash)
        await model.emptyTrash()
        let deletes = sent.withLock { $0 }.filter { $0.method == "DELETE" }.map(\.path)
        #expect(deletes == ["/api/library/documents/9", "/api/library/folders/9", "/api/library/trash"])
        #expect(model.history.undoSteps.isEmpty)
    }
}

@Suite(.serialized) struct UploadQueueTests {
    private static func limits() throws -> Me.Limits {
        try JSONDecoder().decode(Me.Limits.self, from: Data(FilesFixture.limits.utf8))
    }

    private static func file(_ name: String, bytes: Int) throws -> PickedFile {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(name)")
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return PickedFile(url: url, name: name, mediaType: "application/octet-stream")
    }

    /// What intake makes of a file decides its cap: markdown's, a parse's while converting
    /// on arrival, any file's otherwise, by type or by extension.
    @Test func theCapFollowsWhatTheFileBecomes() throws {
        let off = UploadPolicy(limits: try Self.limits(), autoConvert: false)
        let on = UploadPolicy(limits: try Self.limits(), autoConvert: true)
        #expect(off.outcome(name: "notes.MD", mediaType: "application/octet-stream") == .markdown)
        #expect(off.outcome(name: "paper.pdf", mediaType: "application/pdf") == .file)
        #expect(on.outcome(name: "paper.pdf", mediaType: "application/pdf") == .parse)
        #expect(on.outcome(name: "scan.png", mediaType: "application/octet-stream") == .parse)
        #expect(on.outcome(name: "clip.mov", mediaType: "video/quicktime") == .file)
        #expect(on.cap(for: .parse) == 100 && on.cap(for: .markdown) == 50 && on.cap(for: .file) == 200)
    }

    /// A 429 is back-pressure: the file waits and goes again, and the one after it waits
    /// its turn. A single upload is opened once it lands.
    @Test @MainActor func aRefusedUploadWaitsAndGoesAgain() async throws {
        let attempts = Locked(0)
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = FilesFixture.model(recording: sent) { request, body in
            guard request.url!.path() == "/api/library/documents" else { return nil }
            let attempt = attempts.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                return .json(#"{"error": {"type": "rate_limit", "message": "Too many jobs."}}"#, status: 429)
            }
            // The body reaches the stub when the system hands it over as a stream.
            if !body.isEmpty {
                #expect(String(decoding: body, as: UTF8.self).contains("name=\"folder_id\"\r\n\r\n12\r\n"))
            }
            return .json(#"{"id": 90, "name": "data.bin"}"#, status: 201)
        }
        model.uploadWait = .milliseconds(1)
        let policy = UploadPolicy(limits: try Self.limits(), autoConvert: false)
        let picked = try Self.file("data.bin", bytes: 20)
        model.enqueue([picked], into: 12, policy: policy)
        #expect(model.uploads.count == 1)
        await model.uploadsFinished()
        #expect(attempts.withLock { $0 } == 2)
        #expect(model.uploads.isEmpty)
        #expect(model.error == nil)
        #expect(model.autoOpen == 90)
        // The copy the upload sent from is gone.
        #expect(!FileManager.default.fileExists(atPath: picked.url.path(percentEncoded: false)))
    }

    /// A file over its cap is not sent; the banner says so. A batch opens nothing by itself.
    @Test @MainActor func aFileOverItsCapIsNotSent() async throws {
        let sent = Locked<[(path: String, method: String, body: Data)]>([])
        let model = FilesFixture.model(recording: sent) { request, _ in
            request.url!.path() == "/api/library/documents" ? .json(#"{"id": 91, "name": "a.md"}"#, status: 201) : nil
        }
        let policy = UploadPolicy(limits: try Self.limits(), autoConvert: false)
        model.enqueue([try Self.file("big.md", bytes: 60), try Self.file("a.md", bytes: 10)], into: nil, policy: policy)
        #expect(model.error?.contains("big.md") == true)
        await model.uploadsFinished()
        #expect(sent.withLock { $0 }.filter { $0.path == "/api/library/documents" }.count == 1)
        #expect(model.autoOpen == nil)
    }

    /// A refusal that is not back-pressure drops the file with the server's words.
    @Test @MainActor func storageFullDropsTheFile() async throws {
        let model = FilesFixture.model { request, _ in
            request.url!.path() == "/api/library/documents" ? .json(#"{"error": {"type": "storage_full", "message": "Full."}}"#, status: 409) : nil
        }
        model.enqueue([try Self.file("a.bin", bytes: 5)], into: nil, policy: UploadPolicy(limits: try Self.limits(), autoConvert: false))
        await model.uploadsFinished()
        #expect(model.uploads.isEmpty)
        #expect(model.error == String(localized: "error.storage_full", table: "Core"))
    }
}

@Suite struct FilesAddressTests {
    @Test func addressesNameAFolderOrADocument() throws {
        #expect(FilesAddress(try #require(URL(string: "https://app.example.invalid/files?folder=12"))) == .folder(12))
        #expect(FilesAddress(try #require(URL(string: "emapaper://files?document=34"))) == .document(34))
        #expect(FilesAddress(try #require(URL(string: "emapaper-doc://reader/files?document=34&block=a"))) == .document(34))
        #expect(FilesAddress(try #require(URL(string: "emapaper://files"))) == .folder(nil))
        #expect(FilesAddress(try #require(URL(string: "emapaper://oauth/callback?code=x"))) == nil)
        #expect(FilesAddress(try #require(URL(string: "https://app.example.invalid/pricing"))) == nil)
    }

    /// Esc climbs a step when the stack came down from the folder above, and the folder
    /// left is selected there; a folder shown from an address has its folders above it.
    @Test @MainActor func enclosingFolderAndShow() async throws {
        let model = FilesFixture.model()
        await model.load()
        let navigation = FilesNavigation()
        navigation.show(folder: 15, in: model)
        #expect(navigation.path == [.folder(12), .folder(15)])
        navigation.up(from: 15, in: model)
        #expect(navigation.path == [.folder(12)])
        #expect(navigation.pendingSelection == .init(folder: 12, item: .folder(15)))
        navigation.up(from: 12, in: model)
        #expect(navigation.path.isEmpty)
        navigation.back()
        #expect(!navigation.canGoForward)
        navigation.open(.folder(16))
        navigation.back()
        #expect(navigation.canGoForward)
        navigation.forward()
        #expect(navigation.path == [.folder(16)])
        // On an iPad the sidebar is the root: the folder above is shown there.
        navigation.isCompact = false
        navigation.show(folder: 15, in: model)
        navigation.up(from: 15, in: model)
        #expect(navigation.sidebar == .folder(12) && navigation.path.isEmpty)
    }
}
