import Foundation
import Observation

/// Where a block of one of the two files sits.
struct BlockRef: Hashable, Sendable {
    var file: UndoFile
    var at: BlockAt
}

/// One open document's text and notes, as the editor reads, edits and saves them
/// (docs/ios-editor.md). Every change goes through here: the derived blocks, outline, folds
/// and excerpt markers are recomputed from the text after each.
@MainActor
@Observable
final class EditorModel {
    /// The note under the toolbar: what an action did, and whether *Undo* takes it back.
    struct StatusNote: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var offersUndo = false
    }

    /// Where *Back* returns: the block that was at the top before a jump.
    struct WayBack: Equatable {
        var at: BlockAt
        /// The heading of that place's section; nil at the top.
        var heading: String?
    }

    /// A request to the views to bring a block into sight; `id` makes a repeat a new one.
    struct ScrollRequest: Equatable {
        let id = UUID()
        var ref: BlockRef
        /// Wash the block once it is there.
        var wash: Bool
    }

    /// The block an editor is open on, and the file as it was when it opened: the editor's
    /// markdown replaces that block in that text, so Enter can make several blocks.
    struct Editing: Equatable {
        var ref: BlockRef
        var base: String
        var original: ResultBlock
        /// How many blocks the editor's markdown reads as now: the views draw the editor in
        /// place of all of them.
        var span: Int = 1
        /// Where the caret goes when it opens, in the editor's text.
        var caret: Int?
        /// A paragraph not yet in the file, after its last block.
        var isNew = false
    }

    struct FindHit: Equatable {
        var at: BlockAt
        /// In the text the block draws (`ProseLines.string`); nil for a block without one.
        var range: NSRange?
    }

    let documentID: Int
    let api: EditorAPI
    let caches: AccountCaches
    let userID: Int?
    private let defaults: UserDefaults

    let document: ContentSaver
    let notes: ContentSaver

    private(set) var pages: [PageBlocks] = []
    private(set) var placed: [PlacedBlock] = []
    private(set) var outline: [OutlineEntry] = []
    private(set) var notesPages: [PageBlocks] = []
    private(set) var notesPlaced: [PlacedBlock] = []
    private(set) var matches: [ExcerptMatch] = []
    private(set) var markers: [BlockAt: [ExcerptMatch]] = [:]

    /// The headings collapsed, by slug, as remembered.
    private(set) var collapsed: Set<String> = []
    /// Sections a jump or a find hit opened, leaving the remembered folds as they were.
    private var opened: Set<String> = []
    private(set) var folds = BlockRules.Folds()
    private(set) var rows: [BlockRules.Row] = []

    var editing: Editing?
    /// The blocks the keyboard selected: a run in one file.
    var selection: (file: UndoFile, first: BlockAt, last: BlockAt)?
    private(set) var status: StatusNote?
    private(set) var wayBack: WayBack?
    private var wayBackSince = Date.distantPast
    var scrollRequest: ScrollRequest?
    /// The first block that shows, as the document's view reports it.
    var topBlock: BlockAt?
    /// The blocks a drag of this editor's carries, to tell a move from text dropped in.
    var dragging: (file: UndoFile, first: BlockAt, last: BlockAt, markdown: String)?
    /// Hands the open line editor's last change on at once: closing never loses the change
    /// its short pause holds.
    @ObservationIgnored var editorFlush: (@MainActor () -> Void)?
    private(set) var skills: [EditorSkill] = []
    /// Why the content could not be read; nil once it was.
    private(set) var loadFailure: String?
    /// The content answered once: the copy is editable from then on.
    private(set) var isLoaded = false
    private var history = UndoHistory()
    private var reloadPending = false
    /// Closes whose save is out. No editor opens meanwhile: one opened on the text as it was
    /// would write back over the block action, Undo or Redo the close was made for.
    private var closing = 0
    private var isReloading = false
    /// How many times the server's copy replaced each file's text (a reload, a 409, the
    /// notes' conflict settled for theirs): a block action chosen before one acts on places
    /// that moved. See `replacements(_:)`.
    @ObservationIgnored private var replacedDocument = 0
    @ObservationIgnored private var replacedNotes = 0
    private var statusTask: Task<Void, Never>?
    /// How long a status note with *Undo* stays: 8 s on a touch screen.
    var undoNoteSeconds = 8.0

    var findQuery = "" {
        didSet { if findQuery != oldValue { computeHits(keepingCurrent: false) } }
    }
    private(set) var hits: [FindHit] = []
    private(set) var currentHit = 0

    /// The cached copy shown before the content answers, from the same file the document
    /// model keeps (docs/ios.md § Caches).
    private static func cacheName(_ id: Int) -> String { "doc-\(id).md" }
    private static let foldsKey = "editor.folds"

    init(documentID: Int, api: APIClient, caches: AccountCaches, userID: Int?, defaults: UserDefaults = .standard, saveDelay: Duration = .milliseconds(1200)) {
        self.documentID = documentID
        let editorAPI = EditorAPI(api: api, documentID: documentID)
        self.api = editorAPI
        self.caches = caches
        self.userID = userID
        self.defaults = defaults
        var cached = ""
        if let userID, let data = caches.read(Self.cacheName(documentID), userID: userID) {
            cached = String(decoding: data, as: UTF8.self)
        }
        // One read of the content serves both files' conflicts.
        let fetchDocument: @MainActor () async throws -> (text: String, revision: String) = {
            let content = try await editorAPI.content()
            return (content.markdown, content.revision)
        }
        let fetchNotes: @MainActor () async throws -> (text: String, revision: String) = {
            let content = try await editorAPI.content()
            return (content.notes, content.notesRevision)
        }
        document = ContentSaver(
            text: cached, policy: .reload, delay: saveDelay,
            save: { text, base in try await editorAPI.saveContent(text, baseRevision: base) },
            fetch: fetchDocument
        )
        notes = ContentSaver(
            policy: .offer, delay: saveDelay,
            save: { text, base in try await editorAPI.saveNotes(text, baseRevision: base) },
            fetch: fetchNotes
        )
        collapsed = Set(Self.foldMemory(defaults)[String(documentID)]?.slugs ?? [])
        document.onReloadedAfterConflict = { [weak self] in self?.conflictReloaded() }
        document.onSettled = { [weak self] in await self?.settled() }
        notes.onSettled = { [weak self] in await self?.settled() }
        refreshDocument()
        refreshNotes()
    }

    var isEditable: Bool { isLoaded && document.isLoaded }

    func saver(_ file: UndoFile) -> ContentSaver {
        file == .document ? document : notes
    }

    func text(_ file: UndoFile) -> String { saver(file).text }

    func pages(_ file: UndoFile) -> [PageBlocks] { file == .document ? pages : notesPages }

    func placed(_ file: UndoFile) -> [PlacedBlock] { file == .document ? placed : notesPlaced }

    func block(_ ref: BlockRef) -> ResultBlock? {
        let filePages = self.pages(ref.file)
        guard filePages.indices.contains(ref.at.page), filePages[ref.at.page].blocks.indices.contains(ref.at.index) else { return nil }
        return filePages[ref.at.page].blocks[ref.at.index]
    }

    /// The page number a block sits under: the marker's, 1 for an unmarked lead.
    func pageNumber(_ at: BlockAt) -> Int {
        pages.indices.contains(at.page) ? pages[at.page].page : 1
    }

    static func options(_ file: UndoFile) -> InlineOptions {
        InlineOptions(cites: file == .notes)
    }

    // MARK: Loading

    /// Reads the content and the skills. A read that fails leaves the cached copy, read-only.
    func load() async {
        await reload()
        if skills.isEmpty {
            // A refusal leaves the menus without skills.
            skills = (try? await api.skills()) ?? []
        }
    }

    /// Reads the content again: after the agent's edit, a refresh, a revert. While a save is
    /// out it is noted and run once the save has settled.
    func reload() async {
        if document.isSaving || notes.isSaving || isReloading {
            reloadPending = true
            return
        }
        isReloading = true
        defer { isReloading = false }
        do {
            let copies = (document: document.copiesTaken, notes: notes.copiesTaken)
            let content = try await api.content()
            receive(content, readFrom: copies)
            loadFailure = nil
        } catch {
            loadFailure = error.localizedDescription
        }
        if reloadPending, !document.isSaving, !notes.isSaving {
            reloadPending = false
            isReloading = false
            await reload()
        }
    }

    /// `copies` is each file's `copiesTaken` when the read began.
    private func receive(_ content: DocumentContent, readFrom copies: (document: Int, notes: Int)) {
        let before = document.text
        let beforePages = pages
        let beforeOutline = outline
        let wasClean = !document.isDirty
        let notesBefore = notes.text
        let notesWereClean = !notes.isDirty
        document.receive(content.markdown, revision: content.revision, readFrom: copies.document)
        notes.receive(content.notes, revision: content.notesRevision, readFrom: copies.notes)
        isLoaded = true
        if document.text != before {
            replacedDocument += 1
            // A text that changed underneath: the block actions' steps on it go, and an open
            // editor whose base is gone closes without writing.
            history.clear(.document)
            if let editing, editing.ref.file == .document, wasClean {
                self.editing = nil
            }
            refreshDocument()
            collapsed = BlockRules.followFolds(collapsed, before: beforeOutline, beforePages: beforePages, after: outline, afterPages: pages)
            refreshFolds()
        }
        if notes.text != notesBefore {
            replacedNotes += 1
            history.clear(.notes)
            if let editing, editing.ref.file == .notes, notesWereClean {
                self.editing = nil
            }
        }
        refreshNotes()
        if let userID, wasClean {
            let data = Data(content.markdown.utf8)
            if caches.read(Self.cacheName(documentID), userID: userID) != data {
                caches.remove(ReaderURL.mediaFolder(String(documentID)), userID: userID)
            }
            caches.write(data, Self.cacheName(documentID), userID: userID)
        }
    }

    private func settled() async {
        if reloadPending, !document.isSaving, !notes.isSaving {
            reloadPending = false
            await reload()
        }
    }

    private func conflictReloaded() {
        replacedDocument += 1
        editing = nil
        history.clear(.document)
        refreshDocument()
        refreshFolds()
        show(String(localized: "editor.status.changed_underneath", table: "Core"))
    }

    /// Leaving the document: unsaved text is tried once more.
    func leave() async {
        await document.leave()
        await notes.leave()
    }

    // MARK: Derived state

    private func refreshDocument() {
        pages = Markdown.parse(document.text)
        placed = Markdown.placed(pages)
        outline = Outline.entries(pages)
        refreshFolds()
        refreshMatches()
        if !findQuery.isEmpty {
            computeHits(keepingCurrent: true)
        }
    }

    private func refreshNotes() {
        notesPages = Markdown.parse(notes.text)
        notesPlaced = Markdown.placed(notesPages)
        refreshMatches()
    }

    private func refreshMatches() {
        matches = Excerpts.match(notes: notes.text, pages: pages, outline: outline)
        markers = Excerpts.markers(matches)
    }

    private func refreshFolds() {
        folds = BlockRules.folds(placed, outline, collapsed: collapsed.subtracting(opened))
        rows = BlockRules.rows(placed, folds)
    }

    /// A file's text changed: saved after the debounce, or at once for a block action.
    private func apply(_ file: UndoFile, _ text: String, now: Bool) async {
        if now {
            await saver(file).editNow(text)
        } else {
            saver(file).edit(text)
        }
        file == .document ? refreshDocument() : refreshNotes()
    }

    // MARK: Folds

    func isCollapsed(_ at: BlockAt) -> Bool {
        folds.counts[at] != nil
    }

    func slug(at: BlockAt) -> String? {
        outline.first { $0.at == at }?.slug
    }

    /// *Collapse section* / *Expand section*: remembered for the document.
    func toggleFold(_ at: BlockAt) {
        guard let slug = self.slug(at: at) else { return }
        if collapsed.subtracting(opened).contains(slug) {
            collapsed.remove(slug)
        } else {
            collapsed.insert(slug)
        }
        opened.remove(slug)
        rememberFolds()
        refreshFolds()
    }

    private static func foldMemory(_ defaults: UserDefaults) -> [String: BlockRules.FoldMemoryEntry] {
        guard let data = defaults.data(forKey: foldsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: BlockRules.FoldMemoryEntry].self, from: data)) ?? [:]
    }

    private func rememberFolds() {
        let memory = BlockRules.remember(Self.foldMemory(defaults), id: String(documentID), slugs: collapsed, now: Date().timeIntervalSince1970)
        defaults.set(try? JSONEncoder().encode(memory), forKey: Self.foldsKey)
    }

    /// Opens the folds hiding a block, for this visit only.
    func reveal(_ at: BlockAt) {
        guard folds.hidden.contains(at) else { return }
        for entry in outline where entry.at < at && collapsed.contains(entry.slug) {
            if let index = placed.firstIndex(where: { $0.at == entry.at }) {
                let extent = Markdown.sectionExtent(placed.map(\.block), heading: index)
                if extent.contains(where: { placed[$0].at == at }) {
                    opened.insert(entry.slug)
                }
            }
        }
        refreshFolds()
    }

    // MARK: Jumps and the way back

    /// Scrolls to a document block, opening any fold over it, and keeps the way back.
    func jump(to at: BlockAt, wash: Bool = false) {
        if let top = topBlock, top != at {
            wayBack = WayBack(at: top, heading: Outline.sectionOf(outline, at: top).map(\.plain))
            wayBackSince = Date()
        }
        reveal(at)
        scrollRequest = ScrollRequest(ref: BlockRef(file: .document, at: at), wash: wash)
    }

    func back() {
        guard let way = wayBack else { return }
        wayBack = nil
        reveal(way.at)
        scrollRequest = ScrollRequest(ref: BlockRef(file: .document, at: way.at), wash: false)
    }

    /// Scrolling reached the way back's block: the pill goes.
    func reached(_ at: BlockAt) {
        // Not while the jump itself is still scrolling away from it.
        if wayBack?.at == at, Date().timeIntervalSince(wayBackSince) > 1.5 {
            wayBack = nil
        }
    }

    // MARK: Find

    private func computeHits(keepingCurrent: Bool) {
        let query = findQuery
        guard !query.isEmpty else {
            hits = []
            currentHit = 0
            return
        }
        var found: [FindHit] = []
        let options: NSString.CompareOptions = [.caseInsensitive, .widthInsensitive]
        for entry in placed where !entry.block.isComment {
            if let lines = ProseLines.lines(entry.block) {
                let text = ProseLines.string(lines) as NSString
                var from = 0
                while from < text.length {
                    let range = text.range(of: query, options: options, range: NSRange(location: from, length: text.length - from))
                    guard range.location != NSNotFound, range.length > 0 else { break }
                    found.append(FindHit(at: entry.at, range: range))
                    from = range.location + range.length
                }
            } else {
                let text = ProseLines.findText(entry.block) as NSString
                var from = 0
                while from < text.length {
                    let range = text.range(of: query, options: options, range: NSRange(location: from, length: text.length - from))
                    guard range.location != NSNotFound, range.length > 0 else { break }
                    found.append(FindHit(at: entry.at, range: nil))
                    from = range.location + range.length
                }
            }
        }
        hits = found
        currentHit = keepingCurrent ? min(currentHit, max(0, found.count - 1)) : 0
        if !keepingCurrent, let first = found.first {
            showHit(first)
        }
    }

    func stepHit(forward: Bool) {
        guard !hits.isEmpty else { return }
        currentHit = (currentHit + (forward ? 1 : hits.count - 1)) % hits.count
        showHit(hits[currentHit])
    }

    private func showHit(_ hit: FindHit) {
        reveal(hit.at)
        scrollRequest = ScrollRequest(ref: BlockRef(file: .document, at: hit.at), wash: false)
    }

    func hits(in at: BlockAt) -> [(range: NSRange, current: Bool)] {
        hits.enumerated().compactMap { index, hit in
            guard hit.at == at, let range = hit.range else { return nil }
            return (range, index == currentHit)
        }
    }

    // MARK: Status

    func show(_ text: String, offersUndo: Bool = false) {
        let note = StatusNote(text: text, offersUndo: offersUndo)
        status = note
        statusTask?.cancel()
        let seconds = offersUndo ? undoNoteSeconds : 3
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.status?.id == note.id else { return }
            self?.status = nil
        }
    }

    func dismissStatus() {
        status = nil
    }

    // MARK: Editing in place

    /// Opens an editor on a block, writing back the one open first.
    func open(_ ref: BlockRef, caret: Int? = nil) async {
        guard isEditable, closing == 0, let block = self.block(ref) else { return }
        if let editing {
            if editing.ref == ref { return }
            await close()
        }
        // The block may have moved while the other closed.
        guard let current = self.block(ref), current == block else { return }
        selection = nil
        editing = Editing(ref: ref, base: text(ref.file), original: block, caret: caret)
    }

    /// The open editor's markdown: written into the file as it was when the editor opened,
    /// and saved after the debounce. A new block past the end is added after it.
    func liveEdit(_ markdown: String) {
        guard var editing else { return }
        let next: String
        if editing.isNew {
            next = markdown.isBlank ? editing.base : Markdown.appendSource(editing.base, markdown)
        } else {
            next = Markdown.replaceSources(editing.base, [(editing.ref.at, markdown)])
        }
        editing.span = Markdown.parseBlocks(markdown).count
        self.editing = editing
        guard next != text(editing.ref.file) else { return }
        // Typing is not a block action: every step on the file is stale.
        history.clear(editing.ref.file)
        saver(editing.ref.file).edit(next)
        editing.ref.file == .document ? refreshDocument() : refreshNotes()
    }

    /// Opens an editor on a new paragraph after the file's last block: an empty file's first
    /// words, or a click below the end.
    func openNew(_ file: UndoFile) async {
        guard isEditable else { return }
        if editing != nil {
            await close()
        }
        let filePages = self.pages(file)
        let at = filePages.isEmpty ? BlockAt(page: 0, index: 0) : BlockAt(page: filePages.count - 1, index: filePages[filePages.count - 1].blocks.count)
        selection = nil
        editing = Editing(ref: BlockRef(file: file, at: at), base: text(file), original: ResultBlock(kind: .paragraph(text: ""), src: ""), span: 0, caret: 0, isNew: true)
    }

    /// Closes the editor; its last markdown was handed to `liveEdit` already.
    func close() async {
        editorFlush?()
        editorFlush = nil
        guard let editing else { return }
        self.editing = nil
        closing += 1
        defer { closing -= 1 }
        await saver(editing.ref.file).flush()
    }

    // MARK: Block actions

    /// A block action: recorded for undo and saved at once. False when nothing changed or a
    /// 409 replaced the text with the server's copy, whose note is then the one shown.
    @discardableResult
    private func act(_ file: UndoFile, _ next: String) async -> Bool {
        let before = text(file)
        guard next != before else { return false }
        history.record(file, before: before, after: next)
        await apply(file, next, now: true)
        return text(file) == next
    }

    /// The source of a run of blocks, as *Copy as Markdown* and a drag carry it.
    func markdown(_ file: UndoFile, first: BlockAt, last: BlockAt) -> String {
        placed(file).filter { $0.at >= first && $0.at <= last && !$0.block.isComment }.map(\.block.src).joined(separator: "\n\n")
    }

    func move(_ file: UndoFile, first: BlockAt, last: BlockAt, down: Bool) async {
        let visible = file == .document ? self.rows : BlockRules.rows(notesPlaced, BlockRules.Folds())
        guard let target = BlockRules.moveTarget(visible, run: (first, last), down: down) else { return }
        await move(file, first: first, last: last, target: target.target, after: target.after)
    }

    func move(_ file: UndoFile, first: BlockAt, last: BlockAt, target: BlockAt, after: Bool) async {
        guard let moved = Markdown.moveBlocks(text(file), from: first, to: last, target: target, after: after) else { return }
        guard await act(file, moved.markdown) else { return }
        if selection != nil {
            selection = (file, moved.first, moved.last)
        }
        scrollRequest = ScrollRequest(ref: BlockRef(file: file, at: moved.first), wash: false)
        show(String(localized: "editor.status.moved", table: "Core"), offersUndo: true)
    }

    func delete(_ file: UndoFile, first: BlockAt, last: BlockAt) async {
        let doomed = placed(file).filter { $0.at >= first && $0.at <= last }
        guard !doomed.isEmpty else { return }
        guard await act(file, Markdown.replaceSources(text(file), doomed.map { ($0.at, "") })) else { return }
        selection = nil
        let count = doomed.filter { !$0.block.isComment }.count
        show(String(localized: "editor.status.deleted \(count)", table: "Core"), offersUndo: true)
    }

    func turn(_ file: UndoFile, first: BlockAt, last: BlockAt, into kind: TurnKind) async {
        let edits = placed(file).filter { $0.at >= first && $0.at <= last }.compactMap { entry -> (at: BlockAt, src: String)? in
            guard let src = Canonical.convertBlock(entry.block.src, to: kind), src != entry.block.src else { return nil }
            return (entry.at, src)
        }
        guard !edits.isEmpty else { return }
        guard await act(file, Markdown.replaceSources(text(file), edits)) else { return }
        show(String(localized: "editor.status.turned \(kind.title)", table: "Core"), offersUndo: true)
    }

    /// Blocks dropped into the notes at a block's upper or lower half, or at the end.
    func dropIntoNotes(_ markdown: String, target: BlockAt?, after: Bool) async {
        let near = Markdown.placeNear(notes.text, target: target, after: after)
        guard let next = Excerpts.insertBlocks(notes: notes.text, near: near, markdown: markdown) else { return }
        guard await act(.notes, next) else { return }
        show(String(localized: "editor.status.block_added", table: "Core"), offersUndo: true)
    }

    // MARK: Undo

    func undo() async {
        guard let result = history.undo({ text($0) }) else { return }
        await apply(result.file, result.text, now: true)
        show(String(localized: "editor.status.undone", table: "Core"))
    }

    func redo() async {
        guard let result = history.redo({ text($0) }) else { return }
        await apply(result.file, result.text, now: true)
        show(String(localized: "editor.status.redone", table: "Core"))
    }

    var canUndo: Bool { history.canUndo }

    /// How many steps were ever recorded, and the place of the one an undo takes back: an
    /// action left a step of its own only when that one came after the count it started at. A
    /// reload after a conflict drops the action's step, leaving an older one on top.
    var undoStepsRecorded: Int { history.recorded }
    var lastUndoSerial: Int? { history.done.last?.serial }

    /// How many times the server's copy replaced `file`'s text.
    func replacements(_ file: UndoFile) -> Int {
        file == .document ? replacedDocument : replacedNotes
    }

    func clearUndo(_ file: UndoFile) {
        history.clear(file)
    }

    func refreshNotesAfterResolve() {
        refreshNotes()
    }
    var canRedo: Bool { history.canRedo }

    // MARK: Excerpts and locating

    /// *Quote in notes*: the passage at the end of the Excerpts section, never twice.
    /// Answers the notes offset of the excerpt, for the notes to show.
    @discardableResult
    func quoteInNotes(_ markdown: String, at: BlockAt) async -> Int? {
        guard notes.isLoaded, let passage = Excerpts.passage(markdown) else { return nil }
        let heading = Outline.sectionOf(outline, at: at)
        let excerpt = Excerpts.markdown(
            passage: passage, section: heading.map { ($0.text, $0.slug) },
            beginning: String(localized: "editor.excerpt.beginning", table: "Core")
        )
        let appended = Excerpts.append(notes: notes.text, passage: passage, excerpt: excerpt, heading: "## " + String(localized: "editor.excerpt.heading", table: "Core"))
        if appended.duplicate {
            show(String(localized: "editor.status.already_in_notes", table: "Core"))
        } else {
            if await act(.notes, appended.notes) {
                show(String(localized: "editor.status.added_to_notes", table: "Core"), offersUndo: true)
            }
        }
        scrollToNotes(offset: appended.at)
        return appended.at
    }

    /// Shows the notes block that holds a UTF-16 offset of the notes.
    func scrollToNotes(offset: Int) {
        let located = Markdown.locateSources(notes.text, notesPlaced.map(\.block))
        if let index = located.firstIndex(where: { $0.map { $0.contains(offset) || $0.lowerBound >= offset } ?? false }) {
            scrollRequest = ScrollRequest(ref: BlockRef(file: .notes, at: notesPlaced[index].at), wash: true)
        }
    }

    /// A tap on a section link in the notes: the passage, found within its section first;
    /// a passage gone leads to its heading.
    func locate(label: String, anchor: String, passage: String?) {
        let heading = anchor.isEmpty ? nil : Outline.findHeading(outline, label: label, anchor: anchor)
        if let passage, let found = Excerpts.locatePassage(pages, passage: passage, heading: heading) {
            jump(to: found.start, wash: true)
        } else if anchor.contains("~"), let at = Outline.resolveAnchor(pages, anchor: anchor.removingPercentEncoding ?? anchor) {
            jump(to: at, wash: true)
        } else if let heading {
            jump(to: heading.at, wash: true)
        } else if anchor.isEmpty, let first = placed.first {
            jump(to: first.at, wash: true)
        }
    }

    /// The passage a link in the notes stands under: the quote just before it.
    func passage(beforeLinkAt at: BlockAt) -> String? {
        guard let index = notesPlaced.firstIndex(where: { $0.at == at }), index > 0 else { return nil }
        let previous = notesPlaced[index - 1].block
        guard case .quote = previous.kind else { return nil }
        return Canonical.unquoted(previous.src)
    }

    /// *See the excerpt in notes*.
    func showExcerpt(for at: BlockAt) {
        if let match = markers[at]?.first {
            scrollToNotes(offset: match.at)
        }
    }

    // MARK: Links and asking

    /// *Copy link to block*: the block's name linking to the web app's own page for it
    /// (docs/web.md § Files, *A block can be linked to*), as the web copies it.
    func link(to at: BlockAt) -> String? {
        guard let block = self.block(BlockRef(file: .document, at: at)) else { return nil }
        let anchor = Outline.blockAnchor(pages, at: at, outline: outline)
        var components = URLComponents(url: api.api.config.webURL, resolvingAgainstBaseURL: false)
        components?.path += "/files"
        components?.queryItems = [URLQueryItem(name: "document", value: String(documentID)), URLQueryItem(name: "block", value: anchor)]
        guard let href = components?.url?.absoluteString else { return nil }
        let name = BlockRules.name(block, .localized)
        let escapedName = name.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        let escapedHref = href.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        return "[\(escapedName)](\(escapedHref))"
    }

    /// What *Ask the Agent* and *Translate* hand to the agent: a heading's section, any
    /// other run's markdown.
    func ask(_ file: UndoFile, first: BlockAt, last: BlockAt, translate: Bool) -> AgentAsk {
        var ask: AgentAsk
        if file == .document, first == last, let heading = outline.first(where: { $0.at == first }) {
            ask = AgentAsk(selection: nil, section: AgentAsk.Section(id: heading.slug, title: heading.plain), command: nil, send: false)
        } else {
            ask = AgentAsk(selection: markdown(file, first: first, last: last), section: nil, command: nil, send: false)
        }
        if translate {
            ask.command = "translate"
            ask.send = true
        }
        return ask
    }

    var canTranslate: Bool { skills.contains { $0.name == "translate" } }

    // MARK: Images

    struct ImageTooLarge: LocalizedError {
        var errorDescription: String? { String(localized: "editor.image.too_large", table: "Core") }
    }

    /// Uploads a picture and writes its line where it was put: the place is held by its
    /// neighbours' markdown, found again once the upload is done.
    func insertImage(file: URL, filename: String, mediaType: String, into target: UndoFile, near: BlockAt?, after: Bool, maxBytes: Int?) async {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if let maxBytes, size > maxBytes {
            show(ImageTooLarge().localizedDescription)
            return
        }
        let place = Markdown.placeNear(text(target), target: near, after: after)
        show(String(localized: "editor.status.uploading", table: "Core"))
        do {
            let path = try await api.uploadImage(file: file, filename: filename, mediaType: mediaType)
            let line = Markdown.insertedImageLine(fileName: filename, path: path)
            let found = Markdown.findPlace(text(target), place)
            guard let inserted = Markdown.insertBlocks(text(target), target: found.target, after: found.after, src: line) else { return }
            guard await act(target, inserted.markdown) else { return }
            scrollRequest = ScrollRequest(ref: BlockRef(file: target, at: inserted.first), wash: true)
            show(String(localized: "editor.status.image_added", table: "Core"), offersUndo: true)
        } catch {
            show(error.localizedDescription)
        }
    }

    // MARK: Revisions

    /// `POST …/revisions/{commit}/revert`, then the content read again.
    func revert(commit: String) async throws {
        _ = try await api.revert(commit: commit)
        await reload()
    }
}

