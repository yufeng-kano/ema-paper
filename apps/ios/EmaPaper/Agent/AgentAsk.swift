import Foundation

/// What the reader's view asks the agent panel to put in the composer: a passage, a whole
/// section, a command, and whether to send at once (docs/ios-agent.md § Asked from the
/// document). The Editor part makes it; an identical copy of this file lives in its tree.
struct AgentAsk: Equatable, Sendable {
    var selection: String?
    var section: Section?
    var command: String?
    var send: Bool

    struct Section: Equatable, Sendable {
        let id: String
        let title: String
    }
}
