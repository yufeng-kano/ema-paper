import Foundation
import Testing
@testable import EmaPaper

/// The settings (docs/ios-settings.md § Tests): the real shapes decode, saves send what
/// they change and are put back when refused, a key's plaintext shows once, and the Usage
/// section reads no purchase route.
@Suite struct SettingsTests {
    // MARK: Fixtures, as docs/api.md and the routes answer them

    static let billing = """
        {"plan": {"id": "pro", "name": "pro", "credits": 5000, "storage_bytes": 10737418240, "sandbox": true, "max_jobs": 4},
         "subscription": {"status": "active", "plan_id": "pro", "period_start": "2026-12-01T00:00:00Z",
                          "period_end": "2027-01-01T00:00:00Z", "cancel_at_period_end": true},
         "period": {"start": "2026-12-01T00:00:00Z", "end": "2027-01-01T00:00:00Z", "granted": 5000, "spent": 5200,
                    "remaining": -200, "source": "subscription"},
         "packs": {"remaining": 300, "expires_at": "2027-03-01T00:00:00.123456Z", "items": [
           {"id": "redeem-4", "pack_id": "code", "credits": 500, "spent": 200, "remaining": 300, "status": "paid",
            "active": true, "purchased_at": "2026-12-02T10:00:00.5Z", "expires_at": "2027-03-01T00:00:00.123456Z", "source": "code"},
           {"id": "pk_1", "pack_id": "pack-1000", "credits": 1000, "spent": 0, "remaining": 1000, "status": "refunded",
            "active": false, "purchased_at": "2026-11-02T10:00:00Z", "expires_at": "2027-02-01T00:00:00Z", "source": "pay"}]},
         "plan_grant": {"plan_id": "pro", "days_banked": 30, "period_start": null, "period_end": null},
         "credits_available": 300,
         "rates": {"parse_per_page": 1, "web_search_per_call": null,
                   "chat": {"model-b": {"input": 0.3, "cache_read": 0.03, "cache_write": 0.375, "output": 1.5},
                            "model-a": {"input": 1.5, "cache_read": 0.15, "cache_write": 1.875, "output": 7.5}}},
         "checkout_available": true, "pack_checkout_available": true, "pay_reachable": false}
        """

    static let sandbox = """
        {"state": "running", "last_used_at": "2026-12-09T08:00:00.000001Z", "granted": true,
         "workspace": {"bytes": 3000, "quota_bytes": 10000, "files_bytes": 2000, "trash_bytes": 0, "history_bytes": 1000}}
        """

    static let agents = """
        {"agents": [
          {"name": "parse", "input": "document", "output": "markdown", "default_prompt": "Transcribe page {page}.",
           "prompt_tokens": ["{page}", "{bbox_format}", "{bbox_instructions}"], "tools": [],
           "settings": {"model": "vision-1", "prompt": null, "effort": "medium", "instructions": null, "answer_language": null,
                        "translate_language": null, "memory_auto": true, "memory_paused": false, "idle_compact": true,
                        "fallback_model": null, "auto_fallback": false, "auto_check": true, "auto_convert": false},
           "bbox": {"family": "gemini", "format": "yxyx_norm1000"}},
          {"name": "chat", "input": "document", "output": "edits", "default_prompt": "You are the agent.",
           "prompt_tokens": ["{document_path}", "{page_count}"], "tools": ["view_page", "str_replace_based_edit_tool", "memory"],
           "settings": {"model": null, "prompt": null, "effort": "medium", "instructions": "Be brief.", "answer_language": "zh-TW",
                        "translate_language": null, "memory_auto": true, "memory_paused": false, "idle_compact": true,
                        "fallback_model": null, "auto_fallback": false, "auto_check": true, "auto_convert": false},
           "bbox": {"family": "gemini", "format": "yxyx_norm1000"}},
          {"name": "check", "input": "markdown", "output": "edits", "default_prompt": "Check it.", "prompt_tokens": [], "tools": [],
           "settings": {"model": "vision-1", "prompt": null, "effort": "low", "instructions": null, "answer_language": null,
                        "translate_language": null, "memory_auto": true, "memory_paused": false, "idle_compact": true,
                        "fallback_model": null, "auto_fallback": false, "auto_check": true, "auto_convert": false},
           "bbox": {"family": "gemini", "format": "yxyx_norm1000"}}]}
        """

