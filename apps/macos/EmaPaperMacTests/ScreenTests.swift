import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// The Mac screens laid out in a window of the test host on fixture answers, light and dark
/// (docs/mac.md § Tests). Each must lay out and load without a network. With
/// `TEST_RUNNER_EMA_SNAPSHOT_DIR` set for `xcodebuild test`, each is written there as a PNG.
/// The view hierarchy cannot draw the sidebar and the toolbar's glass, which the window
/// server composes: with `TEST_RUNNER_EMA_SNAPSHOT_HOLD=<seconds>` each window stays in front
/// that long after its PNG, and `<name>.window` beside it holds its window number for
/// `screencapture -l`; the window then stays until that file is taken away, the capture's
/// sign that it is done. It is made key, taking the keyboard from the app in front, only
/// with `TEST_RUNNER_EMA_SNAPSHOT_ACTIVATE=1`.
@Suite(.serialized) struct ScreenTests {
    static let me = """
        {"user": {"id": 7, "email": "reader@example.invalid", "name": "Local Developer", "picture": null},
         "plan": "free", "credits_remaining": 3.5, "period_end": "2027-01-01T00:00:00Z", "chat_min_credits": 5,
         "pack_checkout_available": false, "auto_convert": true, "default_view": "markdown", "console": false,
         "limits": {"upload_max_bytes": 134217728, "accepted_media_types": ["application/pdf", "image/png", "image/jpeg", "text/markdown"],
                    "markdown_media_types": ["text/markdown"], "attachment_max_bytes": 20971520, "attachments_per_message": 8,
                    "attachment_extensions": [".png", ".jpg", ".pdf", ".txt"], "selection_max_chars": 20000, "trash_retention_days": 30}}
        """

    static let library = """
        {"folders": [{"id": 1, "parent_id": null, "name": "深度學習", "path": "深度學習", "created_at": "2026-12-10T16:00:00Z"},
                     {"id": 2, "parent_id": 1, "name": "Transformer", "path": "深度學習/Transformer"},
                     {"id": 3, "parent_id": null, "name": "雲端與分散式系統", "path": "雲端與分散式系統", "created_at": "2026-12-10T16:00:00Z"},
                     {"id": 4, "parent_id": null, "name": "課程講義", "path": "課程講義", "created_at": "2026-12-10T16:00:00Z"}],
         "documents": [
           {"id": 11, "folder_id": null, "name": "待讀清單.md", "path": "待讀清單.md", "kind": "markdown", "status": null,
            "media_type": "text/markdown", "page_count": null, "size_bytes": 174, "storage_bytes": 174, "created_at": "2026-12-10T16:00:00Z"},
           {"id": 12, "folder_id": null, "name": "期末報告構想.md", "path": "期末報告構想.md", "kind": "markdown", "status": null,
            "media_type": "text/markdown", "page_count": null, "size_bytes": 186, "storage_bytes": 186, "created_at": "2026-12-10T16:00:00Z"},
           {"id": 13, "folder_id": null, "name": "Attention Is All You Need.pdf", "path": "Attention Is All You Need.pdf", "kind": "pdf", "status": "succeeded",
            "media_type": "application/pdf", "page_count": 15, "size_bytes": 2215244, "storage_bytes": 2215244, "created_at": "2025-12-09T08:00:00Z"},
           {"id": 14, "folder_id": null, "name": "BERT.pdf", "path": "BERT.pdf", "kind": "pdf", "status": "running",
            "media_type": "application/pdf", "page_count": 16, "pages_done": 6, "size_bytes": 775166, "storage_bytes": 775166, "created_at": "2026-12-10T15:58:00Z"},
           {"id": 15, "folder_id": null, "name": "白板照片.png", "path": "白板照片.png", "kind": "image", "status": "failed",
            "media_type": "image/png", "page_count": 1, "size_bytes": 1048576, "storage_bytes": 1048576, "created_at": "2026-12-08T08:00:00Z"},
           {"id": 21, "folder_id": 3, "name": "雲端系統與雲服務架構.md", "path": "雲端與分散式系統/雲端系統與雲服務架構.md", "kind": "markdown", "status": null,
            "media_type": "text/markdown", "page_count": null, "size_bytes": 2150, "storage_bytes": 2150, "created_at": "2026-12-10T16:00:00Z"},
           {"id": 22, "folder_id": 3, "name": "MapReduce 論文整理.md", "path": "雲端與分散式系統/MapReduce 論文整理.md", "kind": "markdown", "status": null,
            "media_type": "text/markdown", "page_count": null, "size_bytes": 194, "storage_bytes": 194, "created_at": "2026-12-10T16:00:00Z"},
           {"id": 23, "folder_id": 3, "name": "Raft 共識演算法.md", "path": "雲端與分散式系統/Raft 共識演算法.md", "kind": "markdown", "status": null,
            "media_type": "text/markdown", "page_count": null, "size_bytes": 190, "storage_bytes": 190, "created_at": "2026-12-10T16:00:00Z"}]}
        """

    static let trash = """
        {"trash": [{"id": 31, "kind": "folder", "name": "過期資料", "path": "過期資料", "trashed_at": "2026-12-10T16:00:00Z"},
                   {"id": 32, "kind": "document", "name": "舊的草稿.md", "path": "舊的草稿.md", "trashed_at": "2026-12-10T16:00:00Z"}]}
        """

    /// The Trash as `GET /api/library` lists it: a folder with the count of the documents in
    /// it, a document with its size, which the data plane's Trash leaves out (docs/api.md
    /// § The library).
    static let controlTrash = """
        {"folders": [{"id": 31, "parent_id": null, "name": "過期資料", "trashed_at": "2026-12-10T16:00:00Z", "origin": [], "items": 12}],
         "documents": [{"id": 32, "folder_id": null, "name": "舊的草稿.md", "kind": "markdown", "storage_bytes": 2400000,
                        "trashed_at": "2026-12-10T16:00:00Z", "origin": []}]}
        """

