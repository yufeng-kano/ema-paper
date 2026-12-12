import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// What the Agent column does with its window, past the screens of `AgentScreenTests`: an
/// ask stays with its document, a link stays out of a document's own window, what reaches a
/// model waits for the AI notice, a composition in the editor is the input method's, ⌘↩ is
/// the field's, a composition never comes back, the conversation list takes its keys, a
/// folder change carries what the reader did, and a closed window's store goes. Every answer
/// is a stub; a message is only ever sent to one.
@Suite(.serialized) struct AgentFixTests {
    /// The library's and documents 21 and 22's stubs, signed in and read; `answers` as
    /// `AgentScreenTests.app` takes them.
    @MainActor static func signedIn(recording requests: Locked<[(String, Data)]> = Locked([]), slow: Set<String> = [], answers: [String: String] = [:]) async throws -> (AppModel, LibraryModel) {
        let app = AgentScreenTests.app(recording: requests, slow: slow, answers: answers)
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        return (app, library)
    }

    /// The column for `state` in a window of its own, which the test closes.
    @MainActor static func host(_ library: LibraryModel, _ state: WindowState, app: AppModel) -> NSWindow {
        let controller = NSHostingController(rootView: AgentScreenTests.column(library, state).environment(app))
        // The column's toolbar items stay out of this bare window, which these tests do not
        // look at: `aClosedWindowsStoreGoes` keeps them, in a window like the app's.
        controller.sceneBridgingOptions = []
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.setContentSize(CGSize(width: 380, height: 760))
        window.orderFrontRegardless()
        return window
    }

    /// Closes `window` and lets its content go.
    @MainActor static func close(_ window: NSWindow) {
        window.close()
        window.contentViewController = nil
    }

    /// Waits up to five seconds for a condition, then expects it.
    @MainActor static func wait(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(condition(), sourceLocation: sourceLocation)
    }

    /// The composer's text view in `window`.
    @MainActor static func field(in window: NSWindow) -> NSTextView? {
        func field(in view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.delegate is AgentComposerField.Coordinator { return text }
            return view.subviews.lazy.compactMap(field(in:)).first
        }
        return window.contentView.flatMap(field(in:))
    }

