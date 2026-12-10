import SwiftUI
import UniformTypeIdentifiers

/// A folder list's own state: its selection, the row being renamed, what was typed.
@MainActor
@Observable
final class FolderState {
    var selection = RowSelection()
    var renaming: LibraryItem?
    var renameText = ""
    var renameSelection: TextSelection?
    var typeAhead = TypeAhead()
    /// A rename on its way: Return and leaving the field send it once.
    var committing = false
}

/// One folder's rows (docs/ios.md § Screens, *Files*): Finder's selection, menus that act on
/// it, the keys, copy and paste, drag and drop, uploads, and a parse's own actions.
struct FolderView: View {
    let library: LibraryModel
    let folderID: Int?
    /// Pushes a folder or a document.
    let open: (FilesRoute) -> Void
    @Environment(AppModel.self) private var app
    @Environment(FilesNavigation.self) private var navigation: FilesNavigation?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var state = FolderState()
    @State private var editMode: EditMode = .inactive
    @State private var source: FileSource?
    @State private var sheet: FolderSheet?
    @State private var showsAgent = false
    @State private var query = ""
    /// The folder row a drag is over.
    @State private var dropTarget: Int?
    /// An action that sends content to a model, held until the reader agreed to the AI
    /// notice.
    @State private var heldAction: (() -> Void)?
    @State private var showsAIConsent = false
    @State private var exportFile: URL?
    @FocusState private var renameFocused: Bool
    @FocusState private var searchFocused: Bool

    enum FolderSheet: Identifiable {
        case move([LibraryItem])
        case retry(Int)
        case reconvert(Int)
        case convert(Int)

        var id: String {
            switch self {
            case .move(let items): "move-\(items)"
            case .retry(let id): "retry-\(id)"
            case .reconvert(let id): "reconvert-\(id)"
            case .convert(let id): "convert-\(id)"
            }
        }
    }

    // MARK: Rows

