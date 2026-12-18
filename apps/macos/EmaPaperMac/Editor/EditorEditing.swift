import AppKit
import SwiftUI

/// The editing in place's own state: the change not yet handed on, the slash menu, the
/// typing's undo and the box editor's popover.
@MainActor
struct EditorEditingState {
    var pending: Task<Void, Never>?
    /// The slash menu's filter while the line is `/…`.
    var slash: String?
    var slashView: NSView?
    /// The open editor's typing undo, dropped when it closes (docs/ios-editor.md § Editing,
    /// *Undo*: the editor's typing has the text view's own undo).
    var typingUndo = UndoManager()
    /// A selection set by the editor itself, which opens nothing.
    var quiet = false
    var popover: NSPopover?
    /// The popover's delegate, which it does not keep.
    var popoverCloser: PopoverCloser?
    /// The kind an empty editor's first typed character takes (the slash menu's choice).
    var emptyStyle = LineStyle(kind: .paragraph)
    /// Where a dragged block would land, drawn as a line.
    var dropLine: CGFloat?
}

/// Editing in place (docs/ios-editor.md § Editing): a caret settling in a block of prose opens
/// it, the text typed there is the line editor's, read back as markdown and handed to
/// `EditorModel.liveEdit`; the rest of the text cannot be typed into. A formula, code, a
/// table, a figure's caption and a source block open their own editors in a popover.
extension EditorController {
    var editorIndex: Int? {
        segments.firstIndex { if case .editor = $0.role { true } else { false } }
    }

    /// The open line editor's range, without its `\n`.
    var editorRange: NSRange? {
        editorIndex.map { range(ofSegment: $0) }
    }

    var editing: EditorModel.Editing? {
        model.editing?.ref.file == file ? model.editing : nil
    }

    /// Whether a block is prose, which the line editor opens.
    func isProse(_ block: ResultBlock) -> Bool {
        ProseLines.lines(block, EditorModel.options(file)) != nil
    }

    // MARK: Opening and closing

    func selectionSettled() {
        cleanTypingAttributes()
        guard !applying, !editor.quiet, inputs.isEditable else { return }
        let range = textView.selectedRange()
        guard range.length == 0, let index = segmentIndex(at: range.location) else { return }
        guard case .block = segments[index].role, let block = segments[index].block, isProse(block) else { return }
        guard range.location < starts[index] + segments[index].length else { return }
        Task { await openAtCaret() }
    }

    /// Opens the block under the caret, writing the open editor back first; the caret's
    /// block is found again after that, since closing may have moved the blocks.
    func openAtCaret() async {
        if model.editing != nil {
            flushEditor()
            await model.close()
            applyPlan()
        }
        let range = textView.selectedRange()
        guard range.length == 0, let index = segmentIndex(at: range.location), case .block(let at) = segments[index].role else { return }
        guard let block = segments[index].block, isProse(block) else { return }
        await model.open(BlockRef(file: file, at: at), caret: range.location - starts[index])
        guard editing?.ref.at == at else { return }
        startEditing()
    }

    /// The model opened an editor on a block of this file.
    func startEditing() {
        editor.typingUndo = UndoManager()
        editor.emptyStyle = LineStyle(kind: .paragraph)
        applyPlan()
        model.editorFlush = { [weak self] in self?.flushEditor() }
        // The caret where the editor opened it: at the press, or at a new block's start.
        if let range = editorRange, let caret = editing?.caret {
            textView.window?.makeFirstResponder(textView)
            quietly { textView.setSelectedRange(NSRange(location: range.location + min(caret, range.length), length: 0)) }
        }
    }

    func editorTextChanged() {
        if editorIndex == nil {
            editor.pending?.cancel()
            editor.pending = nil
            hideSlash()
        }
    }

