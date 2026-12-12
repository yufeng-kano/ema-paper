import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// Each screen's search field is a toolbar item of its own, however the place and pane
/// change. SwiftUI's `.searchable` gives them all one identifier, and its toolbar stopped the
/// signed app (`NSToolbar` already holds `com.apple.SwiftUI.search`) on opening a document
/// from the files list and on turning a PDF's Original to its Document pane. The test windows
/// did not stop on those, so this checks the field's shape, not the crash.
@MainActor @Suite(.serialized) struct ToolbarSearchTests {
    /// The search fields of `window`'s toolbar; none may be SwiftUI's shared item.
    static func searchItems(_ window: NSWindow) -> Int {
        let items = window.toolbar?.items ?? []
        #expect(!items.contains { $0.itemIdentifier.rawValue == "com.apple.SwiftUI.search" })
        return items.filter { $0.view.flatMap { SeamsFixTests.view(NSSearchField.self, in: $0) } != nil }.count
    }

    /// The window's pane switch of `count` panes: the back and forward pair is one too.
    static func panes(_ count: Int, in window: NSWindow) -> NSSegmentedControl? {
        window.toolbar?.items.lazy.compactMap { $0.view.flatMap { SeamsFixTests.view(NSSegmentedControl.self, in: $0) } }.first { $0.segmentCount == count }
    }

    /// A click on one of the pane switch's segments.
    static func pick(_ segment: Int, in window: NSWindow) throws {
        let control = try #require(Self.panes(3, in: window))
        control.selectedSegment = segment
        control.sendAction(control.action, to: control.target)
    }

    @Test func placesAndPanesTradeTheOneSearchField() async throws {
        let (app, library, _) = try await DocumentScreenTests.signedIn()
        let state = WindowState()
        let window = SeamsFixTests.host(MainWindow(library: library, state: state).defaultAppStorage(DocumentScreenTests.settings(pane: "document")), app: app)
        defer { window.close() }
        try await SeamsFixTests.wait { Self.searchItems(window) == 1 }
        #expect(Self.searchItems(window) == 1)

        // The files list to a document's Document pane, and back.
        state.go(.document(21))
        try await SeamsFixTests.wait { Self.searchItems(window) == 1 && window.toolbar?.items.contains { $0.label == String(localized: "document.pane") } == true }
        #expect(Self.searchItems(window) == 1)
        state.back()
        try await Task.sleep(for: .milliseconds(300))
        #expect(Self.searchItems(window) == 1)

        // One folder to another: each list is its own view.
        state.go(.folder(3))
        try await Task.sleep(for: .milliseconds(300))
        #expect(Self.searchItems(window) == 1)

        // A PDF's Original, with PDFKit's find, to its Document pane, and to the notes,
        // which have no field.
        state.go(.document(13))
        try await SeamsFixTests.wait { Self.panes(3, in: window) != nil }
        try Self.pick(2, in: window)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(Self.searchItems(window) == 1)
        try Self.pick(0, in: window)
        try await Task.sleep(for: .milliseconds(300))
        #expect(Self.searchItems(window) == 1)
        try Self.pick(1, in: window)
        try await Task.sleep(for: .milliseconds(300))
        #expect(Self.searchItems(window) == 0)
        try Self.pick(0, in: window)
        try await Task.sleep(for: .milliseconds(300))
        #expect(Self.searchItems(window) == 1)

        // The Trash has none.
        state.go(.trash)
        try await Task.sleep(for: .milliseconds(300))
        #expect(Self.searchItems(window) == 0)
    }
}
