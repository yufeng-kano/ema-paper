// SHARED: owned by the Agent part; keep identical
import Foundation

/// A question for the agent from the document: a passage, a section, a command, and whether
/// it goes at once (docs/web.md § The agent panel, *Asked from the document*).
struct AgentAsk {
    var selection: String?
    var section: AgentAsk.Section?
    var command: String?
    var send: Bool

    struct Section {
        let id: String
        let title: String
    }
}
