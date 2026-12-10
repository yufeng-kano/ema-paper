import Foundation

/// One row of the `/` menu (docs/ios-agent.md § The composer, *Commands*).
struct CommandOption: Equatable, Sendable, Identifiable {
    enum Group: Sendable {
        /// One of the reader's skills, sent as `command: name`.
        case skill
        /// The composer's own: `/new`, `/init`, `/compact`, `/rename`.
        case builtin
    }

    let name: String
    let description: String
    /// What the command takes, shown at the row's end and as the field's placeholder.
    let hint: String
    let group: Group

    var id: String { "\(group == .skill ? "skill" : "builtin")-\(name)" }
}

/// The composer's decisions that need no view: the port of the web's `composer.ts`.
enum ComposerRules {
    static let newCommand = "new"
    static let compactCommand = "compact"
    static let renameCommand = "rename"
    static let initCommand = "init"

    /// The builtin rows: `/new` and `/init` always, `/compact` and `/rename` only with a
    /// conversation open, the draft having nothing to compact or name.
    static func builtinCommands(conversationOpen: Bool) -> [CommandOption] {
        var rows = [
            CommandOption(name: newCommand, description: String(localized: "agent.command.new", table: "Core"), hint: "", group: .builtin),
            CommandOption(name: initCommand, description: String(localized: "agent.command.init", table: "Core"), hint: String(localized: "agent.command.init.hint", table: "Core"), group: .builtin),
        ]
        if conversationOpen {
            rows.append(CommandOption(name: compactCommand, description: String(localized: "agent.command.compact", table: "Core"), hint: String(localized: "agent.command.compact.hint", table: "Core"), group: .builtin))
            rows.append(CommandOption(name: renameCommand, description: String(localized: "agent.command.rename", table: "Core"), hint: String(localized: "agent.command.rename.hint", table: "Core"), group: .builtin))
        }
        return rows
    }

    /// The skills the menu lists: those the reader can run as `/name`, and in a library
    /// conversation not the ones that work on a document.
    static func skillCommands(_ skills: [ChatSkill], library: Bool) -> [CommandOption] {
        skills.filter { $0.userInvocable && !(library && $0.documentOnly) }
            .map { CommandOption(name: $0.name, description: $0.description, hint: $0.argumentHint ?? "", group: .skill) }
    }

    /// What follows the `/` while a command is being typed, lower case; nil when the draft
    /// is not one: it must start with `/` and hold no space yet.
    static func commandQuery(_ draft: String) -> String? {
        guard draft.hasPrefix("/") else { return nil }
        let term = draft.dropFirst()
        return term.contains(where: \.isWhitespace) ? nil : term.lowercased()
    }

    /// The commands a term matches: names that start with it first, then names or
    /// descriptions that merely contain it; the skills before the conversation's own.
    static func matchCommands(_ options: [CommandOption], _ term: String) -> [CommandOption] {
        let found: [CommandOption]
        if term.isEmpty {
            found = options
        } else {
            let starts = options.filter { $0.name.hasPrefix(term) }
            let contains = options.filter {
                !$0.name.hasPrefix(term) && ($0.name.contains(term) || $0.description.lowercased().contains(term))
            }
            found = starts + contains
        }
        return found.filter { $0.group == .skill } + found.filter { $0.group == .builtin }
    }

    /// A draft typed whole as `/name args` with no chip: the command the menu lists by that
    /// name and the arguments after it, or nil when the name is none of them.
    static func typedCommand(_ draft: String, options: [CommandOption]) -> (option: CommandOption, arguments: String)? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/") else { return nil }
        let body = text.dropFirst()
        let name = body.prefix { !$0.isWhitespace }
        guard !name.isEmpty, let option = options.first(where: { $0.name == name }) else { return nil }
        let arguments = body.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return (option, arguments)
    }

    /// A section's text as it is sent: whole, or nil when longer than the server takes,
    /// counted in code points as the server counts. No cap sends it whole.
    static func sectionText(_ source: String?, max: Int?) -> String? {
        guard let source else { return nil }
        if let max, source.unicodeScalars.count > max {
            return nil
        }
        return source
    }

    /// A section's heading as it is sent: cut with an ellipsis to the server's cap.
    static func sectionHeading(_ heading: String, max: Int?) -> String {
        guard let max, max >= 1 else { return heading }
        let scalars = Array(heading.unicodeScalars)
        guard scalars.count > max else { return heading }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars.prefix(max - 1))
        return String(view) + "…"
    }

    /// Whether a passage is past the server's cap: shown, never cut and never sent.
    static func passageTooLong(_ passage: String?, max: Int?) -> Bool {
        guard let passage, let max else { return false }
        return passage.unicodeScalars.count > max
    }

    /// What an ask does (docs/ios-agent.md § Asked from the document).
    enum AskOutcome: Equatable, Sendable {
        /// Goes at once.
        case send
        /// Waits in the composer, which takes focus.
        case focus
        /// Waits there without focus: a turn runs.
        case keep
        /// The composer already holds as many sections as a message takes: nothing is added.
        case full
    }

    /// What the composer held before an ask, as far as the ask's decision goes.
    struct Held: Equatable, Sendable {
        var draft = ""
        var command = false
        var selection = false
        var sections: [String] = []
        var attachments = false

        var isEmpty: Bool {
            draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !command && !selection && sections.isEmpty && !attachments
        }
    }

    /// Decides an ask: a section past the cap is refused whole; a sending ask goes at once only
    /// while nothing runs, the composer held nothing, and its passage fits.
    static func decide(_ ask: AgentAsk, held: Held, running: Bool, sectionsMax: Int?, passageMax: Int?) -> AskOutcome {
        if let section = ask.section, let max = sectionsMax, !held.sections.contains(section.id), held.sections.count >= max {
            return .full
        }
        if ask.send, !running, held.isEmpty, !passageTooLong(ask.selection, max: passageMax) {
            return .send
        }
        return running ? .keep : .focus
    }
}
