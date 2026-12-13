import SwiftUI
import UniformTypeIdentifiers

/// One folder of the library (docs/mac.md § Screens, *Files*; web.md § Files — the library):
/// the path with the count in the toolbar, then the rows in a quiet `Table` with Name,
/// Kind, Size and Date Added, of which a narrow list keeps fewer. Rows sort by any column,
/// select as Finder's do, rename in place, and drag to a folder, the sidebar or Finder;
/// files dragged from Finder upload here.
struct FilesView: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowState.self) private var state
    @Environment(\.openWindow) private var openWindow
    let library: LibraryModel
    let folderID: Int?

    @State private var selection: Set<LibraryItem> = []
    @State private var sortOrder = [KeyPathComparator(\FileRow.name, comparator: .localizedStandard)]
    @State private var renaming: LibraryItem?
    @State private var renameText = ""
    @State private var renameSelection: TextSelection?
    /// A rename sent and not answered yet: Return again sends nothing.
    @State private var committingRename = false
    @FocusState private var renameFocused: Bool
    @State private var importing = false
    @State private var exportFile: URL?
    @State private var parseSheet: ParseSheet?
    /// A sheet the reader asked for before agreeing to the AI notice, opened once the notice
    /// has closed.
    @State private var parseAfterConsent: ParseSheet?
    /// The list's width, which bounds the toolbar's path below and picks the columns.
    @State private var width: CGFloat = 0

    private var rows: [FileRow] {
        let folders = library.folders(in: folderID).map(FileRow.init(folder:))
        let documents = library.documents(in: folderID).map(FileRow.init(document:))
        var all = folders + documents
        let query = state.search.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            all = all.filter { $0.name.localizedStandardContains(query) }
        }
        // The folders first, as the web lists them, each group in the column's order.
        let sorted = all.sorted(using: sortOrder)
        return sorted.filter(\.isFolder) + sorted.filter { !$0.isFolder }
    }

    /// How many of Kind, Size and Date Added the list's width keeps, the least needed going
    /// first (web.md § Files, *A narrow list drops columns*): Kind under 640 pt, Size under
    /// 440, the date under 340, where a row is its name alone. All three until the list is
    /// measured.
    private var keptColumns: Int {
        width == 0 ? 3 : [640, 440, 340].count { width >= $0 }
    }

    private var title: String {
        folderID.flatMap { library.folder($0)?.name } ?? String(localized: "files.all_files")
    }

    /// What a drag of the library's own rows puts on the drag pasteboard.
    private static let libraryItemsType = NSPasteboard.PasteboardType(UTType.emaLibraryItems.identifier)

    var body: some View {
        table
        // The status note on the table's own background, which the window tints in dark mode.
        .safeAreaBar(edge: .bottom, spacing: 0) {
            FilesFooter(library: library)
        }
        .background(Color(nsColor: .textBackgroundColor))
        // A list measured at 0 is between two layouts, not narrow: it keeps the columns it has.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
        .navigationTitle(title)
        // The toolbar's path says where the window is, with its links.
        .toolbar(removing: .title)
        .toolbar { toolbar }
        // Files alone, as iOS and a Finder drop take them: a package is a folder the upload
        // cannot send.
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            state.upload(PickedFile.copies(of: urls), into: folderID, app: app, library: library)
        }
        .fileMover(isPresented: Binding(get: { exportFile != nil }, set: { if !$0 { finishExport() } }), file: exportFile) { _ in
            finishExport()
        }
        .sheet(item: $parseSheet) { sheet in
            ParseSheetView(sheet: sheet, library: library, opensWhenDone: true)
        }
        .onChange(of: state.showsAIConsent) {
            if !state.showsAIConsent, let held = parseAfterConsent {
                parseAfterConsent = nil
                parseSheet = held
            }
        }
        .focusedSceneValue(\.filesCommands, commands)
        .onAppear(perform: takePending)
        .onChange(of: library.made) { takeMade() }
        // A revealed document in the folder already open, and rows that show only now.
        .onChange(of: state.pendingSelection) { takePending() }
        .onChange(of: rows.map(\.id)) { takePending() }
        // A single upload, or a file converted here, opens by itself once it can.
        .onChange(of: autoOpenKey, initial: true) { takeAutoOpen() }
    }

    // MARK: The table

    private var table: some View {
        Table(of: FileRow.self, selection: $selection, sortOrder: $sortOrder) {
            // The headers in the secondary colour, as the rows' other columns (docs/mac.md
            // § Design, *Type*). The minimums of the columns a width keeps fit it, and hold an
            // English kind and any date in either language. They are the one width every layout
            // keeps: past them, a table first laid out at its size gives the rest to Name, and
            // one resized since spreads it over every column up to its maximum.
            TableColumn(Text("files.name").foregroundStyle(.secondary), value: \.name, comparator: .localizedStandard) { row in
                nameCell(row)
            }
            .width(min: 150, ideal: 200)
            if keptColumns == 3 {
                TableColumn(Text("files.kind").foregroundStyle(.secondary), value: \.kind, comparator: .localizedStandard) { row in
                    Text(verbatim: row.kind).foregroundStyle(.secondary)
                }
                .width(min: 130, ideal: 140, max: 170)
            }
            if keptColumns >= 2 {
                TableColumn(Text("files.size").foregroundStyle(.secondary), value: \.sizeKey) { row in
                    Text(verbatim: row.sizeText).foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 76, max: 100)
                .alignment(.numeric)
            }
            if keptColumns >= 1 {
                TableColumn(Text("files.date_added").foregroundStyle(.secondary), value: \.dateKey) { row in
                    Text(verbatim: row.dateText).foregroundStyle(.secondary)
                }
                .width(min: 126, ideal: 170, max: 190)
                .alignment(.trailing)
            }
        } rows: {
            ForEach(rows) { row in
                if row.isFolder {
                    TableRow(row)
                        .draggable(drag(for: row.id))
                        .dropDestination(for: LibraryDrop.self) { drops in
                            _ = drop(drops, into: row.id.id)
                        }
                } else {
                    TableRow(row)
                        .draggable(drag(for: row.id))
                }
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        // Laid out anew when a column goes or comes back, so the columns fit the list again: a
        // table that only drops one is left wider than the list, as is one that hides it once
        // the others have shrunk to their minimums. The new table shows its rows from the top,
        // and the old one's keyboard focus goes to the window.
        .id(keptColumns)
        .contextMenu(forSelectionType: LibraryItem.self) { items in
            rowMenu(items)
        } primaryAction: { items in
            open(items)
        }
        .onKeyPress(.return) {
            guard renaming == nil, selection.count == 1, let item = selection.first else { return .ignored }
            startRename(item)
            return .handled
        }
        // Edit's Copy and Paste reach the rows while the table has focus; a field or the
        // Agent's composer with focus answers them itself.
        .onCommand(#selector(NSText.copy(_:)), perform: commands.copy)
        .onCommand(#selector(NSText.paste(_:)), perform: commands.paste)
        .dropDestination(for: LibraryDrop.self) { drops, _ in
            _ = drop(drops, into: folderID)
        }
        .overlay {
            if rows.isEmpty, library.library != nil {
                if state.search.isEmpty {
                    EmptyState(symbol: "folder", title: Text(folderID == nil ? "files.empty" : "files.empty_folder"))
                } else {
                    EmptyState(symbol: "magnifyingglass", title: Text("search.no_results"), message: Text("files.search_empty \(state.search)"))
                }
            } else if library.library == nil, library.error == nil {
                ProgressView()
            }
        }
    }

    @ViewBuilder
    private func nameCell(_ row: FileRow) -> some View {
        HStack(spacing: 8) {
            FileIcon(row: row)
            if renaming == row.id {
                TextField("", text: $renameText, selection: $renameSelection)
                    .textFieldStyle(.plain)
                    .focused($renameFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { renaming = nil }
            } else {
                Text(verbatim: row.name).lineLimit(1).help(row.name)
                if let document = row.document {
                    ParseState(document: document)
                }
            }
        }
        // A 22 pt cell, which the table's own padding makes a 30 pt row, whatever its symbol
        // or chip.
        .frame(height: 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .dropDestination(for: LibraryDrop.self) { drops, _ in
            // A folder's row takes the drop and springs open; a document's row is the open
            // folder's, as the table's own drop has it.
            guard case .folder(let id) = row.id else { return drop(drops, into: folderID) }
            return drop(drops, into: id)
        } isTargeted: { targeted in
            guard case .folder(let id) = row.id else { return }
            // Finder never springs open a folder being dragged: the rows dragged are the
            // selection, and a drag from Finder carries none of them.
            if targeted, selection.contains(row.id), NSPasteboard(name: .drag).types?.contains(Self.libraryItemsType) == true {
                return
            }
            state.springLoad(id, targeted: targeted)
        }
    }

    // MARK: The toolbar

    /// The Files toolbar (docs/mac.md § Windows and menus): Back and Forward in the system's
    /// glass, the path bare as the toolbar's title, then New Document and New Folder as one
    /// group, Upload… with its title and the accent, the search field and the Agent toggle.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            ControlGroup {
                Button("menu.back", systemImage: "chevron.left") { state.back() }
                    .disabled(!state.canGoBack)
                    .help(Text("menu.back"))
                Button("menu.forward", systemImage: "chevron.right") { state.forward() }
                    .disabled(!state.canGoForward)
                    .help(Text("menu.forward"))
            }
            .controlGroupStyle(.navigation)
        }
        // The path is the toolbar's title, not a control: no glass behind it. The toolbar
        // gives an item its ideal width and moves what does not fit into its overflow, so
        // the path is held to what the list's width leaves the items at the right; a long
        // folder name truncates instead of pushing them out, down to 110 pt: what a list of
        // the minimum window's width leaves.
        ToolbarItem(placement: .navigation) {
            // The selection's rows that show: a search may hide some of them.
            let shown = rows
            PathTitle(library: library, folderID: folderID, count: shown.count, selected: shown.count(where: { selection.contains($0.id) }))
                .frame(maxWidth: max(110, width - (state.showsAgent ? 300 : 620)), alignment: .leading)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarSpacer(.flexible)
        ToolbarItemGroup(placement: .primaryAction) {
            Button("files.new_document", systemImage: "square.and.pencil") { newDocument() }
                .help(Text("files.new_document"))
            Button("files.new_folder", systemImage: "folder.badge.plus") { newFolder() }
                .help(Text("files.new_folder"))
        }
        ToolbarItem(placement: .primaryAction) {
            // Titled, the one control that says Upload: an arrow alone reads as a Send.
            Button("menu.upload", systemImage: "arrow.up.doc") { importing = true }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.glassProminent)
                .help(Text("menu.upload"))
        }
        ToolbarItem(placement: .primaryAction) {
            // As wide as a document's find field, narrower beside the Agent: the minimum
            // window keeps every item, the column's own two giving way first. A new field
            // at each width: the toolbar lays out its overflow again when an item's view is
            // new, not always when one only narrows, which left the Agent toggle in it.
            ToolbarSearchField(text: Bindable(state).search, prompt: String(localized: "files.search"), width: state.showsAgent ? 160 : 200)
                .id(state.showsAgent)
        }
        // Each group its own glass: neighbours share one otherwise.
        ToolbarSpacer(.fixed)
        ToolbarItem(placement: .primaryAction) {
            Toggle(isOn: Bindable(state).showsAgent) {
                Label("agent.title", systemImage: "bubble.left")
            }
            .help(Text("agent.title"))
        }
    }

    // MARK: Menus

    @ViewBuilder
    private func rowMenu(_ items: Set<LibraryItem>) -> some View {
        if items.isEmpty {
            Button("files.new_document") { newDocument() }
            Button("files.new_folder") { newFolder() }
            Button("menu.upload") { importing = true }
            if !library.clipboardItems.isEmpty {
                Divider()
                Button("files.paste \(library.clipboardItems.count)") { paste() }
                Button("files.move_here_count \(library.clipboardItems.count)") { Task { await library.moveHere(into: folderID) } }
            }
            Divider()
            Button("menu.refresh") { Task { await library.load() } }
        } else {
            let ordered = rows.map(\.id).filter(items.contains)
            if items.count == 1, let item = items.first {
                Button("menu.open") { open([item]) }
                if case .document(let id) = item {
                    Button("menu.open_new_window") { openWindow(id: "document", value: id) }
                }
                Divider()
                Button("action.rename") { startRename(item) }
                if case .document(let id) = item, let document = library.document(id) {
                    documentItems(document)
                }
                Divider()
            }
            Button("action.copy") { library.copyToClipboard(ordered) }
            Button("files.duplicate") { Task { _ = await library.duplicate(ordered) } }
            Divider()
            Button("action.trash") { trash(ordered) }
        }
    }

    /// A document's own items: retry, re-convert, convert, and its file.
    @ViewBuilder
    private func documentItems(_ document: Library.Document) -> some View {
        if document.status == "failed", document.original == true {
            Button(document.failedPages ?? 0 > 0 ? "files.retry_failed" : "files.retry_whole") { startParse(.retry(document)) }
        }
        if document.reconvert?.status == "failed" {
            Button((document.reconvert?.failedPages ?? 0) > 0 ? "files.retry_failed" : "files.retry_whole") { startParse(.retry(document)) }
            Button("files.dismiss_reconvert") { Task { await library.dismissReconvert(document.id) } }
        }
        // A failed re-convert is not on its way: the server takes a new one (jobs.md § Re-converting a document).
        if (document.kind == "pdf" || document.kind == "image"), document.status == "succeeded", document.original == true,
           document.reconvert == nil || document.reconvert?.status == "failed" {
            Button("files.reconvert") { startParse(.reconvert(document)) }
        }
        if document.kind == "file", FileRow.convertible(document) {
            Button("files.convert") { startParse(.convert(document)) }
        }
        if APIClient.downloadRoute(for: document) != nil, !document.isParsing {
            switch document.kind {
            case "file": Button("files.download") { export(document) }
            case "markdown": Button("files.export") { export(document) }
            default: Button("files.download_original") { export(document) }
            }
        }
    }

    /// What the menu bar's File, Edit and Go items act on while this folder shows.
    private var commands: FilesCommands {
        let ordered = rows.map(\.id).filter(selection.contains)
        let hasClipboard = !library.clipboardItems.isEmpty
        let library = library
        let folderID = folderID
        var commands = FilesCommands(
            newDocument: newDocument,
            newFolder: newFolder,
            upload: { importing = true },
            selectAll: { selection = Set(rows.map(\.id)) },
            refresh: { Task { await library.load() } }
        )
        if !ordered.isEmpty {
            commands.open = { open(Set(ordered)) }
            commands.duplicate = { Task { _ = await library.duplicate(ordered) } }
            commands.trash = { trash(ordered) }
            commands.copy = { library.copyToClipboard(ordered) }
        }
        if ordered.count == 1 {
            commands.rename = { startRename(ordered[0]) }
            if case .document(let id) = ordered[0] {
                commands.openInNewWindow = { openWindow(id: "document", value: id) }
            }
        }
        if hasClipboard {
            commands.paste = paste
            commands.moveHere = { Task { await library.moveHere(into: folderID) } }
        }
        return commands
    }

    // MARK: Actions

    private func open(_ items: Set<LibraryItem>) {
        let ordered = rows.map(\.id).filter(items.contains)
        guard let first = ordered.first else { return }
        switch first {
        case .folder(let id): state.go(.folder(id))
        case .document(let id):
            state.go(.document(id))
            // The others open in windows of their own.
            for case .document(let other) in ordered.dropFirst() {
                openWindow(id: "document", value: other)
            }
        }
    }

    private func newFolder() {
        Task { _ = await library.newFolder(in: folderID) }
    }

    private func newDocument() {
        Task { _ = await library.newDocument(in: folderID) }
    }

    private func paste() {
        Task { selection = Set(await library.paste(into: folderID)) }
    }

    private func trash(_ items: [LibraryItem]) {
        Task {
            await library.trash(items)
            await library.loadTrash()
        }
    }

    private func startRename(_ item: LibraryItem) {
        guard let name = library.name(of: item) else { return }
        // The name before its extension, a folder's whole name (web.md § Files — the
        // library, *Rename*).
        let stem = TextSelection(range: name.startIndex..<renameSelectionEnd(name, isFolder: item.isFolder))
        selection = [item]
        renameText = name
        renameSelection = stem
        renaming = item
        // Once the field is in the row. Focus selects the whole name, so the stem is set
        // again after it.
        Task { @MainActor in
            await Task.yield()
            renameFocused = true
            await Task.yield()
            renameSelection = stem
        }
    }

    private func commitRename() {
        guard let item = renaming, !committingRename else { return }
        let text = renameText
        guard text != library.name(of: item) else {
            renaming = nil
            return
        }
        committingRename = true
        Task {
            let renamed = await library.rename(item, to: text)
            committingRename = false
            guard renaming == item else { return }
            if renamed {
                renaming = nil
            } else {
                // A name already taken: the field stays, the name selected for retyping.
                renameSelection = TextSelection(range: renameText.startIndex..<renameText.endIndex)
                renameFocused = true
            }
        }
    }

    /// A folder or document just made is selected and named in place, as Finder does. Rows
    /// this folder does not show, another folder's or a search's, are left for the list
    /// that shows them.
    private func takeMade() {
        let shown = rows.map(\.id)
        guard let made = library.made, !made.items.isEmpty, made.items.allSatisfy(shown.contains) else { return }
        library.made = nil
        selection = Set(made.items)
        if let item = made.renaming {
            startRename(item)
        }
    }

    private func takePending() {
        if let item = state.pendingSelection, rows.contains(where: { $0.id == item }) {
            selection = [item]
            state.pendingSelection = nil
        }
        takeMade()
    }

    /// The single upload's document in this folder, and whether it can open yet.
    private var autoOpenKey: String? {
        guard let id = library.autoOpen, let document = library.document(id), document.folderID == folderID else { return nil }
        return "\(id)-\(document.status ?? "")-\(document.isParsing)"
    }

    private func takeAutoOpen() {
        guard let id = library.autoOpen, let document = library.document(id), document.folderID == folderID, !document.isParsing else { return }
        library.autoOpen = nil
        state.go(.document(id))
    }

    /// Retry, re-convert and convert send the file to the model providers: the AI notice
    /// first, the first time on this device and account (docs/ios.md § Screens, *Files*).
    private func startParse(_ sheet: ParseSheet) {
        if app.hasAIConsent {
            parseSheet = sheet
        } else {
            state.heldAction = { parseAfterConsent = sheet }
            state.showsAIConsent = true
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
            state.upload(files, into: folder, app: app, library: library)
        }
        return !items.isEmpty || !files.isEmpty
    }

    /// A row dragged: the selection when the row is in it, and its bytes for a drop outside
    /// the app.
    private func drag(for item: LibraryItem) -> LibraryDrag {
        let items = selection.contains(item) ? rows.map(\.id).filter(selection.contains) : [item]
        var drag = LibraryDrag(items: items)
        if case .document(let id) = item, let document = library.document(id), !document.isParsing, APIClient.downloadRoute(for: document) != nil {
            drag.export = LibraryDrag.Export(api: app.api, document: document)
        }
        return drag
    }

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

/// The Files toolbar's title: the folder's path from *All Files*, each ancestor a link, then
/// the count, or with more than one row selected *3 of 12 selected* (docs/mac.md § Windows
/// and menus, *The Files toolbar*).
struct PathTitle: View {
    @Environment(WindowState.self) private var state
    let library: LibraryModel
    let folderID: Int?
    let count: Int
    /// The rows shown that are selected.
    var selected = 0

    var body: some View {
        let chain = FilesNavigation.chain(to: folderID, in: library)
        // One stack whatever the selection: an item whose content switches between the two
        // branches at its top is laid out by the toolbar flush against Back and Forward,
        // without the gap the other items keep.
        HStack(spacing: 0) {
            if selected > 1 {
                // The selection's count stays whole: where the path and it do not fit, the
                // ancestors give way, then the folder's own name, then the total, which
                // the minimum window's 110 pt cannot hold in Chinese. Each starts where the
                // path does.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        path(chain)
                        countText.padding(.leading, 2)
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: chain.last.flatMap { library.folder($0)?.name } ?? String(localized: "files.all_files"))
                        countText.padding(.leading, 2)
                    }
                    countText
                    Text("files.selected \(selected)")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 6) {
                    path(chain)
                    // Whole before the names, which truncate first and show whole in their help tags.
                    countText.padding(.leading, 2).layoutPriority(1)
                }
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
        .padding(.leading, 4)
    }

    @ViewBuilder private func path(_ chain: [Int]) -> some View {
        if chain.isEmpty {
            Text("files.all_files")
        } else {
            PathLink(title: Text("files.all_files")) { state.go(.folder(nil)) }
            ForEach(Array(chain.enumerated()), id: \.element) { index, id in
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                // A name the toolbar truncates shows whole in its help tag.
                let name = library.folder(id)?.name ?? ""
                if index == chain.count - 1 {
                    Text(verbatim: name).help(name)
                } else {
                    PathLink(title: Text(verbatim: name)) { state.go(.folder(id)) }
                        .help(name)
                }
            }
        }
    }

    private var countText: some View {
        Group {
            if selected > 1 {
                Text("files.selected_count \(selected) \(count)")
            } else {
                Text("files.items \(count)")
            }
        }
        .font(.system(size: 12, weight: .regular))
        .foregroundStyle(.secondary)
    }
}

/// An ancestor in the path: a link in the secondary colour, the primary under the pointer,
/// with the pointing hand (docs/mac.md § Design, *Hover and pointer*).
private struct PathLink: View {
    let title: Text
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) { title }
            .buttonStyle(.plain)
            .foregroundStyle(hovering ? .primary : .secondary)
            .onHover { hovering = $0 }
            .pointerStyle(.link)
    }
}

