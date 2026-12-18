import AppKit
import QuickLook
import SwiftUI

/// An open document (docs/mac.md § Windows and menus, *A document*; § Screens, *Document*
/// and *Original*): the pane switch between *Document*, *Notes* and *Original*, the notes
/// beside the document, and the toolbar — Back and Forward, the name, the switch, the
/// original's zoom, Outline, Notes Beside or the thumbnails and the Agent, More and Find. The editor's view is the editor's own (`EditorView`); this screen hands it its
/// hooks and owns the toolbar's find field, the outline and the panes.
struct OpenDocumentView: View {
    let model: DocumentModel
    let editor: EditorModel
    let library: LibraryModel
    let state: WindowState
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.undoManager) private var undoManager
    /// The pane last shown, kept across documents and launches; empty before the first.
    @AppStorage("document.pane") private var lastPane = ""
    @AppStorage("editor.notes.beside") private var notesBeside = false
    @AppStorage("editor.notes.width") private var notesWidth = 320.0
    @State private var pane: DocumentPane?
    /// `lastPane` as it was when this view appeared: a pick in another window writes it, and
    /// must not move this one.
    @State private var openedPane: String?
    @State private var showsOutline = false
    /// Raised to put the caret in the find field: ⌘F, or the Original's request.
    @State private var findFocusRequests = 0
    @State private var parseSheet: ParseSheet?
    /// The AI notice was agreed to on the way to a conversion.
    @State private var convertsAfterConsent = false
    /// The file Quick Look's panel shows.
    @State private var preview: URL?
    /// The downloaded original under the document's name, for *Share…*.
    @State private var namedFile: URL?
    @State private var exporting = false
    /// Export was chosen before the file had arrived: the exporter opens when it does.
    @State private var exportsWhenLoaded = false
    /// A markdown document's text under its name, for the save panel.
    @State private var exportFile: URL?
    /// A markdown document's text is on its way to the save panel.
    @State private var exportingText = false

    private var controller: OriginalController { .of(model) }

    /// The document's row as the library's poll last read it, else as it was opened.
    private var row: Library.Document {
        library.document(model.documentID) ?? model.document
    }

    private var source: OriginalSource? { OriginalSource.of(model.document) }

    /// The download of the original, kept by the document's controller.
    private var loader: OriginalLoader? {
        source.map { controller.loader(for: $0, document: model.document, api: app.api, caches: app.caches) }
    }

    /// The panes this document has: text and notes for a parse that succeeded and a
    /// markdown document, the original where the server keeps one, the bytes for a file.
    /// None while the parse runs: it opens once every page is done, as on the web.
    private var panes: [DocumentPane] {
        if row.isParsing {
            return []
        }
        var panes: [DocumentPane] = model.document.hasText ? [.document, .notes] : []
        if model.document.kind == "file" || model.document.original ?? (model.document.kind != "markdown") {
            panes.append(.original)
        }
        return panes
    }

    /// The pane shown: the one picked, else the one last shown when this view appeared, else
    /// `default_view` of `GET /api/me` the first time (docs/ios.md § Screens, *Document*).
    private var current: DocumentPane? {
        let preferred = pane ?? DocumentPane(rawValue: openedPane ?? lastPane) ?? (app.me?.defaultView == "original" ? .original : .document)
        return panes.contains(preferred) ? preferred : panes.first
    }

    private func show(_ pane: DocumentPane) {
        self.pane = pane
        lastPane = pane.rawValue
    }

    private var isPDF: Bool { source?.viewer == .pdf }

    /// The original's zoom applies: a PDF open, or an image downloaded.
    private var zooms: Bool {
        current == .original && ((isPDF && controller.pdfReady) || (source?.viewer == .image && loader?.file != nil))
    }

    /// Only *Not saved* is drawn beside the name, while a save fails or the copy is not yet
    /// editable (docs/web.md § Result viewer, *The header*).
    private var isNotSaved: Bool {
        [editor.document, editor.notes].contains { $0.isDirty && ($0.failure != nil || !editor.isEditable) }
    }

    // MARK: The editor's hooks

    /// What the editor asks of this screen (docs/ios-editor.md § Asking the agent, § Layout).
    private var hooks: EditorHooks {
        var hooks = EditorHooks(imageMaxBytes: app.me?.limits.imageMaxBytes)
        hooks.onAsk = { ask in
            // The Agent column puts it in the composer or sends it (docs/ios-agent.md § Asked
            // from the document).
            state.pendingAsk = ask
            state.showsAgent = true
        }
        // *Show in Original* is absent on a markdown document and disabled on a parse whose
        // original was not kept (docs/ios-editor.md § The block menu).
        if model.document.kind != "markdown" {
            hooks.hasOriginal = source != nil
            hooks.onReveal = { page, box in
                guard source != nil, panes.contains(.original) else { return }
                // The jump lands in the Original, with the way back to the text
                // (docs/ios-originals.md § The jump from the document).
                let from = current ?? .document
                pane = .original
                controller.reveal(page: page, box: box, back: OriginalController.Back(label: String(localized: "editor.back")) {
                    pane = from
                })
            }
        }
        // An excerpt quoted or shown, a backlink marker, a notes conflict: the notes open
        // beside the document, which stays (docs/web.md § Excerpts). The Notes pane shows them
        // already, and the Original is never swapped away for them, as after a quote that
        // landed once the reader had switched to it.
        hooks.showNotes = {
            if current == .document {
                notesBeside = true
            }
        }
        hooks.showDocument = { pane = .document }
        return hooks
    }

    // MARK: The view

    /// The panes with their title, toolbar, sheets and commands.
    private var screen: some View {
        paneContent
            .safeAreaInset(edge: .top, spacing: 0) { exportDownload }
            // The window's title names it in the Window menu; the toolbar draws its own.
            .navigationTitle(model.document.name)
            .toolbar { toolbar }
            .fileExporter(
                isPresented: $exporting,
                document: loader?.file.map { OriginalFileDocument(file: $0) },
                contentType: loader?.contentType ?? .data,
                defaultFilename: NamedOriginal.exportName(model.document.name, contentType: loader?.contentType)
            ) { result in
                if case .failure(let failure) = result, (failure as? CocoaError)?.code != .userCancelled {
                    model.error = failure.localizedDescription
                }
            }
            .fileMover(isPresented: Binding(get: { exportFile != nil }, set: { if !$0 { finishExport() } }), file: exportFile) { result in
                if case .failure(let failure) = result, (failure as? CocoaError)?.code != .userCancelled {
                    model.error = failure.localizedDescription
                }
                finishExport()
            }
            .quickLookPreview($preview)
            .sheet(item: $parseSheet) { sheet in
                ParseSheetView(sheet: sheet, library: library)
            }
            .alert("error.title", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
                Button("action.ok", role: .cancel) {}
            } message: {
                Text(verbatim: model.error ?? "")
            }
            .focusedSceneValue(\.documentCommands, commands)
    }

    var body: some View {
        screen
            .task { await model.load(withText: false) }
            // *Share…* hands over the file under the document's name, linked once it arrives.
            .task(id: [loader?.file?.path, model.document.name]) {
                namedFile = loader?.file.map { NamedOriginal.link($0, name: model.document.name) }
            }
            // The row's state as the library's poll reads it: a parse that finishes opens.
            .onChange(of: row.status) {
                Task {
                    await model.load(withText: false)
                    await editor.reload()
                }
            }
            // A kept file just converted opens on its text once the parse succeeds
            // (docs/ios-originals.md § Converting).
            .onChange(of: row.kind) { old, _ in
                if old == "file" {
                    pane = .document
                }
            }
            // An excerpt shown from the document opens the notes beside it; a locate from the
            // Notes pane shows the document.
            .onChange(of: editor.scrollRequest) { _, request in
                guard let request, let current else { return }
                if request.ref.file == .notes, current == .document {
                    notesBeside = true
                } else if request.ref.file == .document, current == .notes {
                    pane = .document
                }
            }
            .onChange(of: state.showsAIConsent) {
                if !state.showsAIConsent, convertsAfterConsent {
                    convertsAfterConsent = false
                    parseSheet = .convert(row)
                }
            }
            .onChange(of: controller.findFocusRequest) { findFocusRequests += 1 }
            .onAppear {
                if openedPane == nil {
                    openedPane = lastPane
                }
                state.documentLink = documentLink
            }
            .onDisappear {
                if state.documentLink?.documentID == model.documentID {
                    state.documentLink = nil
                }
                Task { await editor.leave() }
            }
    }

    /// What this document lends the Agent column (docs/ios-agent.md § Asked from the
    /// document), as the iOS document hands its Agent view.
    private var documentLink: DocumentLink {
        DocumentLink(
            documentID: model.documentID,
            sectionMarkdown: { [editor] in editor.sectionMarkdown($0.id) },
            showSection: { anchor in
                // An answer's section link opens the text at that section.
                if panes.contains(.document) {
                    pane = .document
                }
                editor.locate(label: "", anchor: anchor, passage: nil)
            },
            reload: { [model, editor] in
                Task {
                    await model.load(withText: false)
                    await editor.reload()
                }
            },
            editor: editor,
            hasNotes: { panes.contains(.notes) },
            addToNotes: { markdown in
                // Where the reader is (docs/mac.md § Windows and menus, *The Agent*, *Add to
                // Notes*): the notes open beside the document and stay in their own pane; the
                // Original stays, and the Agent column shows the status note there.
                let shown = current
                if shown == .document {
                    notesBeside = true
                }
                Task {
                    // An open block is written back first: it writes its file as it was when it
                    // opened, which would drop the blocks added.
                    await editor.close()
                    // Notes no pane has shown are not read yet, as on a document opened on its
                    // Original: blocks added before the read would go when it lands.
                    if !editor.notes.isLoaded {
                        await editor.reload()
                    }
                    // A read already out, as the one after the agent's edit, stands for this
                    // one: `reload()` then returns at once, and the notes land with that read.
                    let deadline = ContinuousClock.now + .seconds(10)
                    while !editor.notes.isLoaded, editor.loadFailure == nil, ContinuousClock.now < deadline {
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    guard editor.notes.isLoaded else {
                        editor.show(String(localized: "notes.load_failed"))
                        return
                    }
                    let first = editor.placed(.notes).count
                    let recorded = editor.undoStepsRecorded
                    await editor.dropIntoNotes(markdown, target: nil, after: true)
                    // Under ⌘Z with the editor's own block actions: each entry of the window's
                    // undo takes back the model's newest step, so every step has its entry.
                    if let undoManager, let last = editor.lastUndoSerial, last > recorded {
                        editor.registerUndo(in: undoManager)
                    }
                    if editor.notes.conflict != nil, shown == .original {
                        // The notes draw a refused save's sheet: they come into sight to ask.
                        pane = .notes
                    } else if shown != .original, editor.placed(.notes).count > first {
                        editor.scrollRequest = EditorModel.ScrollRequest(ref: BlockRef(file: .notes, at: editor.placed(.notes)[first].at), wash: true)
                    }
                }
            }
        )
    }

    @ViewBuilder
    private var paneContent: some View {
        switch current {
        case .document:
            documentPane
        case .notes:
            EditorView(model: editor, file: .notes, hooks: hooks)
        case .original:
            originalPane
        case nil:
            unopened
        }
    }

    /// The document, with the notes beside it when they are asked for.
    private var documentPane: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                if notesBeside, panes.contains(.notes) {
                    NotesColumn(editor: editor, hooks: hooks)
                        .frame(width: NotesGrip.clamped(notesWidth, total: geometry.size.width))
                    NotesGrip(width: $notesWidth, total: geometry.size.width) { notesBeside = false }
                }
                EditorView(model: editor, file: .document, hooks: hooks)
            }
        }
    }

    /// The original; on a PDF the toolbar's find field is PDFKit's over the whole file.
    private var originalPane: some View {
        OriginalPane(model: model, controller: controller, source: source, loader: loader, export: export, quickLook: quickLook)
            .background {
                // ⌘= zooms in too, on a layout where + needs Shift: a key with no menu item.
                if zooms {
                    Button("originals.zoom.in") { controller.zoomIn() }
                        .keyboardShortcut("=", modifiers: .command)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    /// A parse that has no text yet, or failed with no original to show.
    @ViewBuilder
    private var unopened: some View {
        Group {
            if !row.isParsing, model.document.status == "failed" {
                StateSheet(systemImage: "exclamationmark.triangle", title: Text("document.failed"), message: Text("document.failed.hint")) {}
            } else {
                StateSheet(systemImage: "hourglass", title: Text("document.converting"), message: Text("document.converting.hint")) {
                    // The bar, and its count centred under it as the sheet's lines above are.
                    if let progress = row.progress {
                        VStack(spacing: 6) {
                            ProgressView(value: Double(progress.done), total: Double(progress.total))
                                .controlSize(.small)
                                .frame(width: 240)
                            Group {
                                if progress.done < progress.total {
                                    Text("document.progress \(progress.done) \(progress.total)")
                                } else {
                                    Text("files.state.checking")
                                }
                            }
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    /// Return steps to the next hit and ⇧Return to the previous one.
    private static var shiftHeld: Bool {
        NSApp.currentEvent?.modifierFlags.contains(.shift) == true
    }

    // MARK: The toolbar

    /// The toolbar (docs/mac.md § Windows and menus, *A document*): Back and Forward, the
    /// name and the pane switch at the left; at the right the original's zoom, the side
    /// toggles as one group, More and the find field, each in the system's glass.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        DocumentHistory(state: state)
        // On macOS 26.1 and later the name, the side toggles (Outline, Notes Beside or
        // Thumbnails, the Agent), More and find are the last to leave a narrow toolbar; the
        // items that go before them, the pane switch and the zoom, stay at hand in its
        // overflow menu. On 26.0, which has no priority, the toolbar gives way in its own order.
        if #available(macOS 26.1, *) {
            titleItem.visibilityPriority(.high)
        } else {
            titleItem
        }
        // The switch follows the name. It stays put there as the items at the right come and
        // go with the pane and the find query: centred, the toolbar slid it aside whenever
        // they crowded it.
        if panes.count > 1 {
            ToolbarItem(placement: .navigation) {
                Picker("document.pane", selection: Binding(get: { current ?? .document }, set: { show($0) })) {
                    ForEach(panes) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
        ToolbarSpacer(.flexible)
        // The zoom as one group, divided as Back and Forward are: a narrow toolbar sends it
        // to the overflow menu whole, as a Zoom submenu, not − alone left behind.
        if zooms {
            ToolbarItem(placement: .primaryAction) {
                ControlGroup {
                    Button("originals.zoom.out", systemImage: "minus") { controller.zoomOut() }
                        .help(Text("originals.zoom.out"))
                    zoomMenu
                    Button("originals.zoom.in", systemImage: "plus") { controller.zoomIn() }
                        .help(Text("originals.zoom.in"))
                } label: {
                    Label("originals.zoom", systemImage: "plus.magnifyingglass")
                }
                .controlGroupStyle(.navigation)
            }
            ToolbarSpacer(.fixed)
        }
        // Each group its own glass, apart by a fixed space: neighbours share one otherwise.
        if #available(macOS 26.1, *) {
            sideToggles.visibilityPriority(.high)
            ToolbarSpacer(.fixed)
            moreItem.visibilityPriority(.high)
            ToolbarSpacer(.fixed)
            findItems.visibilityPriority(.high)
        } else {
            sideToggles
            ToolbarSpacer(.fixed)
            moreItem
            ToolbarSpacer(.fixed)
            findItems
        }
    }

    /// The name, without glass: the toolbar's title, not a control.
    private var titleItem: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            DocumentTitle(name: model.document.name, isNotSaved: isNotSaved)
        }
        .sharedBackgroundVisibility(.hidden)
    }

    /// What stands beside the document, as one group: the outline, the notes beside it (the
    /// thumbnails on a PDF original) and the Agent (docs/web.md § Result viewer, *The
    /// header*: one capsule of toggles).
    private var sideToggles: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if current == .document, editor.outline.count >= 2 {
                Button("editor.outline", systemImage: "list.bullet.indent") { showsOutline = true }
                    .help(Text("editor.outline"))
                    .popover(isPresented: $showsOutline, arrowEdge: .bottom) {
                        OutlineList(editor: editor, hooks: hooks) { showsOutline = false }
                    }
            }
            if current == .document, panes.contains(.notes) {
                // The notes' own glyph: the sidebar's is the library's, and the thumbnails'.
                Toggle(isOn: $notesBeside) {
                    Label("editor.notes.beside", systemImage: "note.text")
                }
                .help(Text("editor.notes.beside"))
            }
            if current == .original, isPDF, controller.pdfReady {
                Toggle(isOn: Binding(get: { controller.showsThumbnails ?? true }, set: { controller.showsThumbnails = $0 })) {
                    Label("originals.thumbnails", systemImage: "sidebar.squares.leading")
                }
                .help(Text("originals.thumbnails"))
            }
            Toggle(isOn: Bindable(state).showsAgent) {
                Label("agent.title", systemImage: "bubble.left")
            }
            .help(Text("agent.title"))
        }
    }

    /// More (docs/ios-originals.md § The More menu), built when it opens.
    private var moreItem: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                moreItems
            } label: {
                Label("originals.more", systemImage: "ellipsis")
            }
            .menuIndicator(.hidden)
            .help(Text("originals.more"))
        }
    }

    /// Find: while a query is in, the counter and its steps before the field, which stays put
    /// as they come and go; the field keeps its shape, over the text or PDFKit's over the
    /// whole file.
    @ToolbarContentBuilder
    private var findItems: some ToolbarContent {
        if let counter = findCounter {
            ToolbarItemGroup(placement: .primaryAction) {
                // Clear of the glass's rounded edge, which the field shares.
                counter
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .padding(.leading, 8)
                Button("editor.find.previous", systemImage: "chevron.up") { findStep(forward: false) }
                    .disabled(!canStepFind)
                    .help(Text("editor.find.previous"))
                Button("editor.find.next", systemImage: "chevron.down") { findStep(forward: true) }
                    .disabled(!canStepFind)
                    .help(Text("editor.find.next"))
            }
        }
        if current == .document {
            ToolbarItem(placement: .primaryAction) {
                ToolbarSearchField(
                    text: Bindable(editor).findQuery, prompt: String(localized: "editor.find.placeholder"), focusRequests: findFocusRequests,
                    onSubmit: { editor.stepHit(forward: !Self.shiftHeld) },
                    width: 200
                )
            }
        } else if current == .original, isPDF {
            ToolbarItem(placement: .primaryAction) {
                ToolbarSearchField(
                    text: Bindable(controller.find).query, prompt: String(localized: "originals.find.field"), focusRequests: findFocusRequests,
                    onSubmit: {
                        if Self.shiftHeld {
                            controller.find.previous()
                        } else {
                            controller.find.next()
                        }
                    },
                    width: 200
                )
            }
        }
    }

    /// The level, which opens fit and the presets with the current one ticked; a fit ticks
    /// only the fit, a level between presets nothing (docs/ios-originals.md § Zoom).
    private var zoomMenu: some View {
        let scale = controller.zoomScale
        let selection = Binding<Int>(
            get: {
                guard let scale else { return -2 }
                if controller.isFit { return -1 }
                let percent = Zoom.percent(scale)
                return Zoom.presets.contains { Zoom.percent($0) == percent } ? percent : -2
            },
            set: { tag in
                if tag == -1 {
                    controller.zoomToFit()
                } else if tag > 0 {
                    controller.zoom(.scale(Double(tag) / 100))
                }
            }
        )
        return Menu {
            Picker("originals.zoom", selection: selection) {
                Text(isPDF ? LocalizedStringKey("originals.zoom.fit_width") : LocalizedStringKey("originals.zoom.fit_window")).tag(-1)
                Divider()
                ForEach(Zoom.presets, id: \.self) { preset in
                    Text(verbatim: preset.formatted(.percent.precision(.fractionLength(0)))).tag(Zoom.percent(preset))
                }
            }
            .pickerStyle(.inline)
            Button("originals.zoom.actual_size") { controller.zoomToActualSize() }
        } label: {
            // A width that holds 1600%: the toolbar measures a hidden-indicator menu short.
            Text(verbatim: scale?.formatted(.percent.precision(.fractionLength(0))) ?? "–")
                .monospacedDigit()
                .frame(width: 46)
        }
        .menuIndicator(.hidden)
        .help(Text("originals.zoom"))
        .accessibilityLabel(scale.map { level in
            controller.isFit
                ? Text("originals.zoom.level.fit \(level.formatted(.percent.precision(.fractionLength(0))))")
                : Text("originals.zoom.level \(level.formatted(.percent.precision(.fractionLength(0))))")
        } ?? Text("originals.zoom"))
    }

    // MARK: Find

    /// The find field's counter while a query is in: the document's hits, or PDFKit's over
    /// the whole file (docs/ios-originals.md § Find). One field, so one wording for its place
    /// and for no hit over either, as on the web (docs/mac.md § Windows and menus).
    private var findCounter: Text? {
        switch current {
        case .document:
            guard !editor.findQuery.isEmpty else { return nil }
            return editor.hits.isEmpty ? Text("editor.find.none") : Text("originals.find.position \(editor.currentHit + 1) \(editor.hits.count)")
        case .original where isPDF:
            switch controller.find.state.counter {
            case .idle: return nil
            case .searching: return Text("originals.find.searching")
            case .position(let index, let total): return Text("originals.find.position \(index) \(total)")
            case .noResults: return Text("editor.find.none")
            case .noText: return Text("originals.find.no_text")
            }
        default:
            return nil
        }
    }

    private var canStepFind: Bool {
        current == .original ? controller.find.state.canStep : !editor.hits.isEmpty
    }

    private func findStep(forward: Bool) {
        if current == .original {
            forward ? controller.find.next() : controller.find.previous()
        } else {
            editor.stepHit(forward: forward)
        }
    }

    // MARK: More

    /// The title's ⋯ menu, built when it opens (docs/ios-originals.md § The More menu): the
    /// facts, the parse's own actions as the Files list has them, the view's own items, then
    /// the file.
    @ViewBuilder
    private var moreItems: some View {
        Section {
            facts
        } header: {
            Text(model.document.kind == "file" ? LocalizedStringKey("originals.facts.file") : LocalizedStringKey("originals.facts.parse"))
        }
        Section {
            parseItems
        }
        if current == .original, isPDF, controller.pdfReady {
            Section {
                Toggle("originals.thumbnails", isOn: Binding(get: { controller.showsThumbnails ?? true }, set: { controller.showsThumbnails = $0 }))
            }
        }
        Section {
            fileItems
        }
    }

    @ViewBuilder
    private var facts: some View {
        let document = model.document
        if let kind = OriginalFacts.kind(loader?.contentType ?? OriginalKind.type(name: document.name, mediaType: document.mediaType)) {
            Text("originals.facts.kind \(kind)")
        }
        if source?.viewer == .image || source?.viewer == .player, let size = controller.pixelSize, let dimensions = OriginalFacts.dimensions(size) {
            Text("originals.facts.dimensions \(dimensions)")
        }
        if source?.viewer == .player, let seconds = controller.duration, let duration = OriginalFacts.duration(seconds) {
            Text("originals.facts.duration \(duration)")
        }
        if isPDF, let pages = controller.pdf?.document?.pageCount ?? document.pageCount, pages > 0 {
            Text("originals.facts.pages \(pages)")
        }
        if let bytes = document.sizeBytes {
            Text("originals.facts.size \(OriginalFacts.size(bytes))")
        }
        if let created = document.createdAt {
            Text("originals.facts.added \(created.formatted(date: .abbreviated, time: .shortened))")
        }
        Text("originals.facts.location \(OriginalFacts.location(path: document.path) ?? String(localized: "originals.facts.location.root"))")
    }

    /// *Convert to Markdown…* on a PDF or an image kept as a file (docs/ios-originals.md
    /// § Converting), through the Files list's sheet (`ParseSheet`). Retrying and
    /// re-converting stay in the Files list's menu, as on the web: the viewer has neither.
    @ViewBuilder
    private var parseItems: some View {
        let document = model.document
        if document.kind == "file", FileRow.convertible(document) {
            Button("originals.convert") { startConvert() }
                .disabled(!canConvert)
            if app.me != nil, !canConvert {
                Text("originals.convert.not_accepted")
            }
        }
    }

    @ViewBuilder
    private var fileItems: some View {
        Button("originals.export") { export() }
            .disabled(loader?.isLoading == true || exportingText || APIClient.downloadRoute(for: model.document) == nil)
        if let file = loader?.file {
            // Each under the document's name, not the cache's `<id>.<ext>`.
            ShareLink(item: namedFile ?? file) { Text("originals.share") }
            Button("action.quick_look") { preview = NamedOriginal.link(file, name: model.document.name) }
            Button("originals.open_default") { openURL(NamedOriginal.link(file, name: model.document.name)) }
        } else if let source, let loader, !source.downloadsOnOpen {
            Button("originals.download") { Task { await loader.load() } }
                .disabled(loader.isLoading)
        }
    }

    // MARK: Converting

    /// The parse agent takes the file's type (`accepted_media_types` of `GET /api/me`).
    private var canConvert: Bool {
        guard let limits = app.me?.limits else { return false }
        let mediaType = model.document.mediaType
            ?? OriginalKind.type(name: model.document.name, mediaType: nil)?.preferredMIMEType
        return mediaType.map { limits.acceptedMediaTypes.contains($0) } ?? false
    }

    /// The AI notice first, the first time on this device and account
    /// (docs/ios-originals.md § Converting).
    private func startConvert() {
        if app.hasAIConsent {
            parseSheet = .convert(row)
        } else {
            state.heldAction = { convertsAfterConsent = true }
            state.showsAIConsent = true
        }
    }

    // MARK: Export and Quick Look

    /// The original's bytes as downloaded, never a copy PDFKit re-wrote; downloaded first when
    /// not here. A markdown document's text is read under its name (docs/ios-originals.md
    /// § Export).
    private func export() {
        guard let loader else {
            exportText()
            return
        }
        if loader.file != nil {
            exporting = true
            return
        }
        exportsWhenLoaded = true
        Task {
            await loader.load()
            if exportsWhenLoaded, loader.file != nil {
                exporting = true
            } else if exportsWhenLoaded, current != .original, case .failed(let failure) = loader.state {
                // The Original pane shows a failure itself; another pane shows it here. A
                // Cancel is the reader's own, and signing out has its own screen.
                switch failure {
                case .network: model.error = String(localized: "originals.failure.network")
                case .gone: model.error = String(localized: "originals.failure.gone")
                case .refused(let message): model.error = message
                case .stopped, .signedOut: break
                }
            }
            exportsWhenLoaded = false
        }
    }

    /// A markdown document's text, downloaded under its name. A failure is this screen's
    /// alert, not the Files list's banner, which `LibraryModel.download` would report to.
    private func exportText() {
        exportingText = true
        Task {
            defer { exportingText = false }
            do {
                exportFile = try await app.api.downloadNamed(model.document)
            } catch {
                // Signing out has its own screen, and a cancel is the reader's own.
                switch error {
                case is SignedOutError, is CancellationError: break
                case let failure as URLError where failure.code == .cancelled: break
                default: model.error = error.localizedDescription
                }
            }
        }
    }

    /// Export… on the Document or the Notes pane downloads the original where its pane, which
    /// shows the download, is not on screen: its progress and Cancel over this pane
    /// (docs/ios-originals.md § Export).
    @ViewBuilder
    private var exportDownload: some View {
        if exportsWhenLoaded, current != .original, let loader {
            DownloadBanner(loader: loader)
        }
    }

    private func quickLook() {
        guard let loader else { return }
        if let file = loader.file {
            preview = NamedOriginal.link(file, name: model.document.name)
            return
        }
        Task {
            await loader.load()
            preview = loader.file.map { NamedOriginal.link($0, name: model.document.name) }
        }
    }

    private func finishExport() {
        if let exportFile {
            try? FileManager.default.removeItem(at: exportFile.deletingLastPathComponent())
        }
        exportFile = nil
    }

    // MARK: The menu bar

    /// What the menu bar's File, Edit and View items act on while this document shows.
    private var commands: DocumentCommands {
        var commands = DocumentCommands(panes: panes, current: current)
        commands.show = { show($0) }
        commands.toggleAgent = { state.showsAgent.toggle() }
        if current == .document, editor.outline.count >= 2 {
            commands.showOutline = { showsOutline = true }
        }
        // Ticked while the notes stand beside the document on screen. From the Notes or the
        // Original pane it shows the Document with them beside it.
        if panes.contains(.document), panes.contains(.notes) {
            commands.notesBeside = current == .document && notesBeside
            commands.toggleNotesBeside = {
                if current == .document {
                    notesBeside.toggle()
                } else {
                    notesBeside = true
                    show(.document)
                }
            }
        }
        if zooms {
            commands.zoom = { controller.zoom($0) }
        }
        switch current {
        case .document:
            commands.find = { findFocusRequests += 1 }
            if !editor.hits.isEmpty {
                commands.findNext = { editor.stepHit(forward: true) }
                commands.findPrevious = { editor.stepHit(forward: false) }
            }
        case .original where isPDF && controller.pdfReady:
            commands.find = { controller.showFind() }
            if controller.find.state.canStep {
                commands.findNext = { controller.find.next() }
                commands.findPrevious = { controller.find.previous() }
            }
        default:
            break
        }
        if APIClient.downloadRoute(for: model.document) != nil, loader?.isLoading != true, !exportingText {
            commands.exportOriginal = { export() }
        }
        return commands
    }
}
