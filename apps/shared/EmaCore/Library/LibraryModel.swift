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
    /// `GET /api/library` as it came; the data plane's answers under the older names.
    private static let cacheName = "files.json"
    private static let dataPlaneCacheName = "library.json"
    private static let trashCacheName = "trash.json"

    /// What the status note at the list's foot says, in the app's own words.
    struct Note: Identifiable, Equatable {
        let id = UUID()
        let text: String
        /// It offers Undo, and stays 8 s rather than 2.
        let undoable: Bool
        /// The step its Undo takes back.
        var step: FileHistory.Step?
    }

    /// Rows an operation made, which the list selects; `renaming` opens its name for editing.
    struct Made: Equatable {
        let id = UUID()
        let items: [LibraryItem]
        var renaming: LibraryItem? = nil
    }

    private let api: APIClient
    private let caches: AccountCaches

    private(set) var library: Library?
    private(set) var trash: [Trash.Item] = []
    /// The files on their way up, in the order they go.
    private(set) var uploads: [PendingUpload] = []
    var uploading: Int { uploads.count }
    /// The account the cache on disk is written for, once `GET /api/me` answered.
    var userID: Int?
    var note: Note?
    var error: String?
    private(set) var history = FileHistory()
    /// The app's own clipboard of rows: the system's has no way to hold one.
    private(set) var clipboard: [LibraryItem] = []
    /// What the last operation made, for the list to select.
    var made: Made?
    /// A single upload, opened by the list once it can open.
    var autoOpen: Int?
    /// The window's undo manager: the library's steps are registered there, so the Edit
    /// menu, ⌘Z and shake reach them.
    @ObservationIgnored weak var undoManager: UndoManager?
    /// How long an upload refused for the moment waits before it goes again; it doubles
    /// up to `maxUploadWait`.
    var uploadWait: Duration = .seconds(2)
    var maxUploadWait: Duration = .seconds(30)
    /// The control plane answered the app's token 401, 403 or 404: an older server, read
    /// on the data plane until the reader signs out.
    private(set) var dataPlaneOnly = false
    @ObservationIgnored private var uploadTask: Task<Void, Never>?

    init(api: APIClient, caches: AccountCaches, cachedUserID: Int?) {
        self.api = api
        self.caches = caches
        userID = cachedUserID
        // The last answer of this account, shown while the fresh one loads.
        guard let cachedUserID else { return }
        if let data = caches.read(Self.cacheName, userID: cachedUserID),
           let answer = try? APIClient.decoder.decode(ControlLibrary.self, from: data) {
            library = answer.library()
            trash = answer.trashItems()
            return
        }
        if let data = caches.read(Self.dataPlaneCacheName, userID: cachedUserID) {
            library = try? JSONDecoder().decode(Library.self, from: data)
        }
        if let data = caches.read(Self.trashCacheName, userID: cachedUserID),
           let answer = try? APIClient.decoder.decode(Trash.self, from: data) {
            trash = answer.trash.sorted { $0.trashedAt > $1.trashedAt }
        }
    }

    // MARK: Reading

    /// Whether any parse or re-convert is on its way: the list is read every 2 s while so.
    var isParsing: Bool {
        library?.documents.contains { $0.isParsing || $0.isReconverting } ?? false
    }

    func folder(_ id: Int?) -> Library.Folder? {
        library?.folders.first { $0.id == id }
    }

    func document(_ id: Int) -> Library.Document? {
        library?.documents.first { $0.id == id }
    }

    func folders(in parent: Int?) -> [Library.Folder] {
        (library?.folders ?? []).filter { $0.parentID == parent }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func documents(in folder: Int?) -> [Library.Document] {
        (library?.documents ?? []).filter { $0.folderID == folder }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The path the organizing routes name a live row by; nil for a row not in the library.
    func path(of item: LibraryItem) -> String? {
        switch item {
        case .folder(let id): folder(id)?.path
        case .document(let id): document(id)?.path
        }
    }

    func name(of item: LibraryItem) -> String? {
        switch item {
        case .folder(let id): folder(id)?.name
        case .document(let id): document(id)?.name
        }
    }

    /// The folder a live row is in; `.some(nil)` is the top, nil a row not in the library.
    func parent(of item: LibraryItem) -> Int?? {
        switch item {
        case .folder(let id): folder(id).map { $0.parentID }
        case .document(let id): document(id).map { $0.folderID }
        }
    }

    /// The path a folder id is named by in a `to`: `/` for the top.
    func destination(_ folderID: Int?) -> String? {
        guard let folderID else { return "/" }
        return folder(folderID)?.path
    }

    func load() async {
        if !dataPlaneOnly {
            do {
                let (answer, data) = try await api.controlLibrary()
                library = answer.library()
                trash = answer.trashItems()
                if let userID {
                    caches.write(data, Self.cacheName, userID: userID)
                }
                return
            } catch let refusal as APIError where [401, 403, 404].contains(refusal.status) {
                dataPlaneOnly = true
            } catch {
                report(error)
                return
            }
        }
        do {
            let (data, _) = try await api.data(for: api.request("GET", "/v1/library"))
            library = try APIClient.decoder.decode(Library.self, from: data)
            if let userID, let library {
                caches.write((try? JSONEncoder().encode(library)) ?? Data(), Self.dataPlaneCacheName, userID: userID)
            }
        } catch {
            report(error)
            return
        }
        await loadTrash()
    }

    /// The Trash alone on the data plane; on the control plane it comes with the library.
    func loadTrash() async {
        guard dataPlaneOnly else {
            await load()
            return
        }
        do {
            let (data, _) = try await api.data(for: api.request("GET", "/v1/library/trash"))
            let answer = try APIClient.decoder.decode(Trash.self, from: data)
            // Newest first, as the web's Trash lists it.
            trash = answer.trash.sorted { $0.trashedAt > $1.trashedAt }
            if let userID {
                caches.write(data, Self.trashCacheName, userID: userID)
            }
        } catch {
            report(error)
        }
    }

    // MARK: Organizing

    /// One organizing route: `move`, `rename`, `copy`, `trash` or `put_back`, with the
    /// tool's input as the body. The answer's undo record goes on the stack. Nil when the
    /// server refused it all; the reason is in `error`.
    @discardableResult
    func organize(_ tool: String, _ body: [String: JSONValue], note: String? = nil) async -> Organized? {
        error = nil
        do {
            let answer: Organized = try await api.send("POST", "/v1/library/\(tool)", json: body)
            var step: FileHistory.Step?
            if let undoRecord = answer.undo, !undoRecord.isNull {
                let recorded = FileHistory.Step(tool: tool, record: undoRecord)
                record(recorded)
                step = recorded
            }
            if answer.failed > 0 {
                // A batch does what it can; the sentences say what was refused.
                error = answer.result
            }
            if let note, answer.done > 0 {
                self.note = Note(text: note, undoable: step != nil, step: step)
            }
            await load()
            return answer
        } catch {
            report(error)
            await load()
            return nil
        }
    }

    func trash(_ items: [LibraryItem]) async {
        let paths = items.compactMap(path(of:))
        guard !paths.isEmpty else { return }
        await organize("trash", ["paths": .array(paths.map(JSONValue.string))], note: String(localized: "files.note.trashed \(paths.count)", table: "Core"))
    }

    /// Moves `items` into `folderID` (nil the top). A row already there, and a folder into
    /// itself or under itself, is left out: the server would refuse it.
    func move(_ items: [LibraryItem], to folderID: Int?) async {
        guard let to = destination(folderID) else { return }
        let folders = library?.folders ?? []
        let moving = items.filter { item in
            guard let parent = parent(of: item), parent != folderID else { return false }
            if case .folder(let id) = item, let folderID, subtree(of: id, in: folders).contains(folderID) {
                return false
            }
            return true
        }
        let paths = moving.compactMap(path(of:))
        guard !paths.isEmpty else { return }
        await organize("move", ["paths": .array(paths.map(JSONValue.string)), "to": .string(to)])
    }

    /// Copies `items` into `folderID` and answers the copies, which the list selects.
    @discardableResult
    func copy(_ items: [LibraryItem], to folderID: Int?) async -> [LibraryItem] {
        guard let to = destination(folderID) else { return [] }
        let paths = items.compactMap(path(of:))
        guard !paths.isEmpty else { return [] }
        let answer = await organize("copy", ["paths": .array(paths.map(JSONValue.string)), "to": .string(to)])
        let copies = FileHistory.appearedItems(answer?.undo)
        if !copies.isEmpty {
            made = Made(items: copies)
        }
        return copies
    }

    /// Copies each row into its own folder (⌘D).
    @discardableResult
    func duplicate(_ items: [LibraryItem]) async -> [LibraryItem] {
        // A search can select rows of several folders: each goes to its own.
        var groups: [Int?: [LibraryItem]] = [:]
        var order: [Int?] = []
        for item in items {
            guard let parent = parent(of: item) else { continue }
            if groups[parent] == nil {
                order.append(parent)
            }
            groups[parent, default: []].append(item)
        }
        var copies: [LibraryItem] = []
        for parent in order {
            copies += await copy(groups[parent] ?? [], to: parent)
        }
        if !copies.isEmpty {
            made = Made(items: copies)
        }
        return copies
    }

    /// Renames a row. False when the server refused the name (a name taken): the field
    /// stays open with the message. An empty or unchanged name sends nothing.
    func rename(_ item: LibraryItem, to name: String) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let path = path(of: item), !name.isEmpty, name != self.name(of: item) else { return true }
        return await organize("rename", ["path": .string(path), "name": .string(name)]) != nil
    }

    /// *New folder* in `folderID`, made at once and named in place.
    @discardableResult
    func newFolder(in folderID: Int?) async -> LibraryItem? {
        await create(.folder(0), in: folderID) { [api] in
            try await api.createFolder(name: String(localized: "files.new_folder.name", table: "Core"), parentID: folderID)
        }
    }

    /// *Untitled.md* in `folderID`, made at once and named in place; not opened.
    @discardableResult
    func newDocument(in folderID: Int?) async -> LibraryItem? {
        await create(.document(0), in: folderID) { [api] in
            try await api.createDocument(name: String(localized: "files.new_document.name", table: "Core"), folderID: folderID)
        }
    }

    private func create(_ kind: LibraryItem, in folderID: Int?, _ request: @Sendable () async throws -> CreatedItem) async -> LibraryItem? {
        error = nil
        do {
            let created = try await request()
            let item: LibraryItem = kind.isFolder ? .folder(created.id) : .document(created.id)
            // The route answers no record: the app writes the one the server's copies take.
            record(FileHistory.Step(tool: kind.isFolder ? "new_folder" : "new_document", record: FileHistory.appeared([item])))
            await load()
            made = Made(items: [item], renaming: item)
            return item
        } catch {
            report(error)
            return nil
        }
    }

    // MARK: The clipboard

    func copyToClipboard(_ items: [LibraryItem]) {
        guard !items.isEmpty else { return }
        clipboard = items
        show(String(localized: "files.note.copied \(items.count)", table: "Core"), undoable: false)
    }

    /// The rows on the clipboard still in the library.
    var clipboardItems: [LibraryItem] {
        clipboard.filter { path(of: $0) != nil }
    }

    /// ⌘V: copies of what was copied, in `folderID`; the clipboard stays.
    @discardableResult
    func paste(into folderID: Int?) async -> [LibraryItem] {
        await copy(clipboardItems, to: folderID)
    }

    /// ⌥⌘V: what was copied, moved into `folderID`; the clipboard empties.
    func moveHere(into folderID: Int?) async {
        let items = clipboardItems
        clipboard = []
        await move(items, to: folderID)
    }

    // MARK: The Trash

    func putBack(_ items: [Trash.Item]) async {
        guard !items.isEmpty else { return }
        await organize("put_back", ["paths": .array(items.map { .string($0.path) })], note: String(localized: "files.note.put_back \(items.count)", table: "Core"))
    }

    /// *Delete Immediately*: each item for good, which nothing undoes.
    func deleteForGood(_ items: [Trash.Item]) async {
        error = nil
        var deleted = 0
        for item in items {
            do {
                try await api.deleteForGood(folder: item.kind == "folder", id: item.id)
                deleted += 1
            } catch {
                report(error)
            }
        }
        if deleted > 0 {
            show(String(localized: "files.note.deleted \(deleted)", table: "Core"), undoable: false)
        }
        await load()
    }

    func emptyTrash() async {
        error = nil
        do {
            try await api.emptyTrash()
            show(String(localized: "files.note.emptied", table: "Core"), undoable: false)
        } catch {
            report(error)
        }
        await load()
    }

    // MARK: Undo

    /// ⌘Z: the top step goes back, or the one a window's menu named, if it is still held. A
    /// step the server refuses is dropped with its message.
    func undo(_ named: FileHistory.Step? = nil) async {
        guard let step = history.takeUndo(named) else { return }
        error = nil
        do {
            let answer: Organized = try await api.send("POST", "/v1/library/undo", json: ["step": step.record])
            history.undone(step)
            if answer.failed > 0 {
                error = answer.result
            }
            show(String(localized: "files.note.undone", table: "Core"), undoable: false)
        } catch {
            report(error)
        }
        await load()
    }

    /// ⇧⌘Z: the step last undone is done again, or the one a window's menu named.
    func redo(_ named: FileHistory.Step? = nil) async {
        guard let step = history.takeRedo(named) else { return }
        error = nil
        do {
            let answer: Organized = try await api.send("POST", "/v1/library/undo", json: ["step": step.record, "redo": .bool(true)])
            history.redone(step)
            if answer.failed > 0 {
                error = answer.result
            }
            show(String(localized: "files.note.redone", table: "Core"), undoable: false)
        } catch {
            report(error)
        }
        await load()
    }

    private func record(_ step: FileHistory.Step) {
        history.record(step)
        registerUndo(step)
        // A note's Undo lasts until the next step (web.md § Files, *Undo*).
        if note?.undoable == true {
            note = nil
        }
    }

    /// The step on the window's undo manager, named as the Edit menu says it. The manager's
    /// actions only trigger: the library's own stack decides what goes back, so a step the
    /// server dropped is never replayed from there.
    private func registerUndo(_ step: FileHistory.Step) {
        guard let undoManager else { return }
        lastUndoAction = (ObjectIdentifier(undoManager), step)
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.registerRedo(step)
                model.replay(step, redo: false)
            }
        }
        undoManager.setActionName(Self.actionName(step.tool))
    }

    private func registerRedo(_ step: FileHistory.Step) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.registerUndo(step)
                model.replay(step, redo: true)
            }
        }
        undoManager.setActionName(Self.actionName(step.tool))
    }

    /// The undo manager's undos and redos, one after another: each waits for the one before
    /// it to be answered, so it sees the stacks as the server left them.
    @ObservationIgnored private var replays: Task<Void, Never>?
    /// The undo manager the last library undo action went on, and its step.
    @ObservationIgnored private var lastUndoAction: (manager: ObjectIdentifier, step: FileHistory.Step)?

    /// Takes back (or does again) the step the menu named, wherever it sits: each main window
    /// holds its own steps, and another window's may be on top. One the server refused was
    /// dropped, and its entry does nothing.
    private func replay(_ step: FileHistory.Step, redo: Bool) {
        let previous = replays
        replays = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if redo {
                await self.redo(step)
            } else {
                await undo(step)
            }
        }
    }

    /// *Undo* in the status note: the step it reports, through the window's undo manager
    /// while that manager's top action is the step, so its redo stays in step; else straight
    /// from the stack (another window's step).
    func undoFromNote() {
        let step = note?.step
        note = nil
        guard let step, history.undoSteps.contains(where: { $0.id == step.id }) else { return }
        if let undoManager, undoManager.canUndo, undoManager.undoActionName == Self.actionName(step.tool),
           let lastUndoAction, lastUndoAction.manager == ObjectIdentifier(undoManager), lastUndoAction.step.id == step.id {
            undoManager.undo()
        } else {
            replay(step, redo: false)
        }
    }

    static func actionName(_ tool: String) -> String {
        switch tool {
        case "new_folder": String(localized: "files.new_folder", table: "Core")
        case "new_document": String(localized: "files.new_document", table: "Core")
        case "move": String(localized: "action.move", table: "Core")
        case "rename": String(localized: "action.rename", table: "Core")
        case "copy": String(localized: "action.copy", table: "Core")
        case "trash": String(localized: "action.trash", table: "Core")
        case "put_back": String(localized: "trash.put_back", table: "Core")
        default: ""
        }
    }

    // MARK: Parses

    /// *Retry failed pages…*: the parse's, or the failed re-convert's, on `model`.
    func retry(_ documentID: Int, model: String?) async -> Bool {
        await act { [api] in try await api.retry(documentID: documentID, model: model) }
    }

    func reconvert(_ documentID: Int, model: String?) async -> Bool {
        await act { [api] in try await api.reconvert(documentID: documentID, model: model) }
    }

    func dismissReconvert(_ documentID: Int) async {
        _ = await act { [api] in try await api.dismissReconvert(documentID: documentID) }
    }

    /// *Convert to Markdown…* on a kept PDF or image: the row becomes a queued parse.
    func convert(_ documentID: Int) async -> Bool {
        await act { [api] in try await api.convert(documentID: documentID) }
    }

    private func act(_ request: @Sendable () async throws -> Void) async -> Bool {
        error = nil
        do {
            try await request()
            await load()
            return true
        } catch {
            report(error)
            await load()
            return false
        }
    }

    /// The row's bytes under its name in the temporary directory, for the save panel.
    func download(_ document: Library.Document) async -> URL? {
        error = nil
        do {
            return try await api.downloadNamed(document)
        } catch {
            report(error)
            return nil
        }
    }

    // MARK: Uploading

    /// Puts `picked` on the upload queue, into `folderID` (nil the top). A file over the
    /// server's cap for what it will become is not sent, and the banner says so.
    func enqueue(_ picked: [PickedFile], into folderID: Int?, policy: UploadPolicy) {
        error = nil
        let single = picked.count == 1
        for file in picked {
            let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if let cap = policy.cap(for: policy.outcome(name: file.name, mediaType: file.mediaType)), size > cap {
                error = String(localized: "files.upload.too_large \(file.name) \(Int64(cap).formatted(.byteCount(style: .file)))", table: "Core")
                try? FileManager.default.removeItem(at: file.url)
                continue
            }
            uploads.append(PendingUpload(id: UUID(), file: file.url, name: file.name, mediaType: file.mediaType, folderID: folderID, bytes: size, isSingle: single))
        }
        guard uploadTask == nil, !uploads.isEmpty else { return }
        uploadTask = Task {
            await drainUploads()
            uploadTask = nil
        }
    }

    /// Waits until the queue is empty.
    func uploadsFinished() async {
        await uploadTask?.value
    }

    /// One file at a time. A 429 is back-pressure and a network failure a dropped
    /// connection: the file waits, longer each time, and goes again. Anything else, the
    /// server's refusal or a request that can never go (a blocked or untrusted address),
    /// drops it with its message.
    private func drainUploads() async {
        while let next = uploads.first {
            var wait = uploadWait
            attempts: while true {
                setUploadState(next.id, .uploading)
                do {
                    let created = try await api.uploadToLibrary(next.file, name: next.name, mediaType: next.mediaType, folderID: next.folderID)
                    if next.isSingle {
                        autoOpen = created.id
                    }
                    break attempts
                } catch let refusal as APIError where refusal.status == 429 {
                } catch let failure as URLError where Self.transientFailures.contains(failure.code) {
                } catch is CancellationError {
                    return
                } catch {
                    report(error)
                    break attempts
                }
                setUploadState(next.id, .waiting)
                do {
                    try await Task.sleep(for: wait)
                } catch {
                    return
                }
                wait = min(wait * 2, maxUploadWait)
            }
            try? FileManager.default.removeItem(at: next.file)
            uploads.removeAll { $0.id == next.id }
            await load()
        }
    }

    /// The failures a later try can get past: the network's, not the request's.
    private static let transientFailures: Set<URLError.Code> = [
        .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
        .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
        // A handshake cut short, and an answer cut off, are the connection's too.
        .secureConnectionFailed, .badServerResponse,
    ]

    private func setUploadState(_ id: UUID, _ state: PendingUpload.State) {
        if let index = uploads.firstIndex(where: { $0.id == id }) {
            uploads[index].state = state
        }
    }

    // MARK: Notes and errors

    func show(_ text: String, undoable: Bool) {
        note = Note(text: text, undoable: undoable)
    }

    private func report(_ error: Error) {
        switch error {
        case is SignedOutError, is CancellationError: return
        case let failure as URLError where failure.code == .cancelled: return
        default: self.error = error.localizedDescription
        }
    }
}

extension Library.Document {
    /// A re-convert queued or running: the list polls for it, and its row says so.
    var isReconverting: Bool {
        guard let reconvert else { return false }
        return reconvert.status == "queued" || reconvert.status == "running"
    }

    /// A PDF or an image kept as a file, which *Convert to Markdown…* converts.
    var isConvertible: Bool {
        guard kind == "file", let mediaType else { return false }
        return mediaType == "application/pdf" || mediaType.hasPrefix("image/")
    }
}
