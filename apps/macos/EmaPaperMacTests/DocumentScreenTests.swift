import AppKit
import CoreText
import PDFKit
import SwiftUI
import Testing
@testable import EmaPaper

/// The document's screen laid out on fixture answers, light and dark (docs/mac.md § Tests):
/// the Document pane, the notes beside it, the Original of a PDF and of an image, a
/// document's own window, a parse still converting and a document gone. The PNG cannot draw
/// a PDF view, a player or the toolbar's glass, so those are checked by their models' state.
@Suite(.serialized) struct DocumentScreenTests {
    static let markdown = """
        # 雲端系統與雲服務架構

        ## 摘要

        雲端運算把運算、儲存與網路資源抽象成可隨需取用的服務。本文整理 IaaS、PaaS 與 SaaS 三種服務模型，並比較公有雲、私有雲與混合雲的部署方式，最後討論多租戶隔離與彈性擴展的設計取捨。

        ## 1. 簡介

        傳統資料中心需要事先採購硬體，容量規劃常常不是過剩就是不足。雲端服務以 **按用量計費** 與 *彈性擴展* 改變了這個模式：使用者只為實際用到的資源付費。

        > 雲端的核心不是虛擬化本身，而是把資源變成可以用 API 管理的服務。

        ## 2. 服務模型

        | 模型 | 使用者管理 | 供應商管理 | 例子 |
        |---|---|---|---|
        | IaaS | 作業系統、執行環境、應用程式 | 硬體、虛擬化 | Amazon EC2 |
        | PaaS | 應用程式與資料 | 作業系統以下全部 | Google App Engine |
        | SaaS | 設定 | 全部 | Gmail |
        """

    static let notes = """
        # 讀書筆記

        - 利用率公式 $\\rho = \\lambda/(c\\mu)$ 要記熟
        - IaaS 與 PaaS 的分界在作業系統
        - 期末報告可以用第 3 節的多租戶隔離當題目
        """

    static let paper = """
        <!-- page: 1 -->
        # Attention Is All You Need

        The dominant sequence transduction models are based on complex recurrent networks.

        <!-- page: 2 -->
        ## Model Architecture

        ![fig1](sightread://p2/100,100,400,900)
        Figure 1: The Transformer.
        """

