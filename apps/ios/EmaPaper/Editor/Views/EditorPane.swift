import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// What the editor asks of the screen around it (docs/ios-editor.md § Asking the agent,
/// § Layout).
struct EditorHooks {
    /// *Ask the Agent*, *Translate*, a skill run on a block or a selection.
    var onAsk: @MainActor (AgentAsk) -> Void = { _ in }
    /// *Show in original*: the block's page and, for a figure, its `yxyx_norm1000` box;
    /// empty for any other block.
    var onReveal: (@MainActor (_ page: Int, _ box: [Int]) -> Void)?
    /// Bring the other file into sight, where it is another pane.
    var showNotes: @MainActor () -> Void = {}
    var showDocument: @MainActor () -> Void = {}
    /// The cap on an inserted picture, from `GET /api/me`.
    var imageMaxBytes: Int?
}

/// One of the two files as a column of blocks: the document or the notes
/// (docs/ios-editor.md § Reading, § Editing, § Notes).
struct EditorPane: View {
    let model: EditorModel
    let file: UndoFile
    var hooks = EditorHooks()
    @AppStorage("reader.margins") private var margins = "standard"
    @State private var washed: BlockRef?
    @State private var imagePlace: (file: UndoFile, at: BlockAt?, after: Bool)?
    @State private var choosesImage = false
    @State private var picksPhoto = false
    @State private var picksFile = false
    @State private var photo: PhotosPickerItem?
    @FocusState private var isFocused: Bool

    private static var isPointer: Bool { ProcessInfo.processInfo.isMacCatalystApp }

    /// The column's share of a pane wider than 900 pt (docs/web.md § Body margins).
    private var fraction: CGFloat {
        switch margins {
        case "none": 1
        case "narrow": 0.85
        case "wide": 0.55
        case "widest": 0.4
        default: 0.7
        }
    }

    private enum Item: Identifiable {
        case block(PlacedBlock)
        case editor(EditorModel.Editing)
        case fold(BlockAt, Int)

        var id: String {
            switch self {
            case .block(let entry): "b\(entry.at.page).\(entry.at.index)"
            case .editor(let editing): "editor-\(editing.ref.file == .document ? "d" : "n")\(editing.ref.at.page).\(editing.ref.at.index)"
            case .fold(let at, _): "f\(at.page).\(at.index)"
            }
        }
    }

    /// The rows drawn: the visible blocks, the open editor in place of the blocks it holds,
    /// a fold note under a collapsed heading. Comments draw nothing.
    private var items: [Item] {
        let placed = model.placed(file)
        let editing = model.editing?.ref.file == file ? model.editing : nil
        let hidden = file == .document ? model.folds.hidden : []
        var items: [Item] = []
        var editorDrawn = false
        for entry in placed {
            if let editing, !editorDrawn,
               entry.at.page > editing.ref.at.page || (entry.at.page == editing.ref.at.page && entry.at.index >= editing.ref.at.index) {
                items.append(.editor(editing))
                editorDrawn = true
            }
            if let editing, entry.at.page == editing.ref.at.page, entry.at.index >= editing.ref.at.index, entry.at.index < editing.ref.at.index + editing.span {
                continue
            }
            guard !hidden.contains(entry.at), !entry.block.isComment else { continue }
            items.append(.block(entry))
            if file == .document, let count = model.folds.counts[entry.at] {
                items.append(.fold(entry.at, count))
            }
        }
        if let editing, !editorDrawn {
            items.append(.editor(editing))
        }
        return items
    }

