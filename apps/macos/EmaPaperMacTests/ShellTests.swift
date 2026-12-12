import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// The window shell of docs/mac.md § Windows and menus: the recent documents and the
/// library's search palette.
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

    /// Folders first, then documents, by name; the recent documents still in the library
    /// while the query is empty.
    @Test func thePaletteFindsFoldersThenDocuments() async throws {
        let app = ScreenTests.app()
        let library = try #require(app.library)
        await library.load()
        #expect(SearchPalette.hits(for: "雲端", in: library, recent: []).map(\.id) == ["f3", "d21"])
        #expect(SearchPalette.hits(for: "  ", in: library, recent: [13, 99, 11]).map(\.id) == ["d13", "d11"])
        #expect(SearchPalette.hits(for: "nothing like it", in: library, recent: [13]).isEmpty)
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

    /// The documents opened are File › Open Recent and the search palette's empty state, the
    /// ones still in the library, the last opened first.
    @Test func thePaletteListsTheDocumentsOpened() async throws {
        let app = ScreenTests.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        app.noteOpened(13)
        app.noteOpened(99)
        app.noteOpened(11)
        let ids = SearchPalette.hits(for: "", in: library, recent: app.recentDocuments).compactMap { hit in
            if case .document(let document) = hit { document.id } else { nil }
        }
        #expect(ids == [11, 13])
    }

    private static func searchFields(in view: NSView?) -> [NSSearchField] {
        guard let view else { return [] }
        return (view as? NSSearchField).map { [$0] } ?? view.subviews.flatMap { searchFields(in: $0) }
    }
}