    /// Three pages of real text, so PDFKit's find has something to read.
    static let pdf: Data = {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for page in 1...3 {
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Attention page \(page)", attributes: [.font: NSFont.systemFont(ofSize: 24)]))
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }()

    /// A whiteboard photo's stand-in: 640 × 400 pixels, its right half transparent.
    static let png: Data = {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 400, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(red: 0.2, green: 0.45, blue: 0.85, alpha: 1).setFill()
        CGRect(x: 0, y: 0, width: 320, height: 400).fill()
        NSColor(red: 0.95, green: 0.6, blue: 0.2, alpha: 1).setFill()
        CGRect(x: 360, y: 120, width: 200, height: 160).fill()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])!
    }()

    static func row(_ id: Int) -> String {
        switch id {
        case 21:
            #"{"id": 21, "folder_id": 3, "name": "雲端系統與雲服務架構.md", "path": "雲端與分散式系統/雲端系統與雲服務架構.md", "kind": "markdown", "status": null, "media_type": "text/markdown", "page_count": null, "size_bytes": 2150, "created_at": "2026-12-10T16:00:00Z", "original": false}"#
        case 13:
            #"{"id": 13, "folder_id": null, "name": "Attention Is All You Need.pdf", "path": "Attention Is All You Need.pdf", "kind": "pdf", "status": "succeeded", "media_type": "application/pdf", "page_count": 3, "size_bytes": 2215244, "created_at": "2026-12-09T08:00:00Z", "original": true}"#
        case 14:
            #"{"id": 14, "folder_id": null, "name": "BERT.pdf", "path": "BERT.pdf", "kind": "pdf", "status": "running", "media_type": "application/pdf", "page_count": 16, "pages_done": 6, "size_bytes": 775166, "created_at": "2026-12-10T15:58:00Z", "original": true}"#
        case 16:
            #"{"id": 16, "folder_id": null, "name": "GPT-4 Technical Report.pdf", "path": "GPT-4 Technical Report.pdf", "kind": "pdf", "status": "failed", "media_type": "application/pdf", "page_count": 100, "size_bytes": 5210000, "created_at": "2026-12-11T09:00:00Z", "original": false}"#
        default:
            #"{"id": 15, "folder_id": null, "name": "白板照片.png", "path": "白板照片.png", "kind": "image", "status": "failed", "media_type": "image/png", "page_count": 1, "size_bytes": 1048576, "created_at": "2026-12-08T08:00:00Z", "original": true}"#
        }
    }

    /// The app on stubs, and every path it asked for.
    @MainActor static func app() -> (AppModel, Locked<[String]>) {
        let asked = Locked<[String]>([])
        let (session, config) = StubURLProtocol.session { request, _ in
            let path = request.url!.path()
            asked.withLock { $0.append(path) }
            let text = { (body: String, etag: String) in
                StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": "\"\(etag)\""], body: Data(body.utf8))
            }
            switch path {
            case "/api/me": return .json(ScreenTests.me)
            case "/v1/library": return .json(ScreenTests.library)
            case "/v1/library/trash": return .json(ScreenTests.trash)
            case "/v1/library/documents/21", "/v1/library/documents/13", "/v1/library/documents/14", "/v1/library/documents/15", "/v1/library/documents/16":
                return .json(row(Int(path.split(separator: "/").last!)!))
            case "/v1/library/documents/21/doc.md": return text(markdown, "d21")
            case "/v1/library/documents/21/notes.md": return text(notes, "n21")
            case "/v1/library/documents/13/doc.md": return text(paper, "d13")
            case "/v1/library/documents/13/notes.md": return text("", "n13")
            case "/v1/library/documents/13/original":
                return StubURLProtocol.Answer(headers: ["Content-Type": "application/pdf", "Content-Length": String(pdf.count)], body: pdf)
            case "/v1/library/documents/15/original":
                return StubURLProtocol.Answer(headers: ["Content-Type": "image/png", "Content-Length": String(png.count)], body: png)
            default: return .json(#"{"error": {"type": "invalid_request", "message": "No such thing"}}"#, status: 404)
            }
        }
        let app = AppModel(
            config: config, session: session,
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r")),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            caches: AccountCaches(
                cachesRoot: .temporaryDirectory.appending(path: UUID().uuidString),
                originalsRoot: .temporaryDirectory.appending(path: UUID().uuidString)
            )
        )
        return (app, asked)
    }

    /// The settings the screen remembers, fresh for each test: the pane last shown and
    /// whether the notes stand beside.
    static func settings(pane: String, notesBeside: Bool = false) -> UserDefaults {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(pane, forKey: "document.pane")
        defaults.set(notesBeside, forKey: "editor.notes.beside")
        return defaults
    }

    @MainActor static func models(_ id: Int, app: AppModel, library: LibraryModel) throws -> DocumentModels {
        let document = try #require(library.document(id))
        return DocumentModels(
            document: DocumentModel(document: document, api: app.api, caches: app.caches, userID: library.userID),
            editor: EditorModel(documentID: id, api: app.api, caches: app.caches, userID: library.userID, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        )
    }

    @MainActor static func signedIn() async throws -> (AppModel, LibraryModel, Locked<[String]>) {
        // With *Prefer tabs: Always* set, windows of suites running at once join as tabs of
        // one window and take its size: each test's window stays its own.
        NSWindow.allowsAutomaticWindowTabbing = false
        let (app, asked) = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        await library.loadTrash()
        return (app, library, asked)
    }

    /// The main window on a document: the sidebar put away, the toolbar and the Document pane.
    @Test @MainActor func document() async throws {
        for dark in [false, true] {
            let (app, library, _) = try await Self.signedIn()
            let state = WindowState()
            state.go(.folder(3))
            state.go(.document(21))
            let window = MainWindow(library: library, state: state).defaultAppStorage(Self.settings(pane: "document"))
            try await Self.show("document\(dark ? "-dark" : "")", window, app: app, dark: dark) { library.library != nil }
            #expect(library.error == nil)
        }
    }

    /// The Document pane with the notes beside it at its leading edge. The text keeps its
    /// margins step beside them: in the 853 pt pane they leave, *Standard*'s least column,
    /// 574 pt, not the pane's whole width.
    @Test @MainActor func notesBeside() async throws {
        for dark in [false, true] {
            let (app, library, _) = try await Self.signedIn()
            let models = try Self.models(21, app: app, library: library)
            let state = WindowState()
            state.go(.document(21))
            let screen = DocumentScreen(documentID: 21, library: library, models: models)
                .environment(state)
                .defaultAppStorage(Self.settings(pane: "document", notesBeside: true))
            // Find over the text, typed once the window shows, as the toolbar's field sets it:
            // the counter and its steps join a toolbar already drawn, every group keeping its
            // glyphs.
            let find = Task { @MainActor in
                try await Self.wait { models.editor.isLoaded }
                try await Task.sleep(for: .milliseconds(300))
                models.editor.findQuery = "雲端"
            }
            try await ScreenTests.show("document-notes\(dark ? "-dark" : "")", screen, app: app, dark: dark) { window in
                // The container is the column, or 1 pt more where the inset rounds down.
                guard models.editor.hits.count >= 3, let width = Self.documentText(in: window)?.textContainer?.size.width else { return false }
                return abs(width - 574) <= 1
            }
            try await find.value
            #expect(models.editor.text(.notes) == Self.notes)
            #expect(models.editor.outline.map(\.plain) == ["雲端系統與雲服務架構", "摘要", "1. 簡介", "2. 服務模型"])
            // A markdown document has no original: no Original pane, no download.
            #expect(OriginalSource.of(models.document.document) == nil)
        }
    }

    /// The notes beside hold at 560 pt, however wide the grip left them: the width a drag
    /// writes as it goes, and one kept from before, are drawn at the column's bounds.
    @Test @MainActor func notesBesideHoldAtTheirBounds() async throws {
        #expect(NotesGrip.clamped(800, total: 1180) == 560)
        #expect(NotesGrip.clamped(180, total: 1180) == 240)
        #expect(NotesGrip.clamped(500, total: 760) == 400)
        #expect(NotesGrip.clamped(500, total: 500) == 240)
        let (app, library, _) = try await Self.signedIn()
        let models = try Self.models(21, app: app, library: library)
        let state = WindowState()
        state.go(.document(21))
        let settings = Self.settings(pane: "document", notesBeside: true)
        settings.set(800.0, forKey: "editor.notes.width")
        let window = Self.host(DocumentScreen(documentID: 21, library: library, models: models).environment(state).defaultAppStorage(settings), app: app, pane: "document", size: CGSize(width: 1180, height: 600))
        defer { window.close() }
        // The notes' editor is the one at the leading edge.
        try await Self.wait {
            models.editor.isLoaded && Self.editors(in: window).min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }?.frame.width == 560
        }
    }

    /// The document with the notes beside it and the Agent column open, in the default
    /// window: a pane too narrow for the step's least column gives the text all of it but
    /// 32 pt at each side.
    @Test @MainActor func notesAndAgentBeside() async throws {
        for dark in [false, true] {
            let app = AgentScreenTests.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            let state = WindowState()
            state.go(.folder(3))
            state.go(.document(21))
            state.showsAgent = true
            let store = AgentStore.of(state)
            let window = MainWindow(library: library, state: state).defaultAppStorage(Self.settings(pane: "document", notesBeside: true))
            try await ScreenTests.show("document-notes-agent\(dark ? "-dark" : "")", window, app: app, dark: dark) { window in
                guard store.document?.conversation?.id == 7, store.document?.isLoading == false, Self.editors(in: window).count == 2 else { return false }
                return Self.documentText(in: window)?.textContainerInset.width == 32
            }
        }
    }

    /// The document's text view in `window`: the trailing editor, the notes standing at its
    /// leading edge.
    @MainActor static func documentText(in window: NSWindow) -> NSTextView? {
        Self.editors(in: window).max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }?.documentView as? NSTextView
    }

    /// The editors' scroll views in `window`, the document's and the notes'.
    @MainActor static func editors(in window: NSWindow) -> [NSScrollView] {
        var views: [NSView] = window.contentView.map { [$0] } ?? []
        var editors: [NSScrollView] = []
        while let view = views.popLast() {
            if let text = view as? EditorTextView, let scroll = text.enclosingScrollView {
                editors.append(scroll)
            }
            views += view.subviews
        }
        return editors
    }

    /// An excerpt quoted or shown from the Document pane, and a notes conflict the document
    /// brings into sight, open the notes beside the document, which stays (docs/web.md
    /// § Excerpts): the window never swaps the paper for the Notes pane.
    @Test @MainActor func excerptsOpenTheNotesBeside() async throws {
        let (app, library, _) = try await Self.signedIn()
        let models = try Self.models(21, app: app, library: library)
        let state = WindowState()
        state.go(.document(21))
        let settings = Self.settings(pane: "document")
        let window = Self.host(DocumentScreen(documentID: 21, library: library, models: models).environment(state).defaultAppStorage(settings), app: app, pane: "document", size: CGSize(width: 1180, height: 600))
        defer { window.close() }
        try await Self.wait { models.editor.isLoaded && Self.editors(in: window).count == 1 }
        // The excerpt's own scroll into the notes, as a quote and a backlink marker ask it.
        let passage = try #require(models.editor.placed.first { $0.block.src.hasPrefix("雲端運算") })
        #expect(await models.editor.quoteInNotes(passage.block.src, at: passage.at) != nil)
        // Two editors: the Notes pane would show the notes' alone.
        try await Self.wait { Self.editors(in: window).count == 2 && settings.bool(forKey: "editor.notes.beside") && models.editor.scrollRequest == nil }
        // Closed again, the notes come back for a conflict the document draws none of.
        settings.set(false, forKey: "editor.notes.beside")
        try await Self.wait { Self.editors(in: window).count == 1 }
        models.editor.notes.conflict = ContentSaver.Conflict(mine: Self.notes, theirs: Self.notes + "\n- 另一份", theirRevision: "n22")
        try await Self.wait { Self.editors(in: window).count == 2 && settings.bool(forKey: "editor.notes.beside") }
        models.editor.notes.conflict = nil
    }

    /// The parts a screen's PNG leaves out or shows only on the way, each on its own: the
    /// title with *Not saved*, the outline's popover with the current section's row, the page
    /// indicator and the way back's pill on the pages' grey, and a failed download's state
    /// sheet.
    @Test @MainActor func parts() async throws {
        for dark in [false, true] {
            let (app, library, _) = try await Self.signedIn()
            let models = try Self.models(21, app: app, library: library)
            await models.editor.load()
            let outline = models.editor.outline
            #expect(outline.map(\.plain) == ["雲端系統與雲服務架構", "摘要", "1. 簡介", "2. 服務模型"])
            models.editor.topBlock = outline.last?.at
            let parts = HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 16) {
                    DocumentTitle(name: models.document.document.name, isNotSaved: true)
                    OutlineList(editor: models.editor, hooks: EditorHooks()) {}
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                }
                VStack(spacing: 10) {
                    PageIndicator(current: 3, total: 14, isEditing: .constant(false)) { _ in }
                    BackPill(label: String(localized: "editor.back")) {}
                }
                .frame(width: 220, height: 180)
                .background(Color(nsColor: .underPageBackgroundColor))
                // The title the Original pane gives a download that failed, not a file gone.
                FailureSheet(failure: .network, title: Text("originals.failure.title")) {}
                    .frame(width: 380, height: 320)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            try await Self.show("document-parts\(dark ? "-dark" : "")", parts, app: app, size: CGSize(width: 1020, height: 420), dark: dark) { true }
        }
    }

    /// The Original of a PDF: downloaded once and opened by PDFKit at 100% or fit width.
    @Test @MainActor func originalPDF() async throws {
        for dark in [false, true] {
            let (app, library, asked) = try await Self.signedIn()
            let models = try Self.models(13, app: app, library: library)
            let controller = OriginalController.of(models.document)
            let state = WindowState()
            state.go(.document(13))
            let screen = DocumentScreen(documentID: 13, library: library, models: models)
                .environment(state)
                .defaultAppStorage(Self.settings(pane: "original"))
            // A 612 pt page in a pane narrower than it opens at fit width; wider, at 100%.
            try await Self.show("original-pdf\(dark ? "-dark" : "")", screen, app: app, dark: dark) {
                controller.pdfReady && (controller.isFit || controller.zoomScale == 1)
            }
            #expect(asked.withLock { $0.filter { $0 == "/v1/library/documents/13/original" }.count } == 1)
            #expect(controller.pdf?.document?.pageCount == 3)
        }
    }

    /// The jump from a figure on page 2 lands outlined with its way back, and find reads the
    /// whole file, in a window that stays open while they run.
    @Test @MainActor func originalPDFJumpAndFind() async throws {
        let (app, library, _) = try await Self.signedIn()
        let models = try Self.models(13, app: app, library: library)
        let controller = OriginalController.of(models.document)
        let state = WindowState()
        state.go(.document(13))
        let window = Self.host(DocumentScreen(documentID: 13, library: library, models: models).environment(state), app: app, pane: "original")
        defer { window.close() }
        try await Self.wait { controller.pdfReady && controller.zoomScale != nil }
        // The pages fill the pane: AppKit alone fitted the view 1 pt high.
        let pdfView = try #require(SeamsFixTests.view(OriginalPDFView.self, in: window.contentView))
        try await Self.wait { pdfView.frame.height > 400 }
        // The thumbnails' scroller overlays them: no legacy lane narrows their 120 pt.
        let thumbnails = try #require(SeamsFixTests.view(PDFThumbnailView.self, in: window.contentView))
        let thumbnailScroll = try #require(SeamsFixTests.view(NSScrollView.self, in: thumbnails))
        #expect(thumbnailScroll.scrollerStyle == .overlay)
        try await Self.wait { thumbnails.frame.width == 120 && thumbnailScroll.contentSize.width == 120 }
        // A change of *Show scroll bars* gives every scroll view the system's style: the
        // overlay is set again after it. The handler is called, not the notification posted,
        // which would reach the scroll views of the suites running alongside; its
        // registration stays unchecked.
        let container = try #require(SeamsFixTests.view(PDFContainerView.self, in: window.contentView))
        thumbnailScroll.scrollerStyle = .legacy
        container.preferredScrollerStyleChanged()
        try await Self.wait { thumbnailScroll.scrollerStyle == .overlay && thumbnailScroll.contentSize.width == 120 }
        var wentBack = false
        controller.reveal(page: 2, box: [100, 100, 400, 900], back: OriginalController.Back(label: "Back") { wentBack = true })
        try await Self.wait { controller.pendingReveal == nil }
        #expect(controller.activeReveal != nil)
        let page = try #require(controller.pdf?.document?.page(at: 1))
        #expect(page.annotations.contains { $0.type == "Square" })
        controller.goBack()
        #expect(wentBack)
        #expect(controller.back == nil)
        // Find over the whole file, from the toolbar's field.
        controller.find.query = "attention"
        try await Self.wait { controller.find.state.hits.count == 3 }
        #expect(controller.find.state.counter == .position(1, 3) || controller.find.state.counter == .position(2, 3))
        controller.find.close()
    }

    /// The Original of a failed image parse: the image downloaded and decoded at its pixel
    /// size, fit to the pane at 100%, its transparent half on the checkerboard.
    @Test @MainActor func originalImage() async throws {
        for dark in [false, true] {
            let (app, library, _) = try await Self.signedIn()
            let models = try Self.models(15, app: app, library: library)
            let controller = OriginalController.of(models.document)
            let state = WindowState()
            state.go(.document(15))
            // The failed parse has no text: it opens on its original whatever was last shown.
            let screen = DocumentScreen(documentID: 15, library: library, models: models)
                .environment(state)
                .defaultAppStorage(Self.settings(pane: "document"))
            try await Self.show("original-image\(dark ? "-dark" : "")", screen, app: app, dark: dark) {
                controller.pixelSize == CGSize(width: 640, height: 400) && controller.isFit && controller.zoomScale == 1
            }
        }
    }

    /// The jump to a box of the image lands, and ⌘[ on the way back's pill is the window's:
    /// AppKit offers a key equivalent to the key window's views before the menu bar, so it
    /// goes back to the text before Go › Back walks the window's history
    /// (docs/ios-originals.md § The jump from the document).
    @Test @MainActor func imageJumpAndWayBackKey() async throws {
        let (app, library, _) = try await Self.signedIn()
        let models = try Self.models(15, app: app, library: library)
        let controller = OriginalController.of(models.document)
        let state = WindowState()
        state.go(.folder(3))
        state.go(.document(15))
        let window = Self.host(DocumentScreen(documentID: 15, library: library, models: models).environment(state), app: app, pane: "original")
        defer { window.close() }
        try await Self.wait { controller.zoomScale != nil }
        var wentBack = false
        controller.reveal(page: 1, box: [300, 562, 700, 875], back: OriginalController.Back(label: "Back") { wentBack = true })
        try await Self.wait { controller.pendingReveal == nil && controller.back != nil }
        // The pill draws a moment after the reveal lands.
        try await Task.sleep(for: .milliseconds(300))
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33
        ))
        #expect(window.performKeyEquivalent(with: key))
        #expect(wentBack)
        #expect(controller.back == nil)
        #expect(state.place == .document(15))
    }

    /// *Open in New Window*: the same screen with a window state of its own.
    @Test @MainActor func documentWindow() async throws {
        let (app, library, _) = try await Self.signedIn()
        let models = try Self.models(21, app: app, library: library)
        let window = DocumentWindow(documentID: 21, library: library, models: models)
            .defaultAppStorage(Self.settings(pane: "notes"))
        // Not "document-window": the main window's "document" shot writes its composed window
        // under that name.
        try await Self.show("document-own", window, app: app, size: CGSize(width: 980, height: 700)) { models.editor.isLoaded }
        #expect(library.error == nil)
    }

    /// A parse still running shows its progress, and its original is never asked for; a
    /// document no longer in the library shows its empty state, under the name last known,
    /// with the way to Recently Deleted in the main window and Close in its own.
    @Test @MainActor func convertingAndGone() async throws {
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            let (app, library, asked) = try await Self.signedIn()
            let models = try Self.models(14, app: app, library: library)
            let state = WindowState()
            state.go(.document(14))
            let converting = DocumentScreen(documentID: 14, library: library, models: models)
                .environment(state)
                .defaultAppStorage(Self.settings(pane: "original"))
            try await Self.show("document-converting\(suffix)", converting, app: app, dark: dark) { models.document.document.status == "running" }
            #expect(!asked.withLock { $0.contains("/v1/library/documents/14/original") })
            // The models of a document open before it left: their row holds its name.
            let gone = DocumentScreen(documentID: 999, library: library, models: try Self.models(21, app: app, library: library))
                .environment(state)
                .defaultAppStorage(Self.settings(pane: "document"))
            try await Self.show("document-gone\(suffix)", gone, app: app, size: CGSize(width: 900, height: 600), dark: dark) { true }
            #expect(library.document(999) == nil)
        }
        let (app, library, _) = try await Self.signedIn()
        let goneWindow = DocumentWindow(documentID: 999, library: library)
            .defaultAppStorage(Self.settings(pane: "document"))
        try await Self.show("document-gone-own", goneWindow, app: app, size: CGSize(width: 900, height: 600)) { true }
    }

    /// A failed parse whose original was not kept has no pane: its empty state says the
    /// original was not kept, and points to no Original. The library's poll never listed it
    /// here, so the screen is the open document's own, on the row it read.
    @Test @MainActor func failedWithoutOriginal() async throws {
        for dark in [false, true] {
            let (app, library, asked) = try await Self.signedIn()
            let document: Library.Document = try await app.api.get("/v1/library/documents/16")
            let model = DocumentModel(document: document, api: app.api, caches: app.caches, userID: library.userID)
            let editor = EditorModel(documentID: 16, api: app.api, caches: app.caches, userID: library.userID, defaults: UserDefaults(suiteName: UUID().uuidString)!)
            let state = WindowState()
            state.go(.document(16))
            // The toolbar draws the name: the window's own title goes, as `DocumentView` has it.
            let screen = OpenDocumentView(model: model, editor: editor, library: library, state: state)
                .toolbar(removing: .title)
                .environment(state)
                .defaultAppStorage(Self.settings(pane: "original"))
            // Read once above and once as the screen opens.
            try await Self.show("document-failed\(dark ? "-dark" : "")", screen, app: app, size: CGSize(width: 900, height: 600), dark: dark) {
                asked.withLock { $0.filter { $0 == "/v1/library/documents/16" }.count } >= 2
            }
            #expect(model.error == nil)
            #expect(!asked.withLock { $0.contains("/v1/library/documents/16/original") })
        }
    }

    /// A document gone keeps the Agent toggle, in the main window and in its own: the column
    /// may hold the Undo of the trash that took it, and the toggle shows and hides it.
    @Test @MainActor func goneKeepsTheAgentToggle() async throws {
        let (app, library, _) = try await Self.signedIn()
        let agent = String(localized: "agent.title")
        let state = WindowState()
        state.go(.document(999))
        state.showsAgent = true
        let main = Self.host(DocumentScreen(documentID: 999, library: library, models: try Self.models(21, app: app, library: library)).environment(state), app: app, pane: "document")
        defer { main.close() }
        // The toggle is SwiftUI's own drawing in the item, clicked at its centre once laid out.
        func toggleView() -> NSView? {
            main.toolbar?.items.first { $0.label == agent }?.view.flatMap { $0.window == nil || $0.bounds.isEmpty ? nil : $0 }
        }
        try await Self.wait { toggleView() != nil }
        let item = try #require(toggleView())
        let centre = item.convert(CGPoint(x: item.bounds.midX, y: item.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try #require(NSEvent.mouseEvent(
                with: type, location: centre, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: main.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ))
            main.sendEvent(click)
        }
        try await Self.wait { !state.showsAgent }
        let own = Self.host(DocumentWindow(documentID: 999, library: library), app: app, pane: "document")
        defer { own.close() }
        try await Self.wait { own.toolbar?.items.contains { $0.label == agent } == true }
    }

    /// The menu bar's document items (docs/mac.md § Windows and menus): File's Export
    /// Original…, Edit's Find, Find Next and Find Previous, View's panes, Show Outline, Show
    /// Notes Beside and the zoom, each shortcut in one place only.
    @Test @MainActor func menuBar() throws {
        let menus = try #require(NSApp.mainMenu).items.compactMap(\.submenu)
        func items(_ menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) }
        }
        func homes(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> [String] {
            menus.flatMap { menu in
                items(menu).filter { $0.keyEquivalent == key && $0.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == modifiers }.map(\.title)
            }
        }
        let shortcuts: [(String, NSEvent.ModifierFlags, String)] = [
            ("1", .command, "document.pane.document"), ("2", .command, "document.pane.notes"), ("3", .command, "document.pane.original"),
            ("o", [.control, .command], "menu.show_outline"), ("n", [.control, .command], "editor.notes.beside"),
            ("+", .command, "originals.zoom.in"), ("-", .command, "originals.zoom.out"), ("0", .command, "originals.zoom.actual_size"),
            ("f", .command, "menu.find"), ("g", .command, "menu.find_next"), ("g", [.shift, .command], "menu.find_previous"),
        ]
        for (key, modifiers, title) in shortcuts {
            // The app's catalog names the item, translated or not yet.
            #expect(homes(key, modifiers) == [String(localized: String.LocalizationValue(title))], "\(key) \(modifiers)")
        }
        // Go › Back keeps ⌘[: the way back's pill takes it in the window first.
        #expect(homes("[", .command).count == 1)
        let export = try #require(menus.flatMap(items).first { $0.title == String(localized: "menu.export_original") })
        // No document shows: the document's items wait for one.
        #expect(!export.isEnabled)
    }

    /// A window that stays open while a test drives it, its toolbar the view's; the caller
    /// closes it.
    @MainActor static func host(_ view: some View, app: AppModel, pane: String, size: CGSize = CGSize(width: 900, height: 600)) -> NSWindow {
        let root = view.environment(app).defaultAppStorage(settings(pane: pane))
        let controller = NSHostingController(rootView: root)
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.setContentSize(size)
        window.orderFrontRegardless()
        return window
    }

    /// Waits up to five seconds for a condition, then expects it.
    @MainActor static func wait(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(condition(), sourceLocation: sourceLocation)
    }

    @MainActor static func show(_ name: String, _ view: some View, app: AppModel, size: CGSize = CGSize(width: 1180, height: 760), dark: Bool = false, until ready: () -> Bool) async throws {
        try await ScreenTests.show(name, view, app: app, size: size, dark: dark, until: ready)
    }
}
