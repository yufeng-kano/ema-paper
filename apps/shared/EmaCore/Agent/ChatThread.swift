import Foundation

/// One frame of a conversation's event stream (docs/chat.md § The event stream): its name
/// and its data, kept as the server sent it.
struct ChatEvent: Equatable, Sendable {
    let event: String
    let data: JSONValue

    var turnID: String? { data["turn_id"]?.string }
    /// The `subagent` call a subagent's own frame belongs to; nil for the turn's own.
    var parent: String? { data["parent"]?.string }
    var isTurnEnd: Bool { event == "turn_done" || event == "turn_error" }
}

/// Each turn's frames, by the id every frame carries, in the order the turns were first seen.
struct EventLog: Equatable, Sendable {
    private(set) var order: [String] = []
    private(set) var byTurn: [String: [ChatEvent]] = [:]

    mutating func append(_ event: ChatEvent) {
        guard let turnID = event.turnID else { return }
        if byTurn[turnID] == nil {
            order.append(turnID)
        }
        byTurn[turnID, default: []].append(event)
    }

    var isEmpty: Bool { order.isEmpty }
}

/// An edit's diff card: the tool call that made it is its identity across reloads.
struct EditCard: Equatable, Sendable {
    let toolUseID: String
    let path: String
    let lines: [Steps.DiffLine]
    /// The commit the `edit` event named; nil for a card rebuilt from the record alone.
    let commit: String?
}

/// A diff card after the reader acted on it: reverted, and the commits that undo and redo it.
struct CardState: Equatable, Sendable {
    var reverted = false
    var undoCommit: String?
    var redoCommit: String?
    var pending = false

    /// The commit the card's button reverts: the edit's own, or what the last press made.
    func target(for card: EditCard) -> String? {
        reverted ? undoCommit : (redoCommit ?? card.commit)
    }

    /// The state once the revert of `target(for:)` made `commit`.
    func toggled(made commit: String) -> CardState {
        CardState(
            reverted: !reverted,
            undoCommit: reverted ? undoCommit : commit,
            redoCommit: reverted ? commit : redoCommit,
            pending: false
        )
    }
}

enum StepStatus: Equatable, Sendable {
    /// `none`: the turn ended without a result for it (a cancel), no mark to draw.
    case pending, ok, error, none
}

struct ToolStep: Equatable, Sendable {
    let key: String
    let id: String
    let step: Step
    var status: StepStatus
    /// The result's text, once it arrived.
    let output: String?
    /// A shell step's whole command.
    let command: String?
    let card: EditCard?
    /// The lines the step's edit added.
    let added: Int?
    /// A library tool's undo record, sent back unchanged.
    let library: JSONValue?
}

enum StepItem: Equatable, Sendable, Identifiable {
    case tool(ToolStep)
    /// What the model thought between calls.
    case note(key: String, text: String)
    /// The *Use skill NAME* step a command message opens its answer with.
    case skill(key: String, name: String)

    var id: String {
        switch self {
        case .tool(let step): step.key
        case .note(let key, _), .skill(let key, _): key
        }
    }
}

struct SubagentView: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case running, ok, error, none
    }

    let id: String
    let name: String
    let task: String
    let status: Status
    let steps: [StepItem]
    /// What it handed back: the call's result.
    let report: String?
    /// From the stored record; nil while it runs.
    let elapsedMilliseconds: Int?
    let toolCalls: Int?
}

struct UserAttachment: Equatable, Sendable {
    let key: String
    let name: String
    let image: Bool
    /// The block's index in its message: what addresses an image's bytes.
    let index: Int
}

/// A memory as a `memory` event carries it (docs/chat.md § Memory, *The tool*).
struct MemorySnapshot: Equatable, Sendable {
    let id: Int
    let kind: String
    let text: String
    let documentID: Int?
    let pinned: Bool

    init(id: Int, kind: String, text: String, documentID: Int?, pinned: Bool) {
        self.id = id
        self.kind = kind
        self.text = text
        self.documentID = documentID
        self.pinned = pinned
    }

