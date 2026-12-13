import AppKit

/// What the editor view hands its text view on each update: the model's state it draws.
/// Read in `EditorView.body`, so SwiftUI updates the text view whenever one changes.
struct EditorInputs: Equatable {
    var pages: [PageBlocks] = []
    var folds = BlockRules.Folds()
    var editing: EditorModel.Editing?
    var isEditable = false
    var markers: Set<BlockAt> = []
    var hits: [EditorModel.FindHit] = []
    var currentHit = 0
    var scrollRequest: EditorModel.ScrollRequest?
    var selection: [BlockAt] = []
    var margins = ReaderMargins.standard
    /// The revision of the copy drawn, which a read or a save of the file renews.
    var revision: String?

    /// What `file` draws of `model` now; reading it in a view's body has the view follow
    /// each of these.
    @MainActor
    init(model: EditorModel, file: UndoFile, margins: ReaderMargins) {
        pages = model.pages(file)
        revision = model.saver(file).revision
        folds = file == .document ? model.folds : BlockRules.Folds()
        editing = model.editing?.ref.file == file ? model.editing : nil
        isEditable = model.isEditable
        markers = file == .document ? Set(model.markers.keys) : []
        hits = file == .document ? model.hits : []
        currentHit = model.currentHit
        scrollRequest = model.scrollRequest
        if let run = model.selection, run.file == file {
            selection = model.placed(file).map(\.at).filter { $0 >= run.first && $0 <= run.last }
        }
        self.margins = margins
    }

    init() {}
}

