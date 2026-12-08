import Foundation
import Testing
@testable import EmaPaper

private func json(_ text: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

@Suite struct LiveTurnTests {
    @Test func textToolsAndTheirResultsBuildTheTurn() {
        var turn = LiveTurn()
        turn.apply(event: "turn_start", data: json(#"{"kind": "message", "instructions": false, "memory_ids": [], "turn_id": "t1"}"#))
        turn.apply(event: "thinking", data: json(#"{"text": "hm", "turn_id": "t1"}"#))
        turn.apply(event: "text_delta", data: json(#"{"text": "I'll move ", "turn_id": "t1"}"#))
        turn.apply(event: "text_delta", data: json(#"{"text": "it.", "turn_id": "t1"}"#))
        turn.apply(event: "tool_use", data: json(#"{"id": "u1", "name": "move", "input": {"paths": ["a.pdf"], "to": "DL"}, "turn_id": "t1"}"#))
        #expect(turn.items.map(\.kind) == [
            .assistant(markdown: "I'll move it."),
            .tool(.init(name: "move", status: .pending, library: nil)),
        ])

        let record = #"{"type": "move", "moves": [{"item": {"kind": "file", "id": 34}, "from": null, "to": 12, "fromName": "a.pdf", "toName": "a.pdf"}]}"#
        turn.apply(event: "tool_result", data: json(#"{"id": "u1", "name": "move", "is_error": false, "output": "Moved.", "library": \#(record), "turn_id": "t1"}"#))
        turn.apply(event: "text_delta", data: json(#"{"text": "Done.", "turn_id": "t1"}"#))
        #expect(turn.items.map(\.kind) == [
            .assistant(markdown: "I'll move it."),
            .tool(.init(name: "move", status: .done, library: json(record))),
            .assistant(markdown: "Done."),
        ])
        #expect(!turn.hasEnded)
        turn.apply(event: "turn_done", data: json(#"{"turn_id": "t1"}"#))
        #expect(turn.hasEnded)
    }

    @Test func aRetryDropsWhatTheAbandonedAttemptStreamed() {
        var turn = LiveTurn()
        turn.apply(event: "text_delta", data: json(#"{"text": "First round.", "turn_id": "t1"}"#))
        turn.apply(event: "tool_use", data: json(#"{"id": "u1", "name": "bash", "input": {}, "turn_id": "t1"}"#))
        turn.apply(event: "tool_result", data: json(#"{"id": "u1", "name": "bash", "is_error": true, "output": "no", "turn_id": "t1"}"#))
        turn.apply(event: "text_delta", data: json(#"{"text": "Half an ans", "turn_id": "t1"}"#))
        turn.apply(event: "tool_use", data: json(#"{"id": "u2", "name": "bash", "input": {}, "turn_id": "t1"}"#))
        turn.apply(event: "retry", data: json(#"{"turn_id": "t1"}"#))
        #expect(turn.items.map(\.kind) == [
            .assistant(markdown: "First round."),
            .tool(.init(name: "bash", status: .failed, library: nil)),
        ])
        turn.apply(event: "text_delta", data: json(#"{"text": "The whole answer.", "turn_id": "t1"}"#))
        #expect(turn.items.last?.kind == .assistant(markdown: "The whole answer."))

        // Before any tool result, a retry drops the round's whole text.
        var first = LiveTurn()
        first.apply(event: "text_delta", data: json(#"{"text": "Hal", "turn_id": "t1"}"#))
        first.apply(event: "retry", data: json(#"{"turn_id": "t1"}"#))
        #expect(first.items.isEmpty)
    }

    @Test func aSubagentsOwnStepsAreNotTheTurns() {
        var turn = LiveTurn()
        turn.apply(event: "tool_use", data: json(#"{"id": "s1", "name": "subagent", "input": {}, "turn_id": "t1"}"#))
        turn.apply(event: "tool_use", data: json(#"{"id": "u9", "name": "view_page", "input": {}, "parent": "s1", "turn_id": "t1"}"#))
        turn.apply(event: "tool_result", data: json(#"{"id": "u9", "name": "view_page", "is_error": false, "output": "(image)", "parent": "s1", "turn_id": "t1"}"#))
        turn.apply(event: "retry", data: json(#"{"parent": "s1", "turn_id": "t1"}"#))
        #expect(turn.items.map(\.kind) == [.tool(.init(name: "subagent", status: .pending, library: nil))])
    }
}

@Suite struct ChatThreadTests {
    /// `GET /api/conversations/{id}` as the API sends it (docs/api.md § Chat): a finished
    /// turn with an attachment, a selection and a library tool, a cancelled one, and one
    /// still answering.
    static let detail = """
        {"conversation": {"id": 3, "title": "Tidy up", "model": "m-1", "compactable": true, "context_tokens": 10,
                          "context_window": 200000, "cache_warm_until": null, "recache_credits": null,
                          "created_at": "2026-12-06T08:00:00.000001Z", "updated_at": "2026-12-06T08:05:00Z"},
         "messages": [
           {"id": 1, "role": "user", "turn_id": "t1", "created_at": "2026-12-06T08:00:00Z", "content": [
             {"type": "image", "attachment": {"name": "chart.png"}},
             {"type": "text", "context": "attachment", "attachment": {"name": "notes.txt", "kind": "text", "chars": 12}},
             {"type": "text", "text": "Move this"},
             {"type": "text", "context": "selection", "text": "the selected passage"},
             {"type": "text", "context": "section", "section": "Results"}]},
           {"id": 2, "role": "assistant", "turn_id": "t1", "created_at": "2026-12-06T08:00:01Z", "content": [
             {"type": "thinking", "thinking": "..."},
             {"type": "text", "text": "Moving it."},
             {"type": "tool_use", "id": "u1", "name": "move", "input": {"paths": ["a.pdf"], "to": "DL"}}]},
           {"id": 3, "role": "user", "turn_id": "t1", "created_at": "2026-12-06T08:00:02Z", "content": [
             {"type": "tool_result", "tool_use_id": "u1", "content": "Moved a.pdf.", "library": {"type": "trash", "items": [{"kind": "file", "id": 34}]}}]},
           {"id": 4, "role": "assistant", "turn_id": "t1", "created_at": "2026-12-06T08:00:03Z", "content": [
             {"type": "text", "text": "Done: $x^2$."}]},
           {"id": 5, "role": "user", "turn_id": "t2", "created_at": "2026-12-06T08:01:00Z", "content": [
             {"type": "text", "text": "And now?"}]},
           {"id": 6, "role": "user", "turn_id": "t3", "created_at": "2026-12-06T08:02:00Z", "content": [
             {"type": "text", "text": "Again"}]},
           {"id": 7, "role": "assistant", "turn_id": "t3", "created_at": "2026-12-06T08:02:01Z", "content": [
             {"type": "text", "text": "A first stored round."},
             {"type": "tool_use", "id": "u2", "name": "bash", "input": {}}]}
         ],
         "turns": [
           {"id": "t1", "kind": "message", "status": "succeeded", "error": null, "finished_at": "2026-12-06T08:00:04Z", "credits": 1.5, "versions": null},
           {"id": "t2", "kind": "message", "status": "cancelled", "error": "cancelled", "finished_at": "2026-12-06T08:01:05Z", "credits": null, "versions": null},
           {"id": "t3", "kind": "message", "status": "running", "error": null, "finished_at": null, "credits": null, "versions": null}
         ]}
        """

    @Test func theRecordDrawsFinishedTurnsAndTheEventsTheOneInFlight() throws {
        let detail = try APIClient.decoder.decode(ConversationDetail.self, from: Data(Self.detail.utf8))
        var live = LiveTurn()
        live.apply(event: "text_delta", data: json(#"{"text": "A first stored round.", "turn_id": "t3"}"#))
        live.apply(event: "tool_use", data: json(#"{"id": "u2", "name": "bash", "input": {}, "turn_id": "t3"}"#))
        live.apply(event: "tool_result", data: json(#"{"id": "u2", "name": "bash", "is_error": false, "output": "ok", "turn_id": "t3"}"#))
        live.apply(event: "text_delta", data: json(#"{"text": "Stream", "turn_id": "t3"}"#))

        let items = ChatThread.items(detail, live: ["t3": live])
        #expect(items.map(\.kind) == [
            .user(messageID: 1, text: "Move this", selection: "the selected passage", files: [
                .init(name: "chart.png", imageIndex: 0), .init(name: "notes.txt", imageIndex: nil),
            ]),
            .assistant(markdown: "Moving it."),
            .tool(.init(name: "move", status: .done, library: json(#"{"type": "trash", "items": [{"kind": "file", "id": 34}]}"#))),
            .assistant(markdown: "Done: $x^2$."),
            .user(messageID: 5, text: "And now?", selection: nil, files: []),
            .outcome(.cancelled),
            .user(messageID: 6, text: "Again", selection: nil, files: []),
            // The turn in flight once, from its events, not again from its stored round.
            .assistant(markdown: "A first stored round."),
            .tool(.init(name: "bash", status: .done, library: nil)),
            .assistant(markdown: "Stream"),
        ])
        #expect(Set(items.map(\.id)).count == items.count)
    }

    @Test func beforeAnyEventTheStoredRoundsOfARunningTurnShow() throws {
        let detail = try APIClient.decoder.decode(ConversationDetail.self, from: Data(Self.detail.utf8))
        let items = ChatThread.items(detail, live: [:])
        #expect(items.suffix(2).map(\.kind) == [
            .assistant(markdown: "A first stored round."),
            .tool(.init(name: "bash", status: .pending, library: nil)),
        ])
    }
}

@Suite struct AgentModelTests {
    @MainActor private static func model(scope: AgentScope, _ handler: @escaping StubURLProtocol.Handler) -> AgentModel {
        let (session, config) = StubURLProtocol.session(handler)
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        return AgentModel(scope: scope, api: APIClient(config: config, session: session, tokens: tokens))
    }

    private static let conversation = #"{"id": 3, "title": "", "model": null, "updated_at": "2026-12-06T08:05:00Z"}"#
    private static let empty = #"{"conversation": \#(conversation), "messages": [], "turns": []}"#

    @Test @MainActor func aFirstMessageMakesTheConversationMovesItToThePickedModelAndSends() async throws {
        let sent = Locked<[(String, String, Data)]>([])
        let model = Self.model(scope: .document(id: 34)) { request, body in
            sent.withLock { $0.append((request.httpMethod!, request.url!.path(), body)) }
            switch (request.httpMethod, request.url!.path()) {
            case ("POST", "/api/library/documents/34/conversations"): return .json(Self.conversation, status: 201)
            case ("PUT", "/api/conversations/3"): return .json(Self.conversation)
            case ("POST", "/api/conversations/3/messages"): return .json(#"{"turn_id": "t1", "message_id": 1}"#, status: 202)
            case ("GET", "/api/conversations/3"): return .json(ChatThreadTests.detail)
            case ("GET", "/api/library/documents/34/conversations"): return .json(#"{"conversations": [\#(Self.conversation)]}"#)
            default: return .json("{}", status: 404)
            }
        }
        await model.pick(model: "m-2")
        model.draft = "What is the loss?"
        await model.send(selection: "the selected passage", locale: "zh-TW")

        #expect(model.error == nil)
        let requests = sent.withLock { $0 }
        #expect(requests.map { "\($0.0) \($0.1)" } == [
            "POST /api/library/documents/34/conversations",
            "PUT /api/conversations/3",
            "POST /api/conversations/3/messages",
            "GET /api/conversations/3",
            "GET /api/library/documents/34/conversations",
        ])
        #expect(try JSONDecoder().decode(JSONValue.self, from: requests[1].2) == json(#"{"model": "m-2"}"#))
        #expect(try JSONDecoder().decode(JSONValue.self, from: requests[2].2) == json(
            #"{"text": "What is the loss?", "selection": "the selected passage", "attachments": [], "locale": "zh-TW"}"#
        ))
        #expect(model.draft.isEmpty)
        #expect(model.liveTurnID == "t3")
    }

    @Test @MainActor func aLibraryMessageCarriesTheOpenFolderAndNoPassage() async throws {
        let message = Locked(Data())
        let model = Self.model(scope: .library(folderID: 12)) { request, body in
            switch (request.httpMethod, request.url!.path()) {
            case ("POST", "/api/library/conversations"): return .json(Self.conversation, status: 201)
            case ("POST", "/api/conversations/3/messages"):
                message.withLock { $0 = body }
                return .json(#"{"turn_id": "t1", "message_id": 1}"#, status: 202)
            case ("GET", "/api/conversations/3"): return .json(Self.empty)
            default: return .json(#"{"conversations": []}"#)
            }
        }
        model.draft = "Tidy this folder"
        await model.send(selection: "ignored", locale: "en")
        #expect(try JSONDecoder().decode(JSONValue.self, from: message.withLock { $0 }) == json(
            #"{"text": "Tidy this folder", "attachments": [], "library": {"folder_id": 12, "items": []}, "locale": "en"}"#
        ))
    }

    @Test @MainActor func aRefusedFirstSendRetriesOnTheSameConversation() async {
        let made = Locked(0)
        let refuse = Locked(true)
        let model = Self.model(scope: .library(folderID: nil)) { request, _ in
            switch (request.httpMethod, request.url!.path()) {
            case ("POST", "/api/library/conversations"):
                made.withLock { $0 += 1 }
                return .json(Self.conversation, status: 201)
            case ("POST", "/api/conversations/3/messages"):
                return refuse.withLock { $0 }
                    ? .json(#"{"error": {"type": "insufficient_credits", "message": "Not enough credits"}}"#, status: 402)
                    : .json(#"{"turn_id": "t1", "message_id": 1}"#, status: 202)
            case ("GET", "/api/conversations/3"): return .json(Self.empty)
            default: return .json(#"{"conversations": []}"#)
            }
        }
        model.draft = "Hello"
        await model.send(selection: nil, locale: "en")
        #expect(model.error == String(localized: "error.insufficient_credits"))
        #expect(model.draft == "Hello")
        refuse.withLock { $0 = false }
        model.error = nil
        await model.send(selection: nil, locale: "en")
        #expect(model.error == nil && model.draft.isEmpty)
        #expect(made.withLock { $0 } == 1)
    }

    @Test @MainActor func aRetryCarriesAModelPickedAfterTheRefusal() async throws {
        let made = Locked(0)
        let picks = Locked<[Data]>([])
        let refuse = Locked(true)
        let model = Self.model(scope: .library(folderID: nil)) { request, body in
            switch (request.httpMethod, request.url!.path()) {
            case ("POST", "/api/library/conversations"):
                made.withLock { $0 += 1 }
                return .json(Self.conversation, status: 201)
            case ("PUT", "/api/conversations/3"):
                picks.withLock { $0.append(body) }
                return .json(Self.conversation)
            case ("POST", "/api/conversations/3/messages"):
                return refuse.withLock { $0 }
                    ? .json(#"{"error": {"type": "invalid_request", "message": "That model is not offered"}}"#, status: 400)
                    : .json(#"{"turn_id": "t1", "message_id": 1}"#, status: 202)
            case ("GET", "/api/conversations/3"): return .json(Self.empty)
            default: return .json(#"{"conversations": []}"#)
            }
        }
        await model.pick(model: "m-1")
        model.draft = "Hello"
        #expect(await model.send(selection: nil, locale: "en") == false)
        refuse.withLock { $0 = false }
        await model.pick(model: "m-2")
        #expect(await model.send(selection: nil, locale: "en"))
        #expect(made.withLock { $0 } == 1)
        #expect(try picks.withLock { $0 }.map { try JSONDecoder().decode(JSONValue.self, from: $0) } == [json(#"{"model": "m-1"}"#), json(#"{"model": "m-2"}"#)])
    }

    @Test @MainActor func whatIsTypedWhileAMessageGoesOutIsKept() async {
        let box = Locked<AgentModel?>(nil)
        let refuse = Locked(true)
        let texts = Locked<[String?]>([])
        let model = Self.model(scope: .library(folderID: nil)) { request, body in
            switch (request.httpMethod, request.url!.path()) {
            case ("POST", "/api/library/conversations"): return .json(Self.conversation, status: 201)
            case ("POST", "/api/conversations/3/messages"):
                texts.withLock { $0.append((try? JSONDecoder().decode(JSONValue.self, from: body))?["text"]?.string) }
                // The reader goes on typing while the message is out.
                let model = box.withLock { $0 }
                DispatchQueue.main.sync { MainActor.assumeIsolated { model?.draft += "next" } }
                return refuse.withLock { $0 }
                    ? .json(#"{"error": {"type": "insufficient_credits", "message": "Not enough credits"}}"#, status: 402)
                    : .json(#"{"turn_id": "t1", "message_id": 1}"#, status: 202)
            case ("GET", "/api/conversations/3"): return .json(Self.empty)
            default: return .json(#"{"conversations": []}"#)
            }
        }
        box.withLock { $0 = model }
        model.draft = "Hello"
        await model.send(selection: nil, locale: "en")
        // Refused: the message is back, ahead of what was typed since.
        #expect(model.draft == "Hello\nnext")

        refuse.withLock { $0 = false }
        model.draft = "Hello"
        await model.send(selection: nil, locale: "en")
        #expect(texts.withLock { $0 } == ["Hello", "Hello"])
        #expect(model.draft == "next")
    }

    @Test @MainActor func theStreamReadsFromTheLastEventHeldAndSkipsFinishedTurns() async throws {
        let afters = Locked<[String]>([])
        let finished = Locked(false)
        let changes = Locked(0)
        let running = ChatThreadTests.detail
        let done = running.replacingOccurrences(
            of: #"{"id": "t3", "kind": "message", "status": "running", "error": null, "finished_at": null"#,
            with: #"{"id": "t3", "kind": "message", "status": "succeeded", "error": null, "finished_at": "2026-12-06T08:03:00Z""#
        )
        let model = Self.model(scope: .document(id: 34)) { request, _ in
            switch request.url!.path() {
            case "/api/conversations/3/events":
                afters.withLock { $0.append(request.url!.query() ?? "") }
                finished.withLock { $0 = true }
                // A replay from 0: a finished turn's events first, then the live turn's.
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/event-stream"], body: Data("""
                    id: 4\nevent: text_delta\ndata: {"text": "Moving it.", "turn_id": "t1"}\n\n\
                    id: 20\nevent: text_delta\ndata: {"text": "Live ", "turn_id": "t3"}\n\n\
                    id: 21\nevent: edit\ndata: {"path": "doc.md", "commit": "abc", "diff": "", "tool_use_id": "u5", "turn_id": "t3"}\n\n\
                    id: 22\nevent: turn_done\ndata: {"turn_id": "t3"}\n\n
                    """.utf8))
            case "/api/conversations/3":
                return .json(finished.withLock { $0 } ? done : running)
            default:
                return .json("{}", status: 404)
            }
        }
        model.onChange = { changes.withLock { $0 += 1 } }
        await model.open(3)
        #expect(model.liveTurnID == "t3")
        await model.stream()

        #expect(afters.withLock { $0 } == ["after=0"])
        #expect(model.lastEventID == 22)
        #expect(changes.withLock { $0 } == 1)
        // The stream ended, the record was read again, and it draws the turn now.
        #expect(model.liveTurnID == nil)
        #expect(model.live.isEmpty)
    }

    // MARK: Caches

    @MainActor private static func cachedModel(
        scope: AgentScope = .library(folderID: nil), caches: AccountCaches, userID: Int = 7,
        _ handler: @escaping StubURLProtocol.Handler
    ) -> AgentModel {
        let (session, config) = StubURLProtocol.session(handler)
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        return AgentModel(scope: scope, api: APIClient(config: config, session: session, tokens: tokens), caches: caches, userID: { userID })
    }

    private static func list(_ ids: [Int]) -> String {
        let rows = ids.map { #"{"id": \#($0), "title": "c\#($0)", "model": null, "updated_at": "2026-12-06T08:05:00Z"}"# }
        return #"{"conversations": [\#(rows.joined(separator: ", "))]}"#
    }

    private static func detail(_ id: Int, text: String, finished: Bool = true) -> String {
        #"""
        {"conversation": {"id": \#(id), "title": "c\#(id)", "model": null, "updated_at": "2026-12-06T08:05:00Z"},
         "messages": [{"id": 1, "role": "user", "turn_id": "t1", "content": [{"type": "text", "text": "\#(text)"}]}],
         "turns": [{"id": "t1", "kind": "message", "status": "\#(finished ? "succeeded" : "running")", "error": null, "finished_at": \#(finished ? #""2026-12-06T08:00:04Z""# : "null")}]}
        """#
    }

    private static func freshCaches() -> AccountCaches {
        AccountCaches(cachesRoot: .temporaryDirectory.appending(path: UUID().uuidString), originalsRoot: .temporaryDirectory.appending(path: UUID().uuidString))
    }

    /// The tab opens on the conversation opened last, not the newest, and what was kept
    /// shows before the fresh answer replaces it; another account's copy never shows.
    @Test @MainActor func theLastOpenedConversationShowsFromTheCacheThenFresh() async throws {
        let caches = Self.freshCaches()
        let first = Self.cachedModel(caches: caches) { request, _ in
            switch request.url!.path() {
            case "/api/library/conversations": .json(Self.list([4, 3]))
            case "/api/conversations/4": .json(Self.detail(4, text: "newest"))
            case "/api/conversations/3": .json(Self.detail(3, text: "kept"))
            default: .json(#"{"data": []}"#)
            }
        }
        await first.load()
        #expect(first.detail?.conversation.id == 4)
        await first.open(3)

        // The server is gone: the next launch draws from the cache alone.
        let offline = Self.cachedModel(caches: caches) { _, _ in .json(#"{"error": {"type": "invalid_request", "message": "down"}}"#, status: 503) }
        await offline.load()
        #expect(offline.conversations.map(\.id) == [4, 3])
        #expect(offline.detail?.conversation.id == 3)
        #expect(offline.items.first?.kind == .user(messageID: 1, text: "kept", selection: nil, files: []))

        // Back online, the fresh copy replaces the kept one; the draft stays.
        let fresh = Self.cachedModel(caches: caches) { request, _ in
            switch request.url!.path() {
            case "/api/library/conversations": .json(Self.list([4, 3]))
            case "/api/conversations/3": .json(Self.detail(3, text: "edited since"))
            default: .json(#"{"data": []}"#)
            }
        }
        fresh.draft = "typed"
        await fresh.load()
        #expect(fresh.items.first?.kind == .user(messageID: 1, text: "edited since", selection: nil, files: []))
        #expect(fresh.draft == "typed")

        let otherAccount = Self.cachedModel(caches: caches, userID: 8) { _, _ in .json("{}", status: 503) }
        await otherAccount.load()
        #expect(otherAccount.conversations.isEmpty && otherAccount.detail == nil)
        caches.deleteAll()
        let signedOut = Self.cachedModel(caches: caches) { _, _ in .json("{}", status: 503) }
        await signedOut.load()
        #expect(signedOut.conversations.isEmpty && signedOut.detail == nil)
    }

    /// A conversation read mid-turn is not kept: a later launch would show Stop for it.
    @Test @MainActor func aConversationMidTurnIsNotKept() async {
        let caches = Self.freshCaches()
        let running = Self.cachedModel(caches: caches) { request, _ in
            switch request.url!.path() {
            case "/api/library/conversations": .json(Self.list([3]))
            case "/api/conversations/3": .json(Self.detail(3, text: "hi", finished: false))
            default: .json(#"{"data": []}"#)
            }
        }
        await running.load()
        #expect(running.liveTurnID == "t1")
        let offline = Self.cachedModel(caches: caches) { _, _ in .json("{}", status: 503) }
        await offline.load()
        #expect(offline.detail == nil)
    }

    /// A new conversation asked for stays new when the tab comes back and reads again.
    @Test @MainActor func aNewConversationIsNotReplacedOnReload() async {
        let model = Self.cachedModel(caches: Self.freshCaches()) { request, _ in
            switch request.url!.path() {
            case "/api/library/conversations": .json(Self.list([3]))
            case "/api/conversations/3": .json(Self.detail(3, text: "hi"))
            default: .json(#"{"data": []}"#)
            }
        }
        await model.load()
        model.startNew()
        await model.load()
        #expect(model.detail == nil)
    }

    /// The effort is the reader's: read from the agents, kept for the next launch, saved
    /// when picked, and back to the one before when the save is refused.
    @Test @MainActor func theEffortIsReadKeptSavedAndRestoredWhenRefused() async throws {
        let caches = Self.freshCaches()
        let saves = Locked<[Data]>([])
        let model = Self.cachedModel(caches: caches) { request, body in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/api/library/conversations"): return .json(Self.list([]))
            case ("GET", "/api/agents"):
                return .json(#"{"agents": [{"name": "parse", "settings": {"effort": "low"}}, {"name": "chat", "settings": {"effort": "high", "model": "m-9"}}]}"#)
            case ("GET", "/api/agents/chat/models"): return .json(#"{"data": [{"id": "m-1", "name": "One"}, {"id": "m-9", "name": "Nine"}]}"#)
            case ("PUT", "/api/agents/chat/settings"):
                let count = saves.withLock { $0.append(body); return $0.count }
                if count > 1 {
                    return .json(#"{"error": {"type": "auth", "message": "No"}}"#, status: 403)
                }
                return .json(#"{"effort": "max", "model": null}"#)
            default: return .json(#"{"data": []}"#)
            }
        }
        await model.load()
        #expect(model.effort == "high")
        // With no conversation open the chip names the agent's saved model.
        #expect(model.modelID == "m-9")
        // Picking it again is no pick: the first send does not pin the conversation to it.
        await model.pick(model: "m-9")
        #expect(model.pickedModel == nil)

        await model.pick(effort: "max")
        #expect(model.effort == "max")
        #expect(model.error == nil)
        await model.pick(effort: "low")
        #expect(model.effort == "max")
        #expect(model.error != nil)
        #expect(try saves.withLock { $0 }.map { try JSONDecoder().decode(JSONValue.self, from: $0) } == [json(#"{"effort": "max"}"#), json(#"{"effort": "low"}"#)])

        let offline = Self.cachedModel(caches: caches) { _, _ in .json("{}", status: 503) }
        await offline.load()
        #expect(offline.effort == "max")
        let other = Self.cachedModel(caches: caches, userID: 8) { _, _ in .json("{}", status: 503) }
        await other.load()
        #expect(other.effort == nil)
        #expect(other.modelID == nil)
    }

    /// With no saved model the chip names the plan's default, and a model that takes fewer
    /// levels shows only those, the reader's level kept for the others.
    @Test @MainActor func theDefaultModelAndItsEffortsComeFromTheModels() async {
        let model = Self.cachedModel(caches: Self.freshCaches()) { request, _ in
            switch request.url!.path() {
            case "/api/library/conversations": .json(Self.list([]))
            case "/api/agents": .json(#"{"agents": [{"name": "chat", "settings": {"effort": "medium", "model": null}}]}"#)
            case "/api/agents/chat/models":
                .json(#"{"data": [{"id": "m-1", "name": "One"}, {"id": "h", "name": "H", "efforts": ["high"]}], "default": "h"}"#)
            default: .json(#"{"data": []}"#)
            }
        }
        await model.load()
        #expect(model.modelID == "h")
        #expect(model.effortChoices == ["high"])
        #expect(model.turnEffort == "high")
        #expect(model.effort == "medium")
        await model.pick(model: "m-1")
        #expect(model.effortChoices == AgentModel.effortLevels)
        #expect(model.turnEffort == "medium")
    }

    /// A draft that is `/compact` goes as the command, its focus as the text.
    @Test @MainActor func aCompactDraftIsSentAsTheCommand() async throws {
        let message = Locked(Data())
        let model = Self.model(scope: .document(id: 34)) { request, body in
            switch (request.httpMethod, request.url!.path()) {
            case ("POST", "/api/library/documents/34/conversations"): return .json(Self.conversation, status: 201)
            case ("POST", "/api/conversations/3/messages"):
                message.withLock { $0 = body }
                return .json(#"{"turn_id": "t1", "message_id": 1}"#, status: 202)
            case ("GET", "/api/conversations/3"): return .json(ChatThreadTests.detail)
            default: return .json("{}", status: 404)
            }
        }
        model.draft = "/compact keep the proofs"
        await model.send(selection: "a passage", locale: "en")
        #expect(try JSONDecoder().decode(JSONValue.self, from: message.withLock { $0 }) == json(
            #"{"text": "keep the proofs", "attachments": [], "locale": "en", "command": "compact"}"#
        ))
    }
}