    var body: some View {
        GeometryReader { geometry in
            let padding: CGFloat = UIDevice.current.userInterfaceIdiom == .phone ? 20 : 32
            let width = geometry.size.width > 900 ? geometry.size.width * fraction : geometry.size.width
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if model.placed(file).isEmpty && model.editing?.ref.file != file {
                            emptyState
                        }
                        ForEach(items) { item in
                            row(item)
                        }
                        // A click below the end starts a new paragraph there.
                        Color.clear
                            .frame(height: 120)
                            .contentShape(Rectangle())
                            .onTapGesture { Task { await model.openNew(file) } }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, padding)
                    .padding(.vertical, 20)
                    .frame(width: max(0, width))
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onScrollTargetVisibilityChange(idType: String.self) { ids in
                    guard file == .document else { return }
                    let first = ids.compactMap(Self.blockAt).min()
                    model.topBlock = first
                    if let first { model.reached(first) }
                }
                .onChange(of: model.scrollRequest) { _, request in
                    handle(request, proxy)
                }
                // A request made while this pane was not shown (a locate from the notes on
                // an iPhone) is taken once it is.
                .task {
                    try? await Task.sleep(for: .milliseconds(150))
                    handle(model.scrollRequest, proxy)
                }
            }
        }
        .focusable()
        .focused($isFocused)
        // A selected block takes the keyboard.
        .onChange(of: selectionKey) { if selectionKey != nil { isFocused = true } }
        .focusEffectDisabled()
        .onKeyPress(phases: .down, action: keyPress)
        .confirmationDialog("editor.image.insert", isPresented: $choosesImage) {
            Button("editor.image.photos") { picksPhoto = true }
            Button("editor.image.files") { picksFile = true }
        }
        .photosPicker(isPresented: $picksPhoto, selection: $photo, matching: .images)
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.png, .jpeg, .image]) { result in
            if case .success(let url) = result {
                Task { await insert(url: url, filename: url.lastPathComponent) }
            }
        }
        .onChange(of: photo) {
            guard let photo else { return }
            self.photo = nil
            Task {
                guard let data = try? await photo.loadTransferable(type: Data.self) else { return }
                let type = photo.supportedContentTypes.contains(where: { $0.conforms(to: .jpeg) }) ? "jpg" : "png"
                let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(type)")
                guard (try? data.write(to: file)) != nil else { return }
                defer { try? FileManager.default.removeItem(at: file) }
                await insert(url: file, filename: "image.\(type)")
            }
        }
    }

    private func handle(_ request: EditorModel.ScrollRequest?, _ proxy: ScrollViewProxy) {
        guard let request, request.ref.file == file else { return }
        model.scrollRequest = nil
        withAnimation { proxy.scrollTo("b\(request.ref.at.page).\(request.ref.at.index)", anchor: .top) }
        if request.wash {
            washed = request.ref
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                if washed == request.ref { washed = nil }
            }
        }
    }

    private var selectionKey: String? {
        model.selection.map { "\($0.file == .document ? "d" : "n")\($0.first.page).\($0.first.index)-\($0.last.page).\($0.last.index)" }
    }

    private static func blockAt(_ id: String) -> BlockAt? {
        guard id.hasPrefix("b") else { return nil }
        let parts = id.dropFirst().split(separator: ".").compactMap { Int($0) }
        return parts.count == 2 ? BlockAt(page: parts[0], index: parts[1]) : nil
    }

    @ViewBuilder
    private var emptyState: some View {
        if file == .notes {
            Button {
                Task { await model.openNew(.notes) }
            } label: {
                Text("editor.notes.placeholder")
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .disabled(!model.isEditable)
        }
    }

    @ViewBuilder
    private func row(_ item: Item) -> some View {
        switch item {
        case .editor(let editing):
            BlockEditor(editing: editing, model: model, actions: selectionActions(BlockRef(file: file, at: editing.ref.at)), onAsk: hooks.onAsk) {
                imagePlace = (file, editing.ref.at, false)
                choosesImage = true
            }
            .id(item.id)
        case .fold(let at, let count):
            Button {
                model.toggleFold(at)
            } label: {
                Label(String(localized: "editor.fold.note \(count)"), systemImage: "ellipsis")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("editor.fold.expand_note \(count)"))
            .id(item.id)
        case .block(let entry):
            BlockRow(
                entry: entry, file: file, model: model, hooks: hooks,
                isWashed: washed == BlockRef(file: file, at: entry.at),
                isPointer: Self.isPointer,
                actions: selectionActions(BlockRef(file: file, at: entry.at)),
                insertImage: { after in
                    imagePlace = (file, entry.at, after)
                    choosesImage = true
                }
            )
            .id(item.id)
        }
    }

    private func selectionActions(_ ref: BlockRef) -> SelectionActions {
        let onAsk = hooks.onAsk
        let showNotes = hooks.showNotes
        var quote: (@MainActor (String) -> Void)?
        if file == .document {
            quote = { markdown in
                Task {
                    if await model.quoteInNotes(markdown, at: ref.at) != nil { showNotes() }
                }
            }
        }
        return SelectionActions(
            ask: { markdown in onAsk(AgentAsk(selection: markdown, section: nil, command: nil, send: false)) },
            quote: quote,
            skills: model.skills,
            runSkill: { name, markdown in onAsk(AgentAsk(selection: markdown, section: nil, command: name, send: true)) }
        )
    }

    private func insert(url: URL, filename: String) async {
        guard let place = imagePlace else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let mediaType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
        await model.insertImage(file: url, filename: filename, mediaType: mediaType, into: place.file, near: place.at, after: place.after, maxBytes: hooks.imageMaxBytes)
    }

    // MARK: The keyboard's block selection

    private func keyPress(_ press: KeyPress) -> KeyPress.Result {
        guard model.editing == nil else { return .ignored }
        let shift = press.modifiers.contains(.shift)
        let command = press.modifiers.contains(.command)
        guard let selected = model.selection, selected.file == file else { return .ignored }
        let rows = file == .document ? model.rows : BlockRules.rows(model.notesPlaced, BlockRules.Folds())
        switch press.key {
        case .upArrow, .downArrow:
            let down = press.key == .downArrow
            if command, shift {
                Task { await model.move(file, first: selected.first, last: selected.last, down: down) }
                return .handled
            }
            let edge = down ? selected.last : selected.first
            guard let index = rows.firstIndex(where: { $0.first <= edge && edge <= $0.last }) else { return .handled }
            let next = index + (down ? 1 : -1)
            guard rows.indices.contains(next) else { return .handled }
            if shift {
                model.selection = down ? (file, selected.first, rows[next].last) : (file, rows[next].first, selected.last)
            } else {
                model.selection = (file, rows[next].first, rows[next].last)
            }
            model.scrollRequest = EditorModel.ScrollRequest(ref: BlockRef(file: file, at: rows[next].first), wash: false)
            return .handled
        case .return:
            Task { await model.open(BlockRef(file: file, at: selected.first)) }
            return .handled
        case .delete, .deleteForward:
            Task { await model.delete(file, first: selected.first, last: selected.last) }
            return .handled
        case .escape:
            model.selection = nil
            return .handled
        default:
            if command, shift, press.characters.lowercased() == "c" {
                UIPasteboard.general.string = model.markdown(file, first: selected.first, last: selected.last)
                model.show(String(localized: "editor.status.copied"))
                return .handled
            }
            return .ignored
        }
    }
}