/// One file's text in a TextKit 2 `NSTextView` (docs/mac.md § Screens, *Document*;
/// docs/ios-editor.md): the segments `EditorSegments` plans, drawn into one text storage and
/// updated by replacing only the run of segments that changed; the decorations the web draws
/// around the text (quote bars, rules, leaders, find hits, the wash); the scroll requests,
/// the top block, and the editing in place.
@MainActor
final class EditorController: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
    let scrollView: NSScrollView
    let textView: EditorTextView
    let contentStorage: NSTextContentStorage
    let layoutManager: NSTextLayoutManager
    private(set) var model: EditorModel
    let file: UndoFile
    var hooks: EditorHooks
    private(set) var inputs = EditorInputs()
    /// The model's count of this file's replaced copies when a drag of its blocks began.
    var dragSince: Int?

    /// The drawn segments in order, and where each starts in the text.
    var segments: [EditorSegment] = []
    var starts: [Int] = []
    private var indexOfBlock: [BlockAt: Int] = [:]

    private(set) var type: ReaderType
    private var dark = false
    /// The column's width as measured, which a contents row's page number is set against.
    /// The decorations follow the text container's own width (`columnWidth`).
    private var column: CGFloat = 0
    /// The clip view's size the column was last measured for.
    private var measuredClip: CGSize = .zero
    /// True while the controller writes the text itself, so the edit is not taken as typing.
    private(set) var applying = false
    /// The open editor the text holds the typed text of, which only it may draw again.
    private var drawnEditing: EditorModel.Editing?
    private var failedPictures: Set<String> = []
    private var loadingPictures: Set<String> = []
    private var loadedPictures: Set<String> = []
    /// The block washed after a jump, until the wash fades.
    private(set) var washed: BlockAt?
    private var washTask: Task<Void, Never>?
    /// A jump's block, landed on again while TextKit 2 settles its estimated height (which can
    /// clamp the scroll back), until the reader moves or the time runs out. With `offset`,
    /// the pane's top stays that far below the block's top (a redraw keeping the place).
    var landing: (at: BlockAt, hit: NSRange?, offset: CGFloat?, until: Date)?
    private var relandScheduled = false
    private var handledRequest: UUID?
    let gutter = EditorGutter()
    /// The editing in place's own state (`EditorEditing.swift`).
    var editor = EditorEditingState()

    init(model: EditorModel, file: UndoFile, hooks: EditorHooks) {
        self.model = model
        self.file = file
        self.hooks = hooks
        type = file == .document ? .document() : .notes(width: 320)
        contentStorage = NSTextContentStorage()
        layoutManager = NSTextLayoutManager()
        contentStorage.addTextLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layoutManager.textContainer = container
        textView = EditorTextView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), textContainer: container)
        scrollView = NSScrollView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        super.init()
        PictureSource.caches = model.caches
        PictureSource.userID = model.userID

        textView.controller = self
        textView.delegate = self
        textView.textStorage?.delegate = self
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = false
        textView.isIncrementalSearchingEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 40, height: 28)

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        scrollView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(readerMoved), name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        NotificationCenter.default.addObserver(self, selector: #selector(didResize), name: NSView.frameDidChangeNotification, object: scrollView)
        NotificationCenter.default.addObserver(self, selector: #selector(clipResized), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        gutter.controller = self
    }

    // MARK: Updates

    /// The model's state as the view read it: content, highlights and requests are each
    /// taken only when they changed.
    func update(model: EditorModel, hooks: EditorHooks, inputs: EditorInputs) {
        self.model = model
        self.hooks = hooks
        let before = self.inputs
        self.inputs = inputs
        textView.isEditable = inputs.isEditable
        if before.revision != inputs.revision, inputs.editing == nil {
            // A copy read or saved again: the pictures that failed are asked for once more
            // (docs/web.md § Figures, *A crop that 404s*), and the cache, which a changed text
            // empties, is looked up again. Not on the saves an open editor makes at each pause
            // in the typing.
            failedPictures = []
            loadedPictures = []
        }
        if before.margins != inputs.margins {
            didResize()
        }
        applyPlan()
        if before.hits != inputs.hits || before.currentHit != inputs.currentHit || before.selection != inputs.selection || before.markers != inputs.markers {
            refreshHighlights()
        }
        if let request = inputs.scrollRequest, request.ref.file == file, request.id != handledRequest {
            handledRequest = request.id
            // Taken once: a request made while this pane was not shown waits for it.
            Task { @MainActor in
                if model.scrollRequest?.id == request.id { model.scrollRequest = nil }
            }
            scroll(to: request.ref.at, wash: request.wash)
        }
        dropStaleUndo()
        // The top block is known from the first layout on, not only once the reader scrolled.
        didScroll()
    }

    /// The clip view's frame: a legacy scroller came or went as the text grew past the pane
    /// or shrank inside it, which can be in the middle of a plan or of a landing that read the
    /// layout. The pane is measured again after that, for a size not measured yet, and a
    /// jump's block, placed by the layout before, is landed on again.
    @objc private func clipResized() {
        Task { @MainActor [weak self] in
            guard let self, scrollView.contentSize != measuredClip else { return }
            didResize()
            if let landing, Date() < landing.until, let index = drawnIndex(for: landing.at) {
                land(index, hit: landing.hit, offset: landing.offset, again: false)
            }
        }
    }

    /// The column's measure and the type for the pane's width now. The pane's own width
    /// picks the type and the measure's step, so a legacy scroller that comes or goes never
    /// switches them (a wider column, or the notes' smaller type, could hide it again); the
    /// column fits in what the scroller leaves.
    @objc func didResize() {
        let pane = scrollView.frame.width
        let clip = scrollView.contentSize
        guard pane > 0, clip.width > 0 else { return }
        measuredClip = clip
        let scroller = pane - clip.width
        let measure = ReaderMeasure(margins: inputs.margins, isColumn: file == .notes && pane <= 560)
        let newType: ReaderType = file == .document ? .document() : .notes(width: pane)
        let inset = measure.inset(pane: pane, scroller: scroller)
        let top: CGFloat = measure.isColumn ? 16 : 28
        if textView.textContainerInset != NSSize(width: inset, height: top) {
            textView.textContainerInset = NSSize(width: inset, height: top)
        }
        column = measure.column(pane: pane, scroller: scroller)
        textView.minSize = CGSize(width: 0, height: clip.height)
        if newType != type {
            type = newType
            applyPlan(redraw: true)
        } else {
            applyPlan()
        }
        gutter.refresh()
    }

    func appearanceChanged() {
        let isDark = textView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        guard isDark != dark else { return }
        dark = isDark
        applyPlan(redraw: true)
    }

    private var builder: EditorSegments {
        var builder = EditorSegments(type: type, dark: dark, column: column)
        let failed = failedPictures
        builder.failed = { failed.contains($0) }
        // Whether a picture came. One not asked for yet is looked up in the cache once and
        // remembered: the plans that follow, one per update, read no disk.
        builder.loaded = { [weak self] path in
            guard let self else { return false }
            if loadedPictures.contains(path) { return true }
            guard !failedPictures.contains(path), !loadingPictures.contains(path), Pictures.cached(path, caches: model.caches, userID: model.userID) != nil else { return false }
            loadedPictures.insert(path)
            return true
        }
        let model = self.model
        builder.picturePath = { model.picturePath($0) }
        builder.isEditable = inputs.isEditable
        return builder
    }

    /// Plans the segments and replaces the run that changed, in one edit. The open editor's
    /// text is never replaced under the caret: its segment keeps the key of the block it
    /// opened on, and once open it is drawn again only from what was typed in it.
    func applyPlan(redraw: Bool = false) {
        // Only prose is edited in the text; a block in its own editor is drawn live from the file.
        let editing = model.editing.flatMap { $0.ref.file == file && isProse($0.original) ? $0 : nil }
        let currentEditor = editorIndex
        // The editor drawn holds the text typed in it, which the model has only as far as it
        // was handed on: that editor keeps it, a redraw included. Another editor, even one
        // opened since without a plan between, is not it.
        var typed: NSAttributedString?
        var caret: NSRange?
        if let editing, let currentEditor, let drawnEditing, drawnEditing.ref == editing.ref, drawnEditing.base == editing.base, let storage = textView.textStorage {
            let own = range(ofSegment: currentEditor)
            typed = storage.attributedSubstring(from: own)
            let selected = textView.selectedRange()
            if selected.location >= own.location, NSMaxRange(selected) <= NSMaxRange(own) {
                caret = NSRange(location: selected.location - own.location, length: selected.length)
            }
        }
        let builder = self.builder
        var plan = builder.plan(
            placed: model.placed(file), folds: file == .document ? model.folds : BlockRules.Folds(),
            editing: editing, editorLength: currentEditor.map { segments[$0].length } ?? 0
        )
        let old = redraw ? [] : segments
        func same(_ a: EditorSegment, _ b: EditorSegment) -> Bool {
            if case .editor = a.role { return typed != nil && a.role == b.role }
            return a.key == b.key
        }
        var prefix = 0
        while prefix < old.count, prefix < plan.count, same(old[prefix], plan[prefix]) {
            plan[prefix].length = old[prefix].length
            prefix += 1
        }
        var suffix = 0
        while suffix < old.count - prefix, suffix < plan.count - prefix, same(old[old.count - 1 - suffix], plan[plan.count - 1 - suffix]) {
            plan[plan.count - 1 - suffix].length = old[old.count - 1 - suffix].length
            suffix += 1
        }
        let replacement = NSMutableAttributedString()
        var editorDrawn: Int?
        if prefix < plan.count - suffix {
            for index in prefix..<(plan.count - suffix) {
                let text: NSAttributedString
                if case .editor = plan[index].role {
                    text = builder.render(plan[index], typed: typed)
                    editorDrawn = index
                } else {
                    text = builder.render(plan[index])
                }
                plan[index].length = text.length
                replacement.append(text)
                requestPictures(plan[index])
            }
        }
        let storage = textView.textStorage!
        let start = redraw ? 0 : (prefix < starts.count ? starts[prefix] : storage.length)
        let end = redraw ? storage.length : (old.count - suffix < starts.count ? starts[old.count - suffix] : storage.length)
        // The block at the pane's top stays where it is when text above it is drawn anew (a
        // picture that came, a block edited elsewhere, a redraw in other type or colours).
        let clip = scrollView.contentView
        var anchor: (key: String, at: BlockAt, index: Int, offset: CGFloat)?
        if replacement.length > 0 || end > start, clip.bounds.minY > 0, let at = topBlock(), let index = indexOfBlock[at], redraw || start < starts[index],
           let frame = fragmentFrames(NSRange(location: starts[index], length: 1)).first {
            anchor = (segments[index].key, at, index, clip.bounds.minY - frame.minY)
        }
        if replacement.length > 0 || end > start {
            applying = true
            storage.beginEditing()
            storage.replaceCharacters(in: NSRange(location: start, length: end - start), with: replacement)
            storage.endEditing()
            applying = false
            if redraw || prefix == 0 && suffix == 0 {
                // A text the undo manager's typing steps no longer describe.
                textView.undoManager?.removeAllActions(withTarget: textView)
            }
        }
        segments = plan
        var offset = 0
        starts = plan.map { segment in
            defer { offset += segment.length }
            return offset
        }
        indexOfBlock = [:]
        for (index, segment) in plan.enumerated() {
            switch segment.role {
            case .block(let at), .editor(let at): indexOfBlock[at] = index
            default: break
            }
        }
        drawnEditing = editorIndex == nil ? nil : editing
        // The caret of an editor drawn anew where it was in its text.
        if let editorDrawn, let caret {
            let own = range(ofSegment: editorDrawn)
            quietly { textView.setSelectedRange(NSRange(location: own.location + min(caret.location, own.length), length: min(caret.length, max(0, own.length - caret.location)))) }
        }
        // Found again by its key, the same block nearest where it was, as blocks above may
        // have come or gone; after a redraw, where every key is new, at its own place.
        let found = anchor.flatMap { anchor in
            redraw ? indexOfBlock[anchor.at] : plan.indices.filter { plan[$0].key == anchor.key }.min { abs($0 - anchor.index) < abs($1 - anchor.index) }
        }
        if let anchor, let found, redraw {
            // Every height past the laid-out text is an estimate again, which can clamp the
            // scroll back: the place is held as a jump's is, until the layout settled.
            landing = (anchor.at, nil, anchor.offset, Date().addingTimeInterval(1.5))
            land(found, hit: nil, offset: anchor.offset, again: true)
        } else if let anchor, let found {
            // Landed again on the next turn, once the text past the change is laid out, which
            // can clamp the first scroll back; not held, so a scroll the reader is making wins.
            land(found, hit: nil, offset: anchor.offset, again: true)
        }
        if replacement.length > 0 || end > start {
            editorTextChanged()
            // The gutter's controls follow the blocks once the text view laid them out again.
            Task { @MainActor [weak self] in self?.gutter.refresh() }
        }
    }

    /// Fetches the pictures a newly drawn segment shows, and draws it again once they came.
    private func requestPictures(_ segment: EditorSegment) {
        guard let block = segment.block, let path = model.picturePath(block) else { return }
        guard !loadedPictures.contains(path), !failedPictures.contains(path), !loadingPictures.contains(path) else { return }
        loadingPictures.insert(path)
        let model = self.model
        Task { [weak self] in
            let image = await Pictures.load(path, api: model.api, caches: model.caches, userID: model.userID)
            guard let self else { return }
            self.loadingPictures.remove(path)
            if image == nil { self.failedPictures.insert(path) } else { self.loadedPictures.insert(path) }
            self.applyPlan()
            self.gutter.refresh()
        }
    }

    /// Whether every picture the text shows has answered: for the tests.
    var picturesSettled: Bool { loadingPictures.isEmpty }

    // MARK: Ranges

    func segmentIndex(at offset: Int) -> Int? {
        guard !starts.isEmpty else { return nil }
        var low = 0
        var high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// A segment's range without its `\n`.
    func range(ofSegment index: Int) -> NSRange {
        NSRange(location: starts[index], length: max(0, segments[index].length - 1))
    }

    /// A drawn block's range without its `\n`, or nil for one not drawn.
    func range(of at: BlockAt) -> NSRange? {
        indexOfBlock[at].map { range(ofSegment: $0) }
    }

    /// The drawn segment standing for a block: its own, or the collapsed heading's or the
    /// open editor's that holds it.
    func drawnIndex(for at: BlockAt) -> Int? {
        if let index = indexOfBlock[at] { return index }
        return segments.lastIndex { segment in
            if case .fold = segment.role { return false }
            return segment.at.map { $0 <= at } ?? false
        }
    }

    func location(_ offset: Int) -> (any NSTextLocation)? {
        contentStorage.location(contentStorage.documentRange.location, offsetBy: offset)
    }

    func offset(_ location: any NSTextLocation) -> Int {
        contentStorage.offset(from: contentStorage.documentRange.location, to: location)
    }

    func textRange(_ range: NSRange) -> NSTextRange? {
        guard let start = location(range.location), let end = location(NSMaxRange(range)) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    /// The rects a range covers, in the text view's coordinates.
    func rects(_ range: NSRange, type segmentType: NSTextLayoutManager.SegmentType = .highlight) -> [CGRect] {
        guard range.length > 0, let textRange = textRange(range) else { return [] }
        let origin = textView.textContainerOrigin
        var rects: [CGRect] = []
        layoutManager.enumerateTextSegments(in: textRange, type: segmentType, options: [.rangeNotRequired]) { _, frame, _, _ in
            rects.append(frame.offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return rects
    }

    /// The boxes a range's glyphs take on each of its lines: round the line's baseline, from
    /// the font's ascender to its descender with `pad` over and under, not the line's whole
    /// height, which the leading and a formula make taller. Across, from the first glyph to
    /// the last: TextKit puts the edge between two characters inside the gap a kern leaves
    /// (inline code's room), so each end is measured from the edge of its character that no
    /// kern moves, by that character's own advance, or centred in its frame when both are
    /// moved; never outside TextKit's frame. The space a line breaks after is left out, as
    /// it draws nothing.
    func glyphRects(_ range: NSRange, font: NSFont, pad: CGFloat) -> [CGRect] {
        guard range.length > 0, let textRange = textRange(range), let storage = textView.textStorage else { return [] }
        let origin = textView.textContainerOrigin
        var pieces: [(range: NSRange, frame: CGRect, baseline: CGFloat)] = []
        layoutManager.enumerateTextSegments(in: textRange, type: .standard, options: []) { segment, frame, baseline, _ in
            if let segment {
                let start = offset(segment.location)
                pieces.append((NSRange(location: start, length: offset(segment.endLocation) - start), frame.offsetBy(dx: origin.x, dy: origin.y), baseline))
            }
            return true
        }
        let string = storage.string as NSString
        let kerned = { (location: Int) -> Bool in
            location >= 0 && (storage.attribute(.kern, at: location, effectiveRange: nil) as? CGFloat ?? 0) != 0
        }
        let advance = { (character: NSRange) -> CGFloat in
            let face = storage.attribute(.font, at: character.location, effectiveRange: nil) as? NSFont ?? font
            return string.substring(with: character).size(withAttributes: [.font: face]).width
        }
        return pieces.enumerated().map { index, piece in
            var end = NSMaxRange(piece.range)
            if index < pieces.count - 1, end - 1 > piece.range.location, string.character(at: end - 1) == 0x20 {
                end -= 1
            }
            let first = string.rangeOfComposedCharacterSequence(at: piece.range.location)
            let last = string.rangeOfComposedCharacterSequence(at: max(piece.range.location, end - 1))
            var minX = piece.frame.minX
            var maxX = piece.frame.maxX
            if let firstFrame = rects(first, type: .standard).first, let lastFrame = rects(last, type: .standard).first {
                if !kerned(first.location) {
                    minX = firstFrame.maxX - advance(first)
                } else if !kerned(first.location - 1) {
                    minX = firstFrame.minX
                } else {
                    minX = firstFrame.midX - advance(first) / 2
                }
                if !kerned(last.location - 1) {
                    maxX = lastFrame.minX + advance(last)
                } else if !kerned(last.location) {
                    maxX = lastFrame.maxX
                } else {
                    maxX = lastFrame.midX + advance(last) / 2
                }
            }
            minX = max(minX, piece.frame.minX)
            maxX = min(maxX, piece.frame.maxX)
            let top = piece.frame.minY + piece.baseline - font.ascender - pad
            return CGRect(x: minX, y: top, width: max(0, maxX - minX), height: font.ascender - font.descender + 2 * pad)
        }
    }

    /// Inline code's chips, one per line the run takes: its glyphs' boxes with the room
    /// restyle keeps beside them (`ProseRenderer.codeRoom`), after the run's last glyph and
    /// before its first where that room is on the same line: the kern of the character
    /// before, or the indent of a paragraph that opens with code. A run that starts a line
    /// it wrapped onto, or goes on to the next, is flush with its text there, inside the
    /// column.
    func chipRects(_ run: NSRange, font: NSFont) -> [CGRect] {
        var chips = glyphRects(run, font: font, pad: 1)
        guard !chips.isEmpty, let storage = textView.textStorage else { return [] }
        let room = ProseRenderer.codeRoom
        let paragraph = (storage.string as NSString).paragraphRange(for: NSRange(location: run.location, length: 0))
        var roomBefore = false
        if run.location == paragraph.location {
            let style = storage.attribute(.paragraphStyle, at: run.location, effectiveRange: nil) as? NSParagraphStyle
            roomBefore = (style?.firstLineHeadIndent ?? 0) >= room
        } else if let before = rects(NSRange(location: run.location - 1, length: 1), type: .standard).first,
                  let first = rects(NSRange(location: run.location, length: 1), type: .standard).first {
            roomBefore = abs(before.minY - first.minY) < 0.5
        }
        if roomBefore {
            chips[0] = CGRect(x: chips[0].minX - room, y: chips[0].minY, width: chips[0].width + room, height: chips[0].height)
        }
        chips[chips.count - 1].size.width += room
        return chips
    }

    /// The frames of the layout fragments a range covers, laid out if need be.
    func fragmentFrames(_ range: NSRange) -> [CGRect] {
        guard let textRange = textRange(NSRange(location: range.location, length: max(1, range.length))) else { return [] }
        let origin = textView.textContainerOrigin
        var frames: [CGRect] = []
        layoutManager.enumerateTextLayoutFragments(from: textRange.location, options: [.ensuresLayout]) { fragment in
            guard fragment.rangeInElement.location.compare(textRange.endLocation) == .orderedAscending else { return false }
            frames.append(fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return frames
    }

    /// A block's area: its fragments' union, its paragraph spacing left out.
    func blockFrame(_ index: Int) -> CGRect? {
        let range = range(ofSegment: index)
        guard let textRange = textRange(NSRange(location: range.location, length: max(1, range.length))) else { return nil }
        let origin = textView.textContainerOrigin
        var union: CGRect?
        layoutManager.enumerateTextLayoutFragments(from: textRange.location, options: [.ensuresLayout]) { fragment in
            guard fragment.rangeInElement.location.compare(textRange.endLocation) == .orderedAscending else { return false }
            var frame = fragment.layoutFragmentFrame
            if let last = fragment.textLineFragments.last {
                frame.size.height = last.typographicBounds.maxY
            }
            frame = frame.offsetBy(dx: origin.x, dy: origin.y)
            union = union.map { $0.union(frame) } ?? frame
            return true
        }
        return union.map { CGRect(x: textView.textContainerOrigin.x, y: $0.minY, width: columnWidth, height: $0.height) }
    }

    // MARK: Scrolling

    /// Brings a block to the top of the pane, a find hit's own line into sight, and washes
    /// it when asked. Heights below what was laid out are estimates, so the place is
    /// checked again once the layout settled.
    func scroll(to at: BlockAt, wash: Bool) {
        guard let index = drawnIndex(for: at) else { return }
        landing = (at, currentHitRange(at), nil, Date().addingTimeInterval(1.5))
        land(index, hit: currentHitRange(at), again: true)
        if wash {
            washed = segments[index].at
            textView.needsDisplay = true
            washTask?.cancel()
            washTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.6))
                guard !Task.isCancelled else { return }
                self?.washed = nil
                self?.textView.needsDisplay = true
            }
        }
    }

    private func currentHitRange(_ at: BlockAt) -> NSRange? {
        guard file == .document, inputs.hits.indices.contains(inputs.currentHit) else { return nil }
        let hit = inputs.hits[inputs.currentHit]
        guard hit.at == at, let range = hit.range, let blockRange = self.range(of: at) else { return nil }
        return NSRange(location: blockRange.location + range.location, length: range.length)
    }

    /// Lays the text out up to a segment and a pane's height past it, and makes the text view
    /// as tall as that, so the place can be scrolled to; the segment's first fragment.
    private func reach(_ index: Int) -> CGRect? {
        let range = range(ofSegment: index)
        guard let textRange = textRange(NSRange(location: 0, length: min(textView.textStorage!.length, NSMaxRange(range) + 1))) else { return nil }
        let clip = scrollView.contentView
        let origin = textView.textContainerOrigin
        // Before its first viewport layout the text view shrinks any frame it is given back to
        // its own estimate, which would clamp the scroll at the top.
        layoutManager.textViewportLayoutController.layoutViewport()
        layoutManager.ensureLayout(for: textRange)
        guard let frame = fragmentFrames(NSRange(location: range.location, length: 1)).first else { return nil }
        var bottom = frame.maxY
        if let start = location(range.location) {
            layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
                bottom = fragment.layoutFragmentFrame.maxY + origin.y
                return bottom < frame.minY + clip.bounds.height
            }
        }
        let laidOut = max(bottom, layoutManager.usageBoundsForTextContainer.maxY + origin.y) + textView.textContainerInset.height
        if textView.frame.height < laidOut {
            textView.setFrameSize(CGSize(width: textView.frame.width, height: laidOut))
        }
        return frame
    }

    private func land(_ index: Int, hit: NSRange?, offset: CGFloat? = nil, again: Bool) {
        let clip = scrollView.contentView
        guard let frame = reach(index) else { return }
        var y: CGFloat
        if let offset {
            y = frame.minY + offset
        } else if index == 0 {
            y = 0
        } else if let hit, let rect = rects(hit).first {
            // A hit already in sight stays where it is; one out of sight comes to the middle.
            let visible = clip.documentVisibleRect.insetBy(dx: 0, dy: 40)
            if visible.contains(rect) { return }
            y = rect.midY - clip.bounds.height / 2
        } else {
            y = frame.minY - 12
        }
        y = min(max(0, y), max(0, textView.frame.height - clip.bounds.height))
        clip.scroll(to: CGPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(clip)
        if again {
            Task { @MainActor [weak self] in
                self?.land(index, hit: hit, offset: offset, again: false)
            }
        }
    }

    /// How far below the pane's top a block counts as the top one: a jump puts its block
    /// 12 pt below the top.
    private static let topProbe: CGFloat = 16

    /// The first block that shows, for the outline's current section and the way back.
    @objc func didScroll() {
        if let landing, Date() < landing.until, !relandScheduled {
            relandScheduled = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                relandScheduled = false
                guard let landing = self.landing, Date() < landing.until, let index = drawnIndex(for: landing.at) else { return }
                land(index, hit: landing.hit, offset: landing.offset, again: false)
            }
        }
        gutter.refresh()
        guard file == .document, let at = topBlock() else { return }
        if model.topBlock != at {
            model.topBlock = at
        }
        model.reached(at)
    }

    /// The reader scrolled, clicked or typed: the place is theirs now, not a jump's.
    @objc func readerMoved() {
        landing = nil
    }

    func topBlock() -> BlockAt? {
        let visible = scrollView.contentView.documentVisibleRect
        let origin = textView.textContainerOrigin
        let point = CGPoint(x: 0, y: max(0, visible.minY + Self.topProbe - origin.y))
        guard let fragment = layoutManager.textLayoutFragment(for: point) ?? layoutManager.textLayoutFragment(for: contentStorage.documentRange.location) else { return nil }
        var offset = offset(fragment.rangeInElement.location)
        // A fragment that ends above the top belongs to the block before the one in sight.
        if fragment.layoutFragmentFrame.maxY + origin.y < visible.minY + Self.topProbe {
            offset = self.offset(fragment.rangeInElement.endLocation)
        }
        guard let index = segmentIndex(at: offset) else { return nil }
        return segments[index].at ?? segments.lazy.compactMap(\.at).first
    }

    // MARK: Decorations

    func refreshHighlights() {
        // The current hit's own ink, solid on the accent, is a rendering attribute: the
        // text storage is never edited for a highlight.
        layoutManager.removeRenderingAttribute(.foregroundColor, for: contentStorage.documentRange)
        if file == .document, inputs.hits.indices.contains(inputs.currentHit) {
            let hit = inputs.hits[inputs.currentHit]
            if let found = hit.range, let blockRange = range(of: hit.at), let textRange = textRange(NSRange(location: blockRange.location + found.location, length: found.length)) {
                layoutManager.addRenderingAttribute(.foregroundColor, value: NSColor.white, for: textRange)
            }
        }
        textView.needsDisplay = true
    }

    /// What the web draws around the text, under it: quote bars, rules, contents leaders,
    /// the notes' section hairlines, the keyboard's selected blocks, find hits and the wash.
    func drawDecorations(in rect: NSRect) {
        guard !segments.isEmpty, let storage = textView.textStorage else { return }
        let origin = textView.textContainerOrigin
        let point = CGPoint(x: 0, y: max(0, rect.minY - origin.y))
        let start = layoutManager.textLayoutFragment(for: point)?.rangeInElement.location ?? contentStorage.documentRange.location
        var first: Int?
        var last = 0
        layoutManager.enumerateTextLayoutFragments(from: start, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            if frame.minY > rect.maxY { return false }
            let location = offset(fragment.rangeInElement.location)
            let end = offset(fragment.rangeInElement.endLocation)
            first = first ?? location
            last = end
            guard location < storage.length else { return true }
            drawParagraph(fragment, frame: frame, location: location, end: end, storage: storage)
            return true
        }
        if let line = editor.dropLine {
            NSColor.controlAccentColor.setFill()
            CGRect(x: origin.x, y: line - 1, width: columnWidth, height: 2).fill()
        }
        guard let first else { return }
        // The keyboard's selected blocks and the wash.
        let lower = segmentIndex(at: first) ?? 0
        let upper = segmentIndex(at: max(first, last - 1)) ?? lower
        for index in lower...upper {
            guard let at = segments[index].at else { continue }
            if inputs.selection.contains(at) || washed == at, case .block = segments[index].role, let frame = blockFrame(index) {
                let color = washed == at ? NSColor.controlAccentColor.withAlphaComponent(dark ? 0.24 : 0.14) : NSColor.controlAccentColor.withAlphaComponent(0.1)
                color.setFill()
                NSBezierPath(roundedRect: frame.insetBy(dx: -8, dy: -4), xRadius: 6, yRadius: 6).fill()
            }
        }
        // Find hits: the accent's wash, the current one solid.
        guard file == .document, !inputs.hits.isEmpty else { return }
        for index in lower...upper {
            guard case .block(let at) = segments[index].role else { continue }
            let blockStart = starts[index]
            for (position, hit) in inputs.hits.enumerated() where hit.at == at {
                guard let range = hit.range else {
                    if position == inputs.currentHit, let frame = blockFrame(index) {
                        NSColor.controlAccentColor.withAlphaComponent(0.5).setStroke()
                        let path = NSBezierPath(roundedRect: frame.insetBy(dx: -8, dy: -4), xRadius: 6, yRadius: 6)
                        path.lineWidth = 2
                        path.stroke()
                    }
                    continue
                }
                let current = position == inputs.currentHit
                let color = current ? NSColor.controlAccentColor : NSColor.controlAccentColor.withAlphaComponent(dark ? 0.3 : 0.18)
                color.setFill()
                let found = NSRange(location: blockStart + range.location, length: range.length)
                let font = storage.attribute(.font, at: min(storage.length - 1, found.location), effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: type.body)
                for line in glyphRects(found, font: font, pad: 2) {
                    NSBezierPath(roundedRect: line.insetBy(dx: -1, dy: 0), xRadius: 3, yRadius: 3).fill()
                }
            }
        }
    }

    private func drawParagraph(_ fragment: NSTextLayoutFragment, frame: CGRect, location: Int, end: Int, storage: NSTextStorage) {
        let attributes = storage.attributes(at: location, effectiveRange: nil)
        let lines = fragment.textLineFragments
        let textTop = frame.minY + (lines.first?.typographicBounds.minY ?? 0)
        let textBottom = frame.minY + (lines.last?.typographicBounds.maxY ?? frame.height)
        let isQuoted = (attributes[.emaLine] as? String)?.hasPrefix("q") == true || attributes[.emaQuoted] != nil
        if isQuoted {
            var bottom = textBottom
            // Through the gap to the next line of the same quote; the next quote has a bar
            // of its own.
            if end < storage.length, segmentIndex(at: end) == segmentIndex(at: location) {
                let next = storage.attributes(at: end, effectiveRange: nil)
                if (next[.emaLine] as? String)?.hasPrefix("q") == true || next[.emaQuoted] != nil {
                    bottom = frame.maxY
                }
            }
            NSColor.separatorColor.setFill()
            CGRect(x: textView.textContainerOrigin.x, y: textTop, width: type.quoteBar, height: bottom - textTop).fill()
        }
        if attributes[.emaRule] != nil {
            NSColor.separatorColor.setFill()
            CGRect(x: textView.textContainerOrigin.x, y: (textTop + textBottom) / 2, width: (columnWidth * 0.33).rounded(), height: 1).fill()
        }
        if attributes[.emaSectionRule] != nil {
            NSColor.separatorColor.setFill()
            CGRect(x: textView.textContainerOrigin.x, y: frame.minY, width: columnWidth, height: 1).fill()
        }
        // Inline code on a rounded chip, over the room restyle keeps beside it (`chipRects`).
        storage.enumerateAttribute(.emaMarks, in: NSRange(location: location, length: max(0, end - location))) { value, range, _ in
            guard InlineMarks(rawValue: value as? Int ?? 0).contains(.code), let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            (NSColor(named: "Chip") ?? .quaternarySystemFill).setFill()
            for rect in chipRects(range, font: font) {
                NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            }
        }
        storage.enumerateAttribute(.emaLeader, in: NSRange(location: location, length: max(0, end - location))) { value, range, _ in
            guard value != nil else { return }
            for rect in rects(range, type: .standard) {
                let dots = NSBezierPath()
                let y = rect.maxY - 7.5
                dots.move(to: CGPoint(x: rect.minX + 8, y: y))
                dots.line(to: CGPoint(x: rect.maxX - 8, y: y))
                dots.lineWidth = 1
                dots.setLineDash([1, 3], count: 2, phase: 0)
                NSColor.tertiaryLabelColor.setStroke()
                dots.stroke()
            }
        }
    }

    // MARK: Links and boxes

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL else { return true }
        switch url.scheme {
        case EditorSegments.foldScheme:
            let parts = url.absoluteString.dropFirst(EditorSegments.foldScheme.count + 1).split(separator: ".").compactMap { Int($0) }
            if parts.count == 2 { model.toggleFold(BlockAt(page: parts[0], index: parts[1])) }
        case EditorSegments.newScheme:
            Task { await model.openNew(file); startEditing() }
        case ProseRenderer.citeScheme:
            if let cite = ProseRenderer.cite(url) {
                let passage = segmentIndex(at: charIndex).flatMap { segments[$0].at }.flatMap { model.passage(beforeLinkAt: $0) }
                model.locate(label: cite.label, anchor: cite.anchor, passage: passage)
                hooks.showDocument()
            }
        default:
            // Nothing else in a document's text is a link to follow.
            break
        }
        return true
    }
}
