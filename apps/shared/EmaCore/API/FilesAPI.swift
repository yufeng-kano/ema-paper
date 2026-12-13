import Foundation

// The Files screen's routes and payloads beyond the data plane's (docs/ios.md § The API
// client, *What each screen calls*). The control plane's library routes take the app's
// bearer as they take the web's cookie (docs/api.md § The app's bearer).

/// `GET /api/library`: every folder and document, and the Trash, from one snapshot
/// (docs/api.md § The library). Its rows carry ids and names, not paths: `library()` and
/// `trashItems()` give them the paths the data plane's organizing routes name them by.
struct ControlLibrary: Decodable, Sendable {
    struct Folder: Decodable, Sendable {
        let id: Int
        let parentID: Int?
        let name: String
        let createdAt: Date?

        enum CodingKeys: String, CodingKey {
            case id, name
            case parentID = "parent_id"
            case createdAt = "created_at"
        }
    }

    struct Document: Decodable, Sendable {
        let id: Int
        let folderID: Int?
        let name: String
        let kind: String
        let status: String?
        let mediaType: String?
        let pageCount: Int?
        let pagesDone: Int?
        let sizeBytes: Int?
        let storageBytes: Int?
        let createdAt: Date?
        let original: Bool?
        let failedPages: Int?
        let checking: Bool?
        let reconvert: Library.Reconvert?
        let model: String?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case id, name, kind, status, original, checking, reconvert, model, error
            case folderID = "folder_id"
            case mediaType = "media_type"
            case pageCount = "page_count"
            case pagesDone = "pages_done"
            case sizeBytes = "size_bytes"
            case storageBytes = "storage_bytes"
            case createdAt = "created_at"
            case failedPages = "failed_pages"
        }
    }

    /// An item of the Trash: a row's payload, when it went there, and the folder names from
    /// the top down to where Put Back returns it.
    struct Trashed: Decodable, Sendable {
        let id: Int
        let name: String
        /// A document's kind; nil for a folder.
        let kind: String?
        let trashedAt: Date
        let origin: [String]
        /// A folder's count of the documents inside it.
        let items: Int?
        let storageBytes: Int?

        enum CodingKeys: String, CodingKey {
            case id, name, kind, origin, items
            case trashedAt = "trashed_at"
            case storageBytes = "storage_bytes"
        }
    }

    struct TrashBin: Decodable, Sendable {
        let folders: [Trashed]
        let documents: [Trashed]
    }

    let folders: [Folder]
    let documents: [Document]
    let trash: TrashBin

    /// The live library with each row's path: the folder names from the top down and the
    /// name, joined with `/`, as `GET /v1/library` writes it.
    func library() -> Library {
        let byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func path(of id: Int?) -> String {
            var names: [String] = []
            var seen: Set<Int> = []
            var current = id
            // The guard stops a cycle that should be impossible from hanging the app.
            while let id = current, !seen.contains(id), let folder = byID[id] {
                seen.insert(id)
                names.insert(folder.name, at: 0)
                current = folder.parentID
            }
            return names.joined(separator: "/")
        }
        func joined(_ parent: String, _ name: String) -> String {
            parent.isEmpty ? name : "\(parent)/\(name)"
        }
        return Library(
            folders: folders.map { Library.Folder(id: $0.id, parentID: $0.parentID, name: $0.name, path: path(of: $0.id), createdAt: $0.createdAt) },
            documents: documents.map { row in
                Library.Document(
                    id: row.id, folderID: row.folderID, name: row.name, path: joined(path(of: row.folderID), row.name),
                    kind: row.kind, status: row.status, mediaType: row.mediaType, pageCount: row.pageCount,
                    pagesDone: row.pagesDone, sizeBytes: row.sizeBytes, createdAt: row.createdAt, original: row.original,
                    failedPages: row.failedPages, checking: row.checking, reconvert: row.reconvert, model: row.model,
                    error: row.error, storageBytes: row.storageBytes
                )
            }
        )
    }

    /// The Trash as the data plane's `GET /v1/library/trash` lists it: `path` is the origin
    /// and the name, what `put_back` takes. Newest first.
    func trashItems() -> [Trash.Item] {
        let folderItems = trash.folders.map {
            Trash.Item(id: $0.id, kind: "folder", name: $0.name, path: ($0.origin + [$0.name]).joined(separator: "/"), trashedAt: $0.trashedAt, items: $0.items)
        }
        let documentItems = trash.documents.map {
            Trash.Item(id: $0.id, kind: $0.kind ?? "file", name: $0.name, path: ($0.origin + [$0.name]).joined(separator: "/"), trashedAt: $0.trashedAt, storageBytes: $0.storageBytes)
        }
        return (folderItems + documentItems).sorted { $0.trashedAt > $1.trashedAt }
    }
}

