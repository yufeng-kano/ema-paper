import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// The Settings window's panes laid out on fixture answers, light and dark (docs/mac.md
/// § Tests), each written as a PNG under `TEST_RUNNER_EMA_SNAPSHOT_DIR` when it is set. The
/// answers are the shared settings tests' fixtures; every request the panes send is kept,
/// and none may reach a route outside the settings' reads, a purchase route or
/// `POST /api/keys` (docs/ios-settings.md § Code).
@Suite(.serialized) struct SettingsScreenTests {
    /// `GET /api/me` of a paid reader, with the caps the editors count against.
    static let me = """
        {"user": {"id": 7, "email": "reader@example.invalid", "name": "Local Developer", "picture": null},
         "plan": "pro", "credits_remaining": 300, "period_end": "2027-01-01T00:00:00Z", "chat_min_credits": 5,
         "pack_checkout_available": false, "auto_convert": true, "default_view": "markdown", "console": false,
         "limits": {"upload_max_bytes": 134217728, "accepted_media_types": ["application/pdf", "image/png", "image/jpeg", "text/markdown"],
                    "markdown_media_types": ["text/markdown"], "attachment_max_bytes": 20971520, "attachments_per_message": 8,
                    "attachment_extensions": [".png", ".jpg", ".pdf", ".txt"], "selection_max_chars": 20000, "trash_retention_days": 30,
                    "prompt_max_chars": 20000, "instructions_max_chars": 4000, "memory_max_chars": 500}}
        """

