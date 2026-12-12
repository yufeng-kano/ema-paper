import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One row of the Files table: a folder or a document, with the values its columns sort by.
struct FileRow: Identifiable {
    let id: LibraryItem
    let name: String
    let kind: String
    let size: Int?
    let date: Date?
    let document: Library.Document?

    var isFolder: Bool { id.isFolder }
    var sizeKey: Int { size ?? -1 }
    var dateKey: Date { date ?? .distantPast }

    /// A folder shows no size, nor a document whose share the workspace cannot measure
    /// (docs/web.md § Files, *Size is what a document takes*).
    var sizeText: String {
        size.map { Int64($0).formatted(.byteCount(style: .file)) } ?? ""
    }

    var dateText: String {
        date.map(Self.dateText) ?? ""
    }

    /// The web's day and time for a date of this year, without the year. A date of an earlier
    /// year shows its day and year alone: with its time it would not fit the date column at its
    /// minimum (docs/mac.md § Screens, *Files*).
    static func dateText(_ date: Date) -> String {
        Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
            ? date.formatted(.dateTime.month(.abbreviated).day().hour(.defaultDigits(amPM: .abbreviated)).minute())
            : date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    init(folder: Library.Folder) {
        id = .folder(folder.id)
        name = folder.name
        kind = String(localized: "files.kind.folder")
        size = nil
        date = folder.createdAt
        document = nil
    }

    init(document: Library.Document) {
        id = .document(document.id)
        name = document.name
        kind = Self.kind(of: document)
        size = document.storageBytes ?? (document.kind == "file" ? document.sizeBytes : nil)
        date = document.createdAt
        self.document = document
    }

    /// What a kept file is, by the media type the server gives, else by its name's extension.
    static func fileType(_ document: Library.Document) -> UTType? {
        guard document.kind == "file" else { return nil }
        return document.mediaType.flatMap { UTType(mimeType: $0) } ?? UTType(filenameExtension: (document.name as NSString).pathExtension)
    }

    /// The web's words for a row (docs/web.md § Files, *Four columns*): *PDF document* and
    /// *PNG image* converted or not, *Markdown document*, and for any other file the system's
    /// own name for its type, in the reader's language.
    static func kind(of document: Library.Document) -> String {
        let type = fileType(document)
        if document.kind == "pdf" || type?.conforms(to: .pdf) == true {
            return String(localized: "files.kind.pdf")
        }
        if document.kind == "image" || type?.conforms(to: .image) == true {
            let format = (document.name as NSString).pathExtension.uppercased()
            return format.isEmpty ? String(localized: "files.kind.image") : String(localized: "files.kind.image_format \(format)")
        }
        if document.kind == "markdown" {
            return String(localized: "files.kind.markdown")
        }
        return type?.localizedDescription ?? String(localized: "files.kind.file")
    }

    /// A kept PDF or image, which *Convert to Markdown…* makes a parse.
    static func convertible(_ document: Library.Document) -> Bool {
        guard let type = fileType(document) else { return false }
        return type.conforms(to: .pdf) || type.conforms(to: .image)
    }

    static func symbol(of document: Library.Document) -> String {
        switch document.kind {
        case "image": return "photo"
        case "pdf": return "doc.richtext"
        case "file":
            guard let type = fileType(document) else { return "doc" }
            return if type.conforms(to: .pdf) { "doc.richtext" }
                else if type.conforms(to: .image) { "photo" }
                else if type.conforms(to: .movie) { "film" }
                else if type.conforms(to: .audio) { "waveform" }
                else if type.conforms(to: .archive) { "doc.zipper" }
                else if type.conforms(to: .spreadsheet) { "tablecells" }
                else if type.conforms(to: .presentation) { "rectangle.on.rectangle" }
                else { "doc" }
        default: return "doc.text"
        }
    }
}

/// A row's icon: the system's icon for its type at 16 pt, as Finder's list draws it — the
/// folder, a PDF, an image, a Markdown document, any other file's own (docs/mac.md § Design,
/// *The Files list*). A parse on its way says so in its chip after the name.
struct FileIcon: View {
    let row: FileRow