    /// Escape and ⌘↩: the editor written back and closed; Escape leaves its block selected.
    func finishEditing(select: Bool) {
        guard let editing else { return }
        if editor.slash != nil {
            hideSlash()
            return
        }
        flushEditor()
        let ref = editing.ref
        Task {
            await model.close()
            applyPlan()
            if select, model.block(ref) != nil {
                model.selection = (file, ref.at, ref.at)
                quietly { textView.setSelectedRange(NSRange(location: range(of: ref.at)?.location ?? 0, length: 0)) }
            }
        }
    }

    func quietly(_ body: () -> Void) {
        editor.quiet = true
        body()
        editor.quiet = false
    }

    /// Hands the editor's text to the model now.
    func flushEditor() {
        editor.pending?.cancel()
        editor.pending = nil
        guard let editing, isProse(editing.original), let range = editorRange, let storage = textView.textStorage else { return }
        let text = storage.attributedSubstring(from: range)
        let markdown = ProseLines.markdown(ProseRenderer.lines(text), original: editing.original, EditorModel.options(file))
        model.liveEdit(markdown)
    }

    // MARK: Typing

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard !applying else { return true }
        guard let range = editorRange, let editing, isProse(editing.original) else { return false }
        return affectedCharRange.location >= range.location && NSMaxRange(affectedCharRange) <= NSMaxRange(range)
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        editing != nil ? editor.typingUndo : view.window?.undoManager
    }

    func textDidChange(_ notification: Notification) {
        guard !applying, let index = editorIndex, let storage = textView.textStorage else { return }
        let total = (starts.last ?? 0) + (segments.last?.length ?? 0)
        resize(index, by: storage.length - total)
        applyShortcuts()
        restyleEditor()
        reportSlash()
        editor.pending?.cancel()
        editor.pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.flushEditor()
        }
        gutter.refresh()
    }

    func restyleEditor() {
        guard !textView.hasMarkedText(), let index = editorIndex, let storage = textView.textStorage else { return }
        let range = range(ofSegment: index)
        let selected = textView.selectedRanges
        ProseRenderer.restyle(storage, type: type, dark: textView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, range: range)
        if segments[index].isFirst {
            EditorSegments.dropSectionRule(storage, at: range.location)
        }
        quietly { textView.selectedRanges = selected }
    }

    /// Typing next to a formula, a link or a marker is plain text of the line; at the
    /// editor's start it is the editor's first line's, never the block's before.
    func cleanTypingAttributes() {
        var typing = textView.typingAttributes
        // While the controller writes the text, the segments' ranges are the old text's.
        if !applying, let range = editorRange, textView.selectedRange().location == range.location, let storage = textView.textStorage {
            if range.length > 0 {
                typing = storage.attributes(at: range.location, effectiveRange: nil)
            } else {
                typing[.emaLine] = editor.emptyStyle.encoded
                typing[.emaMarks] = 0
            }
        }
        for key in [NSAttributedString.Key.emaMath, .attachment, .emaCite, .link, .emaMarker] {
            typing[key] = nil
        }
        if typing[.emaLine] == nil { typing[.emaLine] = LineStyle(kind: .paragraph).encoded }
        textView.typingAttributes = typing
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard editing != nil else {
            if selector == #selector(NSResponder.cancelOperation(_:)), model.selection != nil {
                model.selection = nil
                return true
            }
            return false
        }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            finishEditing(select: true)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if editor.slash != nil, let first = SlashMenu.choices(query: editor.slash ?? "", skills: model.skills.map(\.name)).first {
                applySlash(first)
                return true
            }
            return newLine()
        case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            // ⇧↩ and ⌥↩: a `<br>` inside the line.
            textView.insertText(ProseLines.lineBreak, replacementRange: textView.selectedRange())
            return true
        case #selector(NSResponder.deleteBackward(_:)):
            return liftLine()
        default:
            return false
        }
    }

    /// The editor's text as lines: the range of the line holding `location`, its style and
    /// the length of its marker.
    private func line(at location: Int) -> (range: NSRange, style: LineStyle, marker: Int)? {
        guard let storage = textView.textStorage, let editor = editorRange else { return nil }
        let string = storage.string as NSString
        let at = min(max(location, editor.location), NSMaxRange(editor))
        var lineRange = string.paragraphRange(for: NSRange(location: min(at, string.length), length: 0))
        // The editor's last line ends at the segment's `\n`, which is not its own and cannot be
        // replaced; an empty last line is the editor's end.
        let own = NSIntersectionRange(lineRange, editor)
        lineRange = own.length > 0 ? own : NSRange(location: at, length: 0)
        let style = ProseRenderer.lineStyle(storage, at: min(lineRange.location, max(0, storage.length - 1)))
        // The marker's whole extent: a number's period carries a kern of its own.
        var marker = NSRange()
        var markerLength = 0
        if lineRange.length > 0, storage.attribute(.emaMarker, at: lineRange.location, longestEffectiveRange: &marker, in: lineRange) != nil {
            markerLength = NSMaxRange(marker) - lineRange.location
        }
        return (lineRange, style, markerLength)
    }

    /// Return: a heading starts a paragraph, an item the next item, an empty item ends the
    /// list (docs/ios-editor.md § Editing, *The editor*).
    private func newLine() -> Bool {
        var caret = textView.selectedRange()
        if caret.length > 0 {
            // Over a selection in the editor, Return takes its place, as typing does.
            replaceInEditor(caret, with: NSAttributedString(), caret: caret.location)
            caret = textView.selectedRange()
        }
        guard caret.length == 0, let line = line(at: caret.location), let storage = textView.textStorage else { return true }
        let text = (storage.string as NSString).substring(with: line.range).trimmingCharacters(in: .newlines)
        let body = (text as NSString).length > line.marker ? (text as NSString).substring(from: line.marker) : ""
        if line.style.isItem, body.isEmpty {
            setLine(line.range, style: LineStyle(kind: .paragraph, quoted: line.style.quoted))
            return true
        }
        var next = line.style
        switch line.style.kind {
        case .numbered(let number): next.kind = .numbered(number + 1)
        case .heading: next.kind = .paragraph
        default: break
        }
        insertLine(at: caret.location, style: next)
        return true
    }

    /// Backspace at a line's start: an item or a heading becomes a paragraph, a quote line is
    /// lifted out; at the editor's start nothing is joined.
    private func liftLine() -> Bool {
        let caret = textView.selectedRange()
        guard caret.length == 0, let editor = editorRange, let line = line(at: caret.location) else { return false }
        if caret.location == line.range.location + line.marker {
            var lifted = line.style
            switch line.style.kind {
            case .bullet, .numbered, .heading: lifted.kind = .paragraph
            case .paragraph: lifted.quoted = false
            }
            if lifted != line.style {
                setLine(line.range, style: lifted)
                return true
            }
        }
        return caret.location <= editor.location
    }

    /// Replaces a part of the editor's text as typing does, so the text view's undo has it.
    func replaceInEditor(_ range: NSRange, with text: NSAttributedString, caret: Int) {
        guard let storage = textView.textStorage, textView.shouldChangeText(in: range, replacementString: text.string) else { return }
        storage.replaceCharacters(in: range, with: text)
        textView.didChangeText()
        quietly { textView.setSelectedRange(NSRange(location: min(caret, storage.length), length: 0)) }
    }

    /// Sets a line's style, its marker made anew.
    func setLine(_ lineRange: NSRange, style: LineStyle) {
        guard let storage = textView.textStorage else { return }
        let content = storage.attributedSubstring(from: lineRange).mutableCopy() as! NSMutableAttributedString
        var caret = textView.selectedRange().location - lineRange.location
        var marker = NSRange()
        if content.length > 0, content.attribute(.emaMarker, at: 0, longestEffectiveRange: &marker, in: NSRange(location: 0, length: content.length)) != nil {
            content.deleteCharacters(in: marker)
            caret -= marker.length
        }
        if !style.marker.isEmpty {
            content.insert(NSAttributedString(string: style.marker, attributes: [.emaMarker: true, .emaLine: style.encoded]), at: 0)
            caret += (style.marker as NSString).length
        }
        if content.length > 0 {
            content.addAttribute(.emaLine, value: style.encoded, range: NSRange(location: 0, length: content.length))
        }
        replaceInEditor(lineRange, with: content, caret: lineRange.location + max(0, caret))
        if content.length == 0 { typeEmptyLine(style) }
    }

    /// The editor's last line left empty has no character of its own to hold its style: the
    /// typing holds it, and the editor's empty style when nothing else is left.
    private func typeEmptyLine(_ style: LineStyle) {
        if editorRange?.length == 0 { editor.emptyStyle = style }
        textView.typingAttributes[.emaLine] = style.encoded
    }

    /// Return: a new line of `style` at the caret, the rest of the line moving with it.
    func insertLine(at location: Int, style: LineStyle) {
        guard let storage = textView.textStorage else { return }
        let current = ProseRenderer.lineStyle(storage, at: min(max(0, location - 1), max(0, storage.length - 1)))
        let marks = textView.typingAttributes[.emaMarks] as? Int ?? 0
        let insert = NSMutableAttributedString(string: "\n", attributes: [.emaLine: current.encoded])
        if !style.marker.isEmpty {
            insert.append(NSAttributedString(string: style.marker, attributes: [.emaMarker: true, .emaLine: style.encoded]))
        }
        replaceInEditor(NSRange(location: location, length: 0), with: insert, caret: location + insert.length)
        // The rest of the line takes the new line's style.
        let string = storage.string as NSString
        let line = string.paragraphRange(for: NSRange(location: min(location + 1, string.length), length: 0))
        if let editor = editorRange {
            let own = NSIntersectionRange(line, editor)
            if own.length > 0 { storage.addAttribute(.emaLine, value: style.encoded, range: own) }
        }
        restyleEditor()
        textView.typingAttributes[.emaLine] = style.encoded
        textView.typingAttributes[.emaMarks] = marks
    }

    private static let headingPrefix = Pattern(#"^(#{1,6}) $"#)

    /// The markdown typed at a paragraph's start turned into its line, and a formula as its
    /// closing dollar is typed.
    func applyShortcuts() {
        guard !textView.hasMarkedText(), let storage = textView.textStorage else { return }
        let caret = textView.selectedRange().location
        guard let line = line(at: caret), caret >= line.range.location else { return }
        let string = storage.string as NSString
        let before = string.substring(with: NSRange(location: line.range.location, length: caret - line.range.location))
        if line.style.kind == .paragraph {
            var next: LineStyle?
            var typed = 0
            if let match = Self.headingPrefix.exec(before) {
                next = LineStyle(kind: .heading(match[1]?.count ?? 2), quoted: line.style.quoted)
                typed = match.length
            } else if before == "- " || before == "* " {
                next = LineStyle(kind: .bullet, quoted: line.style.quoted)
                typed = 2
            } else if before == "1. " {
                next = LineStyle(kind: .numbered(1), quoted: line.style.quoted)
                typed = 3
            } else if before == "> ", !line.style.quoted {
                next = LineStyle(kind: .paragraph, quoted: true)
                typed = 2
            }
            if let next {
                let content = storage.attributedSubstring(from: line.range).mutableCopy() as! NSMutableAttributedString
                content.deleteCharacters(in: NSRange(location: 0, length: typed))
                if !next.marker.isEmpty {
                    content.insert(NSAttributedString(string: next.marker, attributes: [.emaMarker: true]), at: 0)
                }
                if content.length > 0 {
                    content.addAttribute(.emaLine, value: next.encoded, range: NSRange(location: 0, length: content.length))
                }
                replaceInEditor(line.range, with: content, caret: line.range.location + (next.marker as NSString).length)
                if content.length == 0 { typeEmptyLine(next) }
                return
            }
        }
        // `$x$`: the closing dollar makes the formula.
        if before.hasSuffix("$"), let math = Canonical.inlineMathAtEnd(before) {
            let start = line.range.location + math.index
            let marks = textView.typingAttributes[.emaMarks] as? Int ?? 0
            let formula = NSAttributedString(string: ProseLines.attachment, attributes: [
                .emaLine: line.style.encoded, .emaMarks: marks, .emaMath: math.tex, .attachment: NSTextAttachment(),
            ])
            replaceInEditor(NSRange(location: start, length: caret - start), with: formula, caret: start + 1)
        }
    }

    /// ⌘B, ⌘I, ⌘E, ⌘. and ⌘, toggle bold, italic, code, superscript and subscript.
    func toggle(_ mark: InlineMarks) {
        guard let editor = editorRange, let storage = textView.textStorage else { return }
        let range = NSIntersectionRange(textView.selectedRange(), editor)
        if range.length == 0 {
            var marks = InlineMarks(rawValue: textView.typingAttributes[.emaMarks] as? Int ?? 0)
            marks.formSymmetricDifference(mark)
            textView.typingAttributes[.emaMarks] = marks.rawValue
            return
        }
        let content = storage.attributedSubstring(from: range).mutableCopy() as! NSMutableAttributedString
        let all = NSRange(location: 0, length: content.length)
        var every = true
        content.enumerateAttribute(.emaMarks, in: all) { value, _, _ in
            if !InlineMarks(rawValue: value as? Int ?? 0).contains(mark) { every = false }
        }
        content.enumerateAttribute(.emaMarks, in: all) { value, run, _ in
            var marks = InlineMarks(rawValue: value as? Int ?? 0)
            if every { marks.remove(mark) } else { marks.insert(mark) }
            content.addAttribute(.emaMarks, value: marks.rawValue, range: run)
        }
        let selected = textView.selectedRange()
        replaceInEditor(range, with: content, caret: NSMaxRange(range))
        quietly { textView.setSelectedRange(selected) }
    }

    private func resize(_ index: Int, by delta: Int) {
        guard delta != 0 else { return }
        segments[index].length += delta
        for later in (index + 1)..<starts.count {
            starts[later] += delta
        }
    }

    // MARK: Keys

    /// The editor's keys and the keyboard's block selection (docs/ios-editor.md § Editing,
    /// *Keyboard block selection*). True when the key was taken.
    func keyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if editing != nil {
            if event.keyCode == 36, flags.contains(.command) {
                finishEditing(select: false)
                return true
            }
            return false
        }
        guard let selected = model.selection, selected.file == file else { return false }
        let rows = file == .document ? model.rows : BlockRules.rows(model.notesPlaced, BlockRules.Folds())
        let shift = flags.contains(.shift)
        let command = flags.contains(.command)
        switch event.keyCode {
        case 125, 126:
            let down = event.keyCode == 125
            if command, shift {
                act { await self.model.move(self.file, first: selected.first, last: selected.last, down: down) }
                return true
            }
            let edge = down ? selected.last : selected.first
            guard let index = rows.firstIndex(where: { $0.first <= edge && edge <= $0.last }) else { return true }
            let next = index + (down ? 1 : -1)
            guard rows.indices.contains(next) else { return true }
            model.selection = shift ? (down ? (file, selected.first, rows[next].last) : (file, rows[next].first, selected.last)) : (file, rows[next].first, rows[next].last)
            model.scrollRequest = EditorModel.ScrollRequest(ref: BlockRef(file: file, at: rows[next].first), wash: false)
            return true
        case 36:
            let ref = BlockRef(file: file, at: selected.first)
            model.selection = nil
            Task {
                await model.open(ref)
                if let block = model.block(ref), isProse(block) {
                    startEditing()
                    if let range = range(of: ref.at) { quietly { textView.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0)) } }
                } else {
                    showBoxEditor()
                }
            }
            return true
        case 51, 117:
            act { await self.model.delete(self.file, first: selected.first, last: selected.last) }
            return true
        case 53:
            model.selection = nil
            return true
        default:
            if command, shift, event.charactersIgnoringModifiers?.lowercased() == "c" {
                copyMarkdown(first: selected.first, last: selected.last)
                return true
            }
            return false
        }
    }

    func keyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command, editing.map({ isProse($0.original) }) == true else { return false }
        switch event.charactersIgnoringModifiers {
        case "b": toggle(.bold)
        case "i": toggle(.italic)
        case "e": toggle(.code)
        case ".": toggle(.superscript)
        case ",": toggle(.subscript)
        default: return false
        }
        return true
    }

    /// A click below the last block starts a new paragraph there; a click elsewhere clears
    /// the keyboard's block selection. True when the click was taken.
    func mouseDown(_ event: NSEvent, at point: CGPoint) -> Bool {
        if model.selection != nil {
            model.selection = nil
        }
        guard inputs.isEditable, event.clickCount == 1, let last = segments.indices.last, let frame = blockFrame(last) else { return false }
        if point.y > frame.maxY + type.gap, editing?.isNew != true {
            Task { await model.openNew(file); startEditing() }
            return true
        }
        return false
    }

    // MARK: Undo of block actions

    /// Runs a block action and, when it changed a file, puts its undo on the window's undo
    /// manager (docs/ios-editor.md § Editing, *Undo*). An open editor is written back and
    /// closed first: it writes into the file as it was when it opened, which would put back
    /// what the action changed. `since` is the model's count of this file's replaced copies
    /// when the action's places were read (a menu's when it was built, a drag's when it
    /// began): a copy the server sent since moved them, and the action is dropped
    /// (docs/mac.md § Screens, *Document*).
    func act(since: Int? = nil, _ action: @escaping @MainActor () async -> Void) {
        let since = since ?? model.replacements(file)
        Task {
            await closeEditor()
            guard model.replacements(file) == since else {
                model.show(String(localized: "editor.status.changed_underneath", table: "Core"))
                return
            }
            let before = (model.text(.document), model.text(.notes))
            let recorded = model.undoStepsRecorded
            await action()
            // Only a step this action recorded and kept: a change it made without one, or whose
            // step a reload after a conflict dropped, would otherwise put an older step under ⌘Z.
            if (model.text(.document), model.text(.notes)) != before, let last = model.lastUndoSerial, last > recorded {
                registerUndo()
            }
        }
    }

    /// Writes the open editor back and closes it, in either file.
    func closeEditor() async {
        guard model.editing != nil else { return }
        await model.close()
        applyPlan()
    }

    private func registerUndo() {
        guard let manager = textView.window?.undoManager else { return }
        manager.registerUndo(withTarget: self) { controller in
            controller.registerRedo()
            Task {
                await controller.closeEditor()
                await controller.model.undo()
            }
        }
    }

    private func registerRedo() {
        guard let manager = textView.window?.undoManager else { return }
        manager.registerUndo(withTarget: self) { controller in
            controller.registerUndo()
            Task {
                await controller.closeEditor()
                await controller.model.redo()
            }
        }
    }

    /// Steps the model no longer has go from the window's undo manager too.
    func dropStaleUndo() {
        if !model.canUndo, !model.canRedo {
            textView.window?.undoManager?.removeAllActions(withTarget: self)
        }
    }
}

extension EditorModel {
    /// Puts the step a change made outside the editor's panes just recorded under the window's
    /// ⌘Z, as `EditorController.act` does for a block action: the Agent's *Add to Notes*,
    /// which no text pane may show.
    func registerUndo(in manager: UndoManager) {
        manager.registerUndo(withTarget: self) { model in
            model.registerRedo(in: manager)
            Task {
                await model.close()
                await model.undo()
            }
        }
    }

    private func registerRedo(in manager: UndoManager) {
        manager.registerUndo(withTarget: self) { model in
            model.registerUndo(in: manager)
            Task {
                await model.close()
                await model.redo()
            }
        }
    }
}
