import Foundation

/// A tool call read as a step of the thread: the port of the web's `apps/web/app/lib/steps.ts`
/// (docs/ios-agent.md § The thread). The thread never shows a raw tool name or a command's
/// boilerplate: `bash cd "/workspace/files/…"; sed -n 16,60p doc.md` is *Read doc.md ·
/// lines 16–60*. Reading a command is deliberately shallow — the first program of the first
/// command — and anything it does not recognise is a plain *Run* naming the program.
struct Step: Equatable, Sendable {
    /// Every kind of step, in the order a group's summary names them: what was looked at,
    /// then what changed.
    enum Kind: String, CaseIterable, Sendable {
        case read, search, list, browse, count, page, figure, skill, web, papers, fetch, run, restart
        case edit, create, download, convert, retry, image
        case folder, newDocument, move, rename, duplicate, trash, putBack, tool
    }

    struct Lines: Equatable, Sendable {
        let from: Int
        /// Nil runs to the end of the file.
        let to: Int?
    }

    var kind: Kind
    /// What the step acted on, drawn in mono: a file, a pattern, a program, a skill. A
    /// library tool's is a Files path, `""` the top.
    var target: String
    /// The file a search ran over, or the file an image went into.
    var file: String?
    var lines: Lines?
    /// A read of the file's last lines.
    var last: Int?
    var page: Int?
    /// Where a shell command `cd`'d first.
    var cwd: String?
    /// A library batch of more than one item: how many, in place of a target.
    var items: Int?
    /// The folder a move or a copy went into, as a Files path.
    var place: String?
    /// A rename's new name.
    var name: String?
    /// A listing of the Trash rather than a folder.
    var trash = false
    /// The document whose own `doc.md` or `notes.md` the step's file is, by its Files path.
    var document: String?

    init(
        _ kind: Kind, _ target: String, file: String? = nil, lines: Lines? = nil, last: Int? = nil, page: Int? = nil,
        cwd: String? = nil, items: Int? = nil, place: String? = nil, name: String? = nil, trash: Bool = false, document: String? = nil
    ) {
        self.kind = kind
        self.target = target
        self.file = file
        self.lines = lines
        self.last = last
        self.page = page
        self.cwd = cwd
        self.items = items
        self.place = place
        self.name = name
        self.trash = trash
        self.document = document
    }
}

enum Steps {
    /// The chat agent's editor tool (docs/chat.md § Tools).
    static let editorTool = "str_replace_based_edit_tool"

    static func basename(_ path: String) -> String {
        var trimmed = Substring(path)
        while trimmed.hasSuffix("/") {
            trimmed = trimmed.dropLast()
        }
        if let slash = trimmed.lastIndex(of: "/") {
            let name = trimmed[trimmed.index(after: slash)...]
            return name.isEmpty ? String(trimmed) : String(name)
        }
        return String(trimmed)
    }

    // MARK: Shell commands

    /// The command up to the first unquoted `|`, `&`, `;` or newline.
    static func firstCommand(_ command: String) -> String {
        let chars = Array(command)
        var quote: Character?
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if let open = quote {
                if char == "\\" && open == "\"" {
                    index += 1
                } else if char == open {
                    quote = nil
                }
                index += 1
                continue
            }
            if char == "\\" {
                index += 1
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "|" || char == "&" || char == ";" || char == "\n" {
                return String(chars[..<index])
            }
            index += 1
        }
        return command
    }