    init?(_ value: JSONValue?) {
        guard let value, case .int(let id)? = value["id"] else { return nil }
        self.id = Int(id)
        kind = value["kind"]?.string ?? "term"
        text = value["text"]?.string ?? ""
        if case .int(let document)? = value["document_id"] {
            documentID = Int(document)
        } else {
            documentID = nil
        }
        pinned = value["pinned"]?.bool ?? false
    }
}

/// What one `memory` call did, from its event.
struct MemoryLine: Equatable, Sendable {
    enum Action: String, Sendable {
        case saved, updated, forgotten
    }

    let toolUseID: String
    let action: Action
    /// The row as the call left it; as it was before a `forgotten`.
    let memory: MemorySnapshot
    /// The row before an `updated`.
    let previous: MemorySnapshot?
}

/// What a turn was given beyond the document, from its `turn_start`.
struct UsedContext: Equatable, Sendable {
    let instructions: Bool
    let memoryIDs: [Int]
}

struct UserMessage: Equatable, Sendable {
    /// The turn that answers it: what an edit sends again, and whose `versions` the pager reads.
    let turnID: String
    let messageID: Int
    let text: String
    let selection: String?
    /// The headings of the whole sections that went with it.
    let sections: [String]
    let quote: String?
    let command: String?
    let attachments: [UserAttachment]
    /// The Files paths of the items a library message carried.
    let picked: [String]
}

/// One row of the thread (docs/ios-agent.md § The thread).
struct ThreadItem: Identifiable, Equatable, Sendable {
    struct Foot: Equatable, Sendable {
        let turnID: String
        /// The answer, as its markdown: what Copy copies.
        let text: String
        let used: UsedContext?
        let credits: Double?
    }

    struct Compact: Equatable, Sendable {
        let turnID: String
        let focus: String?
        let summary: String
        let credits: Double?
    }

    enum Kind: Equatable, Sendable {
        case user(UserMessage)
        case text(String)
        case memory(MemoryLine)
        case foot(Foot)
        case steps([StepItem], live: Bool)
        case subagent(SubagentView)
        /// A failed turn, with the worker's error as it wrote it.
        case error(String)
        case cancelled
        case working
        case compacting
        case compact(Compact)
    }

    let id: String
    let kind: Kind
}

/// The agent panel's thread, built from the record and the stream: the port of the web's
/// `buildThread` (`apps/web/app/lib/thread.ts`, docs/ios-agent.md § The thread). Pure, so
/// what the reader sees is unit tested.
enum ChatThread {
    struct Built: Equatable, Sendable {
        var items: [ThreadItem] = []
        /// The turns still in flight.
        var liveTurns: [String] = []
        /// The index of the latest compaction divider: every item before it is dimmed; -1
        /// while there is none.
        var dimBefore = -1
    }

    private static let editorWrites: Set<String> = ["str_replace", "insert", "create"]
    private static let compactionKinds: Set<String> = ["compact", "idle_compact"]
    static let initCommand = "init"

