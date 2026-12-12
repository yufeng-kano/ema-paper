import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// The Mac screens laid out in a window of the test host on fixture answers, light and dark
/// (docs/mac.md § Tests). Each must lay out and load without a network. With
/// `TEST_RUNNER_EMA_SNAPSHOT_DIR` set for `xcodebuild test`, each is written there as a PNG;
/// the selections beside the Agent are laid out only then (`selectionCounts`).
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

    /// A signed-in account on the fixtures; `native` turns on Apple's and Google's sign-in.
    @MainActor static func app(native: Bool = false) -> AppModel {
        let (session, stub) = StubURLProtocol.session { request, _ in
            switch request.url!.path() {
            case "/api/me": return .json(me)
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
        for _ in 0..<100 where !ready() {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(ready())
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
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.go(.folder(3))
        try await Self.show("folder", MainWindow(library: library, state: state), app: app) { library.library != nil }
        let trash = WindowState()
        trash.go(.trash)
        await library.loadTrash()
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

    /// The Files table in the default window: with the Agent open its four columns fit the
    /// list, with no sideways scroll; without it Name takes the width the others leave. The
    /// Trash's fits the list of the minimum window and the one beside the Agent. Either way the
    /// date column holds the widest date of this year and of an earlier one, in English and in
    /// Chinese, whatever the run's own language (docs/mac.md § Screens, *Files*).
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
            // Waits until the table showing `rows` rows has laid its columns out, a little after
            // it shows, then checks them. Name passes its ideal of 200 pt in the Files list
            // without the Agent.
            func expectFits(_ place: String, rows: Int, namesTakeTheRest: Bool) async throws {
                try await SeamsFixTests.wait {
                    guard let table = Self.table(in: content), table.numberOfRows == rows else { return false }
                    return table.frame.width <= list(of: table) + 0.5 && table.tableColumns[3].width >= widest
                        && (!namesTakeTheRest || table.tableColumns[0].width > 200)
                }
                let table = try #require(Self.table(in: content))
                #expect(table.numberOfRows == rows, "\(place)")
                #expect(table.frame.width <= list(of: table) + 0.5, "\(place)")
                #expect(table.tableColumns[3].width >= widest, "\(place)")
                if namesTakeTheRest {
                    #expect(table.tableColumns[0].width > 200, "\(place)")
                }
            }
            let files = library.folders(in: nil).count + library.documents(in: nil).count
            try await expectFits("\(place)\(showsAgent ? " beside the Agent" : "")", rows: place == .trash ? library.trash.count : files, namesTakeTheRest: place != .trash && !showsAgent)
            // Without the Agent the window shrinks to the minimum and shows the Trash, whose
            // table is new, laid out at that size.
            if !showsAgent {
                window.setContentSize(CGSize(width: 900, height: 600))
                state.go(.trash)
                try await expectFits("trash at the minimum size", rows: library.trash.count, namesTakeTheRest: false)
            }
        }
    }

    /// More than one row selected, in a folder and in the Trash: the toolbar's count reads
    /// *2 of 3 selected* (docs/mac.md § Windows and menus, *The Files toolbar*), light and dark,
    /// at the default size, at the minimum size where the selected number stands alone, and,
    /// when the screens are captured, beside the Agent on a conversation, where the folder's
    /// ancestors give way. The rows are selected as a click selects them, through the table.
    /// A toolbar item's SwiftUI text is not in the accessibility tree the test host can read,
    /// so the count is checked by the title's width: at the default size the selection's count
    /// is wider than the item count it replaces.
    @Test @MainActor func selectionCounts() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        await library.loadTrash()
        // Beside the Agent only for the captures: a test of another suite, run alongside,
        // takes the composer of any window on screen for its own.
        let capturing = ProcessInfo.processInfo.environment["EMA_SNAPSHOT_DIR"] != nil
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
            for (name, place, rows, size, showsAgent, measures) in cases where !showsAgent || capturing {
                let state = WindowState()
                state.go(place)
                state.showsAgent = showsAgent
                let store = showsAgent ? AgentStore.of(state) : nil
                // The title's width before the rows are selected, and after.
                var plain: CGFloat = 0
                var chosen: CGFloat = 0
                // This case's own window: other suites show the same folder in parallel. `show`
                // opens it and asks `ready` without suspending in between, so it is the one
                // window the first ask finds that was not there before.
                let before = Set(NSApp.windows.map(ObjectIdentifier.init))
                var window: NSWindow?
                try await Self.show("\(name)\(suffix)", MainWindow(library: showsAgent ? agentLibrary : library, state: state), app: showsAgent ? agentApp : app, size: size, dark: dark) {
                    if window == nil {
                        window = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
                    }
                    if let store, store.library?.conversation?.id != 8 || store.library?.isLoading != false {
                        return false
                    }
                    guard let table = window?.contentView.flatMap(Self.table(in:)), table.numberOfRows == rows else { return false }
                    // The toolbar's title: the last navigation item, after Back and Forward.
                    let title = window?.toolbar?.items.last { $0.isNavigational && $0.view != nil }
                    let width = title?.view?.frame.width ?? 0
                    if table.selectedRowIndexes.count != 2 {
                        guard !measures || width > 0 else { return false }
                        plain = width
                        table.selectRowIndexes([0, 1], byExtendingSelection: false)
                        return false
                    }
                    chosen = width
                    return !measures || chosen > plain
                }
                if measures {
                    #expect(chosen > plain, "\(name): \(chosen) after \(plain)")
                }
            }
        }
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
