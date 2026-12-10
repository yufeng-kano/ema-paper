import UIKit

extension NSAttributedString.Key {
    /// A line's `LineStyle.encoded`, on the whole line.
    static let emaLine = NSAttributedString.Key("EmaPaper.line")
    /// On an item's marker: drawn, never read back as words.
    static let emaMarker = NSAttributedString.Key("EmaPaper.marker")
    /// The run's `InlineMarks.rawValue`.
    static let emaMarks = NSAttributedString.Key("EmaPaper.marks")
    /// A formula's TeX, on its attachment character.
    static let emaMath = NSAttributedString.Key("EmaPaper.math")
    /// A section link's source, on its label.
    static let emaCite = NSAttributedString.Key("EmaPaper.cite")
}

/// How prose is drawn in one of the two files.
struct ProseStyle: Equatable {
    var file: UndoFile
    var bodySize: CGFloat

    static func body(_ file: UndoFile) -> ProseStyle {
        ProseStyle(file: file, bodySize: UIFont.preferredFont(forTextStyle: .body).pointSize + (file == .document ? 1 : 0))
    }

    /// Two heading sizes in the document, three in the notes, as the web draws them.
    func headingSize(_ level: Int) -> CGFloat {
        switch file {
        case .document: level <= 2 ? bodySize * 1.4 : bodySize * 1.18
        case .notes: level <= 1 ? bodySize * 1.3 : (level == 2 ? bodySize * 1.15 : bodySize * 1.04)
        }
    }
}

/// Lines of prose as an attributed string and back (docs/ios-editor.md § Reading, § Editing).
@MainActor
enum ProseRenderer {
    static let citeScheme = "emapaper-cite"

