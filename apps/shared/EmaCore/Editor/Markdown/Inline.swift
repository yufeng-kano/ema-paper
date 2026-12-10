import Foundation

// Inline content: `parseInline` and the math scans of `apps/web/app/lib/markdown.ts`, ported
// rule for rule (docs/web.md § Result viewer, *Math*, *Other block and inline shapes*). The
// links to the web and to the Files page, which only the agent's answers read, are left out:
// the answers keep their own renderer.

indirect enum InlineSegment: Equatable, Sendable {
    case text(String)
    /// `tex` is the source between the delimiters, verbatim.
    case math(tex: String)
    case strong([InlineSegment], src: String)
    case em([InlineSegment], src: String)
    case sup([InlineSegment], src: String)
    case sub([InlineSegment], src: String)
    case code(String, src: String)
    case br(src: String)
    /// A link to a section of the document, read in the notes alone (`cites`).
    case cite([InlineSegment], label: String, anchor: String, src: String)
}

struct InlineOptions: Sendable {
    /// Section links: the notes read them, the document does not.
    var cites = false
}

enum Inline {
    /// GFM's escapable ASCII punctuation.
    static let escapable = Pattern(##"[!"#$%&'()*+,\-./:;<=>?@\[\\\]^_`{|}~]"##)
    static let wordChar = Pattern(#"[\p{L}\p{N}_]"#)
    static let whitespaceRun = Pattern(#"\s+"#)

    static let brAt = Pattern(#"^<br\s*/?>"#, caseInsensitive: true)
    static let scriptAt = Pattern(#"^<(sup|sub)>([^\n]+?)</\1>"#, caseInsensitive: true)
    static let codeAt = Pattern(#"^`([^`\n]+)`"#)

    /// A closing marker preceded by a backslash that is itself not escaped cannot close: the
    /// web's `(?<!(?<!\\)\\)`, written as two lookbehinds ICU takes.
    private static let notEscapedCloser = #"(?<![^\\]\\)(?<!^\\)"#
    static let tripleAstAt = Pattern(#"^\*\*\*(?![\s*])((?:`[^`\n]*`|[^*\n])+?)(?<=\S)"# + notEscapedCloser + #"\*\*\*(?!\*)"#)
    static let strongAstAt = Pattern(#"^\*\*(?!\s)((?:`[^`\n]*`|[^*\n]|\*(?!\*))+?)(?<=\S)"# + notEscapedCloser + #"\*\*"#)
    static let emAstAt = Pattern(#"^\*(?![\s*])((?:`[^`\n]*`|[^*\n]|\*\*(?!\*))+?)(?<=\S)"# + notEscapedCloser + #"\*(?!\*)"#)
    static let strongUndAt = Pattern(#"^__(?!\s)((?:`[^`\n]*`|[^_\n]|_(?!_))+?)(?<=\S)"# + notEscapedCloser + #"__(?![\p{L}\p{N}_])"#)
    static let emUndAt = Pattern(#"^_(?![\s_])((?:`[^`\n]*`|[^_\n])+?)(?<=\S)"# + notEscapedCloser + #"_(?![\p{L}\p{N}_])"#)
    static let citeAt = Pattern(#"^\[((?:\\[\s\S]|[^\[\]\\\n])+)\]\((?:doc\.md)?#([^\s()]*(?:~(?:[^()\n]|\([^()\n]*\))*)?)\)"#)

    /// An odd run of backslashes before `index` escapes the character there.
    static func isEscaped(_ text: String, _ index: Int) -> Bool {
        var count = 0
        while index - 1 - count >= 0, text.jsUnit(index - 1 - count) == 92 {
            count += 1
        }
        return count % 2 == 1
    }

    /// The `$…$` span opening at `open`: it closes on the first dollar at brace depth zero,
    /// never across a backtick or a line break, never padded with space, never before a digit.
    static func mathSpanAt(_ text: String, _ open: Int) -> (tex: String, length: Int)? {
        var depth = 0
        var index = open + 1
        let length = text.jsLength
        while index < length {
            let unit = text.jsUnit(index)!
            if unit == 92 { // backslash
                index += 2
                continue
            }
            if unit == 96 || unit == 10 { // backtick, newline
                return nil
            }
            if unit == 123 {
                depth += 1
            } else if unit == 125 {
                depth = max(0, depth - 1)
            } else if unit == 36, depth == 0 {
                let tex = text.jsSlice(open + 1, index)
                let nextIsDigit = text.jsUnit(index + 1).map { $0 >= 48 && $0 <= 57 } ?? false
                if tex.isEmpty || JSWhitespace.test(tex.jsChar(0)) || JSWhitespace.test(tex.jsChar(tex.jsLength - 1)) || nextIsDigit {
                    return nil
                }
                return (tex, index + 1 - open)
            }
            index += 1
        }
        return nil
    }

    /// The `\( … \)` or `\[ … \]` span whose backslash is at `open`; `\[ … \]` only around TeX.
    static func latexMathAt(_ text: String, _ open: Int) -> (tex: String, length: Int)? {
        let kind = text.jsUnit(open + 1)
        let close: unichar
        switch kind {
        case 40: close = 41 // ( )
        case 91: close = 93 // [ ]
        default: return nil
        }
        var index = open + 2
        let length = text.jsLength
        while index < length {
            let unit = text.jsUnit(index)!
            if unit == 96 || unit == 10 {
                return nil
            }
            if unit != 92 {
                index += 1
                continue
            }
            if text.jsUnit(index + 1) == close {
                let tex = text.jsSlice(open + 2, index).jsTrimmed
                if tex.isEmpty || (kind == 91 && !Markdown.texLike.test(tex)) {
                    return nil
                }
                return (tex, index + 2 - open)
            }
            index += 2
        }
        return nil
    }

    // MARK: Styled runs

    private static func citeSegment(_ text: String, _ index: Int) -> (segment: InlineSegment, length: Int)? {
        guard let match = citeAt.exec(text, from: index), !(match[1] ?? "").isBlank else { return nil }
        let segments = parseInline(match[1] ?? "")
        let label = collapse(plainText(segments))
        return (.cite(segments, label: label, anchor: match[2] ?? "", src: match.whole), match.length)
    }

    /// The styled shapes inside one math-free run: emphasis, code, `<br>`, `<sup>`/`<sub>`,
    /// escapes and, with `cites`, section links. Anything that fails a marker's rules stays text.
    static func parseStyled(_ text: String, _ options: InlineOptions = InlineOptions()) -> [InlineSegment] {
        var segments: [InlineSegment] = []
        var cursor = 0
        var scan = 0
        let length = text.jsLength

        func pushText(_ value: String) {
            guard !value.isEmpty else { return }
            if case .text(let last) = segments.last {
                segments[segments.count - 1] = .text(last + value)
            } else {
                segments.append(.text(value))
            }
        }
        func flushText(_ end: Int) {
            if end > cursor {
                pushText(text.jsSlice(cursor, end))
            }
        }
        func push(_ segment: InlineSegment, _ count: Int) {
            flushText(scan)
            segments.append(segment)
            cursor = scan + count
            scan = cursor
        }

        while scan < length {
            let unit = text.jsUnit(scan)!
            // * _ ` < \ [
            guard unit == 42 || unit == 95 || unit == 96 || unit == 60 || unit == 92 || (options.cites && unit == 91) else {
                scan += 1
                continue
            }
            if unit == 92 {
                let escaped = text.jsChar(scan + 1)
                if !escaped.isEmpty, escapable.test(escaped) {
                    flushText(scan)
                    pushText(escaped)
                    cursor = scan + 2
                    scan = cursor
                    continue
                }
                scan += 1
                continue
            }
            if unit == 91 {
                if let cite = citeSegment(text, scan) {
                    push(cite.segment, cite.length)
                    continue
                }
                scan += 1
                continue
            }
            if unit == 60 {
                if let br = brAt.exec(text, from: scan) {
                    push(.br(src: br.whole), br.length)
                    continue
                }
                if let script = scriptAt.exec(text, from: scan) {
                    let inner = parseStyled(script[2] ?? "", options)
                    let segment: InlineSegment = (script[1] ?? "").lowercased() == "sub"
                        ? .sub(inner, src: script.whole) : .sup(inner, src: script.whole)
                    push(segment, script.length)
                    continue
                }
                scan += 1
                continue
            }
            if unit == 96 {
                if let code = codeAt.exec(text, from: scan) {
                    push(.code(code[1] ?? "", src: code.whole), code.length)
                    continue
                }
                scan += 1
                continue
            }
            if unit == 42, let triple = tripleAstAt.exec(text, from: scan) {
                let content = triple[1] ?? ""
                push(.em([.strong(parseStyled(content, options), src: "**\(content)**")], src: triple.whole), triple.length)
                continue
            }
            let wordBefore = scan > 0 && wordChar.test(text.jsChar(scan - 1))
            let strong = unit == 42 ? strongAstAt.exec(text, from: scan) : wordBefore ? nil : strongUndAt.exec(text, from: scan)
            if let strong {
                push(.strong(parseStyled(strong[1] ?? "", options), src: strong.whole), strong.length)
                continue
            }
            let em = unit == 42 ? emAstAt.exec(text, from: scan) : wordBefore ? nil : emUndAt.exec(text, from: scan)
            if let em {
                push(.em(parseStyled(em[1] ?? "", options), src: em.whole), em.length)
                continue
            }
            scan += 1
        }
        flushText(length)
        return segments
    }

    // MARK: Math first, then the styles

    /// While emphasis is read, each formula stands in as one opaque run between these two
    /// private-use characters.
    static let standInOpen = "\u{E000}"
    static let standInClose = "\u{E001}"
    static let standIn = Pattern("\u{E000}(\\d+)\u{E001}")

    private struct MathSource {
        let tex: String
        let src: String
    }

    private static func restoreSource(_ src: String, _ maths: [MathSource]) -> String {
        standIn.replacingAll(in: src) { match in
            let index = Int(match[1] ?? "") ?? -1
            return maths.indices.contains(index) ? maths[index].src : ""
        }
    }

    private static func restoreMath(_ segments: [InlineSegment], _ maths: [MathSource]) -> [InlineSegment] {
        var restored: [InlineSegment] = []
        for segment in segments {
            switch segment {
            case .text(let value):
                var last = 0
                for match in standIn.matches(value) {
                    if match.location > last {
                        restored.append(.text(value.jsSlice(last, match.location)))
                    }
                    let index = Int(match[1] ?? "") ?? -1
                    restored.append(.math(tex: maths.indices.contains(index) ? maths[index].tex : ""))
                    last = match.location + match.length
                }
                if last < value.jsLength {
                    restored.append(.text(value.jsSlice(last)))
                }
            case .strong(let inner, let src):
                restored.append(.strong(restoreMath(inner, maths), src: restoreSource(src, maths)))
            case .em(let inner, let src):
                restored.append(.em(restoreMath(inner, maths), src: restoreSource(src, maths)))
            case .sup(let inner, let src):
                restored.append(.sup(restoreMath(inner, maths), src: restoreSource(src, maths)))
            case .sub(let inner, let src):
                restored.append(.sub(restoreMath(inner, maths), src: restoreSource(src, maths)))
            case .cite(let inner, _, let anchor, let src):
                let segments = restoreMath(inner, maths)
                restored.append(.cite(segments, label: collapse(plainText(segments)), anchor: anchor, src: restoreSource(src, maths)))
            default:
                restored.append(segment)
            }
        }
        return restored
    }

    /// One line of prose split into text, formulas and styled segments (`parseInline`). Math is
    /// found first, candidate by candidate, a code span and a section link stepped over whole;
    /// emphasis is read after, each formula standing in as one opaque run.
    static func parseInline(_ text: String, _ options: InlineOptions = InlineOptions()) -> [InlineSegment] {
        var spans: [(at: Int, length: Int, tex: String)] = []
        var scan = 0
        let length = text.jsLength

        while scan < length {
            let dollar = text.jsIndexOf("$", from: scan)
            let latex = nextLatexOpen(text, from: scan)
            let open = dollar == -1 ? latex : latex == -1 ? dollar : min(dollar, latex)
            let tick = text.jsIndexOf("`", from: scan)
            let bracket = options.cites && open != -1 ? text.jsIndexOf("[", from: scan) : -1
            if bracket != -1, bracket < open, tick == -1 || bracket < tick {
                let cite = isEscaped(text, bracket) ? nil : citeSegment(text, bracket)
                scan = bracket + (cite?.length ?? 1)
                continue
            }
            if tick != -1, open == -1 || tick < open {
                let code = isEscaped(text, tick) ? nil : codeAt.exec(text, from: tick)
                scan = tick + (code?.length ?? 1)
                continue
            }
            if open == -1 {
                break
            }
            if isEscaped(text, open) {
                scan = open + 1
                continue
            }
            let match = text.jsUnit(open) == 36 ? mathSpanAt(text, open) : latexMathAt(text, open)
            guard let match else {
                scan = open + 1
                continue
            }
            spans.append((open, match.length, match.tex))
            scan = open + match.length
        }

        if spans.isEmpty {
            let segments = parseStyled(text, options)
            return segments.isEmpty ? [.text("")] : segments
        }
        if text.contains(standInOpen) || text.contains(standInClose) {
            var segments: [InlineSegment] = []
            var cursor = 0
            for span in spans {
                segments += parseStyled(text.jsSlice(cursor, span.at), options)
                segments.append(.math(tex: span.tex))
                cursor = span.at + span.length
            }
            segments += parseStyled(text.jsSlice(cursor), options)
            return segments
        }
        var standInText = ""
        var cursor = 0
        for (index, span) in spans.enumerated() {
            standInText += text.jsSlice(cursor, span.at) + standInOpen + String(index) + standInClose
            cursor = span.at + span.length
        }
        standInText += text.jsSlice(cursor)
        let maths = spans.map { MathSource(tex: $0.tex, src: text.jsSlice($0.at, $0.at + $0.length)) }
        return restoreMath(parseStyled(standInText, options), maths)
    }

    /// Where the next `\(` or `\[` could open, -1 when none.
    private static func nextLatexOpen(_ text: String, from: Int) -> Int {
        var at = text.jsIndexOf("\\", from: from)
        while at != -1 {
            if let next = text.jsUnit(at + 1), next == 40 || next == 91 {
                return at
            }
            at = text.jsIndexOf("\\", from: at + 1)
        }
        return -1
    }

    // MARK: Plain text

    static func collapse(_ text: String) -> String {
        whitespaceRun.replacingAll(in: text, with: " ").jsTrimmed
    }

    /// Segments as the text they draw: markdown removed, a formula as its TeX.
    static func plainText(_ segments: [InlineSegment]) -> String {
        segments.map { segment in
            switch segment {
            case .text(let value), .code(let value, _): value
            case .math(let tex): tex
            case .br: " "
            case .strong(let inner, _), .em(let inner, _), .sup(let inner, _), .sub(let inner, _), .cite(let inner, _, _, _): plainText(inner)
            }
        }
        .joined()
    }

    static func inlinePlain(_ text: String, _ options: InlineOptions = InlineOptions()) -> String {
        collapse(plainText(parseInline(text, options)))
    }

    /// A block as the text it reads as: a figure or an image its caption, a comment and a
    /// rule nothing, a quote its blocks one after another.
    static func blockPlain(_ block: ResultBlock, _ options: InlineOptions = InlineOptions()) -> String {
        switch block.kind {
        case .heading(let text, _), .paragraph(let text):
            return inlinePlain(text, options)
        case .list(_, let items, _):
            return items.map { inlinePlain($0, options) }.joined(separator: " ")
        case .math(let text), .code(let text, _):
            return collapse(text)
        case .table(let header, let rows):
            return ([header] + rows).flatMap { $0 }.map { inlinePlain($0, options) }.filter { !$0.isEmpty }.joined(separator: " ")
        case .figure(_, _, _, let caption), .image(_, _, let caption):
            return caption.map { inlinePlain($0, options) } ?? ""
        case .toc(let entries):
            return entries.map { entry in
                [inlinePlain(entry.title), entry.page.map { inlinePlain($0) } ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
            }
            .joined(separator: " ")
        case .quote(let blocks):
            return blocks.map { blockPlain($0, options) }.filter { !$0.isEmpty }.joined(separator: " ")
        case .comment, .rule:
            return ""
        }
    }

    /// Text as a passage is compared: spacing ignored.
    static func passageKey(_ text: String) -> String {
        whitespaceRun.replacingAll(in: text, with: "")
    }

    /// The first words of a text: at most `words` words, then at most `chars` code points.
    static func firstWords(_ text: String, words: Int = 8, chars: Int = 60) -> String {
        let cut = collapse(text).split(separator: " ", omittingEmptySubsequences: false).prefix(words).joined(separator: " ")
        let points = Array(cut.unicodeScalars)
        if points.count > chars {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: points.prefix(chars))
            return String(view).jsTrimmed
        }
        return cut.jsTrimmed
    }
}