    private static func blockText(_ block: JSONValue) -> String {
        block["type"]?.string == "text" ? block["text"]?.string ?? "" : ""
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The reader's own words: a block the backend marked as context is scaffolding.
    private static func textOf(_ blocks: [JSONValue]) -> String {
        trimmed(blocks.filter { $0["type"]?.string == "text" && ($0["context"] == nil || $0["context"]?.isNull == true) }
            .map(blockText).joined(separator: "\n"))
    }

    private static func selectionOf(_ blocks: [JSONValue]) -> String? {
        let text = trimmed(blocks.filter { $0["type"]?.string == "text" && $0["context"]?.string == "selection" }
            .map(blockText).joined(separator: "\n"))
        return text.isEmpty ? nil : text
    }

    private static func sectionsOf(_ blocks: [JSONValue]) -> [String] {
        blocks.compactMap { block in
            block["type"]?.string == "text" && block["context"]?.string == "section" ? block["section"]?.string : nil
        }
    }

    private static func isToolResultOnly(_ blocks: [JSONValue]) -> Bool {
        !blocks.isEmpty && blocks.allSatisfy { $0["type"]?.string == "tool_result" }
    }

    /// The summary row a compaction stored: a user message whose first block carries the marker.
    static func isSummary(_ blocks: [JSONValue]) -> Bool {
        guard let first = blocks.first else { return false }
        return first["type"]?.string == "text" && first["context"]?.string == "summary"
    }

    /// The focus the reader gave `/compact`; nil for none, or for the worker's own.
    static func compactFocus(_ blocks: [JSONValue]) -> String? {
        let line = textOf(blocks)
        guard line.hasPrefix("/compact") else { return nil }
        let focus = trimmed(String(line.dropFirst("/compact".count)))
        return focus.isEmpty ? nil : focus
    }

    private static func turnKind(_ turn: ConversationDetail.Turn?, _ group: [ChatEvent]?) -> String {
        if let turn {
            return turn.kind
        }
        for event in group ?? [] where event.event == "turn_start" {
            if let kind = event.data["kind"]?.string {
                return kind
            }
        }
        return "message"
    }

    /// The events of one scope's stream past what an abandoned attempt streamed.
    static func sinceRestart(_ events: [ChatEvent], parent: String?) -> [ChatEvent] {
        var kept: [ChatEvent] = []
        var attempt = 0
        for event in events {
            if event.event == "retry" && event.parent == parent {
                kept.removeSubrange(attempt...)
                continue
            }
            kept.append(event)
            if event.event == "tool_result" {
                attempt = kept.count
            }
        }
        return kept
    }

    static func memoryLines(_ group: [ChatEvent]?) -> [MemoryLine] {
        var order: [String] = []
        var lines: [String: MemoryLine] = [:]
        for event in group ?? [] where event.event == "memory" {
            guard let id = event.data["tool_use_id"]?.string,
                  let action = event.data["action"]?.string.flatMap(MemoryLine.Action.init(rawValue:)),
                  let memory = MemorySnapshot(event.data["memory"]) else { continue }
            if lines[id] == nil {
                order.append(id)
            }
            lines[id] = MemoryLine(toolUseID: id, action: action, memory: memory, previous: MemorySnapshot(event.data["previous"]))
        }
        return order.compactMap { lines[$0] }
    }

    static func usedContext(_ group: [ChatEvent]?) -> UsedContext? {
        guard let start = (group ?? []).last(where: { $0.event == "turn_start" }) else { return nil }
        let instructions = start.data["instructions"]?.bool == true
        let ids = (start.data["memory_ids"]?.array ?? []).compactMap { value -> Int? in
            if case .int(let id) = value { Int(id) } else { nil }
        }
        return instructions || !ids.isEmpty ? UsedContext(instructions: instructions, memoryIDs: ids) : nil
    }

    private static func userItem(_ prefix: String, _ turnID: String, _ typed: [ConversationDetail.Message]) -> ThreadItem? {
        guard let first = typed.first else { return nil }
        let text = typed.map { textOf($0.content) }.filter { !$0.isEmpty }.joined(separator: "\n")
        var command: String?
        var quotes: [String] = []
        var attachments: [UserAttachment] = []
        var picked: [String] = []
        for (index, block) in first.content.enumerated() {
            let type = block["type"]?.string
            let context = block["context"]?.string
            if type == "text", context == "skill", let skill = block["skill"]?.string {
                command = skill
            } else if type == "text", context == "init" {
                command = initCommand
            } else if type == "text", context == "quote" {
                quotes.append(blockText(block))
            } else if type == "text", context == "library", let library = block["library"] {
                picked = (library["items"]?.array ?? []).compactMap(\.string)
            } else if type == "text", context == "attachment", let name = block["attachment"]?["name"]?.string {
                attachments.append(.init(key: "\(prefix)-file-\(index)", name: name, image: false, index: index))
            } else if type == "image", let name = block["attachment"]?["name"]?.string {
                attachments.append(.init(key: "\(prefix)-image-\(index)", name: name, image: true, index: index))
            }
        }
        if text.isEmpty && command == nil && attachments.isEmpty {
            return nil
        }
        let selection = typed.compactMap { selectionOf($0.content) }.joined(separator: "\n")
        let quote = quotes.filter { !$0.isEmpty }.joined(separator: "\n")
        return ThreadItem(id: "\(prefix)-user", kind: .user(UserMessage(
            turnID: turnID, messageID: first.id, text: text,
            selection: selection.isEmpty ? nil : selection,
            sections: typed.flatMap { sectionsOf($0.content) },
            quote: quote.isEmpty ? nil : quote,
            command: command, attachments: attachments, picked: picked
        )))
    }

    private struct Outcome {
        var isError: Bool
        var output: String
        var subagent: JSONValue?
        var library: JSONValue?
    }

    private enum Flat {
        case item(ThreadItem)
        case step(StepItem)

        var isStep: Bool {
            if case .step = self { true } else { false }
        }
    }

    private static func nonNull(_ value: JSONValue?) -> JSONValue? {
        value.flatMap { $0.isNull ? nil : $0 }
    }

    static func build(_ detail: ConversationDetail, events: EventLog) -> Built {
        var built = Built()
        let turnByID = Dictionary(detail.turns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var byTurn: [String: [ConversationDetail.Message]] = [:]
        var order = detail.turns.map(\.id)
        var seen = Set(order)
        for message in detail.messages {
            guard let turnID = message.turnID else { continue }
            byTurn[turnID, default: []].append(message)
            if seen.insert(turnID).inserted {
                order.append(turnID)
            }
        }
        for turnID in events.order where seen.insert(turnID).inserted {
            order.append(turnID)
        }

        for turnID in order {
            let turn = turnByID[turnID]
            let group = events.byTurn[turnID]
            let own = byTurn[turnID] ?? []
            let assistants = own.filter { $0.role == "assistant" }
            let prefix = "t\(turnID)"
            var flat: [Flat] = []
            let compaction = compactionKinds.contains(turnKind(turn, group))

            let typed = own.filter { $0.role == "user" && !isToolResultOnly($0.content) && !isSummary($0.content) }
            let user = compaction ? nil : userItem(prefix, turnID, typed)
            if let user {
                flat.append(.item(user))
            }

            // Tool outcomes, from the record and from the stream: whichever has them.
            var results: [String: Outcome] = [:]
            for message in own {
                for block in message.content where block["type"]?.string == "tool_result" {
                    guard let id = block["tool_use_id"]?.string else { continue }
                    results[id] = Outcome(
                        isError: block["is_error"]?.bool == true, output: Steps.resultText(block["content"]),
                        subagent: nonNull(block["subagent"]), library: nonNull(block["library"])
                    )
                }
            }
            var edits: [String: ChatEvent] = [:]
            for event in group ?? [] {
                if event.event == "tool_result", let id = event.data["id"]?.string {
                    let known = results[id]
                    let streamed = event.data["output"]?.string ?? ""
                    results[id] = Outcome(
                        isError: event.data["is_error"]?.bool == true,
                        // The record's text is the whole result; the event's is what streamed.
                        output: (known?.output).flatMap { $0.isEmpty ? nil : $0 } ?? streamed,
                        subagent: nonNull(event.data["subagent"]) ?? known?.subagent,
                        library: nonNull(event.data["library"]) ?? known?.library
                    )
                } else if event.event == "edit", let id = event.data["tool_use_id"]?.string {
                    edits[id] = event
                }
            }

            let done: Bool = {
                if group?.contains(where: \.isTurnEnd) == true { return true }
                if let turn { return turn.finishedAt != nil }
                return !assistants.isEmpty
            }()
            if !done {
                built.liveTurns.append(turnID)
            }

            func statusOf(_ id: String) -> StepStatus {
                guard let outcome = results[id] else { return done ? .none : .pending }
                return outcome.isError ? .error : .ok
            }

            func cardFor(_ id: String, _ name: String, _ input: JSONValue) -> EditCard? {
                let event = edits[id]
                let command = input["command"]?.string ?? ""
                if event == nil && !(name == Steps.editorTool && editorWrites.contains(command) && results[id]?.isError == false) {
                    return nil
                }
                return EditCard(
                    toolUseID: id,
                    path: event?.data["path"]?.string ?? input["path"]?.string ?? "",
                    lines: event.map { Steps.parseDiff($0.data["diff"]?.string ?? "") } ?? Steps.diffFromInput(input),
                    commit: event?.data["commit"]?.string
                )
            }

            func toolStep(_ id: String, _ name: String, _ input: JSONValue, _ key: String) -> ToolStep {
                let card = cardFor(id, name, input)
                return ToolStep(
                    key: key, id: id, step: Steps.read(name, input), status: statusOf(id),
                    output: results[id]?.output,
                    command: name == "bash" && input["restart"]?.bool != true ? input["command"]?.string ?? "" : nil,
                    card: card, added: card.map { Steps.addedLines($0.lines) },
                    library: results[id]?.library
                )
            }

            func subagentView(_ id: String, _ input: JSONValue) -> SubagentView {
                let outcome = results[id]
                let record = outcome?.subagent
                var steps: [StepItem] = []
                if let record {
                    for (index, step) in (record["steps"]?.array ?? []).enumerated() {
                        let key = "\(prefix)-sub-\(id)-\(index)"
                        if step["type"]?.string == "note" {
                            steps.append(.note(key: key, text: step["text"]?.string ?? ""))
                        } else {
                            // The record's status is the run's own.
                            var made = toolStep(step["id"]?.string ?? key, step["name"]?.string ?? "", step["input"] ?? .object([:]), key)
                            made.status = step["is_error"]?.bool == true ? .error : .ok
                            steps.append(.tool(made))
                        }
                    }
                } else if let group {
                    let mine = sinceRestart(group.filter { $0.parent == id }, parent: id)
                    for (index, event) in mine.enumerated() {
                        if event.event == "tool_use", let callID = event.data["id"]?.string {
                            steps.append(.tool(toolStep(callID, event.data["name"]?.string ?? "", event.data["input"] ?? .object([:]), "\(prefix)-sub-\(id)-\(callID)")))
                        } else if event.event == "thinking", let text = event.data["text"]?.string, !trimmed(text).isEmpty {
                            steps.append(.note(key: "\(prefix)-sub-\(id)-note-\(index)", text: trimmed(text)))
                        }
                    }
                }
                func number(_ value: JSONValue?) -> Int? {
                    switch value {
                    case .int(let n): Int(n)
                    case .double(let n): Int(n)
                    default: nil
                    }
                }
                return SubagentView(
                    id: id, name: input["name"]?.string ?? "", task: input["task"]?.string ?? "",
                    status: outcome.map { $0.isError ? .error : .ok } ?? (done ? .none : .running),
                    steps: steps, report: outcome?.output,
                    elapsedMilliseconds: number(record?["elapsed_ms"]), toolCalls: number(record?["tool_calls"])
                )
            }

            func callItems(_ id: String, _ name: String, _ input: JSONValue, _ key: String) -> [Flat] {
                switch name {
                case "memory": []
                case "subagent": [.item(ThreadItem(id: key, kind: .subagent(subagentView(id, input))))]
                default: [.step(.tool(toolStep(id, name, input, key)))]
                }
            }

            func renderLive(_ events: [ChatEvent]) {
                let live = sinceRestart(events.filter { $0.parent == nil }, parent: nil)
                var text = ""
                var textKey = 0
                func flushText() {
                    if !trimmed(text).isEmpty && !compaction {
                        flat.append(.item(ThreadItem(id: "\(prefix)-live-\(textKey)", kind: .text(trimmed(text)))))
                    }
                    text = ""
                    textKey += 1
                }
                for (index, event) in live.enumerated() {
                    switch event.event {
                    case "text_delta":
                        text += event.data["text"]?.string ?? ""
                    case "thinking":
                        flushText()
                        if let note = event.data["text"]?.string, !trimmed(note).isEmpty {
                            flat.append(.step(.note(key: "\(prefix)-live-think-\(index)", text: trimmed(note))))
                        }
                    case "tool_use":
                        flushText()
                        if let id = event.data["id"]?.string {
                            flat += callItems(id, event.data["name"]?.string ?? "", event.data["input"] ?? .object([:]), "\(prefix)-tool-\(id)")
                        }
                    default:
                        break
                    }
                }
                flushText()
            }

            if !assistants.isEmpty {
                var storedTools: Set<String> = []
                for (round, message) in assistants.enumerated() {
                    for (position, block) in message.content.enumerated() {
                        let at = "\(round)-\(position)"
                        switch block["type"]?.string {
                        case "text":
                            let text = trimmed(blockText(block))
                            if !text.isEmpty && !compaction {
                                flat.append(.item(ThreadItem(id: "\(prefix)-text-\(at)", kind: .text(text))))
                            }
                        case "thinking":
                            let note = trimmed(block["thinking"]?.string ?? "")
                            if !note.isEmpty {
                                flat.append(.step(.note(key: "\(prefix)-think-\(at)", text: note)))
                            }
                        case "tool_use":
                            if let id = block["id"]?.string {
                                storedTools.insert(id)
                                flat += callItems(id, block["name"]?.string ?? "", block["input"] ?? .object([:]), "\(prefix)-tool-\(id)")
                            }
                        default:
                            break
                        }
                    }
                }
                if let group, !done {
                    // The stream past the last stored round.
                    if let cut = group.lastIndex(where: { $0.event == "tool_use" && storedTools.contains($0.data["id"]?.string ?? "") }) {
                        renderLive(Array(group[(cut + 1)...]))
                    }
                }
            } else if let group {
                renderLive(group)
            }

            // A command opens its answer's first step group with the skill it ran; `/init` runs none.
            if case .user(let message)? = user?.kind, let command = message.command, command != initCommand {
                let skill = Flat.step(.skill(key: "\(prefix)-skill", name: command))
                if let first = flat.firstIndex(where: \.isStep) {
                    flat.insert(skill, at: first)
                } else {
                    flat.append(skill)
                }
            }

            // Under the last answer: the memory lines, then, once finished, the foot.
            let lastText = flat.lastIndex { entry in
                if case .item(let item) = entry, case .text = item.kind { true } else { false }
            }
            var under: [Flat] = memoryLines(group).map {
                .item(ThreadItem(id: "\(prefix)-memory-\($0.toolUseID)", kind: .memory($0)))
            }
            if done, let lastText, case .item(let answer) = flat[lastText], case .text(let text) = answer.kind {
                under.append(.item(ThreadItem(id: "\(prefix)-foot", kind: .foot(.init(
                    turnID: turnID, text: text, used: usedContext(group), credits: turn?.credits
                )))))
            }
            flat.insert(contentsOf: under, at: lastText.map { $0 + 1 } ?? flat.count)

            let streamError = group?.first { $0.event == "turn_error" }
            if streamError?.data["status"]?.string == "cancelled" || turn?.status == "cancelled" {
                flat.append(.item(ThreadItem(id: "\(prefix)-cancelled", kind: .cancelled)))
            } else if let streamError {
                flat.append(.item(ThreadItem(id: "\(prefix)-error", kind: .error(streamError.data["error"]?.string ?? ""))))
            } else if let error = turn?.error {
                flat.append(.item(ThreadItem(id: "\(prefix)-error", kind: .error(error))))
            } else if compaction && done, let summary = own.first(where: { $0.role == "user" && isSummary($0.content) }) {
                flat.append(.item(ThreadItem(id: "\(prefix)-compact", kind: .compact(.init(
                    turnID: turnID,
                    focus: typed.first.flatMap { compactFocus($0.content) },
                    summary: trimmed(summary.content.map(blockText).filter { !$0.isEmpty }.joined(separator: "\n")),
                    credits: turn?.credits
                )))))
            }

            var grouped: [ThreadItem] = Steps.groupRuns(
                flat, inRun: \.isStep,
                group: { run in
                    let steps = run.compactMap { entry -> StepItem? in
                        if case .step(let step) = entry { step } else { nil }
                    }
                    return ThreadItem(id: "\(steps[0].id)-group", kind: .steps(steps, live: false))
                },
                other: { entry in
                    if case .item(let item) = entry { return item }
                    return ThreadItem(id: "unreachable", kind: .working)
                }
            )

            if !done {
                for index in grouped.indices {
                    guard case .steps(let steps, _) = grouped[index].kind else { continue }
                    let running = steps.contains { step in
                        if case .tool(let tool) = step { tool.status == .pending } else { false }
                    }
                    if index == grouped.count - 1 || running {
                        grouped[index] = ThreadItem(id: grouped[index].id, kind: .steps(steps, live: true))
                    }
                }
                let last = grouped.last?.kind
                if compaction {
                    grouped.append(ThreadItem(id: "\(prefix)-compacting", kind: .compacting))
                } else {
                    let trailingSteps: Bool = { if case .steps? = last { true } else { false } }()
                    let runningSubagent: Bool = { if case .subagent(let card)? = last { card.status == .running } else { false } }()
                    if !trailingSteps && !runningSubagent {
                        grouped.append(ThreadItem(id: "\(prefix)-working", kind: .working))
                    }
                }
            }
            built.items += grouped
        }

        built.dimBefore = built.items.lastIndex { item in
            if case .compact = item.kind { true } else { false }
        } ?? -1
        return built
    }

    // MARK: Failed turns

    /// The catalog key for a turn's `error`, the port of the web's `turnErrorKey`
    /// (`apps/web/app/lib/turnError.ts`); anything unknown is the generic line.
    static func turnErrorKey(_ error: String, library: Bool = false) -> String {
        let exact: [String: String] = [
            "out_of_credits": "agent.turn_error.out_of_credits",
            "storage_full": "agent.turn_error.storage_full",
            "model_unpriced": "agent.turn_error.model_unavailable",
            "the turn timed out": "agent.turn_error.timed_out",
            "the upstream reported exhausted credits": "agent.turn_error.service_unavailable",
            "the upstream rate-limited": "agent.turn_error.busy",
            "The answer reached the output limit before it was complete": "agent.turn_error.output_limit",
            "The model declined this request": "agent.turn_error.declined",
            "the conversation's document no longer exists": "agent.turn_error.document_gone",
            "the document's parse no longer exists": "agent.turn_error.document_gone",
            "worker restarted": "agent.turn_error.restarted",
            "internal error": "agent.turn_error.internal",
            "Kano Proxy is not configured on this deployment": "agent.turn_error.not_configured",
            "No chat model is offered on this deployment": "agent.turn_error.not_configured",
            "compact_empty": "agent.turn_error.compact_empty",
        ]
        if let key = exact[error] {
            return key
        }
        if error.hasPrefix("The turn made more than") {
            return "agent.turn_error.too_many_steps"
        }
        if error.hasPrefix("This conversation's history is too large") {
            return library ? "agent.turn_error.history_full_library" : "agent.turn_error.history_full"
        }
        return "agent.turn_error.generic"
    }

    // MARK: Memory lines

    /// Where a memory line stands, read from the memories as they are now: the port of the
    /// web's `memoryLineState`. Nil memories are not read yet.
    enum MemoryLineState: Equatable, Sendable {
        case loading
        case saved(ChatMemory)
        case unsaved
        case removed
        case elsewhere(ChatMemory)
        case updated(ChatMemory)
        case reverted(ChatMemory)
        case changed(ChatMemory?)
        case forgotten
        case restored(ChatMemory)
    }

    private static func same(_ row: ChatMemory, _ snapshot: MemorySnapshot) -> Bool {
        row.kind == snapshot.kind && row.text == snapshot.text && row.documentID == snapshot.documentID
    }

    static func memoryLineState(_ line: MemoryLine, memories: [ChatMemory]?, undoneHere: Bool = false) -> MemoryLineState {
        guard let memories else { return .loading }
        let bySource = memories.first { $0.sourceRef == line.toolUseID }
        let byID = memories.first { $0.id == line.memory.id }
        let alike = memories.first { same($0, line.memory) }
        switch line.action {
        case .saved:
            if let row = bySource ?? byID { return .saved(row) }
            if let alike { return .elsewhere(alike) }
            return undoneHere ? .unsaved : .removed
        case .updated:
            if let byID, same(byID, line.memory) { return .updated(byID) }
            if let byID, let previous = line.previous, same(byID, previous) { return .reverted(byID) }
            return .changed(byID)
        case .forgotten:
            if let bySource { return .restored(bySource) }
            if let alike { return .elsewhere(alike) }
            return .forgotten
        }
    }
}
