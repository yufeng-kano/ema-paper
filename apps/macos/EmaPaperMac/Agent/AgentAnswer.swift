@preconcurrency import SwiftMath
import AppKit
import SwiftUI

/// An answer's markdown, drawn natively (docs/web.md § The agent panel, *The thread*,
/// *Links*; docs/ios-agent.md § The thread, *Answers*). The iOS app draws an answer with
/// its bundled reader page; the Mac app has no page, so the blocks come from the document's
/// own parser (`Markdown.parseBlocks`), their runs from `Inline.parseInline` and the
/// formulas from SwiftMath, and the links the parser leaves out are read here.
///
/// - `[text](https://…)` and a bare `http(s)://` address open in the browser;
///   `[name](/files?folder=…)` and `[name](/files?document=…)` move the window there,
///   through the panel's `openURL`.
/// - A section or block link (`#anchor`, `doc.md#anchor`) is, in a document conversation,
///   the title as the link, which scrolls the document beside to it, with the scope glyph
///   before it, both in the accent, the glyph held to the title's first word, and a short
///   title never broken across lines; in a library one, its plain text.
/// - A figure or picture shows its caption: the column has no picture of it.
/// - Every link is in the accent (docs/mac.md § Design): SwiftUI draws a link run in the
///   system's link colour unless the tint is set.
struct AgentAnswerView: View {
    let markdown: String
    /// A library conversation: there is no document for a section link.
    let library: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let inline = AgentInline(library: library, dark: colorScheme == .dark)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Markdown.parseBlocks(markdown).enumerated()), id: \.offset) { _, block in
                AgentBlockView(block: block, inline: inline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .tint(.accentColor)
    }
}

/// One block of an answer at the panel's size: 13 pt prose with room between its lines,
/// headings a step up (docs/mac.md § Design, *Reading and conversation columns*).
private struct AgentBlockView: View {
    let block: ResultBlock
    let inline: AgentInline

    var body: some View {
        switch block.kind {
        case .heading(let text, let level):
            inline.text(text, size: level <= 1 ? 16 : level == 2 ? 14.5 : 13)
                .fontWeight(.semibold)
                .lineSpacing(2)
                .padding(.top, 6)
        case .paragraph(let text):
            inline.text(text, size: 13)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        case .list(let ordered, let items, let start):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: ordered ? "\((start ?? 1) + index)." : "•")
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 12, alignment: .trailing)
                        inline.text(item, size: 13)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .math(let text):
            AgentDisplayMath(tex: text, dark: inline.dark)
        case .code(let text, _):
            ScrollView(.horizontal) {
                Text(verbatim: text)
                    .font(.system(size: 11.5).monospaced())
                    .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 8))
        case .table(let header, let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                            inline.text(cell, size: 12).fontWeight(.semibold)
                        }
                    }
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                inline.text(cell, size: 12)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        case .figure(_, _, _, let caption):
            if let caption {
                inline.text(caption, size: 12).foregroundStyle(.secondary)
            }
        case .image(let alt, _, let caption):
            inline.text(caption ?? alt, size: 12).foregroundStyle(.secondary)
        case .toc(let entries):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    inline.text(entry.title, size: 13)
                }
            }
        case .quote(let blocks):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1).fill(.separator).frame(width: 3)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, inner in
                        // A quote holds blocks of its own, one level deep.
                        AnyView(AgentBlockView(block: inner, inline: inline))
                    }
                }
                .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .comment:
            EmptyView()
        case .rule:
            Divider()
        }
    }
}

/// A display formula, centred, scrolling sideways when wider than the column; its source in
/// mono when it does not typeset.
private struct AgentDisplayMath: View {
    let tex: String
    let dark: Bool

