import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// The seams between the Files list, the Trash, the main window and the app's own tasks
/// (docs/mac.md § Windows and menus, § Screens), on stubs: no test reaches a network.
@Suite(.serialized) @MainActor struct SeamsFixTests {
    /// `ScreenTests`' account, its library answered by `library` and anything else by
    /// `answer` first.
    static func app(library: Locked<String> = Locked(ScreenTests.library), answer: @escaping @Sendable (URLRequest) -> StubURLProtocol.Answer? = { _ in nil }) -> AppModel {
        let (session, stub) = StubURLProtocol.session { request, _ in
            if let answered = answer(request) {
                return answered
            }
            switch request.url!.path() {
            case "/api/me": return .json(ScreenTests.me)
            case "/v1/library": return .json(library.withLock { $0 })
            case "/v1/library/trash": return .json(ScreenTests.trash)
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

    /// `ScreenTests`' library with BERT.pdf's parse in `status`.
    static func library(bert status: String) -> String {
        ScreenTests.library.replacing(#""name": "BERT.pdf", "path": "BERT.pdf", "kind": "pdf", "status": "running""#, with: #""name": "BERT.pdf", "path": "BERT.pdf", "kind": "pdf", "status": "\#(status)""#)
    }

    /// `view` in a window of its own, left on screen for the test to act on. The test host
    /// never becomes the active app: its window is never key.
    static func host(_ view: some View, app: AppModel) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        NSWindow.allowsAutomaticWindowTabbing = false
        window.tabbingMode = .disallowed
        window.contentViewController = NSHostingController(rootView: AnyView(view.environment(app)))
        window.center()
        window.orderFrontRegardless()
        return window
    }

    /// Waits for `done` up to 5 s: the screen tests running alongside keep the main actor busy.
    static func wait(until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: The Trash

    /// A folder and a document may share an id: the Trash's rows, and so its selection and
    /// what Delete Immediately acts on, keep them apart.
    @Test func aFolderAndADocumentWithOneIdAreTwoTrashRows() {
        let folder = Trash.Item(id: 12, kind: "folder", name: "Old", path: "Old", trashedAt: .now)
        let document = Trash.Item(id: 12, kind: "document", name: "Old.md", path: "Old.md", trashedAt: .now)
        #expect(TrashRow(item: folder).id != TrashRow(item: document).id)
        #expect(TrashRow(item: folder).id == .folder(12))
        #expect(TrashRow(item: document).id == .document(12))
    }

    /// The Trash shows the status note and lets it go, as a folder does: it never waits for
    /// the next folder opened.
    @Test func theTrashShowsItsNoteAndLetsItGo() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.go(.trash)
        let window = Self.host(MainWindow(library: library, state: state), app: app)
        defer { window.close() }
        try await Self.wait { !library.trash.isEmpty }
        library.show(String(localized: "files.note.in_trash"), undoable: false)
        // About 2 s for a note without Undo.
        for _ in 0..<80 where library.note != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(library.note == nil)
    }

    // MARK: Addresses

    /// `files?document=` opens the folder holding the document with its row selected; an id
    /// the library does not hold opens the top level (docs/ios.md § Screens, *Addresses*).
    @Test func aDocumentAddressRevealsItsRow() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await library.load()
        let state = WindowState()
        state.open(.document(21), in: library)
        #expect(state.place == .folder(3))
        #expect(state.pendingSelection == .document(21))

        let unknown = WindowState()
        unknown.go(.folder(3))
        unknown.open(.document(999), in: library)
        #expect(unknown.place == .folder(nil))

        let folder = WindowState()
        folder.open(.folder(3), in: library)
        #expect(folder.place == .folder(3))
        folder.open(.folder(999), in: library)
        #expect(folder.place == .folder(nil))
    }

    /// A revealed document in the folder already open is selected there.
    @Test func aDocumentAddressInTheOpenFolderSelectsItsRow() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.go(.folder(3))
        let window = Self.host(MainWindow(library: library, state: state), app: app)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        state.open(.document(22), in: library)
        try await Self.wait { state.pendingSelection == nil }
        #expect(state.pendingSelection == nil)
        #expect(state.place == .folder(3))
    }

    // MARK: The app's own tasks

    /// The library is read again while a parse is on its way with no window open: a
    /// document's own window, alone, learns that its parse finished.
    @Test func parsesArePolledWithoutAWindow() async throws {
        let answer = Locked(Self.library(bert: "running"))
        let app = Self.app(library: answer)
        let library = try #require(app.library)
        await library.load()
        #expect(library.isParsing)
        let poll = Task { await app.pollParses(every: .milliseconds(50)) }
        defer { poll.cancel() }
        answer.withLock { $0 = Self.library(bert: "succeeded") }
        try await Self.wait { !library.isParsing }
        #expect(library.document(14)?.status == "succeeded")
    }

    // MARK: The Files list

    /// A single upload opens by itself once its parse is done, not before.
    @Test func aSingleUploadOpensItselfOnceParsed() async throws {
        let answer = Locked(Self.library(bert: "running"))
        let app = Self.app(library: answer)
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        let window = Self.host(MainWindow(library: library, state: state), app: app)
        defer { window.close() }
        library.autoOpen = 14
        try await Task.sleep(for: .milliseconds(300))
        #expect(state.place == .folder(nil))
        answer.withLock { $0 = Self.library(bert: "succeeded") }
        await library.load()
        try await Self.wait { state.place == .document(14) }
        #expect(state.place == .document(14))
        #expect(library.autoOpen == nil)
    }

    /// Rows just made that a search hides are left until the list shows them, and then
    /// selected and named in place.
    @Test func madeRowsWaitForTheListThatShowsThem() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        let window = Self.host(MainWindow(library: library, state: state), app: app)
        defer { window.close() }
        state.search = "nothing matches this"
        try await Task.sleep(for: .milliseconds(200))
        library.made = LibraryModel.Made(items: [.document(11)], renaming: .document(11))
        try await Task.sleep(for: .milliseconds(400))
        #expect(library.made != nil)
        state.search = ""
        try await Self.wait { library.made == nil }
        #expect(library.made == nil)
    }

