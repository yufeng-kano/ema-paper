import Testing
@testable import EmaPaper

/// A drag held over a folder opens it (docs/mac.md § Screens, *Files*).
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
}
