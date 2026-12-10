import Foundation
import UniformTypeIdentifiers

/// What a file is, by the server's media type first, else by its name's extension
/// (docs/ios-originals.md § Which view shows what).
enum OriginalKind: Equatable, Sendable {
    case pdf, image, media, text, other

    init(name: String, mediaType: String? = nil) {
        let type = Self.type(name: name, mediaType: mediaType)
        self = if type?.conforms(to: .pdf) == true {
            .pdf
        } else if type?.conforms(to: .image) == true {
            .image
        } else if type?.conforms(to: .audiovisualContent) == true {
            .media
        } else if type?.conforms(to: .text) == true {
            .text
        } else {
            .other
        }
    }

    /// The uniform type of a file: its media type's, else its extension's.
    static func type(name: String, mediaType: String?) -> UTType? {
        let bare = mediaType?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) }
        return bare.flatMap { UTType(mimeType: $0) } ?? UTType(filenameExtension: (name as NSString).pathExtension)
    }

    /// Whether a media file is sound alone by its type; the player still asks the file.
    static func isAudio(name: String, mediaType: String?) -> Bool {
        type(name: name, mediaType: mediaType)?.conforms(to: .audio) == true
    }
}

/// The view an original is shown in.
enum OriginalViewer: Equatable, Sendable {
    case pdf, image, player, text, noPreview
}

/// Where a document's original is read from and how it is shown, picked from its row alone.
struct OriginalSource: Equatable, Sendable {
    /// The data-plane route of the bytes: `…/file` for a kept file, `…/original` for a parse.
    let path: String
    let viewer: OriginalViewer
    /// A kept video or audio file, read in ranges by the player rather than downloaded.
    let streams: Bool
    /// Downloaded when the view opens; otherwise only when the reader asks for the file.
    var downloadsOnOpen: Bool { !streams && (viewer == .pdf || viewer == .image) }

    /// Nil for a markdown document and a parse whose original was not kept.
    static func of(_ document: Library.Document) -> OriginalSource? {
        let base = "/v1/library/documents/\(document.id)"
        switch document.kind {
        case "file":
            let viewer: OriginalViewer = switch OriginalKind(name: document.name, mediaType: document.mediaType) {
            case .pdf: .pdf
            case .image: .image
            case .media: .player
            case .text: .text
            case .other: .noPreview
            }
            return OriginalSource(path: "\(base)/file", viewer: viewer, streams: viewer == .player)
        case "pdf", "image":
            guard document.original != false else {
                return nil
            }
            return OriginalSource(path: "\(base)/original", viewer: document.kind == "pdf" ? .pdf : .image, streams: false)
        default:
            return nil
        }
    }
}