    var body: some View {
        if let rendered = AgentMath.render(tex, size: 15, dark: dark, display: true) {
            ViewThatFits(in: .horizontal) {
                Image(nsImage: rendered.image)
                    .frame(maxWidth: .infinity)
                ScrollView(.horizontal) {
                    Image(nsImage: rendered.image)
                }
            }
            .accessibilityLabel(Text(verbatim: tex))
        } else {
            Text(verbatim: tex)
                .font(.system(size: 12).monospaced())
                .foregroundStyle(.secondary)
        }
    }
}

/// One line of an answer's prose as a `Text`: emphasis, code, formulas, section links and
/// the links the agent writes.
@MainActor
struct AgentInline {
    let library: Bool
    let dark: Bool
    /// A section link's address, `ema-section:<anchor>`, which the column's `openURL` takes.
    static let sectionScheme = "ema-section"

    static func sectionURL(_ anchor: String) -> URL? {
        var address = URLComponents()
        address.scheme = sectionScheme
        address.path = anchor
        return address.url
    }

    static func anchor(ofSection url: URL) -> String {
        url.path(percentEncoded: false)
    }

    /// A run of a line: its text, or a link with its label.
    enum Run: Equatable {
        case plain(String)
        case link(label: String, url: URL)
    }

    /// `[label](target)` to the web or to the Files page, `<https://…>`, and a bare address
    /// that ends before trailing punctuation.
    private static let linkPattern = try! Regex(
        #"\[((?:\\.|[^\[\]\\\n])+)\]\(((?:https?://|/files\?)[^\s()]*(?:\([^\s()]*\)[^\s()]*)*)\)"#
            + #"|<(https?://[^\s<>]+)>"#
            + #"|(https?://[^\s<>()\[\]]*[^\s<>()\[\].,;:!?'"，。、；：！？」』】）])"#
    )

    /// The line cut into plain runs and links. A target that is no URL stays text.
    static func runs(_ source: String) -> [Run] {
        var runs: [Run] = []
        var cursor = source.startIndex
        for match in source.matches(of: linkPattern) {
            let output = match.output
            let label: String
            let target: String
            if let markdownTarget = output[2].substring {
                label = String(output[1].substring ?? "")
                target = String(markdownTarget)
            } else if let angled = output[3].substring {
                label = String(angled)
                target = String(angled)
            } else if let bare = output[4].substring {
                label = String(bare)
                target = String(bare)
            } else {
                continue
            }
            guard let url = URL(string: target) else { continue }
            if cursor < match.range.lowerBound {
                runs.append(.plain(String(source[cursor..<match.range.lowerBound])))
            }
            runs.append(.link(label: label, url: url))
            cursor = match.range.upperBound
        }
        if cursor < source.endIndex {
            runs.append(.plain(String(source[cursor...])))
        }
        return runs
    }

    func text(_ source: String, size: CGFloat) -> Text {
        Self.joined(Self.runs(source).map { run in
            switch run {
            case .plain(let text):
                segments(Inline.parseInline(text, InlineOptions(cites: true)), size: size, link: nil)
            case .link(let label, let url):
                segments(Inline.parseInline(label), size: size, link: url)
            }
        })
    }

