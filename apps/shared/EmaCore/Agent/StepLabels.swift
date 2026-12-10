import Foundation

/// A string of `Core.xcstrings` by a key made at run time: a step's verb by its kind, a summary's part.
func agentString(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: "Core")
}

/// A catalog format by a key made at run time, filled with `arguments`.
func agentString(_ key: String, _ arguments: any CVarArg...) -> String {
    String(format: agentString(key), locale: Locale.current, arguments: arguments)
}

/// A step's words (docs/ios-agent.md § The thread): its verb, its target, the detail after
/// it, a group's summary and the line a live group shows: the port of the web's
/// `useStepLabels`. The reading of the call is `Steps`; this only says it.
struct StepLabels {
    /// A library conversation: a document's own files are named by its Files path.
    let library: Bool

    /// The library batch kinds, whose summary counts the items a call took.
    private static let itemCounted: Set<Step.Kind> = [.move, .duplicate, .trash, .putBack]
    /// The kinds whose target is a file.
    private static let fileKinds: Set<Step.Kind> = [.read, .count, .edit, .create]
    /// The library tools' kinds: their targets are Files paths, the reader's own names.
    private static let libraryKinds: Set<Step.Kind> = [.browse, .folder, .move, .rename, .duplicate, .trash, .putBack, .newDocument]

    /// The SF Symbol each kind of step is drawn with.
    static func symbol(_ kind: Step.Kind) -> String {
        switch kind {
        case .read: "doc.text"
        case .search: "magnifyingglass"
        case .list: "folder"
        case .count: "number"
        case .run, .tool: "terminal"
        case .restart: "arrow.clockwise"
        case .edit, .rename: "pencil"
        case .create, .newDocument: "doc.badge.plus"
        case .page, .image: "photo"
        case .figure: "crop"
        case .skill, .papers: "book"
        case .web: "globe"
        case .fetch: "link"
        case .download: "arrow.down"
        case .convert: "doc.viewfinder"
        case .retry: "arrow.counterclockwise"
        case .browse: "folder"
        case .folder: "folder.badge.plus"
        case .move: "folder.badge.gearshape"
        case .duplicate: "plus.square.on.square"
        case .trash: "trash"
        case .putBack: "arrow.uturn.backward"
        }
    }

    /// The reader's word for one of the document's own files; nil for any other file.
    func ownFile(_ path: String, document: String? = nil) -> String? {
        let name = Steps.basename(path)
        guard name == "doc.md" || name == "notes.md" else { return nil }
        let document = document ?? Steps.ownFileDocument(path)
        if library, let document {
            return name == "doc.md" ? document : String(localized: "agent.files.notes_of \(document)", table: "Core")
        }
        return name == "doc.md" ? String(localized: "agent.files.document", table: "Core") : String(localized: "agent.files.notes", table: "Core")
    }

    /// A step's target as the line draws it; `own` is a word, not a name, so not in mono.
    func target(_ step: Step) -> (text: String, own: Bool) {
        if Self.libraryKinds.contains(step.kind) {
            if let items = step.items {
                return (items == 1 ? String(localized: "agent.step.items.one", table: "Core") : String(localized: "agent.step.items \(items)", table: "Core"), true)
            }
            if step.trash {
                return (String(localized: "agent.files.trash", table: "Core"), true)
            }
            return (step.target.isEmpty ? String(localized: "agent.files.all", table: "Core") : step.target, true)
        }
        let own = Self.fileKinds.contains(step.kind) ? ownFile(step.target, document: step.document) : nil
        return (own ?? step.target, own != nil)
    }

    func verb(_ step: Step) -> String {
        switch step.kind {
        case .page: String(localized: "agent.step.page \(step.page.map(String.init) ?? "?")", table: "Core")
        case .figure: String(localized: "agent.step.figure \(step.page.map(String.init) ?? "?")", table: "Core")
        default: agentString("agent.step.\(step.kind.rawValue)")
        }
    }

    func detail(_ step: Step) -> String {
        if let place = step.place {
            return String(localized: "agent.step.to \(place.isEmpty ? String(localized: "agent.files.all") : place)", table: "Core")
        }
        if let name = step.name, !name.isEmpty {
            return String(localized: "agent.step.rename_to \(name)", table: "Core")
        }
        if let lines = step.lines {
            guard let to = lines.to else {
                return String(localized: "agent.step.from_line \(lines.from)", table: "Core")
            }
            return to == lines.from ? String(localized: "agent.step.line \(lines.from)", table: "Core") : String(localized: "agent.step.lines \(lines.from) \(to)", table: "Core")
        }
        if let last = step.last {
            return String(localized: "agent.step.last_lines \(last)", table: "Core")
        }
        if let file = step.file {
            return String(localized: "agent.step.in_file \(ownFile(file, document: step.document) ?? file)", table: "Core")
        }
        return ""
    }

    /// How many steps of each kind a group took: a library batch counts its items.
    static func counts(_ steps: [StepItem]) -> [(kind: Step.Kind, count: Int)] {
        let kinds = steps.flatMap { item -> [Step.Kind] in
            switch item {
            case .skill: return [.skill]
            case .note: return []
            case .tool(let tool):
                let count = itemCounted.contains(tool.step.kind) ? max(1, tool.step.items ?? 1) : 1
                return Array(repeating: tool.step.kind, count: count)
            }
        }
        return Steps.countKinds(kinds)
    }

    /// What a group did, counted by kind: "Read 5 times, searched once, edited 7 times".
    func summary(_ steps: [StepItem]) -> String {
        let parts = Self.counts(steps).map { kind, count in
            count == 1 ? agentString("agent.summary.\(kind.rawValue).one") : agentString("agent.summary.\(kind.rawValue) %lld", count)
        }
        let text = parts.joined(separator: String(localized: "agent.summary.separator", table: "Core"))
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// What a live run is doing now: the step in flight when its last is a pending call,
    /// else thinking.
    func inFlight(_ steps: [StepItem]) -> String {
        guard case .tool(let last)? = steps.last, last.status == .pending else {
            return String(localized: "agent.thinking_now", table: "Core")
        }
        let step = last.step
        switch step.kind {
        case .page, .figure:
            return agentString("agent.doing.\(step.kind.rawValue) %@", step.page.map(String.init) ?? "?")
        case .restart:
            return agentString("agent.doing.restart")
        default:
            return agentString("agent.doing.\(step.kind.rawValue) %@", target(step).text)
        }
    }

    /// A group's line: the step in flight while live, else the counted summary.
    func groupLabel(_ steps: [StepItem], live: Bool) -> String {
        let counted = steps.filter { if case .note = $0 { false } else { true } }.count
        if live {
            let action = inFlight(steps)
            return counted > 0 ? String(localized: "agent.live_step \(action) \(counted)", table: "Core") : action
        }
        // A group of notes alone is the model thinking before it answered.
        let text = summary(steps)
        return text.isEmpty ? String(localized: "agent.thought", table: "Core") : text
    }

    static func duration(milliseconds: Int) -> String {
        let (minutes, seconds) = Steps.splitDuration(milliseconds: milliseconds)
        return minutes > 0 ? String(localized: "agent.duration.minutes \(minutes) \(seconds)", table: "Core") : String(localized: "agent.duration.seconds \(seconds)", table: "Core")
    }
}
