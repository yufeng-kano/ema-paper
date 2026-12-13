import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// The Agent column on fixture answers (docs/mac.md § Tests): a document's thread with its
/// steps, a library thread, the empty draft and the conversation list, light and dark, each
/// written as a PNG under `TEST_RUNNER_EMA_SNAPSHOT_DIR` when it is set; and what the column
/// does with the window: the document's ask, *New Chat*, the AI notice, a link, a folder
/// change. Every answer is a stub; a message is only ever sent to one.
@Suite(.serialized) struct AgentScreenTests {
    /// A Pro account with credits to send, so the composer's Send stands enabled.
    static let me = """
        {"user": {"id": 7, "email": "reader@example.invalid", "name": "Local Developer", "picture": null},
         "plan": "pro", "credits_remaining": 420, "period_end": "2027-01-01T00:00:00Z", "chat_min_credits": 1,
         "pack_checkout_available": false, "auto_convert": true, "default_view": "markdown", "console": false,
         "limits": {"upload_max_bytes": 134217728, "accepted_media_types": ["application/pdf", "image/png", "image/jpeg", "text/markdown"],
                    "markdown_media_types": ["text/markdown"], "attachment_max_bytes": 20971520, "attachments_per_message": 8,
                    "attachment_extensions": [".png", ".jpg", ".pdf", ".txt"], "selection_max_chars": 20000, "trash_retention_days": 30,
                    "sections_per_message": 4, "section_heading_max_chars": 120, "conversation_title_max_chars": 80,
                    "idle_compact_lead_seconds": 360}}
        """