    /// A search is over the whole library, by name, from what is already read.
    private var folders: [Library.Folder] {
        query.isEmpty
            ? library.folders(in: folderID)
            : (library.library?.folders ?? []).filter { $0.name.localizedStandardContains(query) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var documents: [Library.Document] {
        query.isEmpty
            ? library.documents(in: folderID)
            : (library.library?.documents ?? []).filter { $0.name.localizedStandardContains(query) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The rows in the order they show: folders, then documents.
    private var rows: [LibraryItem] {
        folders.map { .folder($0.id) } + documents.map { .document($0.id) }
    }

    private var pendingUploads: [PendingUpload] {
        query.isEmpty ? library.uploads.filter { $0.folderID == folderID } : []
    }

    private var selectionBinding: Binding<Set<LibraryItem>> {
        Binding(
            get: { state.selection.selected },
            set: { selected in
                let added = selected.subtracting(state.selection.selected)
                state.selection.selected = selected
                // The row clicked last is where a ⇧-click extends from.
                if added.count == 1 {
                    state.selection.anchor = added.first
                } else if selected.isEmpty {
                    state.selection.anchor = nil
                }
            }
        )
    }

    var body: some View {
        list
            .listStyle(.plain)
            .labelStyle(RowLabelStyle())
            .environment(\.editMode, $editMode)
            .overlay {
                if library.library == nil {
                    ProgressView()
                }
            }
            // Always under the bar, as Files has it.
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "files.search")
            .searchFocused($searchFocused)
            .navigationTitle(library.folder(folderID).map { Text($0.name) } ?? Text("files.title"))
            // As Files has a folder: its name in the bar, the search field under it.
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                await library.load()
                if app.me == nil {
                    await app.loadMe()
                }
            }
            .toolbar { toolbar }
            .filePickers(source: $source, contentTypes: [.data], onPicks: { upload($0, into: folderID) }, onError: { library.error = $0 })
            .sheet(isPresented: $showsAIConsent, onDismiss: {
                if app.hasAIConsent {
                    heldAction?()
                }
                heldAction = nil
            }) {
                AIConsentSheet()
            }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .move(let items):
                    FolderPicker(library: library, moving: items) { destination in
                        Task { await library.move(items, to: destination) }
                    }
                case .retry(let id): RetrySheet(library: library, documentID: id)
                case .reconvert(let id): ReconvertSheet(library: library, documentID: id)
                case .convert(let id): ConvertSheet(library: library, documentID: id)
                }
            }
            .fileMover(isPresented: Binding(get: { exportFile != nil }, set: { if !$0 { finishExport() } }), file: exportFile) { _ in
                finishExport()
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
            .commandTarget(
                [.newDocument, .newFolder, .upload, .copy, .paste, .selectAll, .moveHere, .find, .rename, .duplicate, .moveToTrash, .enclosingFolder, .open, .showAgent, .refresh],
                isEnabled: isEnabled, perform: perform
            )
            // What the list no longer shows leaves the selection.
            .onChange(of: rows) { state.selection.keep(only: rows) }
            // Rows an operation made: selected, and a new one's name opened for editing.
            .onChange(of: library.made, initial: true) { takeMade() }
            .onChange(of: rows) { takeMade() }
            // The folder just left, or a revealed document.
            .onChange(of: navigation?.pendingSelection, initial: true) { takePendingSelection() }
            .onChange(of: rows) { takePendingSelection() }
            // A single upload opens by itself once it can.
            .onChange(of: autoOpenKey, initial: true) { takeAutoOpen() }
    }

    private var list: some View {
        List(selection: selectionBinding) {
            Section {
                ForEach(folders) { folder in
                    let item = LibraryItem.folder(folder.id)
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            name(item, folder.name)
                            Text("files.items \(library.folders(in: folder.id).count + library.documents(in: folder.id).count)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "folder.fill")
                            .font(.title)
                            .foregroundStyle(.blue.gradient)
                    }
                    .tag(item)
                    .listRowBackground(dropTarget == folder.id ? Color.accentColor.opacity(0.2) : nil)
                    .draggable(drag(for: item))
                    .dropDestination(for: LibraryDrop.self) { drops, _ in
                        drop(drops, into: folder.id)
                    } isTargeted: { targeted in
                        if targeted {
                            dropTarget = folder.id
                        } else if dropTarget == folder.id {
                            dropTarget = nil
                        }
                    }
                    .modifier(SwipeActions(item: item, actions: self))
                }
                ForEach(documents) { document in
                    let item = LibraryItem.document(document.id)
                    DocumentRow(document: document) { name(item, document.name) }
                        .tag(item)
                        .draggable(drag(for: item))
                        .modifier(SwipeActions(item: item, actions: self))
                }
                ForEach(pendingUploads) { upload in
                    UploadRow(upload: upload)
                }
            }
            .listSectionSeparator(.hidden, edges: .top)
            footer
            // The Trash, under the top folder as Files has Recently Deleted under Browse:
            // not one of its rows, so not counted with them and not in a search.
            if folderID == nil, query.isEmpty, library.library != nil, sizeClass == .compact {
                Section {
                    Button {
                        open(.trash)
                    } label: {
                        Label("trash.title", systemImage: "trash")
                    }
                    .dropDestination(for: LibraryDrop.self) { drops, _ in
                        let items = drops.flatMap { drop -> [LibraryItem] in
                            if case .items(let items) = drop { items } else { [] }
                        }
                        guard !items.isEmpty else { return false }
                        Task { await library.trash(items) }
                        return true
                    }
                }
            }
        }
        .contextMenu(forSelectionType: LibraryItem.self) { items in
            if items.isEmpty {
                listMenu
            } else {
                rowMenu(items)
            }
        } primaryAction: { items in
            openItems(items)
        }
        // Files from Finder or another app upload into the open folder; rows move here.
        .dropDestination(for: LibraryDrop.self) { drops, _ in
            return drop(drops, into: folderID)
        }
        .onKeyPress(.return) {
            guard state.renaming == nil, state.selection.selected.count == 1, let item = state.selection.selected.first else { return .ignored }
            startRename(item)
            return .handled
        }
        .onKeyPress(.escape) {
            guard state.renaming == nil, let folderID, let navigation else { return .ignored }
            navigation.up(from: folderID, in: library)
            return .handled
        }
        .onKeyPress(.home) {
            state.selection.jump(toEnd: false, in: rows)
            return .handled
        }
        .onKeyPress(.end) {
            state.selection.jump(toEnd: true, in: rows)
            return .handled
        }
        // Typing a name's first letters selects the first row starting with them.
        .onKeyPress(characters: .alphanumerics.union(.punctuationCharacters), phases: .down) { press in
            guard state.renaming == nil, press.modifiers.subtracting(.shift).isEmpty else { return .ignored }
            let typed = state.typeAhead.type(press.characters)
            let named = folders.map { (LibraryItem.folder($0.id), $0.name) } + documents.map { (LibraryItem.document($0.id), $0.name) }
            if let match = TypeAhead.match(named.map { (item: $0.0, name: $0.1) }, prefix: typed) {
                state.selection.select([match])
            }
            return .handled
        }
    }

    @ViewBuilder
    private var footer: some View {
        if !rows.isEmpty {
            Group {
                if state.selection.selected.count > 1 {
                    Text("files.selected_count \(state.selection.selected.count) \(rows.count)")
                } else {
                    Text("files.items \(rows.count)")
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .listRowSeparator(.hidden)
        } else if library.library != nil, pendingUploads.isEmpty {
            // A state, not a tutorial: it says the folder is empty and stops there.
            Group {
                if query.isEmpty {
                    let title: LocalizedStringKey = folderID == nil ? "files.empty" : "files.empty_folder"
                    ContentUnavailableView(title, systemImage: "tray")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
            .frame(minHeight: 360)
            .listRowSeparator(.hidden)
        }
    }

    /// A row's name, or the field that renames it in place.
    @ViewBuilder
    private func name(_ item: LibraryItem, _ text: String) -> some View {
        if state.renaming == item {
            @Bindable var state = state
            TextField("files.name", text: $state.renameText, selection: $state.renameSelection)
                .focused($renameFocused)
                .onSubmit { commitRename() }
                .onKeyPress(.escape) {
                    cancelRename()
                    return .handled
                }
                // Leaving the field keeps the name, as Return does.
                .onChange(of: renameFocused) {
                    if !renameFocused, state.renaming == item {
                        commitRename()
                    }
                }
        } else {
            Text(text)
        }
    }

    // MARK: Toolbar and menus

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            // The top folder's Agent is the tab beside it on an iPhone.
            if folderID != nil || sizeClass != .compact {
                Button("agent.title", systemImage: "sparkles") { showsAgent.toggle() }
            }
            Menu("files.add", systemImage: "plus") {
                listMenu
            }
            #if !targetEnvironment(macCatalyst)
            // Taps pick rows while selecting; a tap opens otherwise.
            Button(editMode.isEditing ? LocalizedStringKey("action.done") : LocalizedStringKey("files.select")) {
                withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                if !editMode.isEditing {
                    state.selection.clear()
                }
            }
            #endif
        }
        if let folder = library.folder(folderID) {
            ToolbarTitleMenu {
                Button("action.rename", systemImage: "pencil") { navigation?.up(from: folder.id, in: library, renaming: true) }
                    .disabled(navigation == nil)
                Button("files.new_folder", systemImage: "folder.badge.plus") { newFolder() }
            }
        }
        if !library.uploads.isEmpty {
            ToolbarItem(placement: .status) {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("files.uploading")
                }
                .font(.footnote)
            }
        }
        if editMode.isEditing {
            ToolbarItemGroup(placement: .bottomBar) {
                let items = state.selection.ordered(in: rows)
                Button("files.move", systemImage: "folder") { sheet = .move(items) }
                    .disabled(items.isEmpty)
                Spacer()
                Button("action.copy", systemImage: "doc.on.doc") { library.copyToClipboard(items) }
                    .disabled(items.isEmpty)
                Spacer()
                Button("files.duplicate", systemImage: "plus.square.on.square") { duplicate(items) }
                    .disabled(items.isEmpty)
                Spacer()
                Button("action.trash", systemImage: "trash", role: .destructive) { trash(items) }
                    .disabled(items.isEmpty)
            }
        }
    }

    /// The list's own menu, on its empty space and in the toolbar's Add: what makes rows in
    /// the open folder.
    @ViewBuilder
    private var listMenu: some View {
        Section {
            Menu("menu.upload", systemImage: "square.and.arrow.up") {
                FileSourceButtons(source: $source)
            }
            .disabled(app.me == nil)
            Button("files.new_document", systemImage: "doc.badge.plus") { newDocument() }
            Button("files.new_folder", systemImage: "folder.badge.plus") { newFolder() }
        }
        .disabled(library.library == nil)
        let copied = library.clipboardItems.count
        if copied > 0 {
            Section {
                Button("files.paste \(copied)", systemImage: "doc.on.clipboard") { paste() }
                Button("files.move_here_count \(copied)", systemImage: "arrow.down.doc") { moveHere() }
            }
        }
    }

    /// A row's menu: the selection's, or the row's alone when it is outside the selection.
    @ViewBuilder
    private func rowMenu(_ targets: Set<LibraryItem>) -> some View {
        let items = rows.filter(targets.contains)
        if items.count == 1, let item = items.first {
            Section {
                switch item {
                case .folder:
                    Button("menu.open", systemImage: "folder") { openItems([item]) }
                    Button("action.rename", systemImage: "pencil") { startRename(item) }
                case .document(let id):
                    if let document = library.document(id) {
                        documentMenu(document)
                    }
                }
            }
        }
        Section {
            Button("action.copy", systemImage: "doc.on.doc") { library.copyToClipboard(items) }
            Button("files.duplicate", systemImage: "plus.square.on.square") { duplicate(items) }
            Button("files.move", systemImage: "folder") { sheet = .move(items) }
        }
        Section {
            Button("action.trash", systemImage: "trash", role: .destructive) { trash(items) }
        }
    }

    /// A document's own items, as the web's row menu has them (docs/web.md § Menus and file
    /// operations, § Parse states).
    @ViewBuilder
    private func documentMenu(_ document: Library.Document) -> some View {
        let item = LibraryItem.document(document.id)
        let failed = document.status == "failed"
        let openTitle: LocalizedStringKey = failed && document.original != false ? "files.open_original" : "menu.open"
        let retryTitle: LocalizedStringKey = (document.failedPages ?? 0) > 0 ? "files.retry_failed" : "files.retry_whole"
        Button(openTitle, systemImage: "doc.text") { openItems([item]) }
            .disabled(document.isParsing)
        Button("action.rename", systemImage: "pencil") { startRename(item) }
        if failed {
            Button(retryTitle, systemImage: "arrow.clockwise") {
                withConsent { sheet = .retry(document.id) }
            }
        }
        if let reconvert = document.reconvert, reconvert.status == "failed" {
            let reconvertRetryTitle: LocalizedStringKey = (reconvert.failedPages ?? 0) > 0 ? "files.retry_failed" : "files.retry_whole"
            Button(reconvertRetryTitle, systemImage: "arrow.clockwise") {
                withConsent { sheet = .retry(document.id) }
            }
            Button("files.dismiss_reconvert", systemImage: "xmark.circle") {
                Task { await library.dismissReconvert(document.id) }
            }
        }
        if document.status == "succeeded", !document.isReconverting, document.original != false {
            Button("files.reconvert", systemImage: "arrow.triangle.2.circlepath") {
                withConsent { sheet = .reconvert(document.id) }
            }
        }
        if document.isConvertible {
            Button("files.convert", systemImage: "doc.richtext") {
                withConsent { sheet = .convert(document.id) }
            }
        }
        if APIClient.downloadRoute(for: document) != nil, !document.isParsing {
            switch document.kind {
            case "file": Button("files.download", systemImage: "arrow.down.circle") { export(document) }
            case "markdown": Button("files.export", systemImage: "square.and.arrow.up") { export(document) }
            default: Button("files.download_original", systemImage: "arrow.down.circle") { export(document) }
            }
        }
    }

    // MARK: Commands

    private func isEnabled(_ command: AppCommand) -> Bool {
        let selected = state.selection.selected
        switch command {
        case .newDocument, .newFolder: return library.library != nil
        case .upload: return app.me != nil
        case .copy, .duplicate, .moveToTrash: return !selected.isEmpty && state.renaming == nil
        case .paste, .moveHere: return !library.clipboardItems.isEmpty
        case .selectAll: return !rows.isEmpty
        case .rename, .open: return selected.count == 1 && state.renaming == nil
        case .enclosingFolder: return folderID != nil && navigation != nil
        case .find, .showAgent, .refresh: return true
        default: return false
        }
    }

    private func perform(_ command: AppCommand) {
        let selected = state.selection.ordered(in: rows)
        switch command {
        case .newDocument: newDocument()
        case .newFolder: newFolder()
        case .upload: source = .files
        case .copy: library.copyToClipboard(selected)
        case .paste: paste()
        case .moveHere: moveHere()
        case .selectAll: state.selection.selectAll(rows)
        case .duplicate: duplicate(selected)
        case .moveToTrash: trash(selected)
        case .rename: if let item = selected.first { startRename(item) }
        case .open: openItems(Set(selected))
        case .enclosingFolder: if let folderID { navigation?.up(from: folderID, in: library) }
        case .find: searchFocused = true
        case .showAgent: showsAgent.toggle()
        case .refresh: Task { await library.load() }
        default: break
        }
    }

    // MARK: Actions

    /// A double click, ⌘↓, a tap: a folder opens in place, a document in its viewer. A parse
    /// still running says when it opens instead.
    private func openItems(_ items: Set<LibraryItem>) {
        guard items.count == 1, let item = items.first else { return }
        switch item {
        case .folder(let id):
            open(.folder(id))
        case .document(let id):
            guard let document = library.document(id) else { return }
            if document.isParsing {
                let note: String.LocalizationValue = document.checking == true ? "files.note.checking" : "files.note.parsing"
                library.show(String(localized: note), undoable: false)
            } else {
                open(.document(id))
            }
        }
    }

    fileprivate func trash(_ items: [LibraryItem]) {
        guard !items.isEmpty else { return }
        Task { await library.trash(items) }
    }

    fileprivate func move(_ items: [LibraryItem]) {
        sheet = .move(items)
    }

    private func duplicate(_ items: [LibraryItem]) {
        guard !items.isEmpty else { return }
        Task { await library.duplicate(items) }
    }

    private func paste() {
        Task { await library.paste(into: folderID) }
    }

    private func moveHere() {
        Task { await library.moveHere(into: folderID) }
    }

    private func newFolder() {
        Task { await library.newFolder(in: folderID) }
    }

    private func newDocument() {
        Task { await library.newDocument(in: folderID) }
    }

    /// Opens a row's name for editing in place, the name before its extension selected. The
    /// open folder's own name is renamed from the title menu: in the folder above, its row.
    fileprivate func startRename(_ item: LibraryItem) {
        guard let name = library.name(of: item) else { return }
        state.selection.select([item])
        state.renameText = name
        state.renameSelection = TextSelection(range: name.startIndex..<renameSelectionEnd(name, isFolder: item.isFolder))
        state.renaming = item
        // Once the field is in the row.
        Task { @MainActor in
            await Task.yield()
            renameFocused = true
        }
    }

    private func commitRename() {
        guard let item = state.renaming, !state.committing else { return }
        let text = state.renameText
        state.committing = true
        Task {
            let renamed = await library.rename(item, to: text)
            state.committing = false
            if renamed {
                if state.renaming == item {
                    state.renaming = nil
                }
            } else {
                // A name already taken: the field stays, the name selected for retyping.
                state.renameSelection = TextSelection(range: state.renameText.startIndex..<state.renameText.endIndex)
                renameFocused = true
            }
        }
    }

    private func cancelRename() {
        state.renaming = nil
        renameFocused = false
    }

    private func takeMade() {
        guard let made = library.made, !made.items.isEmpty, made.items.allSatisfy(rows.contains) else { return }
        library.made = nil
        state.selection.select(made.items)
        if let renaming = made.renaming {
            startRename(renaming)
        }
    }

    private func takePendingSelection() {
        guard let pending = navigation?.pendingSelection, pending.folder == folderID, rows.contains(pending.item) else { return }
        navigation?.pendingSelection = nil
        state.selection.select([pending.item])
        if pending.renames {
            startRename(pending.item)
        }
    }

    /// The single upload's document and whether it can open yet.
    private var autoOpenKey: String? {
        guard let id = library.autoOpen, let document = library.document(id), document.folderID == folderID else { return nil }
        return "\(id)-\(document.status ?? "")-\(document.isParsing)"
    }

    private func takeAutoOpen() {
        guard let id = library.autoOpen, let document = library.document(id), document.folderID == folderID, !document.isParsing else { return }
        library.autoOpen = nil
        open(.document(id))
    }

    /// Something that sends content to a model goes once the reader agreed to the notice.
    private func withConsent(_ action: @escaping () -> Void) {
        if app.hasAIConsent {
            action()
        } else {
            heldAction = action
            showsAIConsent = true
        }
    }

    /// Picked or dropped files, onto the queue into `folder`. One that will be converted
    /// waits for the AI notice; one kept as it is goes at once.
    private func upload(_ files: [PickedFile], into folder: Int?) {
        guard let me = app.me else {
            files.forEach { try? FileManager.default.removeItem(at: $0.url) }
            return
        }
        let policy = UploadPolicy(limits: me.limits, autoConvert: me.autoConvert ?? false)
        let converts = files.contains { policy.outcome(name: $0.name, mediaType: $0.mediaType) == .parse }
        let send = { library.enqueue(files, into: folder, policy: policy) }
        if converts, !app.hasAIConsent {
            heldAction = send
            showsAIConsent = true
        } else {
            send()
        }
    }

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
            upload(files, into: folder)
        }
        return !items.isEmpty || !files.isEmpty
    }