extension NameText {
    /// A block's name in the app's language (`viewer.names` of the web).
    static var localized: NameText {
        NameText(
            formula: String(localized: "editor.name.formula", table: "Core"),
            formulaTag: { String(localized: "editor.name.formula_tag \($0)", table: "Core") },
            quoted: { String(localized: "editor.name.quoted \($0)", table: "Core") },
            figure: { String(localized: "editor.name.figure \($0)", table: "Core") },
            figureBare: String(localized: "editor.name.figure_bare", table: "Core"),
            image: { String(localized: "editor.name.image \($0)", table: "Core") },
            imageBare: String(localized: "editor.name.image_bare", table: "Core")
        )
    }
}

extension TurnKind {
    /// The kind's name, as *Turn into* lists it.
    var title: String {
        switch self {
        case .paragraph: String(localized: "editor.kind.paragraph", table: "Core")
        case .heading: String(localized: "editor.kind.heading", table: "Core")
        case .subheading: String(localized: "editor.kind.subheading", table: "Core")
        case .bulleted: String(localized: "editor.kind.bulleted", table: "Core")
        case .numbered: String(localized: "editor.kind.numbered", table: "Core")
        case .quote: String(localized: "editor.kind.quote", table: "Core")
        case .formula: String(localized: "editor.kind.formula", table: "Core")
        case .code: String(localized: "editor.kind.code", table: "Core")
        }
    }
}

