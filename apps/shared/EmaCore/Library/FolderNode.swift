import Foundation

/// The folders as the sidebar's outline.
struct FolderNode: Identifiable {
    let folder: Library.Folder
    let children: [FolderNode]?
    var id: Int { folder.id }

    static func tree(_ folders: [Library.Folder], parent: Int?) -> [FolderNode] {
        folders
            .filter { $0.parentID == parent }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { folder in
                let children = tree(folders, parent: folder.id)
                return FolderNode(folder: folder, children: children.isEmpty ? nil : children)
            }
    }
}