    /// A row dragged: the selection when the row is in it, and its bytes for a drop outside
    /// the app.
    private func drag(for item: LibraryItem) -> LibraryDrag {
        let items = state.selection.selected.contains(item) ? state.selection.ordered(in: rows) : [item]
        var drag = LibraryDrag(items: items)
        if case .document(let id) = item, let document = library.document(id), !document.isParsing, APIClient.downloadRoute(for: document) != nil {
            drag.export = LibraryDrag.Export(api: app.api, document: document)
        }
        return drag
    }

    /// Downloads the row, then asks where to keep it.
    private func export(_ document: Library.Document) {
        Task {
            if let file = await library.download(document) {
                exportFile = file
            }
        }
    }

    private func finishExport() {
        if let exportFile {
            try? FileManager.default.removeItem(at: exportFile.deletingLastPathComponent())
        }
        exportFile = nil
    }
}

/// Move to Trash, Move and Rename on a swipe, for the row swiped.
private struct SwipeActions: ViewModifier {
    let item: LibraryItem
    let actions: FolderView

    func body(content: Content) -> some View {
        content.swipeActions(edge: .trailing) {
            Button("action.trash", systemImage: "trash", role: .destructive) { actions.trash([item]) }
            Button("files.move", systemImage: "folder") { actions.move([item]) }
            Button("action.rename", systemImage: "pencil") { actions.startRename(item) }
        }
    }
}

