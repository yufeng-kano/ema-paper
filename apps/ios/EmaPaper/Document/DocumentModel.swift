import Foundation
import Observation
import UniformTypeIdentifiers

/// One open document: its text, its notes and its original (docs/ios.md § Screens,
/// *Document*).
@MainActor
@Observable
final class DocumentModel {
    /// A notes save the server refused because the notes changed since they were read: both
    /// copies, for the reader to choose. Nothing was overwritten.
    struct NotesConflict: Identifiable {
        let id = UUID()
        let mine: String
        let theirs: String
        let theirETag: String
    }

    let documentID: Int
    private let api: APIClient
    private let caches: AccountCaches
    private let userID: Int?

    /// The row as `GET /v1/library/documents/{id}` gives it, with `original`.
    private(set) var document: Library.Document
    /// `doc.md`, already pointing its pictures at the app's scheme; nil until read.
    private(set) var markdown: String?
    private(set) var originalFile: URL?
    /// The download of the original, while it runs.
    private var originalTask: Task<Void, Never>?
    var isLoadingOriginal: Bool { originalTask != nil }
    /// The part of the original downloaded so far; nil while its length is not known.
    private(set) var originalProgress: Double?
    var notes = ""
    /// The notes as last read or saved, and the ETag they came with.
    private(set) var savedNotes = ""
    private var notesETag: String?
    /// The notes have been read once: until then there is nothing to edit or to save over.
    private(set) var notesAreLoaded = false
    /// The first read of the notes failed; `loadNotes` tries again.
    private(set) var notesFailedToLoad = false
    private(set) var isSavingNotes = false
    var conflict: NotesConflict?
    /// The passage selected in the document view, which a message to the agent carries.
    var selection: String?
    var error: String?

    init(document: Library.Document, api: APIClient, caches: AccountCaches, userID: Int?) {
        self.document = document
        documentID = document.id
        self.api = api
        self.caches = caches
        self.userID = userID
        // The text as last read, shown while the fresh copy loads.
        if let userID, let cached = caches.read(Self.cacheName(document.id), userID: userID) {
            markdown = ReaderURL.rewrite(String(decoding: cached, as: UTF8.self), documentID: document.id)
        }
    }

    private static func cacheName(_ id: Int) -> String { "doc-\(id).md" }

    var notesAreDirty: Bool { notes != savedNotes }
    private var base: String { "/v1/library/documents/\(documentID)" }

    /// Reads the row and, with `withText`, `doc.md` and the notes. The native editor reads the
    /// text and the notes itself (docs/ios-editor.md), so the document view asks for the row.
    func load(withText: Bool = true) async {
        do {
            document = try await api.get(base)
            guard document.hasText, withText else {
                return
            }
            let (text, _) = try await api.data(for: api.request("GET", "\(base)/doc.md"))
            markdown = ReaderURL.rewrite(String(decoding: text, as: UTF8.self), documentID: documentID)
            if let userID {
                // A changed text may crop its figures anew at the same boxes: the kept
                // pictures go with the old text.
                if caches.read(Self.cacheName(documentID), userID: userID) != text {
                    caches.remove(ReaderSchemeHandler.mediaFolder(String(documentID)), userID: userID)
                }
                caches.write(text, Self.cacheName(documentID), userID: userID)
            }
        } catch {
            // The notes were not reached: Notes offers the read again rather than waiting.
            notesFailedToLoad = !notesAreLoaded
            self.error = error.localizedDescription
            return
        }
        await loadNotes()
    }

    /// Reads the notes. Text the reader typed is never replaced: when the editor or a save
    /// moved on while this read was out, its answer is dropped, and the ETag held stays the
    /// one the editor's text is based on, so a save over a newer copy is still refused.
    func loadNotes() async {
        let before = savedNotes
        do {
            let (data, response) = try await api.data(for: api.request("GET", "\(base)/notes.md"))
            guard notes == before, savedNotes == before else {
                return
            }
            notes = String(decoding: data, as: UTF8.self)
            savedNotes = notes
            notesETag = response.value(forHTTPHeaderField: "ETag")
            notesAreLoaded = true
            notesFailedToLoad = false
        } catch {
            notesFailedToLoad = !notesAreLoaded
            self.error = error.localizedDescription
        }
    }