extension EditorModel {
    /// A section's markdown by its heading's slug, as a message carries it.
    func sectionMarkdown(_ slug: String) -> String? {
        guard let heading = outline.first(where: { $0.slug == slug }) else { return nil }
        return Markdown.sectionSource(pages, at: heading.at)
    }

    /// A drop of text on a block's upper or lower half: a move of this editor's own blocks
    /// within their file, blocks of the document landing in the notes.
    func drop(_ text: String, on target: BlockRef?, after: Bool) async -> Bool {
        guard let drag = dragging, drag.markdown == text else { return false }
        dragging = nil
        let into = target?.file ?? .notes
        if drag.file == into {
            guard let target else { return false }
            await move(into, first: drag.first, last: drag.last, target: target.at, after: after)
            return true
        }
        if into == .notes {
            await dropIntoNotes(text, target: target?.at, after: after)
            return true
        }
        return false
    }
}

extension EditorModel {
    /// The reader's choice between the two copies of the notes.
    func resolveNotes(_ conflict: ContentSaver.Conflict, keepingMine: Bool) async {
        if editing?.ref.file == .notes {
            editing = nil
        }
        clearUndo(.notes)
        if !keepingMine {
            replacedNotes += 1
        }
        await notes.resolve(conflict, keepingMine: keepingMine)
        refreshNotesAfterResolve()
    }
}
