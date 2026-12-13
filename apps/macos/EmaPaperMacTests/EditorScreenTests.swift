import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// The document's and the notes' text in the Mac editor (docs/mac.md § Screens, *Document*;
/// docs/ios-editor.md), laid out on stub answers, light and dark, and what the Mac layer
/// adds to the model: the text's ranges for the blocks and the scroll requests' landing.
@Suite(.serialized) struct EditorScreenTests {
    static let markdown = """
        <!-- page: 1 -->
        # iBOT: Image BERT Pre-Training with Online Tokenizer

        We study **masked image modeling** with an *online tokenizer*. The loss is \
        $\\mathcal{L} = -\\sum_{i} m_i \\cdot P_\\theta(u_i)^\\top \\log P_\\phi(\\hat{u}_i)$ over masked patches, \
        and the teacher is an exponential moving average of the student, as in `DINO`.

        $$
        \\hat{\\theta} \\leftarrow \\lambda \\hat{\\theta} + (1 - \\lambda)\\, \\theta \\tag{1}
        $$

        | Method | Arch | Epochs | Top-1 |
        |--------|------|-------:|-------|
        | DINO   | ViT-S/16 | 800 | 77.0 |
        | iBOT   | ViT-S/16 | 800 | **79.5** |

        ![fig1](sightread://p1/120,80,520,920)
        Figure 1: Overview of iBOT. The online tokenizer is distilled from the student.

        > A tokenizer that is learned *jointly* with the target network keeps the semantics of the patches.

        <!-- page: 2 -->
        ## Results

        - Linear probing improves by 1.3 points.
        - H<sub>2</sub>O is not in this paper.

        1. Pre-train on ImageNet-1K for 800 epochs.
        2. Fine-tune with layer-wise decay.

        ```python
        loss = cross_entropy(student(x), teacher(x).detach())
        ```

        ---

        ![sketch](figures/img-0123456789abcdef.png)
        A sketch that is not on the server.

        ## Discussion

        Masked image modeling needs a tokenizer that captures the semantics of a patch; a fixed \
        tokenizer trained offline cannot adapt to the domain the student is pre-trained on.

        我們發現線上 tokenizer 能讓*遮罩影像建模*學到更有語意的特徵，並在 ImageNet-1K 的線性評估上提升 1.3 個百分點。

        ### Limitations

        The study covers ViT backbones only. Convolutional networks and hybrid architectures are \
        left to future work, as are longer schedules beyond 1600 epochs.

        Training costs grow with the number of global crops; we keep two throughout.

        Every experiment uses a single random seed for the reported numbers.

        ## Appendix

        Hyper-parameters follow DINO unless stated otherwise.
        """

    static let notes = """
        # Reading notes

        - check eq. 1
        - compare with DINO's *teacher* temperature

        ## Excerpts

        > Linear probing improves by 1.3 points.

        [Results](#results)
        """

    /// Inline code where its room is tight: opening a paragraph, starting a line it wraps
    /// onto, wrapping itself, between CJK characters, and one letter long.
    static let code = """
        `torch.compile` speeds up training when the graph is static, as in `DINO`.

        The tokenizer is shared with the teacher network and is loaded from `ibot.models.VisionTransformerWithHead.fromPretrained` before training.

        A long span wraps: `torch.compile(model, mode="max-autotune", fullgraph=True, dynamic=False, backend="inductor", options={"epilogue_fusion": True})` and the text goes on.

        我們沿用`DINO`的教師網路。

        `x` opens this line, 沿用`y`的 sits in CJK and `z` in Latin.
        """

    /// A picture the figure route answers with: a framed diagram in two inks.
    static let figurePNG: Data = {
        let image = NSImage(size: CGSize(width: 800, height: 360), flipped: false) { rect in
            NSColor(calibratedRed: 0.93, green: 0.95, blue: 0.98, alpha: 1).setFill()
            rect.fill()
            NSColor(calibratedRed: 0.2, green: 0.45, blue: 0.8, alpha: 1).setFill()
            NSBezierPath(roundedRect: CGRect(x: 60, y: 120, width: 240, height: 120), xRadius: 12, yRadius: 12).fill()
            NSColor(calibratedRed: 0.85, green: 0.45, blue: 0.2, alpha: 1).setFill()
            NSBezierPath(roundedRect: CGRect(x: 500, y: 120, width: 240, height: 120), xRadius: 12, yRadius: 12).fill()
            NSColor.darkGray.setStroke()
            let arrow = NSBezierPath()
            arrow.move(to: CGPoint(x: 310, y: 180))
            arrow.line(to: CGPoint(x: 490, y: 180))
            arrow.lineWidth = 4
            arrow.stroke()
            return true
        }
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return bitmap.representation(using: .png, properties: [:])!
    }()

    /// The notes another client saved, which a conflicting save finds.
    static let theirNotes = "# Reading notes\n\n- check eq. 1\n- edited on the web meanwhile"