/// One block in the column: its content, the selection's and the wash's tint, the fold
/// chevron of a heading, the backlink marker, the block menu, the drag and the drop.
private struct BlockRow: View {
    let entry: PlacedBlock
    let file: UndoFile
    let model: EditorModel
    let hooks: EditorHooks
    let isWashed: Bool
    let isPointer: Bool
    let actions: SelectionActions
    let insertImage: (_ after: Bool) -> Void
    @State private var isHovered = false
    @State private var height: CGFloat = 1
    @State private var dropAfter: Bool?

    private var ref: BlockRef { BlockRef(file: file, at: entry.at) }

    /// The run a menu acts on: the selection holding this block, else this block.
    private var run: (first: BlockAt, last: BlockAt) {
        if let selection = model.selection, selection.file == file, selection.first <= entry.at, entry.at <= selection.last {
            return (selection.first, selection.last)
        }
        return (entry.at, entry.at)
    }

    private var isSelected: Bool {
        guard let selection = model.selection, selection.file == file else { return false }
        return selection.first <= entry.at && entry.at <= selection.last
    }

    var body: some View {
        BlockContent(
            block: entry.block, model: model, file: file,
            highlights: file == .document ? model.hits(in: entry.at) : [],
            actions: actions,
            onTap: tapped
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(isWashed ? Color.yellow.opacity(0.22) : (isSelected ? Color.accentColor.opacity(0.12) : .clear))
                .padding(-4)
        }
        .overlay(alignment: .topLeading) { gutter }
        .overlay(alignment: .topTrailing) { backlink }
        .overlay(alignment: dropAfter == true ? .bottom : .top) {
            if dropAfter != nil {
                Rectangle().fill(Color.accentColor).frame(height: 2).offset(y: dropAfter == true ? 7 : -7)
            }
        }
        .onHover { isHovered = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = max(1, $0) }
        .contextMenu { BlockMenu(entry: entry, file: file, run: run, model: model, hooks: hooks, insertImage: insertImage) }
        .onDrag {
            let markdown = model.markdown(file, first: run.first, last: run.last)
            model.dragging = (file, run.first, run.last, markdown)
            return NSItemProvider(object: markdown as NSString)
        }
        .onDrop(of: [.plainText], delegate: RowDrop(ref: ref, height: height, model: model, dropAfter: $dropAfter))
    }