/// The library rows' labels, here and in the Trash. The Mac's list puts each icon in a column
/// only as wide as a text-sized one, which the rows' title-sized icons fill to the text; there
/// the icon has a column of its own and a gap before the text.
struct RowLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if targetEnvironment(macCatalyst)
        HStack(spacing: 10) {
            configuration.icon.frame(width: 36)
            configuration.title
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, 4)
        #else
        Label(configuration)
        #endif
    }
}

/// A document's row: its name, kind, size, pages and state.
private struct DocumentRow<Name: View>: View {
    let document: Library.Document
    @ViewBuilder let name: () -> Name

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                name()
                HStack(spacing: 6) {
                    if let createdAt = document.createdAt {
                        Text(createdAt, format: .dateTime.year().month(.defaultDigits).day())
                    }
                    kind
                    if let bytes = document.storageBytes ?? (document.kind == "file" ? document.sizeBytes : nil) {
                        Text(Int64(bytes), format: .byteCount(style: .file))
                    }
                    if let pages = document.pageCount {
                        Text("files.pages \(pages)")
                    }
                    state
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                if let progress = document.progress ?? reconvertProgress {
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

    /// A re-convert's pages done and its total, while it runs with its pages counted.
    private var reconvertProgress: (done: Int, total: Int)? {
        guard let reconvert = document.reconvert, reconvert.status == "running", let total = reconvert.pageCount, total > 0 else { return nil }
        return (min(reconvert.pagesDone ?? 0, total), total)
    }

    @ViewBuilder
    private var state: some View {
        switch document.status {
        case "queued": Text("files.state.queued")
        case "running":
            if let progress = document.progress, progress.done < progress.total {
                Text("files.state.progress \(progress.done) \(progress.total)")
            } else if document.checking == true || document.progress != nil {
                Text("files.state.checking")
            } else {
                Text("files.state.running")
            }
        case "failed":
            Group {
                if let pages = document.failedPages, pages > 0 {
                    Text("files.state.failed_pages \(pages)")
                } else {
                    Text("files.state.failed")
                }
            }
            .foregroundStyle(.red)
        default:
            if let reconvert = document.reconvert {
                switch reconvert.status {
                case "failed": Text("files.state.reconvert_failed").foregroundStyle(.red)
                default: Text("files.state.reconverting")
                }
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
                else if fileType.conforms(to: .spreadsheet) { "tablecells" }
                else if fileType.conforms(to: .presentation) { "rectangle.on.rectangle" }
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

/// A file on its way up: its own row until the server answers, not selectable.
private struct UploadRow: View {
    let upload: PendingUpload

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(upload.name)
                HStack(spacing: 6) {
                    Text(Int64(upload.bytes), format: .byteCount(style: .file))
                    Text(upload.state == .uploading ? LocalizedStringKey("files.state.uploading") : LocalizedStringKey("files.state.waiting"))
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        } icon: {
            ProgressView()
        }
        .foregroundStyle(.secondary)
    }
}

/// Picks the folder a move goes to: the top, or any folder that is not one of the rows
/// moved or under one of them.
struct FolderPicker: View {
    let library: LibraryModel
    let moving: [LibraryItem]
    let onPick: (Int?) -> Void
    @Environment(\.dismiss) private var dismiss

    private var excluded: Set<Int> {
        let folders = library.library?.folders ?? []
        return moving.reduce(into: Set<Int>()) { found, item in
            if case .folder(let id) = item {
                found.formUnion(subtree(of: id, in: folders))
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Button {
                    onPick(nil)
                    dismiss()
                } label: {
                    Label("files.title", systemImage: "tray.full")
                }
                ForEach((library.library?.folders ?? []).filter { !excluded.contains($0.id) }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) { folder in
                    Button {
                        onPick(folder.id)
                        dismiss()
                    } label: {
                        Label(folder.path, systemImage: "folder")
                    }
                }
            }
            .navigationTitle("files.move")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.cancel") { dismiss() }
                }
            }
        }
    }
}
