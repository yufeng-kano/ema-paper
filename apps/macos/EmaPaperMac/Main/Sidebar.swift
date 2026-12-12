import SwiftUI

/// The source list (docs/mac.md § Windows and menus): the action rows, the library with the
/// folder tree, Recently Deleted, the recent documents, and the account row at its foot. Its
/// folders and the Trash take rows dropped on them, and files from Finder; a drag held over
/// a folder opens it.
struct Sidebar: View {
    @Environment(AppModel.self) private var app
    let library: LibraryModel
    let state: WindowState
    @State private var importing = false

    /// Where a new document or an upload from the action rows goes: the open folder, else
    /// All Files.
    private var folderHere: Int? {
        if case .folder(let id) = state.place { id } else { nil }
    }

    var body: some View {
        List(selection: Binding(
            get: { state.sidebarSelection },
            set: { item in
                switch item {
                case .folder(let id): state.go(.folder(id))
                case .trash: state.go(.trash)
                case .document(let id): state.go(.document(id))
                case nil: break
                }
            }
        )) {
            Section {
                SidebarAction(title: "files.new_document", symbol: "square.and.pencil") {
                    let folder = folderHere
                    state.go(.folder(folder))
                    Task { _ = await library.newDocument(in: folder) }
                }
                SidebarAction(title: "menu.upload", symbol: "square.and.arrow.up") { importing = true }
                SidebarAction(title: "sidebar.search", symbol: "magnifyingglass") { state.showsSearch = true }
            }
            Section("sidebar.library") {
                Label("files.all_files", systemImage: "folder")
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
                Label("trash.title", systemImage: "trash")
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
            let recent = app.recentDocuments.compactMap { library.document($0) }
            if !recent.isEmpty {
                Section("sidebar.recent") {
                    ForEach(recent) { document in
                        Label(document.name, systemImage: FileRow.symbol(of: document))
                            .lineLimit(1)
                            .help(document.path)
                            .tag(SidebarItem.document(document.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AccountRow()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            state.upload(PickedFile.copies(of: urls), into: folderHere, app: app, library: library)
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

/// An action row at the sidebar's top: it acts, and selects nothing.
private struct SidebarAction: View {
    let title: LocalizedStringKey
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The account row at the sidebar's foot: the avatar, the name and the plan, whose menu
/// holds the address, Usage, Settings… and Sign Out (docs/mac.md § Windows and menus). No
/// *Upgrade*: the app offers no purchase.
private struct AccountRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings

    /// The account's name; without one, the address before its `@`, the whole address being
    /// in the menu.
    private var name: String {
        guard let user = app.me?.user else { return "" }
        if let name = user.name, !name.isEmpty {
            return name
        }
        return String(user.email.prefix { $0 != "@" })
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
            HStack(spacing: 9) {
                avatar
                HStack(spacing: 0) {
                    Text(verbatim: name)
                        .font(.system(size: 13, weight: .medium))
                        .truncationMode(.tail)
                    if let plan = app.me?.plan {
                        Text(verbatim: " · " + (plan == "free" ? String(localized: "settings.usage.free") : plan.localizedCapitalized))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
                .lineLimit(1)
                // All the row the avatar and the chevron leave, the name cut short last.
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .rowHover()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .accessibilityLabel(Text("account.title"))
    }

    /// The account's initial on a chip.
    private var avatar: some View {
        Text(verbatim: String(name.prefix(1)).uppercased())
            .font(.system(size: 12, weight: .semibold))
            .frame(width: 26, height: 26)
            .background(Color.chip, in: Circle())
    }
}