/// `POST /api/library/folders` and `POST /api/library/documents/new`: the new row, of which
/// the app needs the id and the name the server gave it (` (2)` where it was taken).
struct CreatedItem: Decodable, Sendable {
    let id: Int
    let name: String
}

/// `GET /api/library/documents/{id}/pages`: what a retry would send.
struct DocumentPages: Decodable, Sendable {
    struct Page: Decodable, Sendable, Identifiable, Equatable {
        let page: Int
        /// `succeeded`, `failed` or `pending`.
        let status: String
        let reason: String?
        let model: String?
        var id: Int { page }
    }

    let pages: [Page]

    /// The pages a retry sends: every page that has not succeeded.
    var missing: [Page] { pages.filter { $0.status != "succeeded" } }
}

/// `GET /api/agents/parse/models`: the models the parse agent may run.
struct ParseModels: Decodable, Sendable {
    struct Model: Decodable, Sendable, Identifiable, Hashable {
        let id: String
        let name: String?
    }

    let data: [Model]
}

/// The parse agent's settings in `GET /api/agents`: its own model and its fallback, which
/// the retry and re-convert sheets start on.
struct ParseAgentSettings: Decodable, Sendable {
    struct Agent: Decodable, Sendable {
        struct Settings: Decodable, Sendable {
            let model: String?
            let fallbackModel: String?

            enum CodingKeys: String, CodingKey {
                case model
                case fallbackModel = "fallback_model"
            }
        }

        let name: String
        let settings: Settings
    }

    let agents: [Agent]

    var parse: Agent.Settings? { agents.first { $0.name == "parse" }?.settings }
}

/// The Files routes on the control plane (docs/api.md § The library).
extension APIClient {
    func controlLibrary() async throws -> (ControlLibrary, Data) {
        let (data, _) = try await data(for: request("GET", "/api/library"))
        return (try Self.decoder.decode(ControlLibrary.self, from: data), data)
    }

    /// A folder named `name` in `parentID` (nil the top), ` (2)` where the name is taken.
    func createFolder(name: String, parentID: Int?) async throws -> CreatedItem {
        try await send("POST", "/api/library/folders", json: ["name": JSONValue.string(name), "parent_id": parentID.map { .int(Int64($0)) } ?? .null])
    }

    /// An empty markdown document, `.md` added and ` (2)` where the name is taken.
    func createDocument(name: String, folderID: Int?) async throws -> CreatedItem {
        try await send("POST", "/api/library/documents/new", json: ["name": JSONValue.string(name), "folder_id": folderID.map { .int(Int64($0)) } ?? .null])
    }

    /// *Delete Immediately*: a live item or one in the Trash, for good.
    func deleteForGood(folder: Bool, id: Int) async throws {
        try await data(for: request("DELETE", folder ? "/api/library/folders/\(id)" : "/api/library/documents/\(id)"))
    }

    func emptyTrash() async throws {
        try await data(for: request("DELETE", "/api/library/trash"))
    }

