import Testing
@testable import EmaPaper

/// A window's place: a drag held over a folder opens it (docs/mac.md § Screens, *Files*), and
/// a document puts the sidebar away (§ Design, *Reading first*).
@MainActor
struct WindowStateTests {
    /// Waits for `done` up to 3 s: the screen tests running alongside keep the main actor busy.
    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<60 where !done() {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func aDragHeldOverAFolderOpensIt() async throws {
        let state = WindowState()
        state.springDelay = .milliseconds(30)
        state.springLoad(3, targeted: true)
        try await wait { state.place == .folder(3) }
        #expect(state.place == .folder(3))
        #expect(state.canGoBack)
    }

    @Test func leavingTheFolderFirstOpensNothing() async throws {
        let state = WindowState()
        state.springDelay = .milliseconds(60)
        state.springLoad(3, targeted: true)
        state.springLoad(3, targeted: false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(state.place == .folder(nil))
    }

    @Test func theLastFolderEnteredWinsWhateverOrderTheExitsCome() async throws {
        let state = WindowState()
        state.springDelay = .milliseconds(60)
        state.springLoad(3, targeted: true)
        // The next folder's enter before the last one's exit, as AppKit may send them.
        state.springLoad(4, targeted: true)
        state.springLoad(3, targeted: false)
        try await wait { state.place == .folder(4) }
        #expect(state.place == .folder(4))
        #expect(state.backStack == [.folder(nil)])
    }

    /// A document opened from a folder or the Trash puts the sidebar away, one opened from
    /// another keeps it so, and leaving documents brings it back.
    @Test func aDocumentPutsTheSidebarAwayUntilTheWindowLeavesDocuments() {
        let state = WindowState()
        state.go(.folder(3))
        #expect(state.columns == .all)
        state.go(.document(21))
        #expect(state.columns == .detailOnly)
        state.go(.document(22))
        #expect(state.columns == .detailOnly)
        state.back()
        #expect(state.columns == .detailOnly)
        state.back()
        #expect(state.place == .folder(3))
        #expect(state.columns == .all)
        state.forward()
        #expect(state.columns == .detailOnly)
        state.go(.trash)
        #expect(state.columns == .all)
        state.go(.document(13))
        #expect(state.columns == .detailOnly)
    }

    /// The reader's own show or hide is theirs to keep: shown while reading, the sidebar stays
    /// for the next document and after; hidden again, it stays hidden after; hidden on a folder,
    /// a document leaves it hidden.
    @Test func theReadersOwnShowOrHideStays() {
        let state = WindowState()
        state.go(.document(21))
        state.columns = .all
        state.go(.document(22))
        #expect(state.columns == .all)
        state.go(.folder(3))
        #expect(state.columns == .all)

        state.go(.document(21))
        #expect(state.columns == .detailOnly)
        state.columns = .all
        state.columns = .detailOnly
        state.back()
        #expect(state.place == .folder(3))
        #expect(state.columns == .detailOnly)

        state.go(.document(23))
        #expect(state.columns == .detailOnly)
        state.back()
        #expect(state.columns == .detailOnly)
    }
}