/// An empty list, centred: a quiet symbol and the title at 17 pt semibold (docs/mac.md
/// § Design, *Type*). The empty folder's and the Trash's stop there: a state, not a tutorial
/// (web.md § Files — the library, *No instructions*). A search that finds nothing adds a
/// secondary line with the query.
struct EmptyState: View {
    let symbol: String
    let title: Text
    var message: Text? = nil

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 6)
                .accessibilityHidden(true)
            title
                .font(.system(size: 17, weight: .semibold))
            if let message {
                message
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 320)
        .accessibilityElement(children: .combine)
    }
}

/// The status note, the error and the uploads on their way, under the rows of a folder and
/// of the Trash.
struct FilesFooter: View {
    let library: LibraryModel

    var body: some View {
        VStack(spacing: 0) {
            if !library.uploads.isEmpty || library.note != nil || library.error != nil {
                Divider()
                HStack(spacing: 10) {
                    if !library.uploads.isEmpty {
                        ProgressView().controlSize(.small)
                        Text("files.uploading_count \(library.uploads.count)")
                    }
                    if let error = library.error {
                        Label {
                            Text(verbatim: error)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        .lineLimit(2)
                        Button("action.dismiss") { library.error = nil }
                            .buttonStyle(.link)
                            .foregroundStyle(.tint)
                    } else if let note = library.note {
                        Text(verbatim: note.text)
                        if note.undoable {
                            Button("action.undo") { library.undoFromNote() }
                                .buttonStyle(.link)
                                .foregroundStyle(.tint)
                        }
                    }
                    Spacer()
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                // A foot taken down leaves the note, as on iOS: the table laid out anew when a
                // column goes or comes back takes its foot with it, as another place shown does,
                // and the next foot counts the note's time again.
                .task(id: library.note?.id) {
                    guard let note = library.note else { return }
                    try? await Task.sleep(for: note.undoable ? .seconds(8) : .seconds(2))
                    if !Task.isCancelled, library.note?.id == note.id {
                        library.note = nil
                    }
                }
            }
        }
    }
}
