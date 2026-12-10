import SwiftUI
import UIKit

/// What the selection's edit menu offers beside the system's (docs/ios-editor.md § Editing,
/// *The selection's menu*): each gets the selection as markdown.
struct SelectionActions {
    var ask: (@MainActor (String) -> Void)?
    var quote: (@MainActor (String) -> Void)?
    var skills: [EditorSkill] = []
    var runSkill: (@MainActor (String, String) -> Void)?
}

/// A block's prose in a TextKit 2 text view: read-only and selectable in the reading view,
/// editable in place as the line editor (docs/ios-editor.md § Reading, § Editing). Both draw
/// the same attributed string, so a click lands where it was read.
struct ProseTextView: UIViewRepresentable {
    let text: NSAttributedString
    var style: ProseStyle
    var isEditable = false
    /// Where the caret goes when the editor opens.
    var caret: Int?
    /// A new value sets the editor's text anew from `text` (the slash menu's conversions).
    var version = 0
    /// Find hits to wash, the current one stronger.
    var highlights: [(range: NSRange, current: Bool)] = []
    var actions = SelectionActions()
    /// A click or a tap on the read-only text, at a character offset.
    var onTap: (Int) -> Void = { _ in }
    /// A section link tapped.
    var onCite: (_ label: String, _ anchor: String) -> Void = { _, _ in }
    /// The editor's text changed.
    var onChange: (NSAttributedString) -> Void = { _ in }
    /// Escape or ⌘↩ in the editor.
    var onEnd: () -> Void = {}
    /// The model whose `editorFlush` the editor fills while it is open.
    var model: EditorModel?
    /// The slash menu's filter while the line is `/…`, nil when it closes.
    var onSlash: (String?) -> Void = { _ in }
    /// Return while the slash menu is open: true when the menu took it.
    var onSlashReturn: () -> Bool = { false }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> EditorTextView {
        let view = EditorTextView(usingTextLayoutManager: true)
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.delegate = context.coordinator
        view.coordinator = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        context.coordinator.tap = tap
        apply(view, context: context, first: true)
        return view
    }

    func updateUIView(_ view: EditorTextView, context: Context) {
        context.coordinator.parent = self
        apply(view, context: context, first: false)
    }

    private func apply(_ view: EditorTextView, context: Context, first: Bool) {
        let wasEditable = view.isEditable
        view.isEditable = isEditable
        view.isSelectable = true
        context.coordinator.tap?.isEnabled = !isEditable
        if isEditable {
            // The editor's text is its own once open: only the first draw sets it.
            if first || !wasEditable || context.coordinator.version != version {
                context.coordinator.version = version
                view.attributedText = text
                model?.editorFlush = { [weak coordinator = context.coordinator, weak view] in
                    if let coordinator, let view { coordinator.flush(view) }
                }
                context.coordinator.lastText = text
                let at = min(caret ?? text.length, text.length)
                view.selectedRange = NSRange(location: at, length: 0)
                Task { @MainActor in view.becomeFirstResponder() }
            }
            return
        }
        let shown = highlighted()
        if first || wasEditable || !(context.coordinator.lastText?.isEqual(to: shown) ?? false) {
            view.attributedText = shown
            context.coordinator.lastText = shown
        }
    }

