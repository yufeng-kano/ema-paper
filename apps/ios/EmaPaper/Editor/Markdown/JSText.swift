import Foundation

// The web's parser counts and slices text in UTF-16 code units, as JavaScript does, and its
// regular expressions use lookbehind, which Swift's own `Regex` lacks. The port therefore
// works on UTF-16 offsets over `NSString` and runs its expressions through ICU
// (`NSRegularExpression`), so an offset, a slice and a match mean what they mean in
// `apps/web/app/lib/markdown.ts` (docs/ios-editor.md § One parser, the web's).

/// A compiled pattern, as a JavaScript regular expression literal is.
struct Pattern: @unchecked Sendable {
    let regex: NSRegularExpression

    init(_ pattern: String, caseInsensitive: Bool = false, multiline: Bool = false) {
        // A pattern of the port's own: a typo is a programming error, caught by the tests.
        regex = try! NSRegularExpression(pattern: Self.icu(pattern, multiline: multiline), options: caseInsensitive ? [.caseInsensitive] : [])
    }

    /// The JavaScript pattern in ICU's syntax, each construct ICU reads otherwise spelled out:
    /// `\s` (ICU counts U+0085 and leaves U+FEFF out), `\d` (ICU takes every script's digits),
    /// `.` (ICU also stops at U+000B, U+000C and U+0085), `^` and `$` (ICU's lines also end at
    /// those three and its `$` also matches before a final line break). The `i` flag is not
    /// rewritten: ICU folds case across Unicode, so U+017F matches `s` where JavaScript's does not.
    static func icu(_ pattern: String, multiline: Bool) -> String {
        let space = #"\t\n\x{0B}\f\r\p{Zs}\x{2028}\x{2029}\x{FEFF}"#
        let breaks = #"\n\r\x{2028}\x{2029}"#
        var out = ""
        var inClass = false
        var escaped = false
        for char in pattern {
            if escaped {
                escaped = false
                switch char {
                case "s": out += inClass ? space : "[\(space)]"
                case "S": out += "[^\(space)]"
                case "d": out += inClass ? "0-9" : "[0-9]"
                case "D": out += "[^0-9]"
                default: out += "\\\(char)"
                }
                continue
            }
            switch char {
            case "\\": escaped = true
            case "[" where !inClass: inClass = true; out.append(char)
            case "]" where inClass: inClass = false; out.append(char)
            case "." where !inClass: out += "[^\(breaks)]"
            case "^" where !inClass && multiline: out += "(?:\\A|(?<=[\(breaks)]))"
            case "$" where !inClass: out += multiline ? "(?=[\(breaks)]|\\z)" : "\\z"
            default: out.append(char)
            }
        }
        return out
    }

    /// `pattern.test(text)`.
    func test(_ text: String) -> Bool {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

    /// `pattern.exec(text)` from the start, as a non-global expression runs.
    func exec(_ text: String) -> PatternMatch? {
        exec(text, from: 0)
    }

    /// `pattern.exec(text.slice(from))`: the slice is all the expression sees, so `^` is its
    /// start and nothing before it is looked behind at, as in JavaScript.
    func exec(_ text: String, from: Int) -> PatternMatch? {
        let ns = text as NSString
        guard from <= ns.length else { return nil }
        let range = NSRange(location: from, length: ns.length - from)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return PatternMatch(source: ns, result: match, base: from)
    }

    /// Every match, as `matchAll` gives them.
    func matches(_ text: String) -> [PatternMatch] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            PatternMatch(source: ns, result: $0, base: 0)
        }
    }

    /// `text.replace(pattern, replacement)` for a global expression, with a template.
    func replacingAll(in text: String, with template: String) -> String {
        let ns = text as NSString
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: template)
    }

    /// `text.replace(pattern, fn)` for a global expression.
    func replacingAll(in text: String, _ transform: (PatternMatch) -> String) -> String {
        let ns = text as NSString
        var out = ""
        var cursor = 0
        for result in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: result.range.location - cursor))
            out += transform(PatternMatch(source: ns, result: result, base: 0))
            cursor = result.range.location + result.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    /// `text.replace(pattern, replacement)` for a non-global expression: the first match only.
    func replacingFirst(in text: String, _ transform: (PatternMatch) -> String) -> String {
        let ns = text as NSString
        guard let result = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return text
        }
        return ns.substring(to: result.range.location)
            + transform(PatternMatch(source: ns, result: result, base: 0))
            + ns.substring(from: result.range.location + result.range.length)
    }
}

