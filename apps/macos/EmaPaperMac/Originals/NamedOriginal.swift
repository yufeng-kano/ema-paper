import Foundation
import UniformTypeIdentifiers

/// The downloaded original under the document's name: what *Share…*, *Quick Look*, *Open in
/// Default App* and a drag out to Finder hand over, rather than the cache's `<id>.<ext>`
/// (docs/ios-originals.md § The More menu), and the name the exporter is given (§ Export).
enum NamedOriginal {
    /// A hard link to the kept file under `name`, in a folder of the document's own inside
    /// the originals' folder: no copy is made where a link can be, and it goes with the
    /// originals on sign-out. The name is made safe for a file system and takes the kept
    /// file's extension where its own does not name the same type, so Quick Look and the
    /// default app read the type. Made again on each call, since a new download replaces the
    /// kept file; a copy where no link can be made, and the kept file itself where neither can.
    static func link(_ file: URL, name: String) -> URL {
        var named = APIClient.fileName(for: name)
        let fileExtension = file.pathExtension
        if !fileExtension.isEmpty, UTType(filenameExtension: (named as NSString).pathExtension) != UTType(filenameExtension: fileExtension) {
            named += ".\(fileExtension)"
        }
        let folder = file.deletingLastPathComponent().appending(path: "named/\(file.deletingPathExtension().lastPathComponent)")
        let manager = FileManager.default
        do {
            // A rename leaves no link under the old name.
            try? manager.removeItem(at: folder)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let link = folder.appending(path: named)
            if (try? manager.linkItem(at: file, to: link)) == nil {
                try manager.copyItem(at: file, to: link)
            }
            return link
        } catch {
            return file
        }
    }

    /// The name for the system's exporter, which adds the extension of the type it is given:
    /// the name's own extension goes only when it names that type and the type has one to
    /// add. Otherwise the name stays whole: a type with no extension of its own (a file the
    /// server stored as `application/octet-stream`) keeps the name's, and a name whose last
    /// dot starts no extension of the type (*Report v1.2*) keeps its every part.
    static func exportName(_ name: String, contentType: UTType?) -> String {
        let nameExtension = (name as NSString).pathExtension
        guard let contentType, contentType.preferredFilenameExtension != nil, !nameExtension.isEmpty,
              UTType(filenameExtension: nameExtension)?.conforms(to: contentType) == true
        else { return name }
        return (name as NSString).deletingPathExtension
    }
}
