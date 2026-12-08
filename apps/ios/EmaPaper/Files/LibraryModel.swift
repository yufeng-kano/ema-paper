import Foundation
import Observation

/// A file the reader picked, copied to the temporary directory. Whoever takes it deletes it.
struct PickedFile: Sendable {
    let url: URL
    let name: String
    let mediaType: String
}

/// The Files library and its operations (docs/ios.md § Screens, *Files*). Every action
/// goes to the server, and the list is what the server answered.
@MainActor
@Observable
final class LibraryModel {
    private static let cacheName = "library.json"
    private static let trashCacheName = "trash.json"

    /// An organizing answer's undo record, offered once.
    struct UndoOffer: Identifiable {
        let id = UUID()
        /// The operation done: `new_folder`, `move`, `rename`, `copy`, `trash` or `put_back`.
        let tool: String
        let step: JSONValue

        /// What was done, in the reader's language. The server's own sentence is written
        /// for an agent, in English and with row ids.
        var title: LocalizedStringResource {
            switch tool {
            case "new_folder": "files.done.new_folder"
            case "move": "files.done.move"
            case "rename": "files.done.rename"
            case "copy": "files.done.copy"
            case "trash": "files.done.trash"
            case "put_back": "files.done.put_back"
            default: "files.done"
            }
        }
    }

    private let api: APIClient
    private let caches: AccountCaches

    private(set) var library: Library?
    private(set) var trash: [Trash.Item] = []
    private(set) var uploading = 0
    /// The account the cache on disk is written for, once `GET /api/me` answered.
    var userID: Int?
    var undoOffer: UndoOffer?
    var error: String?

    init(api: APIClient, caches: AccountCaches, cachedUserID: Int?) {
        self.api = api
        self.caches = caches
        userID = cachedUserID
        // The last answer of this account, shown while the fresh one loads.
        if let cachedUserID, let data = caches.read(Self.cacheName, userID: cachedUserID) {
            library = try? JSONDecoder().decode(Library.self, from: data)
        }
        if let cachedUserID, let data = caches.read(Self.trashCacheName, userID: cachedUserID),
           let answer = try? APIClient.decoder.decode(Trash.self, from: data) {
            trash = answer.trash.sorted { $0.trashedAt > $1.trashedAt }
        }
    }

    var isParsing: Bool {
        library?.documents.contains(where: \.isParsing) ?? false
    }

    func folder(_ id: Int?) -> Library.Folder? {
        library?.folders.first { $0.id == id }
    }

    func folders(in parent: Int?) -> [Library.Folder] {
        (library?.folders ?? []).filter { $0.parentID == parent }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func documents(in folder: Int?) -> [Library.Document] {
        (library?.documents ?? []).filter { $0.folderID == folder }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func load() async {
        do {
            let (data, _) = try await api.data(for: api.request("GET", "/v1/library"))
            library = try APIClient.decoder.decode(Library.self, from: data)
            if let userID, let library {
                caches.write((try? JSONEncoder().encode(library)) ?? Data(), Self.cacheName, userID: userID)
            }
        } catch is SignedOutError {
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    func loadTrash() async {
        do {
            let (data, _) = try await api.data(for: api.request("GET", "/v1/library/trash"))
            let answer = try APIClient.decoder.decode(Trash.self, from: data)
            // Newest first, as the web's Trash lists it.
            trash = answer.trash.sorted { $0.trashedAt > $1.trashedAt }
            if let userID {
                caches.write(data, Self.trashCacheName, userID: userID)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// One organizing route: `new_folder`, `move`, `rename`, `copy`, `trash` or `put_back`,
    /// with the tool's input as the body. The answer's undo record becomes the offer.
    func organize(_ tool: String, _ body: [String: JSONValue]) async {
        do {
            let answer: Organized = try await api.send("POST", "/v1/library/\(tool)", json: body)
            undoOffer = answer.undo.flatMap { $0.isNull ? nil : UndoOffer(tool: tool, step: $0) }
            if answer.failed > 0 {
                // A batch does what it can; the sentences say what was refused.
                error = answer.result
            }
        } catch {
            self.error = error.localizedDescription
        }
        await load()
        if tool == "trash" || tool == "put_back" {
            await loadTrash()
        }
    }

    /// Takes a step back: the record goes to `POST /v1/library/undo` as it came.
    func undo(_ step: JSONValue) async {
        if undoOffer?.step == step {
            undoOffer = nil
        }
        do {
            let _: Organized = try await api.send("POST", "/v1/library/undo", json: ["step": step])
        } catch {
            self.error = error.localizedDescription
        }
        await load()
        await loadTrash()
    }

    /// Files `picked` into the folder at `folderPath` to be parsed (docs/ios.md § Screens,
    /// *Upload*). The size cap and the accepted types are the server's.
    func upload(_ picked: PickedFile, folderPath: String, limits: Me.Limits) async {
        defer { try? FileManager.default.removeItem(at: picked.url) }
        let parsed = Set(limits.acceptedMediaTypes).subtracting(limits.markdownMediaTypes)
        guard parsed.contains(picked.mediaType) else {
            error = String(localized: "upload.unsupported")
            return
        }
        let size = (try? picked.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= limits.uploadMaxBytes else {
            error = String(localized: "upload.too_large \(Int64(limits.uploadMaxBytes).formatted(.byteCount(style: .file)))")
            return
        }
        uploading += 1
        defer { uploading -= 1 }
        do {
            let (body, contentType) = try await Multipart.body(
                fields: [("folder", folderPath.isEmpty ? "/" : folderPath)],
                file: picked.url, filename: picked.name, mediaType: picked.mediaType
            )
            defer { try? FileManager.default.removeItem(at: body) }
            var request = api.request("POST", "/v1/parse")
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            _ = try await api.upload(request, fromFile: body)
        } catch {
            self.error = error.localizedDescription
        }
        await load()
    }
}
