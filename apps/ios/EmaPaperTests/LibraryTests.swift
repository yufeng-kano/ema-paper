import Foundation
import Testing
@testable import EmaPaper

@Suite struct LibraryPayloadTests {
    /// `GET /v1/library` as the API writes it (docs/api.md § The library on the data plane).
    private static let payload = Data("""
        {
          "folders": [
            {"id": 12, "parent_id": null, "name": "DL", "path": "DL"},
            {"id": 15, "parent_id": 12, "name": "DINO", "path": "DL/DINO"}
          ],
          "documents": [
            {"id": 34, "folder_id": 15, "name": "iBOT.pdf", "path": "DL/DINO/iBOT.pdf", "kind": "pdf",
             "status": "succeeded", "media_type": null, "page_count": 21, "size_bytes": 4194304,
             "created_at": "2026-12-01T08:00:00.123456Z", "finished_at": "2026-12-01T08:02:10.5Z"},
            {"id": 35, "folder_id": null, "name": "scan.png", "path": "scan.png", "kind": "image",
             "status": "running", "media_type": null, "page_count": null, "size_bytes": 1024,
             "created_at": "2026-12-06T08:00:00Z", "finished_at": null},
            {"id": 36, "folder_id": null, "name": "ideas.md", "path": "ideas.md", "kind": "markdown",
             "status": null, "media_type": null, "page_count": null, "size_bytes": null,
             "created_at": "2026-12-06T08:00:00Z", "finished_at": null},
            {"id": 40, "folder_id": 12, "name": "data.csv", "path": "DL/data.csv", "kind": "file",
             "status": null, "media_type": "text/csv", "page_count": null, "size_bytes": 12288,
             "created_at": "2026-12-06T08:00:00Z", "finished_at": null}
          ]
        }
        """.utf8)

    @Test func decodesFoldersAndEveryKindOfDocument() throws {
        let library = try APIClient.decoder.decode(Library.self, from: Self.payload)
        #expect(library.folders.map(\.path) == ["DL", "DL/DINO"])
        #expect(library.folders[1].parentID == 12)
        let pdf = library.documents[0]
        #expect(pdf.folderID == 15)
        #expect(pdf.pageCount == 21)
        #expect(pdf.hasText && !pdf.isParsing)
        let image = library.documents[1]
        #expect(image.isParsing && !image.hasText)
        #expect(library.documents[2].hasText)
        let file = library.documents[3]
        #expect(file.mediaType == "text/csv")
        #expect(!file.hasText && !file.isParsing)
    }

