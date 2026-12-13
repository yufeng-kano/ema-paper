import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// The window shell of docs/mac.md § Windows and menus: the recent documents, File › Open
/// Recent, the library's search palette and its field.
@Suite(.serialized) @MainActor struct ShellTests {
    /// Newest first, each once, at most eight, and forgotten at sign-out.
    @Test func theRecentDocumentsKeepTheLastEightOpened() async throws {
        let app = ScreenTests.app()
        await app.loadMe()
        app.noteOpened(13)
        app.noteOpened(11)
        app.noteOpened(13)
        #expect(app.recentDocuments == [13, 11])
        for id in 1...10 {
            app.noteOpened(id)
        }
        #expect(app.recentDocuments == Array((3...10).reversed()))
        await app.signOut()
        #expect(app.recentDocuments.isEmpty)
    }

    /// Folders first, then documents, by name.
    @Test func thePaletteFindsFoldersThenDocuments() async throws {
        let app = ScreenTests.app()
        let library = try #require(app.library)
        await library.load()
        let recent = try [#require(library.document(13))]
        #expect(SearchPalette.hits(for: "雲端", in: library, recent: recent).map(\.id) == ["f3", "d21"])
        #expect(SearchPalette.hits(for: "a", in: library, recent: recent).map(\.id) == ["f2", "d13", "d22", "d23"])
        #expect(SearchPalette.hits(for: "nothing like it", in: library, recent: recent).isEmpty)
    }

    /// File › Open Recent and the palette's empty state: the documents opened that the library
    /// still holds, the last opened first, as each is opened.
    @Test func openRecentListsTheDocumentsOpenedStillInTheLibrary() async throws {
        let app = ScreenTests.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        app.noteOpened(13)
        app.noteOpened(99)
        app.noteOpened(11)
        #expect(app.recentInLibrary.map(\.id) == [11, 13])
        app.noteOpened(13)
        #expect(app.recentInLibrary.map(\.id) == [13, 11])
        #expect(SearchPalette.hits(for: "  ", in: library, recent: app.recentInLibrary).map(\.id) == ["d13", "d11"])
    }

    /// Open Recent opens the document in the main window in front, its palette closed; with a
    /// document's own window in front or none, in a window of its own.
    @Test func openRecentOpensInTheMainWindowInFront() {
        let state = WindowState()
        state.showsSearch = true
        var opened: [Int] = []
        MacCommands.openRecent(13, in: state) { opened.append($0) }
        #expect(state.place == .document(13))
        #expect(!state.showsSearch)
        #expect(opened.isEmpty)
        MacCommands.openRecent(11, in: nil) { opened.append($0) }
        #expect(opened == [11])
    }

    /// Any move of the window closes the palette: a place, the place already open, Back and
    /// Forward.
    @Test func everyMoveClosesThePalette() {
        let state = WindowState()
        state.showsSearch = true
        state.go(.document(13))
        #expect(!state.showsSearch)
        state.showsSearch = true
        state.go(.document(13))
        #expect(!state.showsSearch)
        state.showsSearch = true
        state.back()
        #expect(!state.showsSearch)
        #expect(state.place == .folder(nil))
        state.showsSearch = true
        state.forward()
        #expect(!state.showsSearch)
        #expect(state.place == .document(13))
    }

    /// ⌘K's palette takes the caret; the down arrow and Return open the second row.
    @Test func thePaletteOpensWhatReturnPicks() async throws {
        let app = ScreenTests.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        let window = SeamsFixTests.host(MainWindow(library: library, state: state), app: app)
        defer { window.close() }
        state.showsSearch = true
        var field: NSSearchField?
        try await SeamsFixTests.wait {
            field = Self.searchFields(in: window.contentView).first { $0.placeholderString == String(localized: "search.prompt") }
            return field?.currentEditor() != nil
        }
        let palette = try #require(field)
        let editor = try #require(palette.currentEditor() as? NSTextView)
        palette.stringValue = "md"
        palette.sendAction(palette.action, to: palette.target)
        // The keys act on the rows drawn for the query, as typing gives them time to be.
        try await Task.sleep(for: .milliseconds(300))
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        try await Task.sleep(for: .milliseconds(100))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await SeamsFixTests.wait { state.place != .folder(nil) }
        guard case .document(let second) = SearchPalette.hits(for: "md", in: library, recent: [])[1] else {
            Issue.record("the second row is a document")
            return
        }
        #expect(state.place == .document(second.id))
        #expect(!state.showsSearch)
    }

    /// A field asked for the caret before it is in a window, as the palette's is on ⌘K, takes
    /// it when it lands there.
    @Test func aNewFieldTakesTheCaretOnceInAWindow() async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let field = ToolbarSearchField.Field()
        field.takeCaret()
        #expect(field.wantsCaret)
        window.contentView?.addSubview(field)
        try await SeamsFixTests.wait { field.currentEditor() != nil }
        #expect(field.currentEditor() != nil)
        #expect(!field.wantsCaret)
    }