    /// Document 21's conversation: a finished turn that read the document, edited it and
    /// answered with a list, formulas and a section link; then a turn the upstream refused.
    static let documentDetail = #"""
        {"conversation": {"id": 7, "title": "第 2 節重點整理", "model": "m-1", "compactable": true, "context_tokens": 38200,
                          "context_window": 200000, "cache_warm_until": null, "recache_credits": null,
                          "updated_at": "2026-12-10T16:05:00Z"},
         "messages": [
           {"id": 1, "role": "user", "turn_id": "t1", "content": [
             {"type": "text", "text": "幫我整理第 2 節的重點，順便修正錯字"},
             {"type": "text", "context": "section", "section": "2. 服務模型"}]},
           {"id": 2, "role": "assistant", "turn_id": "t1", "content": [
             {"type": "thinking", "thinking": "The reader wants section 2 summarised; read it first."},
             {"type": "tool_use", "id": "u1", "name": "bash", "input": {"command": "sed -n 1,80p doc.md"}}]},
           {"id": 3, "role": "user", "turn_id": "t1", "content": [
             {"type": "tool_result", "tool_use_id": "u1", "content": "# 雲端系統與雲服務架構\n\n## 摘要\n\n雲端運算把運算、儲存與網路資源抽象成可隨需取用的服務。"}]},
           {"id": 4, "role": "assistant", "turn_id": "t1", "content": [
             {"type": "tool_use", "id": "u2", "name": "str_replace_based_edit_tool",
              "input": {"command": "str_replace", "path": "doc.md", "old_str": "與 彈性擴展 改變了這個模式", "new_str": "與 彈性擴充 改變了這個模式"}}]},
           {"id": 5, "role": "user", "turn_id": "t1", "content": [
             {"type": "tool_result", "tool_use_id": "u2", "content": "The file was edited."}]},
           {"id": 6, "role": "assistant", "turn_id": "t1", "content": [
             {"type": "text", "text": "## 第 2 節重點\n\n- **IaaS**：租用運算、儲存與網路，作業系統以上自行管理。\n- **PaaS**：平台代管執行環境，開發者只管程式碼。\n- **SaaS**：直接使用完整的應用服務。\n\n利用率 $\\rho = \\lambda / (c\\mu)$ 決定排隊的等待時間：\n\n$$W_q = \\frac{\\rho}{\\mu (1-\\rho)}$$\n\n另外把「彈性擴展」改成了「彈性擴充」，見 [2. 服務模型](#2-服務模型)。整理好的筆記放在 [雲端與分散式系統](/files?folder=3)。"}]},
           {"id": 7, "role": "user", "turn_id": "t2", "content": [
             {"type": "text", "text": "再查一下 IaaS 最新的定義"}]}
         ],
         "turns": [
           {"id": "t1", "kind": "message", "status": "succeeded", "error": null, "finished_at": "2026-12-10T16:01:00Z", "credits": 1.25, "versions": null},
           {"id": "t2", "kind": "message", "status": "failed", "error": "the upstream rate-limited", "finished_at": "2026-12-10T16:05:00Z", "credits": null, "versions": null}
         ]}
        """#

    /// The frames only the stream carries for it: what the turn used, the edit's commit and
    /// a memory saved.
    static let documentEvents: [(String, String)] = [
        ("turn_start", #"{"kind": "message", "instructions": true, "memory_ids": [12], "turn_id": "t1"}"#),
        ("edit", #"{"path": "/workspace/files/雲端與分散式系統/雲端系統與雲服務架構.md/doc.md", "commit": "c1", "diff": "@@ -14 +14 @@\n-傳統資料中心需要事先採購硬體。雲端服務以 按用量計費 與 彈性擴展 改變了這個模式。\n+傳統資料中心需要事先採購硬體。雲端服務以 按用量計費 與 彈性擴充 改變了這個模式。\n", "tool_use_id": "u2", "turn_id": "t1"}"#),
        ("memory", #"{"tool_use_id": "m1", "action": "saved", "memory": {"id": 12, "kind": "term", "text": "elasticity → 彈性", "document_id": null, "pinned": false}, "previous": null, "turn_id": "t1"}"#),
        ("turn_done", #"{"turn_id": "t1"}"#),
        ("turn_start", #"{"kind": "message", "turn_id": "t2"}"#),
        ("turn_error", #"{"error": "the upstream rate-limited", "turn_id": "t2"}"#),
    ]

    /// The library's conversation: the agent listed a folder, made one and moved two notes
    /// into it, each with its undo record, and named the folder by its address.
    static let libraryDetail = #"""
        {"conversation": {"id": 8, "title": "整理雲端筆記", "model": "m-2", "compactable": true, "context_tokens": 152000,
                          "context_window": 200000, "updated_at": "2026-12-10T15:00:00Z"},
         "messages": [
           {"id": 1, "role": "user", "turn_id": "t1", "content": [
             {"type": "text", "text": "把 MapReduce 和 Raft 的筆記收進一個「論文」資料夾"}]},
           {"id": 2, "role": "assistant", "turn_id": "t1", "content": [
             {"type": "tool_use", "id": "l1", "name": "list_files", "input": {"path": "雲端與分散式系統"}}]},
           {"id": 3, "role": "user", "turn_id": "t1", "content": [
             {"type": "tool_result", "tool_use_id": "l1", "content": "雲端系統與雲服務架構.md\nMapReduce 論文整理.md\nRaft 共識演算法.md"}]},
           {"id": 4, "role": "assistant", "turn_id": "t1", "content": [
             {"type": "tool_use", "id": "l2", "name": "new_folder", "input": {"path": "雲端與分散式系統/論文"}},
             {"type": "tool_use", "id": "l3", "name": "move", "input": {"paths": ["雲端與分散式系統/MapReduce 論文整理.md", "雲端與分散式系統/Raft 共識演算法.md"], "to": "雲端與分散式系統/論文"}}]},
           {"id": 5, "role": "user", "turn_id": "t1", "content": [
             {"type": "tool_result", "tool_use_id": "l2", "content": "Made 雲端與分散式系統/論文.", "library": {"type": "new_folder", "items": [{"kind": "folder", "id": 5}]}},
             {"type": "tool_result", "tool_use_id": "l3", "content": "Moved 2 items.", "library": {"type": "move", "items": [{"kind": "document", "id": 22}, {"kind": "document", "id": 23}]}}]},
           {"id": 6, "role": "assistant", "turn_id": "t1", "content": [
             {"type": "text", "text": "好了，兩份筆記都在 [論文](/files?folder=3) 裡。要不要也把 *Attention* 那篇移過去？"}]}
         ],
         "turns": [
           {"id": "t1", "kind": "message", "status": "succeeded", "error": null, "finished_at": "2026-12-10T15:00:30Z", "credits": 0.4, "versions": null}
         ]}
        """#

    static let libraryList = #"""
        {"conversations": [{"id": 8, "title": "整理雲端筆記", "model": "m-2", "updated_at": "2026-12-10T15:00:00Z"},
                           {"id": 9, "title": "這學期讀過的論文有哪些共通的方法？", "model": "m-1", "updated_at": "2026-12-09T09:00:00Z"},
                           {"id": 10, "title": null, "model": "m-1", "updated_at": "2026-12-08T09:00:00Z"}]}
        """#

    /// A text/event-stream body of `frames`, numbered from 1.
    static func stream(_ frames: [(String, String)]) -> StubURLProtocol.Answer {
        let body = frames.enumerated().map { "id: \($0.offset + 1)\nevent: \($0.element.0)\ndata: \($0.element.1)\n\n" }.joined()
        return StubURLProtocol.Answer(headers: ["Content-Type": "text/event-stream"], body: Data(body.utf8))
    }

    /// The app on stubs; every request is recorded as `METHOD path` with its body. A GET of a
    /// path in `slow` is answered after 0.6 s, for what a test does while a model reads. A GET
    /// of a path in `answers` is answered with its JSON instead of the fixture's. `route`, given
    /// the method and the path, answers first where it has an answer: for answers that change
    /// as the test goes.
    @MainActor static func app(
        recording requests: Locked<[(String, Data)]> = Locked([]), slow: Set<String> = [], answers: [String: String] = [:],
        route: (@Sendable (String, String) -> StubURLProtocol.Answer?)? = nil
    ) -> AppModel {
        let (session, config) = StubURLProtocol.session { request, body in
            let path = request.url!.path()
            requests.withLock { $0.append(("\(request.httpMethod ?? "GET") \(path)", body)) }
            if let answer = route?(request.httpMethod ?? "GET", path) {
                return answer
            }
            if request.httpMethod == "GET", slow.contains(path) {
                Thread.sleep(forTimeInterval: 0.6)
            }
            if request.httpMethod == "POST", path.hasSuffix("/messages") {
                return .json(#"{"turn_id": "t9", "message_id": 99}"#)
            }
            if request.httpMethod == "GET", let answer = answers[path] {
                return .json(answer)
            }
            switch path {
            case "/api/me": return .json(me)
            case "/v1/library": return .json(ScreenTests.library)
            case "/v1/library/trash": return .json(ScreenTests.trash)
            // Document 21 beside its conversation.
            case "/v1/library/documents/21": return .json(DocumentScreenTests.row(21))
            case "/v1/library/documents/21/doc.md", "/v1/library/documents/21/notes.md":
                let body = path.hasSuffix("doc.md") ? DocumentScreenTests.markdown : DocumentScreenTests.notes
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": "\"\(path.hasSuffix("doc.md") ? "d21" : "n21")\""], body: Data(body.utf8))
            case "/api/library/conversations": return .json(libraryList)
            case "/api/library/documents/21/conversations":
                return .json(#"{"conversations": [{"id": 7, "title": "第 2 節重點整理", "model": "m-1", "updated_at": "2026-12-10T16:05:00Z"}]}"#)
            case "/api/library/documents/22/conversations": return .json(#"{"conversations": []}"#)
            case "/api/conversations/7": return .json(documentDetail)
            case "/api/conversations/7/events": return stream(documentEvents)
            case "/api/conversations/8": return .json(libraryDetail)
            case "/api/conversations/8/events": return stream([("turn_start", #"{"kind": "message", "turn_id": "t1"}"#), ("turn_done", #"{"turn_id": "t1"}"#)])
            case "/api/agents/chat/models":
                return .json(#"{"data": [{"id": "m-1", "name": "Claude Sonnet", "efforts": null}, {"id": "m-2", "name": "Claude Haiku", "efforts": ["low", "medium"]}], "default": "m-1"}"#)
            case "/api/agents":
                return .json(#"{"agents": [{"name": "chat", "settings": {"effort": "medium", "model": null, "instructions": "Answer in Traditional Chinese.", "idle_compact": true}}]}"#)
            case "/api/sandbox": return .json(#"{"workspace": {"bytes": 1048576, "quota_bytes": 1073741824}}"#)
            case "/api/memories":
                return .json(#"{"memories": [{"id": 12, "kind": "term", "text": "elasticity → 彈性", "document_id": null, "pinned": false, "source_ref": "m1"}]}"#)
            case "/api/skills":
                return .json(#"{"skills": [{"name": "translate", "description": "Translate the document", "argument_hint": "[language]", "user_invocable": true, "document_only": true}]}"#)
            default: return .json(#"{"error": {"type": "invalid_request", "message": "No such thing"}}"#, status: 404)
            }
        }
        return AppModel(
            config: config, session: session,
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r")),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            caches: AccountCaches(
                cachesRoot: .temporaryDirectory.appending(path: UUID().uuidString),
                originalsRoot: .temporaryDirectory.appending(path: UUID().uuidString)
            )
        )
    }

    /// The column alone, shown, at the width it opens at beside the list. Its window has no
    /// title, as every window of the app's has none in its toolbar: the column's items take
    /// the toolbar.
    @MainActor static func column(_ library: LibraryModel, _ state: WindowState) -> some View {
        state.showsAgent = true
        return AgentColumn(library: library, state: state)
            .frame(width: 380, height: 760)
            .toolbar(removing: .title)
    }

    /// Opens every step group and the write's diff, as a reader would to read them.
    @MainActor static func expandSteps(_ model: AgentModel) {
        for item in model.items {
            guard case .steps(let steps, _) = item.kind else { continue }
            model.expanded.insert(item.id)
            for case .tool(let tool) in steps where tool.card != nil {
                model.expanded.insert(tool.key)
            }
        }
    }

    // MARK: Screens

    /// The document's thread, every link in it in the accent: the section link and its glyph,
    /// the library link, the diff card's Revert, the memory line's View and Undo, the used
    /// instructions and memory. No pixel of the column is in the system's link colour, which
    /// SwiftUI draws a link run and a link button in unless tinted (docs/mac.md § Design).
    @Test @MainActor func documentThread() async throws {
        /// How many pixels of the window's picture are in the system's link colour and how
        /// many in the accent, each resolved in the window's appearance; nil until it draws.
        func inks(_ window: NSWindow) -> (link: Int, accent: Int)? {
            guard let view = window.contentView, let drawn = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: drawn)
            guard let bitmap = drawn.converting(to: .sRGB, renderingIntent: .default), let data = bitmap.bitmapData,
                  bitmap.bitsPerSample == 8, !bitmap.isPlanar, bitmap.samplesPerPixel >= 3 else { return nil }
            var link: [Int] = [], accent: [Int] = []
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                for (color, into) in [(NSColor.linkColor, 0), (NSColor.controlAccentColor, 1)] {
                    guard let rgb = color.usingColorSpace(.sRGB) else { continue }
                    let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Int(($0 * 255).rounded()) }
                    if into == 0 { link = components } else { accent = components }
                }
            }
            guard link.count == 3, accent.count == 3 else { return nil }
            // RGB from the first or the second sample, as the alpha stands last or first.
            let offset = bitmap.bitmapFormat.contains(.alphaFirst) ? 1 : 0
            var counts = (link: 0, accent: 0)
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    let at = y * bitmap.bytesPerRow + x * bitmap.samplesPerPixel + offset
                    let pixel = [Int(data[at]), Int(data[at + 1]), Int(data[at + 2])]
                    if zip(pixel, link).allSatisfy({ abs($0 - $1) <= 4 }) { counts.link += 1 }
                    if zip(pixel, accent).allSatisfy({ abs($0 - $1) <= 4 }) { counts.accent += 1 }
                }
            }
            return counts
        }
        for dark in [false, true] {
            let app = Self.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            let state = WindowState()
            state.go(.document(21))
            let store = AgentStore.of(state)
            // Counted on the poll after the steps opened, once that poll's layout is done; once,
            // as `show` asks again after the check holds and a count reads every pixel.
            var counts: (link: Int, accent: Int)?
            var polls = 0
            try await ScreenTests.show("agent-document\(dark ? "-dark" : "")", Self.column(library, state), app: app, size: CGSize(width: 380, height: 760), dark: dark) { window in
                if counts != nil {
                    return true
                }
                guard let model = store.document, model.lastEventID == 6, model.memories != nil, !model.isLoading else { return false }
                Self.expandSteps(model)
                polls += 1
                guard polls > 2 else { return false }
                counts = inks(window)
                return counts != nil
            }
            // A glyph's inside is its colour whole: hundreds of pixels for the accent's links.
            #expect(counts?.link == 0 && (counts?.accent ?? 0) > 200, "\(String(describing: counts))")
            let model = try #require(store.document)
            #expect(model.conversation?.id == 7)
            #expect(model.error == nil)
            // The edit's card took its commit from the stream, so it offers Revert.
            let steps = model.items.compactMap { item -> [StepItem]? in
                if case .steps(let steps, _) = item.kind { steps } else { nil }
            }.flatMap { $0 }
            let card = steps.compactMap { step -> EditCard? in
                if case .tool(let tool) = step { tool.card } else { nil }
            }.first
            #expect(card?.commit == "c1")
            #expect(model.items.contains { if case .memory = $0.kind { true } else { false } })
            #expect(model.items.contains { if case .error = $0.kind { true } else { false } })
        }
    }

    @Test @MainActor func libraryThread() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            let state = WindowState()
            state.go(.folder(3))
            let store = AgentStore.of(state)
            try await ScreenTests.show("agent-library\(dark ? "-dark" : "")", Self.column(library, state), app: app, size: CGSize(width: 380, height: 760), dark: dark) {
                guard let model = store.library, model.conversation?.id == 8, model.lastEventID == 2, !model.isLoading else { return false }
                Self.expandSteps(model)
                return true
            }
            let model = try #require(store.library)
            #expect(model.scope == .library(folderID: 3))
            // Each library step kept its undo record.
            let records = model.items.flatMap { item -> [JSONValue] in
                guard case .steps(let steps, _) = item.kind else { return [] }
                return steps.compactMap { if case .tool(let tool) = $0 { tool.library } else { nil } }
            }
            #expect(records.count == 2)
        }
    }

    /// A sent message edited in place: Cancel and Save keep the room the hover controls keep
    /// under a message, apart from the steps that follow.
    @Test @MainActor func editingAMessage() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            let state = WindowState()
            state.go(.folder(3))
            let store = AgentStore.of(state)
            try await ScreenTests.show("agent-edit\(dark ? "-dark" : "")", Self.column(library, state), app: app, size: CGSize(width: 380, height: 760), dark: dark) {
                guard let model = store.library, model.conversation?.id == 8, model.lastEventID == 2, !model.isLoading else { return false }
                if model.editingMessageID == nil {
                    for case .user(let message) in model.items.map(\.kind) {
                        model.beginEdit(message)
                    }
                }
                return true
            }
            #expect(store.library?.editingMessageID != nil)
        }
    }

    /// A /command sent with a passage and a section, then edited: the editor keeps the command
    /// before the text and the chips under it, as the bubble drew them. The edited run first
    /// draws the message as sent, then edits it in the same window: the band under the bubble,
    /// where the chips stand, and the bubble's line before the field are the same in both
    /// pictures, the text's first glyph stands where it stood, and the command is drawn
    /// before the field.
    @Test @MainActor func editingACommand() async throws {
        let command = Self.documentDetail.replacing(
            #"{"type": "text", "text": "幫我整理第 2 節的重點，順便修正錯字"},"#,
            with: #"{"type": "text", "text": "繁體中文，保留專有名詞的英文"}, {"type": "text", "context": "skill", "skill": "translate"}, {"type": "text", "context": "selection", "text": "雲端運算把運算、儲存與網路資源抽象成可隨需取用的服務。"},"#
        )
        let edited = "繁體中文，保留專有名詞的英文"
        /// The editor's field: the text field holding the message's text.
        func editor(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.stringValue == edited { return field }
            return view.subviews.lazy.compactMap(editor(in:)).first
        }
        /// The window's content as drawn, as `cacheDisplay` draws it: top-down pixels.
        func picture(_ window: NSWindow) -> NSBitmapImageRep? {
            guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return bitmap
        }
        for dark in [false, true] {
            for editing in [false, true] {
                let app = Self.app(answers: ["/api/conversations/7": command])
                let library = try #require(app.library)
                await app.loadMe()
                await library.load()
                let state = WindowState()
                state.go(.document(21))
                let store = AgentStore.of(state)
                let name = "agent-\(editing ? "edit-" : "")command\(dark ? "-dark" : "")"
                // The edited run's picture as sent and as edited, its height, and the field in it.
                var sent: NSBitmapImageRep?
                var shown: NSBitmapImageRep?
                var shownHeight: CGFloat?
                var field = CGRect.null
                var polls = 0
                try await ScreenTests.show(name, Self.column(library, state), app: app, size: CGSize(width: 380, height: 760), dark: dark) { window in
                    guard let model = store.document, model.conversation?.id == 7, model.lastEventID == 6, !model.isLoading else { return false }
                    guard editing else { return true }
                    // Each picture is taken on the poll after its state shows, once its layout is done.
                    polls += 1
                    guard polls > 1 else { return false }
                    if model.editingMessageID == nil {
                        sent = picture(window)
                        for case .user(let message) in model.items.map(\.kind) where message.messageID == 1 {
                            model.beginEdit(message)
                        }
                        polls = 0
                        return false
                    }
                    guard let text = window.contentView.flatMap(editor(in:)) else { return false }
                    field = text.convert(text.bounds, to: nil)
                    shown = picture(window)
                    shownHeight = window.contentView?.bounds.height
                    return true
                }
                if editing {
                    let sent = try #require(sent)
                    let shown = try #require(shown)
                    let height = try #require(shownHeight)
                    let scale = CGFloat(shown.pixelsHigh) / height
                    /// The pixel at a point in the window, which counts up from its foot.
                    func pixel(_ bitmap: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> NSColor? {
                        bitmap.colorAt(x: Int(x * scale), y: Int((height - y) * scale))?.usingColorSpace(.deviceRGB)
                    }
                    func differ(_ a: NSColor?, _ b: NSColor?, by limit: CGFloat) -> Bool {
                        guard let a, let b else { return true }
                        return max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent)) > limit
                    }
                    // The chips' band: the two chip rows, 22 pt each, under the bubble's 8 pt
                    // inset and the message's 5 pt spacing. Edit moves no chip.
                    var moved = 0
                    for y in stride(from: field.minY - 8 - 5 - 48, to: field.minY - 8 - 5 - 1, by: 1) {
                        for x in stride(from: CGFloat(0), to: 380, by: 1) where differ(pixel(sent, x, y), pixel(shown, x, y), by: 0.02) {
                            moved += 1
                        }
                    }
                    #expect(field != .null && moved == 0, "\(field) \(moved)")
                    // The bubble's leading edge and the command stand where the sent bubble drew
                    // them: the editor is as wide as its text, not the column.
                    var shifted = 0
                    for y in stride(from: field.minY, to: field.maxY, by: 1) {
                        for x in stride(from: CGFloat(0), to: field.minX - 1, by: 1) where differ(pixel(sent, x, y), pixel(shown, x, y), by: 0.02) {
                            shifted += 1
                        }
                    }
                    #expect(field != .null && shifted == 0, "\(field) \(shifted)")
                    // The text's first glyph stands where the sent bubble drew it: the first
                    // column of ink past the field's leading edge.
                    func firstInk(_ bitmap: NSBitmapImageRep) -> CGFloat? {
                        let bubble = pixel(bitmap, field.minX - 2, field.midY)
                        return stride(from: field.minX, to: field.maxX, by: 0.5).first { x in
                            stride(from: field.minY + 2, to: field.maxY - 2, by: 1).contains { y in differ(pixel(bitmap, x, y), bubble, by: 0.3) }
                        }
                    }
                    let glyph = (sent: firstInk(sent), shown: firstInk(shown))
                    #expect(glyph.sent != nil && glyph.sent == glyph.shown, "\(glyph)")
                    // The command, not edited, ends 5 pt before the field: its last letters are
                    // ink on the bubble, which shows just before the field.
                    let bubble = pixel(shown, field.minX - 2, field.midY)
                    var ink = 0
                    for y in stride(from: field.minY + 2, to: field.maxY - 2, by: 1) {
                        for x in stride(from: field.minX - 30, to: field.minX - 6, by: 1) where differ(pixel(shown, x, y), bubble, by: 0.3) {
                            ink += 1
                        }
                    }
                    #expect(ink > 20, "\(field) \(ink)")
                }
                let model = try #require(store.document)
                let message = model.items.lazy.compactMap { item -> UserMessage? in
                    if case .user(let message) = item.kind, message.messageID == 1 { message } else { nil }
                }.first
                #expect(message?.command == "translate")
                #expect(message?.selection != nil)
                #expect(message?.sections == ["2. 服務模型"])
                #expect(model.editingMessageID == (editing ? 1 : nil))
                #expect(!editing || model.editText == edited)
            }
        }
    }

    /// The library's conversation in the column at its narrowest, 320 pt, light and dark, with
    /// the context past 70 %; then full, on the longest effort: the foot keeps the icons, the
    /// effort, the ring and Send; the model's name and the chip give way, and the composer
    /// keeps its margins.
    @Test @MainActor func libraryThreadAtMinimumWidth() async throws {
        let full = [
            "/api/conversations/8": Self.libraryDetail.replacing(
                #""model": "m-2", "compactable": true, "context_tokens": 152000"#,
                with: #""model": "m-1", "compactable": true, "context_tokens": 200000"#
            ),
            "/api/agents": #"{"agents": [{"name": "chat", "settings": {"effort": "xhigh", "model": null, "instructions": null, "idle_compact": true}}]}"#,
        ]
        let runs: [(suffix: String, dark: Bool, answers: [String: String], effort: String)] = [
            ("", false, [:], "medium"), ("-dark", true, [:], "medium"), ("-full", false, full, "xhigh"),
        ]
        for (suffix, dark, answers, effort) in runs {
            let app = Self.app(answers: answers)
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            let state = WindowState()
            state.go(.folder(3))
            state.showsAgent = true
            let store = AgentStore.of(state)
            let column = AgentColumn(library: library, state: state)
                .frame(width: 320, height: 760)
                .toolbar(removing: .title)
            // The field in its window: the composer's 10 pt margins and the 12 pt inside it
            // leave it the column less 44 pt, 22 pt in. Read from the poll after the foot's
            // last part landed, once that poll's layout is done.
            var field = CGRect.zero
            var polls = 0
            try await ScreenTests.show("agent-library-narrow\(suffix)", column, app: app, size: CGSize(width: 320, height: 760), dark: dark) { window in
                guard let model = store.library, model.conversation?.id == 8, model.lastEventID == 2, !model.isLoading,
                      !model.models.isEmpty, model.turnEffort == effort else { return false }
                polls += 1
                guard polls > 1, let text = AgentFixTests.field(in: window),
                      let scroll = text.enclosingScrollView else { return false }
                field = scroll.convert(scroll.bounds, to: nil)
                return abs(field.minX - 22) < 0.5 && abs(field.width - 276) < 0.5
            }
            #expect(abs(field.minX - 22) < 0.5 && abs(field.width - 276) < 0.5, "\(field)")
        }
    }

    /// A document with no conversation opens on the draft: the empty state and the composer
    /// with its fixed *This document* chip.
    @Test @MainActor func emptyDraft() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            let state = WindowState()
            state.go(.document(22))
            let store = AgentStore.of(state)
            try await ScreenTests.show("agent-empty\(dark ? "-dark" : "")", Self.column(library, state), app: app, size: CGSize(width: 380, height: 760), dark: dark) {
                guard let model = store.document, !model.isLoading, !model.models.isEmpty else { return false }
                return true
            }
            #expect(store.document?.detail == nil)
            #expect(store.document?.conversations.isEmpty == true)
        }
    }

    /// The conversation list as its popover lays it out, the open one checked, and the second
    /// row reached by the keys, with its fill and its **⋯**.
    @Test @MainActor func conversationList() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            let model = AgentModel(scope: .library(folderID: 3), api: app.api, caches: app.caches)
            model.me = app.me
            await model.load()
            let list = AgentConversationList(model: model, onPick: { _ in }, onNew: {})
            var pressed = false
            try await ScreenTests.show("agent-conversations\(dark ? "-dark" : "")", list, app: app, size: CGSize(width: 300, height: 170), dark: dark) { window in
                guard model.conversations.count == 3, !model.isLoading,
                      window.firstResponder is NSView,
                      let home = try? AgentFixTests.functionKey(115, NSHomeFunctionKey, in: window),
                      let down = try? AgentFixTests.functionKey(125, NSDownArrowFunctionKey, in: window) else { return false }
                if !pressed {
                    pressed = true
                    window.sendEvent(home)
                    window.sendEvent(down)
                }
                return true
            }
            #expect(model.conversation?.id == 8)
        }
    }

    /// The Files window with the Agent column open beside the list: the column's title and
    /// *New Conversation* in the window's toolbar, over it.
    @Test @MainActor func filesWithAgent() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            let state = WindowState()
            state.go(.folder(3))
            state.showsAgent = true
            let store = AgentStore.of(state)
            try await ScreenTests.show("agent-files\(dark ? "-dark" : "")", MainWindow(library: library, state: state), app: app, dark: dark) {
                store.library?.conversation?.id == 8 && store.library?.isLoading == false
            }
        }
    }

    /// A document in the main window with the Agent column open: the document's toolbar,
    /// then the column's items over it.
    @Test @MainActor func documentWithAgent() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            let state = WindowState()
            state.go(.folder(3))
            state.go(.document(21))
            state.showsAgent = true
            let store = AgentStore.of(state)
            let window = MainWindow(library: library, state: state).defaultAppStorage(DocumentScreenTests.settings(pane: "document"))
            try await ScreenTests.show("agent-document-main\(dark ? "-dark" : "")", window, app: app, dark: dark) {
                store.document?.conversation?.id == 7 && store.document?.isLoading == false
            }
        }
    }

    /// A document's own window with the Agent column open, laid out as `DocumentWindow` lays
    /// it, on a window state the test holds.
    @Test @MainActor func documentWindowWithAgent() async throws {
        for dark in [false, true] {
            let app = Self.app()
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            let models = try DocumentScreenTests.models(21, app: app, library: library)
            let state = WindowState()
            state.go(.document(21))
            state.isDocumentWindow = true
            state.showsAgent = true
            let store = AgentStore.of(state)
            let window = DocumentView(documentID: 21, library: library, state: state, models: models)
                .inspector(isPresented: Bindable(state).showsAgent) {
                    AgentColumn(library: library, state: state)
                        .inspectorColumnWidth(min: 320, ideal: 380, max: 560)
                }
                .environment(state)
                .defaultAppStorage(DocumentScreenTests.settings(pane: "document"))
            try await ScreenTests.show("agent-own-window\(dark ? "-dark" : "")", window, app: app, dark: dark) {
                models.editor.isLoaded && store.document?.conversation?.id == 7 && store.document?.isLoading == false
            }
        }
    }

    /// The Files window at its minimum size with the Agent column open: the Files toolbar's
    /// own items stay, the search field and the Agent toggle included; the column's title
    /// and *New Conversation* are the ones that give way to the toolbar's overflow, where
    /// the title is *Conversations* and opens the list from the column. Closed, the column
    /// leaves no item in the toolbar.
    @Test @MainActor func filesWithAgentAtMinimumSize() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.go(.folder(3))
        state.showsAgent = true
        let store = AgentStore.of(state)
        let controller = NSHostingController(rootView: AnyView(MainWindow(library: library, state: state).environment(app)))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1400, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        NSWindow.allowsAutomaticWindowTabbing = false
        window.tabbingMode = .disallowed
        window.contentViewController = controller
        window.toolbarStyle = .unified
        window.setContentSize(CGSize(width: 1400, height: 760))
        window.orderFrontRegardless()
        defer { window.close() }
        try await AgentFixTests.wait { store.library?.conversation?.id == 8 && window.toolbar != nil }
        let toolbar = try #require(window.toolbar)
        // The search field's item holds AppKit's field.
        func holdsSearchField(_ view: NSView) -> Bool {
            view is NSSearchField || view.subviews.contains(where: holdsSearchField)
        }
        let own = ["files.new_document", "files.new_folder", "menu.upload", "agent.title"].map { String(localized: String.LocalizationValue($0)) }
        // Wide, the column's two items stand in the toolbar too.
        try await AgentFixTests.wait { (toolbar.visibleItems ?? []).contains { $0.label == String(localized: "agent.new") } }
        window.setContentSize(CGSize(width: 900, height: 600))
        window.layoutIfNeeded()
        // The column's two items are the ones in the overflow, each a menu item that acts:
        // *Conversations*, never the open conversation's title, and New Conversation.
        let overflowed = { toolbar.items.filter { $0.view != nil && !(toolbar.visibleItems ?? []).contains($0) } }
        try await AgentFixTests.wait { overflowed().count == 2 }
        let visible = toolbar.visibleItems ?? []
        for label in own {
            #expect(visible.contains { $0.label == label }, "\(label)")
        }
        #expect(visible.contains { $0.view.map(holdsSearchField) == true })
        let overflow = overflowed()
        for item in overflow {
            #expect(item.menuFormRepresentation?.isEnabled == true)
        }
        let titles = overflow.compactMap { $0.menuFormRepresentation?.title }
        #expect(Set(titles) == [String(localized: "agent.threads"), String(localized: "agent.new")])
        // Chosen there, *Conversations* opens the list, from the column: the title has no view
        // in the toolbar to stand under.
        let conversations = try #require(overflow.first { $0.menuFormRepresentation?.title == String(localized: "agent.threads") }?.menuFormRepresentation)
        let action = try #require(conversations.action)
        #expect(NSApp.sendAction(action, to: conversations.target, from: conversations))
        // A popover is a child window of its anchor's window: found there, never on screen,
        // where another suite's popover can show at the same time.
        let shownPopover = { window.childWindows?.first { $0.className.contains("Popover") && $0.isVisible } }
        try await AgentFixTests.wait { shownPopover() != nil }
        let popover = try #require(shownPopover())
        #expect(popover.frame.intersects(window.frame))
        // Chosen again, it closes the list.
        #expect(NSApp.sendAction(action, to: conversations.target, from: conversations))
        try await AgentFixTests.wait { !popover.isVisible }
        // The list holds the keys: End and Return start a conversation, and the list closes.
        #expect(NSApp.sendAction(action, to: conversations.target, from: conversations))
        try await AgentFixTests.wait { shownPopover() != nil }
        let keyed = try #require(shownPopover())
        try await AgentFixTests.wait { keyed.firstResponder is NSView }
        keyed.sendEvent(try AgentFixTests.functionKey(119, NSEndFunctionKey, in: keyed))
        keyed.sendEvent(try AgentFixTests.returnKey(keyed))
        try await AgentFixTests.wait { !keyed.isVisible && store.library?.detail == nil }
        // Escape closes it.
        #expect(NSApp.sendAction(action, to: conversations.target, from: conversations))
        try await AgentFixTests.wait { shownPopover() != nil }
        let escaped = try #require(shownPopover())
        try await AgentFixTests.wait { escaped.firstResponder is NSView }
        escaped.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: escaped.windowNumber,
            context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        )))
        try await AgentFixTests.wait { !escaped.isVisible }
        // Closed, the column takes its items with it; the inspector keeps its content.
        state.showsAgent = false
        try await AgentFixTests.wait { !toolbar.items.contains { $0.label == String(localized: "agent.new") } }
    }

    // MARK: Add to Notes

    /// Document 13, a PDF parsed, beside conversation 7, and the notes of 13 and 21 as a server
    /// keeps them: read back as the last save wrote them, whose ETag each save moves on. With
    /// `failingSave` every save of them is refused with a 500.
    static func paperRoute(failingSave: Bool = false, recording requests: Locked<[(String, Data)]>) -> @Sendable (String, String) -> StubURLProtocol.Answer? {
        { method, path in
            let text = { (body: String, etag: String) in
                StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": "\"\(etag)\""], body: Data(body.utf8))
            }
            for (id, fixture) in [(13, ""), (21, DocumentScreenTests.notes)] where path == "/v1/library/documents/\(id)/notes.md" {
                if method == "PUT", failingSave {
                    return .json(#"{"error": {"type": "server_error", "message": "The notes could not be written."}}"#, status: 500)
                }
                let saves = failingSave ? [] : requests.withLock { $0.filter { $0.0 == "PUT \(path)" }.map(\.1) }
                return text(saves.last.map { String(decoding: $0, as: UTF8.self) } ?? fixture, "n\(id)-\(saves.count)")
            }
            switch (method, path) {
            case ("GET", "/v1/library/documents/13"): return .json(DocumentScreenTests.row(13))
            case ("GET", "/v1/library/documents/13/doc.md"): return text(DocumentScreenTests.paper, "d13")
            case ("GET", "/v1/library/documents/13/original"):
                return StubURLProtocol.Answer(headers: ["Content-Type": "application/pdf", "Content-Length": String(DocumentScreenTests.pdf.count)], body: DocumentScreenTests.pdf)
            case ("GET", "/api/library/documents/13/conversations"):
                return .json(#"{"conversations": [{"id": 7, "title": "第 2 節重點整理", "model": "m-1", "updated_at": "2026-12-10T16:05:00Z"}]}"#)
            default: return nil
            }
        }
    }

    /// *Add to Notes* where the reader is (docs/mac.md § Windows and menus, *The Agent*): on
    /// the Document pane the notes open beside it, on the Notes pane they stay, each with the
    /// blocks added at their end; on a PDF's Original the pane stays, the notes, which no pane
    /// read, are read first, and the column shows the status note with its Undo.
    @Test @MainActor func addToNotesFollowsThePane() async throws {
        let added = "## 第 2 節重點\n\n- **IaaS**：租用運算、儲存與網路，作業系統以上自行管理。"
        let runs: [(pane: String, id: Int, dark: Bool)] = [
            ("document", 21, false), ("document", 21, true), ("notes", 21, false), ("original", 13, false), ("original", 13, true),
        ]
        for run in runs {
            let requests = Locked<[(String, Data)]>([])
            let app = Self.app(recording: requests, route: Self.paperRoute(recording: requests))
            let library = try #require(app.library)
            await app.loadMe()
            await library.load()
            let state = WindowState()
            state.go(.folder(run.id == 21 ? 3 : nil))
            state.go(.document(run.id))
            state.showsAgent = true
            let store = AgentStore.of(state)
            let defaults = DocumentScreenTests.settings(pane: run.pane)
            let saved = { requests.withLock { $0.last { $0.0 == "PUT /v1/library/documents/\(run.id)/notes.md" } } }
            let blockAdded = String(localized: "editor.status.block_added", table: "Core")
            var asked = false
            // Which panes of the text show, once the blocks are in.
            var shown: (document: Bool, notes: Bool)?
            var before: NSBitmapImageRep?
            var pill = false
            // Read once: `show` asks again after the check holds, and a picture is costly.
            var read = false
            let name = "agent-add-to-notes-\(run.pane)\(run.dark ? "-dark" : "")"
            try await ScreenTests.show(name, MainWindow(library: library, state: state).defaultAppStorage(defaults), app: app, dark: run.dark) { window in
                if read {
                    return true
                }
                guard let link = state.documentLink, link.documentID == run.id, link.hasNotes(), let editor = link.editor,
                      store.document?.conversation?.id == 7, store.document?.isLoading == false, store.document?.lastEventID == 6 else { return false }
                if !asked {
                    // Read beside the text; on the Original, which shows none, not read yet.
                    guard run.pane == "original" ? !editor.notes.isLoaded : editor.notes.isLoaded else { return false }
                    asked = true
                    // The note stays for the picture, past the 8 s it stays for the reader.
                    editor.undoNoteSeconds = 120
                    before = AgentFixTests.foot(window)
                    link.addToNotes(added)
                    return false
                }
                guard saved() != nil, editor.status?.text == blockAdded, !editor.notes.isDirty else { return false }
                let presence = EditorPresence.shared
                shown = (presence.shows(.document, of: editor), presence.shows(.notes, of: editor))
                // The column's note, not the editor's, over the thread's foot: the column draws
                // it only where no pane of the text does.
                let foot = before.flatMap { AgentFixTests.drawn(over: $0, in: window) }
                pill = (foot?.rows ?? 0) > 20 && foot?.accent != nil
                read = run.pane != "original" || pill
                return read
            }
            let body = String(decoding: try #require(saved()).1, as: UTF8.self)
            #expect(body.hasSuffix(added) || body.hasSuffix(added + "\n"), "\(body)")
            switch run.pane {
            case "document":
                #expect(shown?.document == true && shown?.notes == true)
                #expect(defaults.bool(forKey: "editor.notes.beside"))
            case "notes":
                #expect(shown?.document == false && shown?.notes == true)
            default:
                #expect(shown?.document == false && shown?.notes == false)
            }
            #expect(pill == (run.pane == "original"))
        }
    }

    // MARK: What the column does with the window

    /// An ask that waits lands in the composer and is cleared from the window.
    @Test @MainActor func aWaitingAskIsTakenIntoTheComposer() async throws {
        let requests = Locked<[(String, Data)]>([])
        let app = Self.app(recording: requests)
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.go(.document(21))
        // The document beside lends the section's text.
        state.documentLink = DocumentLink(documentID: 21, sectionMarkdown: { $0.id == "s2" ? "## 2. 服務模型\n\nIaaS、PaaS、SaaS。" : nil }, showSection: { _ in }, reload: {})
        state.pendingAsk = AgentAsk(selection: "雲端運算把運算、儲存與網路資源抽象成服務。", section: AgentAsk.Section(id: "s2", title: "2. 服務模型"), command: nil, send: false)
        let store = AgentStore.of(state)
        try await ScreenTests.show("agent-ask", Self.column(library, state), app: app, size: CGSize(width: 380, height: 760)) {
            state.pendingAsk == nil && store.document?.sections.isEmpty == false
        }
        let model = try #require(store.document)
        #expect(model.selection == "雲端運算把運算、儲存與網路資源抽象成服務。")
        #expect(model.sections.map(\.title) == ["2. 服務模型"])
        #expect(model.sections.map(\.markdown) == ["## 2. 服務模型\n\nIaaS、PaaS、SaaS。"])
        #expect(!requests.withLock { $0.contains { $0.0.hasPrefix("POST") } })
    }

    /// A sending ask goes at once to the open conversation, with only what it put there; and
    /// only once the reader agreed to the AI notice.
    @Test @MainActor func aSendingAskSendsOnlyAfterTheNotice() async throws {
        let requests = Locked<[(String, Data)]>([])
        let app = Self.app(recording: requests)
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.go(.document(21))
        let store = AgentStore.of(state)
        // Before the notice: the ask waits in the composer, nothing is sent.
        state.pendingAsk = AgentAsk(selection: "first passage", section: nil, command: "translate", send: true)
        try await ScreenTests.show("agent-ask-held", Self.column(library, state), app: app, size: CGSize(width: 380, height: 760)) {
            state.pendingAsk == nil && store.document?.command != nil
        }
        #expect(!app.hasAIConsent)
        #expect(!requests.withLock { $0.contains { $0.0.hasPrefix("POST") } })
        #expect(store.document?.selection == "first passage")

        // Agreed, with an empty composer: the ask goes at once.
        app.agreeToAI()
        let model = try #require(store.document)
        model.removeSelection()
        model.command = nil
        state.pendingAsk = AgentAsk(selection: "second passage", section: nil, command: "translate", send: true)
        let posted = { requests.withLock { $0.first { $0.0 == "POST /api/conversations/7/messages" } } }
        try await ScreenTests.show("agent-ask-sent", Self.column(library, state), app: app, size: CGSize(width: 380, height: 760)) {
            posted() != nil
        }
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(posted()).1)
        #expect(body["selection"]?.string == "second passage")
        #expect(body["command"]?.string == "translate")
    }

    /// Return in the field sends, and a send waits for the AI notice: the window holds it and
    /// asks; agreed, the held send goes to the stub.
    @Test @MainActor func returnSendsOnlyAfterTheNotice() async throws {
        let requests = Locked<[(String, Data)]>([])
        let app = Self.app(recording: requests)
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.go(.document(21))
        let store = AgentStore.of(state)
        try await ScreenTests.show("agent-return", Self.column(library, state), app: app, size: CGSize(width: 380, height: 760)) { window in
            guard let model = store.document, !model.isLoading, model.conversation?.id == 7, model.lastEventID == 6 else { return false }
            if model.draft.isEmpty {
                guard let text = AgentFixTests.field(in: window) else { return false }
                model.draft = "hello"
                text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            }
            return state.showsAIConsent
        }
        #expect(state.heldAction != nil)
        #expect(!requests.withLock { $0.contains { $0.0.hasPrefix("POST") } })
        #expect(store.document?.draft == "hello")

        // Agreed, as MainWindow's sheet does: the held send goes.
        app.agreeToAI()
        state.heldAction?()
        state.heldAction = nil
        let posted = { requests.withLock { $0.first { $0.0 == "POST /api/conversations/7/messages" } } }
        for _ in 0..<100 where posted() == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(posted()).1)
        #expect(body["text"]?.string == "hello")
        #expect(store.document?.draft == "")
    }

    /// *New Chat* opens the draft and keeps what the composer holds; one made while the
    /// column was closed is taken when it opens.
    @Test @MainActor func newChatOpensTheDraftAndKeepsTheComposer() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        state.go(.document(21))
        let store = AgentStore.of(state)
        try await ScreenTests.show("agent-new-chat", Self.column(library, state), app: app, size: CGSize(width: 380, height: 760)) {
            guard let model = store.document, !model.isLoading else { return false }
            if model.draft.isEmpty {
                // Once the replay is read: a New Chat during it can bring the conversation
                // back (`AgentModel.stream` opens it again after a cancel).
                guard model.conversation?.id == 7, model.lastEventID == 6 else { return false }
                model.draft = "keep me"
                state.newChatRequest += 1
                return false
            }
            return model.detail == nil
        }
        #expect(store.document?.draft == "keep me")

        // Asked with the column closed: it opens on the draft, not the latest conversation.
        let closed = WindowState()
        closed.go(.document(21))
        closed.newChatRequest = 1
        let closedStore = AgentStore.of(closed)
        try await ScreenTests.show("agent-new-chat-closed", Self.column(library, closed), app: app, size: CGSize(width: 380, height: 760)) {
            closedStore.document?.isLoading == false && closedStore.document?.conversations.isEmpty == false
        }
        #expect(closedStore.document?.detail == nil)
        #expect(closedStore.newChatsTaken == 1)
    }

    /// Opening another folder carries the draft and the open conversation to the model for
    /// that folder, which sends with it.
    @Test @MainActor func aFolderChangeCarriesTheDraft() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        let state = WindowState()
        let store = AgentStore.of(state)
        try await ScreenTests.show("agent-folder-change", Self.column(library, state), app: app, size: CGSize(width: 380, height: 760)) {
            guard let model = store.library else { return false }
            if model.scope == .library(folderID: nil) {
                guard model.conversation?.id == 8, !model.isLoading else { return false }
                if model.draft.isEmpty {
                    model.draft = "carry me"
                    state.go(.folder(3))
                }
                return false
            }
            return true
        }
        let model = try #require(store.library)
        #expect(model.scope == .library(folderID: 3))
        #expect(model.draft == "carry me")
        #expect(model.conversation?.id == 8)
    }

    /// The agent's links: a folder or a document of the library moves the window; the web's
    /// do not; a folder the library does not hold is *All Files*.
    @Test @MainActor func linksToTheLibraryMoveTheWindow() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await library.load()
        #expect(AgentPanel.place(for: try #require(URL(string: "/files?folder=3")), in: library) == .folder(3))
        #expect(AgentPanel.place(for: try #require(URL(string: "/files?document=21")), in: library) == .document(21))
        #expect(AgentPanel.place(for: try #require(URL(string: "/files?folder=999")), in: library) == .folder(nil))
        #expect(AgentPanel.place(for: try #require(URL(string: "#2-服務模型".addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "")), in: library) == nil)

        // A section link's address takes its anchor there and back, a CJK one and one with a
        // slash or a space alike.
        for anchor in ["2-服務模型", "s2", "a/b c", "p3-b12"] {
            let url = try #require(AgentInline.sectionURL(anchor))
            #expect(url.scheme == AgentInline.sectionScheme)
            #expect(AgentInline.anchor(ofSection: url) == anchor)
        }

        let runs = AgentInline.runs("見 [雲端](/files?folder=3) 與 https://example.com/a_b. 或 <https://example.org> 或 [x](javascript:alert(1))")
        #expect(runs == [
            .plain("見 "),
            .link(label: "雲端", url: try #require(URL(string: "/files?folder=3"))),
            .plain(" 與 "),
            .link(label: "https://example.com/a_b", url: try #require(URL(string: "https://example.com/a_b"))),
            .plain(". 或 "),
            .link(label: "https://example.org", url: try #require(URL(string: "https://example.org"))),
            .plain(" 或 [x](javascript:alert(1))"),
        ])
    }
}
