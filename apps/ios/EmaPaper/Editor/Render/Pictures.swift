import UIKit

/// A figure's crop and an inserted image, read from the data plane with the reader's token
/// and kept in the account's cache under the document's media folder, which a changed text
/// drops (docs/ios-editor.md § Reading; docs/ios.md § Caches).
@MainActor
enum Pictures {
    private static let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        return cache
    }()

    /// The picture at a data-plane path, or nil when it is not there.
    static func load(_ path: String, api: EditorAPI, caches: AccountCaches, userID: Int?) async -> UIImage? {
        let key = "\(userID ?? 0)|\(path)" as NSString
        if let image = memory.object(forKey: key) {
            return image
        }
        let name = ReaderSchemeHandler.cacheName(path)
        if let userID, let name, let data = caches.read(name, userID: userID), let image = UIImage(data: data) {
            memory.setObject(image, forKey: key)
            return image
        }
        guard let data = try? await api.picture(path), let image = UIImage(data: data) else {
            return nil
        }
        if let userID, let name {
            caches.write(data, name, userID: userID)
        }
        memory.setObject(image, forKey: key)
        return image
    }
}

extension EditorModel {
    /// The data-plane path of a figure's or an image's picture; nil for any other block.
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

    func picture(_ path: String) async -> UIImage? {
        await Pictures.load(path, api: api, caches: caches, userID: userID)
    }
}
