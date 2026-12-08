import SwiftUI
import UniformTypeIdentifiers

/// Where the Files screen can go.
enum FilesRoute: Hashable {
    case folder(Int)
    case document(Int)
    case trash
}

/// The Files library: tabs for Files, the Agent and the account on an iPhone, the folder
/// tree in the sidebar on an iPad (docs/ios.md § Screens, *Files*).
struct FilesView: View {
    let library: LibraryModel
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [FilesRoute] = []
    /// The sidebar's selection on an iPad; nil is the top of the library.
    @State private var sidebar: SidebarItem? = .folder(nil)

    enum SidebarItem: Hashable {
        case folder(Int?)
        case agent
        case trash
        case account
    }

    var body: some View {
        @Bindable var library = library
        Group {
            if sizeClass == .compact {
                TabView {
                    Tab("files.title", systemImage: "folder") {
                        NavigationStack(path: $path) {
                            FolderView(library: library, folderID: nil, open: { path.append($0) })
                                .navigationDestination(for: FilesRoute.self, destination: destination)
                        }
                        .modifier(LibraryNotices(library: library))
                    }
                    Tab("agent.title", systemImage: "sparkles") {
                        AgentListView(library: library).modifier(LibraryNotices(library: library))
                    }
                    Tab("account.title", systemImage: "person.crop.circle") {
                        NavigationStack { AccountView() }.modifier(LibraryNotices(library: library))
                    }
                }
                .tabBarMinimizeBehavior(.onScrollDown)
            } else {
                NavigationSplitView {
                    List(selection: $sidebar) {
                        Label("files.title", systemImage: "tray.full").tag(SidebarItem.folder(nil))
                        OutlineGroup(FolderNode.tree(library.library?.folders ?? [], parent: nil), children: \.children) { node in
                            Label(node.folder.name, systemImage: "folder").tag(SidebarItem.folder(node.folder.id))
                        }
                        Section {
                            Label("agent.title", systemImage: "sparkles").tag(SidebarItem.agent)
                            Label("trash.title", systemImage: "trash").tag(SidebarItem.trash)
                            Label("account.title", systemImage: "person.crop.circle").tag(SidebarItem.account)
                        }
                    }
                    .navigationTitle("app.name")
                } detail: {
                    if sidebar == .agent {
                        // The conversations have a stack of their own.
                        AgentListView(library: library)
                    } else {
                        NavigationStack(path: $path) {
                            Group {
                                switch sidebar {
                                case .trash: TrashView(library: library)
                                case .account: AccountView()
                                case .folder(let id): FolderView(library: library, folderID: id, open: { path.append($0) })
                                case .agent, nil: FolderView(library: library, folderID: nil, open: { path.append($0) })
                                }
                            }
                            .navigationDestination(for: FilesRoute.self, destination: destination)
                        }
                    }
                }
                .onChange(of: sidebar) { path = [] }
                .modifier(LibraryNotices(library: library))
            }
        }
        // The account is read when the app comes to the front, and again until it answers.
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            await app.loadMeUntilAnswered()
        }
        .alert("error.title", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button("action.ok", role: .cancel) {}
        } message: {
            Text(library.error ?? "")
        }
        // The library is read again every 2 s while any document is queued or running, and
        // only while the app shows.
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
        case .folder(let id): FolderView(library: library, folderID: id, open: { path.append($0) })
        case .document(let id): DocumentView(library: library, documentID: id, open: { path.append($0) })
        case .trash: TrashView(library: library)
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

/// What the library has to say over any screen: why the account is not read yet, and the
/// offer to take the last change back. Inside a tab it stands above the tab bar.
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
                    if let offer = library.undoOffer {
                        UndoBanner(library: library, offer: offer)
                    }
                }
            }
    }
}