    static func attributed(_ lines: [ProseLine], style: ProseStyle) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let lineAttributes: [NSAttributedString.Key: Any] = [.emaLine: line.style.encoded]
            if index > 0 {
                out.append(NSAttributedString(string: "\n", attributes: [.emaLine: lines[index - 1].style.encoded]))
            }
            let marker = line.style.marker
            if !marker.isEmpty {
                var attributes = lineAttributes
                attributes[.emaMarker] = true
                out.append(NSAttributedString(string: marker, attributes: attributes))
            }
            for run in line.runs {
                out.append(piece(run, lineAttributes))
            }
        }
        restyle(out, style: style)
        return out
    }

    private static func piece(_ run: InlineRun, _ line: [NSAttributedString.Key: Any]) -> NSAttributedString {
        var attributes = line
        switch run {
        case .text(let text, let marks):
            attributes[.emaMarks] = marks.rawValue
            return NSAttributedString(string: text, attributes: attributes)
        case .math(let tex, let marks):
            attributes[.emaMarks] = marks.rawValue
            attributes[.emaMath] = tex
            attributes[.attachment] = NSTextAttachment()
            return NSAttributedString(string: ProseLines.attachment, attributes: attributes)
        case .hardBreak:
            return NSAttributedString(string: ProseLines.lineBreak, attributes: attributes)
        case .sectionLink(let src, let label, _):
            attributes[.emaCite] = src
            if let encoded = src.addingPercentEncoding(withAllowedCharacters: .alphanumerics), let url = URL(string: "\(citeScheme):\(encoded)") {
                attributes[.link] = url
            }
            return NSAttributedString(string: label, attributes: attributes)
        }
    }

    static func lineStyle(_ text: NSAttributedString, at location: Int) -> LineStyle {
        guard location < text.length, let encoded = text.attribute(.emaLine, at: location, effectiveRange: nil) as? String else {
            return LineStyle(kind: .paragraph)
        }
        return LineStyle(encoded: encoded) ?? LineStyle(kind: .paragraph)
    }

    /// Fonts, paragraph styles and formula pictures from the text's own attributes: run after
    /// every edit, so a typed character takes its line's and its marks' look.
    static func restyle(_ text: NSMutableAttributedString, style: ProseStyle, lineRange: NSRange? = nil) {
        let string = text.string as NSString
        let whole = lineRange ?? NSRange(location: 0, length: string.length)
        text.beginEditing()
        string.enumerateSubstrings(in: whole, options: [.byParagraphs, .substringNotRequired]) { _, range, enclosing, _ in
            let line = lineStyle(text, at: enclosing.location)
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = line.isItem ? 4 : style.bodySize * 0.6
            paragraph.lineSpacing = 2
            var indent: CGFloat = line.quoted ? 18 : 0
            if line.isItem {
                let markerWidth = (line.marker as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: style.bodySize)]).width
                paragraph.firstLineHeadIndent = indent + 6
                indent += 6 + markerWidth
            } else {
                paragraph.firstLineHeadIndent = indent
            }
            paragraph.headIndent = indent
            if case .heading = line.kind {
                paragraph.paragraphSpacingBefore = style.bodySize * 0.5
            }
            text.addAttribute(.paragraphStyle, value: paragraph, range: enclosing)
            text.addAttribute(.emaLine, value: line.encoded, range: enclosing)
            // The line's end takes its face, so an empty line is as tall as its kind.
            text.addAttribute(.font, value: font([], line: line, style: style), range: enclosing)
            let color: UIColor = line.quoted ? .secondaryLabel : .label
            text.enumerateAttributes(in: range) { attributes, run, _ in
                let marks = InlineMarks(rawValue: attributes[.emaMarks] as? Int ?? 0)
                let font = Self.font(marks, line: line, style: style)
                var updates: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: attributes[.emaCite] != nil ? UIColor.tintColor : color]
                if marks.contains(.superscript) {
                    updates[.baselineOffset] = style.bodySize * 0.35
                } else if marks.contains(.subscript) {
                    updates[.baselineOffset] = -style.bodySize * 0.2
                } else {
                    text.removeAttribute(.baselineOffset, range: run)
                }
                if marks.contains(.code) {
                    updates[.backgroundColor] = UIColor.secondarySystemFill
                } else if attributes[.emaCite] != nil {
                    updates[.backgroundColor] = UIColor.tintColor.withAlphaComponent(0.1)
                } else {
                    text.removeAttribute(.backgroundColor, range: run)
                }
                text.addAttributes(updates, range: run)
                if attributes[.emaMarker] != nil {
                    text.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: run)
                    text.addAttribute(.font, value: UIFont.systemFont(ofSize: style.bodySize), range: run)
                }
                if let tex = attributes[.emaMath] as? String {
                    text.addAttribute(.attachment, value: mathAttachment(tex, size: font.pointSize, color: color), range: run)
                }
            }
        }
        text.endEditing()
    }

    static func font(_ marks: InlineMarks, line: LineStyle, style: ProseStyle) -> UIFont {
        var size = style.bodySize
        var weight: UIFont.Weight = .regular
        if case .heading(let level) = line.kind {
            size = style.headingSize(level)
            weight = .semibold
        }
        if marks.contains(.superscript) || marks.contains(.subscript) {
            size *= 0.75
        }
        if marks.contains(.code) {
            return UIFont.monospacedSystemFont(ofSize: size * 0.92, weight: marks.contains(.bold) ? .bold : weight)
        }
        var font = UIFont.systemFont(ofSize: size, weight: marks.contains(.bold) ? .bold : weight)
        if marks.contains(.italic), let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
            font = UIFont(descriptor: descriptor, size: size)
        }
        return font
    }

    /// A formula on the text's baseline; one SwiftMath refuses shows its TeX in the text face.
    static func mathAttachment(_ tex: String, size: CGFloat, color: UIColor) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        if let rendered = MathRenderer.render(tex, size: size, color: color, display: false) {
            attachment.image = rendered.image
            attachment.bounds = CGRect(x: 0, y: -rendered.baseline, width: rendered.image.size.width, height: rendered.image.size.height)
        } else {
            let source = NSAttributedString(string: "$\(tex)$", attributes: [.font: UIFont.monospacedSystemFont(ofSize: size * 0.9, weight: .regular), .foregroundColor: UIColor.secondaryLabel])
            let measured = source.size()
            let image = UIGraphicsImageRenderer(size: measured).image { _ in source.draw(at: .zero) }
            let descent = UIFont.monospacedSystemFont(ofSize: size * 0.9, weight: .regular).descender
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: descent, width: measured.width, height: measured.height)
        }
        return attachment
    }

    // MARK: Reading back

    /// The lines an attributed string holds, as the editor left it.
    static func lines(_ text: NSAttributedString) -> [ProseLine] {
        let string = text.string as NSString
        var lines: [ProseLine] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byParagraphs, .substringNotRequired]) { _, range, enclosing, _ in
            let style = lineStyle(text, at: enclosing.location)
            var runs: [InlineRun] = []
            var citeSource: String?
            var citeLabel = ""
            func endCite() {
                if let source = citeSource {
                    let anchor = citeAnchor(source)
                    runs.append(.sectionLink(src: source, label: citeLabel, anchor: anchor))
                }
                citeSource = nil
                citeLabel = ""
            }
            text.enumerateAttributes(in: range) { attributes, run, _ in
                if attributes[.emaMarker] != nil {
                    return
                }
                let piece = string.substring(with: run)
                if let source = attributes[.emaCite] as? String {
                    if citeSource != source {
                        endCite()
                        citeSource = source
                    }
                    citeLabel += piece
                    return
                }
                endCite()
                let marks = InlineMarks(rawValue: attributes[.emaMarks] as? Int ?? 0)
                if let tex = attributes[.emaMath] as? String, attributes[.attachment] != nil {
                    // One attachment character per formula.
                    for _ in 0..<(piece as NSString).length {
                        runs.append(.math(tex, marks))
                    }
                    return
                }
                let parts = piece.components(separatedBy: ProseLines.lineBreak)
                for (index, part) in parts.enumerated() {
                    if index > 0 { runs.append(.hardBreak) }
                    // A stray attachment character without its formula is nothing.
                    let clean = part.replacingOccurrences(of: ProseLines.attachment, with: "")
                    if !clean.isEmpty { runs.append(.text(clean, marks)) }
                }
            }
            endCite()
            lines.append(ProseLine(style: style, runs: runs))
        }
        if string.length == 0 || string.hasSuffix("\n") {
            // The empty last line a trailing newline leaves.
            let style = string.length == 0 ? LineStyle(kind: .paragraph) : lineStyle(text, at: string.length - 1)
            lines.append(ProseLine(style: style, runs: []))
        }
        return lines
    }

    nonisolated private static func citeAnchor(_ source: String) -> String {
        for segment in Inline.parseInline(source, InlineOptions(cites: true)) {
            if case .cite(_, _, let anchor, _) = segment { return anchor }
        }
        return ""
    }

    /// The section link a tapped URL names: its label and anchor.
    static func cite(_ url: URL) -> (label: String, anchor: String)? {
        guard url.scheme == citeScheme else { return nil }
        let encoded = String(url.absoluteString.dropFirst(citeScheme.count + 1))
        guard let source = encoded.removingPercentEncoding else { return nil }
        for segment in Inline.parseInline(source, InlineOptions(cites: true)) {
            if case .cite(_, let label, let anchor, _) = segment { return (label, anchor) }
        }
        return nil
    }

    /// The selected part of a text as markdown: a formula as `$tex$`, a style as its markers,
    /// items with their markers.
    static func markdown(_ text: NSAttributedString) -> String {
        ProseLines.nodes(lines(text)).map(Canonical.serialize).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