    /// Shell words, quotes removed: enough of the grammar to read a command, not to run one.
    static func shellWords(_ command: String) -> [String] {
        let chars = Array(command)
        var words: [String] = []
        var current = ""
        var started = false
        var quote: Character?
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if let open = quote {
                if char == open {
                    quote = nil
                } else if char == "\\" && open == "\"" && index + 1 < chars.count {
                    current.append(chars[index + 1])
                    index += 1
                } else {
                    current.append(char)
                }
                index += 1
                continue
            }
            if char == "\"" || char == "'" {
                quote = char
                started = true
            } else if char == "\\" && index + 1 < chars.count {
                current.append(chars[index + 1])
                index += 1
                started = true
            } else if char.isWhitespace {
                if started {
                    words.append(current)
                }
                current = ""
                started = false
            } else {
                current.append(char)
                started = true
            }
            index += 1
        }
        if started {
            words.append(current)
        }
        return words
    }

    /// Options that take the next word as their value, per program.
    private static let valueOptions: [String: Set<String>] = [
        "grep": ["-e", "-f", "-m", "-A", "-B", "-C", "--regexp", "--file", "--max-count"],
        "rg": ["-e", "-f", "-m", "-A", "-B", "-C", "-g", "-t", "-T", "--glob", "--type", "--max-count", "--regexp"],
        "head": ["-n", "-c", "--lines", "--bytes"],
        "tail": ["-n", "-c", "--lines", "--bytes"],
        "sed": ["-e", "-f", "--expression", "--file"],
    ]

    /// A redirection (`>`, `2>>`, `<<EOF`, `&>`): not an operand.
    private static func isRedirect(_ word: String) -> Bool {
        word.prefixMatch(of: /\d*(?:<<?<?|>>?|&>>?|>&|<&)/) != nil
    }

    /// A redirection alone, which takes the next word as its file.
    private static func isRedirectAlone(_ word: String) -> Bool {
        word.wholeMatch(of: /\d*(?:<<?<?|>>?|&>>?|>&|<&)/) != nil
    }

    /// The words that are not options, nor an option's value, nor a redirection.
    static func operands(_ program: String, _ args: [String]) -> [String] {
        let takesValue = valueOptions[program] ?? []
        var out: [String] = []
        var index = 0
        while index < args.count {
            let word = args[index]
            if word == "--" {
                out += args[(index + 1)...].filter { !isRedirect($0) }
                break
            }
            if isRedirect(word) {
                if isRedirectAlone(word) {
                    index += 1
                }
            } else if word == "-" {
                // standard input
            } else if word.hasPrefix("-") && word.count > 1 {
                if takesValue.contains(word) {
                    index += 1
                }
            } else {
                out.append(word)
            }
            index += 1
        }
        return out
    }

    /// The value of an option given as `-n 5`, `-n5`, `-5` or `--lines=5`.
    private static func optionValue(_ args: [String], short: String, long: String) -> String? {
        for (index, word) in args.enumerated() {
            if word == short || word == long {
                return index + 1 < args.count ? args[index + 1] : nil
            }
            if word.hasPrefix("\(long)=") {
                return String(word.dropFirst(long.count + 1))
            }
            if word.hasPrefix(short) && word.count > short.count {
                return String(word.dropFirst(short.count))
            }
            if word.wholeMatch(of: /-\d+/) != nil {
                return String(word.dropFirst())
            }
        }
        return nil
    }

    private static func readSed(_ args: [String], cwd: String?) -> Step {
        if args.contains(where: { $0 == "-i" || $0.hasPrefix("-i") || $0 == "--in-place" }) {
            let files = Array(operands("sed", args).dropFirst())
            return Step(.edit, files.first ?? "sed", cwd: cwd)
        }
        let quiet = args.contains("-n") || args.contains("--quiet")
        let expressionAt = args.firstIndex { $0 == "-e" || $0 == "--expression" }
        let words = operands("sed", args)
        let script = expressionAt.map { $0 + 1 < args.count ? args[$0 + 1] : "" } ?? (words.first ?? "")
        let files = expressionAt != nil ? words : Array(words.dropFirst())
        let first = script.split(separator: ";", omittingEmptySubsequences: false).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if quiet, let file = files.first, let print = first.wholeMatch(of: /(\d+)(?:,(\d+|\$))?p/) {
            let from = Int(print.1) ?? 0
            let to: Int? = print.2.map { $0 == "$" ? nil : Int($0) } ?? from
            return Step(.read, file, lines: .init(from: from, to: to), cwd: cwd)
        }
        return Step(.run, (["sed"] + files.prefix(1)).joined(separator: " "), cwd: cwd)
    }

    private static func readHead(_ args: [String], cwd: String?) -> Step {
        let count = Int(optionValue(args, short: "-n", long: "--lines") ?? "10")
        guard let file = operands("head", args).first else {
            return Step(.run, "head", cwd: cwd)
        }
        return Step(.read, file, lines: count.flatMap { $0 > 0 ? .init(from: 1, to: $0) : nil }, cwd: cwd)
    }

    private static func readTail(_ args: [String], cwd: String?) -> Step {
        let raw = optionValue(args, short: "-n", long: "--lines") ?? "10"
        guard let file = operands("tail", args).first else {
            return Step(.run, "tail", cwd: cwd)
        }
        if raw.hasPrefix("+") {
            return Step(.read, file, lines: Int(raw.dropFirst()).map { .init(from: $0, to: nil) }, cwd: cwd)
        }
        return Step(.read, file, last: Int(raw).flatMap { $0 > 0 ? $0 : nil }, cwd: cwd)
    }

    private static func readSearch(_ program: String, _ args: [String], cwd: String?) -> Step {
        let key = program == "rg" ? "rg" : "grep"
        let explicit = args.firstIndex { $0 == "-e" || $0 == "--regexp" }
        let words = operands(key, args)
        let pattern = explicit.map { $0 + 1 < args.count ? args[$0 + 1] : "" } ?? (words.first ?? "")
        let files = explicit != nil ? words : Array(words.dropFirst())
        // A basic regular expression's alternation, `\|`, reads as the `|` it means.
        return Step(.search, pattern.replacingOccurrences(of: "\\|", with: "|"), file: files.first, cwd: cwd)
    }

    private static func unquote(_ word: String) -> String {
        if word.count >= 2, (word.hasPrefix("\"") && word.hasSuffix("\"")) || (word.hasPrefix("'") && word.hasSuffix("'")) {
            return String(word.dropFirst().dropLast())
        }
        return word
    }

    /// A shell command as a step.
    static func readShell(_ command: String) -> Step {
        var rest = command.trimmingCharacters(in: .whitespacesAndNewlines)
        var cwd: String?
        // The `cd "<the document's path>" &&` (or `;`) the agent opens nearly every command with.
        if let cd = rest.prefixMatch(of: /\s*cd\s+("(?:[^"\\]|\\.)*"|'[^']*'|[^\s;&|]+)\s*(?:&&|;)\s*/) {
            cwd = unquote(String(cd.1))
            rest = String(rest[cd.range.upperBound...])
        }
        var words = shellWords(firstCommand(rest))
        // `LC_ALL=C grep …`: the assignments are not the program.
        while let first = words.first, first.prefixMatch(of: /[A-Za-z_][A-Za-z0-9_]*=/) != nil {
            words.removeFirst()
        }
        let program = basename(words.first ?? "")
        let args = Array(words.dropFirst())
        switch program {
        case "":
            return Step(.run, rest.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? "", cwd: cwd)
        case "sed":
            return readSed(args, cwd: cwd)
        case "head":
            return readHead(args, cwd: cwd)
        case "tail":
            return readTail(args, cwd: cwd)
        case "cat", "less", "more", "nl", "bat":
            if let file = operands(program, args).first {
                return Step(.read, file, cwd: cwd)
            }
            return Step(.run, program, cwd: cwd)
        case "grep", "egrep", "fgrep", "rg":
            return readSearch(program, args, cwd: cwd)
        case "ls", "tree", "find":
            return Step(.list, operands(program, args).first ?? ".", cwd: cwd)
        case "wc":
            if let file = operands("wc", args).first {
                return Step(.count, file, cwd: cwd)
            }
            return Step(.run, "wc", cwd: cwd)
        default:
            // `python3 -c "…"`: the code is no name for the step; the program is.
            let operand = args.contains("-c") ? nil : operands(program, args).first
            return Step(.run, operand.map { "\(program) \($0)" } ?? program, cwd: cwd)
        }
    }

    // MARK: Any tool call

    /// The document a workspace path is one of the own files of, by its Files path:
    /// `DL/iBOT.pdf` for `/workspace/files/DL/iBOT.pdf/doc.md` or its `notes.md`.
    static func ownFileDocument(_ path: String) -> String? {
        path.wholeMatch(of: /\/workspace\/files\/(.+)\/(?:doc|notes)\.md/).map { String($0.1) }
    }

    /// A library tool's path as the Files page names it; `""` is the top.
    static func filesPath(_ value: JSONValue?) -> String {
        var path = (value?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let workspace = path.prefixMatch(of: /\/workspace\/files(?:\/|$)/) {
            path = String(path[workspace.range.upperBound...])
            if path.hasSuffix("/doc.md") {
                path.removeLast("/doc.md".count)
            }
        }
        return path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func libraryBatch(_ kind: Step.Kind, _ paths: JSONValue?) -> Step {
        let items = paths?.array ?? []
        return items.count == 1 ? Step(kind, filesPath(items[0])) : Step(kind, "", items: items.count)
    }

    private static func integer(_ value: JSONValue?) -> Int? {
        switch value {
        case .int(let number): Int(number)
        case .double(let number) where number.rounded() == number: Int(number)
        case .string(let text): Int(text)
        default: nil
        }
    }

    private static func readEditor(_ input: JSONValue) -> Step {
        let path = input["path"]?.string ?? ""
        let target = basename(path)
        let document = ownFileDocument(path)
        switch input["command"]?.string {
        case "view":
            let range = input["view_range"]?.array
            let from = integer(range?.first)
            let to = range.flatMap { $0.count > 1 ? integer($0[1]) : nil }
            return Step(.read, target, lines: from.map { .init(from: $0, to: to == nil || to == -1 ? nil : to) }, document: document)
        case "create":
            return Step(.create, target, document: document)
        case "str_replace", "insert":
            return Step(.edit, target, document: document)
        default:
            return Step(.tool, editorTool)
        }
    }

    /// One tool call as a step: what the thread draws instead of the raw call.
    static func read(_ name: String, _ input: JSONValue) -> Step {
        switch name {
        case "bash":
            if input["restart"]?.bool == true {
                return Step(.restart, "")
            }
            var step = readShell(input["command"]?.string ?? "")
            // The file it read, counted, edited or searched, from where it `cd`'d when relative.
            let file = (step.kind == .search ? step.file : step.kind == .run ? nil : step.target) ?? ""
            let full = file.hasPrefix("/") || step.cwd == nil ? file : "\(step.cwd!)/\(file)"
            if let document = ownFileDocument(full) {
                step.document = document
            }
            return step
        case editorTool:
            return readEditor(input)
        case "view_page":
            return Step(.page, "", page: integer(input["page"]))
        case "view_figure":
            return Step(.figure, "", page: integer(input["page"]))
        case "skill":
            return Step(.skill, input["name"]?.string ?? "")
        case "web_search":
            return Step(.web, input["query"]?.string ?? "")
        case "search_papers":
            return Step(.papers, input["query"]?.string ?? "")
        case "read_url":
            return Step(.fetch, input["url"]?.string ?? "")
        case "download_file":
            // The name the call asked for, else its URL: what the reader will find in Files.
            let asked = input["name"]?.string ?? ""
            return Step(.download, asked.isEmpty ? input["url"]?.string ?? "" : asked)
        case "convert_file":
            return Step(input["retry"]?.bool == true ? .retry : .convert, basename(input["path"]?.string ?? ""))
        case "insert_image":
            let document = input["document"]?.string ?? ""
            let file = basename(document)
            return Step(.image, basename(input["image"]?.string ?? ""), file: file.isEmpty ? nil : file, document: ownFileDocument(document))
        case "list_files":
            return input["trash"]?.bool == true ? Step(.browse, "", trash: true) : Step(.browse, filesPath(input["path"]))
        case "new_folder":
            return Step(.folder, filesPath(input["path"]))
        case "new_document":
            return Step(.newDocument, filesPath(input["path"]))
        case "rename":
            return Step(.rename, filesPath(input["path"]), name: input["name"]?.string ?? "")
        case "move":
            var step = libraryBatch(.move, input["paths"])
            step.place = filesPath(input["to"])
            return step
        case "copy":
            var step = libraryBatch(.duplicate, input["paths"])
            step.place = filesPath(input["to"])
            return step
        case "trash":
            return libraryBatch(.trash, input["paths"])
        case "put_back":
            return libraryBatch(.putBack, input["paths"])
        default:
            return Step(.tool, name)
        }
    }

    // MARK: Groups

    /// Folds every run of consecutive items `inRun` accepts into one value `group` makes of
    /// it, leaving the rest where they stand.
    static func groupRuns<T, G>(_ items: [T], inRun: (T) -> Bool, group: ([T]) -> G, other: (T) -> G) -> [G] {
        var out: [G] = []
        var run: [T] = []
        for item in items {
            if inRun(item) {
                run.append(item)
                continue
            }
            if !run.isEmpty {
                out.append(group(run))
                run = []
            }
            out.append(other(item))
        }
        if !run.isEmpty {
            out.append(group(run))
        }
        return out
    }

    /// How many steps of each kind, in the summary's order, kinds with none left out.
    static func countKinds(_ kinds: [Step.Kind]) -> [(kind: Step.Kind, count: Int)] {
        var counts: [Step.Kind: Int] = [:]
        for kind in kinds {
            counts[kind, default: 0] += 1
        }
        return Step.Kind.allCases.compactMap { kind in counts[kind].map { (kind, $0) } }
    }

    // MARK: Diffs

    struct DiffLine: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case added, removed, context, hunk
        }

        let kind: Kind
        let text: String
    }

    /// A unified diff as lines: the file header dropped, the hunk markers kept.
    static func parseDiff(_ diff: String) -> [DiffLine] {
        var body = diff
        if body.hasSuffix("\n") {
            body.removeLast()
        }
        var lines: [DiffLine] = []
        for line in body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                continue
            }
            if line.hasPrefix("@@") {
                lines.append(.init(kind: .hunk, text: line))
            } else if line.hasPrefix("+") {
                lines.append(.init(kind: .added, text: String(line.dropFirst())))
            } else if line.hasPrefix("-") {
                lines.append(.init(kind: .removed, text: String(line.dropFirst())))
            } else {
                lines.append(.init(kind: .context, text: line.hasPrefix(" ") ? String(line.dropFirst()) : line))
            }
        }
        return lines
    }

    /// The diff a stored editor call implies, for a card whose `edit` event is not at hand.
    static func diffFromInput(_ input: JSONValue) -> [DiffLine] {
        let removed = input["old_str"]?.string ?? ""
        let added = input["new_str"]?.string ?? input["insert_text"]?.string ?? input["file_text"]?.string ?? ""
        func lines(_ text: String, _ kind: DiffLine.Kind) -> [DiffLine] {
            text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false).map { .init(kind: kind, text: String($0)) }
        }
        return lines(removed, .removed) + lines(added, .added)
    }

    static func addedLines(_ lines: [DiffLine]) -> Int {
        lines.filter { $0.kind == .added }.count
    }

    // MARK: Outputs and durations

    /// A tool result's text, whatever shape it was stored in: images stand as a marker.
    static func resultText(_ content: JSONValue?) -> String {
        switch content {
        case .string(let text): return text
        case .array(let blocks):
            return blocks.compactMap { block -> String? in
                switch block["type"]?.string {
                case "text": block["text"]?.string
                case "image": "[image]"
                default: nil
                }
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        default: return ""
        }
    }

    /// Whole minutes and the seconds left, for "1 min 48 s".
    static func splitDuration(milliseconds: Int) -> (minutes: Int, seconds: Int) {
        let total = max(0, Int((Double(milliseconds) / 1000).rounded()))
        return (total / 60, total % 60)
    }
}
