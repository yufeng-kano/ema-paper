import SwiftUI
import UniformTypeIdentifiers

/// The Files library: tabs for Files, the Agent and Settings on an iPhone, the folder tree in
/// the sidebar on an iPad and the Mac (docs/ios.md § Screens, *Files*; docs/mac.md § The Mac
/// shell).
struct FilesView: View {
    let library: LibraryModel
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @State private var navigation = FilesNavigation()
    @State private var tab: FilesTab = .files
    @State private var showsSettings = false
    /// The folder the window showed, kept with the scene so the app opens where it was left.
    @SceneStorage("files.folder") private var storedFolder: Int?
    @State private var restored = false

    enum FilesTab: Hashable {
        case files, agent, settings
    }

    var body: some View {
        @Bindable var navigation = navigation
        Group {
            if sizeClass == .compact {
                TabView(selection: $tab) {
                    Tab("files.title", systemImage: "folder", value: FilesTab.files) {
                        NavigationStack(path: $navigation.path) {
                            FolderView(library: library, folderID: nil, open: { navigation.open($0) })
                                .navigationDestination(for: FilesRoute.self, destination: destination)
                        }
                        // The Files tab's way through the library; the Agent tab has its own.
                        .environment(navigation)
                        .modifier(LibraryNotices(library: library))
                    }
                    Tab("agent.title", systemImage: "sparkles", value: FilesTab.agent) {
                        AgentListView(library: library).modifier(LibraryNotices(library: library))
                    }
                    Tab("settings.title", systemImage: "gear", value: FilesTab.settings) {
                        SettingsView()
                    }
                }
                .tabBarMinimizeBehavior(.onScrollDown)
            } else {
                NavigationSplitView {
                    Sidebar(library: library, navigation: navigation, openSettings: { openSettings() })
                } detail: {
                    if navigation.sidebar == .agent {
                        // The conversations have a stack of their own.
                        AgentListView(library: library)
                    } else {
                        NavigationStack(path: $navigation.path) {
                            Group {
                                switch navigation.sidebar {
                                case .trash: TrashView(library: library)
                                case .folder(let id): FolderView(library: library, folderID: id, open: { navigation.open($0) })
                                case .agent, nil: FolderView(library: library, folderID: nil, open: { navigation.open($0) })
                                }
                            }
                            .navigationDestination(for: FilesRoute.self, destination: destination)
                        }
                        .environment(navigation)
                    }
                }
                .onChange(of: navigation.sidebar) { navigation.path = [] }
                .modifier(LibraryNotices(library: library))
            }
        }
        .onChange(of: sizeClass, initial: true) { navigation.isCompact = sizeClass == .compact }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .commandTarget([.newChat, .back, .forward, .settings, .refresh], isEnabled: { command in
            switch command {
            case .back: navigation.canGoBack
            case .forward: navigation.canGoForward
            default: true
            }
        }, perform: { command in
            switch command {
            case .newChat:
                if sizeClass == .compact {
                    tab = .agent
                } else {
                    navigation.sidebar = .agent
                }
            case .back: navigation.back()
            case .forward: navigation.forward()
            case .settings: openSettings()
            case .refresh: Task { await library.load() }
            default: break
            }
        })
        // The library's steps go on the window's undo manager: the Edit menu, ⌘Z and shake.
        .task(id: undoManager.map(ObjectIdentifier.init)) { library.undoManager = undoManager }
        .onDisappear { undoManager?.removeAllActions(withTarget: library) }
        // `/files?folder=…` and `/files?document=…` from outside the app.
        .onOpenURL { url in
            if let address = FilesAddress(url) {
                go(to: address)
            }
        }
        // The folder last shown, once the library is there to show it.
        .onChange(of: library.library != nil, initial: true) {
            guard !restored, library.library != nil else { return }
            restored = true
            if let id = storedFolder, library.folder(id) != nil {
                navigation.show(folder: id, in: library)
            }
        }
        .onChange(of: navigation.currentFolder) {
            if let folder = navigation.currentFolder {
                storedFolder = folder
            }
        }
        // The account is read when the app comes to the front, and again until it answers.
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            await app.loadMeUntilAnswered()
        }
        // The library is read again every 2 s while any parse or re-convert is on its way,
        // and only while the app shows.
        .task(id: PollKey(parsing: library.isParsing, active: scenePhase == .active)) {
            guard scenePhase == .active else { return }
            await library.load()
            while library.isParsing, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await library.load()
            }
        }
    }

    private struct PollKey: Equatable {
        let parsing: Bool
        let active: Bool
    }

    @ViewBuilder
    private func destination(_ route: FilesRoute) -> some View {
        switch route {
        case .folder(let id): FolderView(library: library, folderID: id, open: { navigation.open($0) })
        case .document(let id): DocumentView(library: library, documentID: id, open: { navigation.open($0) })
        case .trash: TrashView(library: library)
        }
    }

    /// The settings window on the Mac, a sheet on an iPad, the tab on an iPhone.
    private func openSettings() {
        #if targetEnvironment(macCatalyst)
        openWindow(id: "settings")
        #else
        if sizeClass == .compact {
            tab = .settings
        } else {
            showsSettings = true
        }
        #endif
    }

    /// Opens an address: a folder, or a document's folder with its row selected. An id the
    /// library does not hold opens the top level.
    private func go(to address: FilesAddress) {
        tab = .files
        switch address {
        case .folder(let id):
            navigation.show(folder: id.flatMap { library.folder($0) == nil ? nil : $0 }, in: library)
        case .document(let id):
            if let document = library.document(id) {
                navigation.show(folder: document.folderID, selecting: .document(id), in: library)
            } else {
                navigation.show(folder: nil, in: library)
            }
        }
    }
}

