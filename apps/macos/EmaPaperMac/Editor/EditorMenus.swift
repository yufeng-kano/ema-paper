import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A menu item that runs a closure.
@MainActor
final class ActionItem: NSMenuItem, NSMenuItemValidation {
    private let run: @MainActor () -> Void
    /// Read by the menu's validation, which would enable any item with an action.
    var allowed = true

    init(_ title: String, symbol: String? = nil, key: String = "", modifiers: NSEvent.ModifierFlags = [], run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: key)
        target = self
        keyEquivalentModifierMask = modifiers
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) {
        fatalError("not coded")
    }

    @objc private func runAction() {
        run()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        allowed
    }
}

/// The block menu, the selection's menu and copying (docs/ios-editor.md § Editing, *The block
/// menu*, *The selection's menu*; § Find and copy).
extension EditorController {
    // MARK: Copy

    /// A selection's markdown: whole blocks as their source, a part of one block's prose as
    /// markdown of what is selected; the editor's own lines (fold notes) are left out.
    func markdown(of selection: NSRange) -> String? {
        guard selection.length > 0, let storage = textView.textStorage, let first = segmentIndex(at: selection.location) else { return nil }
        let last = segmentIndex(at: NSMaxRange(selection) - 1) ?? first
        var parts: [String] = []
        for index in first...last {
            let segment = segments[index]
            guard let block = segment.block else { continue }
            let own = range(ofSegment: index)
            let part = NSIntersectionRange(own, selection)
            guard part.length > 0 else { continue }
            if part == own || !isProse(block) {
                if case .editor = segment.role {
                    parts.append(ProseRenderer.markdown(storage.attributedSubstring(from: own)))
                } else {
                    parts.append(block.src)
                }
            } else {
                parts.append(ProseRenderer.markdown(storage.attributedSubstring(from: part)))
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    func copyMarkdown(first: BlockAt, last: BlockAt) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.markdown(file, first: first, last: last), forType: .string)
        model.show(String(localized: "editor.status.copied"))
    }

    // MARK: Context menus

    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        let selection = view.selectedRange()
        if selection.length > 0, NSLocationInRange(charIndex, selection) || charIndex == NSMaxRange(selection) {
            if let markdown = markdown(of: selection), !markdown.isEmpty {
                menu.addItem(.separator())
                for item in selectionItems(markdown, at: segmentIndex(at: selection.location).flatMap { segments[$0].at }) {
                    menu.addItem(item)
                }
            }
            return menu
        }
        guard let index = segmentIndex(at: charIndex), segments[index].block != nil, let at = segments[index].at else { return menu }
        if case .editor = segments[index].role {
            // The open editor keeps the text's own menu.
            return menu
        }
        return blockMenu(at)
    }

