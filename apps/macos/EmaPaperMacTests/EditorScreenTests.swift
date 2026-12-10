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

        我們發現線上 tokenizer 能讓遮罩影像建模學到更有語意的特徵，並在 ImageNet-1K 的線性評估上提升 1.3 個百分點。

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

    @MainActor static func app() -> AppModel {
        let figure = figurePNG
        let (session, config) = StubURLProtocol.session { request, _ in
            switch request.url!.path() {
            case "/api/me": return .json(ScreenTests.me)
            case "/api/skills":
                return .json(#"{"skills": [{"name": "summarize", "description": "Summarize the selection", "user_invocable": true}]}"#)
            case "/v1/library/documents/34/doc.md":
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": #""d1""#], body: Data(markdown.utf8))
            case "/v1/library/documents/34/notes.md":
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": #""n1""#], body: Data(notes.utf8))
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

    @MainActor static func model(_ app: AppModel) -> EditorModel {
        EditorModel(documentID: 34, api: app.api, caches: app.caches, userID: 7, defaults: UserDefaults(suiteName: UUID().uuidString)!)
    }

    /// A model loaded and its text laid out in a window's scroll view, as the editor view
    /// hosts it, at the reading window's size.
    @MainActor static func laidOut(_ file: UndoFile, size: CGSize = CGSize(width: 1180, height: 760)) async throws -> (EditorModel, EditorController, NSWindow) {
        let app = app()
        let model = model(app)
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
            try await Self.show("editor-document\(dark ? "-dark" : "")", view, app: app, dark: dark) { model.isLoaded }
            #expect(model.loadFailure == nil)
            #expect(model.placed.count > 10)
        }
    }

    /// The notes as a pane of their own, at the reading sizes, and beside the document, in
    /// the column's.
    @Test @MainActor func notes() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let model = Self.model(app)
            try await Self.show("editor-notes\(dark ? "-dark" : "")", EditorView(model: model, file: .notes), app: app, size: CGSize(width: 900, height: 600), dark: dark) { model.isLoaded }
            #expect(model.notesPlaced.count == 5)
        }
        let app = Self.app()
        let model = Self.model(app)
        let beside = HStack(spacing: 0) {
            EditorView(model: model, file: .document)
            Divider()
            EditorView(model: model, file: .notes).frame(width: 340)
        }
        try await Self.show("editor-beside", beside, app: app, size: CGSize(width: 1280, height: 800)) { model.isLoaded }
        #expect(!model.markers.isEmpty)
    }

    /// The document at the widest margins step and in Chinese, in a wide window.
    @Test @MainActor func wideAndFound() async throws {
        let app = Self.app()
        let model = Self.model(app)
        let defaults = UserDefaults.standard
        let stored = defaults.object(forKey: ReaderMargins.storageKey)
        defaults.set(ReaderMargins.wide.rawValue, forKey: ReaderMargins.storageKey)
        defer { defaults.set(stored, forKey: ReaderMargins.storageKey) }
        model.findQuery = "masked"
        try await Self.show("editor-wide-find", EditorView(model: model, file: .document), app: app, size: CGSize(width: 1440, height: 900)) { model.isLoaded && !model.hits.isEmpty }
    }

    @MainActor static func show(_ name: String, _ view: some View, app: AppModel, size: CGSize = CGSize(width: 1180, height: 760), dark: Bool = false, until ready: () -> Bool) async throws {
        try await ScreenTests.show(name, view, app: app, size: size, dark: dark, until: ready)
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

    /// The column's measure follows the margins step and the pane: 70 % of the pane inside
    /// its 40 pt padding at *Standard*, the whole width at 900 pt or less.
    @Test func measure() {
        let standard = ReaderMeasure(margins: .standard)
        #expect(standard.column(pane: 1180) == ((1180 - 80) * 0.7).rounded())
        #expect(standard.inset(pane: 1180) == ((1180 - standard.column(pane: 1180)) / 2).rounded(.down))
        let narrowPane: CGFloat = 736
        let wholePane: CGFloat = 1116
        let notesColumn: CGFloat = 300
        #expect(standard.column(pane: 800) == narrowPane)
        #expect(ReaderMeasure(margins: ReaderMargins.none).column(pane: 1180) == wholePane)
        #expect(ReaderMeasure(margins: .standard, isColumn: true).column(pane: 340) == notesColumn)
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
        #expect(markers().count == 1)
        #expect(markers().allSatisfy { block.minY <= $0.midY && $0.midY <= block.maxY })
    }
}
