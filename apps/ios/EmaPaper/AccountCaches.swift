import Foundation

/// What the app keeps on disk of an account (docs/ios.md § Caches): the last answers it read
/// under the caches directory, in a folder named by the user's id, and the originals in the
/// temporary directory. A cache is only ever shown while the fresh answer loads; it decides
/// nothing. A name may hold folders (`media/34/…`).
struct AccountCaches: Sendable {
    var cachesRoot = URL.cachesDirectory.appending(path: "accounts")
    var originalsRoot = URL.temporaryDirectory.appending(path: "originals")

    func read(_ name: String, userID: Int) -> Data? {
        try? Data(contentsOf: cachesRoot.appending(path: "\(userID)/\(name)"))
    }

    func write(_ data: Data, _ name: String, userID: Int) {
        let file = cachesRoot.appending(path: "\(userID)/\(name)")
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Deletes one cached file, or a folder of them.
    func remove(_ name: String, userID: Int) {
        try? FileManager.default.removeItem(at: cachesRoot.appending(path: "\(userID)/\(name)"))
    }

    /// Where an original is kept once downloaded, with the extension its viewer needs.
    func originalFile(documentID: Int, fileExtension: String) -> URL {
        try? FileManager.default.createDirectory(at: originalsRoot, withIntermediateDirectories: true)
        return originalsRoot.appending(path: "\(documentID).\(fileExtension)")
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: cachesRoot)
        try? FileManager.default.removeItem(at: originalsRoot)
    }
}