    /// A `PUT …/settings` answer: the stored settings, flat, plus the bbox.
    static func stored(_ overrides: String = "") -> String {
        """
        {"model": null, "prompt": null, "effort": "medium", "instructions": "Be brief.", "answer_language": "zh-TW",
         "translate_language": null, "memory_auto": true, "memory_paused": false, "idle_compact": true,
         "fallback_model": null, "auto_fallback": false, "auto_check": true, "auto_convert": false\(overrides),
         "bbox": {"family": "gemini", "format": "yxyx_norm1000"}}
        """
    }

    static let memories = """
        {"memories": [
          {"id": 1, "kind": "preference", "text": "Answer in **short** lines", "document_id": null, "document_name": null, "pinned": false,
           "conversation_id": 3, "conversation_title": "Tidy up", "source_ref": "toolu_1",
           "created_at": "2026-12-01T00:00:00Z", "updated_at": "2026-12-05T00:00:00Z"},
          {"id": 2, "kind": "term", "text": "attention = 注意力", "document_id": 34, "document_name": "iBOT.pdf", "pinned": false,
           "conversation_id": null, "conversation_title": null, "source_ref": null,
           "created_at": "2026-12-01T00:00:00Z", "updated_at": "2026-12-02T00:00:00Z"},
          {"id": 3, "kind": "preference", "text": "Use SI units", "document_id": null, "document_name": null, "pinned": true,
           "conversation_id": null, "conversation_title": null, "source_ref": null,
           "created_at": "2026-12-01T00:00:00Z", "updated_at": "2026-12-01T00:00:00Z"}]}
        """

    static let skills = """
        {"skills": [
          {"name": "translate", "description": "Translate a passage", "argument_hint": "[lang]", "body": "Translate $ARGUMENTS",
           "user_invocable": true, "model_invocable": false, "builtin": true, "modified": true,
           "default": {"description": "Translate a passage", "argument_hint": "[lang]", "body": "Translate.",
                       "user_invocable": true, "model_invocable": true}, "document_only": true},
          {"name": "summarize", "description": "", "argument_hint": "", "body": "Summarize.", "user_invocable": true,
           "model_invocable": true, "builtin": false, "modified": false, "default": null, "document_only": false}]}
        """

    static let subagents = """
        {"subagents": [
          {"name": "translator", "description": "Translates", "model": null, "writes": true,
           "tools": ["view_page", "str_replace_based_edit_tool"], "prompt": "Translate.", "builtin": true, "modified": false,
           "default": {"description": "Translates", "model": null, "writes": true, "tools": ["view_page", "str_replace_based_edit_tool"],
                       "prompt": "Translate."}, "document_only": true}]}
        """

    static let keys = """
        {"keys": [{"id": 9, "name": "laptop", "prefix": "sr_ab12", "created_at": "2026-12-01T00:00:00.000001Z", "last_used_at": null}]}
        """

    // MARK: Helpers

    /// A settings API on a stub whose requests are recorded with their bodies.
    static func api(_ handler: @escaping StubURLProtocol.Handler) -> (SettingsAPI, Locked<[(String, String, Data)]>) {
        let seen = Locked<[(String, String, Data)]>([])
        let (session, config) = StubURLProtocol.session { request, body in
            seen.withLock { $0.append((request.httpMethod ?? "", request.url!.path(), body)) }
            return handler(request, body)
        }
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        return (SettingsAPI(api: APIClient(config: config, session: session, tokens: tokens)), seen)
    }