    /// Retries a failed parse's pages, or a failed re-convert's, on `model` (nil for the
    /// server's choice).
    func retry(documentID: Int, model: String?) async throws {
        let _: JSONValue = try await send("POST", "/api/library/documents/\(documentID)/retry", json: model.map { ["model": JSONValue.string($0)] } ?? [:])
    }

    func reconvert(documentID: Int, model: String?) async throws {
        let _: JSONValue = try await send("POST", "/api/library/documents/\(documentID)/reconvert", json: model.map { ["model": JSONValue.string($0)] } ?? [:])
    }

    func dismissReconvert(documentID: Int) async throws {
        try await data(for: request("DELETE", "/api/library/documents/\(documentID)/reconvert"))
    }

    /// Converts a kept PDF or image into a document, opening on the reader's default view.
    func convert(documentID: Int) async throws {
        let _: JSONValue = try await send("POST", "/api/library/documents/\(documentID)/convert", json: [String: JSONValue]())
    }

    func pages(documentID: Int) async throws -> DocumentPages {
        try await get("/api/library/documents/\(documentID)/pages")
    }

    /// One page of the original as PNG, the retry sheet's picture of it.
    func pageImage(documentID: Int, page: Int) async throws -> Data {
        try await data(for: request("GET", "/api/library/documents/\(documentID)/pages/\(page)/image")).0
    }

    func parseModels() async throws -> ParseModels {
        try await get("/api/agents/parse/models")
    }

    func parseAgentSettings() async throws -> ParseAgentSettings.Agent.Settings? {
        let registry: ParseAgentSettings = try await get("/api/agents")
        return registry.parse
    }

    /// The web upload (`POST /api/library/documents`): multipart `file` and `folder_id`,
    /// from a body on disk. The server decides what the file becomes.
    func uploadToLibrary(_ file: URL, name: String, mediaType: String, folderID: Int?) async throws -> CreatedItem {
        let (body, contentType) = try await Multipart.body(
            fields: folderID.map { [("folder_id", String($0))] } ?? [],
            file: file, filename: name, mediaType: mediaType
        )
        defer { try? FileManager.default.removeItem(at: body) }
        var request = request("POST", "/api/library/documents")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        let (data, _) = try await upload(request, fromFile: body)
        return try Self.decoder.decode(CreatedItem.self, from: data)
    }

    /// Where a row's bytes are downloaded from as an attachment: a kept file's own, a
    /// parse's original, a markdown document's text. Nil for a parse with no original.
    nonisolated static func downloadRoute(for document: Library.Document) -> (path: String, query: [URLQueryItem])? {
        let attachment = [URLQueryItem(name: "download", value: "1")]
        switch document.kind {
        case "file": return ("/api/library/documents/\(document.id)/file", attachment)
        case "markdown": return ("/v1/library/documents/\(document.id)/doc.md", [])
        default: return document.original == false ? nil : ("/api/library/documents/\(document.id)/original", attachment)
        }
    }

    /// The row's bytes in a folder of their own in the temporary directory, under the row's
    /// name, for the save panel or a drag out to Finder. The caller deletes the folder.
    func downloadNamed(_ document: Library.Document) async throws -> URL {
        guard let route = Self.downloadRoute(for: document) else {
            throw APIError(status: 404, type: "not_found", message: "")
        }
        let (chunks, response) = try await chunks(for: request("GET", route.path, query: route.query))
        guard (200..<300).contains(response.statusCode) else {
            var body = Data()
            for try await chunk in chunks {
                body.append(chunk)
            }
            throw APIError(status: response.statusCode, body: body)
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: Self.fileName(for: document.name))
        FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)
        do {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            for try await chunk in chunks {
                try handle.write(contentsOf: chunk)
            }
            // A cancelled read ends the stream without an error.
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return file
    }

    /// A row's name made safe for a file system: no slash or colon, no leading dot.
    nonisolated static func fileName(for name: String) -> String {
        let safe = name.replacing("/", with: "-").replacing(":", with: "-")
        return safe.isEmpty || safe.hasPrefix(".") ? "_" + safe : safe
    }
}
