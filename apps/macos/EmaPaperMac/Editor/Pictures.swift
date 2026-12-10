import AppKit

/// A figure's crop and an inserted image, read from the data plane with the reader's token
/// and kept in the account's cache under the document's media folder, which a changed text
/// drops (docs/ios-editor.md § Reading; docs/ios.md § Caches; `ReaderURL.cacheName`).
@MainActor
enum Pictures {
    private static let memory: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    /// The picture already in memory or in the cache folder, without a request.
    static func cached(_ path: String, caches: AccountCaches, userID: Int?) -> NSImage? {
        let key = "\(userID ?? 0)|\(path)" as NSString
        if let image = memory.object(forKey: key) {
            return image
        }
        if let userID, let name = ReaderURL.cacheName(path), let data = caches.read(name, userID: userID), let image = NSImage(data: data) {
            memory.setObject(image, forKey: key)
            return image
        }
        return nil
    }

    /// The picture at a data-plane path, or nil when it is not there.
    static func load(_ path: String, api: EditorAPI, caches: AccountCaches, userID: Int?) async -> NSImage? {
        if let image = cached(path, caches: caches, userID: userID) {
            return image
        }
        guard let data = try? await api.picture(path), let image = NSImage(data: data), image.isValid else {
            return nil
        }
        if let userID, let name = ReaderURL.cacheName(path) {
            caches.write(data, name, userID: userID)
        }
        memory.setObject(image, forKey: "\(userID ?? 0)|\(path)" as NSString)
        return image
    }
}

extension EditorModel {
    /// The data-plane path of a figure's or an image's picture; nil for any other block.
    /// Only `sightread://` placeholders and `figures/img-<16 hex>.png|jpg` are ever fetched.
    func picturePath(_ block: ResultBlock) -> String? {
        switch block.kind {
        case .figure(_, let page, let bbox, _):
            return api.figurePath(page: page, bbox: bbox)
        case .image(_, let name, _):
            return api.imagePath(name)
        default:
            return nil
        }
    }
}