    private func highlighted() -> NSAttributedString {
        guard !highlights.isEmpty else { return text }
        let washed = NSMutableAttributedString(attributedString: text)
        for hit in highlights where NSMaxRange(hit.range) <= washed.length {
            washed.addAttribute(.backgroundColor, value: UIColor.systemYellow.withAlphaComponent(hit.current ? 0.6 : 0.25), range: hit.range)
        }
        return washed
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: EditorTextView, context: Context) -> CGSize? {
        if let width = proposal.width, width.isFinite, width > 0 {
            let size = uiView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
            return CGSize(width: width, height: ceil(size.height))
        }
        // A table's cell: its natural width, at most a column's.
        let natural = uiView.sizeThatFits(CGSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
        return CGSize(width: min(360, ceil(natural.width)), height: ceil(natural.height))
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: ProseTextView
        var lastText: NSAttributedString?
        var version = 0
        weak var tap: UITapGestureRecognizer?
        /// The change not yet handed on: liveEdit is debounced, and flushed on Escape.
        private var pending: Task<Void, Never>?

        init(_ parent: ProseTextView) {
            self.parent = parent
        }

        // Reading

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view as? UITextView, !view.isEditable else { return }
            let point = recognizer.location(in: view)
            guard let position = view.closestPosition(to: point) else { return }
            let offset = view.offset(from: view.beginningOfDocument, to: position)
            // A section link takes its own tap.
            if offset < view.attributedText.length, view.attributedText.attribute(.emaCite, at: offset, effectiveRange: nil) != nil {
                return
            }
            // A tap that ended a selection leaves it.
            if view.selectedRange.length > 0 {
                return
            }
            parent.onTap(offset)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            if case .link(let url) = textItem.content, let cite = ProseRenderer.cite(url) {
                return UIAction { [weak self] _ in self?.parent.onCite(cite.label, cite.anchor) }
            }
            // Nothing else in a document's text is a link to follow.
            return nil
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard range.length > 0 else { return UIMenu(children: suggestedActions) }
            let selected = textView.attributedText.attributedSubstring(from: range)
            let markdown = ProseRenderer.markdown(selected)
            var extra: [UIMenuElement] = []
            if let ask = parent.actions.ask {
                extra.append(UIAction(title: String(localized: "editor.menu.ask"), image: UIImage(systemName: "sparkles")) { _ in ask(markdown) })
            }
            if let quote = parent.actions.quote {
                extra.append(UIAction(title: String(localized: "editor.menu.quote"), image: UIImage(systemName: "text.quote")) { _ in quote(markdown) })
            }
            extra.append(UIAction(title: String(localized: "editor.menu.copy_markdown"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = markdown
            })
            if let run = parent.actions.runSkill, !parent.actions.skills.isEmpty {
                let skills = parent.actions.skills.map { skill in
                    UIAction(title: skill.name) { _ in run(skill.name, markdown) }
                }
                extra.append(UIMenu(title: String(localized: "editor.menu.skills"), image: UIImage(systemName: "wand.and.stars"), children: skills))
            }
            return UIMenu(children: suggestedActions + [UIMenu(options: .displayInline, children: extra)])
        }

        // Editing

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard textView.isEditable else { return }
            // The caret never sits inside a marker.
            let range = textView.selectedRange
            if range.length == 0, range.location < textView.attributedText.length,
               textView.attributedText.attribute(.emaMarker, at: range.location, effectiveRange: nil) != nil {
                var marker = NSRange()
                _ = textView.attributedText.attribute(.emaMarker, at: range.location, effectiveRange: &marker)
                textView.selectedRange = NSRange(location: NSMaxRange(marker), length: 0)
            }
            cleanTypingAttributes(textView)
        }

        /// Typing next to a formula, a link or a marker is plain text of the line.
        private func cleanTypingAttributes(_ textView: UITextView) {
            var typing = textView.typingAttributes
            for key in [NSAttributedString.Key.emaMath, .attachment, .emaCite, .link, .emaMarker] {
                typing[key] = nil
            }
            textView.typingAttributes = typing
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
            guard let view = textView as? EditorTextView else { return true }
            cleanTypingAttributes(textView)
            let text = textView.attributedText ?? NSAttributedString()
            let string = text.string as NSString
            let lineRange = string.paragraphRange(for: NSRange(location: min(range.location, string.length), length: 0))
            let style = ProseRenderer.lineStyle(text, at: min(lineRange.location, max(0, text.length - 1)))
            let markerCount = self.markerLength(text, lineRange)
            let lineText = string.substring(with: lineRange).trimmingCharacters(in: .newlines)
            let bodyText = (lineText as NSString).substring(from: min(markerCount, (lineText as NSString).length))

            if replacement == "\n", range.length == 0 {
                if parent.onSlashReturn() {
                    return false
                }
                if style.isItem, bodyText.isEmpty {
                    // Return on an empty item ends the list.
                    view.setLine(lineRange, style: LineStyle(kind: .paragraph, quoted: style.quoted))
                    changed(view)
                    return false
                }
                if style.isItem {
                    var next = style
                    if case .numbered(let number) = style.kind { next.kind = .numbered(number + 1) }
                    view.insertLine(at: range.location, style: next)
                    changed(view)
                    return false
                }
                if case .heading = style.kind {
                    view.insertLine(at: range.location, style: LineStyle(kind: .paragraph, quoted: style.quoted))
                    changed(view)
                    return false
                }
                view.insertLine(at: range.location, style: style)
                changed(view)
                return false
            }
            if replacement.isEmpty, range.length == 1, textView.selectedRange.length == 0 {
                // Backspace at a line's start: an item or a heading becomes a paragraph, a
                // quote line is lifted out of the quote.
                let caret = textView.selectedRange.location
                let caretLine = string.paragraphRange(for: NSRange(location: min(caret, string.length), length: 0))
                let caretStyle = ProseRenderer.lineStyle(text, at: min(caretLine.location, max(0, text.length - 1)))
                if NSMaxRange(range) == caret, caret == caretLine.location + self.markerLength(text, caretLine) {
                    var lifted = caretStyle
                    switch caretStyle.kind {
                    case .bullet, .numbered, .heading:
                        lifted.kind = .paragraph
                    case .paragraph:
                        lifted.quoted = false
                    }
                    if lifted != caretStyle {
                        view.setLine(caretLine, style: lifted)
                        changed(view)
                        return false
                    }
                }
            }
            return true
        }

        private func markerLength(_ text: NSAttributedString, _ lineRange: NSRange) -> Int {
            guard lineRange.length > 0, lineRange.location < text.length else { return 0 }
            var marker = NSRange()
            guard text.attribute(.emaMarker, at: lineRange.location, effectiveRange: &marker) != nil else { return 0 }
            return NSMaxRange(marker) - lineRange.location
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let view = textView as? EditorTextView else { return }
            view.applyShortcuts()
            changed(view)
        }

        /// Restyles, reports the slash menu, and hands the text on after a short pause.
        func changed(_ view: EditorTextView) {
            view.restyle(parent.style)
            reportSlash(view)
            view.invalidateIntrinsicContentSize()
            pending?.cancel()
            pending = Task { [weak self, weak view] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self, let view else { return }
                self.flush(view)
            }
        }

        func flush(_ view: UITextView) {
            pending?.cancel()
            pending = nil
            guard let text = view.attributedText else { return }
            lastText = text
            parent.onChange(text)
        }

        private func reportSlash(_ view: UITextView) {
            let text = view.attributedText ?? NSAttributedString()
            let lines = ProseRenderer.lines(text)
            if lines.count == 1, lines[0].style == LineStyle(kind: .paragraph) {
                let words = lines[0].runs.map(ProseLines.text).joined()
                parent.onSlash(BlockRules.slashQuery(words))
            } else {
                parent.onSlash(nil)
            }
        }

        func end(_ view: UITextView) {
            flush(view)
            parent.onEnd()
        }
    }
}

