import Foundation

/// The app's own URL scheme, `emapaper-doc://`, which the reader page's pictures and its own
/// files are fetched through (docs/ios.md § The document view). The page never holds the
/// reader's token: the scheme handler answers these URLs with it.
enum ReaderURL {
    static let scheme = "emapaper-doc"
    static let page = URL(string: "\(scheme)://reader/index.html")!

    /// What one of the scheme's URLs is answered from.
    enum Target: Equatable {
        /// A file of the bundled reader page, by its path in the bundle's `Reader` folder.
        case bundled(String)
        /// A route of the API, sent with the reader's token.
        case api(String)
    }

    /// Where a document's figure or inserted image is kept: in the document's own folder,
    /// which a changed text drops (docs/ios.md § Caches).
    static func cacheName(_ path: String) -> String? {
        let parts = path.split(separator: "/")
        guard let at = parts.firstIndex(of: "documents"), at + 2 < parts.count else { return nil }
        return "\(mediaFolder(String(parts[at + 1])))/\(parts[(at + 2)...].joined(separator: "_"))"
    }

    static func mediaFolder(_ documentID: String) -> String { "media/\(documentID)" }

    /// A document's markdown with its `sightread://pN/…` figure placeholders and its
    /// inserted images (`figures/img-<16 hex>.png|jpg`) pointing at this scheme. Any other
    /// URL is left as it is, and the page's content security policy loads none of them.
    static func rewrite(_ markdown: String, documentID: Int) -> String {
        markdown
            .replacing(/\]\(sightread:\/\/p(\d+)\/(\d+),(\d+),(\d+),(\d+)\)/) { match in
                "](\(scheme)://doc/\(documentID)/figures/\(match.1)/\(match.2),\(match.3),\(match.4),\(match.5))"
            }
            .replacing(/\]\(figures\/(img-[0-9a-f]{16}\.(?:png|jpg))\)/) { match in
                "](\(scheme)://doc/\(documentID)/images/\(match.1))"
            }
    }

    /// Where `url` is answered from; nil for anything but the page's own files, a figure's
    /// crop and an inserted image, so the page reaches no other route with the token.
    static func target(for url: URL) -> Target? {
        guard url.scheme == scheme, url.query() == nil else {
            return nil
        }
        let path = url.path(percentEncoded: false)
        switch url.host() {
        case "reader":
            guard path.wholeMatch(of: /\/(?:fonts\/)?[A-Za-z0-9_.-]+\.(?:html|css|js|woff2)/) != nil else {
                return nil
            }
            return .bundled(String(path.dropFirst()))
        case "doc":
            if let match = path.wholeMatch(of: /\/(\d+)\/figures\/(\d+)\/(\d+),(\d+),(\d+),(\d+)/) {
                return .api("/v1/library/documents/\(match.1)/figures/\(match.2)/\(match.3),\(match.4),\(match.5),\(match.6)")
            }
            if let match = path.wholeMatch(of: /\/(\d+)\/images\/(img-[0-9a-f]{16}\.(?:png|jpg))/) {
                return .api("/v1/library/documents/\(match.1)/images/\(match.2)")
            }
            return nil
        default:
            return nil
        }
    }
}