    /// The type whose icon the row shows: a parse by what it was made from, a Markdown
    /// document as one, a kept file by its own type.
    static func type(of document: Library.Document) -> UTType {
        let named = UTType(filenameExtension: (document.name as NSString).pathExtension)
        switch document.kind {
        case "pdf": return .pdf
        case "image": return named.flatMap { $0.conforms(to: .image) ? $0 : nil } ?? .image
        case "markdown": return UTType(filenameExtension: "md") ?? .plainText
        case "file": return FileRow.fileType(document) ?? .data
        default: return .text
        }
    }

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(for: row.document.map(Self.type(of:)) ?? .folder))
            .resizable()
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }
}

/// A parse's state after its name, as a small chip: queued, converting with its pages,
/// checking; a failure in red with its mark, so it still stands out in a calm list.
struct ParseState: View {
    let document: Library.Document

    var body: some View {
        switch document.status {
        case "queued": StateChip(text: Text("files.state.queued"), working: true)
        case "running":
            if let progress = document.progress, progress.done < progress.total {
                StateChip(text: Text("files.state.progress \(progress.done) \(progress.total)"), working: true)
            } else if document.checking == true || document.progress != nil {
                StateChip(text: Text("files.state.checking"), working: true)
            } else {
                StateChip(text: Text("files.state.running"), working: true)
            }
        case "failed":
            if let pages = document.failedPages, pages > 0 {
                StateChip(text: Text("files.state.failed_pages \(pages)"), failed: true)
            } else {
                StateChip(text: Text("files.state.failed"), failed: true)
            }
        default:
            if let reconvert = document.reconvert {
                if reconvert.status == "failed" {
                    StateChip(text: Text("files.state.reconvert_failed"), failed: true)
                } else {
                    StateChip(text: Text("files.state.reconverting"), working: true)
                }
            }
        }
    }
}

/// A parse state's chip: 11 pt secondary text on `Chip`; a failure's red, on a red tint. On
/// a focused selection's accent both turn white, the failure keeping its mark.
private struct StateChip: View {
    @Environment(\.backgroundProminence) private var prominence
    let text: Text
    var failed = false
    /// A parse on its way: queued, converting, checking, re-converting.
    var working = false

    var body: some View {
        let onAccent = prominence == .increased
        HStack(spacing: 4) {
            if failed {
                Image(systemName: "exclamationmark.circle.fill")
                    .accessibilityHidden(true)
            } else if working {
                // The text says the state: the spinner is no element of its own.
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.8)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
            }
            text
        }
        .font(.system(size: 11, weight: failed ? .medium : .regular))
        .foregroundStyle(onAccent ? AnyShapeStyle(.white) : failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(
            onAccent ? AnyShapeStyle(.white.opacity(0.22)) : failed ? AnyShapeStyle(Color.red.opacity(0.12)) : AnyShapeStyle(Color.chip),
            in: Capsule()
        )
        .fixedSize()
    }
}

extension PickedFile {
    /// Copies of files the open panel picked, made while their security scope is open:
    /// the pick outlives neither.
    static func copies(of urls: [URL]) -> [PickedFile] {
        urls.compactMap { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)")
            guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { return nil }
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
            return PickedFile(url: copy, name: url.lastPathComponent, mediaType: type?.preferredMIMEType ?? "application/octet-stream")
        }
    }
}

/// What the menu bar's File, Edit and Go items do while a folder shows; nil where an item
/// does not apply now, which disables it.
struct FilesCommands {
    var newDocument: () -> Void
    var newFolder: () -> Void
    var upload: () -> Void
    var selectAll: () -> Void
    var refresh: () -> Void
    var open: (() -> Void)?
    /// A single document selected, in a window of its own.
    var openInNewWindow: (() -> Void)?
    var rename: (() -> Void)?
    var duplicate: (() -> Void)?
    var trash: (() -> Void)?
    var copy: (() -> Void)?
    var paste: (() -> Void)?
    var moveHere: (() -> Void)?
}

extension FocusedValues {
    @Entry var filesCommands: FilesCommands?
}