    /// *Ask the Agent*, *Quote in Notes*, *Copy as Markdown* and the skills, over a selection.
    private func selectionItems(_ markdown: String, at: BlockAt?) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        let onAsk = hooks.onAsk
        items.append(ActionItem(String(localized: "editor.menu.ask"), symbol: "sparkles") {
            onAsk(AgentAsk(selection: markdown, section: nil, command: nil, send: false))
        })
        if file == .document, inputs.isEditable, let at {
            let since = model.replacements(file)
            items.append(ActionItem(String(localized: "editor.menu.quote"), symbol: "text.quote") { [weak self] in
                self?.quote(at: at, since: since) { markdown }
            })
        }
        items.append(ActionItem(String(localized: "editor.menu.copy_markdown"), symbol: "doc.on.doc") { [weak self] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(markdown, forType: .string)
            self?.model.show(String(localized: "editor.status.copied"))
        })
        if !model.skills.isEmpty {
            let skills = NSMenuItem(title: String(localized: "editor.menu.skills"), action: nil, keyEquivalent: "")
            skills.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)
            let submenu = NSMenu()
            for skill in model.skills {
                submenu.addItem(ActionItem(skill.name) { onAsk(AgentAsk(selection: markdown, section: nil, command: skill.name, send: true)) })
            }
            skills.submenu = submenu
            items.append(skills)
        }
        return items
    }

    /// The excerpt is read once the action goes, from the places the menu read.
    private func quote(at: BlockAt, since: Int, _ markdown: @escaping @MainActor () -> String) {
        let showNotes = hooks.showNotes
        act(since: since) {
            if await self.model.quoteInNotes(markdown(), at: at) != nil { showNotes() }
        }
    }

    /// The run a menu on a block acts on: the keyboard's selection holding it, else the block.
    private func run(_ at: BlockAt) -> (first: BlockAt, last: BlockAt) {
        if let selection = model.selection, selection.file == file, selection.first <= at, at <= selection.last {
            return (selection.first, selection.last)
        }
        return (at, at)
    }

    /// The block menu, the web's groups (docs/ios-editor.md § Editing, *The block menu*).
    func blockMenu(_ at: BlockAt) -> NSMenu {
        let menu = NSMenu()
        // Typing not yet handed on renumbers the blocks after the open one once an action
        // closes it: handed on now, and this block counted as the action will find it.
        var at = at
        if let editing, !editing.isNew, at.page == editing.ref.at.page, at.index > editing.ref.at.index {
            flushEditor()
            at.index += (model.editing?.span ?? editing.span) - editing.span
        }
        guard let block = model.block(BlockRef(file: file, at: at)) else { return menu }
        let since = model.replacements(file)
        let run = self.run(at)
        let isRun = run.first != run.last
        let file = self.file
        let model = self.model
        let hooks = self.hooks

        let askTitle: String
        if isRun {
            askTitle = String(localized: "editor.menu.ask.blocks")
        } else {
            switch BlockRules.askKind(block) {
            case .paragraph: askTitle = String(localized: "editor.menu.ask.paragraph")
            case .section: askTitle = String(localized: "editor.menu.ask.section")
            case .formula: askTitle = String(localized: "editor.menu.ask.formula")
            case .block: askTitle = String(localized: "editor.menu.ask.block")
            }
        }
        menu.addItem(ActionItem(askTitle, symbol: "sparkles") {
            hooks.onAsk(model.ask(file, first: run.first, last: run.last, translate: false))
        })
        if model.canTranslate, isRun || BlockRules.translatable(block) {
            let title: String
            if isRun {
                title = String(localized: "editor.menu.translate.blocks")
            } else {
                switch BlockRules.askKind(block) {
                case .paragraph: title = String(localized: "editor.menu.translate.paragraph")
                case .section: title = String(localized: "editor.menu.translate.section")
                default: title = String(localized: "editor.menu.translate.block")
                }
            }
            menu.addItem(ActionItem(title, symbol: "character.book.closed") {
                hooks.onAsk(model.ask(file, first: run.first, last: run.last, translate: true))
            })
        }
        menu.addItem(.separator())
        if file == .document, inputs.isEditable {
            menu.addItem(ActionItem(String(localized: "editor.menu.quote"), symbol: "text.quote") { [weak self] in
                self?.quote(at: run.first, since: since) { model.markdown(file, first: run.first, last: run.last) }
            })
            if model.markers[at] != nil {
                menu.addItem(ActionItem(String(localized: "editor.menu.see_excerpt"), symbol: "quote.bubble") {
                    model.showExcerpt(for: at)
                    hooks.showNotes()
                })
            }
        }
        menu.addItem(ActionItem(String(localized: "editor.menu.copy_markdown"), symbol: "doc.on.doc", key: "c", modifiers: [.command, .shift]) { [weak self] in
            self?.copyMarkdown(first: run.first, last: run.last)
        })
        if file == .document {
            menu.addItem(ActionItem(String(localized: "editor.menu.copy_link"), symbol: "link") {
                if let link = model.link(to: at) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link, forType: .string)
                    model.show(String(localized: "editor.status.link_copied"))
                } else {
                    model.show(String(localized: "editor.status.copy_failed"))
                }
            })
            if let reveal = hooks.onReveal {
                let item = ActionItem(String(localized: "editor.menu.show_in_original"), symbol: "doc.viewfinder") {
                    var page = model.pageNumber(at)
                    var box: [Int] = []
                    if case .figure(_, let own, let bbox, _) = block.kind {
                        page = own
                        box = bbox
                    }
                    reveal(page, box)
                }
                item.allowed = hooks.hasOriginal
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        if inputs.isEditable {
            let turn = NSMenuItem(title: String(localized: "editor.menu.turn_into"), action: nil, keyEquivalent: "")
            turn.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
            let kinds = NSMenu()
            let current = Canonical.kindName(block)
            for kind in TurnKind.allCases {
                let item = ActionItem(kind.title) { [weak self] in
                    self?.act(since: since) { await model.turn(file, first: run.first, last: run.last, into: kind) }
                }
                item.state = current == kind && !isRun ? .on : .off
                kinds.addItem(item)
            }
            turn.submenu = kinds
            menu.addItem(turn)
            menu.addItem(ActionItem(String(localized: "editor.menu.move_up"), symbol: "arrow.up", key: String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), modifiers: [.command, .shift]) { [weak self] in
                self?.act(since: since) { await model.move(file, first: run.first, last: run.last, down: false) }
            })
            menu.addItem(ActionItem(String(localized: "editor.menu.move_down"), symbol: "arrow.down", key: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), modifiers: [.command, .shift]) { [weak self] in
                self?.act(since: since) { await model.move(file, first: run.first, last: run.last, down: true) }
            })
            menu.addItem(ActionItem(String(localized: "editor.menu.insert_image"), symbol: "photo") { [weak self] in
                self?.pickImage(near: run.last, after: true, since: since)
            })
        }
        if file == .document, block.isHeading, model.slug(at: at) != nil {
            let collapsed = model.isCollapsed(at)
            menu.addItem(ActionItem((collapsed ? String(localized: "editor.fold.expand") : String(localized: "editor.fold.collapse")), symbol: collapsed ? "chevron.right" : "chevron.down") {
                model.toggleFold(at)
            })
        }
        if inputs.isEditable {
            menu.addItem(.separator())
            menu.addItem(ActionItem(String(localized: "editor.menu.delete"), symbol: "trash") { [weak self] in
                self?.act(since: since) { await model.delete(file, first: run.first, last: run.last) }
            })
        }
        return menu
    }

    // MARK: Boxes

    private func boxIndex(_ box: NSView) -> Int? {
        let center = textView.convert(CGPoint(x: box.bounds.midX, y: box.bounds.midY), from: box)
        let offset = textView.characterIndexForInsertion(at: center)
        return segmentIndex(at: min(offset, max(0, (textView.textStorage?.length ?? 1) - 1)))
    }

    /// A click on a formula, code, a table or a picture opens its own editor.
    func boxPressed(_ box: NSView) {
        model.selection = nil
        guard inputs.isEditable, let index = boxIndex(box), case .block(let at) = segments[index].role else { return }
        let ref = BlockRef(file: file, at: at)
        Task {
            if model.editing != nil {
                flushEditor()
                await model.close()
                applyPlan()
            }
            await model.open(ref)
            showBoxEditor()
        }
    }

    func boxMenu(_ box: NSView) -> NSMenu? {
        guard let index = boxIndex(box), let at = segments[index].at else { return nil }
        return blockMenu(at)
    }

    /// The open editor of a block that is not prose, in a popover over the block, which is
    /// drawn live under it as its markdown is handed on.
    func showBoxEditor() {
        guard let editing, !isProse(editing.original) else { return }
        guard let index = drawnIndex(for: editing.ref.at), let frame = blockFrame(index) else { return }
        // A popover still going, as a click on another box closes it, goes now: its block is
        // closed already, and its close must not close the block opening now.
        editor.popoverCloser?.onClose = {}
        editor.popover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        let model = self.model
        let closer = PopoverCloser()
        popover.delegate = closer
        closer.onClose = { [weak self] in
            self?.editor.popover = nil
            self?.editor.popoverCloser = nil
            if model.editing?.ref == editing.ref {
                Task { await model.close() }
            }
        }
        popover.contentViewController = NSHostingController(rootView: BoxEditor(editing: editing, model: model, close: { [weak popover] in popover?.performClose(nil) }))
        editor.popover = popover
        editor.popoverCloser = closer
        popover.show(relativeTo: frame, of: textView, preferredEdge: .maxY)
    }

    // MARK: Images

    /// *Insert Image…*: a file within the account's cap, uploaded and written where it was
    /// put (docs/ios-editor.md § Editing, *Images*). A place read from a copy the server's
    /// has replaced since opens no panel: the note says the document changed.
    func pickImage(near at: BlockAt?, after: Bool, since: Int? = nil) {
        let model = self.model
        let file = self.file
        let since = since ?? model.replacements(file)
        guard model.replacements(file) == since else {
            model.show(String(localized: "editor.status.changed_underneath", table: "Core"))
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = false
        let maxBytes = hooks.imageMaxBytes
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let mediaType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
            self?.act(since: since) {
                await model.insertImage(file: url, filename: url.lastPathComponent, mediaType: mediaType, into: file, near: at, after: after, maxBytes: maxBytes)
            }
        }
        if let window = textView.window {
            panel.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(panel.runModal())
        }
    }
}

/// Closes the box editor's block when its popover goes.
final class PopoverCloser: NSObject, NSPopoverDelegate {
    var onClose: @MainActor () -> Void = {}

    func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated { onClose() }
    }
}

extension BlockRules.SlashItem {
    var title: String {
        if let kind = turnKind { return kind.title }
        switch self {
        case .table: return String(localized: "editor.kind.table")
        default: return String(localized: "editor.kind.image")
        }
    }
}