    static func json(_ data: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    static func caches() -> AccountCaches {
        let root = FileManager.default.temporaryDirectory.appending(path: "settings-tests-\(UUID().uuidString)")
        return AccountCaches(cachesRoot: root.appending(path: "caches"), originalsRoot: root.appending(path: "originals"))
    }

    static func error(_ type: String, status: Int = 400) -> StubURLProtocol.Answer {
        .json(#"{"error": {"type": "\#(type)", "message": "refused"}}"#, status: status)
    }

    // MARK: Shapes

    @Test func theRealShapesDecode() throws {
        let decoder = APIClient.decoder
        let billing = try decoder.decode(BillingAnswer.self, from: Data(Self.billing.utf8))
        #expect(billing.plan.storageBytes == 10_737_418_240)
        #expect(billing.subscription?.cancelAtPeriodEnd == true)
        #expect(billing.period.remaining == -200)
        #expect(billing.packs.items.map(\.id) == ["redeem-4", "pk_1"])
        #expect(billing.packs.items[0].expiresAt != nil)
        #expect(billing.planGrant?.daysBanked == 30)
        #expect(billing.rates.webSearchPerCall == nil)
        #expect(billing.payReachable == false)

        let sandbox = try decoder.decode(SandboxAnswer.self, from: Data(Self.sandbox.utf8))
        #expect(sandbox.workspace.historyBytes == 1000)

        let agents = try decoder.decode(AgentsAnswer.self, from: Data(Self.agents.utf8))
        #expect(agents.agents.map(\.name) == ["parse", "chat", "check"])
        #expect(agents.agents[1].settings.answerLanguage == "zh-TW")
        #expect(agents.agents[0].bbox?.format == "yxyx_norm1000")

        let memories = try decoder.decode(MemoriesAnswer.self, from: Data(Self.memories.utf8))
        #expect(memories.memories[1].documentName == "iBOT.pdf")

        let skills = try decoder.decode(SkillsAnswer.self, from: Data(Self.skills.utf8))
        #expect(skills.skills[0].default?.modelInvocable == true)
        #expect(skills.skills[1].default == nil)

        let subagents = try decoder.decode(SubagentsAnswer.self, from: Data(Self.subagents.utf8))
        #expect(subagents.subagents[0].model == nil)

        let keys = try decoder.decode(APIKeysAnswer.self, from: Data(Self.keys.utf8))
        #expect(keys.keys.first?.lastUsedAt == nil)
    }

    // MARK: Usage

    @Test @MainActor func usageReadsTheFactsAndNoPurchaseRoute() async throws {
        let (api, seen) = Self.api { request, _ in
            switch request.url!.path() {
            case "/api/billing": .json(Self.billing)
            case "/api/sandbox": .json(Self.sandbox)
            default: .json("{}", status: 404)
            }
        }
        let caches = Self.caches()
        let model = UsageModel(api: api, cache: SettingsCache(caches: caches, userID: 7))
        await model.load()
        let paths = Set(seen.withLock { $0.map { $0.1 } })
        #expect(paths == ["/api/billing", "/api/sandbox"])
        // An overdrawn period reads full and nothing left, never a negative balance.
        #expect(model.creditsUsed == 1)
        #expect(model.creditsLeft == 0)
        #expect(model.storageUsed == 0.3)
        #expect(model.showsExtraCredits)
        #expect(model.chatRates.map { $0.model } == ["model-a", "model-b"])

        // The next opening shows the kept answers at once; another account's never.
        let again = UsageModel(api: api, cache: SettingsCache(caches: caches, userID: 7))
        #expect(again.billing == model.billing)
        #expect(again.sandbox == model.sandbox)
        let other = UsageModel(api: api, cache: SettingsCache(caches: caches, userID: 8))
        #expect(other.billing == nil)
    }

    @Test @MainActor func aFreeReaderWithNoPackSeesNoExtraCredits() async throws {
        let free = Self.billing
            .replacingOccurrences(of: #""id": "pro", "name": "pro""#, with: #""id": "free", "name": "free""#)
            .replacingOccurrences(of: #"{"remaining": 300, "expires_at": "2027-03-01T00:00:00.123456Z", "items": ["#, with: #"{"remaining": 0, "expires_at": null, "items": [], "unused": ["#)
        let (api, _) = Self.api { request, _ in
            request.url!.path() == "/api/billing" ? .json(free) : .json(Self.sandbox)
        }
        let model = UsageModel(api: api, cache: SettingsCache(caches: Self.caches(), userID: nil))
        await model.load()
        #expect(model.billing?.plan.isFree == true)
        #expect(!model.showsExtraCredits)
    }

    // MARK: Agent settings

    @MainActor static func agentsModel(agents: String = SettingsTests.agents, put: @escaping @Sendable (Data) -> StubURLProtocol.Answer) async -> (AgentSettingsModel, Locked<[(String, String, Data)]>) {
        let (api, seen) = Self.api { request, body in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/api/agents"): return .json(agents)
            case ("GET", "/api/agents/chat/models"): return .json(#"{"data": [{"id": "m-1", "name": "Model One", "efforts": null}], "default": "m-1"}"#)
            case ("PUT", _): return put(body)
            default: return .json("{}", status: 404)
            }
        }
        let model = AgentSettingsModel(api: api, cache: SettingsCache(caches: Self.caches(), userID: nil))
        await model.load()
        return (model, seen)
    }

    @Test @MainActor func aSwitchSavesThatFieldAloneAndTakesTheStoredAnswer() async throws {
        // The stored answer says idle compaction is off.
        let (model, seen) = await Self.agentsModel { _ in
            .json(Self.stored().replacingOccurrences(of: #""idle_compact": true"#, with: #""idle_compact": false"#))
        }
        await model.setBool("chat", "idle_compact", false, \.idleCompact)
        let put = try #require(seen.withLock { $0.last { $0.0 == "PUT" } })
        #expect(put.1 == "/api/agents/chat/settings")
        #expect(Self.json(put.2) == .object(["idle_compact": .bool(false)]))
        #expect(model.agent("chat")?.settings.idleCompact == false)
        #expect(model.error == nil)
    }

    @Test @MainActor func aRefusedSaveIsPutBack() async {
        let (model, _) = await Self.agentsModel { _ in Self.error("invalid_request") }
        await model.setBool("chat", "idle_compact", false, \.idleCompact)
        #expect(model.agent("chat")?.settings.idleCompact == true)
        #expect(model.error == "refused")

        await model.setModel("m-1")
        #expect(model.agent("chat")?.settings.model == nil)
        #expect(model.currentModel == "m-1")  // the catalog's default, still
    }

    @Test @MainActor func theInstructionsSendTheTextOnlyWhenItChanged() async throws {
        let (model, seen) = await Self.agentsModel { _ in .json(Self.stored()) }

        // Only a language changed: the instructions are not sent.
        await model.saveInstructions("chat", text: "Be brief.", answerLanguage: "en", translateLanguage: nil)
        var put = try #require(seen.withLock { $0.last { $0.0 == "PUT" } })
        #expect(Self.json(put.2) == .object(["answer_language": .string("en"), "translate_language": .null]))

        // Emptied, the instructions are null.
        await model.saveInstructions("chat", text: "  ", answerLanguage: "zh-TW", translateLanguage: nil)
        put = try #require(seen.withLock { $0.last { $0.0 == "PUT" } })
        #expect(Self.json(put.2)?["instructions"] == .null)

        // The check agent takes no languages.
        await model.saveInstructions("check", text: "Bold vectors.", answerLanguage: "en", translateLanguage: "ja")
        put = try #require(seen.withLock { $0.last { $0.0 == "PUT" } })
        #expect(put.1 == "/api/agents/check/settings")
        #expect(Self.json(put.2) == .object(["instructions": .string("Bold vectors.")]))
    }

    @Test @MainActor func aPromptEqualToTheDefaultIsStoredAsNull() async throws {
        let (model, seen) = await Self.agentsModel { _ in .json(Self.stored()) }
        await model.savePrompt("chat", "You are the agent.\n")
        let put = try #require(seen.withLock { $0.last { $0.0 == "PUT" } })
        #expect(Self.json(put.2) == .object(["prompt": .null]))
    }

    @Test @MainActor func aStoredModelTheCatalogDropsIsStillTheCurrentOne() async {
        let dropped = Self.agents.replacingOccurrences(
            of: #""model": null, "prompt": null, "effort": "medium", "instructions": "Be brief.""#,
            with: #""model": "gone-1", "prompt": null, "effort": "medium", "instructions": "Be brief.""#
        )
        let (model, _) = await Self.agentsModel(agents: dropped) { _ in .json(Self.stored()) }
        #expect(model.currentModel == "gone-1")
        #expect(model.modelChoices.map(\.id) == ["gone-1", "m-1"])

        // With none saved, the catalog's default is the current one, and listed once.
        let (fresh, _) = await Self.agentsModel { _ in .json(Self.stored()) }
        #expect(fresh.currentModel == "m-1")
        #expect(fresh.modelChoices.map(\.id) == ["m-1"])
    }

    // MARK: Memories

    @Test @MainActor func memoriesAreOrderedFilteredAndARefusedPinIsPutBack() async throws {
        let (api, _) = Self.api { request, _ in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/api/memories"): .json(Self.memories)
            case ("PUT", "/api/memories/1"): Self.error("invalid_request")
            default: .json("{}", status: 404)
            }
        }
        let model = MemoriesModel(api: api, cache: SettingsCache(caches: Self.caches(), userID: nil))
        await model.load()
        // By kind (terms first), then pinned first, then the most recently changed.
        #expect(model.shown.map(\.id) == [2, 3, 1])
        model.filter = "preference"
        #expect(model.shown.map(\.id) == [3, 1])
        model.search = "units"
        #expect(model.shown.map(\.id) == [3])
        #expect(model.count(of: nil) == 3)
        #expect(model.count(of: "term") == 1)

        await model.setPinned(1, true)
        #expect(model.memories.first { $0.id == 1 }?.pinned == false)
        #expect(model.error == "refused")
    }

    @Test @MainActor func widenedMemoryIsSentWithANullDocument() async throws {
        let edited = #"{"id": 2, "kind": "term", "text": "attention = 注意力", "document_id": null, "document_name": null, "pinned": false, "conversation_id": null, "conversation_title": null, "source_ref": null, "created_at": "2026-12-01T00:00:00Z", "updated_at": "2026-12-09T00:00:00Z"}"#
        let (api, seen) = Self.api { request, _ in
            request.httpMethod == "GET" ? .json(Self.memories) : .json(edited)
        }
        let model = MemoriesModel(api: api, cache: SettingsCache(caches: Self.caches(), userID: nil))
        await model.load()
        #expect(await model.edit(2, kind: "term", text: "attention = 注意力", everyDocument: true))
        let put = try #require(seen.withLock { $0.last { $0.0 == "PUT" } })
        #expect(Self.json(put.2)?["document_id"] == .null)
        #expect(model.memories.first { $0.id == 2 }?.documentID == nil)
    }

    // MARK: Skills and subagents

    @Test func skillNamesAndSubagentToolsFollowTheAPIsRules() {
        #expect(ExtensionsModel.isValidName("fix-math"))
        #expect(ExtensionsModel.isValidName("a"))
        #expect(!ExtensionsModel.isValidName("-lead"))
        #expect(!ExtensionsModel.isValidName("Upper"))
        #expect(!ExtensionsModel.isValidName(String(repeating: "a", count: 65)))
        // In the API's order, and bash only with writes.
        #expect(ExtensionsModel.canonicalTools(["bash", "view_figure", "view_page"], writes: false) == ["view_page", "view_figure"])
        #expect(ExtensionsModel.canonicalTools(["bash", "view_page"], writes: true) == ["view_page", "bash"])
    }

    @Test @MainActor func aRefusedSkillToggleIsPutBack() async {
        let (api, seen) = Self.api { request, _ in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/api/skills"): .json(Self.skills)
            case ("GET", "/api/subagents"): .json(Self.subagents)
            default: Self.error("invalid_request")
            }
        }
        let model = ExtensionsModel(api: api, cache: SettingsCache(caches: Self.caches(), userID: nil))
        await model.load()
        await model.setSkill("translate", "model_invocable", true, \.modelInvocable)
        #expect(model.skills.first?.modelInvocable == false)
        let put = seen.withLock { $0.last { $0.0 == "PUT" } }
        #expect(put?.1 == "/api/skills/translate")
        #expect(put.flatMap { Self.json($0.2) } == .object(["model_invocable": .bool(true)]))
    }

    @Test @MainActor func aSubagentWithoutWritesNeverSendsBash() async throws {
        let (api, seen) = Self.api { request, _ in
            request.httpMethod == "GET" ? .json(Self.subagents) : .json("{}", status: 201)
        }
        let model = ExtensionsModel(api: api, cache: SettingsCache(caches: Self.caches(), userID: nil))
        try await model.saveSubagent(original: nil, name: "reader", description: "", model: nil, writes: false, tools: ["bash", "view_page"], prompt: "Read.", builtin: false)
        let post = try #require(seen.withLock { $0.last { $0.0 == "POST" } })
        #expect(post.1 == "/api/subagents")
        #expect(Self.json(post.2)?["tools"] == .array([.string("view_page")]))
        #expect(Self.json(post.2)?["model"] == .null)
    }

    // MARK: API keys

    @Test @MainActor func aCreatedKeysPlaintextShowsOnceAndIsKeptNowhere() async throws {
        let plaintext = "sr_ab12_secret_value"
        let (api, _) = Self.api { request, _ in
            switch (request.httpMethod, request.url!.path()) {
            case ("POST", "/api/keys"):
                .json(#"{"id": 9, "name": "laptop", "prefix": "sr_ab12", "created_at": "2026-12-01T00:00:00Z", "key": "\#(plaintext)"}"#, status: 201)
            case ("GET", "/api/keys"): .json(Self.keys)
            case ("DELETE", "/api/keys/9"): .init(status: 204)
            default: .json("{}", status: 404)
            }
        }
        let caches = Self.caches()
        let store = SettingsStore(api: api.api, caches: caches, userID: 7)
        #expect(await store.keys.create(name: "  laptop "))
        #expect(store.keys.revealed?.key == plaintext)
        #expect(store.keys.keys.map(\.id) == [9])

        // Nothing on disk holds it.
        let files = FileManager.default.enumerator(at: caches.cachesRoot, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        for file in files {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            #expect(!text.contains(plaintext))
        }

        // Dismissed, it is gone; a reload never brings it back.
        store.keys.dismissReveal()
        #expect(store.keys.revealed == nil)
        await store.keys.load()
        #expect(store.keys.revealed == nil)

        // Revoking the key just revealed forgets it too.
        #expect(await store.keys.create(name: "laptop"))
        await store.keys.revoke(9)
        #expect(store.keys.revealed == nil)
        #expect(store.keys.keys.isEmpty)
    }

    @Test @MainActor func anEmptyKeyNameSendsNothing() async {
        let (api, seen) = Self.api { _, _ in .json(Self.keys) }
        let model = APIKeysModel(api: api)
        #expect(await model.create(name: "   ") == false)
        #expect(seen.withLock { $0.isEmpty })
    }

    // MARK: Preferences and the theme

    @Test @MainActor func aRefusedPreferenceIsPutBack() async throws {
        let (api, seen) = Self.api { request, _ in
            request.url!.path() == "/api/me/preferences"
                ? Self.error("invalid_request")
                : .json(Self.stored())
        }
        let me = try APIClient.decoder.decode(Me.self, from: Data(ScreenTests.me.utf8))
        let model = PreferencesModel(api: api)
        model.sync(from: me)
        #expect(model.autoConvert == true)
        #expect(model.defaultView == "markdown")

        #expect(await model.setDefaultView("original") == false)
        #expect(model.defaultView == "markdown")
        #expect(model.error == "refused")

        // The stored answer decides what shows.
        #expect(await model.setAutoConvert(false))
        #expect(model.autoConvert == false)
        let put = try #require(seen.withLock { $0.last { $0.1 == "/api/agents/parse/settings" } })
        #expect(Self.json(put.2) == .object(["auto_convert": .bool(false)]))
    }

    @Test @MainActor func theThemeIsKeptPerAccount() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let appearance = AppearanceSettings(defaults: defaults)
        #expect(appearance.theme(for: 7) == .system)
        appearance.setTheme(.dark, for: 7)
        #expect(appearance.theme(for: 7) == .dark)
        #expect(appearance.theme(for: 8) == .system)
        #expect(appearance.theme(for: nil) == .system)
        #expect(SettingsTheme.dark.colorScheme == .dark)
        #expect(SettingsTheme.system.colorScheme == nil)
    }

    @Test func aStoredMarginThatIsNoStepReadsAsStandard() {
        #expect(ReaderMargins(stored: "wide") == .wide)
        #expect(ReaderMargins(stored: "huge") == .standard)
        #expect(ReaderMargins(stored: nil) == .standard)
        #expect(ReaderMargins.allCases.map(\.rawValue) == ["none", "narrow", "standard", "wide", "widest"])
    }

    // MARK: Counting

    @Test func aCountIsTheTrimmedTextsCodePoints() {
        #expect(settingsLength("  ab \n") == 2)
        #expect(settingsLength("注意力") == 3)
        #expect(settingsLength("👍🏽") == 2)  // two code points, one character
        #expect(settingsNullable(" \n ") == .null)
        #expect(settingsNullable("x") == .string("x"))
    }
}