    /// A field out of its window for a while, as a hidden toolbar's, drops a request: it does not
    /// take the caret from the reader's typing when it comes back.
    @Test func aFieldOutOfItsWindowDropsTheRequest() async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let field = ToolbarSearchField.Field()
        window.contentView?.addSubview(field)
        field.removeFromSuperview()
        field.takeCaret()
        #expect(!field.wantsCaret)
        window.contentView?.addSubview(field)
        try await Task.sleep(for: .milliseconds(200))
        #expect(field.currentEditor() == nil)
    }

    /// The split view follows `WindowState.columns`: the sidebar steps aside for a document
    /// and comes back on Back (docs/mac.md § Design, *Reading first*).
    @Test func theSidebarStepsAsideForADocument() async throws {
        let app = ScreenTests.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.go(.folder(3))
        let window = SeamsFixTests.host(MainWindow(library: library, state: state), app: app)
        defer { window.close() }
        let sidebarShown = {
            Self.splitViews(in: window.contentView).first.map { !$0.isSubviewCollapsed($0.arrangedSubviews[0]) }
        }
        try await SeamsFixTests.wait { sidebarShown() == true }
        #expect(sidebarShown() == true)
        state.go(.document(21))
        try await SeamsFixTests.wait { sidebarShown() == false }
        #expect(sidebarShown() == false)
        state.back()
        try await SeamsFixTests.wait { sidebarShown() == true }
        #expect(sidebarShown() == true)
    }

    /// The palette over the Files list, light and dark: the recent documents, and a query's
    /// folders and documents, each with the Files list's icon.
    @Test func paletteScreens() async throws {
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            let app = ScreenTests.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            for id in [15, 21, 11, 13] {
                app.noteOpened(id)
            }
            let recent = WindowState()
            recent.showsSearch = true
            try await ScreenTests.show("palette\(suffix)", MainWindow(library: library, state: recent), app: app, dark: dark) {
                library.library != nil
            }
            let query = WindowState()
            query.showsSearch = true
            try await ScreenTests.show("palette-query\(suffix)", MainWindow(library: library, state: query), app: app, dark: dark) {
                let prompt = String(localized: "search.prompt")
                // The window on screen: the last shot's is closed, not gone.
                let windows = NSApp.windows.filter(\.isVisible)
                guard let field = windows.flatMap({ Self.searchFields(in: $0.contentView) }).first(where: { $0.placeholderString == prompt }) else {
                    return false
                }
                if field.stringValue.isEmpty {
                    field.stringValue = "a"
                    field.sendAction(field.action, to: field.target)
                }
                return true
            }
        }
    }

    /// The Files search field follows the Agent's column on a live window at the minimum size,
    /// opened in a window that started without it and closed in one that started with it:
    /// 160 pt beside it, 200 pt without it, its toolbar item with it, and the Files toolbar
    /// keeps its own items either way (docs/mac.md § Windows and menus, *The Files toolbar*).
    @Test func theSearchFieldFollowsTheAgent() async throws {
        let app = ScreenTests.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let prompt = String(localized: "files.search")
        let own = ["files.new_document", "files.new_folder", "menu.upload", "agent.title"].map { String(localized: String.LocalizationValue($0)) }
        for startsOpen in [false, true] {
            let state = WindowState()
            state.go(.folder(3))
            state.showsAgent = startsOpen
            let controller = NSHostingController(rootView: AnyView(MainWindow(library: library, state: state).environment(app)))
            controller.sceneBridgingOptions = [.toolbars, .title]
            let size = CGSize(width: 900, height: 600)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            NSWindow.allowsAutomaticWindowTabbing = false
            window.tabbingMode = .disallowed
            window.contentViewController = controller
            window.toolbarStyle = .unified
            window.setContentSize(size)
            window.orderFrontRegardless()
            defer { window.close() }
            let item = { (window.toolbar?.items ?? []).compactMap(\.view).first { Self.searchFields(in: $0).contains { $0.placeholderString == prompt } } }
            let width = { item().flatMap { Self.searchFields(in: $0).first?.frame.width } }
            // The own items in the toolbar's overflow, by label; the field's as *search*.
            let overflowing = {
                let visible = window.toolbar?.visibleItems ?? []
                let field = visible.contains { $0.view.map { !Self.searchFields(in: $0).isEmpty } == true }
                return own.filter { label in !visible.contains { $0.label == label } } + (field ? [] : ["search"])
            }
            let ownShown = { overflowing().isEmpty }
            let before: CGFloat = startsOpen ? 160 : 200
            let after: CGFloat = startsOpen ? 200 : 160
            try await SeamsFixTests.wait { width() == before && ownShown() }
            #expect(width() == before)
            #expect(overflowing() == [])
            let itemBefore = item()?.frame.width ?? 0
            state.showsAgent = !startsOpen
            try await SeamsFixTests.wait { width() == after && ownShown() && item()?.frame.width == itemBefore + after - before }
            #expect(state.showsAgent == !startsOpen)
            #expect(width() == after)
            // The toolbar item narrows or widens with its field, the room going to the others.
            #expect(item()?.frame.width == itemBefore + after - before)
            #expect(overflowing() == [], "Agent \(startsOpen ? "closed" : "opened")")
        }
    }

    private static func searchFields(in view: NSView?) -> [NSSearchField] {
        guard let view else { return [] }
        return (view as? NSSearchField).map { [$0] } ?? view.subviews.flatMap { searchFields(in: $0) }
    }

    private static func splitViews(in view: NSView?) -> [NSSplitView] {
        guard let view else { return [] }
        return (view as? NSSplitView).map { [$0] } ?? view.subviews.flatMap { splitViews(in: $0) }
    }
}
