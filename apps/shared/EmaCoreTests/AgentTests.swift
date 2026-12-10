import Foundation
import Testing
@testable import EmaPaper

private func json(_ text: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

private func body(_ data: Data) -> JSONValue {
    (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
}

/// Recorded frames, as the stream sends them, in one turn's log.
private func log(_ frames: [(String, String)]) -> EventLog {
    var events = EventLog()
    for (event, data) in frames {
        events.append(ChatEvent(event: event, data: json(data)))
    }
    return events
}

private func conversationRecord(_ text: String) -> ConversationDetail {
    try! APIClient.decoder.decode(ConversationDetail.self, from: Data(text.utf8))
}

private func steps(_ item: ThreadItem) -> [StepItem]? {
    if case .steps(let steps, _) = item.kind { steps } else { nil }
}

private func isLive(_ item: ThreadItem) -> Bool {
    if case .steps(_, true) = item.kind { true } else { false }
}

private func tool(_ step: StepItem) -> ToolStep? {
    if case .tool(let tool) = step { tool } else { nil }
}

// MARK: Steps

@Suite struct StepsTests {
    @Test func aShellCommandIsReadByItsFirstProgramPastTheCd() {
        let read = Steps.read("bash", json(#"{"command": "cd \"/workspace/files/DL/iBOT.pdf\" && sed -n 16,60p doc.md | head"}"#))
        #expect(read.kind == .read)
        #expect(read.target == "doc.md")
        #expect(read.lines == .init(from: 16, to: 60))
        #expect(read.cwd == "/workspace/files/DL/iBOT.pdf")
        // The document's own file, by its Files path, for the library's card.
        #expect(read.document == "DL/iBOT.pdf")

        let search = Steps.readShell(#"grep -n -C 2 "loss\|objective" doc.md"#)
        #expect(search.kind == .search && search.target == "loss|objective" && search.file == "doc.md")

        #expect(Steps.readShell(#"LC_ALL=C python3 -c "print(1)""#).target == "python3")
        #expect(Steps.readShell("tail -n +5 notes.md").lines == .init(from: 5, to: nil))
        #expect(Steps.readShell("tail -20 notes.md").last == 20)
        #expect(Steps.readShell("head -n 3 a.txt").lines == .init(from: 1, to: 3))
        #expect(Steps.readShell("sed -i 's/a/b/' doc.md").kind == .edit)
        #expect(Steps.readShell("ls -la figures 2>/dev/null").kind == .list)
        #expect(Steps.readShell("wc -l doc.md").kind == .count)
        #expect(Steps.readShell("pandoc doc.md -o out.docx").target == "pandoc doc.md")
        #expect(Steps.read("bash", json(#"{"restart": true}"#)).kind == .restart)
    }

    @Test func toolCallsAreReadAsTheirSteps() {
        let view = Steps.read(Steps.editorTool, json(#"{"command": "view", "path": "/workspace/files/a.pdf/doc.md", "view_range": [10, -1]}"#))
        #expect(view.kind == .read && view.lines == .init(from: 10, to: nil) && view.document == "a.pdf")
        #expect(Steps.read(Steps.editorTool, json(#"{"command": "str_replace", "path": "notes.md"}"#)).kind == .edit)
        #expect(Steps.read("view_page", json(#"{"page": 4}"#)).page == 4)
        #expect(Steps.read("convert_file", json(#"{"path": "/workspace/files/in/x.pdf", "retry": true}"#)) == Step(.retry, "x.pdf"))
        #expect(Steps.read("download_file", json(#"{"url": "https://example.invalid/p.pdf"}"#)).target == "https://example.invalid/p.pdf")
        let move = Steps.read("move", json(#"{"paths": ["a.pdf", "b.pdf", "c.pdf"], "to": "/workspace/files/DL/"}"#))
        #expect(move.kind == .move && move.items == 3 && move.place == "DL" && move.target.isEmpty)
        #expect(Steps.read("trash", json(#"{"paths": ["/workspace/files/DL/a.pdf/doc.md"]}"#)) == Step(.trash, "DL/a.pdf"))
        #expect(Steps.read("list_files", json(#"{"trash": true}"#)).trash)
        #expect(Steps.read("mystery", .object([:])) == Step(.tool, "mystery"))
    }

    @Test func aGroupIsCountedByKindInTheSummarysOrderABatchByItsItems() {
        func call(_ id: String, _ name: String, _ input: String) -> StepItem {
            .tool(ToolStep(key: id, id: id, step: Steps.read(name, json(input)), status: .ok, output: nil, command: nil, card: nil, added: nil, library: nil))
        }
        let group: [StepItem] = [
            call("1", Steps.editorTool, #"{"command": "str_replace", "path": "doc.md"}"#),
            call("2", "bash", #"{"command": "cat doc.md"}"#),
            .note(key: "n", text: "thinking"),
            call("3", "bash", #"{"command": "grep x doc.md"}"#),
            call("4", "move", #"{"paths": ["a", "b", "c"], "to": "DL"}"#),
            call("5", "bash", #"{"command": "sed -n 1,2p doc.md"}"#),
        ]
        let counts = StepLabels.counts(group)
        #expect(counts.map(\.kind) == [.read, .search, .edit, .move])
        #expect(counts.map(\.count) == [2, 1, 1, 3])
    }

    @Test func aDiffDropsItsHeaderAndKeepsItsHunks() {
        let lines = Steps.parseDiff("diff --git a/doc.md b/doc.md\n--- a/doc.md\n+++ b/doc.md\n@@ -1,2 +1,2 @@\n context\n-old\n+new\n+more\n")
        #expect(lines.map(\.kind) == [.hunk, .context, .removed, .added, .added])
        #expect(Steps.addedLines(lines) == 2)
        #expect(Steps.diffFromInput(json(#"{"old_str": "a\nb", "new_str": "c"}"#)).map(\.kind) == [.removed, .removed, .added])
    }

    /// Revert reverts the edit's commit; Apply again reverts what the revert made, and so on.
    @Test func aCardsRevertsChainThroughTheCommitsTheyMade() {
        let card = EditCard(toolUseID: "u1", path: "doc.md", lines: [], commit: "c0")
        var state = CardState()
        #expect(state.target(for: card) == "c0")
        state = state.toggled(made: "c1")
        #expect(state.reverted && state.target(for: card) == "c1")
        state = state.toggled(made: "c2")
        #expect(!state.reverted && state.target(for: card) == "c2")
        state = state.toggled(made: "c3")
        #expect(state.reverted && state.target(for: card) == "c3")
        // A card rebuilt from the record alone has nothing to revert.
        #expect(CardState().target(for: EditCard(toolUseID: "u2", path: "", lines: [], commit: nil)) == nil)
    }
}

// MARK: The thread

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

    @Test func theRecordDrawsFinishedTurnsAndTheStreamPastTheLastStoredCall() throws {
        let built = ChatThread.build(conversationRecord(Self.detail), events: log([
            ("tool_use", #"{"id": "u2", "name": "bash", "input": {}, "turn_id": "t3"}"#),
            ("tool_result", #"{"id": "u2", "name": "bash", "is_error": false, "output": "ok", "turn_id": "t3"}"#),
            ("text_delta", #"{"text": "Stream", "turn_id": "t3"}"#),
        ]))
        #expect(built.items.map(\.id) == [
            "tt1-user", "tt1-think-0-0-group", "tt1-text-0-1", "tt1-tool-u1-group", "tt1-text-1-0", "tt1-foot",
            "tt2-user", "tt2-cancelled",
            "tt3-user", "tt3-text-0-0", "tt3-tool-u2-group", "tt3-live-0", "tt3-working",
        ])
        #expect(built.liveTurns == ["t3"])
        guard case .user(let message) = built.items[0].kind else {
            Issue.record("not a user message")
            return
        }
        #expect(message.text == "Move this" && message.selection == "the selected passage" && message.sections == ["Results"])
        #expect(message.attachments.map(\.index) == [0, 1] && message.attachments.map(\.image) == [true, false])
        // The library step keeps its undo record; the finished answer's foot its credits.
        #expect(tool(steps(built.items[3])![0])?.library == json(#"{"type": "trash", "items": [{"kind": "file", "id": 34}]}"#))
        #expect(built.items[5].kind == .foot(.init(turnID: "t1", text: "Done: $x^2$.", used: nil, credits: 1.5)))
        // The stored round's call took its result from the stream; it is no longer in flight.
        #expect(tool(steps(built.items[10])![0])?.status == .ok)
        #expect(!isLive(built.items[10]))
    }

    @Test func beforeAnyEventARunningTurnsTrailingGroupIsLive() {
        let built = ChatThread.build(conversationRecord(Self.detail), events: EventLog())
        #expect(built.items.suffix(2).map(\.id) == ["tt3-text-0-0", "tt3-tool-u2-group"])
        #expect(isLive(built.items.last!))
        #expect(tool(steps(built.items.last!)![0])?.status == .pending)
    }

    private static let empty = #"{"conversation": {"id": 3, "title": "", "model": null, "updated_at": "2026-12-06T08:05:00Z"}, "messages": [], "turns": []}"#

    @Test func aRetryDropsWhatTheAbandonedAttemptStreamed() {
        let built = ChatThread.build(conversationRecord(Self.empty), events: log([
            ("text_delta", #"{"text": "First round.", "turn_id": "t1"}"#),
            ("tool_use", #"{"id": "u1", "name": "bash", "input": {"command": "cat doc.md"}, "turn_id": "t1"}"#),
            ("tool_result", #"{"id": "u1", "name": "bash", "is_error": true, "output": "no", "turn_id": "t1"}"#),
            ("text_delta", #"{"text": "Half an ans", "turn_id": "t1"}"#),
            ("tool_use", #"{"id": "u2", "name": "bash", "input": {}, "turn_id": "t1"}"#),
            ("retry", #"{"turn_id": "t1"}"#),
            ("text_delta", #"{"text": "The whole answer.", "turn_id": "t1"}"#),
        ]))
        #expect(built.items.map(\.kind).compactMap { kind -> String? in
            if case .text(let text) = kind { text } else { nil }
        } == ["First round.", "The whole answer."])
        #expect(steps(built.items[1])?.count == 1)
        #expect(tool(steps(built.items[1])![0])?.status == .error)
    }

    /// A subagent's steps are its card's, from its events while it runs and from the
    /// result's record once stored; its own retry restarts only its call.
    @Test func aSubagentsStepsAreItsCards() {
        let running = ChatThread.build(conversationRecord(Self.empty), events: log([
            ("tool_use", #"{"id": "s1", "name": "subagent", "input": {"name": "translator", "task": "Pages 1-3"}, "turn_id": "t1"}"#),
            ("tool_use", #"{"id": "v1", "name": "view_page", "input": {"page": 1}, "parent": "s1", "turn_id": "t1"}"#),
            ("tool_result", #"{"id": "v1", "name": "view_page", "is_error": false, "output": "(image)", "parent": "s1", "turn_id": "t1"}"#),
            ("tool_use", #"{"id": "v2", "name": "view_page", "input": {"page": 2}, "parent": "s1", "turn_id": "t1"}"#),
            ("retry", #"{"parent": "s1", "turn_id": "t1"}"#),
        ]))
        guard case .subagent(let card) = running.items.first?.kind else {
            Issue.record("no card")
            return
        }
        #expect(card.name == "translator" && card.status == .running)
        #expect(card.steps.compactMap { tool($0)?.step.page } == [1])
        // A running subagent is the turn's last item: no *Working…* after it.
        #expect(running.items.count == 1)

        let record = #"{"name": "translator", "model": null, "tool_calls": 7, "elapsed_ms": 108000, "steps": [{"type": "note", "text": "ok"}, {"type": "tool", "id": "e1", "name": "str_replace_based_edit_tool", "input": {"command": "str_replace", "path": "doc.md", "old_str": "a", "new_str": "b"}, "is_error": false}]}"#
        let done = ChatThread.build(conversationRecord(Self.empty), events: log([
            ("tool_use", #"{"id": "s1", "name": "subagent", "input": {"name": "translator", "task": "Pages 1-3"}, "turn_id": "t1"}"#),
            ("edit", #"{"path": "/workspace/files/a.pdf/doc.md", "commit": "c9", "diff": "@@ -1 +1 @@\n-a\n+b\n", "tool_use_id": "e1", "parent": "s1", "turn_id": "t1"}"#),
            ("tool_result", #"{"id": "s1", "name": "subagent", "is_error": false, "output": "Translated 12 blocks.", "subagent": \#(record), "turn_id": "t1"}"#),
            ("turn_done", #"{"turn_id": "t1"}"#),
        ]))
        guard case .subagent(let stored) = done.items.first?.kind else {
            Issue.record("no card")
            return
        }
        #expect(stored.status == .ok && stored.toolCalls == 7 && stored.elapsedMilliseconds == 108000 && stored.report == "Translated 12 blocks.")
        // Its write joins its `edit` event: a diff card with the commit to revert.
        #expect(tool(stored.steps[1])?.card?.commit == "c9")
        #expect(tool(stored.steps[1])?.added == 1)
    }

    /// A command opens its answer's first group with the skill it ran; memory lines and the
    /// foot follow the last answer, with what the turn used.
    @Test func aCommandsSkillStepMemoryLinesAndTheUsedLine() {
        let record = """
            {"conversation": {"id": 3, "title": "", "model": null, "updated_at": "2026-12-06T08:05:00Z"},
             "messages": [
               {"id": 1, "role": "user", "turn_id": "t1", "content": [{"type": "text", "text": "/translate zh-TW"}, {"type": "text", "context": "skill", "skill": "translate"}]},
               {"id": 2, "role": "assistant", "turn_id": "t1", "content": [{"type": "tool_use", "id": "u1", "name": "bash", "input": {"command": "sed -n 1,40p doc.md"}}]},
               {"id": 3, "role": "user", "turn_id": "t1", "content": [{"type": "tool_result", "tool_use_id": "u1", "content": "# Title"}]},
               {"id": 4, "role": "assistant", "turn_id": "t1", "content": [{"type": "text", "text": "Translated."}]}],
             "turns": [{"id": "t1", "kind": "message", "status": "succeeded", "error": null, "finished_at": "2026-12-06T08:00:04Z"}]}
            """
        let built = ChatThread.build(conversationRecord(record), events: log([
            ("turn_start", #"{"kind": "message", "instructions": true, "memory_ids": [4, 9], "turn_id": "t1"}"#),
            ("memory", #"{"tool_use_id": "m1", "action": "saved", "memory": {"id": 12, "kind": "term", "text": "query → 查詢", "document_id": null, "pinned": false}, "previous": null, "turn_id": "t1"}"#),
        ]))
        #expect(built.items.map(\.id) == ["tt1-user", "tt1-skill-group", "tt1-text-1-0", "tt1-memory-m1", "tt1-foot"])
        guard case .foot(let foot) = built.items.last?.kind else {
            Issue.record("no foot")
            return
        }
        #expect(foot.used == UsedContext(instructions: true, memoryIDs: [4, 9]))
    }

    @Test func aCompactionIsADividerEverythingAboveIsDimmedUnder() {
        let record = """
            {"conversation": {"id": 3, "title": "", "model": null, "updated_at": "2026-12-06T08:05:00Z"},
             "messages": [
               {"id": 1, "role": "user", "turn_id": "t1", "content": [{"type": "text", "text": "Hi"}]},
               {"id": 2, "role": "assistant", "turn_id": "t1", "content": [{"type": "text", "text": "Hello."}]},
               {"id": 3, "role": "user", "turn_id": "t2", "content": [{"type": "text", "text": "/compact keep the proofs"}]},
               {"id": 4, "role": "assistant", "turn_id": "t2", "content": [{"type": "text", "text": "Summary written."}]},
               {"id": 5, "role": "user", "turn_id": "t2", "content": [{"type": "text", "context": "summary", "text": "The summary."}]}],
             "turns": [
               {"id": "t1", "kind": "message", "status": "succeeded", "error": null, "finished_at": "2026-12-06T08:00:04Z"},
               {"id": "t2", "kind": "compact", "status": "succeeded", "error": null, "finished_at": "2026-12-06T08:01:04Z", "credits": 2}]}
            """
        let built = ChatThread.build(conversationRecord(record), events: EventLog())
        #expect(built.items.map(\.id) == ["tt1-user", "tt1-text-0-0", "tt1-foot", "tt2-compact"])
        #expect(built.items.last?.kind == .compact(.init(turnID: "t2", focus: "keep the proofs", summary: "The summary.", credits: 2)))
        #expect(built.dimBefore == 3)
    }

    @Test func aFailedTurnIsSaidInTheReadersWords() {
        #expect(ChatThread.turnErrorKey("out_of_credits") == "agent.turn_error.out_of_credits")
        #expect(ChatThread.turnErrorKey("The turn made more than 200 tool calls") == "agent.turn_error.too_many_steps")
        #expect(ChatThread.turnErrorKey("This conversation's history is too large", library: true) == "agent.turn_error.history_full_library")
        #expect(ChatThread.turnErrorKey("KeyError: 'x'") == "agent.turn_error.generic")
    }

    @Test func aMemoryLinesStateIsReadFromTheMemoriesAsTheyAre() {
        let snapshot = MemorySnapshot(id: 12, kind: "term", text: "query → 查詢", documentID: nil, pinned: false)
        let saved = MemoryLine(toolUseID: "m1", action: .saved, memory: snapshot, previous: nil)
        let row = ChatMemory(id: 12, kind: "term", text: "query → 查詢", sourceRef: "m1")
        #expect(ChatThread.memoryLineState(saved, memories: nil) == .loading)
        #expect(ChatThread.memoryLineState(saved, memories: [row]) == .saved(row))
        #expect(ChatThread.memoryLineState(saved, memories: []) == .removed)
        #expect(ChatThread.memoryLineState(saved, memories: [], undoneHere: true) == .unsaved)
        let twin = ChatMemory(id: 30, kind: "term", text: "query → 查詢")
        #expect(ChatThread.memoryLineState(saved, memories: [twin]) == .elsewhere(twin))

        let before = MemorySnapshot(id: 12, kind: "term", text: "query → 詢問", documentID: nil, pinned: false)
        let updated = MemoryLine(toolUseID: "m2", action: .updated, memory: snapshot, previous: before)
        #expect(ChatThread.memoryLineState(updated, memories: [row]) == .updated(row))
        let back = ChatMemory(id: 12, kind: "term", text: "query → 詢問")
        #expect(ChatThread.memoryLineState(updated, memories: [back]) == .reverted(back))

        let forgotten = MemoryLine(toolUseID: "m3", action: .forgotten, memory: snapshot, previous: nil)
        #expect(ChatThread.memoryLineState(forgotten, memories: []) == .forgotten)
        let again = ChatMemory(id: 40, kind: "term", text: "query → 查詢", sourceRef: "m3")
        #expect(ChatThread.memoryLineState(forgotten, memories: [again]) == .restored(again))
    }
}

// MARK: The composer's rules

@Suite struct ComposerRulesTests {
    private static let options = [
        CommandOption(name: "translate", description: "Translate the document", hint: "[language]", group: .skill),
        CommandOption(name: "fix-math", description: "Repair formulas", hint: "", group: .skill),
        CommandOption(name: "compact", description: "Compact this conversation", hint: "[focus]", group: .builtin),
        CommandOption(name: "rename", description: "Rename this conversation", hint: "[name]", group: .builtin),
    ]

    @Test func aCommandIsTypedAtTheStartAndMatchedByNameThenDescription() {
        #expect(ComposerRules.commandQuery("/Tr") == "tr")
        #expect(ComposerRules.commandQuery("/translate zh") == nil)
        #expect(ComposerRules.commandQuery("hello /x") == nil)
        #expect(ComposerRules.matchCommands(Self.options, "").map(\.name) == ["translate", "fix-math", "compact", "rename"])
        // Names that start with the term first, then those that hold it in their description.
        #expect(ComposerRules.matchCommands(Self.options, "co").map(\.name) == ["compact", "rename"])
        #expect(ComposerRules.matchCommands(Self.options, "conversation").map(\.name) == ["compact", "rename"])
        #expect(ComposerRules.matchCommands(Self.options, "re").map(\.name) == ["fix-math", "rename"])
    }

    @Test func aDraftTypedWholeAsACommandIsThatCommand() {
        let typed = ComposerRules.typedCommand("/translate 繁體中文 keep terms", options: Self.options)
        #expect(typed?.option.name == "translate" && typed?.arguments == "繁體中文 keep terms")
        #expect(ComposerRules.typedCommand("/compact", options: Self.options)?.arguments == "")
        #expect(ComposerRules.typedCommand("/unknown x", options: Self.options) == nil)
        #expect(ComposerRules.typedCommand("not / a command", options: Self.options) == nil)
    }

    @Test func theBuiltinsNeedAnOpenConversationForCompactAndRename() {
        #expect(ComposerRules.builtinCommands(conversationOpen: false).map(\.name) == ["new", "init"])
        #expect(ComposerRules.builtinCommands(conversationOpen: true).map(\.name) == ["new", "init", "compact", "rename"])
        let skills = [
            ChatSkill(name: "translate", description: "", argumentHint: nil, userInvocable: true, documentOnly: true),
            ChatSkill(name: "mine", description: "", argumentHint: "[x]", userInvocable: true, documentOnly: false),
            ChatSkill(name: "hidden", description: "", argumentHint: nil, userInvocable: false, documentOnly: false),
        ]
        #expect(ComposerRules.skillCommands(skills, library: false).map(\.name) == ["translate", "mine"])
        #expect(ComposerRules.skillCommands(skills, library: true).map(\.name) == ["mine"])
    }

    @Test func aSectionsHeadingIsClippedAndItsTextGoesWholeOrNotAtAll() {
        #expect(ComposerRules.sectionHeading("3.2 Attention", max: 512) == "3.2 Attention")
        #expect(ComposerRules.sectionHeading("abcdef", max: 4) == "abc…")
        #expect(ComposerRules.sectionText("12345", max: 5) == "12345")
        #expect(ComposerRules.sectionText("123456", max: 5) == nil)
        #expect(ComposerRules.sectionText(nil, max: 5) == nil)
        // Counted in code points, as the server counts: an emoji of two UTF-16 units is one.
        #expect(!ComposerRules.passageTooLong("😀😀", max: 2))
        #expect(ComposerRules.passageTooLong("abc", max: 2))
    }

    @Test func aSendingAskSendsOnlyWhatItJustPutThere() {
        let ask = AgentAsk(selection: "$x$", section: nil, command: "translate", send: true)
        #expect(ComposerRules.decide(ask, held: .init(), running: false, sectionsMax: 4, passageMax: 100) == .send)
        // A draft, a chip left from before or a running turn: it waits.
        #expect(ComposerRules.decide(ask, held: .init(draft: "typing"), running: false, sectionsMax: 4, passageMax: 100) == .focus)
        #expect(ComposerRules.decide(ask, held: .init(sections: ["s1"]), running: false, sectionsMax: 4, passageMax: 100) == .focus)
        #expect(ComposerRules.decide(ask, held: .init(), running: true, sectionsMax: 4, passageMax: 100) == .keep)
        // A passage past the cap is shown, not sent.
        #expect(ComposerRules.decide(ask, held: .init(), running: false, sectionsMax: 4, passageMax: 2) == .focus)
        // A section past the cap is not added; one already there is not counted twice.
        let section = AgentAsk(selection: nil, section: .init(id: "s5", title: "5"), command: nil, send: false)
        #expect(ComposerRules.decide(section, held: .init(sections: ["s1", "s2", "s3", "s4"]), running: false, sectionsMax: 4, passageMax: nil) == .full)
        let again = AgentAsk(selection: nil, section: .init(id: "s4", title: "4"), command: nil, send: false)
        #expect(ComposerRules.decide(again, held: .init(sections: ["s1", "s2", "s3", "s4"]), running: false, sectionsMax: 4, passageMax: nil) == .focus)
    }
}

// MARK: The model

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
    private static let me = try! APIClient.decoder.decode(Me.self, from: Data("""
        {"user": {"id": 7, "email": "reader@example.invalid", "name": null}, "plan": "free", "credits_remaining": 50,
         "chat_min_credits": 1, "default_view": "markdown",
         "limits": {"upload_max_bytes": 1, "accepted_media_types": [], "markdown_media_types": [], "attachment_max_bytes": 1,
                    "attachments_per_message": 8, "attachment_extensions": [], "selection_max_chars": 100,
                    "sections_per_message": 2, "section_heading_max_chars": 8, "trash_retention_days": 30}}
        """.utf8))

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
        model.reading = "the selected passage"
        model.draft = "What is the loss?"
        await model.send(locale: "zh-TW")

        #expect(model.error == nil)
        let requests = sent.withLock { $0 }
        #expect(requests.map { "\($0.0) \($0.1)" } == [
            "POST /api/library/documents/34/conversations",
            "PUT /api/conversations/3",
            "POST /api/conversations/3/messages",
            "GET /api/conversations/3",
            "GET /api/library/documents/34/conversations",
        ])
        #expect(body(requests[1].2) == json(#"{"model": "m-2"}"#))
        #expect(body(requests[2].2) == json(#"{"text": "What is the loss?", "selection": "the selected passage", "attachments": [], "locale": "zh-TW"}"#))
        #expect(model.draft.isEmpty)
        // The passage that went is not carried again.
        #expect(model.selection == nil)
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
        model.reading = "ignored"
        model.draft = "Tidy this folder"
        await model.send(locale: "en")
        #expect(body(message.withLock { $0 }) == json(#"{"text": "Tidy this folder", "attachments": [], "library": {"folder_id": 12, "items": []}, "locale": "en"}"#))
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
        await model.send(locale: "en")
        #expect(model.error == String(localized: "error.insufficient_credits", table: "Core"))
        #expect(model.draft == "Hello")
        refuse.withLock { $0 = false }
        model.error = nil
        await model.send(locale: "en")
        #expect(model.error == nil && model.draft.isEmpty)
        #expect(made.withLock { $0 } == 1)
    }

    @Test @MainActor func whatIsTypedWhileAMessageGoesOutIsKept() async {
        let box = Locked<AgentModel?>(nil)
        let refuse = Locked(true)
        let model = Self.model(scope: .library(folderID: nil)) { request, _ in
            switch (request.httpMethod, request.url!.path()) {
            case ("POST", "/api/library/conversations"): return .json(Self.conversation, status: 201)
            case ("POST", "/api/conversations/3/messages"):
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
        await model.send(locale: "en")
        #expect(model.draft == "Hello\nnext")
        refuse.withLock { $0 = false }
        model.draft = "Hello"
        await model.send(locale: "en")
        #expect(model.draft == "next")
    }

    /// Opening reads the events from 0, the finished turns' too: their diff cards need the
    /// commits. The stream ends the live turn, and the record is read again.
    @Test @MainActor func theStreamReplaysFromZeroAndReadsTheRecordWhenTheTurnEnds() async throws {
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
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/event-stream"], body: Data("""
                    id: 4\nevent: edit\ndata: {"path": "doc.md", "commit": "c1", "diff": "", "tool_use_id": "u1", "turn_id": "t1"}\n\n\
                    id: 20\nevent: text_delta\ndata: {"text": "Live ", "turn_id": "t3"}\n\n\
                    id: 21\nevent: edit\ndata: {"path": "doc.md", "commit": "abc", "diff": "", "tool_use_id": "u5", "turn_id": "t3"}\n\n\
                    id: 21\nevent: edit\ndata: {"path": "doc.md", "commit": "dup", "diff": "", "tool_use_id": "u6", "turn_id": "t3"}\n\n\
                    id: 22\nevent: turn_done\ndata: {"turn_id": "t3"}\n\n
                    """.utf8))
            case "/api/conversations/3":
                return .json(finished.withLock { $0 } ? done : running)
            default:
                return .json("{}", status: 404)
            }
        }
        // Long enough for the read's frames, which arrive line by line, to make one batch.
        model.changeDelay = .milliseconds(50)
        model.onChange = { changes.withLock { $0 += 1 } }
        await model.open(3)
        #expect(model.liveTurnID == "t3")
        await model.stream()
        try await Task.sleep(for: .milliseconds(100))

        #expect(afters.withLock { $0 } == ["after=0"])
        #expect(model.lastEventID == 22)
        // An id already held is never applied twice.
        #expect(model.events.byTurn["t3"]?.count == 3)
        #expect(model.events.byTurn["t1"]?.count == 1)
        // The edits of one read reload the document once.
        let changeCount = changes.withLock { $0 }
        #expect(changeCount == 1)
        #expect(model.liveTurnID == nil)
    }

    /// A New Chat pressed while the replay arrives stays the draft: the turn's end does not
    /// read the conversation left back onto the screen.
    @Test @MainActor func aNewChatDuringTheReplayIsNotReplacedByTheConversationLeft() async throws {
        let reads = Locked(0)
        let streamAsked = Locked(false)
        let newChatPressed = DispatchSemaphore(value: 0)
        let model = Self.model(scope: .document(id: 34)) { request, _ in
            switch request.url!.path() {
            case "/api/conversations/3/events":
                // The replay arrives only once New Chat was pressed.
                streamAsked.withLock { $0 = true }
                _ = newChatPressed.wait(timeout: .now() + 5)
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/event-stream"], body: Data("""
                    id: 20\nevent: text_delta\ndata: {"text": "Live ", "turn_id": "t3"}\n\n\
                    id: 22\nevent: turn_done\ndata: {"turn_id": "t3"}\n\n
                    """.utf8))
            case "/api/conversations/3":
                reads.withLock { $0 += 1 }
                return .json(ChatThreadTests.detail)
            default:
                return .json("{}", status: 404)
            }
        }
        await model.open(3)
        #expect(model.liveTurnID == "t3")
        let streaming = Task { await model.stream() }
        // Until the events were asked for, up to 5 s.
        for _ in 0..<500 where !streamAsked.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        model.startNew()
        newChatPressed.signal()
        await streaming.value

        #expect(model.detail == nil)
        #expect(reads.withLock { $0 } == 1)
    }

    /// `/compact` with a focus, typed or picked, goes as the command with nothing else.
    @Test @MainActor func aCompactDraftIsSentAsTheCommandAlone() async throws {
        let message = Locked(Data())
        let model = Self.model(scope: .library(folderID: 5)) { request, body in
            switch (request.httpMethod, request.url!.path()) {
            case ("POST", "/api/conversations/3/messages"):
                message.withLock { $0 = body }
                return .json(#"{"turn_id": "t9", "message_id": 9}"#, status: 202)
            case ("GET", "/api/conversations/3"): return .json(Self.empty)
            default: return .json(#"{"conversations": []}"#)
            }
        }
        await model.open(3)
        model.draft = "/compact keep the proofs"
        await model.send(locale: "en")
        #expect(body(message.withLock { $0 }) == json(#"{"text": "keep the proofs", "attachments": [], "locale": "en", "command": "compact"}"#))
    }

    /// A picked skill goes as `command` with its arguments, the selection and the sections:
    /// headings clipped, a section's text whole or null.
    @Test @MainActor func anAskedCommandSendsAtOnceWithWhatItCarries() async throws {
        let message = Locked(Data())
        let model = Self.model(scope: .document(id: 34)) { request, body in
            switch (request.httpMethod, request.url!.path()) {
            case ("POST", "/api/library/documents/34/conversations"): return .json(Self.conversation, status: 201)
            case ("POST", "/api/conversations/3/messages"):
                message.withLock { $0 = body }
                return .json(#"{"turn_id": "t1", "message_id": 1}"#, status: 202)
            case ("GET", "/api/conversations/3"): return .json(Self.empty)
            case ("GET", "/api/skills"): return .json(#"{"skills": [{"name": "translate", "description": "Translate", "argument_hint": "[language]", "user_invocable": true, "document_only": true}]}"#)
            default: return .json(#"{"conversations": []}"#)
            }
        }
        model.me = Self.me
        // The reader's own selection in the document does not ride along with an ask's send.
        model.reading = "a passage the reader selected"
        let section = AgentAsk.Section(id: "s1", title: "3.2 Attention mechanisms")
        let outcome = model.apply(AgentAsk(selection: nil, section: section, command: "translate", send: true)) { _ in "## 3.2 Attention\n\nText." }
        #expect(outcome == .send)
        #expect(await model.send(locale: "en", onlyAsked: true))
        #expect(body(message.withLock { $0 }) == json(
            ###"{"text": "", "attachments": [], "locale": "en", "command": "translate", "sections": [{"heading": "3.2 Att…", "text": "## 3.2 Attention\n\nText."}]}"###
        ))
        #expect(model.command == nil && model.sections.isEmpty)

        // A third section past `sections_per_message` (2) is refused whole.
        _ = model.apply(AgentAsk(selection: nil, section: .init(id: "a", title: "A"), command: nil, send: false)) { _ in nil }
        _ = model.apply(AgentAsk(selection: nil, section: .init(id: "b", title: "B"), command: nil, send: false)) { _ in nil }
        #expect(model.apply(AgentAsk(selection: nil, section: .init(id: "c", title: "C"), command: nil, send: true)) { _ in nil } == .full)
        #expect(model.sections.map(\.id) == ["a", "b"])
        #expect(model.notice != nil)
    }

    /// `/rename` with a name renames and sends no message.
    @Test @MainActor func renameSendsNoMessage() async throws {
        let sent = Locked<[String]>([])
        let model = Self.model(scope: .document(id: 34)) { request, body in
            sent.withLock { $0.append("\(request.httpMethod!) \(request.url!.path()) \(String(decoding: body, as: UTF8.self))") }
            switch (request.httpMethod, request.url!.path()) {
            case ("PUT", "/api/conversations/3"): return .json(#"{"id": 3, "title": "Proofs", "model": null, "updated_at": "2026-12-06T08:05:00Z"}"#)
            case ("GET", "/api/conversations/3"): return .json(Self.empty)
            default: return .json(#"{"conversations": []}"#)
            }
        }
        await model.open(3)
        model.draft = "/rename  Proofs "
        #expect(await model.send(locale: "en"))
        let requests = sent.withLock { $0 }
        #expect(requests.contains(#"PUT /api/conversations/3 {"title":"Proofs"}"#))
        #expect(!requests.contains { $0.hasPrefix("POST /api/conversations/3/messages") })
        #expect(model.draft.isEmpty)
    }

    /// An edit is a new version: its request, then the record and the events read again for
    /// the new branch. The pager shows another version with `version`.
    @Test @MainActor func editingAMessageAndPagingItsVersions() async throws {
        let sent = Locked<[(String, String, Data)]>([])
        let record = #"""
            {"conversation": {"id": 3, "title": "", "model": null, "updated_at": "2026-12-06T08:05:00Z"},
             "messages": [{"id": 8, "role": "user", "turn_id": "t2", "content": [{"type": "text", "text": "Second try"}]}],
             "turns": [{"id": "t2", "kind": "message", "status": "succeeded", "error": null, "finished_at": "2026-12-06T08:00:04Z", "versions": ["t1", "t2"]}]}
            """#
        let model = Self.model(scope: .document(id: 34)) { request, body in
            sent.withLock { $0.append((request.httpMethod!, request.url!.path(), body)) }
            switch (request.httpMethod, request.url!.path()) {
            case ("POST", "/api/conversations/3/messages/8/edit"): return .json(#"{"turn_id": "t3", "message_id": 9}"#, status: 202)
            case ("PUT", "/api/conversations/3"): return .json(Self.conversation)
            case ("GET", "/api/conversations/3"): return .json(record)
            default: return .json("{}", status: 404)
            }
        }
        await model.open(3)
        #expect(model.versions(ofTurn: "t2") == ["t1", "t2"])
        guard case .user(let message) = model.items.first?.kind else {
            Issue.record("no message")
            return
        }
        model.beginEdit(message)
        #expect(model.editText == "Second try")
        model.editText = "  "
        #expect(!model.canSaveEdit(message))
        model.editText = "Third try"
        let epoch = model.streamEpoch
        #expect(await model.saveEdit(message, locale: "zh-TW"))
        #expect(model.editingMessageID == nil)
        #expect(model.streamEpoch > epoch)

        await model.showVersion("t1")
        let requests = sent.withLock { $0 }
        let edit = requests.first { $0.1 == "/api/conversations/3/messages/8/edit" }
        #expect(edit.map { body($0.2) } == json(#"{"text": "Third try", "locale": "zh-TW"}"#))
        let version = requests.first { $0.0 == "PUT" }
        #expect(version.map { body($0.2) } == json(#"{"version": "t1"}"#))
        #expect(requests.last.map { "\($0.0) \($0.1)" } == "GET /api/conversations/3")
    }

    @Test @MainActor func aRefusedEditKeepsTheEditorOpenWithItsText() async {
        let record = #"{"conversation": {"id": 3, "title": "", "model": null, "updated_at": "2026-12-06T08:05:00Z"}, "messages": [{"id": 8, "role": "user", "turn_id": "t2", "content": [{"type": "text", "text": "Hi"}]}], "turns": [{"id": "t2", "kind": "message", "status": "succeeded", "error": null, "finished_at": "2026-12-06T08:00:04Z"}]}"#
        let model = Self.model(scope: .document(id: 34)) { request, _ in
            switch request.url!.path() {
            case "/api/conversations/3/messages/8/edit": return .json(#"{"error": {"type": "conflict", "message": "Still answering"}}"#, status: 409)
            case "/api/conversations/3": return .json(record)
            default: return .json("{}", status: 404)
            }
        }
        await model.open(3)
        guard case .user(let message) = model.items.first?.kind else { return }
        model.beginEdit(message)
        model.editText = "Hello"
        #expect(await model.saveEdit(message, locale: "en") == false)
        #expect(model.editingMessageID == 8 && model.editText == "Hello" && model.editError == "Still answering")
    }

    /// A rename shows at once and comes back when refused; deleting the open conversation
    /// opens the first left.
    @Test @MainActor func renameAndDeleteAConversation() async {
        let refuse = Locked(true)
        let deleted = Locked(false)
        let model = Self.model(scope: .library(folderID: nil)) { request, _ in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/api/library/conversations"):
                let rows = deleted.withLock { $0 } ? [4] : [3, 4]
                return .json(#"{"conversations": [\#(rows.map { #"{"id": \#($0), "title": "c\#($0)", "model": null, "updated_at": "2026-12-06T08:05:00Z"}"# }.joined(separator: ","))]}"#)
            case ("PUT", "/api/conversations/3"):
                return refuse.withLock { $0 }
                    ? .json(#"{"error": {"type": "invalid_request", "message": "No"}}"#, status: 400)
                    : .json(#"{"id": 3, "title": "Cleaned", "model": null, "updated_at": "2026-12-06T08:05:00Z"}"#)
            case ("DELETE", "/api/conversations/3"):
                deleted.withLock { $0 = true }
                return StubURLProtocol.Answer(status: 204)
            case ("GET", let path) where path.hasPrefix("/api/conversations/"):
                let id = Int(path.split(separator: "/").last!)!
                return .json(#"{"conversation": {"id": \#(id), "title": "c\#(id)", "model": null, "updated_at": "2026-12-06T08:05:00Z"}, "messages": [], "turns": []}"#)
            default:
                return .json(#"{"data": []}"#)
            }
        }
        await model.load()
        #expect(model.conversation?.id == 3)
        let row = model.conversations[0]
        #expect(await model.rename(conversation: 3, to: "  New ") == false)
        #expect(model.title(of: row) == "c3")
        refuse.withLock { $0 = false }
        #expect(await model.rename(conversation: 3, to: "New"))
        #expect(model.title(of: row) == "Cleaned")
        #expect(await model.rename(conversation: 3, to: "   ") == false)

        await model.delete(conversation: 3)
        #expect(model.conversations.map(\.id) == [4])
        #expect(model.conversation?.id == 4)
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

    @MainActor private static func firstText(_ model: AgentModel) -> String? {
        if case .user(let message)? = model.items.first?.kind { message.text } else { nil }
    }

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

        let offline = Self.cachedModel(caches: caches) { _, _ in .json(#"{"error": {"type": "invalid_request", "message": "down"}}"#, status: 503) }
        await offline.load()
        #expect(offline.conversations.map(\.id) == [4, 3])
        #expect(offline.detail?.conversation.id == 3)
        #expect(Self.firstText(offline) == "kept")

        let fresh = Self.cachedModel(caches: caches) { request, _ in
            switch request.url!.path() {
            case "/api/library/conversations": .json(Self.list([4, 3]))
            case "/api/conversations/3": .json(Self.detail(3, text: "edited since"))
            default: .json(#"{"data": []}"#)
            }
        }
        fresh.draft = "typed"
        await fresh.load()
        #expect(Self.firstText(fresh) == "edited since")
        #expect(fresh.draft == "typed")

        let otherAccount = Self.cachedModel(caches: caches, userID: 8) { _, _ in .json("{}", status: 503) }
        await otherAccount.load()
        #expect(otherAccount.conversations.isEmpty && otherAccount.detail == nil)
        caches.deleteAll()
        let signedOut = Self.cachedModel(caches: caches) { _, _ in .json("{}", status: 503) }
        await signedOut.load()
        #expect(signedOut.conversations.isEmpty && signedOut.detail == nil)
    }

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

    @Test @MainActor func theEffortIsReadKeptSavedAndRestoredWhenRefused() async throws {
        let caches = Self.freshCaches()
        let saves = Locked<[Data]>([])
        let model = Self.cachedModel(caches: caches) { request, body in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/api/library/conversations"): return .json(Self.list([]))
            case ("GET", "/api/agents"):
                return .json(#"{"agents": [{"name": "parse", "settings": {"effort": "low"}}, {"name": "chat", "settings": {"effort": "high", "model": "m-9", "instructions": "Be brief.", "idle_compact": false}}]}"#)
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
        #expect(model.chatSettings == ChatAgentSettings(instructions: "Be brief.", idleCompact: false))
        #expect(model.modelID == "m-9")
        await model.pick(model: "m-9")
        #expect(model.pickedModel == nil)

        await model.pick(effort: "max")
        #expect(model.effort == "max")
        #expect(model.error == nil)
        await model.pick(effort: "low")
        #expect(model.effort == "max")
        #expect(model.error != nil)
        #expect(saves.withLock { $0 }.map(body) == [json(#"{"effort": "max"}"#), json(#"{"effort": "low"}"#)])

        let offline = Self.cachedModel(caches: caches) { _, _ in .json("{}", status: 503) }
        await offline.load()
        #expect(offline.effort == "max")
        let other = Self.cachedModel(caches: caches, userID: 8) { _, _ in .json("{}", status: 503) }
        await other.load()
        #expect(other.effort == nil)
        #expect(other.modelID == nil)
    }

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
        await model.pick(model: "m-1")
        #expect(model.effortChoices == AgentModel.effortLevels)
        #expect(model.turnEffort == "medium")
    }

    /// The notice stands, and Send waits, while the storage is full.
    @Test @MainActor func aFullStorageHoldsSendBack() async {
        let model = Self.model(scope: .library(folderID: nil)) { request, _ in
            switch request.url!.path() {
            case "/api/sandbox": .json(#"{"state": "unavailable", "granted": false, "workspace": {"bytes": 100, "quota_bytes": 100, "files_bytes": 100, "trash_bytes": 0, "history_bytes": 0}}"#)
            default: .json(#"{"memories": []}"#)
            }
        }
        model.draft = "Hello"
        #expect(model.canSend)
        await model.refreshStatus()
        #expect(model.storageFull && !model.canSend)
        #expect(model.memories == [])
    }
}