    /// The page reports every change of its selection, an emptied one included. Under the
    /// Agent's sheet the last passage is kept: the reader cannot have emptied it there, and
    /// the page may lose it when the composer takes the keyboard.
    func selectionChanged(to text: String, keepingLast: Bool) {
        if !text.isEmpty {
            selection = text
        } else if !keepingLast {
            selection = nil
        }
    }

    /// Saves the notes with `If-Match`, the ETag they were read with. A 409
    /// `revision_conflict` reads them again and offers both copies.
    func saveNotes() async {
        guard notesAreLoaded, let notesETag, !isSavingNotes else {
            return
        }
        isSavingNotes = true
        defer { isSavingNotes = false }
        let sending = notes
        var request = api.request("PUT", "\(base)/notes.md")
        request.setValue(notesETag, forHTTPHeaderField: "If-Match")
        request.setValue("text/markdown; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(sending.utf8)
        do {
            let (_, response) = try await api.data(for: request)
            self.notesETag = response.value(forHTTPHeaderField: "ETag")
            savedNotes = sending
        } catch let refusal as APIError where refusal.status == 409 && refusal.type == "revision_conflict" {
            do {
                let (data, response) = try await api.data(for: api.request("GET", "\(base)/notes.md"))
                conflict = NotesConflict(
                    mine: sending,
                    theirs: String(decoding: data, as: UTF8.self),
                    theirETag: response.value(forHTTPHeaderField: "ETag") ?? ""
                )
            } catch {
                self.error = error.localizedDescription
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The reader's choice between the two copies: theirs replaces the editor's text, mine
    /// is saved again over the copy the reader has now seen.
    func resolve(_ conflict: NotesConflict, keepingMine: Bool) async {
        self.conflict = nil
        notesETag = conflict.theirETag
        savedNotes = conflict.theirs
        if keepingMine {
            notes = conflict.mine
            await saveNotes()
        } else {
            notes = conflict.theirs
        }
    }

    /// A kept video or audio file as the player reads it, in ranges of `…/file`.
    func mediaStream() -> MediaStream {
        let type = document.mediaType.flatMap { UTType(mimeType: $0) }
        return MediaStream(
            api: api, path: "\(base)/file",
            fileExtension: type?.preferredFilenameExtension ?? (document.name as NSString).pathExtension
        )
    }

    /// Downloads the original to a file: `…/original` for a parse, `…/file` for a kept file.
    func loadOriginal() async {
        guard originalFile == nil, originalTask == nil else {
            return
        }
        originalProgress = nil
        let task = Task {
            do {
                let (file, response) = try await api.download(document.kind == "file" ? "\(base)/file" : "\(base)/original") { fraction in
                    Task { @MainActor [weak self] in self?.originalProgress = fraction }
                }
                // The viewer picks by the extension, which the server's media type names.
                let mediaType = response.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first.map(String.init) ?? ""
                let fileExtension = UTType(mimeType: mediaType)?.preferredFilenameExtension ?? (document.name as NSString).pathExtension
                let kept = caches.originalFile(documentID: documentID, fileExtension: fileExtension)
                try? FileManager.default.removeItem(at: kept)
                try FileManager.default.moveItem(at: file, to: kept)
                originalFile = kept
            } catch {
                // A download the reader stopped is not a failure to report.
                if !Task.isCancelled {
                    self.error = error.localizedDescription
                }
            }
        }
        originalTask = task
        await task.value
        originalTask = nil
    }

    func cancelOriginal() {
        originalTask?.cancel()
    }
}
