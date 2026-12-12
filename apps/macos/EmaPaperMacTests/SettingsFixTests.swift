import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// The Agent tab's inline editors against what a reader does while an answer is out: a
/// refused save, a tab left and opened again, a read that lands late. Each view is hosted in
/// a window of its own on a stub whose `PUT`s are refused; a gate holds the request a test
/// is about until the view has drawn what came before its answer.
@Suite(.serialized) struct SettingsFixTests {
    /// The stub's state: the routes it saw, the registry and the memory file it answers, and
    /// the route held at the gate.
    final class Stub: Sendable {
        let seen = Locked<[String]>([])
        let agents = Locked(SettingsTests.agents)
        let memoryFile = Locked(SettingsScreenTests.memoryFile)
        let held = Locked<String?>(nil)
        let gate = DispatchSemaphore(value: 0)

        func count(_ route: String) -> Int {
            seen.withLock { $0.filter { $0 == route }.count }
        }
    }

    /// The registry with the chat agent's prompt replaced.
    static let editedPrompt = SettingsTests.agents.replacingOccurrences(of: #"{"model": null, "prompt": null"#, with: #"{"model": null, "prompt": "You are my agent.""#)

    /// An app signed in on a stub that answers the Agent tab's reads and refuses every `PUT`.
    @MainActor static func app() -> (AppModel, Stub) {
        let stub = Stub()
        let (session, config) = StubURLProtocol.session { request, _ in
            let route = "\(request.httpMethod ?? "") \(request.url!.path())"
            stub.seen.withLock { $0.append(route) }
            if stub.held.withLock({ $0 == route }) {
                _ = stub.gate.wait(timeout: .now() + 10)
            }
            switch route {
            case "GET /api/me": return .json(SettingsScreenTests.me)
            case "GET /api/agents": return .json(stub.agents.withLock { $0 })
            case "GET /api/agents/chat/models": return .json(SettingsScreenTests.models)
            case "GET /api/agents/chat/memory-file": return .json(stub.memoryFile.withLock { $0 })
            case let route where route.hasPrefix("PUT "): return .json(#"{"error": {"type": "server_error", "message": "Not now"}}"#, status: 500)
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
        return (app, stub)
    }

    /// `view` in a window of its own, open until the test closes it.
    @MainActor static func host(_ view: some View, app: AppModel) -> NSWindow {
        let size = CGSize(width: 680, height: 520)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentViewController = NSHostingController(rootView: AnyView(view.environment(app)))
        window.setContentSize(size)
        window.orderFrontRegardless()
        return window
    }

    /// Waits up to five seconds for `condition`.
    @MainActor static func until(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The views of `window`, outermost first.
    @MainActor static func views(_ window: NSWindow) -> [NSView] {
        func collect(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(collect)
        }
        return window.contentView.map(collect) ?? []
    }

    /// The TextEditors' text views shown in `window`.
    @MainActor static func textViews(_ window: NSWindow) -> [NSTextView] {
        views(window).compactMap { $0 as? NSTextView }.filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    /// The height of the form's content: a disclosure group that closes makes it shorter.
    @MainActor static func formHeight(_ window: NSWindow) -> CGFloat? {
        views(window).lazy.compactMap { $0 as? NSScrollView }.first?.documentView?.frame.height
    }

    /// Types `text` at the end of `field`, as the reader would.
    @MainActor static func type(_ text: String, into field: NSTextView) {
        field.insertText(text, replacementRange: NSRange(location: (field.string as NSString).length, length: 0))
    }

    /// A refused Save keeps what the reader typed: the settings put back are not a fresh
    /// answer to show over the draft.
    @Test @MainActor func aRefusedSaveKeepsTheTypedInstructions() async throws {
        let (app, stub) = Self.app()
        await app.loadMe()
        let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
        await store.agents.load()
        let window = Self.host(Form { SettingsInstructionsRows(model: store.agents, agentName: "chat", maxChars: 4000) }.formStyle(.grouped), app: app)
        defer { window.close() }
        try await Self.until { Self.textViews(window).first?.string == "Be brief." }
        Self.type(" Cite the page.", into: try #require(Self.textViews(window).first))
        let draft = "Be brief. Cite the page."

        // Save's request, held until the settings it shows at once are drawn.
        stub.held.withLock { $0 = "PUT /api/agents/chat/settings" }
        let saving = Task { await store.agents.saveInstructions("chat", text: draft, answerLanguage: "zh-TW", translateLanguage: nil) }
        try await Self.until { stub.count("PUT /api/agents/chat/settings") == 1 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.agents.agent("chat")?.settings.instructions == draft)
        stub.gate.signal()
        #expect(await saving.value == false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.agents.agent("chat")?.settings.instructions == "Be brief.")
        #expect(store.agents.error != nil)
        #expect(Self.textViews(window).first?.string == draft)
    }

    /// Leaving the tab and coming back keeps the draft; the saved instructions are not put
    /// over it.
    @Test @MainActor func theInstructionsDraftOutlivesTheTabBeingLeft() async throws {
        let (app, _) = Self.app()
        await app.loadMe()
        let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
        await store.agents.load()
        let tabs = TabsShown()
        let window = Self.host(Tabs(shown: tabs) { Form { SettingsInstructionsRows(model: store.agents, agentName: "chat", maxChars: 4000) }.formStyle(.grouped) }, app: app)
        defer { window.close() }
        try await Self.until { Self.textViews(window).first?.string == "Be brief." }
        Self.type(" Cite the page.", into: try #require(Self.textViews(window).first))

        tabs.tab = 1
        try await Self.until { Self.textViews(window).isEmpty }
        #expect(Self.textViews(window).isEmpty)
        tabs.tab = 0
        try await Self.until { !Self.textViews(window).isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(Self.textViews(window).first?.string == "Be brief. Cite the page.")
    }

    /// The memory file shown again while the model still holds an earlier read: until the
    /// new read lands there is no editor to type in.
    @Test @MainActor func theMemoryFileWaitsForItsRead() async throws {
        let (app, stub) = Self.app()
        await app.loadMe()
        let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
        await store.agents.loadMemoryFile()
        let file = try #require(store.agents.memoryFile?.text)
        stub.held.withLock { $0 = "GET /api/agents/chat/memory-file" }
        let window = Self.host(Form { SettingsMemoryFileSection(model: store.agents) }.formStyle(.grouped), app: app)
        defer { window.close() }
        try await Self.until { stub.count("GET /api/agents/chat/memory-file") == 2 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(Self.textViews(window).allSatisfy { !$0.isEditable })

        stub.held.withLock { $0 = nil }
        stub.gate.signal()
        try await Self.until { Self.textViews(window).first?.string == file }
        #expect(Self.textViews(window).first?.string == file)
        #expect(Self.textViews(window).first?.isEditable == true)
    }

    /// A read made when the tab opens again reaches an editor the reader has not typed in;
    /// a draft stays over it.
    @Test @MainActor func aFreshReadOfTheMemoryFileReachesTheEditorWithoutADraft() async throws {
        let (app, stub) = Self.app()
        await app.loadMe()
        let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
        let tabs = TabsShown()
        let window = Self.host(Tabs(shown: tabs) { Form { SettingsMemoryFileSection(model: store.agents) }.formStyle(.grouped) }, app: app)
        defer { window.close() }
        try await Self.until { Self.textViews(window).first?.string == "# Notes\n- The reader writes in Traditional Chinese.\n- Units are SI.\n" }
        #expect(Self.textViews(window).first?.string == "# Notes\n- The reader writes in Traditional Chinese.\n- Units are SI.\n")

        // The agent wrote to the file meanwhile.
        stub.memoryFile.withLock { $0 = ##"{"text": "# Notes\n- Units are SI.\n- Cite the page.\n", "max_chars": 8000}"## }
        tabs.tab = 1
        try await Self.until { Self.textViews(window).isEmpty }
        tabs.tab = 0
        try await Self.until { Self.textViews(window).first?.string == "# Notes\n- Units are SI.\n- Cite the page.\n" }
        #expect(stub.count("GET /api/agents/chat/memory-file") == 2)
        #expect(Self.textViews(window).first?.string == "# Notes\n- Units are SI.\n- Cite the page.\n")

        // Typed in, the editor keeps the draft over the next read.
        Self.type("- Draft.\n", into: try #require(Self.textViews(window).first))
        stub.memoryFile.withLock { $0 = ##"{"text": "# Notes\n", "max_chars": 8000}"## }
        tabs.tab = 1
        try await Self.until { Self.textViews(window).isEmpty }
        tabs.tab = 0
        try await Self.until { stub.count("GET /api/agents/chat/memory-file") == 3 && store.agents.memoryFile?.text == "# Notes\n" }
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.agents.memoryFile?.text == "# Notes\n")
        #expect(Self.textViews(window).first?.string == "# Notes\n- Units are SI.\n- Cite the page.\n- Draft.\n")
    }

    /// *Restore Default* saved on an edited prompt: the group that holds the prompt's row,
    /// and so its sheet, stays open while the `PUT` is out and after it is refused.
    @Test @MainActor func restoringTheDefaultKeepsTheAdvancedGroupOpen() async throws {
        let (app, stub) = Self.app()
        stub.agents.withLock { $0 = Self.editedPrompt }
        await app.loadMe()
        let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
        await store.agents.load()
        #expect(store.agents.agent("chat")?.settings.prompt == "You are my agent.")
        let window = Self.host(Form { SettingsAdvancedPrompt(model: store.agents, agentName: "chat", note: "settings.agent.advanced_note", maxChars: 20000) }.formStyle(.grouped), app: app)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))
        let open = try #require(Self.formHeight(window))

        stub.held.withLock { $0 = "PUT /api/agents/chat/settings" }
        let saving = Task { await store.agents.savePrompt("chat", "You are the agent.") }
        try await Self.until { stub.count("PUT /api/agents/chat/settings") == 1 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.agents.agent("chat")?.settings.prompt == nil)
        #expect(Self.formHeight(window) == open)
        stub.gate.signal()
        #expect(await saving.value == false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.agents.agent("chat")?.settings.prompt == "You are my agent.")
        #expect(Self.formHeight(window) == open)
    }

    /// Closed on the default prompt, the group opens when a fresh registry shows it edited,
    /// as a cached registry read first would.
    @Test @MainActor func theAdvancedGroupOpensWhenTheRegistryShowsAnEditedPrompt() async throws {
        let (app, stub) = Self.app()
        await app.loadMe()
        let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
        await store.agents.load()
        #expect(store.agents.agent("chat")?.settings.prompt == nil)
        let window = Self.host(Form { SettingsAdvancedPrompt(model: store.agents, agentName: "chat", note: "settings.agent.advanced_note", maxChars: 20000) }.formStyle(.grouped), app: app)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))
        let closed = try #require(Self.formHeight(window))

        stub.agents.withLock { $0 = Self.editedPrompt }
        await store.agents.load()
        #expect(store.agents.agent("chat")?.settings.prompt == "You are my agent.")
        try await Self.until { (Self.formHeight(window) ?? 0) > closed }
        #expect((Self.formHeight(window) ?? 0) > closed)
    }

    /// A sheet hangs under the Settings window's toolbar: the subagent editor, taller than a
    /// laptop's screen leaves it, stops at its form's cap and scrolls there, while the skill
    /// editor is as tall as its content, the name rule's red line shown too.
    @Test @MainActor func theSubagentEditorScrollsUnderItsCap() async throws {
        let (app, _) = SettingsScreenTests.app()
        await app.loadMe()
        let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
        await store.agents.load()
        await store.extensions.load()
        let subagent = try #require(store.extensions.subagents.first)
        var valid: CGFloat = 0
        for (name, editor, cap) in [
            ("subagent", AnyView(SettingsSubagentEditor(model: store.extensions, agents: store.agents, subagent: subagent, maxChars: 20000)), 560.0),
            ("summarize-pages", AnyView(SettingsSkillEditor(model: store.extensions, skill: try SettingsScreenTests.ownSkill(named: "summarize-pages"), maxChars: 20000)), 640.0),
            ("Summarize Pages", AnyView(SettingsSkillEditor(model: store.extensions, skill: try SettingsScreenTests.ownSkill(named: "Summarize Pages"), maxChars: 20000)), 640.0),
        ] {
            let sheet = NSHostingView(rootView: editor.environment(app))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: sheet.fittingSize), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.tabbingMode = .disallowed
            window.contentView = sheet
            window.orderFrontRegardless()
            defer { window.close() }
            // The form is the outermost scroll view; the editors' own are inside it.
            let form = { Self.views(window).lazy.compactMap { $0 as? NSScrollView }.first }
            let document = { form()?.documentView?.frame.height ?? 0 }
            let visible = { form()?.contentView.bounds.height ?? 0 }
            // A skill's name stands in its field once the sheet has appeared.
            let nameShown = { Self.views(window).contains { ($0 as? NSTextField)?.stringValue == name } }
            switch name {
            case "subagent":
                try await Self.until { visible() > 0 && document() > visible() + 1 }
                #expect(document() > visible() + 1)
            case "summarize-pages":
                try await Self.until { nameShown() && document() > 0 && document() <= visible() + 1 }
                valid = document()
                #expect(valid > 0)
                #expect(document() <= visible() + 1)
            default:
                // The rule's line under the name makes the form taller, and it still fits.
                try await Self.until { nameShown() && document() >= valid + 10 && document() <= visible() + 1 }
                #expect(document() >= valid + 10)
                #expect(document() <= visible() + 1)
            }
            #expect(visible() <= cap)
            #expect(sheet.fittingSize.height <= 720)
        }
    }
}

/// Which of `Tabs`' two tabs shows.
@MainActor @Observable final class TabsShown {
    var tab = 0
}

/// `content` in the first of two tabs: leaving it and coming back keeps its state, as the
/// Settings window's tabs do.
private struct Tabs<Content: View>: View {
    @Bindable var shown: TabsShown
    @ViewBuilder let content: Content

    var body: some View {
        TabView(selection: $shown.tab) {
            content
                .tabItem { Text(verbatim: "One") }
                .tag(0)
            Text(verbatim: "Elsewhere")
                .tabItem { Text(verbatim: "Two") }
                .tag(1)
        }
    }
}