    /// `GET /api/me` of a reader with no name, as Sign in with Apple often leaves one.
    static let meWithoutName = me.replacingOccurrences(of: #""name": "Local Developer""#, with: #""name": null"#)

    /// One of the reader's own skills, `name` its name: a name that breaks the rule shows the
    /// rule's red line under it.
    static func ownSkill(named name: String) throws -> Skill {
        try APIClient.decoder.decode(Skill.self, from: Data(#"{"name": "\#(name)", "description": "", "argument_hint": "", "body": "Summarize.", "user_invocable": true, "model_invocable": true, "builtin": false, "modified": false, "default": null, "document_only": false}"#.utf8))
    }

    /// One of the reader's own subagents, `name` its name, as `ownSkill(named:)`.
    static func ownSubagent(named name: String) throws -> Subagent {
        try APIClient.decoder.decode(Subagent.self, from: Data(#"{"name": "\#(name)", "description": "", "model": null, "writes": false, "tools": ["view_page"], "prompt": "Summarize.", "builtin": false, "modified": false, "default": null, "document_only": false}"#.utf8))
    }

    static let models = """
        {"data": [{"id": "model-a", "name": "Model A", "efforts": null}, {"id": "model-b", "name": "Model B", "efforts": ["low", "medium"]}],
         "default": "model-a"}
        """

    static let memoryFile = """
        {"text": "# Notes\\n- The reader writes in Traditional Chinese.\\n- Units are SI.\\n", "max_chars": 8000}
        """

    static let context = """
        {"parts": [{"kind": "prompt", "text": "You are the agent.", "chars": 18, "own": false},
                   {"kind": "instructions", "text": "Be brief.", "chars": 9},
                   {"kind": "memory", "text": "- Use SI units", "chars": 14, "count": 3, "paused": false}],
         "turn": {"text": "<context>…</context>", "chars": 20}}
        """

    /// The shared agents with the chat agent's five prompt tokens, as the API lists them
    /// (chat.py `PROMPT_TOKENS`): its prompt sheet shows the tokens wrapping.
    static let agents = SettingsTests.agents.replacingOccurrences(
        of: #""prompt_tokens": ["{document_path}", "{page_count}"]"#,
        with: #""prompt_tokens": ["{document_path}", "{page_count}", "{bbox_format}", "{parse_model}", "{network}"]"#
    )

    /// The reads the panes may send, and nothing else.
    static let reads: Set<String> = [
        "GET /api/me", "GET /api/billing", "GET /api/sandbox", "GET /api/agents", "GET /api/agents/chat/models",
        "GET /api/memories", "GET /api/skills", "GET /api/subagents", "GET /api/keys",
        "GET /api/agents/chat/memory-file", "GET /api/agents/chat/context",
    ]

    /// An app signed in on a stub that answers the settings' reads, `me` for the account, and
    /// the requests it saw.
    @MainActor static func app(me: String = SettingsScreenTests.me) -> (AppModel, Locked<[String]>) {
        let seen = Locked<[String]>([])
        let (session, config) = StubURLProtocol.session { request, _ in
            let route = "\(request.httpMethod ?? "") \(request.url!.path())"
            seen.withLock { $0.append(route) }
            switch route {
            case "GET /api/me": return .json(me)
            case "GET /api/billing": return .json(SettingsTests.billing)
            case "GET /api/sandbox": return .json(SettingsTests.sandbox)
            case "GET /api/agents": return .json(agents)
            case "GET /api/agents/chat/models": return .json(models)
            case "GET /api/memories": return .json(SettingsTests.memories)
            case "GET /api/skills": return .json(SettingsTests.skills)
            case "GET /api/subagents": return .json(SettingsTests.subagents)
            case "GET /api/keys": return .json(SettingsTests.keys)
            case "GET /api/agents/chat/memory-file": return .json(memoryFile)
            case "GET /api/agents/chat/context": return .json(context)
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
        return (app, seen)
    }

    /// Every request was one of the settings' reads: no purchase route, no key minted.
    static func expectOnlyReads(_ seen: Locked<[String]>) {
        let routes = seen.withLock { $0 }
        #expect(!routes.isEmpty)
        #expect(Set(routes).isSubset(of: reads), "unexpected: \(Set(routes).subtracting(reads))")
        #expect(!routes.contains { $0.contains("/api/billing/") })
        #expect(!routes.contains("POST /api/keys"))
    }

    @Test @MainActor func generalPreferencesAccountAndMCP() async throws {
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            let (app, seen) = Self.app()
            // Signed in, the account not read yet: Theme waits for it and says so.
            try await ScreenTests.show("settings-general-loading\(suffix)", SettingsGeneralPane(), app: app, size: CGSize(width: 680, height: 360), dark: dark) { true }
            await app.loadMe()
            let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
            try await ScreenTests.show("settings-general\(suffix)", SettingsGeneralPane(), app: app, size: CGSize(width: 680, height: 330), dark: dark) { true }
            try await ScreenTests.show("settings-preferences\(suffix)", SettingsPreferencesPane(model: store.preferences), app: app, size: CGSize(width: 680, height: 280), dark: dark) {
                store.preferences.autoConvert != nil
            }
            #expect(store.preferences.defaultView == "markdown")
            try await ScreenTests.show("settings-account\(suffix)", SettingsAccountPane(), app: app, size: CGSize(width: 680, height: 480), dark: dark) { app.me != nil }
            // No name: the address once, as the name's line.
            let (nameless, _) = Self.app(me: Self.meWithoutName)
            await nameless.loadMe()
            #expect(nameless.me?.user.name == nil)
            try await ScreenTests.show("settings-account-no-name\(suffix)", SettingsAccountPane(), app: nameless, size: CGSize(width: 680, height: 480), dark: dark) { nameless.me != nil }
            try await ScreenTests.show("settings-mcp\(suffix)", SettingsMCPPane(), app: app, size: CGSize(width: 680, height: 400), dark: dark) { true }
            Self.expectOnlyReads(seen)
        }
    }

    @Test @MainActor func usage() async throws {
        for dark in [false, true] {
            let (app, seen) = Self.app()
            await app.loadMe()
            let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
            try await ScreenTests.show("settings-usage\(dark ? "-dark" : "")", SettingsUsagePane(model: store.usage), app: app, size: CGSize(width: 680, height: 1040), dark: dark) {
                store.usage.lastUpdated != nil && store.usage.sandbox != nil
            }
            #expect(store.usage.billingError == nil)
            #expect(store.usage.creditsLeft == 0)
            Self.expectOnlyReads(seen)
            // The facts and nothing on sale: the two reads alone.
            #expect(Set(seen.withLock { $0 }).subtracting(["GET /api/me"]) == ["GET /api/billing", "GET /api/sandbox"])
        }
    }

    @Test @MainActor func keys() async throws {
        for dark in [false, true] {
            let (app, seen) = Self.app()
            await app.loadMe()
            let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
            try await ScreenTests.show("settings-keys\(dark ? "-dark" : "")", SettingsKeysPane(model: store.keys), app: app, size: CGSize(width: 680, height: 420), dark: dark) {
                store.keys.hasLoaded
            }
            #expect(store.keys.keys.map(\.name) == ["laptop"])
            Self.expectOnlyReads(seen)
        }
    }

    /// Parse and Chat each laid out tall enough to show every group.
    @Test @MainActor func agent() async throws {
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            let (app, seen) = Self.app()
            await app.loadMe()
            let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
            try await ScreenTests.show("settings-agent-parse\(suffix)", SettingsAgentPane(store: store), app: app, size: CGSize(width: 680, height: 900), dark: dark) {
                store.agents.agent("check") != nil
            }
            #expect(store.agents.tabs.map(\.name) == ["parse", "chat"])
            // A window is no taller than the screen: Chat's lower groups are drawn on their own.
            try await ScreenTests.show("settings-agent-chat\(suffix)", SettingsAgentPane(store: store, tab: "chat"), app: app, size: CGSize(width: 680, height: 1300), dark: dark) {
                store.agents.memoryFile != nil && store.memories.hasLoaded && !store.extensions.subagents.isEmpty && !store.agents.models.isEmpty
            }
            let lower = Form {
                SettingsMemoryFileSection(model: store.agents)
                SettingsToolsSection(tools: store.agents.agent("chat")?.tools ?? [])
                SettingsExtensionsSections(model: store.extensions, agents: store.agents, promptMaxChars: app.me?.limits.promptMaxChars)
            }
            .formStyle(.grouped)
            try await ScreenTests.show("settings-agent-chat-lower\(suffix)", lower, app: app, size: CGSize(width: 680, height: 920), dark: dark) {
                store.agents.memoryFile != nil
            }
            // A stored model the catalog lacks would be listed first; this one names none.
            #expect(store.agents.currentModel == "model-a")
            #expect(store.memories.shown.map(\.id) == [2, 3, 1])
            Self.expectOnlyReads(seen)
        }
    }

    /// The sheets the Agent tab and the Account tab open, and the AI notice the main window
    /// asks with, laid out on their own, light and dark.
    @Test @MainActor func editors() async throws {
        let (app, seen) = Self.app()
        await app.loadMe()
        let store = SettingsStore(api: app.api, caches: app.caches, userID: 7)
        await store.agents.load()
        await store.memories.load()
        await store.extensions.load()
        await store.usage.load()
        let limits = app.me?.limits
        let packs = try #require(store.usage.billing?.packs)
        let term = try #require(store.memories.memories.first { $0.id == 2 })
        let skill = try #require(store.extensions.skills.first)
        let ownSkill = try #require(store.extensions.skills.first { !$0.builtin })
        let misnamed = try Self.ownSkill(named: "Summarize Pages")
        let misnamedSubagent = try Self.ownSubagent(named: "Summarize Pages")
        let subagent = try #require(store.extensions.subagents.first)
        #expect(store.agents.agent("chat")?.promptTokens.count == 5)
        // Four live packs bought this year; the eight before them were bought a year earlier
        // and have run out, as an inactive paid pack has.
        let items = (1...12).map { month in
            let day = String(format: "%02d", 13 - month)
            let bought = month <= 4 ? 2026 : 2025
            return #"{"id": "p\#(month)", "credits": 500, "spent": \#(month * 20), "remaining": \#(500 - month * 20), "status": "paid", "active": \#(month <= 4), "purchased_at": "\#(bought)-\#(day)-02T10:00:00Z", "expires_at": "\#(bought + 1)-\#(day)-01T00:00:00Z"}"#
        }
        let many = try APIClient.decoder.decode(BillingAnswer.Packs.self, from: Data(#"{"remaining": 1800, "expires_at": null, "items": [\#(items.joined(separator: ", "))]}"#.utf8))
        var readOnly = subagent
        readOnly.writes = false
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            try await ScreenTests.show("settings-prompt\(suffix)", SettingsPromptSheet(model: store.agents, agentName: "parse", maxChars: limits?.promptMaxChars), app: app, size: CGSize(width: 640, height: 520), dark: dark) { true }
            try await ScreenTests.show("settings-prompt-chat\(suffix)", SettingsPromptSheet(model: store.agents, agentName: "chat", maxChars: limits?.promptMaxChars), app: app, size: CGSize(width: 640, height: 546), dark: dark) { true }
            try await ScreenTests.show("settings-context\(suffix)", SettingsContextSheet(model: store.agents), app: app, size: CGSize(width: 560, height: 350), dark: dark) {
                store.agents.context != nil
            }
            try await ScreenTests.show("settings-memory-editor\(suffix)", SettingsMemoryEditor(model: store.memories, editing: .existing(term), maxChars: limits?.memoryMaxChars), app: app, size: CGSize(width: 480, height: 390), dark: dark) { true }
            try await ScreenTests.show("settings-skill-editor\(suffix)", SettingsSkillEditor(model: store.extensions, skill: skill, maxChars: limits?.promptMaxChars), app: app, size: CGSize(width: 560, height: 690), dark: dark) { true }
            // A refused save: its line in the foot, over the buttons, where a scrolled form
            // cannot hide it. The editors' error is their own state: the foot is drawn alone.
            let refusal = SettingsEditorFoot(
                builtin: true, isNew: false, isDefault: false, deleteTitle: "settings.skill.delete", canSave: true,
                error: "A skill or subagent of yours already has this name, and two of them cannot share one. Choose another name, then save again.",
                restore: {}, delete: {}, save: {}
            )
            try await ScreenTests.show("settings-editor-foot-error\(suffix)", refusal.frame(width: 560), app: app, size: CGSize(width: 560, height: 120), dark: dark) { true }
            // The reader's own: *Custom* beside the title, Delete in the foot.
            try await ScreenTests.show("settings-skill-editor-custom\(suffix)", SettingsSkillEditor(model: store.extensions, skill: ownSkill, maxChars: limits?.promptMaxChars), app: app, size: CGSize(width: 560, height: 690), dark: dark) { true }
            // A name that breaks the rule: its red line under the name, and the form, under its
            // cap, still whole.
            try await ScreenTests.show("settings-skill-editor-name-rule\(suffix)", SettingsSkillEditor(model: store.extensions, skill: misnamed, maxChars: limits?.promptMaxChars), app: app, size: CGSize(width: 560, height: 735), dark: dark) { true }
            try await ScreenTests.show("settings-subagent-editor\(suffix)", SettingsSubagentEditor(model: store.extensions, agents: store.agents, subagent: subagent, maxChars: limits?.promptMaxChars), app: app, size: CGSize(width: 560, height: 680), dark: dark) { true }
            try await ScreenTests.show("settings-subagent-editor-name-rule\(suffix)", SettingsSubagentEditor(model: store.extensions, agents: store.agents, subagent: misnamedSubagent, maxChars: limits?.promptMaxChars), app: app, size: CGSize(width: 560, height: 680), dark: dark) { true }
            try await ScreenTests.show("settings-delete-account\(suffix)", SettingsDeleteAccountSheet(), app: app, size: CGSize(width: 460, height: 360), dark: dark) { true }
            try await ScreenTests.show("ai-consent\(suffix)", AIConsentSheet {}, app: app, size: CGSize(width: 460, height: 380), dark: dark) { true }
            try await ScreenTests.show("settings-notices\(suffix)", SettingsNoticesSheet(), app: app, size: CGSize(width: 680, height: 560), dark: dark) { true }
            try await ScreenTests.show("settings-packs\(suffix)", SettingsPacksSheet(packs: packs), app: app, size: CGSize(width: 620, height: 300), dark: dark) { true }
            // A long list scrolls inside the sheet, which grows no taller than its cap.
            try await ScreenTests.show("settings-packs-many\(suffix)", SettingsPacksSheet(packs: many), app: app, size: CGSize(width: 620, height: 300), dark: dark) { true }
            // Read only: the editor's *view only* note and bash greyed out with its own note.
            try await ScreenTests.show("settings-subagent-editor-read-only\(suffix)", SettingsSubagentEditor(model: store.extensions, agents: store.agents, subagent: readOnly, maxChars: limits?.promptMaxChars), app: app, size: CGSize(width: 560, height: 680), dark: dark) { true }
        }
        Self.expectOnlyReads(seen)
    }

    /// The notices are the Mac app's own: SwiftMath, iosMath and SwiftMath's math fonts under
    /// their two licences, each with its licence text, and nothing of the web app's or the iOS
    /// app's. Sections are named by package or licence alone: the app's own words are the
    /// catalog's.
    @Test @MainActor func noticesAreTheMacApps() {
        let sections = SettingsNoticesSheet.sections
        #expect(sections.map(\.title) == ["SwiftMath 1.8.0", "iosMath", "SIL Open Font License 1.1", "GUST Font License"])
        #expect(sections.allSatisfy { $0.text.contains("Permission") || $0.text.contains("GUST Font License") })
        for section in sections {
            #expect(!["apps/", "docs/", "pdfjs"].contains { section.text.contains($0) }, "\(section.title)")
        }
    }

    /// Mounts the Settings window in a window of its own until `ready`, and a little after
    /// for its reads to start, without a PNG: a test window is not a Settings scene, whose
    /// tabs are its toolbar's buttons, and draws them as the app never does (docs/mac.md
    /// § Tests). Its panes are drawn on their own.
    @MainActor static func mount(_ app: AppModel, until ready: () -> Bool) async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 680, height: 400), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentViewController = NSHostingController(rootView: SettingsWindow().environment(app))
        window.orderFrontRegardless()
        defer { window.close() }
        for _ in 0..<100 where !ready() {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(ready())
        try await Task.sleep(for: .milliseconds(500))
    }

    /// The window on the account menu's *Usage*: the request is taken and cleared, and the
    /// Usage pane reads the billing.
    @Test @MainActor func theWindowOpensOnTheRequestedTab() async throws {
        let (app, seen) = Self.app()
        await app.loadMe()
        SettingsTab.requested = .usage
        try await Self.mount(app) {
            SettingsTab.requested == nil && seen.withLock { $0.contains("GET /api/billing") }
        }
        #expect(SettingsTab.requested == nil)
        Self.expectOnlyReads(seen)
    }

    /// Signed out, the window makes no store and reads nothing; General says why Theme is
    /// disabled.
    @Test @MainActor func signedOutSendsNothing() async throws {
        let (app, seen) = Self.app()
        await app.signOut()
        try await Self.mount(app) { true }
        #expect(seen.withLock { $0.allSatisfy { !$0.hasPrefix("GET") } })
        for dark in [false, true] {
            try await ScreenTests.show("settings-signed-out\(dark ? "-dark" : "")", SettingsGeneralPane(), app: app, size: CGSize(width: 680, height: 360), dark: dark) { true }
        }
    }
}