    /// `GET /api/library` on the fixtures: the folders and documents of `library`, which
    /// carry the fields the control plane's rows have, and `controlTrash`.
    static let controlLibrary: String = {
        var body = try! JSONSerialization.jsonObject(with: Data(library.utf8)) as! [String: Any]
        body["trash"] = try! JSONSerialization.jsonObject(with: Data(controlTrash.utf8))
        return String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self)
    }()

    /// A signed-in account on the fixtures; `native` turns on Apple's and Google's sign-in.
    /// With `controlPlane` the library is read as the signed-in app reads it, from
    /// `GET /api/library`; else that route answers 404 and the data plane's routes are read.
    @MainActor static func app(native: Bool = false, controlPlane: Bool = false) -> AppModel {
        let (session, stub) = StubURLProtocol.session { request, _ in
            switch request.url!.path() {
            case "/api/me": return .json(me)
            case "/api/library" where controlPlane: return .json(controlLibrary)
            case "/v1/library": return .json(library)
            case "/v1/library/trash": return .json(trash)
            default: return .json(#"{"error": {"type": "invalid_request", "message": "No such thing"}}"#, status: 404)
            }
        }
        let config = AppConfig(
            apiURL: stub.apiURL, webURL: stub.webURL, redirectURI: stub.redirectURI,
            signInWithApple: native, googleClientID: native ? "000-test.apps.googleusercontent.com" : nil
        )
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

    /// Shows `view` in a titled window of its own, waits until `ready`, and writes the PNG of
    /// the whole window, its toolbar included.
    @MainActor static func show(_ name: String, _ view: some View, app: AppModel, size: CGSize = CGSize(width: 1180, height: 760), dark: Bool = false, until ready: () -> Bool) async throws {
        try await show(name, view, app: app, size: size, dark: dark) { _ in ready() }
    }

    /// As above, `ready` given the test's own window: other suites' windows, run alongside,
    /// can be on screen at the same size and showing the same place.
    @MainActor static func show(_ name: String, _ view: some View, app: AppModel, size: CGSize = CGSize(width: 1180, height: 760), dark: Bool = false, until ready: (NSWindow) -> Bool) async throws {
        let controller = NSHostingController(rootView: AnyView(view.environment(app)))
        controller.sceneBridgingOptions = [.toolbars, .title]
        // The first layout at the window's size: given the controller, a window first shrinks
        // to the controller's view, 1 pt wide, and a table laid out that narrow keeps columns
        // wider than the list it then shows in.
        controller.view.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // A Mac set to prefer tabs would join the test windows into one tabbed window.
        NSWindow.allowsAutomaticWindowTabbing = false
        window.tabbingMode = .disallowed
        window.contentViewController = controller
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.toolbarStyle = .unified
        window.setContentSize(size)
        window.center()
        let environment = ProcessInfo.processInfo.environment
        let hold = environment["EMA_SNAPSHOT_HOLD"].flatMap(Double.init) ?? 0
        if hold > 0, environment["EMA_SNAPSHOT_ACTIVATE"] == "1" {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
        defer { window.close() }
        for _ in 0..<100 where !ready(window) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(ready(window))
        // The tables and the toolbar draw a little after their data lands.
        try await Task.sleep(for: .milliseconds(900))
        guard let folder = environment["EMA_SNAPSHOT_DIR"], let frame = window.contentView?.superview else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let png = URL(filePath: folder).appending(path: "\(name).png")
        let bounds = frame.bounds
        guard let bitmap = frame.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        frame.cacheDisplay(in: bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: png)
        if hold > 0 {
            // The script captures the window by its number: on screen, opaque and drawn first.
            for _ in 0..<40 where !(window.isVisible && window.alphaValue == 1 && window.occlusionState.contains(.visible)) {
                try await Task.sleep(for: .milliseconds(50))
            }
            window.displayIfNeeded()
            let marker = URL(filePath: folder).appending(path: "\(name).window")
            try String(window.windowNumber).write(to: marker, atomically: true, encoding: .utf8)
            try await Task.sleep(for: .seconds(hold))
            // The capture of the composed window takes the marker away once it is written. Under
            // load it comes late, and it must still find this state, not the test's next one:
            // the window waits for it, at most 30 s when no capture runs.
            for _ in 0..<300 where FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    @Test @MainActor func files() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let library = try #require(app.library)
            await app.loadMe()
            try await Self.show("files\(dark ? "-dark" : "")", MainWindow(library: library), app: app, dark: dark) { library.library != nil && !library.trash.isEmpty }
            #expect(library.error == nil)
            #expect(library.folders(in: nil).map(\.name) == ["深度學習", "課程講義", "雲端與分散式系統"].sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        }
    }

    @Test @MainActor func folderAndTrash() async throws {
        // The Trash's Size column shows a folder's count and a document's size.
        let app = Self.app(controlPlane: true)
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.go(.folder(3))
        try await Self.show("folder", MainWindow(library: library, state: state), app: app) { library.library != nil }
        let trash = WindowState()
        trash.go(.trash)
        await library.loadTrash()
        #expect(library.trash.compactMap(\.items) == [12] && library.trash.compactMap(\.storageBytes) == [2_400_000])
        try await Self.show("trash", MainWindow(library: library, state: trash), app: app) { !library.trash.isEmpty }
        try await Self.show("trash-dark", MainWindow(library: library, state: trash), app: app, dark: true) { !library.trash.isEmpty }
        // The empty folder, a search that finds nothing, the foot's note, the parse sheet,
        // the empty Trash, and a selected row with its parse chip, light and dark. The window
        // is not key: the selection shows as it does unfocused.
        let failed = try #require(library.document(15))
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            for id in [14, 15] {
                let selected = WindowState()
                selected.pendingSelection = .document(id)
                try await Self.show("files-selected-\(id)\(suffix)", MainWindow(library: library, state: selected), app: app, dark: dark) { selected.pendingSelection == nil }
            }
            let empty = WindowState()
            empty.go(.folder(4))
            try await Self.show("folder-empty\(suffix)", MainWindow(library: library, state: empty), app: app, dark: dark) { library.library != nil }
            let search = WindowState()
            search.go(.folder(3))
            search.search = "量子"
            library.show("已將 2 個項目移到垃圾桶", undoable: true)
            try await Self.show("folder-search\(suffix)", MainWindow(library: library, state: search), app: app, dark: dark) { library.note != nil }
            // The table laid out anew once the list is measured leaves the note at its foot.
            #expect(library.note != nil)
            try await Self.show("parse-sheet\(suffix)", ParseSheetView(sheet: .retry(failed), library: library), app: app, size: CGSize(width: 460, height: 260), dark: dark) { true }
            let emptied = SeamsFixTests.app { request in
                request.url!.path() == "/v1/library/trash" ? .json(#"{"trash": []}"#) : nil
            }
            let emptiedLibrary = try #require(emptied.library)
            await emptied.loadMe()
            await emptiedLibrary.load()
            try await Self.show("trash-empty\(suffix)", MainWindow(library: emptiedLibrary, state: trash), app: emptied, dark: dark) { emptiedLibrary.library != nil }
        }
    }

    // MARK: The parse sheets

    /// A failed parse with fourteen pages missing: twelve tiles, then the rest as a count.
    static let failedParse = """
        {"id": 41, "folder_id": null, "name": "An Image Is Worth 16x16 Words.pdf", "path": "An Image Is Worth 16x16 Words.pdf", "kind": "pdf",
         "status": "failed", "media_type": "application/pdf", "page_count": 22, "size_bytes": 3145728, "created_at": "2026-12-10T16:00:00Z",
         "original": true, "failed_pages": 14, "model": "vision-1", "error": "14 pages failed"}
        """

    /// A parse that succeeded and whose re-convert failed with two pages missing: the row's own
    /// count is null, the re-convert's is 2.
    static let failedReconvert = """
        {"id": 42, "folder_id": null, "name": "Attention Is All You Need.pdf", "path": "Attention Is All You Need.pdf", "kind": "pdf",
         "status": "succeeded", "media_type": "application/pdf", "page_count": 15, "size_bytes": 2215244, "created_at": "2025-12-09T08:00:00Z",
         "original": true, "failed_pages": null, "model": "vision-1", "error": null,
         "reconvert": {"status": "failed", "model": "vision-2", "page_count": 15, "pages_done": 13, "error": "2 pages failed", "failed_pages": 2, "checking": false}}
        """

    /// `GET …/pages` with `missing` pages that did not succeed: the reasons a page gives, by
    /// turns, and past three the last two never reached.
    static func pages(missing: Int, model: String) -> String {
        let reasons = ["upstream call failed", "rate limited", "cut off", "blocked"]
        let pages = (1...missing).map { page in
            missing > 3 && page > missing - 2
                ? #"{"page": \#(page + 2), "status": "pending", "reason": null, "model": null}"#
                : #"{"page": \#(page + 2), "status": "failed", "reason": "\#(reasons[page % reasons.count])", "model": "\#(model)"}"#
        }
        return #"{"pages": [{"page": 1, "status": "succeeded", "reason": null, "model": "\#(model)"}, {"page": 2, "status": "succeeded", "reason": null, "model": "\#(model)"}, \#(pages.joined(separator: ", "))]}"#
    }

    /// A page of a paper as a PNG: a title, two columns of lines and a figure.
    @MainActor static let pagePicture: Data = {
        let image = NSImage(size: CGSize(width: 300, height: 400), flipped: true) { _ in
            NSColor.white.setFill()
            CGRect(x: 0, y: 0, width: 300, height: 400).fill()
            NSColor(white: 0.25, alpha: 1).setFill()
            CGRect(x: 60, y: 34, width: 180, height: 9).fill()
            NSColor(white: 0.7, alpha: 1).setFill()
            for column in [24.0, 156.0] {
                for line in 0..<30 where !(column == 156 && (8..<17).contains(line)) {
                    CGRect(x: column, y: 66 + Double(line) * 10, width: line % 7 == 6 ? 80 : 120, height: 4).fill()
                }
            }
            NSColor(white: 0.85, alpha: 1).setFill()
            CGRect(x: 156, y: 146, width: 120, height: 84).fill()
            return true
        }
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return bitmap.representation(using: .png, properties: [:])!
    }()

    /// The fixtures' account with the parse sheets' routes: `pages` for a document's pages, a
    /// picture for each page (counted in `pictures`, its page put in `asked`), the parse agent's
    /// catalog and settings, and the body of each retry, re-convert or conversion in `sent`,
    /// answered with `refusal` when given. The first picture of `slowPage` is answered after
    /// 1 s, `slowAnswered` set once it is.
    @MainActor static func parseApp(
        pages: String = #"{"pages": []}"#, fallback: String?, sent: Locked<[String]>, pictures: Locked<Int> = Locked(0), refusal: String? = nil,
        asked: Locked<[Int]> = Locked([]), slowPage: Int? = nil, slowAnswered: Locked<Bool> = Locked(false)
    ) -> AppModel {
        let picture = pagePicture
        let fallback = fallback.map { #""\#($0)""# } ?? "null"
        let (session, stub) = StubURLProtocol.session { request, body in
            let path = request.url!.path()
            switch path {
            case "/api/me": return .json(me)
            case "/v1/library": return .json(library)
            case "/v1/library/trash": return .json(trash)
            case "/api/agents/parse/models":
                return .json(#"{"data": [{"id": "vision-1", "name": "Vision 1"}, {"id": "vision-2", "name": "Vision 2"}, {"id": "vision-fallback", "name": "Vision Fallback"}]}"#)
            case "/api/agents":
                return .json(#"{"agents": [{"name": "parse", "settings": {"model": "vision-1", "fallback_model": \#(fallback)}}]}"#)
            case _ where path.hasSuffix("/pages"): return .json(pages)
            case _ where path.hasSuffix("/image"):
                pictures.withLock { $0 += 1 }
                // `…/pages/{n}/image`
                let page = Int(request.url!.deletingLastPathComponent().lastPathComponent) ?? 0
                let first = asked.withLock { asked in
                    defer { asked.append(page) }
                    return !asked.contains(page)
                }
                if page == slowPage, first {
                    Thread.sleep(forTimeInterval: 1)
                    slowAnswered.withLock { $0 = true }
                }
                return StubURLProtocol.Answer(headers: ["Content-Type": "image/png"], body: picture)
            case _ where request.httpMethod == "POST" && (path.hasSuffix("/retry") || path.hasSuffix("/reconvert") || path.hasSuffix("/convert")):
                sent.withLock { $0.append("\(path) \(String(decoding: body, as: UTF8.self))") }
                return refusal.map { .json($0, status: 409) } ?? .json("{}")
            default: return .json(#"{"error": {"type": "invalid_request", "message": "No such thing"}}"#, status: 404)
            }
        }
        return AppModel(
            config: stub, session: session,
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r")),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            caches: AccountCaches(
                cachesRoot: .temporaryDirectory.appending(path: UUID().uuidString),
                originalsRoot: .temporaryDirectory.appending(path: UUID().uuidString)
            )
        )
    }

    /// The view `window` hosts: its height grows by a line the sheet shows.
    @MainActor static func height(_ window: NSWindow) -> CGFloat {
        window.contentView?.fittingSize.height ?? 0
    }

    /// Presses the sheet's default button with Return until `sent` has a request: the button
    /// takes it only once what the sheet reads has come.
    @MainActor static func pressReturn(_ window: NSWindow, until sent: Locked<[String]>) async throws {
        let key = try AgentFixTests.returnKey(window)
        for _ in 0..<100 where sent.withLock({ $0 }).isEmpty {
            _ = window.performKeyEquivalent(with: key)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A failed parse's pages and a failed re-convert's, the model a re-convert runs on, light
    /// and dark (docs/mac.md § Screens, *Files*).
    @Test @MainActor func parseSheets() async throws {
        let parse = try APIClient.decoder.decode(Library.Document.self, from: Data(Self.failedParse.utf8))
        let reconvert = try APIClient.decoder.decode(Library.Document.self, from: Data(Self.failedReconvert.utf8))
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            let pictures = Locked(0)
            let app = Self.parseApp(pages: Self.pages(missing: 14, model: "vision-1"), fallback: "vision-fallback", sent: Locked([]), pictures: pictures)
            let library = try #require(app.library)
            try await Self.show("parse-sheet-pages\(suffix)", ParseSheetView(sheet: .retry(parse), library: library), app: app, size: CGSize(width: 460, height: 600), dark: dark) { pictures.withLock { $0 } >= 8 }
            let reconvertPictures = Locked(0)
            let reconvertApp = Self.parseApp(pages: Self.pages(missing: 2, model: "vision-2"), fallback: nil, sent: Locked([]), pictures: reconvertPictures)
            let reconvertLibrary = try #require(reconvertApp.library)
            try await Self.show("parse-sheet-reconvert-retry\(suffix)", ParseSheetView(sheet: .retry(reconvert), library: reconvertLibrary), app: reconvertApp, size: CGSize(width: 460, height: 500), dark: dark) { reconvertPictures.withLock { $0 } >= 2 }
            try await Self.show("parse-sheet-reconvert\(suffix)", ParseSheetView(sheet: .reconvert(reconvert), library: reconvertLibrary), app: reconvertApp, size: CGSize(width: 460, height: 300), dark: dark) { true }
        }
    }

    /// A retry sends its missing pages on the parse agent's fallback (web.md § Parse states,
    /// *the retry dialog*).
    @Test @MainActor func aRetrySendsItsPagesOnTheFallback() async throws {
        let sent = Locked<[String]>([])
        let app = Self.parseApp(pages: Self.pages(missing: 3, model: "vision-1"), fallback: "vision-fallback", sent: sent)
        let library = try #require(app.library)
        let parse = try APIClient.decoder.decode(Library.Document.self, from: Data(Self.failedParse.utf8))
        let view = ParseSheetView(sheet: .retry(parse), library: library)
        #expect(view.title == "files.retry.title")
        #expect(view.note == "files.retry.note")
        let window = SeamsFixTests.host(view, app: app)
        defer { window.close() }
        try await Self.pressReturn(window, until: sent)
        #expect(sent.withLock { $0 } == [#"/api/library/documents/41/retry {"model":"vision-fallback"}"#])
    }

    /// A failed re-convert's retry is counted by the re-convert's pages, not the parse's, and
    /// sends them on the model they failed on while the catalog lists it.
    @Test @MainActor func aFailedReconvertRetriesItsOwnPages() async throws {
        let sent = Locked<[String]>([])
        let app = Self.parseApp(pages: Self.pages(missing: 2, model: "vision-2"), fallback: nil, sent: sent)
        let library = try #require(app.library)
        let reconvert = try APIClient.decoder.decode(Library.Document.self, from: Data(Self.failedReconvert.utf8))
        let view = ParseSheetView(sheet: .retry(reconvert), library: library)
        #expect(view.title == "files.retry.title")
        #expect(view.note == "files.retry.note_reconvert")
        let window = SeamsFixTests.host(view, app: app)
        defer { window.close() }
        try await Self.pressReturn(window, until: sent)
        #expect(sent.withLock { $0 } == [#"/api/library/documents/42/retry {"model":"vision-2"}"#])
    }

    /// *Re-convert…* runs on the parse agent's own model unless the reader picks another.
    @Test @MainActor func aReconvertSendsTheParseAgentsModel() async throws {
        let sent = Locked<[String]>([])
        let app = Self.parseApp(fallback: "vision-fallback", sent: sent)
        let library = try #require(app.library)
        let parse = try APIClient.decoder.decode(Library.Document.self, from: Data(Self.failedReconvert.utf8))
        let window = SeamsFixTests.host(ParseSheetView(sheet: .reconvert(parse), library: library), app: app)
        defer { window.close() }
        try await Self.pressReturn(window, until: sent)
        #expect(sent.withLock { $0 } == [#"/api/library/documents/42/reconvert {"model":"vision-1"}"#])
    }

    /// A default the catalog does not list, here the parse agent's fallback, stays in the Model
    /// pop-up once another model is picked, and can be picked again.
    @Test @MainActor func anUnlistedDefaultCanBePickedAgain() async throws {
        let sent = Locked<[String]>([])
        let app = Self.parseApp(pages: Self.pages(missing: 3, model: "vision-1"), fallback: "vision-legacy", sent: sent)
        let library = try #require(app.library)
        let parse = try APIClient.decoder.decode(Library.Document.self, from: Data(Self.failedParse.utf8))
        let window = SeamsFixTests.host(ParseSheetView(sheet: .retry(parse), library: library), app: app)
        defer { window.close() }
        let content = try #require(window.contentView)
        // SwiftUI draws the pop-up and the buttons with no AppKit view of their own, only their
        // focus rings'; the pop-up's is the one above the buttons', there once the sheet has read
        // the catalog.
        func rings(_ view: NSView) -> [NSView] {
            (String(describing: type(of: view)) == "_FocusRingView" ? [view] : []) + view.subviews.flatMap(rings)
        }
        try await SeamsFixTests.wait { rings(content).count == 3 }
        let popUp = try #require(rings(content).min { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY })
        // Clicks the pop-up, and once its menu shows, reads its titles and the one checked, then
        // chooses `title`, if any, and closes it.
        func choose(_ title: String?) async throws -> (titles: [String], checked: String?) {
            let shown = Locked<(titles: [String], checked: String?)?>(nil)
            let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
                nonisolated(unsafe) let menu = note.object as? NSMenu
                MainActor.assumeIsolated {
                    // The pop-up's own menu, not one another suite opens alongside.
                    guard let menu, menu.items.contains(where: { $0.title == "Vision 1" }) else { return }
                    shown.withLock { $0 = (menu.items.map(\.title), menu.items.first { $0.state == .on }?.title) }
                    // After the menu's own tracking has begun.
                    RunLoop.main.perform(inModes: [.eventTracking, .default]) {
                        if let index = menu.items.firstIndex(where: { $0.title == title }) {
                            menu.performActionForItem(at: index)
                        }
                        menu.cancelTracking()
                    }
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            // Clicked again while the menu does not show: the sheet still grows as its tiles
            // come, moving the pop-up.
            for _ in 0..<10 where shown.withLock({ $0 }) == nil {
                let frame = popUp.convert(popUp.bounds, to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(try #require(NSEvent.mouseEvent(
                        with: type, location: NSPoint(x: frame.midX, y: frame.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                    )))
                }
                for _ in 0..<10 where shown.withLock({ $0 }) == nil {
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            return try #require(shown.withLock { $0 })
        }
        let first = try await choose("Vision 2")
        #expect(first.titles == ["vision-legacy", "Vision 1", "Vision 2", "Vision Fallback"])
        #expect(first.checked == "vision-legacy")
        // The pick lands a moment after the menu closes: the menu is read until it shows it.
        var picked = try await choose(nil)
        for _ in 0..<20 where picked.checked != "Vision 2" {
            picked = try await choose(nil)
        }
        #expect(picked.checked == "Vision 2")
        #expect(picked.titles == ["vision-legacy", "Vision 1", "Vision 2", "Vision Fallback"])
        _ = try await choose("vision-legacy")
        try await Self.pressReturn(window, until: sent)
        #expect(sent.withLock { $0 } == [#"/api/library/documents/41/retry {"model":"vision-legacy"}"#])
    }

    /// A tile scrolled out of the well before its picture came reads it again once it shows:
    /// the read it cancelled failed nothing, so the page is not drawn as broken.
    @Test @MainActor func aTileScrolledAwayReadsItsPictureAgain() async throws {
        let asked = Locked<[Int]>([])
        let slowAnswered = Locked(false)
        // Pages 3 to 16 missing: the tiles of pages 3 to 14, four to a row.
        let app = Self.parseApp(pages: Self.pages(missing: 14, model: "vision-1"), fallback: nil, sent: Locked([]), asked: asked, slowPage: 3, slowAnswered: slowAnswered)
        let library = try #require(app.library)
        let parse = try APIClient.decoder.decode(Library.Document.self, from: Data(Self.failedParse.utf8))
        let window = SeamsFixTests.host(ParseSheetView(sheet: .retry(parse), library: library), app: app)
        defer { window.close() }
        func reads(of page: Int) -> Int { asked.withLock { $0.count { $0 == page } } }
        // The well's scroll view, scrolled to its top or its foot.
        func scroll(toFoot: Bool) throws {
            let well = try #require(SeamsFixTests.view(NSScrollView.self, in: window.contentView))
            let document = try #require(well.documentView)
            let foot = max(0, document.frame.height - well.contentView.bounds.height)
            well.contentView.scroll(to: NSPoint(x: 0, y: toFoot == document.isFlipped ? foot : 0))
            well.reflectScrolledClipView(well.contentView)
        }
        try await SeamsFixTests.wait { reads(of: 3) == 1 && SeamsFixTests.view(NSScrollView.self, in: window.contentView) != nil }
        try scroll(toFoot: true)
        // The last row shows, and page 3's first read, which its tile gave up, has ended.
        try await SeamsFixTests.wait { reads(of: 14) == 1 && slowAnswered.withLock { $0 } }
        #expect(reads(of: 14) == 1)
        try scroll(toFoot: false)
        try await SeamsFixTests.wait { reads(of: 3) == 2 }
        #expect(reads(of: 3) == 2)
    }

    /// An older error of the library stays in the Files footer and never shows in a fresh
    /// sheet: the sheet is as tall as one opened with no error. A send clears it, as every
    /// library action does; the send's own failure shows in the sheet, a line taller, and not
    /// in the footer.
    @Test @MainActor func aSheetShowsOnlyItsOwnFailure() async throws {
        let kept = try APIClient.decoder.decode(Library.Document.self, from: Data("""
            {"id": 43, "folder_id": null, "name": "Scan.pdf", "path": "Scan.pdf", "kind": "file", "status": null,
             "media_type": "application/pdf", "page_count": null, "size_bytes": 524288, "created_at": "2026-12-10T16:00:00Z", "original": true}
            """.utf8))
        let sent = Locked<[String]>([])
        let refusal = #"{"error": {"type": "conflict", "message": "This file is converting already"}}"#
        let app = Self.parseApp(fallback: nil, sent: sent, refusal: refusal)
        let library = try #require(app.library)
        library.error = "A rename was refused"
        let window = SeamsFixTests.host(ParseSheetView(sheet: .convert(kept), library: library), app: app)
        defer { window.close() }
        let fresh = Self.parseApp(fallback: nil, sent: Locked([]))
        let freshWindow = SeamsFixTests.host(ParseSheetView(sheet: .convert(kept), library: try #require(fresh.library)), app: fresh)
        defer { freshWindow.close() }
        try await SettingsFixTests.until { Self.height(window) > 0 && Self.height(window) == Self.height(freshWindow) }
        #expect(Self.height(window) == Self.height(freshWindow))
        #expect(library.error == "A rename was refused")
        try await Self.pressReturn(window, until: sent)
        try await SettingsFixTests.until { Self.height(window) > Self.height(freshWindow) }
        #expect(sent.withLock { $0 } == ["/api/library/documents/43/convert {}"])
        #expect(Self.height(window) > Self.height(freshWindow))
        #expect(library.error == nil)
    }

    /// The count past the tiles agrees with its number in English: one page left reads
    /// "1 more page".
    @Test func theCountPastTheTilesIsSingularForOnePage() throws {
        let en = try #require(Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:)))
        let format = en.localizedString(forKey: "files.retry.more %lld", value: nil, table: nil)
        let english = Locale(identifier: "en")
        #expect(String(format: format, locale: english, 1) == "1 more page")
        #expect(String(format: format, locale: english, 2) == "2 more pages")
    }

    /// A folder with a long name, its window shrunk to the minimum size: the name truncates in
    /// the toolbar's path and no toolbar item moves into the overflow, the search field and
    /// the Agent toggle included (docs/mac.md § Windows and menus, *The Files toolbar*).
    @Test @MainActor func longFolderAtMinimumSize() async throws {
        let long = Self.library.replacing(#""name": "課程講義""#, with: #""name": "一個名稱很長很長的資料夾，長得放不進最小視窗的標題列""#)
        let app = SeamsFixTests.app(library: Locked(long))
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.go(.folder(4))
        let controller = NSHostingController(rootView: AnyView(MainWindow(library: library, state: state).environment(app)))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1400, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        NSWindow.allowsAutomaticWindowTabbing = false
        window.tabbingMode = .disallowed
        window.contentViewController = controller
        window.toolbarStyle = .unified
        window.setContentSize(CGSize(width: 1400, height: 760))
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(1500))
        let toolbar = try #require(window.toolbar)
        let wide = toolbar.visibleItems?.count ?? 0
        #expect(wide > 3)
        window.setContentSize(CGSize(width: 900, height: 600))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(1000))
        #expect(toolbar.visibleItems?.count == wide)
    }

    /// The Files table and the Trash's keep the columns their list's width keeps (web.md § Files,
    /// *A narrow list drops columns*) and fit the list, with no sideways scroll: in the default
    /// window with the Agent open and without, the Agent opening and closing on a list already
    /// shown, and in the minimum window, the Trash then widened again. Beside the Agent the Files
    /// list drops Kind, and Name shows the folder's names whole; without it Name takes the width
    /// the others leave. Either way the date column holds the widest date of this year and of an
    /// earlier one, in English and in Chinese, whatever the run's own language. The note at the
    /// list's foot stays as the Agent opens (docs/mac.md § Screens, *Files*).
    @Test @MainActor func columnsFitTheList() async throws {
        // Every month of this year and the last, the 30th, morning and evening.
        let year = Calendar.current.component(.year, from: .now)
        let dates = [year, year - 1].flatMap { year in
            (1...12).flatMap { month in
                [10, 22].map { Calendar.current.date(from: DateComponents(year: year, month: month, day: 30, hour: $0, minute: 48))! }
            }
        }
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let locales = [Locale(identifier: "en_US"), Locale(identifier: "zh_Hant_TW")]
        let widest = locales.flatMap { locale in
            dates.map { (FileRow.dateText($0, locale: locale) as NSString).size(withAttributes: [.font: font]).width }
        }.max()!
        let headers = { (keys: [String]) in keys.map { String(localized: String.LocalizationValue($0)) } }
        let files = headers(["files.name", "files.kind", "files.size", "files.date_added"])
        // A window opened on the Trash beside the Agent lays its table out narrower than one the
        // Trash replaces the Files list in: it has a window of its own.
        let windows: [(place: WindowState.Place, showsAgent: Bool)] = [(.folder(nil), false), (.folder(nil), true), (.trash, true)]
        for (place, showsAgent) in windows {
            let app = Self.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            await library.loadTrash()
            let state = WindowState()
            state.go(place)
            state.showsAgent = showsAgent
            let controller = NSHostingController(rootView: AnyView(MainWindow(library: library, state: state).environment(app)))
            controller.sceneBridgingOptions = [.toolbars, .title]
            controller.view.frame = CGRect(x: 0, y: 0, width: 1180, height: 760)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            NSWindow.allowsAutomaticWindowTabbing = false
            window.tabbingMode = .disallowed
            window.contentViewController = controller
            window.toolbarStyle = .unified
            window.setContentSize(CGSize(width: 1180, height: 760))
            window.orderFrontRegardless()
            defer { window.close() }
            // The table is the window's one table of several columns; the sidebar is one.
            let content = try #require(window.contentView)
            func list(of table: NSTableView) -> CGFloat {
                guard let scroll = table.enclosingScrollView else { return 0 }
                return scroll.frame.width - scroll.contentInsets.left - scroll.contentInsets.right
            }
            let names = (library.folders(in: nil).map(\.name) + library.documents(in: nil).map(\.name)).map {
                ($0 as NSString).size(withAttributes: [.font: font]).width
            }
            // The icon and the gap before a name.
            let widestName = names.max()! + 24
            // Waits until the table showing `rows` rows has laid out the columns titled `columns`,
            // a little after it shows, then checks them. Name passes its ideal of 200 pt in the
            // Files list without the Agent.
            func expectFits(_ place: String, rows: Int, columns: [String], namesTakeTheRest: Bool = false, namesWhole: Bool = false) async throws {
                try await SeamsFixTests.wait {
                    guard let table = Self.table(in: content) else { return false }
                    return table.numberOfRows == rows && table.tableColumns.map(\.headerCell.stringValue) == columns
                        && table.frame.width <= list(of: table) + 0.5 && table.tableColumns.last!.width >= widest
                        && (!namesTakeTheRest || table.tableColumns[0].width > 200) && (!namesWhole || table.tableColumns[0].width >= widestName)
                }
                let table = try #require(Self.table(in: content))
                #expect(table.numberOfRows == rows, "\(place)")
                #expect(table.tableColumns.map(\.headerCell.stringValue) == columns, "\(place)")
                #expect(table.frame.width <= list(of: table) + 0.5, "\(place): \(table.frame.width) in \(list(of: table))")
                #expect(table.tableColumns.last!.width >= widest, "\(place)")
                if namesTakeTheRest {
                    #expect(table.tableColumns[0].width > 200, "\(place)")
                }
                if namesWhole {
                    #expect(table.tableColumns[0].width >= widestName, "\(place): \(table.tableColumns[0].width) for \(widestName)")
                }
            }
            let rows = library.folders(in: nil).count + library.documents(in: nil).count
            switch (place, showsAgent) {
            case (.trash, _):
                // 564 pt: Size and Original Location gone.
                try await expectFits("trash beside the Agent", rows: library.trash.count, columns: headers(["files.name", "trash.date_trashed"]))
            case (_, true):
                // 564 pt: Kind gone.
                try await expectFits("files beside the Agent", rows: rows, columns: headers(["files.name", "files.size", "files.date_added"]), namesWhole: true)
            case (_, false):
                // 944 pt: every column.
                try await expectFits("files", rows: rows, columns: files, namesTakeTheRest: true)
                // Rows just moved to the Trash: the note and its Undo stay at the foot of the
                // table laid out anew.
                library.show("Moved 2 items to the Trash", undoable: true)
                let note = try #require(library.note)
                state.showsAgent = true
                try await expectFits("files as the Agent opens", rows: rows, columns: headers(["files.name", "files.size", "files.date_added"]), namesWhole: true)
                #expect(library.note?.id == note.id && library.note?.undoable == true)
                // The column closes once it has opened: closed while it opens, it stays open.
                var previous: CGFloat = 0
                try await SeamsFixTests.wait {
                    let now = Self.table(in: content).map(list(of:)) ?? 0
                    defer { previous = now }
                    return now == previous
                }
                state.showsAgent = false
                try await expectFits("files as the Agent closes", rows: rows, columns: files, namesTakeTheRest: true)
                // The minimum window: 664 pt, which keeps every column of the Files list and
                // drops the Trash's Size. The Trash's table is new, laid out at that size.
                window.setContentSize(CGSize(width: 900, height: 600))
                try await expectFits("files at the minimum size", rows: rows, columns: files)
                state.go(.trash)
                try await expectFits("trash at the minimum size", rows: library.trash.count, columns: headers(["files.name", "trash.original_location", "trash.date_trashed"]))
                // Widened past 700 pt, the Trash's Size comes back.
                window.setContentSize(CGSize(width: 1180, height: 760))
                try await expectFits("trash widened", rows: library.trash.count, columns: headers(["files.name", "trash.original_location", "files.size", "trash.date_trashed"]))
            }
        }
    }

    /// More than one row selected, in a folder and in the Trash: the toolbar's count reads
    /// *2 of 3 selected* (docs/mac.md § Windows and menus, *The Files toolbar*), light and dark,
    /// at the default size, at the minimum size where the selected number stands alone, and
    /// beside the Agent on a conversation, where the folder's ancestors give way. The rows are
    /// selected as a click selects them, through the table. A toolbar item's SwiftUI text is not
    /// in the accessibility tree the test host can read, so the count is checked by the title's
    /// width: at the default size the selection's count is wider than the item count it
    /// replaces. Whichever way the title gives way, its text starts where it does at the default
    /// size, the Trash's too, the same gap after Back and Forward.
    @Test @MainActor func selectionCounts() async throws {
        let app = Self.app(controlPlane: true)
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        await library.loadTrash()
        // The Agent's own stubs: a conversation in the column, credits to send.
        let agentApp = AgentScreenTests.app()
        let agentLibrary = try #require(agentApp.library)
        await agentApp.loadMe()
        await agentLibrary.load()
        await agentLibrary.loadTrash()
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            let cases: [(name: String, place: WindowState.Place, rows: Int, size: CGSize, showsAgent: Bool, measures: Bool)] = [
                ("files-selection", .folder(3), 3, CGSize(width: 1180, height: 760), false, true),
                ("files-selection-narrow", .folder(3), 3, CGSize(width: 900, height: 600), false, false),
                ("files-selection-agent", .folder(3), 3, CGSize(width: 1180, height: 760), true, false),
                ("trash-selection", .trash, 2, CGSize(width: 1180, height: 760), false, true),
                ("trash-selection-narrow", .trash, 2, CGSize(width: 900, height: 600), false, false),
                ("trash-selection-agent", .trash, 2, CGSize(width: 1180, height: 760), true, false),
            ]
            // Where each title's text starts, in the window, once the rows are selected.
            var starts: [String: CGFloat] = [:]
            for (name, place, rows, size, showsAgent, measures) in cases {
                let state = WindowState()
                state.go(place)
                state.showsAgent = showsAgent
                let store = showsAgent ? AgentStore.of(state) : nil
                // The title's width before the rows are selected, and after, and its ink before.
                var plain: CGFloat = 0
                var chosen: CGFloat = 0
                var plainInk: [Bool] = []
                // This case's own window: other suites show the same folder in parallel.
                try await Self.show("\(name)\(suffix)", MainWindow(library: showsAgent ? agentLibrary : library, state: state), app: showsAgent ? agentApp : app, size: size, dark: dark) { window in
                    if let store, store.library?.conversation?.id != 8 || store.library?.isLoading != false {
                        return false
                    }
                    guard let table = window.contentView.flatMap(Self.table(in:)), table.numberOfRows == rows else { return false }
                    // The toolbar's title: the last navigation item, after Back and Forward.
                    let title = window.toolbar?.items.last { $0.isNavigational && $0.view != nil }
                    let width = title?.view?.frame.width ?? 0
                    guard let view = title?.view, let ink = Self.ink(of: view) else { return false }
                    if table.selectedRowIndexes.count != 2 {
                        guard !measures || width > 0 else { return false }
                        plain = width
                        plainInk = ink.columns
                        table.selectRowIndexes([0, 1], byExtendingSelection: false)
                        return false
                    }
                    // The title drawn anew with the selection's count.
                    guard ink.columns != plainInk else { return false }
                    starts[name] = ink.start
                    chosen = width
                    return !measures || chosen > plain
                }
                if measures {
                    #expect(chosen > plain, "\(name): \(chosen) after \(plain)")
                }
            }
            let first = try #require(starts["files-selection"])
            for (name, start) in starts {
                #expect(abs(start - first) <= 1, "\(name)\(suffix): the title starts at \(start), at \(first) at the default size")
            }
            #expect(starts.count == cases.count)
        }
    }

    /// The columns `view` draws ink in, and the window's x of the first: where its text starts.
    @MainActor static func ink(of view: NSView) -> (columns: [Bool], start: CGFloat)? {
        guard view.bounds.width > 0, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let columns = (0..<bitmap.pixelsWide).map { x in
            (0..<bitmap.pixelsHigh).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 }
        }
        guard let first = columns.firstIndex(of: true) else { return nil }
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        return (columns, view.convert(NSPoint(x: CGFloat(first) / scale, y: 0), to: nil).x)
    }

    /// The window's one table of several columns, the Files list's or the Trash's: the
    /// sidebar's has one.
    static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView, table.numberOfColumns > 1 { return table }
        return view.subviews.lazy.compactMap(table(in:)).first
    }

    /// The sidebar on its own: inside the split view its glass is composed by the window
    /// server, which the PNG of the view hierarchy leaves out.
    @Test @MainActor func sidebar() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            await library.loadTrash()
            let state = WindowState()
            state.go(.folder(3))
            try await Self.show("sidebar\(dark ? "-dark" : "")", Sidebar(library: library, state: state).frame(width: 236), app: app, size: CGSize(width: 236, height: 560), dark: dark) { !library.trash.isEmpty }
        }
    }

    @Test @MainActor func signIn() async throws {
        let app = Self.app(native: true)
        try await Self.show("sign-in", SignInView().frame(minWidth: 900, minHeight: 600), app: app, size: CGSize(width: 900, height: 600)) { true }
        try await Self.show("sign-in-dark", SignInView().frame(minWidth: 900, minHeight: 600), app: app, size: CGSize(width: 900, height: 600), dark: true) { true }
    }
}
