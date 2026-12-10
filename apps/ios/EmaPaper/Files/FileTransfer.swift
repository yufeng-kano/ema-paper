import CoreTransferable
import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// Rows of the library dragged inside the app; declared in Info.plist.
    static let emaLibraryItems = UTType(exportedAs: "app.emapaper.library-items")
}

/// What a row carries when it is dragged (docs/ios.md § Screens, *Files*, *Drag and drop*):
/// the rows it moves inside the app, and out of the app its bytes as a file under its name,
/// downloaded when the drop asks for them.
struct LibraryDrag: Codable, Transferable, Sendable {
    /// The row dragged, or the selection it is part of.
    let items: [LibraryItem]
    /// The row whose bytes a drop outside the app gets; nil for a folder. Never encoded.
    var export: Export? = nil

    struct Export: Sendable {
        let api: APIClient
        let document: Library.Document
    }

    enum CodingKeys: String, CodingKey {
        case items
    }

    static var transferRepresentation: some TransferRepresentation {
        // First, so a drop inside the app takes the rows and never downloads the bytes.
        CodableRepresentation(contentType: .emaLibraryItems)
        FileRepresentation(exportedContentType: .data) { drag in
            guard let export = drag.export else {
                throw CocoaError(.fileNoSuchFile)
            }
            return SentTransferredFile(try await export.api.downloadNamed(export.document))
        }
        .exportingCondition { $0.export != nil }
    }
}

/// What a folder row, the list or the sidebar takes from a drop: rows of the library, which
/// move, or files from Finder or another app, which upload.
enum LibraryDrop: Transferable, Sendable {
    case items([LibraryItem])
    case file(PickedFile)

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (drag: LibraryDrag) in LibraryDrop.items(drag.items) })
        FileRepresentation(importedContentType: .data) { received in
            // The received file lasts as long as this closure: the upload takes a copy.
            let name = received.file.lastPathComponent
            let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(name)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            let type = UTType(filenameExtension: received.file.pathExtension)
            return LibraryDrop.file(PickedFile(url: copy, name: name, mediaType: type?.preferredMIMEType ?? "application/octet-stream"))
        }
    }
}