/// One folder's rows, with the toolbar's New Folder, Upload and Agent.
struct FolderView: View {
    let library: LibraryModel
    let folderID: Int?
    /// Pushes a folder or a document.
    let open: (FilesRoute) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.undoManager) private var undoManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var source: FileSource?
    @State private var showsNewFolder = false
    @State private var renaming: Renaming?
    /// The name typed in the New Folder and Rename alerts, apart from what presents them:
    /// dismissing an alert never empties it before its button reads it.
    @State private var typedName = ""
    @State private var placing: Placing?
    @State private var showsAgent = false
    @State private var query = ""
    /// A file picked before the reader agreed to the AI notice, uploaded once they have.
    @State private var heldUpload: PickedFile?
    @State private var showsAIConsent = false

    struct Renaming: Identifiable {
        let path: String
        let name: String
        var id: String { path }
    }

    /// A move or a copy waiting for its destination.
    struct Placing: Identifiable {
        let tool: String
        let path: String
        var id: String { tool + path }
    }

    private var folderPath: String { library.folder(folderID)?.path ?? "" }

    var body: some View {
        // A search is over the whole library, by name, from what is already read.
        let folders = query.isEmpty
            ? library.folders(in: folderID)
            : (library.library?.folders ?? []).filter { $0.name.localizedStandardContains(query) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let documents = query.isEmpty
            ? library.documents(in: folderID)
            : (library.library?.documents ?? []).filter { $0.name.localizedStandardContains(query) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        List {
            Section {
                ForEach(folders) { folder in
                    NavigationLink(value: FilesRoute.folder(folder.id)) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.name)
                                Text("files.items \(library.folders(in: folder.id).count + library.documents(in: folder.id).count)")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "folder.fill")
                                .font(.title)
                                .foregroundStyle(.blue.gradient)
                        }
                    }
                    .modifier(ItemActions(path: folder.path, name: folder.name, renaming: $renaming, placing: $placing, trash: trash))
                }
                ForEach(documents) { document in
                    // A parse opens once every page is done: until then its row and its
                    // progress are what there is to see, as on the web (docs/ios.md § Screens).
                    Group {
                        if document.isParsing {
                            DocumentRow(document: document)
                        } else {
                            NavigationLink(value: FilesRoute.document(document.id)) {
                                DocumentRow(document: document)
                            }
                        }
                    }
                    .modifier(ItemActions(path: document.path, name: document.name, renaming: $renaming, placing: $placing, trash: trash))
                }
            }
            .listSectionSeparator(.hidden, edges: .top)
            if !folders.isEmpty || !documents.isEmpty {
                Text("files.items \(folders.count + documents.count)")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .listRowSeparator(.hidden)
            } else if library.library != nil {
                // A row, not an overlay: the top folder's Trash row stays under it.
                Group {
                    if query.isEmpty {
                        ContentUnavailableView("files.empty", systemImage: "tray", description: Text("files.empty.hint"))
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
                .frame(minHeight: 360)
                .listRowSeparator(.hidden)
            }
            // The Trash, under the top folder as Files has Recently Deleted under Browse:
            // not one of its rows, so not counted with them and not in a search.
            if folderID == nil, query.isEmpty, library.library != nil {
                Section {
                    NavigationLink(value: FilesRoute.trash) {
                        Label("trash.title", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if library.library == nil {
                ProgressView()
            }
        }
        // Always under the bar, as Files has it.
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "files.search")
        .navigationTitle(library.folder(folderID).map { Text($0.name) } ?? Text("files.title"))
        // As Files has a folder: its name in the bar, the search field under it.
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await library.load()
            if app.me == nil {
                await app.loadMe()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                // The top folder's Agent is the tab beside it on an iPhone.
                if folderID != nil || sizeClass != .compact {
                    Button("agent.title", systemImage: "sparkles") { showsAgent.toggle() }
                }
                Menu("files.add", systemImage: "plus") {
                    Button("files.new_folder", systemImage: "folder.badge.plus") { typedName = ""; showsNewFolder = true }
                    Section("files.upload") {
                        FileSourceButtons(source: $source)
                    }
                    .disabled(app.me == nil)
                }
            }
            if let folder = library.folder(folderID) {
                ToolbarTitleMenu {
                    Button("action.rename", systemImage: "pencil") { renaming = .init(path: folder.path, name: folder.name) }
                    Button("files.new_folder", systemImage: "folder.badge.plus") { typedName = ""; showsNewFolder = true }
                }
            }
            if library.uploading > 0 {
                ToolbarItem(placement: .status) {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("files.uploading")
                    }
                    .font(.footnote)
                }
            }
        }
        .filePickers(
            source: $source,
            contentTypes: uploadTypes,
            onPick: { picked in
                guard let limits = app.me?.limits else { return }
                // A parse sends the file to a model: nothing goes before the reader agreed.
                guard app.hasAIConsent else {
                    heldUpload = picked
                    showsAIConsent = true
                    return
                }
                Task { await library.upload(picked, folderPath: folderPath, limits: limits) }
            },
            onError: { library.error = $0 }
        )
        .sheet(isPresented: $showsAIConsent, onDismiss: {
            if app.hasAIConsent, let heldUpload, let limits = app.me?.limits {
                Task { await library.upload(heldUpload, folderPath: folderPath, limits: limits) }
            }
            heldUpload = nil
        }) {
            AIConsentSheet()
        }
        .alert("files.new_folder", isPresented: $showsNewFolder) {
            TextField("files.name", text: $typedName)
            Button("action.cancel", role: .cancel) {}
            Button("action.create") {
                let name = typedName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                run("new_folder", ["path": .string(folderPath.isEmpty ? name : "\(folderPath)/\(name)")])
            }
        }
        .alert("action.rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { item in
            TextField("files.name", text: $typedName)
            Button("action.cancel", role: .cancel) {}
            Button("action.rename") {
                let name = typedName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                run("rename", ["path": .string(item.path), "name": .string(name)])
            }
        }
        // The alert opens on the item's own name.
        .onChange(of: renaming?.path) {
            if let renaming {
                typedName = renaming.name
            }
        }
        .sheet(item: $placing) { item in
            FolderPicker(library: library, title: item.tool == "move" ? "action.move" : "action.copy") { destination in
                run(item.tool, ["paths": .array([.string(item.path)]), "to": .string(destination)])
            }
        }
        .modifier(AgentPresentation(isPresented: $showsAgent) { isSheet in
            AgentView(
                scope: .library(folderID: folderID), selection: nil,
                onChange: { Task { await library.load() } },
                onOpen: { showsAgent = false; open($0) },
                onClose: { showsAgent = false },
                isSheet: isSheet
            )
        })
    }

    /// The types the server parses, as the system names them: `limits` without markdown.
    private var uploadTypes: [UTType] {
        guard let limits = app.me?.limits else { return [] }
        return Set(limits.acceptedMediaTypes).subtracting(limits.markdownMediaTypes).compactMap { UTType(mimeType: $0) }
    }

    private func trash(_ path: String) {
        run("trash", ["paths": .array([.string(path)])])
    }

    /// Runs one organizing route and registers its undo record for shake to undo.
    private func run(_ tool: String, _ body: [String: JSONValue]) {
        Task {
            await library.organize(tool, body)
            guard let offer = library.undoOffer else { return }
            undoManager?.registerUndo(withTarget: library) { library in
                Task { await library.undo(offer.step) }
            }
            undoManager?.setActionName(String(localized: offer.title))
        }
    }
}

