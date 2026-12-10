import Foundation

/// What intake will make of a file, and the cap it applies, from the server's own numbers
/// (docs/web.md § Uploading; `uploadCap` in `apps/web/app/lib/library.ts`). Which cap, never
/// whether it is taken: every kind is.
struct UploadPolicy: Sendable {
    enum Outcome: Sendable, Equatable {
        /// A markdown document.
        case markdown
        /// A PDF or an image the parse agent converts on arrival: content goes to a model.
        case parse
        /// Kept as it is.
        case file
    }

    let limits: Me.Limits
    let autoConvert: Bool

    init(limits: Me.Limits, autoConvert: Bool) {
        self.limits = limits
        self.autoConvert = autoConvert
    }

    /// By type, else by extension, as intake decides when the system names no type.
    func outcome(name: String, mediaType: String) -> Outcome {
        let ext = (name as NSString).pathExtension.lowercased()
        let dotted = ext.isEmpty ? nil : ".\(ext)"
        func listed(_ types: [String], _ extensions: [String]?) -> Bool {
            types.contains(mediaType) || dotted.map { (extensions ?? []).contains($0) } == true
        }
        if listed(limits.markdownMediaTypes, limits.markdownExtensions) {
            return .markdown
        }
        if autoConvert, listed(limits.acceptedMediaTypes, limits.acceptedExtensions) {
            return .parse
        }
        return .file
    }

    /// The most the file may be; nil when the answer did not say, and the server judges.
    func cap(for outcome: Outcome) -> Int? {
        switch outcome {
        case .markdown: limits.markdownMaxBytes
        case .parse: limits.uploadMaxBytes
        case .file: limits.fileMaxBytes
        }
    }
}

/// A file on its way into the library: its own row from the moment it is picked until the
/// server answers (docs/ios.md § Screens, *Upload*).
struct PendingUpload: Identifiable, Sendable, Equatable {
    enum State: Sendable, Equatable {
        case waiting
        case uploading
    }

    let id: UUID
    let file: URL
    let name: String
    let mediaType: String
    let folderID: Int?
    let bytes: Int
    var state: State = .waiting
    /// One of a batch: a single upload opens by itself once it can, a batch does not.
    let isSingle: Bool
}
