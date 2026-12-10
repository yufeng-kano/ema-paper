@preconcurrency import SwiftMath
import UIKit

/// Formulas typeset by SwiftMath (docs/ios-editor.md § Reading): a picture and where its
/// baseline sits, cached by TeX, size, colour and mode. One that fails is tried again with
/// the web's repairs (`app/lib/math.ts`); one that still fails answers nil, and the caller
/// shows its source.
@MainActor
enum MathRenderer {
    struct Rendered {
        let image: UIImage
        /// From the picture's bottom edge up to the formula's baseline.
        let baseline: CGFloat
        /// A display formula's `\tag{…}`, drawn beside it by the caller.
        let tag: String?
    }

    private final class Box {
        let rendered: Rendered?
        init(_ rendered: Rendered?) { self.rendered = rendered }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 2000
        return cache
    }()

    /// Commands transcriptions produce that the typesetter does not define, as the web
    /// defines them for KaTeX.
    private static let macros: [(String, String)] = [("\\degree", "^{\\circ}")]

    static func render(_ tex: String, size: CGFloat, color: UIColor, display: Bool) -> Rendered? {
        let key = "\(display ? "D" : "T")|\(size)|\(color.hashValue)|\(tex)" as NSString
        if let box = cache.object(forKey: key) {
            return box.rendered
        }
        var body = tex.jsTrimmed
        var tag: String?
        if display, let match = trailingTag.exec(body) {
            tag = match[1]?.jsTrimmed
            body = body.jsSlice(0, match.index)
        }
        for (name, expansion) in macros {
            body = body.replacingOccurrences(of: name, with: expansion)
        }
        var rendered = typeset(body, size: size, color: color, display: display)
        if rendered == nil {
            let repaired = balanceDelimiters(braceScripts(body))
            if repaired != body {
                rendered = typeset(repaired, size: size, color: color, display: display)
            }
        }
        let result = rendered.map { Rendered(image: $0.image, baseline: $0.baseline, tag: tag) }
        cache.setObject(Box(result), forKey: key)
        return result
    }

    private static func typeset(_ tex: String, size: CGFloat, color: UIColor, display: Bool) -> (image: UIImage, baseline: CGFloat)? {
        guard !tex.isBlank else { return nil }
        var math = MathImage(latex: tex, fontSize: size, textColor: color, labelMode: display ? .display : .text, textAlignment: .left)
        let (error, image, layout) = math.asImage()
        guard error == nil, let image, let layout else { return nil }
        // SwiftMath centres the formula vertically in its picture, at least half the size tall.
        let height = max(layout.ascent + layout.descent, size / 2)
        let baseline = (image.size.height - height) / 2 + layout.descent
        return (image, baseline)
    }

    // MARK: The web's repairs

    private static let trailingTag = Pattern(#"\s*\\tag\*?\{([^{}]*)\}\s*$"#)
    private static let script = Pattern(#"(?<!\\)[\^_]\s*(\\[a-zA-Z]+)\s*(?=\{)"#)
    private static let left = Pattern(#"\\left(?![a-zA-Z])"#)
    private static let right = Pattern(#"\\right(?![a-zA-Z])"#)

    /// The end of the run of `{…}` groups starting at `open`, or -1 when one never closes.
    private static func groupsEnd(_ tex: String, _ open: Int) -> Int {
        let units = Array(tex.utf16)
        var index = open
        while index < units.count, units[index] == 123 {
            var depth = 0
            while index < units.count {
                let unit = units[index]
                if unit == 92 {
                    index += 1
                } else if unit == 123 {
                    depth += 1
                } else if unit == 125 {
                    depth -= 1
                    if depth == 0 { break }
                }
                index += 1
            }
            if index >= units.count { return -1 }
            index += 1
        }
        return index
    }

    /// Braces round a bare command used as a script with its arguments: `V^\boldsymbol{\pi}`
    /// becomes `V^{\boldsymbol{\pi}}`.
    static func braceScripts(_ tex: String) -> String {
        var out = ""
        var cursor = 0
        for match in script.matches(tex) {
            let open = match.location + match.length
            let end = groupsEnd(tex, open)
            if end == -1 || match.location < cursor {
                continue
            }
            out += tex.jsSlice(cursor, match.location + 1) + "{" + (match[1] ?? "") + tex.jsSlice(open, end) + "}"
            cursor = end
        }
        return out + tex.jsSlice(cursor)
    }

    /// Null delimiters for an unmatched `\left` or `\right`.
    static func balanceDelimiters(_ tex: String) -> String {
        let lefts = left.matches(tex).count
        let rights = right.matches(tex).count
        if rights > lefts {
            return String(repeating: "\\left. ", count: rights - lefts) + tex
        }
        if lefts > rights {
            let tag = trailingTag.exec(tex)
            let body = tag.map { tex.jsSlice(0, $0.index) } ?? tex
            return body + String(repeating: " \\right.", count: lefts - rights) + (tag?.whole ?? "")
        }
        return tex
    }
}