    private func tapped(_ offset: Int) {
        guard model.isEditable else { return }
        // On a touch screen the first tap selects, the second edits; a click edits.
        if isPointer || file == .notes || (isSelected && run.first == run.last) {
            Task { await model.open(ref, caret: offset) }
        } else {
            model.selection = (file, entry.at, entry.at)
        }
    }

    @ViewBuilder
    private var gutter: some View {
        HStack(spacing: 2) {
            if isPointer, isHovered || isSelected {
                Menu {
                    BlockMenu(entry: entry, file: file, run: run, model: model, hooks: hooks, insertImage: insertImage)
                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 20)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(Text("editor.menu.handle"))
            }
            if file == .document, entry.block.isHeading, model.slug(at: entry.at) != nil {
                Button {
                    model.toggleFold(entry.at)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(model.isCollapsed(entry.at) ? 0 : 90))
                        .foregroundStyle(.tertiary)
                        .frame(width: 14, height: 20)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(LocalizedStringKey(model.isCollapsed(entry.at) ? "editor.fold.expand" : "editor.fold.collapse")))
            }
        }
        .offset(x: -(isPointer ? 34 : 18))
    }

    @ViewBuilder
    private var backlink: some View {
        if file == .document, model.markers[entry.at] != nil {
            Button {
                model.showExcerpt(for: entry.at)
                hooks.showNotes()
            } label: {
                Image(systemName: "quote.bubble")
                    .font(.caption)
                    .foregroundStyle(.tint)
            }
            .buttonStyle(.plain)
            .offset(x: 18)
            .accessibilityLabel(Text("editor.menu.see_excerpt"))
        }
    }
}

/// A drop on a block's upper or lower half.
private struct RowDrop: DropDelegate {
    let ref: BlockRef
    let height: CGFloat
    let model: EditorModel
    @Binding var dropAfter: Bool?

    func validateDrop(info: DropInfo) -> Bool {
        model.dragging != nil
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        dropAfter = info.location.y > height / 2
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        dropAfter = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let after = info.location.y > height / 2
        dropAfter = nil
        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let text = object as? NSString else { return }
            let markdown = String(text)
            Task { @MainActor in _ = await model.drop(markdown, on: ref, after: after) }
        }
        return true
    }
}

/// The block menu (docs/ios-editor.md § Editing, *The block menu*), the web's groups.
struct BlockMenu: View {
    let entry: PlacedBlock
    let file: UndoFile
    let run: (first: BlockAt, last: BlockAt)
    let model: EditorModel
    let hooks: EditorHooks
    let insertImage: (_ after: Bool) -> Void

    private var isRun: Bool { run.first != run.last }