    /// The app on stub answers; the texts saved go to `saved`, each answered with a new
    /// revision. `failing` answers the document's text with a 500, `failingSave` every save;
    /// `notesConflict` refuses a notes save with a 409, the notes read afterwards being
    /// `theirNotes`.
    @MainActor static func app(saved: Locked<[String]>? = nil, failing: Bool = false, failingSave: Bool = false, notesConflict: Bool = false, document: String = markdown) -> AppModel {
        let figure = figurePNG
        let notesChanged = Locked(false)
        let (session, config) = StubURLProtocol.session { request, body in
            let path = request.url!.path()
            if request.httpMethod == "PUT" {
                if failingSave {
                    return .json(#"{"error": {"type": "internal", "message": "The server could not write the file"}}"#, status: 500)
                }
                if notesConflict, path.hasSuffix("/notes.md") {
                    notesChanged.withLock { $0 = true }
                    return .json(#"{"error": {"type": "revision_conflict", "message": "The notes changed"}}"#, status: 409)
                }
                saved?.withLock { $0.append(String(decoding: body, as: UTF8.self)) }
                return .json(#"{"revision": "d2"}"#)
            }
            switch path {
            case "/api/me": return .json(ScreenTests.me)
            case "/api/skills":
                return .json(#"{"skills": [{"name": "summarize", "description": "Summarize the selection", "user_invocable": true}]}"#)
            case "/v1/library/documents/34/doc.md":
                if failing {
                    return .json(#"{"error": {"type": "internal", "message": "The text could not be read"}}"#, status: 500)
                }
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": #""d1""#], body: Data(document.utf8))
            case "/v1/library/documents/34/notes.md":
                let theirs = notesChanged.withLock { $0 }
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": theirs ? #""n2""# : #""n1""#], body: Data((theirs ? theirNotes : notes).utf8))
            case "/v1/library/documents/34/figures/1/120,80,520,920":
                return StubURLProtocol.Answer(headers: ["Content-Type": "image/png"], body: figure)
            default: return .json(#"{"error": {"type": "invalid_request", "message": "No such thing"}}"#, status: 404)
            }
        }
        return AppModel(
            config: config, session: session,
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r")),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            caches: AccountCaches(
                cachesRoot: .temporaryDirectory.appending(path: UUID().uuidString),
                originalsRoot: .temporaryDirectory.appending(path: UUID().uuidString)
            )
        )
    }

    /// A model whose settings (the folds) go to a store of its own, `suite`.
    @MainActor static func model(_ app: AppModel, suite: String = UUID().uuidString) -> EditorModel {
        EditorModel(documentID: 34, api: app.api, caches: app.caches, userID: 7, defaults: UserDefaults(suiteName: suite)!, saveDelay: .milliseconds(50))
    }

    /// A model loaded and its text laid out in a window's scroll view, as the editor view
    /// hosts it, at the reading window's size.
    @MainActor static func laidOut(_ file: UndoFile, size: CGSize = CGSize(width: 1180, height: 760), saved: Locked<[String]>? = nil, suite: String = UUID().uuidString, document: String = markdown) async throws -> (EditorModel, EditorController, NSWindow) {
        let app = app(saved: saved, document: document)
        let model = model(app, suite: suite)
        await model.load()
        try #require(model.isLoaded)
        let controller = EditorController(model: model, file: file, hooks: EditorHooks())
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = controller.scrollView
        controller.update(model: model, hooks: EditorHooks(), inputs: EditorInputs(model: model, file: file, margins: .standard))
        controller.didResize()
        return (model, controller, window)
    }

    // MARK: Screens

    @Test @MainActor func document() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let model = Self.model(app)
            let view = EditorView(model: model, file: .document, hooks: EditorHooks(onReveal: { _, _ in }))
            try await ScreenTests.show("editor-document\(dark ? "-dark" : "")", view, app: app, dark: dark) { model.isLoaded }
            #expect(model.loadFailure == nil)
            #expect(model.placed.count > 10)
            #expect(model.editing == nil)
        }
    }

    /// Further down, through the view's own path: a washed jump made once the text loaded,
    /// landing on the lists, code, the rule, a picture that is not there and the CJK text,
    /// with the way back to the title.
    @Test @MainActor func documentScrolled() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let model = Self.model(app)
            var target: BlockAt?
            try await ScreenTests.show("editor-document-scrolled\(dark ? "-dark" : "")", EditorView(model: model, file: .document), app: app, dark: dark) {
                if target == nil, model.isLoaded, model.topBlock != nil, let results = model.placed.first(where: { $0.block.src == "## Results" }) {
                    target = results.at
                    model.jump(to: results.at, wash: true)
                }
                return target != nil && model.scrollRequest == nil && model.topBlock == target
            }
            #expect(model.topBlock == target)
            #expect(model.wayBack?.at == model.placed[0].at)
            #expect(model.editing == nil)
        }
    }

    /// The way back in a pane as narrow as the document beside the notes: one line, the
    /// title cut in its middle, inside the pane.
    @Test @MainActor func wayBackInANarrowPane() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let model = Self.model(app)
            var target: BlockAt?
            try await ScreenTests.show("editor-way-back-narrow\(dark ? "-dark" : "")", EditorView(model: model, file: .document), app: app, size: CGSize(width: 360, height: 560), dark: dark) {
                if target == nil, model.isLoaded, model.topBlock != nil, let results = model.placed.first(where: { $0.block.src == "## Results" }) {
                    target = results.at
                    model.jump(to: results.at, wash: false)
                }
                return target != nil && model.scrollRequest == nil && model.topBlock == target
            }
            #expect(model.wayBack?.heading == "iBOT: Image BERT Pre-Training with Online Tokenizer")
        }
    }

    /// A save that failed: the reason on a pill at the pane's foot, the text kept.
    @Test @MainActor func notSaved() async throws {
        for dark in [false, true] {
            let app = Self.app(failingSave: true)
            let model = Self.model(app)
            var edited = false
            try await ScreenTests.show("editor-not-saved\(dark ? "-dark" : "")", EditorView(model: model, file: .document), app: app, dark: dark) {
                if !edited, model.isLoaded, let paragraph = model.placed.first(where: { $0.block.src.hasPrefix("We study") }) {
                    edited = true
                    Task {
                        await model.open(BlockRef(file: .document, at: paragraph.at))
                        model.liveEdit(paragraph.block.src + " Edited.")
                        await model.close()
                    }
                }
                return model.saver(.document).failure != nil
            }
            #expect(model.saver(.document).isDirty)
            #expect(model.text(.document).contains("as in `DINO`. Edited."))
        }
    }

    /// The notes as a pane of their own, at the reading sizes, and beside the document, in
    /// the column's at its left (docs/mac.md § Windows and menus).
    @Test @MainActor func notes() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let model = Self.model(app)
            // At its size: the window otherwise may shrink to the hosted view's smallest.
            let pane = EditorView(model: model, file: .notes).frame(minWidth: 900, minHeight: 600)
            try await ScreenTests.show("editor-notes\(dark ? "-dark" : "")", pane, app: app, size: CGSize(width: 900, height: 600), dark: dark) { model.isLoaded }
            #expect(model.notesPlaced.count == 5)
        }
        let app = Self.app()
        let model = Self.model(app)
        let beside = HStack(spacing: 0) {
            EditorView(model: model, file: .notes).frame(width: 340)
            Divider()
            EditorView(model: model, file: .document)
        }
        for dark in [false, true] {
            try await ScreenTests.show("editor-beside\(dark ? "-dark" : "")", beside, app: app, size: CGSize(width: 1280, height: 800), dark: dark) { model.isLoaded }
        }
        #expect(!model.markers.isEmpty)
        #expect(model.editing == nil)
    }

    /// The document at the *Wide* margins step in a wide window, its find hits marked. The
    /// step is read from a store of the test's own.
    @Test @MainActor func wideAndFound() async throws {
        let app = Self.app()
        let model = Self.model(app)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ReaderMargins.wide.rawValue, forKey: ReaderMargins.storageKey)
        model.findQuery = "masked"
        let view = EditorView(model: model, file: .document).defaultAppStorage(defaults)
        for dark in [false, true] {
            try await ScreenTests.show("editor-wide-find\(dark ? "-dark" : "")", view, app: app, size: CGSize(width: 1440, height: 900), dark: dark) { model.isLoaded && !model.hits.isEmpty }
        }
    }

    /// Inline code where its room is tight (`code`), its find hits marked: each chip round
    /// its glyphs and inside the column, each hit's box on its word.
    @Test @MainActor func inlineCode() async throws {
        for dark in [false, true] {
            let app = Self.app(document: Self.code)
            let model = Self.model(app)
            model.findQuery = "DINO"
            try await ScreenTests.show("editor-code\(dark ? "-dark" : "")", EditorView(model: model, file: .document), app: app, dark: dark) { model.isLoaded && !model.hits.isEmpty }
            #expect(model.hits.count == 2)
        }
    }

    /// A text that could not be read: never a blank pane, and a retry.
    @Test @MainActor func loadFailed() async throws {
        for dark in [false, true] {
            let app = Self.app(failing: true)
            let model = Self.model(app)
            try await ScreenTests.show("editor-load-failed\(dark ? "-dark" : "")", EditorView(model: model, file: .document), app: app, dark: dark) { model.loadFailure != nil }
            #expect(!model.isLoaded)
            #expect(!model.isEditable)
        }
    }

    /// A notes save the server refused offers both copies; the document, not drawing the
    /// conflict itself, brings the notes into sight.
    @Test @MainActor func notesConflict() async throws {
        let app = Self.app(notesConflict: true)
        let model = Self.model(app)
        var askedForNotes = false
        var edited = false
        let view = EditorView(model: model, file: .document, hooks: EditorHooks(showNotes: { askedForNotes = true }))
        try await ScreenTests.show("editor-notes-conflict-document", view, app: app) {
            if !edited, model.isLoaded, let item = model.notesPlaced.first(where: { $0.block.src.hasPrefix("- check") }) {
                edited = true
                Task {
                    await model.open(BlockRef(file: .notes, at: item.at))
                    model.liveEdit("- check eq. 1 and eq. 2\n- compare with DINO's *teacher* temperature")
                    await model.close()
                }
            }
            return askedForNotes
        }
        let conflict = try #require(model.notes.conflict)
        #expect(conflict.theirs == Self.theirNotes)
        #expect(conflict.mine.contains("eq. 2"))
        for dark in [false, true] {
            try await ScreenTests.show("editor-notes-conflict\(dark ? "-dark" : "")", NotesConflictSheet(conflict: conflict, model: model), app: app, size: CGSize(width: 680, height: 420), dark: dark) { true }
        }
    }

    // MARK: The Mac layer

    /// TextKit 2 throughout: the text view never falls back to the layout manager.
    @Test @MainActor func textKit2() async throws {
        let (_, controller, window) = try await Self.laidOut(.document)
        defer { window.close() }
        #expect(controller.textView.textLayoutManager != nil)
        #expect(controller.textView.textContentStorage === controller.contentStorage)
    }

    /// Each block of prose draws exactly its `ProseLines.string` at the range the controller
    /// maps it to, so a find hit and a caret offset are the block's start plus the offset.
    @Test @MainActor func blockRanges() async throws {
        let (model, controller, window) = try await Self.laidOut(.document)
        defer { window.close() }
        let text = controller.textView.string as NSString
        var prose = 0
        for placed in model.placed {
            guard let range = controller.range(of: placed.at) else {
                Issue.record("block \(placed.at) is not drawn")
                continue
            }
            if let lines = ProseLines.lines(placed.block, EditorModel.options(.document)) {
                #expect(text.substring(with: range) == ProseLines.string(lines))
                prose += 1
            }
        }
        #expect(prose >= 8)
        // The segments tile the text, each ending in its line break.
        let total = zip(controller.starts, controller.segments).reduce(0) { offset, pair in
            #expect(pair.0 == offset)
            #expect(text.character(at: pair.0 + pair.1.length - 1) == 10)
            return offset + pair.1.length
        }
        #expect(total == text.length)

        model.findQuery = "masked"
        controller.update(model: model, hooks: EditorHooks(), inputs: EditorInputs(model: model, file: .document, margins: .standard))
        let ranged = model.hits.compactMap { hit in hit.range.map { (hit.at, $0) } }
        #expect(ranged.count >= 3)
        for (at, range) in ranged {
            let start = try #require(controller.range(of: at)).location
            #expect(text.substring(with: NSRange(location: start + range.location, length: range.length)).lowercased() == "masked")
        }
    }

    /// A jump brings its block to the top of the pane, washes it, reports it as the top
    /// block and is taken once.
    @Test @MainActor func scrollRequestLands() async throws {
        let (model, controller, window) = try await Self.laidOut(.document)
        defer { window.close() }
        for _ in 0..<40 where !controller.picturesSettled {
            try await Task.sleep(for: .milliseconds(50))
        }
        let target = try #require(model.placed.first { $0.block.src == "## Results" }).at
        model.scrollRequest = EditorModel.ScrollRequest(ref: BlockRef(file: .document, at: target), wash: true)
        controller.update(model: model, hooks: EditorHooks(), inputs: EditorInputs(model: model, file: .document, margins: .standard))
        try await Task.sleep(for: .milliseconds(200))
        #expect(controller.scrollView.contentView.bounds.minY > 100)
        #expect(controller.topBlock() == target)
        #expect(model.topBlock == target)
        #expect(controller.washed == target)
        #expect(model.scrollRequest == nil)

        // Back to the top: the first block.
        model.scrollRequest = EditorModel.ScrollRequest(ref: BlockRef(file: .document, at: model.placed[0].at), wash: false)
        controller.update(model: model, hooks: EditorHooks(), inputs: EditorInputs(model: model, file: .document, margins: .standard))
        try await Task.sleep(for: .milliseconds(200))
        #expect(controller.scrollView.contentView.bounds.minY == 0)
        #expect(model.topBlock == model.placed[0].at)
    }

    /// A jump made while the figure above is still being fetched stays on its block once the
    /// picture came and drew taller than its frame.
    @Test @MainActor func scrollRequestLandsWhilePictureLoads() async throws {
        let (model, controller, window) = try await Self.laidOut(.document)
        defer { window.close() }
        #expect(!controller.picturesSettled)
        let target = try #require(model.placed.first { $0.block.src == "## Results" }).at
        model.scrollRequest = EditorModel.ScrollRequest(ref: BlockRef(file: .document, at: target), wash: false)
        Self.update(controller, model)
        // Landed at once, not only on a later pass.
        #expect(controller.topBlock() == target)
        for _ in 0..<40 where !controller.picturesSettled {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.scrollView.contentView.bounds.minY > 100)
        #expect(controller.topBlock() == target)
        #expect(model.topBlock == target)
    }

    /// A jump far down a long text, made as soon as it loaded, lands and stays.
    @Test @MainActor func scrollRequestLandsInALongText() async throws {
        let paragraphs = (1...200).map { "Paragraph \($0): masked image modeling with an online tokenizer, distilled from the student as the teacher's exponential moving average." }
        // A pane's worth of text after the heading, so that it can come to the top.
        let long = "# A long paper\n\n" + paragraphs[..<180].joined(separator: "\n\n") + "\n\n## Near the end\n\n" + paragraphs[180...].joined(separator: "\n\n")
        let (model, controller, window) = try await Self.laidOut(.document, document: long)
        defer { window.close() }
        let target = try #require(model.placed.first { $0.block.src == "## Near the end" }).at
        model.scrollRequest = EditorModel.ScrollRequest(ref: BlockRef(file: .document, at: target), wash: false)
        Self.update(controller, model)
        #expect(controller.topBlock() == target)
        try await Task.sleep(for: .milliseconds(500))
        #expect(controller.topBlock() == target)
        #expect(model.topBlock == target)
    }

    /// Text drawn anew above the pane's top block leaves that block where it was.
    @Test @MainActor func placeKeptWhenTextAboveChanges() async throws {
        let (model, controller, window) = try await Self.laidOut(.document)
        defer { window.close() }
        for _ in 0..<40 where !controller.picturesSettled {
            try await Task.sleep(for: .milliseconds(50))
        }
        let target = try #require(model.placed.first { $0.block.src == "## Results" }).at
        model.scrollRequest = EditorModel.ScrollRequest(ref: BlockRef(file: .document, at: target), wash: false)
        Self.update(controller, model)
        for _ in 0..<160 where controller.topBlock() != target {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(controller.topBlock() == target)
        // The place is the reader's now: the jump's landing no longer holds it.
        controller.readerMoved()
        let clip = controller.scrollView.contentView
        func offset() throws -> CGFloat {
            let at = try #require(model.placed.first { $0.block.src == "## Results" }).at
            let range = try #require(controller.range(of: at))
            let frame = try #require(controller.fragmentFrames(NSRange(location: range.location, length: 1)).first)
            return clip.bounds.minY - frame.minY
        }
        let before = try offset()

        let first = model.placed[1]
        await model.open(BlockRef(file: .document, at: first.at))
        model.liveEdit(first.block.src + "\n\nA paragraph added above the place being read, long enough to wrap onto a second line of the column.")
        await model.close()
        Self.update(controller, model)
        let moved = try #require(model.placed.first { $0.block.src == "## Results" }).at
        for _ in 0..<160 {
            if controller.topBlock() == moved, abs(try offset() - before) < 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(controller.topBlock() == moved)
        #expect(abs(try offset() - before) < 1)
    }

    /// The column's measure follows the margins step at every pane width (docs/mac.md
    /// § Screens, *Document*): 70 % of the pane inside its 40 pt padding at *Standard*, never
    /// narrower than its column in a 900 pt pane nor wider than the pane less 32 pt at each
    /// side, so beside the notes and the Agent the text keeps its margins and never jumps.
    @Test func measure() {
        let standard = ReaderMeasure(margins: .standard)
        #expect(standard.column(pane: 1180) == ((1180 - 80) * 0.7).rounded())
        #expect(standard.inset(pane: 1180) == ((1180 - standard.column(pane: 1180)) / 2).rounded(.down))
        // Beside the notes or the Agent, down to the 360 pt the document keeps.
        let columns: [(pane: CGFloat, column: CGFloat)] = [(900, 574), (880, 574), (853, 574), (800, 574), (638, 574), (624, 560), (600, 536), (480, 416), (360, 296)]
        for (pane, column) in columns {
            #expect(standard.column(pane: pane) == column, "\(pane)")
        }
        #expect(standard.inset(pane: 800) == 113)
        #expect(standard.inset(pane: 480) == 32)
        // A legacy scroller's lane comes out of the pane before the step is taken.
        #expect(standard.column(pane: 1180, scroller: 15) == ((1180 - 15 - 80) * 0.7).rounded())
        // The other steps keep their share in a wide pane.
        #expect(ReaderMeasure(margins: .widest).column(pane: 1180) == 440)
        #expect(ReaderMeasure(margins: ReaderMargins.none).column(pane: 1180) == 1116)
        #expect(ReaderMeasure(margins: ReaderMargins.none).column(pane: 800) == 736)
        #expect(ReaderMeasure(margins: .standard, isColumn: true).column(pane: 340) == 300)
        // No step jumps: a pane 1 pt wider widens the column by 1 pt at most, never narrows it.
        for margins in ReaderMargins.allCases {
            let measure = ReaderMeasure(margins: margins)
            let jumps = (361...1400).map(CGFloat.init).filter { pane in
                let change = measure.column(pane: pane) - measure.column(pane: pane - 1)
                return change < 0 || change > 1
            }
            #expect(jumps.isEmpty, "\(margins): \(jumps.prefix(3))")
        }
    }

    /// A copy hands back markdown: whole blocks as their source, a part of a paragraph as the
    /// markdown of what is selected.
    @Test @MainActor func copyAsMarkdown() async throws {
        let (model, controller, window) = try await Self.laidOut(.document)
        defer { window.close() }
        let heading = try #require(model.placed.first { $0.block.src == "## Results" }).at
        let list = try #require(model.placed.first { $0.block.src.hasPrefix("- Linear probing") }).at
        let headingRange = try #require(controller.range(of: heading))
        let listRange = try #require(controller.range(of: list))
        #expect(controller.markdown(of: NSRange(location: headingRange.location, length: NSMaxRange(listRange) - headingRange.location))
            == "## Results\n\n- Linear probing improves by 1.3 points.\n- H<sub>2</sub>O is not in this paper.")
        let paragraph = try #require(model.placed.first { $0.block.src.hasPrefix("We study") }).at
        let start = try #require(controller.range(of: paragraph)).location
        let bold = (controller.textView.string as NSString).range(of: "masked image modeling")
        #expect(controller.markdown(of: NSRange(location: start, length: NSMaxRange(bold) - start)) == "We study **masked image modeling**")
    }

    /// The backlink marker sits beside the block the notes quote, and nowhere else.
    @Test @MainActor func backlinkMarker() async throws {
        let (model, controller, window) = try await Self.laidOut(.document, size: CGSize(width: 1440, height: 900))
        defer { window.close() }
        for _ in 0..<40 where !controller.picturesSettled {
            try await Task.sleep(for: .milliseconds(50))
        }
        func markers() -> [CGRect] {
            controller.textView.subviews.compactMap { $0 as? GutterButton }.filter { !$0.isHidden && $0.toolTip == String(localized: "editor.menu.see_excerpt") }.map(\.frame)
        }
        let target = try #require(model.markers.keys.first)
        controller.scroll(to: target, wash: false)
        try await Task.sleep(for: .milliseconds(200))
        controller.gutter.refresh()
        let index = try #require(controller.drawnIndex(for: target))
        let block = try #require(controller.blockFrame(index))
        let firstLine = try #require(controller.firstLineCenter(index))
        #expect(markers().count == 1)
        #expect(markers().allSatisfy { block.minY <= $0.midY && $0.midY <= block.maxY && abs($0.midY - firstLine) <= 1 })
    }

    /// Emphasis on CJK, which the system italic does not cover, takes its own face slanted;
    /// the Latin of the same paragraph keeps its own; the paragraph reads back as its source.
    @Test @MainActor func cjkEmphasisIsSlanted() async throws {
        let (model, controller, window) = try await Self.laidOut(.document)
        defer { window.close() }
        let block = try #require(model.placed.first { $0.block.src.hasPrefix("我們發現") })
        let range = try #require(controller.range(of: block.at))
        let storage = try #require(controller.textView.textStorage)
        let text = storage.string as NSString
        let emphasis = text.range(of: "遮罩影像建模")
        let slanted = try #require(storage.attribute(.font, at: emphasis.location, effectiveRange: nil) as? NSFont)
        #expect(CTFontGetMatrix(slanted).c > 0.15)
        #expect(slanted.pointSize == ReaderType.document().body)
        let plain = try #require(storage.attribute(.font, at: text.range(of: "我們發現").location, effectiveRange: nil) as? NSFont)
        #expect(CTFontGetMatrix(plain).c == 0)
        let italic = try #require(storage.attribute(.font, at: text.range(of: "online tokenizer").location, effectiveRange: nil) as? NSFont)
        #expect(italic.fontDescriptor.symbolicTraits.contains(.italic))
        #expect(CTFontGetMatrix(italic).c == 0)
        #expect(ProseRenderer.markdown(storage.attributedSubstring(from: range)) == block.block.src)
    }

    /// A find hit's box sits round its word, from the ascender to the descender about the
    /// line's own baseline, also on the line an inline formula makes deeper.
    @Test @MainActor func findHitsSitOnTheirWords() async throws {
        let (model, controller, window) = try await Self.laidOut(.document)
        defer { window.close() }
        model.findQuery = "masked"
        Self.update(controller, model)
        let storage = try #require(controller.textView.textStorage)
        let origin = controller.textView.textContainerOrigin
        var deeper = 0
        for hit in model.hits {
            guard let found = hit.range, let block = controller.range(of: hit.at) else { continue }
            let range = NSRange(location: block.location + found.location, length: found.length)
            let font = try #require(storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
            let box = try #require(controller.glyphRects(range, font: font, pad: 2).first)
            let location = try #require(controller.location(range.location))
            let fragment = try #require(controller.layoutManager.textLayoutFragment(for: location))
            let offset = controller.offset(location) - controller.offset(fragment.rangeInElement.location)
            let line = try #require(fragment.textLineFragments.first { NSLocationInRange(offset, $0.characterRange) })
            let top = fragment.layoutFragmentFrame.minY + origin.y + line.typographicBounds.minY
            let baseline = top + line.glyphOrigin.y
            #expect(abs(box.minY - (baseline - font.ascender - 2)) < 0.5)
            #expect(abs(box.maxY - (baseline - font.descender + 2)) < 0.5)
            if line.typographicBounds.maxY - line.glyphOrigin.y > -font.descender + 4 { deeper += 1 }
        }
        #expect(deeper >= 1)
    }

    /// A find hit's box spans its word's glyphs: not the room a kern keeps after inline code
    /// or before it, nor the space TextKit puts between CJK and Latin text, which sit
    /// between two characters' frames.
    @Test @MainActor func findHitsSpanTheirGlyphs() async throws {
        let (model, controller, window) = try await Self.laidOut(.document, document: Self.code)
        defer { window.close() }
        let storage = try #require(controller.textView.textStorage)
        let text = storage.string as NSString
        func boxes(_ query: String) throws -> [(range: NSRange, box: CGRect)] {
            model.findQuery = query
            Self.update(controller, model)
            return try model.hits.compactMap { hit in
                guard let found = hit.range, let block = controller.range(of: hit.at) else { return nil }
                let range = NSRange(location: block.location + found.location, length: found.length)
                let font = try #require(storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
                let box = try #require(controller.glyphRects(range, font: font, pad: 2).first)
                let frame = try #require(controller.rects(range, type: .standard).first)
                #expect(box.minX >= frame.minX - 0.01 && box.maxX <= frame.maxX + 0.01)
                return (range, box)
            }
        }
        // Within a word or a code span: its glyphs' width, the room beside it left out.
        var measured = 0
        for query in ["DINO", "沿用", "static, as in"] {
            for (range, box) in try boxes(query) {
                let plain = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
                plain.removeAttribute(.kern, range: NSRange(location: 0, length: plain.length))
                #expect(abs(box.width - plain.size().width) < 0.5, "\(query): \(box.width) against \(plain.size().width)")
                measured += 1
            }
        }
        #expect(measured == 5)
        // Into or out of a code span: the room between its words kept, its ends at the
        // outer glyphs, where an unkerned neighbour's edge is exact.
        let dino = try boxes("DINO")
        try #require(dino.count == 2)
        let cjk = try #require(try boxes("用DINO").first)
        let before = try #require(controller.rects(text.range(of: "沿"), type: .standard).first)
        #expect(abs(cjk.box.minX - before.maxX) < 0.5)
        #expect(abs(cjk.box.maxX - dino[1].box.maxX) < 0.5)
        let latin = try #require(try boxes("DINO.").first)
        let stop = try #require(controller.rects(NSRange(location: NSMaxRange(latin.range) - 1, length: 1), type: .standard).first)
        #expect(abs(latin.box.minX - dino[0].box.minX) < 0.5)
        #expect(abs(latin.box.maxX - stop.maxX) < 0.5)
    }

    /// Inline code's chip takes the room restyle keeps beside its glyphs, the same on either
    /// side, and stays in the column where there is none: code opening a paragraph is
    /// indented by the room, a run starting or continuing a wrapped line is flush with the
    /// text.
    @Test @MainActor func inlineCodeChipsStayInTheColumn() async throws {
        let (_, controller, window) = try await Self.laidOut(.document, document: Self.code)
        defer { window.close() }
        let storage = try #require(controller.textView.textStorage)
        let left = controller.textView.textContainerOrigin.x
        let room = ProseRenderer.codeRoom
        var runs: [NSRange] = []
        storage.enumerateAttribute(.emaMarks, in: NSRange(location: 0, length: storage.length)) { value, run, _ in
            if InlineMarks(rawValue: value as? Int ?? 0).contains(.code) { runs.append(run) }
        }
        try #require(runs.count == 8)
        var chips: [[CGRect]] = []
        var glyphs: [[CGRect]] = []
        for run in runs {
            let font = try #require(storage.attribute(.font, at: run.location, effectiveRange: nil) as? NSFont)
            glyphs.append(controller.glyphRects(run, font: font, pad: 1))
            chips.append(controller.chipRects(run, font: font))
            try #require(chips.last?.count == glyphs.last?.count)
            for chip in chips.last ?? [] {
                #expect(chip.minX >= left - 0.5)
            }
            #expect(abs((chips.last?.last?.maxX ?? 0) - (glyphs.last?.last?.maxX ?? 0) - room) < 0.5)
        }
        // Opening its paragraph: the first line indented by the room, the chip at the column.
        #expect(abs(glyphs[0][0].minX - (left + room)) < 0.5)
        #expect(abs(chips[0][0].minX - left) < 0.5)
        // In the line, and between CJK characters: the room on either side.
        for index in [1, 4] {
            #expect(glyphs[index].count == 1)
            #expect(abs(glyphs[index][0].minX - chips[index][0].minX - room) < 0.5)
        }
        // Starting the line it wrapped onto: flush with the text at the column.
        let before = try #require(controller.rects(NSRange(location: runs[2].location - 1, length: 1), type: .standard).first)
        let first = try #require(controller.rects(NSRange(location: runs[2].location, length: 1), type: .standard).first)
        try #require(before.minY < first.minY)
        #expect(abs(chips[2][0].minX - left) < 0.5)
        // Wrapping: each line after the first flush with the text at the column; the first
        // ends at its last glyph, not over the space the line breaks after.
        try #require(glyphs[3].count > 1)
        for chip in chips[3].dropFirst() {
            #expect(abs(chip.minX - left) < 0.5)
        }
        let text = storage.string as NSString
        let breakAfter = try #require((runs[3].location..<NSMaxRange(runs[3])).first { location in
            let space = controller.rects(NSRange(location: location, length: 1), type: .standard).first
            let next = controller.rects(NSRange(location: location + 1, length: 1), type: .standard).first
            return text.character(at: location) == 0x20 && (space?.minY ?? 0) < (next?.minY ?? 0)
        })
        let lastGlyph = try #require(controller.rects(NSRange(location: breakAfter - 1, length: 1), type: .standard).first)
        #expect(chips[3][0].maxX <= lastGlyph.maxX + 0.5)
        // One letter: opening its paragraph as a longer span does; in Latin with the room on
        // either side; in CJK between its neighbours' glyphs, overlapping neither.
        let letter = { (run: Int) in (text.substring(with: runs[run]) as NSString).size(withAttributes: [.font: storage.attribute(.font, at: runs[run].location, effectiveRange: nil) as Any]).width }
        #expect(abs(glyphs[5][0].minX - (left + room)) < 0.5)
        #expect(abs(glyphs[5][0].width - letter(5)) < 0.5)
        #expect(abs(chips[5][0].minX - left) < 0.5)
        #expect(abs(glyphs[7][0].width - letter(7)) < 0.5)
        #expect(abs(glyphs[7][0].minX - chips[7][0].minX - room) < 0.5)
        // Each neighbour's glyph from its frame's edge that no kern moves.
        let cjkFont = try #require(storage.attribute(.font, at: runs[6].location - 1, effectiveRange: nil) as? NSFont)
        let yong = try #require(controller.rects(NSRange(location: runs[6].location - 1, length: 1), type: .standard).first)
        let de = try #require(controller.rects(NSRange(location: NSMaxRange(runs[6]), length: 1), type: .standard).first)
        #expect(chips[6][0].minX >= yong.minX + ("用" as NSString).size(withAttributes: [.font: cjkFont]).width - 0.5)
        #expect(chips[6][0].maxX <= de.maxX - ("的" as NSString).size(withAttributes: [.font: cjkFont]).width + 0.5)
    }

    /// The backlink marker follows its block when the text above it is laid out anew (the
    /// figure came, the margins' step changed), with no scroll to move it.
    @Test @MainActor func backlinkMarkerFollowsTheLayout() async throws {
        let (model, controller, window) = try await Self.laidOut(.document, size: CGSize(width: 1440, height: 1100))
        defer { window.close() }
        window.orderFrontRegardless()
        controller.update(model: model, hooks: EditorHooks(), inputs: EditorInputs(model: model, file: .document, margins: .wide))
        for _ in 0..<40 where !controller.picturesSettled {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(500))
        let target = try #require(model.markers.keys.first)
        let index = try #require(controller.drawnIndex(for: target))
        let firstLine = try #require(controller.firstLineCenter(index))
        try #require(firstLine < controller.textView.visibleRect.maxY - 40)
        let markers = controller.textView.subviews.compactMap { $0 as? GutterButton }.filter { !$0.isHidden && $0.toolTip == String(localized: "editor.menu.see_excerpt") }
        #expect(markers.count == 1)
        #expect(markers.allSatisfy { abs($0.frame.midY - firstLine) <= 1 })
    }

    /// A jump keeps the way back to where the reader was; scrolling back there later drops it.
    @Test @MainActor func wayBackGoesOnceReached() async throws {
        let (model, controller, window) = try await Self.laidOut(.document)
        defer { window.close() }
        let first = model.placed[0].at
        #expect(model.topBlock == first)
        let target = try #require(model.placed.first { $0.block.src == "## Results" }).at
        model.jump(to: target)
        Self.update(controller, model)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.topBlock == target)
        #expect(model.wayBack?.at == first)
        try await Task.sleep(for: .milliseconds(1400))
        controller.scrollView.contentView.scroll(to: .zero)
        #expect(model.topBlock == first)
        #expect(model.wayBack == nil)
    }

    // MARK: Editing

    @MainActor static func update(_ controller: EditorController, _ model: EditorModel) {
        controller.update(model: model, hooks: EditorHooks(), inputs: EditorInputs(model: model, file: controller.file, margins: .standard))
    }

    /// A caret settling in a paragraph opens it in place, its text untouched; what is typed
    /// there reaches the file as markdown and is saved once the editor closes.
    @Test @MainActor func editInPlace() async throws {
        let saved = Locked<[String]>([])
        let (model, controller, window) = try await Self.laidOut(.document, saved: saved)
        defer { window.close() }
        let paragraph = try #require(model.placed.first { $0.block.src.hasPrefix("Masked image modeling needs") }).at
        let before = try #require(controller.range(of: paragraph))
        let drawn = controller.textView.string
        controller.textView.setSelectedRange(NSRange(location: before.location + 7, length: 0))
        for _ in 0..<40 where model.editing == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        Self.update(controller, model)
        #expect(model.editing?.ref.at == paragraph)
        #expect(model.editing?.caret == 7)
        #expect(controller.editorRange == before)
        #expect(controller.textView.string == drawn)

        // Typing outside the open block is refused.
        #expect(!controller.textView(controller.textView, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementString: "x"))
        controller.textView.insertText("very ", replacementRange: NSRange(location: before.location + 7, length: 0))
        // The edit reaches the model on its own, after the editor's pause: waited for, not
        // timed, as a loaded machine runs late.
        for _ in 0..<160 where !model.text(.document).contains("Masked very image modeling") {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(model.text(.document).contains("Masked very image modeling needs a tokenizer"))
        Self.update(controller, model)
        #expect(controller.editorRange?.length == before.length + 5)
        #expect(controller.textView.string.contains("Masked very image modeling"))

        controller.finishEditing(select: true)
        for _ in 0..<160 where model.editing != nil || model.selection?.first != paragraph || saved.withLock({ $0.isEmpty }) {
            try await Task.sleep(for: .milliseconds(25))
        }
        Self.update(controller, model)
        #expect(model.editing == nil)
        #expect(model.selection?.first == paragraph)
        #expect(saved.withLock { $0.last?.contains("Masked very image modeling") } == true)
        // The block drawn again from the file: every block's range in place.
        let text = controller.textView.string as NSString
        for placed in model.placed {
            if let lines = ProseLines.lines(placed.block, EditorModel.options(.document)), let range = controller.range(of: placed.at) {
                #expect(text.substring(with: range) == ProseLines.string(lines))
            }
        }
    }

    /// Return at an item's end makes the next item; the markdown keeps the list.
    @Test @MainActor func returnInAList() async throws {
        let (model, controller, window) = try await Self.laidOut(.document)
        defer { window.close() }
        let list = try #require(model.placed.first { $0.block.src.hasPrefix("1. Pre-train") }).at
        let range = try #require(controller.range(of: list))
        let firstLineEnd = (controller.textView.string as NSString).range(of: "800 epochs.", range: range)
        controller.textView.setSelectedRange(NSRange(location: NSMaxRange(firstLineEnd), length: 0))
        for _ in 0..<40 where model.editing == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        Self.update(controller, model)
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        controller.textView.insertText("Evaluate", replacementRange: controller.textView.selectedRange())
        controller.flushEditor()
        #expect(model.text(.document).contains("1. Pre-train on ImageNet-1K for 800 epochs.\n2. Evaluate\n3. Fine-tune with layer-wise decay."))
    }

    /// A new block at the notes' end, turned into a subheading from the slash menu.
    @Test @MainActor func slashInTheNotes() async throws {
        let (model, controller, window) = try await Self.laidOut(.notes, size: CGSize(width: 340, height: 700))
        defer { window.close() }
        await model.openNew(.notes)
        controller.startEditing()
        let start = try #require(controller.editorRange)
        #expect(start.length == 0)
        #expect(controller.textView.selectedRange() == NSRange(location: start.location, length: 0))
        controller.textView.insertText("/sub", replacementRange: controller.textView.selectedRange())
        #expect(controller.editor.slash == "sub")
        #expect(controller.editor.slashView != nil)
        controller.applySlash(.convert(.subheading))
        #expect(controller.editor.slash == nil)
        controller.textView.insertText("Plan", replacementRange: controller.textView.selectedRange())
        controller.flushEditor()
        #expect(model.text(.notes).hasSuffix("[Results](#results)\n\n### Plan"))
    }

    /// A collapsed section draws its heading and the fold's note; its blocks are not drawn,
    /// and a jump into it lands on the heading.
    @Test @MainActor func collapsedSection() async throws {
        // Folds are remembered: in a store this test removes.
        let suite = UUID().uuidString
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let (model, controller, window) = try await Self.laidOut(.document, suite: suite)
        defer { window.close() }
        let heading = try #require(model.placed.first { $0.block.src == "## Discussion" }).at
        let inside = try #require(model.placed.first { $0.block.src == "### Limitations" }).at
        model.toggleFold(heading)
        Self.update(controller, model)
        #expect(model.isCollapsed(heading))
        #expect(controller.range(of: inside) == nil)
        let fold = try #require(controller.segments.firstIndex { if case .fold(heading, _) = $0.role { true } else { false } })
        #expect(controller.segments[fold - 1].at == heading)
        #expect(controller.drawnIndex(for: inside) == fold - 1)
        model.toggleFold(heading)
        Self.update(controller, model)
        #expect(controller.range(of: inside) != nil)
        #expect(!controller.segments.contains { if case .fold = $0.role { true } else { false } })
    }

    /// A block action goes on the window's undo manager, which undoes it in the model.
    @Test @MainActor func blockUndo() async throws {
        let (model, controller, window) = try await Self.laidOut(.document)
        defer { window.close() }
        let original = model.text(.document)
        let quote = try #require(model.placed.first { $0.block.src.hasPrefix("> A tokenizer") }).at
        controller.act { await model.delete(.document, first: quote, last: quote) }
        // The step is registered once the action's save settled, after the text changed.
        for _ in 0..<160 where model.text(.document) == original || window.undoManager?.canUndo != true {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!model.text(.document).contains("> A tokenizer"))
        let undo = try #require(window.undoManager)
        #expect(undo.canUndo)
        undo.undo()
        for _ in 0..<160 where model.text(.document) != original {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(model.text(.document) == original)
        #expect(undo.canRedo)
    }
}