    /// A running parse's progress, once it has counted its pages; every page done is its
    /// format check. A row cached before `pages_done` was listed still decodes.
    @Test func aRunningParseReportsItsProgress() throws {
        func row(_ fields: String) throws -> Library.Document {
            try APIClient.decoder.decode(Library.Document.self, from: Data(#"{"id": 1, "folder_id": null, "name": "a.pdf", "path": "a.pdf", "kind": "pdf", \#(fields)}"#.utf8))
        }
        let running = try row(#""status": "running", "page_count": 21, "pages_done": 8"#)
        #expect(running.progress?.done == 8 && running.progress?.total == 21)
        let checking = try row(#""status": "running", "page_count": 21, "pages_done": 21"#)
        #expect(checking.progress?.done == 21)
        #expect(try row(#""status": "running", "page_count": null, "pages_done": 0"#).progress == nil)
        #expect(try row(#""status": "queued", "page_count": 21, "pages_done": 0"#).progress == nil)
        #expect(try row(#""status": "succeeded", "page_count": 21, "pages_done": 21"#).progress == nil)
        let cached = try row(#""status": "running", "page_count": 21"#)
        #expect(cached.pagesDone == nil && cached.progress?.done == 0)
    }

    @Test func theCachedCopyReadsBackTheSame() throws {
        let library = try APIClient.decoder.decode(Library.self, from: Self.payload)
        let cached = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(library))
        #expect(cached == library)
    }

    @Test func theSidebarTreeNestsFoldersUnderTheirParents() throws {
        let library = try APIClient.decoder.decode(Library.self, from: Self.payload)
        let tree = FolderNode.tree(library.folders, parent: nil)
        #expect(tree.map(\.folder.name) == ["DL"])
        #expect(tree[0].children?.map(\.folder.name) == ["DINO"])
        #expect(tree[0].children?[0].children == nil)
    }

    @Test @MainActor func theModelListsAFoldersRowsAndKnowsWhenToPoll() async throws {
        let (session, config) = StubURLProtocol.session { request, _ in
            #expect(request.url?.path() == "/v1/library")
            return StubURLProtocol.Answer(body: Self.payload)
        }
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        let caches = AccountCaches(
            cachesRoot: .temporaryDirectory.appending(path: UUID().uuidString),
            originalsRoot: .temporaryDirectory.appending(path: UUID().uuidString)
        )
        let model = LibraryModel(api: APIClient(config: config, session: session, tokens: tokens), caches: caches, cachedUserID: 7)
        #expect(model.library == nil)
        await model.load()
        #expect(model.error == nil)
        #expect(model.folders(in: nil).map(\.name) == ["DL"])
        #expect(model.documents(in: nil).map(\.name) == ["ideas.md", "scan.png"])
        #expect(model.documents(in: 12).map(\.name) == ["data.csv"])
        #expect(model.isParsing)
        // The answer is on disk for that account, and for no other.
        #expect(LibraryModel(api: APIClient(config: config, session: session, tokens: tokens), caches: caches, cachedUserID: 7).library == model.library)
        #expect(LibraryModel(api: APIClient(config: config, session: session, tokens: tokens), caches: caches, cachedUserID: 8).library == nil)
        caches.deleteAll()
        #expect(LibraryModel(api: APIClient(config: config, session: session, tokens: tokens), caches: caches, cachedUserID: 7).library == nil)
    }
}

@Suite struct UndoRecordTests {
    /// A `move` answer (docs/chat.md § Library conversations, *The library tools*): the
    /// record's keys are the server's, `fromName` and `toName` among snake_case ones.
    private static let answer = """
        {"result": "Moved DL/iBOT.pdf (document 34) to DL/DINO/iBOT (2).pdf.", "done": 1, "failed": 0,
         "undo": {"type": "move", "moves": [{"item": {"kind": "file", "id": 34}, "from": 12, "to": 15,
                  "fromName": "iBOT.pdf", "toName": "iBOT (2).pdf"}, {"item": {"kind": "folder", "id": 9},
                  "from": null, "to": 15, "fromName": "old", "toName": "old"}]}}
        """

    @Test @MainActor func theRecordGoesBackToUndoUnchanged() async throws {
        let sent = Locked<[(String, Data)]>([])
        let (session, config) = StubURLProtocol.session { request, body in
            sent.withLock { $0.append((request.url!.path(), body)) }
            switch request.url!.path() {
            case "/v1/library/move": return .json(Self.answer)
            case "/v1/library/undo": return .json(#"{"result": "Moved it back.", "done": 1, "failed": 0, "undo": null}"#)
            default: return .json(#"{"folders": [], "documents": [], "trash": []}"#)
            }
        }
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        let model = LibraryModel(api: APIClient(config: config, session: session, tokens: tokens), caches: AccountCaches(), cachedUserID: nil)

        await model.organize("move", ["paths": .array([.string("DL/iBOT.pdf")]), "to": .string("DL/DINO")])
        let offer = try #require(model.undoOffer)
        #expect(offer.tool == "move")
        await model.undo(offer.step)
        #expect(model.undoOffer == nil)
        #expect(model.error == nil)

        let requests = sent.withLock { $0 }
        let move = try JSONDecoder().decode(JSONValue.self, from: #require(requests.first { $0.0 == "/v1/library/move" }).1)
        #expect(move == .object(["paths": .array([.string("DL/iBOT.pdf")]), "to": .string("DL/DINO")]))
        // What the server gets back is the record it sent, key for key.
        let undo = try JSONDecoder().decode(JSONValue.self, from: #require(requests.first { $0.0 == "/v1/library/undo" }).1)
        let original = try JSONDecoder().decode(JSONValue.self, from: Data(Self.answer.utf8))
        #expect(undo == .object(["step": original["undo"]!]))
        #expect(undo["step"]?["moves"]?.array?[0]["fromName"] == .string("iBOT.pdf"))
        #expect(undo["step"]?["moves"]?.array?[1]["from"] == .null)
    }

    @Test @MainActor func anAnswerThatChangedNothingOffersNoUndo() async {
        let (session, config) = StubURLProtocol.session { request, _ in
            request.url!.path() == "/v1/library/new_folder"
                ? .json(#"{"result": "DL is already there.", "done": 0, "failed": 0, "undo": null}"#)
                : .json(#"{"folders": [], "documents": []}"#)
        }
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        let model = LibraryModel(api: APIClient(config: config, session: session, tokens: tokens), caches: AccountCaches(), cachedUserID: nil)
        await model.organize("new_folder", ["path": .string("DL")])
        #expect(model.undoOffer == nil)
        #expect(model.error == nil)
    }
}