/// The text view the prose is drawn in: the editor's keys and its line operations.
final class EditorTextView: UITextView {
    weak var coordinator: ProseTextView.Coordinator?

    override var keyCommands: [UIKeyCommand]? {
        guard isEditable else { return super.keyCommands }
        let commands = [
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(finish)),
            UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(finish)),
            UIKeyCommand(input: "e", modifierFlags: .command, action: #selector(toggleCode)),
            UIKeyCommand(input: ".", modifierFlags: .command, action: #selector(toggleSuperscript)),
            UIKeyCommand(input: ",", modifierFlags: .command, action: #selector(toggleSubscript)),
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return (super.keyCommands ?? []) + commands
    }

    @objc private func finish() {
        coordinator?.end(self)
    }

    override func toggleBoldface(_ sender: Any?) { toggle(.bold) }
    override func toggleItalics(_ sender: Any?) { toggle(.italic) }
    @objc private func toggleCode() { toggle(.code) }
    @objc private func toggleSuperscript() { toggle(.superscript) }
    @objc private func toggleSubscript() { toggle(.subscript) }

    /// Copy hands back markdown, with the plain text the system makes beside it.
    override func copy(_ sender: Any?) {
        guard selectedRange.length > 0 else { return super.copy(sender) }
        UIPasteboard.general.string = ProseRenderer.markdown(attributedText.attributedSubstring(from: selectedRange))
    }

    private func toggle(_ mark: InlineMarks) {
        guard isEditable else { return }
        let range = selectedRange
        if range.length == 0 {
            var marks = InlineMarks(rawValue: typingAttributes[.emaMarks] as? Int ?? 0)
            marks.formSymmetricDifference(mark)
            typingAttributes[.emaMarks] = marks.rawValue
            return
        }
        let text = NSMutableAttributedString(attributedString: attributedText)
        var all = true
        text.enumerateAttribute(.emaMarks, in: range) { value, _, _ in
            if !InlineMarks(rawValue: value as? Int ?? 0).contains(mark) { all = false }
        }
        text.enumerateAttribute(.emaMarks, in: range) { value, run, _ in
            var marks = InlineMarks(rawValue: value as? Int ?? 0)
            if all { marks.remove(mark) } else { marks.insert(mark) }
            text.addAttribute(.emaMarks, value: marks.rawValue, range: run)
        }
        replaceText(text, selecting: range)
    }

    /// A whole new text, the selection kept.
    func replaceText(_ text: NSAttributedString, selecting range: NSRange) {
        attributedText = text
        selectedRange = NSRange(location: min(range.location, text.length), length: min(range.length, max(0, text.length - range.location)))
        coordinator?.changed(self)
    }

    /// Sets a line's style, its marker made anew.
    func setLine(_ lineRange: NSRange, style: LineStyle) {
        let text = NSMutableAttributedString(attributedString: attributedText)
        var caret = selectedRange.location
        var marker = NSRange()
        if lineRange.location < text.length, text.attribute(.emaMarker, at: lineRange.location, effectiveRange: &marker) != nil {
            let length = NSMaxRange(marker) - lineRange.location
            text.deleteCharacters(in: NSRange(location: lineRange.location, length: length))
            caret -= length
        }
        let newMarker = style.marker
        if !newMarker.isEmpty {
            text.insert(NSAttributedString(string: newMarker, attributes: [.emaMarker: true, .emaLine: style.encoded]), at: lineRange.location)
            caret += (newMarker as NSString).length
        }
        let string = text.string as NSString
        let line = string.paragraphRange(for: NSRange(location: min(lineRange.location, string.length), length: 0))
        if line.length > 0 {
            text.addAttribute(.emaLine, value: style.encoded, range: line)
        }
        replaceText(text, selecting: NSRange(location: max(lineRange.location, caret), length: 0))
    }

    /// Return: a new line of `style` at the caret, the rest of the line moving with it.
    func insertLine(at location: Int, style: LineStyle) {
        let text = NSMutableAttributedString(attributedString: attributedText)
        let current = ProseRenderer.lineStyle(text, at: min(location, max(0, text.length - 1)))
        var attributes: [NSAttributedString.Key: Any] = [.emaLine: current.encoded]
        let marks = typingAttributes[.emaMarks] as? Int ?? 0
        text.insert(NSAttributedString(string: "\n", attributes: attributes), at: location)
        var at = location + 1
        attributes = [.emaLine: style.encoded]
        let marker = style.marker
        if !marker.isEmpty {
            var markerAttributes = attributes
            markerAttributes[.emaMarker] = true
            text.insert(NSAttributedString(string: marker, attributes: markerAttributes), at: at)
            at += (marker as NSString).length
        }
        let string = text.string as NSString
        let line = string.paragraphRange(for: NSRange(location: min(at, string.length), length: 0))
        if line.length > 0 {
            text.addAttribute(.emaLine, value: style.encoded, range: line)
        }
        replaceText(text, selecting: NSRange(location: at, length: 0))
        typingAttributes[.emaLine] = style.encoded
        typingAttributes[.emaMarks] = marks
    }

    func restyle(_ style: ProseStyle) {
        // Attributes alone change, in place: the text view's undo and the text are left as
        // they are. Never while the keyboard composes.
        guard markedTextRange == nil else { return }
        let range = selectedRange
        ProseRenderer.restyle(textStorage, style: style)
        selectedRange = range
    }

    private static let headingPrefix = Pattern(#"^(#{1,6}) $"#)

    /// The markdown typed at a paragraph's start turned into its line, and a formula as its
    /// closing dollar is typed (docs/ios-editor.md § Editing, *The editor*).
    func applyShortcuts() {
        guard markedTextRange == nil else { return }
        let text = attributedText ?? NSAttributedString()
        let string = text.string as NSString
        let caret = selectedRange.location
        guard caret <= string.length else { return }
        let lineRange = string.paragraphRange(for: NSRange(location: caret, length: 0))
        let style = ProseRenderer.lineStyle(text, at: min(lineRange.location, max(0, text.length - 1)))
        let before = string.substring(with: NSRange(location: lineRange.location, length: caret - lineRange.location))
        if style == LineStyle(kind: .paragraph) || style == LineStyle(kind: .paragraph, quoted: true) {
            var next: LineStyle?
            var typed = 0
            if let match = Self.headingPrefix.exec(before) {
                next = LineStyle(kind: .heading(match[1]?.count ?? 2), quoted: style.quoted)
                typed = match.length
            } else if before == "- " || before == "* " {
                next = LineStyle(kind: .bullet, quoted: style.quoted)
                typed = 2
            } else if before == "1. " {
                next = LineStyle(kind: .numbered(1), quoted: style.quoted)
                typed = 3
            } else if before == "> ", !style.quoted {
                next = LineStyle(kind: .paragraph, quoted: true)
                typed = 2
            }
            if let next {
                let edited = NSMutableAttributedString(attributedString: text)
                edited.deleteCharacters(in: NSRange(location: lineRange.location, length: typed))
                textStorage.setAttributedString(edited)
                selectedRange = NSRange(location: lineRange.location, length: 0)
                let line = (edited.string as NSString).paragraphRange(for: NSRange(location: lineRange.location, length: 0))
                setLine(line, style: next)
                return
            }
        }
        // `$x$`: the closing dollar makes the formula.
        if before.hasSuffix("$"), let math = Canonical.inlineMathAtEnd(before) {
            let start = lineRange.location + math.index
            let edited = NSMutableAttributedString(attributedString: text)
            let marks = typingAttributes[.emaMarks] as? Int ?? 0
            let formula = NSAttributedString(string: ProseLines.attachment, attributes: [
                .emaLine: style.encoded, .emaMarks: marks, .emaMath: math.tex, .attachment: NSTextAttachment(),
            ])
            edited.replaceCharacters(in: NSRange(location: start, length: caret - start), with: formula)
            replaceText(edited, selecting: NSRange(location: start + 1, length: 0))
        }
    }
}