/// A document's row: its name, kind, pages and state.
private struct DocumentRow: View {
    let document: Library.Document

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(document.name)
                HStack(spacing: 6) {
                    if let createdAt = document.createdAt {
                        Text(createdAt, format: .dateTime.year().month(.defaultDigits).day())
                    }
                    kind
                    if let pages = document.pageCount {
                        Text("files.pages \(pages)")
                    }
                    switch document.status {
                    case "queued": Text("files.state.queued")
                    case "running":
                        if let progress = document.progress {
                            if progress.done < progress.total {
                                Text("files.state.progress \(progress.done) \(progress.total)")
                            } else {
                                Text("files.state.checking")
                            }
                        } else {
                            Text("files.state.running")
                        }
                    case "failed": Text("files.state.failed").foregroundStyle(.red)
                    default: EmptyView()
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                if let progress = document.progress {
                    ProgressView(value: Double(progress.done), total: Double(progress.total))
                        .padding(.top, 4)
                }
            }
        } icon: {
            if document.isParsing {
                ProgressView()
            } else {
                // The folders are the blue ones.
                Image(systemName: icon)
                    .font(.title)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// What a kept file is, by the media type the server gives, else by its name's extension.
    private var fileType: UTType? {
        guard document.kind == "file" else { return nil }
        return document.mediaType.flatMap { UTType(mimeType: $0) } ?? UTType(filenameExtension: (document.name as NSString).pathExtension)
    }

    private var icon: String {
        switch document.kind {
        case "image": return "photo"
        case "file":
            guard let fileType else { return "doc" }
            return if fileType.conforms(to: .image) { "photo" }
                else if fileType.conforms(to: .movie) { "film" }
                else if fileType.conforms(to: .audio) { "waveform" }
                else if fileType.conforms(to: .archive) { "doc.zipper" }
                else { "doc" }
        default: return "doc.text"
        }
    }

    private var kind: Text {
        switch document.kind {
        case "pdf": Text("files.kind.pdf")
        case "image": Text("files.kind.image")
        case "markdown": Text("files.kind.markdown")
        // The system's own name for the type, in the reader's language.
        default: fileType?.localizedDescription.map { Text(verbatim: $0) } ?? Text("files.kind.file")
        }
    }
}

/// Rename, Move, Copy and Move to Trash, on a swipe and in the context menu.
private struct ItemActions: ViewModifier {
    let path: String
    let name: String
    @Binding var renaming: FolderView.Renaming?
    @Binding var placing: FolderView.Placing?
    let trash: (String) -> Void

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .trailing) {
                Button("action.trash", systemImage: "trash", role: .destructive) { trash(path) }
                Button("action.move", systemImage: "folder") { placing = .init(tool: "move", path: path) }
                Button("action.rename", systemImage: "pencil") { renaming = .init(path: path, name: name) }
            }
            .contextMenu {
                Button("action.rename", systemImage: "pencil") { renaming = .init(path: path, name: name) }
                Button("action.move", systemImage: "folder") { placing = .init(tool: "move", path: path) }
                Button("action.copy", systemImage: "doc.on.doc") { placing = .init(tool: "copy", path: path) }
                Button("action.trash", systemImage: "trash", role: .destructive) { trash(path) }
            }
    }
}