    private var askTitle: String {
        if isRun { return String(localized: "editor.menu.ask.blocks") }
        switch BlockRules.askKind(entry.block) {
        case .paragraph: return String(localized: "editor.menu.ask.paragraph")
        case .section: return String(localized: "editor.menu.ask.section")
        case .formula: return String(localized: "editor.menu.ask.formula")
        case .block: return String(localized: "editor.menu.ask.block")
        }
    }

    private var translateTitle: String {
        if isRun { return String(localized: "editor.menu.translate.blocks") }
        switch BlockRules.askKind(entry.block) {
        case .paragraph: return String(localized: "editor.menu.translate.paragraph")
        case .section: return String(localized: "editor.menu.translate.section")
        default: return String(localized: "editor.menu.translate.block")
        }
    }

    var body: some View {
        Section {
            Button(askTitle, systemImage: "sparkles") {
                hooks.onAsk(model.ask(file, first: run.first, last: run.last, translate: false))
            }
            if model.canTranslate, isRun || BlockRules.translatable(entry.block) {
                Button(translateTitle, systemImage: "character.book.closed") {
                    hooks.onAsk(model.ask(file, first: run.first, last: run.last, translate: true))
                }
            }
        }
        Section {
            if file == .document {
                Button("editor.menu.quote", systemImage: "text.quote") {
                    let markdown = model.markdown(file, first: run.first, last: run.last)
                    Task {
                        if await model.quoteInNotes(markdown, at: run.first) != nil { hooks.showNotes() }
                    }
                }
                if model.markers[entry.at] != nil {
                    Button("editor.menu.see_excerpt", systemImage: "quote.bubble") {
                        model.showExcerpt(for: entry.at)
                        hooks.showNotes()
                    }
                }
            }
            Button("editor.menu.copy_markdown", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = model.markdown(file, first: run.first, last: run.last)
                model.show(String(localized: "editor.status.copied"))
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            if file == .document {
                Button("editor.menu.copy_link", systemImage: "link") {
                    if let link = model.link(to: entry.at) {
                        UIPasteboard.general.string = link
                        model.show(String(localized: "editor.status.link_copied"))
                    } else {
                        model.show(String(localized: "editor.status.copy_failed"))
                    }
                }
                if let reveal = hooks.onReveal {
                    Button("editor.menu.show_in_original", systemImage: "doc.viewfinder") {
                        var box: [Int] = []
                        if case .figure(_, _, let bbox, _) = entry.block.kind { box = bbox }
                        var page = model.pageNumber(entry.at)
                        if case .figure(_, let own, _, _) = entry.block.kind { page = own }
                        reveal(page, box)
                    }
                }
            }
        }
        Section {
            if model.isEditable {
                Menu("editor.menu.turn_into", systemImage: "arrow.triangle.2.circlepath") {
                    let current = Canonical.kindName(entry.block)
                    ForEach(TurnKind.allCases, id: \.self) { kind in
                        Button {
                            Task { await model.turn(file, first: run.first, last: run.last, into: kind) }
                        } label: {
                            if current == kind, !isRun {
                                Label(kind.title, systemImage: "checkmark")
                            } else {
                                Text(kind.title)
                            }
                        }
                    }
                }
                Button("editor.menu.move_up", systemImage: "arrow.up") {
                    Task { await model.move(file, first: run.first, last: run.last, down: false) }
                }
                Button("editor.menu.move_down", systemImage: "arrow.down") {
                    Task { await model.move(file, first: run.first, last: run.last, down: true) }
                }
                Button("editor.menu.insert_image", systemImage: "photo") { insertImage(true) }
            }
            if file == .document, entry.block.isHeading, model.slug(at: entry.at) != nil {
                Button(LocalizedStringKey(model.isCollapsed(entry.at) ? "editor.fold.expand" : "editor.fold.collapse"), systemImage: "chevron.down") {
                    model.toggleFold(entry.at)
                }
            }
        }
        if model.isEditable {
            Section {
                Button("editor.menu.delete", systemImage: "trash", role: .destructive) {
                    Task { await model.delete(file, first: run.first, last: run.last) }
                }
            }
        }
    }
}