    /// Return in `window`, ⌘↩ with `.command`.
    @MainActor static func returnKey(_ window: NSWindow, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))
    }

    /// A function key in `window` by its key code and its character: an arrow, Home, End.
    @MainActor static func functionKey(_ keyCode: UInt16, _ function: Int, in window: NSWindow) throws -> NSEvent {
        let character = String(try #require(UnicodeScalar(function)))
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode
        ))
    }

    // MARK: The document's ask

    /// An ask made while the document's conversations still read, and the window then goes
    /// to a folder: the library's conversations never take it, and nothing is sent.
    @Test @MainActor func anAskStaysWithItsDocument() async throws {
        let requests = Locked<[(String, Data)]>([])
        let (app, library) = try await Self.signedIn(recording: requests, slow: ["/api/library/documents/21/conversations"])
        app.agreeToAI()
        let state = WindowState()
        state.go(.document(21))
        state.pendingAsk = AgentAsk(selection: "a passage", section: nil, command: "translate", send: true)
        let store = AgentStore.of(state)
        let window = Self.host(library, state, app: app)
        defer { Self.close(window) }
        try await Self.wait { store.document?.isLoading == true }
        state.go(.folder(3))
        try await Self.wait { store.library?.conversation?.id == 8 && store.library?.isLoading == false }
        #expect(state.pendingAsk == nil)
        #expect(store.library?.command == nil)
        #expect(store.document?.command == nil)
        #expect(!requests.withLock { $0.contains { $0.0.hasPrefix("POST") } })
    }

    // MARK: Links in a document's own window

    /// A document's own window stays on its document: a folder is not followed, another
    /// document opens in a window of its own; the main window moves.
    @Test @MainActor func libraryLinksInADocumentsOwnWindow() {
        let window = WindowState()
        window.go(.document(21))
        window.isDocumentWindow = true
        var opened: [Int] = []
        AgentPanel.follow(.folder(3), from: window) { opened.append($0) }
        AgentPanel.follow(.document(21), from: window) { opened.append($0) }
        AgentPanel.follow(.document(22), from: window) { opened.append($0) }
        #expect(window.place == .document(21))
        #expect(window.backStack == [.folder(nil)])
        #expect(opened == [22])

        let main = WindowState()
        main.go(.document(21))
        AgentPanel.follow(.folder(3), from: main) { opened.append($0) }
        #expect(main.place == .folder(3))
        #expect(opened == [22])
    }

    // MARK: The AI notice

    /// An edited message saved runs a new turn: it waits for the AI notice, as a send and
    /// *Compact now* do, and goes once the reader agreed.
    @Test @MainActor func aSavedEditWaitsForTheNotice() async throws {
        let requests = Locked<[(String, Data)]>([])
        let (app, library) = try await Self.signedIn(recording: requests)
        let state = WindowState()
        state.go(.document(21))
        let store = AgentStore.of(state)
        let posts = { requests.withLock { $0.filter { $0.0.hasPrefix("POST") }.map(\.0) } }
        let window = Self.host(library, state, app: app)
        defer { Self.close(window) }
        try await Self.wait { store.document?.isLoading == false && store.document?.lastEventID == 6 }
        let model = try #require(store.document)
        // The last message, in view at the thread's end.
        for case .user(let message) in model.items.map(\.kind) where message.messageID == 7 {
            model.beginEdit(message)
            model.editText = "再查一下 PaaS 的定義"
        }
        #expect(model.editingMessageID == 7)
        // Return in the editor, once it has the focus, saves.
        try await Self.wait {
            guard let text = window.firstResponder as? NSTextView else { return false }
            return !(text.delegate is AgentComposerField.Coordinator)
        }
        window.sendEvent(try Self.returnKey(window))
        try await Self.wait { state.showsAIConsent }
        #expect(state.heldAction != nil)
        #expect(posts().isEmpty)

        app.agreeToAI()
        state.heldAction?()
        state.heldAction = nil
        try await Self.wait { !posts().isEmpty }
        #expect(posts() == ["POST /api/conversations/7/messages/7/edit"])
    }

    /// A Return that confirms an input method's composition in a sent message's editor only
    /// confirms it, as in the composer: nothing is saved and no notice is asked. Once the
    /// composition is confirmed, Return saves, after the notice.
    @Test @MainActor func aCompositionInTheEditorIsTheInputMethods() async throws {
        let requests = Locked<[(String, Data)]>([])
        let (app, library) = try await Self.signedIn(recording: requests)
        let state = WindowState()
        state.go(.document(21))
        let store = AgentStore.of(state)
        let window = Self.host(library, state, app: app)
        defer { Self.close(window) }
        try await Self.wait { store.document?.isLoading == false && store.document?.lastEventID == 6 }
        let model = try #require(store.document)
        for case .user(let message) in model.items.map(\.kind) where message.messageID == 7 {
            model.beginEdit(message)
        }
        try await Self.wait {
            guard let text = window.firstResponder as? NSTextView else { return false }
            return !(text.delegate is AgentComposerField.Coordinator)
        }
        let editor = try #require(window.firstResponder as? NSTextView)
        // A Return as the app takes it: from the queue, which makes it the current event, then
        // to its window. The editor's check reads the current event's window.
        func press() throws {
            let key = try Self.returnKey(window)
            NSApp.postEvent(key, atStart: true)
            let taken = try #require(NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: true))
            #expect(NSApp.currentEvent?.window === window)
            window.sendEvent(taken)
        }
        editor.setMarkedText("ㄆ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        try press()
        // A save would ask the notice at once, in the key's own handling.
        #expect(!state.showsAIConsent)
        #expect(model.editingMessageID == 7)

        editor.unmarkText()
        try await Self.wait { window.firstResponder === editor && !editor.hasMarkedText() }
        try press()
        try await Self.wait { state.showsAIConsent }
        #expect(!requests.withLock { $0.contains { $0.0.hasPrefix("POST") } })
    }

    // MARK: The field's keys

    /// ⌘↩ is the field's own key: with the focus elsewhere it does nothing; in the field it
    /// goes by the composer's rules, so a partial command picks from the menu, never sent as
    /// text, and a draft is sent, after the AI notice.
    @Test @MainActor func commandReturnIsTheFieldsKey() async throws {
        let requests = Locked<[(String, Data)]>([])
        let (app, library) = try await Self.signedIn(recording: requests)
        let state = WindowState()
        state.go(.document(21))
        let store = AgentStore.of(state)
        let window = Self.host(library, state, app: app)
        defer { Self.close(window) }
        try await Self.wait { store.document?.isLoading == false && store.document?.lastEventID == 6 && Self.field(in: window) != nil }
        let model = try #require(store.document)
        let text = try #require(Self.field(in: window))
        let key = try Self.returnKey(window, .command)

        // The focus elsewhere, with a draft Send would take: the window has no such key.
        model.draft = "hello"
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!window.performKeyEquivalent(with: key))
        #expect(!state.showsAIConsent)

        // In the field, on a partial command with the menu open: it picks, never sends.
        window.makeFirstResponder(text)
        model.draft = "/tr"
        try await Self.wait { model.skillsLoaded }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!window.performKeyEquivalent(with: key))
        text.keyDown(with: key)
        try await Self.wait { model.command?.name == "translate" }
        #expect(model.draft.isEmpty)
        #expect(!state.showsAIConsent)

        // A draft: sent as Return sends it, after the notice.
        model.command = nil
        model.draft = "hello"
        text.keyDown(with: key)
        try await Self.wait { state.showsAIConsent }
        #expect(!requests.withLock { $0.contains { $0.0.hasPrefix("POST") } })
    }

    /// The draft taken while an input method composes, as a send takes it: the composition
    /// goes with it, and what is typed next never brings the sent text back.
    @Test @MainActor func aCompositionNeverBringsTheSentTextBack() async throws {
        let (app, library) = try await Self.signedIn()
        let state = WindowState()
        state.go(.document(22))
        let store = AgentStore.of(state)
        let window = Self.host(library, state, app: app)
        defer { Self.close(window) }
        try await Self.wait { store.document?.isLoading == false && Self.field(in: window) != nil }
        let model = try #require(store.document)
        let text = try #require(Self.field(in: window))
        let nowhere = NSRange(location: NSNotFound, length: 0)
        window.makeFirstResponder(text)
        text.insertText("你好 ", replacementRange: nowhere)
        text.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: nowhere)
        #expect(text.hasMarkedText())
        try await Self.wait { model.draft == "你好 ni" }

        model.draft = ""
        try await Self.wait { text.string.isEmpty }
        #expect(!text.hasMarkedText())
        #expect(model.draft.isEmpty)
        text.insertText("嗎", replacementRange: nowhere)
        #expect(model.draft == "嗎")
    }

    // MARK: The conversation list

    /// The list's keys: ↓ and ↑ step through the rows and *New Conversation*, held at either
    /// end; Home and End go to the first row and the foot; Return opens the active row, or
    /// starts a conversation on the foot. Each step starts from Home or End, wherever the
    /// pointer rests.
    @Test @MainActor func theListsKeysMoveAndOpen() async throws {
        let (app, _) = try await Self.signedIn()
        let model = AgentModel(scope: .library(folderID: 3), api: app.api, caches: app.caches)
        model.me = app.me
        var picked: [Int] = []
        var started = 0
        let list = AgentConversationList(model: model, onPick: { picked.append($0) }, onNew: { started += 1 })
        let controller = NSHostingController(rootView: list.environment(app))
        controller.sceneBridgingOptions = []
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.orderFrontRegardless()
        defer { Self.close(window) }
        try await Self.wait { model.conversations.map(\.id) == [8, 9, 10] && !model.isLoading && window.firstResponder is NSView }
        let home = try Self.functionKey(115, NSHomeFunctionKey, in: window)
        let end = try Self.functionKey(119, NSEndFunctionKey, in: window)
        let up = try Self.functionKey(126, NSUpArrowFunctionKey, in: window)
        let down = try Self.functionKey(125, NSDownArrowFunctionKey, in: window)
        let enter = try Self.returnKey(window)
        let steps: [(keys: [NSEvent], picked: [Int], started: Int)] = [
            ([home, down, enter], [9], 0),
            ([end, enter], [9], 1),
            ([end, down, enter], [9], 2),
            ([home, up, enter], [9, 8], 2),
            ([end, up, enter], [9, 8, 10], 2),
        ]
        for step in steps {
            step.keys.forEach(window.sendEvent)
            try await Self.wait { picked == step.picked && started == step.started }
        }
    }

    /// In a list longer than its popover, the row the keys reach comes into view: End, then ↑
    /// to the last row, scrolls the list off its top; Home scrolls it back, and again after
    /// the list was scrolled away with Home's row still the active one.
    @Test @MainActor func theListScrollsToTheActiveRow() async throws {
        let rows = (1...20).map { #"{"id": \#($0), "title": "對話 \#($0)", "model": "m-1", "updated_at": "2026-12-10T15:00:00Z"}"# }
        let (app, _) = try await Self.signedIn(answers: ["/api/library/conversations": #"{"conversations": [\#(rows.joined(separator: ", "))]}"#])
        let model = AgentModel(scope: .library(folderID: 3), api: app.api, caches: app.caches)
        model.me = app.me
        let list = AgentConversationList(model: model, onPick: { _ in }, onNew: {})
        let controller = NSHostingController(rootView: list.environment(app))
        controller.sceneBridgingOptions = []
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.orderFrontRegardless()
        defer { Self.close(window) }
        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(scrollView(in:)).first
        }
        try await Self.wait { model.conversations.count == 20 && !model.isLoading && window.firstResponder is NSView && window.contentView.flatMap(scrollView(in:)) != nil }
        let scroll = try #require(window.contentView.flatMap(scrollView(in:)))
        #expect(scroll.contentView.bounds.minY < 1)
        let home = try Self.functionKey(115, NSHomeFunctionKey, in: window)
        window.sendEvent(try Self.functionKey(119, NSEndFunctionKey, in: window))
        window.sendEvent(try Self.functionKey(126, NSUpArrowFunctionKey, in: window))
        try await Self.wait { scroll.contentView.bounds.minY > 100 }
        // The first row stands under the list's 5 pt inset.
        window.sendEvent(home)
        try await Self.wait { scroll.contentView.bounds.minY < 10 }
        // A wheel scrolls the list away, the first row still the active one.
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -200, wheel2: 0, wheel3: 0))
        scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        try await Self.wait { scroll.contentView.bounds.minY > 100 }
        window.sendEvent(home)
        try await Self.wait { scroll.contentView.bounds.minY < 10 }
    }

    /// A row deleted while the keys rest on it: Return then opens nothing, and the keys go on
    /// with the rows still listed.
    @Test @MainActor func returnOnADeletedRowOpensNothing() async throws {
        let listed = Locked([8, 9, 10])
        let app = AgentScreenTests.app { method, path in
            if method == "DELETE", let id = Int(path.replacing("/api/conversations/", with: "")) {
                listed.withLock { $0.removeAll { $0 == id } }
                return .json("{}")
            }
            guard method == "GET", path == "/api/library/conversations" else { return nil }
            let rows = listed.withLock { $0 }.map { #"{"id": \#($0), "title": "對話 \#($0)", "model": "m-1", "updated_at": "2026-12-10T15:00:00Z"}"# }
            return .json(#"{"conversations": [\#(rows.joined(separator: ", "))]}"#)
        }
        await app.loadMe()
        let model = AgentModel(scope: .library(folderID: 3), api: app.api, caches: app.caches)
        model.me = app.me
        var picked: [Int] = []
        let list = AgentConversationList(model: model, onPick: { picked.append($0) }, onNew: {})
        let controller = NSHostingController(rootView: list.environment(app))
        controller.sceneBridgingOptions = []
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.orderFrontRegardless()
        defer { Self.close(window) }
        try await Self.wait { model.conversations.map(\.id) == [8, 9, 10] && !model.isLoading && window.firstResponder is NSView }
        // The last row, as its ⋯ would be reached, then deleted as its Delete does.
        window.sendEvent(try Self.functionKey(119, NSEndFunctionKey, in: window))
        window.sendEvent(try Self.functionKey(126, NSUpArrowFunctionKey, in: window))
        await model.delete(conversation: 10)
        #expect(model.conversations.map(\.id) == [8, 9])
        window.sendEvent(try Self.returnKey(window))
        window.sendEvent(try Self.functionKey(115, NSHomeFunctionKey, in: window))
        window.sendEvent(try Self.returnKey(window))
        try await Self.wait { picked == [8] }
    }

    // MARK: A folder change

    /// The model picked for a new conversation goes with the draft to the new folder's model,
    /// and nothing is saved for it.
    @Test @MainActor func aFolderChangeCarriesThePickedModel() async throws {
        let requests = Locked<[(String, Data)]>([])
        let (app, library) = try await Self.signedIn(recording: requests)
        let state = WindowState()
        let store = AgentStore.of(state)
        let window = Self.host(library, state, app: app)
        defer { Self.close(window) }
        try await Self.wait { store.library?.conversation?.id == 8 && store.library?.isLoading == false }
        let old = try #require(store.library)
        old.startNew()
        await old.pick(model: "m-2")
        #expect(old.modelID == "m-2")
        state.go(.folder(3))
        try await Self.wait { store.library?.scope == .library(folderID: 3) }
        let model = try #require(store.library)
        #expect(model.detail == nil)
        #expect(model.modelID == "m-2")
        #expect(!requests.withLock { $0.contains { $0.0.hasPrefix("PUT") } })
    }

    /// A New Chat on the old folder's model while the new one reads its lists holds: the new
    /// one opens on the draft, not on the conversation the move began with.
    @Test @MainActor func aNewChatDuringAFolderChangeHolds() async throws {
        let (app, library) = try await Self.signedIn(slow: ["/api/library/conversations"])
        let state = WindowState()
        let store = AgentStore.of(state)
        let window = Self.host(library, state, app: app)
        defer { Self.close(window) }
        try await Self.wait { store.library?.conversation?.id == 8 && store.library?.isLoading == false }
        let old = try #require(store.library)
        state.go(.folder(3))
        // The new folder's model reads its list for 0.6 s; the old one still shows.
        try await Task.sleep(for: .milliseconds(150))
        #expect(store.library === old)
        old.startNew()
        try await Self.wait { store.library?.scope == .library(folderID: 3) && store.library?.isLoading == false }
        #expect(store.library?.detail == nil)
    }

    /// A message being edited stays open, with its text, across a folder change.
    @Test @MainActor func aFolderChangeKeepsAnOpenEdit() async throws {
        let (app, library) = try await Self.signedIn()
        let state = WindowState()
        let store = AgentStore.of(state)
        let window = Self.host(library, state, app: app)
        defer { Self.close(window) }
        try await Self.wait { store.library?.conversation?.id == 8 && store.library?.isLoading == false }
        let old = try #require(store.library)
        for case .user(let message) in old.items.map(\.kind) where message.messageID == 1 {
            old.beginEdit(message)
            old.editText = "只收 Raft"
        }
        #expect(old.editingMessageID == 1)
        state.go(.folder(3))
        try await Self.wait { store.library?.scope == .library(folderID: 3) }
        #expect(store.library?.editingMessageID == 1)
        #expect(store.library?.editText == "只收 Raft")
    }

    // MARK: The store's lifetime

    /// A closed window's state, its store and its models go once its toolbar has: nothing
    /// else, the store and the column's items included, keeps the window's state alive. The
    /// column stands in a window like the app's, its items in the window's toolbar.
    ///
    /// A window made by hand that takes any toolbar item from SwiftUI, a lone Text too, keeps
    /// its toolbar, and the toolbar its content, past its closing: closed alone, it freed
    /// nothing; with its content emptied first the models went, the window stayed. The test
    /// drops the toolbar once the window is closed. Whether a scene's window lets its toolbar
    /// go on its own is the system's, which this test does not see (docs/mac.md § Tests).
    @Test @MainActor func aClosedWindowsStoreGoes() async throws {
        let (app, library) = try await Self.signedIn()
        weak var closedState: WindowState?
        weak var closedModel: AgentModel?
        do {
            let state = WindowState()
            state.go(.document(22))
            let store = AgentStore.of(state)
            let controller = NSHostingController(rootView: AnyView(AgentScreenTests.column(library, state).environment(app)))
            controller.sceneBridgingOptions = [.toolbars, .title]
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 380, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.tabbingMode = .disallowed
            window.contentViewController = controller
            window.toolbarStyle = .unified
            window.orderFrontRegardless()
            try await Self.wait { store.document?.isLoading == false && store.document?.models.isEmpty == false }
            // The column's two items stand in the window's toolbar.
            #expect(window.toolbar?.items.contains { $0.label == String(localized: "agent.new") } == true)
            closedState = state
            closedModel = store.document
            window.close()
            window.toolbar = nil
            window.contentViewController = nil
        }
        try await Self.wait {
            _ = AgentStore.of(WindowState())
            return closedState == nil && closedModel == nil
        }
    }
}