/// Picks the folder a move or a copy goes to; `/` is the top.
private struct FolderPicker: View {
    let library: LibraryModel
    let title: LocalizedStringKey
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Button {
                    onPick("/")
                    dismiss()
                } label: {
                    Label("files.title", systemImage: "tray.full")
                }
                ForEach((library.library?.folders ?? []).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) { folder in
                    Button {
                        onPick(folder.path)
                        dismiss()
                    } label: {
                        Label(folder.path, systemImage: "folder")
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.cancel") { dismiss() }
                }
            }
        }
    }
}

/// An organizing answer's undo, offered once.
private struct UndoBanner: View {
    let library: LibraryModel
    let offer: LibraryModel.UndoOffer
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        HStack {
            Text(offer.title)
                .font(.footnote)
                .lineLimit(2)
            Spacer()
            Button("action.undo") {
                undoManager?.removeAllActions(withTarget: library)
                Task { await library.undo(offer.step) }
            }
            .buttonStyle(.bordered)
            Button("action.dismiss", systemImage: "xmark") { library.undoOffer = nil }
                .labelStyle(.iconOnly)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
        .task(id: offer.id) {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled, library.undoOffer?.id == offer.id {
                library.undoOffer = nil
            }
        }
    }
}

/// The Trash: each item trashed on its own, with Put Back.
struct TrashView: View {
    let library: LibraryModel
    @Environment(AppModel.self) private var app

    var body: some View {
        List(library.trash) { item in
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                    Text(item.path)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(item.trashedAt, format: .relative(presentation: .named))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                if item.kind == "folder" {
                    Image(systemName: "folder.fill").font(.title).foregroundStyle(.blue.gradient)
                } else {
                    Image(systemName: "doc.text").font(.title).foregroundStyle(.secondary)
                }
            }
            .swipeActions(edge: .trailing) {
                Button("trash.put_back", systemImage: "arrow.uturn.backward") {
                    Task { await library.organize("put_back", ["paths": .array([.string(item.path)])]) }
                }
                .tint(.accentColor)
            }
            .contextMenu {
                Button("trash.put_back", systemImage: "arrow.uturn.backward") {
                    Task { await library.organize("put_back", ["paths": .array([.string(item.path)])]) }
                }
            }
            .listSectionSeparator(.hidden, edges: .top)
        }
        .overlay {
            if library.trash.isEmpty {
                ContentUnavailableView("trash.empty", systemImage: "trash", description: Text("trash.empty.hint"))
            }
        }
        .safeAreaInset(edge: .bottom) {
            // How long an item is kept is the server's to say; 0 is for ever.
            if !library.trash.isEmpty, let days = app.me?.limits.trashRetentionDays, days > 0 {
                Text("trash.retention \(days)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
        .listStyle(.plain)
        .navigationTitle("trash.title")
        .navigationBarTitleDisplayMode(.inline)
        .task { await library.loadTrash() }
        .refreshable { await library.loadTrash() }
    }
}
