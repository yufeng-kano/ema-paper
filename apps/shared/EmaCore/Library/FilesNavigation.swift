import Foundation
import Observation

/// Where the Files screen can go.
enum FilesRoute: Hashable {
    case folder(Int)
    case document(Int)
    case trash
}

/// A place in the library named by an address (docs/ios.md § Screens, *Files*,
/// *Addresses*): `/files?folder=<id>`, `/files?document=<id>`, on the web's origin, the
/// reader's scheme or the app's own (`<scheme>://files?…`).
enum FilesAddress: Equatable {
    /// A folder; nil is the top.
    case folder(Int?)
    /// A document, revealed in its folder.
    case document(Int)

    init?(_ url: URL) {
        let path = url.path(percentEncoded: false)
        let isFiles = path == "/files" || (url.host() == "files" && (path.isEmpty || path == "/"))
        guard isFiles else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let id = query.first(where: { $0.name == "document" })?.value.flatMap(Int.init) {
            self = .document(id)
        } else {
            self = .folder(query.first(where: { $0.name == "folder" })?.value.flatMap(Int.init))
        }
    }
}

/// One window's way through the library: the stack, the iPad's and the Mac's sidebar, Back
/// and Forward, and the row to select when a folder shows (docs/mac.md § The Mac shell).
@MainActor
@Observable
final class FilesNavigation {
    enum SidebarItem: Hashable {
        case folder(Int?)
        case agent
        case trash
    }

    struct PendingSelection: Equatable {
        let folder: Int?
        let item: LibraryItem
        /// Its name opens for editing: the folder's own Rename, from its title menu.
        var renames = false
    }

    var path: [FilesRoute] = []
    /// The sidebar's selection on an iPad and the Mac; the root of the stack.
    var sidebar: SidebarItem? = .folder(nil)
    /// Whether the stack's root is the top folder (an iPhone) or the sidebar's pick.
    var isCompact = true
    /// What Back left, for Forward.
    private(set) var forwardRoutes: [FilesRoute] = []
    /// A row the folder selects once it shows: the folder just left, a revealed document.
    var pendingSelection: PendingSelection?

    func open(_ route: FilesRoute) {
        path.append(route)
        forwardRoutes = []
    }

    var canGoBack: Bool { !path.isEmpty }
    var canGoForward: Bool { !forwardRoutes.isEmpty }

    func back() {
        guard let last = path.popLast() else { return }
        forwardRoutes.append(last)
    }

    func forward() {
        guard let next = forwardRoutes.popLast() else { return }
        path.append(next)
    }

    /// The folder the stack's root shows; `.some(nil)` the top, nil when the root is not a
    /// folder (the Agent, the Trash).
    var rootFolder: Int?? {
        if isCompact {
            return .some(nil)
        }
        if case .folder(let id) = sidebar {
            return .some(id)
        }
        return nil
    }

    /// The folder the window shows: the top of the stack when it is a folder, else the root.
    var currentFolder: Int?? {
        switch path.last {
        case .folder(let id): .some(id)
        case nil: rootFolder
        default: nil
        }
    }

    /// Shows `folder` (nil the top) from the root, its folders above it on the stack on an
    /// iPhone, and selects `selecting` there.
    func show(folder: Int?, selecting: LibraryItem? = nil, in library: LibraryModel) {
        forwardRoutes = []
        if isCompact {
            path = Self.chain(to: folder, in: library).map(FilesRoute.folder)
        } else {
            sidebar = .folder(folder)
            path = []
        }
        pendingSelection = selecting.map { PendingSelection(folder: folder, item: $0) }
    }

    /// Esc and ⌘↑: the folder above, with the folder just left selected. A step back when
    /// the stack came down from there, else the folder shown from the root.
    func up(from folderID: Int, in library: LibraryModel, renaming: Bool = false) {
        guard let current = library.folder(folderID) else { return }
        let parent = current.parentID
        if path.last == .folder(folderID) {
            let below: Int??
            if path.count >= 2, case .folder(let id) = path[path.count - 2] {
                below = .some(id)
            } else if path.count == 1 {
                below = rootFolder
            } else {
                below = nil
            }
            if below == .some(parent) {
                path.removeLast()
                forwardRoutes = []
                pendingSelection = PendingSelection(folder: parent, item: .folder(folderID), renames: renaming)
                return
            }
        }
        show(folder: parent, selecting: .folder(folderID), in: library)
        pendingSelection?.renames = renaming
    }

    /// The folder ids from the top down to `folder`, both but the top included.
    static func chain(to folder: Int?, in library: LibraryModel) -> [Int] {
        var chain: [Int] = []
        var current = folder
        while let id = current, !chain.contains(id), let row = library.folder(id) {
            chain.insert(id, at: 0)
            current = row.parentID
        }
        return chain
    }
}