/// The sidebar of an iPad and the Mac: the top folder, the folder tree, the Agent, the Trash
/// and Settings. Its folders and its Trash take rows dropped on them.
private struct Sidebar: View {
    let library: LibraryModel
    @Bindable var navigation: FilesNavigation
    let openSettings: @MainActor () -> Void

    var body: some View {
        List(selection: $navigation.sidebar) {
            Label("files.title", systemImage: "tray.full")
                .tag(FilesNavigation.SidebarItem.folder(nil))
                .dropDestination(for: LibraryDrop.self) { drops, _ in return move(drops, to: nil) }
            OutlineGroup(FolderNode.tree(library.library?.folders ?? [], parent: nil), children: \.children) { node in
                Label(node.folder.name, systemImage: "folder")
                    .tag(FilesNavigation.SidebarItem.folder(node.folder.id))
                    .dropDestination(for: LibraryDrop.self) { drops, _ in return move(drops, to: node.folder.id) }
            }
            Section {
                Label("agent.title", systemImage: "sparkles").tag(FilesNavigation.SidebarItem.agent)
                Label("trash.title", systemImage: "trash")
                    .tag(FilesNavigation.SidebarItem.trash)
                    .dropDestination(for: LibraryDrop.self) { drops, _ in
                        let items = Self.items(drops)
                        guard !items.isEmpty else { return false }
                        Task { await library.trash(items) }
                        return true
                    }
                Button {
                    openSettings()
                } label: {
                    Label("settings.title", systemImage: "gear")
                }
            }
        }
        .navigationTitle("app.name")
    }

    /// Rows move; files dropped here are left to the list, which uploads them.
    private func move(_ drops: [LibraryDrop], to folder: Int?) -> Bool {
        let items = Self.items(drops)
        guard !items.isEmpty else { return false }
        Task { await library.move(items, to: folder) }
        return true
    }

    private static func items(_ drops: [LibraryDrop]) -> [LibraryItem] {
        drops.flatMap { drop -> [LibraryItem] in
            if case .items(let items) = drop { items } else { [] }
        }
    }
}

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

/// What the library has to say over any screen: why the account is not read yet, a failure,
/// and the status note with its Undo (docs/ios.md § Screens, *Files*). Inside a tab it stands
/// above the tab bar.
private struct LibraryNotices: ViewModifier {
    let library: LibraryModel
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    // Upload, attachments and the selection wait for `GET /api/me`: its failure
                    // shows here, where they are missing, while it is tried again.
                    if app.me == nil, let error = app.error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                            .padding(.horizontal)
                    }
                    if let error = library.error {
                        ErrorBanner(text: error) { library.error = nil }
                    }
                    if let note = library.note {
                        StatusNote(library: library, note: note)
                    }
                }
            }
    }
}

/// A failure, closed by its own button or replaced by the next action's.
private struct ErrorBanner: View {
    let text: String
    let close: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .lineLimit(4)
                .foregroundStyle(.primary)
                .symbolRenderingMode(.multicolor)
            Spacer()
            Button("action.dismiss", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
    }
}

/// What was done, with Undo for 8 s, and for 2 s without.
private struct StatusNote: View {
    let library: LibraryModel
    let note: LibraryModel.Note

    var body: some View {
        HStack {
            Text(note.text)
                .font(.footnote)
                .lineLimit(2)
            Spacer()
            if note.undoable {
                Button("action.undo") { library.undoFromNote() }
                    .buttonStyle(.bordered)
            }
            Button("action.dismiss", systemImage: "xmark") { library.note = nil }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
        .task(id: note.id) {
            try? await Task.sleep(for: note.undoable ? .seconds(8) : .seconds(2))
            if !Task.isCancelled, library.note?.id == note.id {
                library.note = nil
            }
        }
    }
}