/// One match: `[0]` is the whole, `[n]` a group, nil when it took no part.
struct PatternMatch {
    let source: NSString
    let result: NSTextCheckingResult
    /// Where the slice the expression ran on starts in `source`.
    let base: Int

    subscript(_ group: Int) -> String? {
        guard group < result.numberOfRanges else { return nil }
        let range = result.range(at: group)
        return range.location == NSNotFound ? nil : source.substring(with: range)
    }

    /// The match's start in the slice it ran on (`match.index` of a sliced `exec`).
    var index: Int { result.range.location - base }
    /// Its start in the whole text.
    var location: Int { result.range.location }
    var length: Int { result.range.length }
    var whole: String { self[0] ?? "" }
}

extension String {
    /// UTF-16 length, `text.length` in JavaScript.
    var jsLength: Int { (self as NSString).length }

    /// `text.slice(start, end)` with non-negative offsets.
    func jsSlice(_ start: Int, _ end: Int? = nil) -> String {
        let ns = self as NSString
        let from = Swift.max(0, Swift.min(start, ns.length))
        let to = Swift.max(from, Swift.min(end ?? ns.length, ns.length))
        return ns.substring(with: NSRange(location: from, length: to - from))
    }

    /// `text.slice(0, -n)`.
    func jsDropLast(_ count: Int) -> String {
        jsSlice(0, Swift.max(0, jsLength - count))
    }

    /// The code unit at `index` as a one-unit string, `""` past the end (`text[index] ?? ''`).
    func jsChar(_ index: Int) -> String {
        let ns = self as NSString
        guard index >= 0, index < ns.length else { return "" }
        return ns.substring(with: NSRange(location: index, length: 1))
    }

    /// The code unit at `index`, nil past the end.
    func jsUnit(_ index: Int) -> unichar? {
        let ns = self as NSString
        guard index >= 0, index < ns.length else { return nil }
        return ns.character(at: index)
    }

    /// `text.indexOf(search, from)`, -1 when absent.
    func jsIndexOf(_ search: String, from: Int = 0) -> Int {
        let ns = self as NSString
        guard from <= ns.length else { return -1 }
        let found = ns.range(of: search, options: .literal, range: NSRange(location: from, length: ns.length - from))
        return found.location == NSNotFound ? -1 : found.location
    }

    /// `text.lastIndexOf(search)`.
    func jsLastIndexOf(_ search: String) -> Int {
        let found = (self as NSString).range(of: search, options: [.literal, .backwards])
        return found.location == NSNotFound ? -1 : found.location
    }

    func jsStartsWith(_ prefix: String) -> Bool {
        (self as NSString).hasPrefix(prefix)
    }

    func jsEndsWith(_ suffix: String) -> Bool {
        (self as NSString).hasSuffix(suffix)
    }

    /// `text.trim()`: JavaScript's white space and line terminators, the byte order mark included.
    var jsTrimmed: String {
        trimmingCharacters(in: JSWhitespace.set)
    }

    /// `text.trimEnd()`.
    var jsTrimmedEnd: String {
        let ns = self as NSString
        var end = ns.length
        while end > 0, JSWhitespace.contains(ns.character(at: end - 1)) {
            end -= 1
        }
        return ns.substring(to: end)
    }

    /// `text.trimStart()`.
    var jsTrimmedStart: String {
        let ns = self as NSString
        var start = 0
        while start < ns.length, JSWhitespace.contains(ns.character(at: start)) {
            start += 1
        }
        return ns.substring(from: start)
    }

    /// `text.split('\n')`: every piece, empty ones included.
    func jsSplit(_ separator: String) -> [String] {
        components(separatedBy: separator)
    }

    /// Whether the text is empty once trimmed (`!text.trim()`).
    var isBlank: Bool { jsTrimmed.isEmpty }
}

/// JavaScript's `\s`.
enum JSWhitespace {
    static let set: CharacterSet = {
        var set = CharacterSet.whitespacesAndNewlines
        set.insert(charactersIn: "\u{FEFF}")
        // Foundation also counts U+200B and U+0085; JavaScript's `\s` and `trim()` do not, and the
        // serializer's zero-width-space guard on a fence line inside code relies on that.
        set.remove(charactersIn: "\u{200B}\u{0085}")
        return set
    }()

    static func contains(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return set.contains(scalar)
    }

    /// Whether a one-unit string is white space (`/\s/.test(char)`).
    static func test(_ char: String) -> Bool {
        guard let unit = char.utf16.first, char.utf16.count == 1 else { return false }
        return contains(unit)
    }
}