    /// Texts drawn one after another, each keeping its own style. `Text + Text` is
    /// deprecated for interpolation; the interpolation is built here at run time, so it is
    /// no catalog key and nothing is extracted for translation.
    private static func joined(_ texts: [Text]) -> Text {
        var parts = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: texts.count)
        for text in texts {
            parts.appendInterpolation(text)
        }
        return Text(LocalizedStringKey(stringInterpolation: parts))
    }

    private func segments(_ segments: [InlineSegment], size: CGFloat, link: URL?) -> Text {
        Self.joined(segments.map { piece($0, size: size, link: link) })
    }

    private func piece(_ segment: InlineSegment, size: CGFloat, link: URL?) -> Text {
        switch segment {
        case .text(let value):
            var run = AttributedString(value)
            run.font = .system(size: size)
            run.link = link
            return Text(run)
        case .strong(let inner, _):
            return segments(inner, size: size, link: link).bold()
        case .em(let inner, _):
            return segments(inner, size: size, link: link).italic()
        case .sup(let inner, _):
            return segments(inner, size: size * 0.75, link: link).baselineOffset(size * 0.35)
        case .sub(let inner, _):
            return segments(inner, size: size * 0.75, link: link).baselineOffset(-size * 0.2)
        case .code(let value, _):
            var run = AttributedString(value)
            run.font = .system(size: size * 0.9).monospaced()
            run.backgroundColor = Color.secondary.opacity(0.14)
            run.link = link
            return Text(run)
        case .br:
            return Text(verbatim: "\n")
        case .math(let tex):
            guard let rendered = AgentMath.render(tex, size: size * 1.08, dark: dark, display: false) else {
                var run = AttributedString(tex)
                run.font = .system(size: size * 0.9).monospaced()
                return Text(run)
            }
            return Text(Image(nsImage: rendered.image)).baselineOffset(-rendered.baseline)
        case .cite(let inner, _, let anchor, _):
            // A library conversation has no document to scroll: the label reads as its text.
            guard !library else {
                return segments(inner, size: size, link: link)
            }
            // The title is the link, styled as a folder link is; the glyph before it is in the
            // accent but carries no link. The glyph is held to the title's first word by a
            // no-break space between word joiners (U+2060), so it never ends a line alone. A title of up to 16 characters, which a line of the narrowest column
            // holds, is held together too, by a joiner between every character and no-break
            // spaces; a copy of it carries them, and a search for the copy finds no match. A
            // longer title wraps at its own breaks and copies as it reads.
            let plain = Inline.plainText(inner)
            let title = plain.count <= 16 ? plain.map { $0 == " " ? "\u{00A0}" : String($0) }.joined(separator: "\u{2060}") : plain
            var run = AttributedString("\u{2060}\u{00A0}\u{2060}" + title)
            run.font = .system(size: size)
            // The column's `openURL` scrolls the document beside to the section.
            run.link = Self.sectionURL(anchor)
            return Self.joined([Text(Image(systemName: "scope")).font(.system(size: size * 0.85)).foregroundStyle(.tint), Text(run)])
        }
    }
}

/// Formulas typeset by SwiftMath as pictures, with where the baseline sits, cached by TeX,
/// size, appearance and mode. One that does not typeset answers nil and shows its source.
@MainActor
enum AgentMath {
    struct Rendered {
        let image: NSImage
        /// From the picture's bottom edge up to the formula's baseline.
        let baseline: CGFloat
    }

    private final class Box {
        let rendered: Rendered?
        init(_ rendered: Rendered?) { self.rendered = rendered }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 1000
        return cache
    }()

    static func render(_ tex: String, size: CGFloat, dark: Bool, display: Bool) -> Rendered? {
        _ = MathRenderer.conventions
        let key = "\(display ? "D" : "T")|\(size)|\(dark)|\(tex)" as NSString
        if let box = cache.object(forKey: key) {
            return box.rendered
        }
        // The label colour of the appearance the formula is drawn in.
        var color = NSColor.labelColor
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            color = NSColor.labelColor.usingColorSpace(.sRGB) ?? .labelColor
        }
        let body = tex.trimmingCharacters(in: .whitespacesAndNewlines)
        var rendered: Rendered?
        if !body.isEmpty {
            var math = MathImage(latex: body, fontSize: size, textColor: color, labelMode: display ? .display : .text, textAlignment: .left)
            let (error, image, layout) = math.asImage()
            if error == nil, let image, let layout {
                // SwiftMath centres the formula vertically in its picture, at least half the size tall.
                let height = max(layout.ascent + layout.descent, size / 2)
                rendered = Rendered(image: image, baseline: (image.size.height - height) / 2 + layout.descent)
            }
        }
        cache.setObject(Box(rendered), forKey: key)
        return rendered
    }
}
