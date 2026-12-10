import SwiftUI

/// The source list (docs/mac.md § Windows and menus): Files with the folder tree under it,
/// Recently Deleted, and the account row at its foot. Its folders and the Trash take rows
/// dropped on them, and files from Finder; a drag held over a folder opens it.
struct Sidebar: View {
    @Environment(AppModel.self) private var app
    let library: LibraryModel
    let state: WindowState

    var body: some View {
        List(selection: Binding(
            get: { state.sidebarSelection },
            set: { item in
                switch item {
                case .folder(let id): state.go(.folder(id))
                case .trash: state.go(.trash)
                case nil: break
                }
            }
        )) {
            Section {
                Label("files.title", systemImage: "folder")
                    .tag(SidebarItem.folder(nil))
                    .dropDestination(for: LibraryDrop.self) { drops, _ in drop(drops, into: nil) } isTargeted: {
                        state.springLoad(nil, targeted: $0)
                    }
                OutlineGroup(FolderNode.tree(library.library?.folders ?? [], parent: nil), children: \.children) { node in
                    Label(node.folder.name, systemImage: "folder")
                        .tag(SidebarItem.folder(node.id))
                        .dropDestination(for: LibraryDrop.self) { drops, _ in drop(drops, into: node.id) } isTargeted: {
                            state.springLoad(node.id, targeted: $0)
                        }
                }
            }
            Section {
                Label {
                    Text("trash.title")
                } icon: {
                    Image(systemName: "trash")
                }
                .badge(library.trash.count)
                .tag(SidebarItem.trash)
                .dropDestination(for: LibraryDrop.self) { drops, _ in
                    let items = drops.flatMap { drop -> [LibraryItem] in
                        if case .items(let items) = drop { items } else { [] }
                    }
                    guard !items.isEmpty else { return false }
                    Task {
                        await library.trash(items)
                        await library.loadTrash()
                    }
                    return true
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AccountRow()
        }
    }

    /// Rows dropped on a folder move there; files from Finder upload there.
    private func drop(_ drops: [LibraryDrop], into folder: Int?) -> Bool {
        var items: [LibraryItem] = []
        var files: [PickedFile] = []
        for drop in drops {
            switch drop {
            case .items(let dropped): items += dropped
            case .file(let file): files.append(file)
            }
        }
        if !items.isEmpty {
            Task { await library.move(items, to: folder) }
        }
        if !files.isEmpty {
            state.upload(files, into: folder, app: app, library: library)
        }
        return !items.isEmpty || !files.isEmpty
    }
}

/// The account row at the sidebar's foot: the avatar and the name, whose menu holds the
/// address, Usage, Settings… and Sign Out (docs/mac.md § Windows and menus). No *Upgrade*:
/// the app offers no purchase.
private struct AccountRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings

    private var name: String {
        app.me.map { $0.user.name?.isEmpty == false ? $0.user.name! : $0.user.email } ?? ""
    }

    var body: some View {
        Menu {
            if let email = app.me?.user.email {
                Text(verbatim: email)
            }
            Divider()
            Button("account.usage") {
                SettingsTab.requested = .usage
                openSettings()
            }
            Button("menu.settings") {
                SettingsTab.requested = .general
                openSettings()
            }
            Divider()
            Button("account.sign_out") {
                Task { await app.signOut() }
            }
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: String(name.prefix(1)).uppercased())
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Color.secondary, in: Circle())
                Text(verbatim: name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .accessibilityLabel(Text("account.title"))
    }
}