    /// Edit's Copy and Paste reach the rows while the table has focus.
    @Test func copyAndPasteReachTheRows() async throws {
        let copies = Locked(0)
        let app = Self.app { request in
            guard request.url!.path() == "/v1/library/copy" else { return nil }
            copies.withLock { $0 += 1 }
            return .json(#"{"result": "Copied 1 item.", "done": 1, "failed": 0, "undo": null}"#)
        }
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.pendingSelection = .document(11)
        let window = Self.host(MainWindow(library: library, state: state), app: app)
        defer { window.close() }
        // A full parallel run can be slow to lay the list out: wait for the table too.
        try await Self.wait { state.pendingSelection == nil && Self.view(NSTableView.self, in: window.contentView) != nil }
        let table = try #require(Self.view(NSTableView.self, in: window.contentView))
        window.makeFirstResponder(table)
        // What Edit's Copy and Paste send, up the chain from the table as from a key window's.
        // A full parallel run can be slow to put the rows' handlers in the chain: each is sent
        // until one takes it, and one that takes nothing sends nothing.
        var copied = false
        for _ in 0..<100 where !copied {
            copied = table.tryToPerform(#selector(NSText.copy(_:)), with: nil)
            if !copied { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(copied)
        #expect(library.clipboardItems == [.document(11)])
        // Paste acts once the rows were drawn again with what was copied: until then it is
        // taken and does nothing. Sent again only after a second with no request.
        for _ in 0..<5 where copies.withLock({ $0 }) == 0 {
            #expect(table.tryToPerform(#selector(NSText.paste(_:)), with: nil))
            for _ in 0..<20 where copies.withLock({ $0 }) == 0 {
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        #expect(copies.withLock { $0 } == 1)
    }

    /// The first view of `type` under `view`.
    static func view<V: NSView>(_ type: V.Type, in view: NSView?) -> V? {
        guard let view else { return nil }
        if let found = view as? V {
            return found
        }
        for subview in view.subviews {
            if let found = Self.view(type, in: subview) {
                return found
            }
        }
        return nil
    }
}
