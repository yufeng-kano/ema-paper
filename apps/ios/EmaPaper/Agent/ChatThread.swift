import Foundation

/// One row of a conversation as the agent view draws it.
struct ThreadItem: Identifiable, Equatable {
    struct AttachedFile: Equatable {
        let name: String
        /// For an image, the block's index in its message: what addresses its bytes.
        let imageIndex: Int?
    }

    /// A tool call, collapsed to one line.
    struct Tool: Equatable {
        enum Status: Equatable {
            case pending, done, failed
        }

        let name: String
        var status: Status
        /// A library tool's undo record of what the call changed, sent back unchanged.
        var library: JSONValue?
    }

    enum Outcome: Equatable {
        case failed(String)
        case cancelled
    }

    enum Kind: Equatable {
        case user(messageID: Int, text: String, selection: String?, files: [AttachedFile])
        case assistant(markdown: String)
        case tool(Tool)
        /// How a turn ended, when it did not succeed.
        case outcome(Outcome)
    }

    let id: String
    var kind: Kind
}

/// A turn in flight, built from its events as they arrive (docs/chat.md § The event stream).
struct LiveTurn: Equatable {
    private(set) var items: [ThreadItem] = []
    /// Whether `turn_done` or `turn_error` arrived: the record then holds the turn.
    private(set) var hasEnded = false
    private var nextKey = 0

    mutating func apply(event: String, data: JSONValue) {
        // A subagent's own steps carry `parent`; its report arrives as its call's result.
        let isSubagents = data["parent"].map { !$0.isNull } ?? false
        switch event {
        case "text_delta":
            guard let text = data["text"]?.string else { break }
            if case .assistant(let markdown) = items.last?.kind {
                items[items.count - 1].kind = .assistant(markdown: markdown + text)
            } else {
                items.append(ThreadItem(id: "live-\(nextKey)", kind: .assistant(markdown: text)))
                nextKey += 1
            }
        case "tool_use" where !isSubagents:
            guard let id = data["id"]?.string, let name = data["name"]?.string else { break }
            items.append(ThreadItem(id: "tool-\(id)", kind: .tool(.init(name: name, status: .pending, library: nil))))
        case "tool_result" where !isSubagents:
            guard let id = data["id"]?.string, let index = items.firstIndex(where: { $0.id == "tool-\(id)" }),
                  case .tool(var tool) = items[index].kind else { break }
            tool.status = data["is_error"]?.bool == true ? .failed : .done
            tool.library = data["library"].flatMap { $0.isNull ? nil : $0 }
            items[index].kind = .tool(tool)
        case "retry" where !isSubagents:
            // The abandoned attempt's deltas are dropped: everything since the last tool
            // result. The rounds before it stay (docs/chat.md § Stream failures).
            let kept = items.lastIndex { item in
                if case .tool(let tool) = item.kind { tool.status != .pending } else { false }
            }
            items.removeSubrange(((kept ?? -1) + 1)...)
        case "turn_done", "turn_error":
            hasEnded = true
        default:
            break
        }
    }
}

enum ChatThread {
    /// The thread: the stored messages of every finished turn, and for a turn in flight its
    /// user message and then what its events have said so far.
    static func items(_ detail: ConversationDetail, live: [String: LiveTurn]) -> [ThreadItem] {
        let unfinished = Set(detail.turns.filter { $0.finishedAt == nil }.map(\.id))
        var items: [ThreadItem] = []
        var lastTurn: String?

        func close(_ turnID: String?) {
            guard let turnID, let turn = detail.turns.first(where: { $0.id == turnID }), turn.finishedAt != nil else { return }
            switch turn.status {
            case "failed": items.append(ThreadItem(id: "outcome-\(turnID)", kind: .outcome(.failed(turn.error ?? ""))))
            case "cancelled": items.append(ThreadItem(id: "outcome-\(turnID)", kind: .outcome(.cancelled)))
            default: break
            }
        }

        for message in detail.messages {
            if message.turnID != lastTurn {
                close(lastTurn)
                lastTurn = message.turnID
            }
            if message.role == "user" {
                var text: [String] = []
                var selection: String?
                var files: [ThreadItem.AttachedFile] = []
                for (index, block) in message.content.enumerated() {
                    let context = block["context"]?.string
                    switch block["type"]?.string {
                    case "text" where context == nil:
                        block["text"]?.string.map { text.append($0) }
                    case "text" where context == "selection":
                        selection = block["text"]?.string
                    case "text" where context == "attachment":
                        block["attachment"]?["name"]?.string.map { files.append(.init(name: $0, imageIndex: nil)) }
                    case "image":
                        block["attachment"]?["name"]?.string.map { files.append(.init(name: $0, imageIndex: index)) }
                    case "tool_result":
                        // The answer to a call of the assistant message before it.
                        guard let id = block["tool_use_id"]?.string, let at = items.lastIndex(where: { $0.id == "tool-\(id)" }),
                              case .tool(var tool) = items[at].kind else { break }
                        tool.status = block["is_error"]?.bool == true ? .failed : .done
                        tool.library = block["library"].flatMap { $0.isNull ? nil : $0 }
                        items[at].kind = .tool(tool)
                    default:
                        break  // a summary, a section, a quote, a skill: nothing this view draws
                    }
                }
                if !text.isEmpty || !files.isEmpty {
                    items.append(ThreadItem(
                        id: "message-\(message.id)",
                        kind: .user(messageID: message.id, text: text.joined(separator: "\n"), selection: selection, files: files)
                    ))
                }
            } else if let turnID = message.turnID, unfinished.contains(turnID), live[turnID] != nil {
                // A turn in flight is drawn from its events, which hold all of it.
                continue
            } else {
                for (index, block) in message.content.enumerated() {
                    switch block["type"]?.string {
                    case "text":
                        if let markdown = block["text"]?.string, !markdown.isEmpty {
                            items.append(ThreadItem(id: "message-\(message.id)-\(index)", kind: .assistant(markdown: markdown)))
                        }
                    case "tool_use":
                        if let id = block["id"]?.string, let name = block["name"]?.string {
                            // No result yet in the record: a cancelled turn leaves it so.
                            items.append(ThreadItem(id: "tool-\(id)", kind: .tool(.init(name: name, status: .pending, library: nil))))
                        }
                    default:
                        break  // thinking is not drawn
                    }
                }
            }
        }
        close(lastTurn)
        for turn in detail.turns where turn.finishedAt == nil {
            items += live[turn.id]?.items ?? []
        }
        return items
    }
}
