import AppKit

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
    /// A paragraph a quote holds that is not prose (a formula, code, a table): drawn behind
    /// the quote's bar.
    static let emaQuoted = NSAttributedString.Key("EmaPaper.quoted")
    /// A contents row's tab, which the leader is drawn over.
    static let emaLeader = NSAttributedString.Key("EmaPaper.leader")
    /// A thematic break's empty line, which the short hairline is drawn on.
    static let emaRule = NSAttributedString.Key("EmaPaper.rule")
    /// A notes `##` heading drawn under a hairline.
    static let emaSectionRule = NSAttributedString.Key("EmaPaper.sectionRule")
}

/// Lines of prose as an attributed string and back, the iOS renderer's rules at the web's
/// type (docs/ios-editor.md § Reading, § Editing; `ReaderType`). The reading text and the
/// editor draw the same string, `ProseLines.string`, so a click lands where it was read and a
/// find hit's range is an offset into it.
@MainActor
enum ProseRenderer {
    static let citeScheme = "emapaper-cite"
    /// The room inline code keeps on either side for its chip.
    static let codeRoom: CGFloat = 4

    /// `roomForCode` false keeps no room beside inline code, for text drawn as a whole
    /// string (a table cell), where no chip is drawn under it.
    static func attributed(_ lines: [ProseLine], type: ReaderType, dark: Bool, roomForCode: Bool = true) -> NSMutableAttributedString {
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
        restyle(out, type: type, dark: dark, roomForCode: roomForCode)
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

    /// The space under a line: a list's items closer than blocks, the blocks a quote holds
    /// at the quote's gap, the last line of the range the gap between blocks.
    private static func spacing(after line: LineStyle, next: LineStyle?, type: ReaderType) -> CGFloat {
        guard let next else { return type.gap }
        if line.isItem, next.isItem, line.quoted == next.quoted { return type.itemGap }
        if line.quoted, next.quoted { return type.quoteGap }
        return type.gap
    }

    /// Fonts, paragraph styles and formula pictures from the text's own attributes: run
    /// after every edit, so a typed character takes its line's and its marks' look. Only
    /// `range` (whole lines) is touched; its last line takes the gap between blocks.
    /// `roomForCode` as in `attributed`.
    static func restyle(_ text: NSMutableAttributedString, type: ReaderType, dark: Bool, range: NSRange? = nil, roomForCode: Bool = true) {
        let string = text.string as NSString
        let whole = range ?? NSRange(location: 0, length: string.length)
        var paragraphs: [(range: NSRange, enclosing: NSRange, style: LineStyle)] = []
        string.enumerateSubstrings(in: whole, options: [.byParagraphs, .substringNotRequired]) { _, range, enclosing, _ in
            paragraphs.append((range, enclosing, lineStyle(text, at: enclosing.location)))
        }
        // The empty last line a trailing line break leaves.
        if whole.length > 0, string.character(at: NSMaxRange(whole) - 1) == 10 {
            let end = NSMaxRange(whole)
            paragraphs.append((NSRange(location: end, length: 0), NSRange(location: end, length: 0), lineStyle(text, at: end - 1)))
        }
        text.beginEditing()
        for (index, paragraph) in paragraphs.enumerated() {
            let line = paragraph.style
            let next = index + 1 < paragraphs.count ? paragraphs[index + 1].style : nil
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = spacing(after: line, next: next, type: type)
            var size = type.body
            var lineHeight = type.lineHeight
            if case .heading(let level) = line.kind {
                size = type.headingSize(level)
                lineHeight = type.headingLineHeight(level)
            }
            style.minimumLineHeight = (size * lineHeight).rounded()
            let indent: CGFloat = line.quoted ? type.quoteIndent : 0
            // The kern on a number's period, which narrows the gap after it.
            var numberKern: CGFloat = 0
            if line.isItem {
                // The marker hangs in the list's indent, its item's text at the indent as the
                // web's is. A number too wide for it narrows its gap, by up to half the en
                // space (a quarter of the type), so "1." to "9." still end there; a wider
                // one pushes its item's text in, its wrapped lines with it.
                var markerWidth = (line.marker as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: type.body, weight: .regular)]).width
                if case .numbered = line.kind, markerWidth > type.listIndent {
                    numberKern = max(type.listIndent - markerWidth, -type.body / 4)
                    markerWidth += numberKern
                }
                style.firstLineHeadIndent = max(indent, indent + type.listIndent - markerWidth)
                style.headIndent = style.firstLineHeadIndent + markerWidth
            } else {
                style.firstLineHeadIndent = indent
                style.headIndent = indent
            }
            // Inline code opening the line keeps its room before it in the indent: no
            // character before it can take the kern.
            if roomForCode, paragraph.range.length > 0, InlineMarks(rawValue: text.attribute(.emaMarks, at: paragraph.range.location, effectiveRange: nil) as? Int ?? 0).contains(.code) {
                style.firstLineHeadIndent += codeRoom
            }
            style.lineBreakStrategy = .standard
            let enclosing = paragraph.enclosing
            guard enclosing.length > 0 else { continue }
            text.addAttribute(.paragraphStyle, value: style, range: enclosing)
            text.addAttribute(.emaLine, value: line.encoded, range: enclosing)
            if case .heading(let level) = line.kind, type.hasSectionRule(level) {
                // The hairline's `padding-top: var(--space-4)` over the heading.
                style.paragraphSpacingBefore = 16
                text.addAttribute(.paragraphStyle, value: style, range: enclosing)
                text.addAttribute(.emaSectionRule, value: true, range: enclosing)
            } else {
                text.removeAttribute(.emaSectionRule, range: enclosing)
            }
            // The line's end takes its face, so an empty line is as tall as its kind.
            text.addAttribute(.font, value: font([], line: line, type: type), range: enclosing)
            text.addAttribute(.foregroundColor, value: color(line, type: type), range: enclosing)
            let range = paragraph.range
            guard range.length > 0 else { continue }
            text.enumerateAttributes(in: range) { attributes, run, _ in
                let marks = InlineMarks(rawValue: attributes[.emaMarks] as? Int ?? 0)
                let font = Self.font(marks, line: line, type: type)
                let isCite = attributes[.emaCite] != nil
                var updates: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: isCite ? NSColor.controlAccentColor : color(line, type: type)]
                if case .heading(let level) = line.kind, type.headingKern(level) != 0 {
                    updates[.kern] = type.headingKern(level)
                } else {
                    text.removeAttribute(.kern, range: run)
                }
                if marks.contains(.superscript) {
                    updates[.baselineOffset] = size * 0.35
                } else if marks.contains(.subscript) {
                    updates[.baselineOffset] = -size * 0.2
                } else {
                    text.removeAttribute(.baselineOffset, range: run)
                }
                // Inline code's chip is drawn under the text (`EditorController`), a section
                // link is the accent alone: neither is a run's square fill.
                text.removeAttribute(.backgroundColor, range: run)
                text.addAttributes(updates, range: run)
                if marks.contains(.italic), !marks.contains(.code), attributes[.emaMath] == nil {
                    slantUncovered(text, run: run, italic: font)
                }
                if attributes[.emaMarker] != nil {
                    text.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: run)
                    text.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: type.body, weight: .regular), range: run)
                }
                if let tex = attributes[.emaMath] as? String {
                    text.addAttribute(.attachment, value: mathAttachment(tex, size: font.pointSize * 1.06, dark: dark), range: run)
                }
            }
            var marker = NSRange()
            if numberKern != 0, text.attribute(.emaMarker, at: range.location, longestEffectiveRange: &marker, in: range) != nil, marker.length >= 2 {
                text.addAttribute(.kern, value: numberKern, range: NSRange(location: NSMaxRange(marker) - 2, length: 1))
            }
            // Inline code's room on either side, which its chip fills: the web's
            // `padding: 0 var(--space-1)`.
            guard roomForCode else { continue }
            var code: [NSRange] = []
            text.enumerateAttribute(.emaMarks, in: range) { value, run, _ in
                if InlineMarks(rawValue: value as? Int ?? 0).contains(.code) { code.append(run) }
            }
            for run in code {
                text.addAttribute(.kern, value: codeRoom, range: NSRange(location: NSMaxRange(run) - 1, length: 1))
                if run.location > range.location {
                    text.addAttribute(.kern, value: codeRoom, range: NSRange(location: run.location - 1, length: 1))
                }
            }
        }
        text.endEditing()
    }

    /// Emphasis in a script the system italic does not cover (CJK falls back to PingFang,
    /// which has no italic face) takes its own face slanted, as a browser synthesises an
    /// oblique, at about the system italic's 12°.
    private static func slantUncovered(_ text: NSMutableAttributedString, run: NSRange, italic: NSFont) {
        let covered = italic.coveredCharacterSet
        var uncovered: [NSRange] = []
        (text.string as NSString).enumerateSubstrings(in: run, options: .byComposedCharacterSequences) { character, range, _, _ in
            guard let scalar = character?.unicodeScalars.first, !covered.contains(scalar), !CharacterSet.whitespacesAndNewlines.contains(scalar) else { return }
            if let last = uncovered.last, NSMaxRange(last) == range.location {
                uncovered[uncovered.count - 1].length += range.length
            } else {
                uncovered.append(range)
            }
        }
        var slant = CGAffineTransform(a: 1, b: 0, c: 0.21, d: 1, tx: 0, ty: 0)
        for range in uncovered {
            let piece = (text.string as NSString).substring(with: range)
            let face = CTFontCreateForString(italic, piece as CFString, CFRange(location: 0, length: range.length))
            text.addAttribute(.font, value: CTFontCreateCopyWithAttributes(face, italic.pointSize, &slant, nil) as NSFont, range: range)
        }
    }

    private static func color(_ line: LineStyle, type: ReaderType) -> NSColor {
        if case .heading(let level) = line.kind { return type.headingColor(level) }
        return .labelColor
    }

    static func font(_ marks: InlineMarks, line: LineStyle, type: ReaderType) -> NSFont {
        var size = type.body
        var weight: NSFont.Weight = .regular
        if case .heading(let level) = line.kind {
            size = type.headingSize(level)
            weight = type.headingWeight(level)
        }
        if marks.contains(.superscript) || marks.contains(.subscript) {
            size *= 0.75
        }
        if marks.contains(.code) {
            return NSFont.monospacedSystemFont(ofSize: size * 0.9, weight: marks.contains(.bold) ? .bold : weight)
        }
        var font = NSFont.systemFont(ofSize: size, weight: marks.contains(.bold) ? .bold : weight)
        if marks.contains(.italic) {
            let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic))
            font = NSFont(descriptor: descriptor, size: size) ?? font
        }
        return font
    }

    /// A formula on the text's baseline; one SwiftMath refuses shows its TeX in the text face.
    static func mathAttachment(_ tex: String, size: CGFloat, dark: Bool) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        if let rendered = MathRenderer.render(tex, size: size, dark: dark, display: false) {
            attachment.image = rendered.image
            attachment.bounds = CGRect(x: 0, y: -rendered.baseline, width: rendered.image.size.width, height: rendered.image.size.height)
        } else {
            let face = NSFont.monospacedSystemFont(ofSize: size * 0.85, weight: .regular)
            let source = NSAttributedString(string: "$\(tex)$", attributes: [.font: face, .foregroundColor: MathRenderer.ink(dark: dark, secondary: true)])
            let measured = source.size()
            let image = NSImage(size: measured, flipped: false) { _ in
                source.draw(at: .zero)
                return true
            }
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: face.descender, width: measured.width, height: measured.height)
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
                    runs.append(.sectionLink(src: source, label: citeLabel, anchor: citeAnchor(source)))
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

    /// The section link a clicked URL names: its label and anchor.
    static func cite(_ url: URL) -> (label: String, anchor: String)? {
        guard url.scheme == citeScheme else { return nil }
        let encoded = String(url.absoluteString.dropFirst(citeScheme.count + 1))
        guard let source = encoded.removingPercentEncoding else { return nil }
        for segment in Inline.parseInline(source, InlineOptions(cites: true)) {
            if case .cite(_, let label, let anchor, _) = segment { return (label, anchor) }
        }
        return nil
    }

    /// A part of a block's prose as markdown: a formula as `$tex$`, a style as its markers,
    /// items with their markers.
    static func markdown(_ text: NSAttributedString) -> String {
        ProseLines.nodes(lines(text)).map(Canonical.serialize).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
