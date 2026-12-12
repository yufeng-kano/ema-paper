import AppKit
import SwiftUI
import Testing
@testable import EmaPaper

/// The Mac editor's text and its editing in place where they went wrong once: what is typed
/// survives a redraw, a pane that goes and the actions taken around it; the editor's own
/// keys on its last line; pictures asked for again; the place kept; the boxes, bars and
/// markers drawn beside the text (docs/ios-editor.md § Editing; docs/mac.md § Screens).
@Suite(.serialized) struct EditorFixTests {
    /// Waits up to two seconds for `done`.
    @MainActor static func wait(_ done: () -> Bool) async throws {
        for _ in 0..<80 where !done() {
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    /// Opens the block holding `text` in place, as a caret settling there does, `offset`
    /// characters into it.
    @MainActor static func open(_ controller: EditorController, _ model: EditorModel, at text: String, offset: Int = 0) async throws -> NSRange {
        let at = try #require(model.placed(controller.file).first { $0.block.src.hasPrefix(text) }).at
        let range = try #require(controller.range(of: at))
        controller.textView.setSelectedRange(NSRange(location: range.location + offset, length: 0))
        try await wait { model.editing?.ref.at == at }
        EditorScreenTests.update(controller, model)
        try #require(model.editing?.ref.at == at)
        return range
    }

    /// The app on stub answers for document 77, whose picture paths no other test asks for:
    /// its text and its figure answer with a 500 while `down` holds. `caches` may hold the
    /// copy read before.
    /// `serving` and `servingNotes`, when given, are the texts as the server has them now.
    @MainActor static func app(document: String, notes: String = EditorScreenTests.notes, down: Locked<Bool> = Locked(false), caches: AccountCaches? = nil, serving: Locked<String>? = nil, servingNotes: Locked<String>? = nil) -> AppModel {
        let figure = EditorScreenTests.figurePNG
        let (session, config) = StubURLProtocol.session { request, _ in
            let path = request.url!.path()
            let isDown = down.withLock { $0 }
            if request.httpMethod == "PUT" {
                return .json(#"{"revision": "d2"}"#)
            }
            switch path {
            case "/api/me": return .json(ScreenTests.me)
            case "/api/skills": return .json(#"{"skills": []}"#)
            case "/v1/library/documents/77/doc.md" where !isDown:
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": #""d1""#], body: Data((serving?.withLock { $0 } ?? document).utf8))
            case "/v1/library/documents/77/notes.md" where !isDown:
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": #""n1""#], body: Data((servingNotes?.withLock { $0 } ?? notes).utf8))
            case "/v1/library/documents/77/figures/1/40,60,480,940" where !isDown:
                return StubURLProtocol.Answer(headers: ["Content-Type": "image/png"], body: figure)
            default:
                return .json(#"{"error": {"type": "internal", "message": "Not now"}}"#, status: isDown ? 500 : 404)
            }
        }
        return AppModel(
            config: config, session: session,
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r")),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            caches: caches ?? AccountCaches(
                cachesRoot: .temporaryDirectory.appending(path: UUID().uuidString),
                originalsRoot: .temporaryDirectory.appending(path: UUID().uuidString)
            )
        )
    }

    /// Document 77's text laid out in a window, its model loaded or not.
    @MainActor static func laidOut(_ app: AppModel, _ file: UndoFile, size: CGSize = CGSize(width: 1180, height: 760)) async -> (EditorModel, EditorController, NSWindow) {
        let model = EditorModel(documentID: 77, api: app.api, caches: app.caches, userID: 7, defaults: UserDefaults(suiteName: UUID().uuidString)!, saveDelay: .milliseconds(50))
        await model.load()
        let controller = EditorController(model: model, file: file, hooks: EditorHooks())
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = controller.scrollView
        EditorScreenTests.update(controller, model)
        controller.didResize()
        return (model, controller, window)
    }

    // MARK: What is typed

    /// A redraw while a block is open (light to dark here; the notes crossing their column's
    /// width the same) draws the text typed in it, not the block as it opened: the caret
    /// stays, and the next write-back hands on the edit.
    @Test @MainActor func typedTextSurvivesARedraw() async throws {
        let (model, controller, window) = try await EditorScreenTests.laidOut(.document)
        defer { window.close() }
        let before = try await Self.open(controller, model, at: "Masked image modeling needs", offset: 7)
        controller.textView.insertText("very ", replacementRange: NSRange(location: before.location + 7, length: 0))
        window.appearance = NSAppearance(named: .darkAqua)
        controller.appearanceChanged()
        #expect(controller.textView.string.contains("Masked very image modeling needs"))
        #expect(controller.editorRange?.length == before.length + 5)
        #expect(controller.textView.selectedRange() == NSRange(location: before.location + 12, length: 0))
        controller.flushEditor()
        #expect(model.text(.document).contains("Masked very image modeling needs"))
    }

    /// A click below the end while the last block is open starts an empty paragraph, which
    /// writes back nothing of the block before it.
    @Test @MainActor func newParagraphAfterAnOpenBlockStartsEmpty() async throws {
        let (model, controller, window) = try await EditorScreenTests.laidOut(.notes, size: CGSize(width: 340, height: 900))
        defer { window.close() }
        _ = try await Self.open(controller, model, at: "[Results]", offset: 2)
        let last = try #require(controller.segments.indices.last)
        let frame = try #require(controller.blockFrame(last))
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(controller.mouseDown(event, at: CGPoint(x: frame.midX, y: frame.maxY + 60)))
        try await Self.wait { model.editing?.isNew == true && controller.editorRange?.length == 0 }
        #expect(model.editing?.isNew == true)
        #expect(controller.editorRange?.length == 0)
        controller.textView.insertText("Next", replacementRange: controller.textView.selectedRange())
        controller.flushEditor()
        #expect(model.text(.notes).hasSuffix("[Results](#results)\n\nNext"))
        #expect(model.text(.notes).components(separatedBy: "[Results](#results)").count == 2)
    }

    /// A pane that goes hands on what its editor's pause still held and closes the editor, so
    /// the file drawn again shows the edit.
    @Test @MainActor func leavingThePaneClosesTheEditor() async throws {
        let saved = Locked<[String]>([])
        let app = EditorScreenTests.app(saved: saved)
        let model = EditorScreenTests.model(app)
        let host = NSHostingView(rootView: AnyView(EditorView(model: model, file: .document).environment(app)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        func textView(_ view: NSView) -> EditorTextView? {
            view as? EditorTextView ?? view.subviews.lazy.compactMap(textView).first
        }
        try await Self.wait { model.isLoaded && textView(host)?.controller?.segments.isEmpty == false }
        let controller = try #require(textView(host)?.controller)
        let before = try await Self.open(controller, model, at: "Masked image modeling needs", offset: 7)
        controller.textView.insertText("very ", replacementRange: NSRange(location: before.location + 7, length: 0))
        host.rootView = AnyView(Text(verbatim: "Another pane"))
        host.layoutSubtreeIfNeeded()
        try await Self.wait { model.editing == nil && saved.withLock { $0.last?.contains("Masked very image") == true } }
        #expect(model.editing == nil)
        #expect(model.text(.document).contains("Masked very image modeling needs"))
        #expect(saved.withLock { $0.last?.contains("Masked very image modeling needs") } == true)
    }

    /// A block action while a block is open writes the editor back first: the editor's
    /// next write-back does not put back what the action changed.
    @Test @MainActor func blockActionClosesTheEditor() async throws {
        let (model, controller, window) = try await EditorScreenTests.laidOut(.document)
        defer { window.close() }
        _ = try await Self.open(controller, model, at: "Masked image modeling needs", offset: 7)
        let quote = try #require(model.placed.first { $0.block.src.hasPrefix("> A tokenizer") }).at
        controller.act { await model.delete(.document, first: quote, last: quote) }
        try await Self.wait { !model.text(.document).contains("> A tokenizer") }
        #expect(model.editing == nil)
        EditorScreenTests.update(controller, model)
        controller.flushEditor()
        await model.close()
        #expect(!model.text(.document).contains("> A tokenizer"))
    }

    /// The slash menu's formula and skills write what they chose, never the `/…` typed.
    @Test @MainActor func slashChoicesDropTheTypedLine() async throws {
        let (model, controller, window) = try await EditorScreenTests.laidOut(.notes, size: CGSize(width: 340, height: 900))
        // On screen: the formula's editor is a popover.
        window.orderFrontRegardless()
        defer {
            controller.editor.popover?.close()
            window.close()
        }
        await model.openNew(.notes)
        controller.startEditing()
        controller.textView.insertText("/summ", replacementRange: controller.textView.selectedRange())
        controller.applySlash(.skill("summarize"))
        try await Self.wait { model.editing == nil }
        EditorScreenTests.update(controller, model)
        #expect(!model.text(.notes).contains("/summ"))
        #expect(model.text(.notes).hasSuffix("[Results](#results)"))

        await model.openNew(.notes)
        controller.startEditing()
        controller.textView.insertText("/form", replacementRange: controller.textView.selectedRange())
        #expect(controller.editor.slash == "form")
        controller.applySlash(.convert(.formula))
        try await Self.wait {
            if case .math = model.editing?.original.kind { true } else { false }
        }
        #expect(model.text(.notes).hasSuffix("[Results](#results)\n\n$$\n\n$$"))
        #expect(!model.text(.notes).contains("/form"))
        if case .math = model.editing?.original.kind {} else {
            Issue.record("the formula is not open in its own editor")
        }
    }

    // MARK: The editor's keys

    /// The markdown typed at the start of the editor's last line turns it into its kind, as
    /// on any other line.
    @Test @MainActor func shortcutsOnTheLastLine() async throws {
        let (model, controller, window) = try await EditorScreenTests.laidOut(.notes, size: CGSize(width: 340, height: 900))
        defer { window.close() }
        await model.openNew(.notes)
        controller.startEditing()
        controller.textView.insertText("## ", replacementRange: controller.textView.selectedRange())
        #expect(controller.editorRange?.length == 0)
        controller.textView.insertText("Plan", replacementRange: controller.textView.selectedRange())
        controller.flushEditor()
        #expect(model.text(.notes).hasSuffix("[Results](#results)\n\n## Plan"))
        await model.close()
        EditorScreenTests.update(controller, model)

        // Backspace at a one-line heading's start makes it a paragraph, which `- ` makes an
        // item.
        let range = try await Self.open(controller, model, at: "## Plan")
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.deleteBackward(_:))))
        controller.flushEditor()
        #expect(model.text(.notes).hasSuffix("[Results](#results)\n\nPlan"))
        controller.textView.insertText("- ", replacementRange: NSRange(location: range.location, length: 0))
        controller.flushEditor()
        #expect(model.text(.notes).hasSuffix("[Results](#results)\n\n- Plan"))
    }

    /// Return on the last item, left empty, ends the list.
    @Test @MainActor func returnOnAnEmptyLastItemEndsTheList() async throws {
        let (model, controller, window) = try await EditorScreenTests.laidOut(.document)
        defer { window.close() }
        let list = try #require(model.placed.first { $0.block.src.hasPrefix("1. Pre-train") }).at
        let range = try #require(controller.range(of: list))
        let end = NSMaxRange((controller.textView.string as NSString).range(of: "layer-wise decay.", range: range))
        controller.textView.setSelectedRange(NSRange(location: end, length: 0))
        try await Self.wait { model.editing != nil }
        EditorScreenTests.update(controller, model)
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        controller.textView.insertText("After the list.", replacementRange: controller.textView.selectedRange())
        controller.flushEditor()
        #expect(model.text(.document).contains("2. Fine-tune with layer-wise decay.\n\nAfter the list."))
    }

    /// Return over a selection in the editor takes its place and breaks the line there.
    @Test @MainActor func returnReplacesTheSelection() async throws {
        let (model, controller, window) = try await EditorScreenTests.laidOut(.document)
        defer { window.close() }
        let range = try await Self.open(controller, model, at: "Hyper-parameters follow DINO")
        let word = (controller.textView.string as NSString).range(of: "DINO ", range: range)
        controller.textView.setSelectedRange(word)
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        controller.flushEditor()
        #expect(!model.text(.document).contains("DINO unless"))
        #expect(model.text(.document).contains("\n\nunless stated otherwise."))
    }

    /// The notes' first `##` keeps no hairline and no room over it while it is typed in.
    @Test @MainActor func firstNotesHeadingStaysPlainWhileTyped() async throws {
        let app = Self.app(document: EditorScreenTests.markdown, notes: "## Excerpts\n\n> Linear probing improves by 1.3 points.")
        let (model, controller, window) = await Self.laidOut(app, .notes, size: CGSize(width: 340, height: 700))
        defer { window.close() }
        let storage = try #require(controller.textView.textStorage)
        let range = try await Self.open(controller, model, at: "## Excerpts", offset: 3)
        #expect(storage.attribute(.emaSectionRule, at: range.location, effectiveRange: nil) == nil)
        controller.textView.insertText("x", replacementRange: NSRange(location: range.location + 3, length: 0))
        #expect(storage.attribute(.emaSectionRule, at: range.location, effectiveRange: nil) == nil)
        let style = try #require(storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.paragraphSpacingBefore == 0)
    }

    // MARK: Pictures and the place

    /// A figure that could not be fetched is asked for again once the copy is read again:
    /// opened offline from the cached copy, then read when the network is back.
    @Test @MainActor func failedPictureAskedForAgain() async throws {
        let document = "# Offline\n\n![fig1](sightread://p1/40,60,480,940)\nFigure 1: Asked for again."
        let caches = AccountCaches(
            cachesRoot: .temporaryDirectory.appending(path: UUID().uuidString),
            originalsRoot: .temporaryDirectory.appending(path: UUID().uuidString)
        )
        caches.write(Data(document.utf8), "doc-77.md", userID: 7)
        let down = Locked(true)
        let app = Self.app(document: document, down: down, caches: caches)
        let (model, controller, window) = await Self.laidOut(app, .document)
        defer { window.close() }
        #expect(model.loadFailure != nil)
        func figureKey() -> String? {
            controller.segments.first { if case .figure = $0.block?.kind { true } else { false } }?.key
        }
        try await Self.wait { controller.picturesSettled && figureKey()?.contains("|x|") == true }
        #expect(figureKey()?.contains("|x|") == true)

        down.withLock { $0 = false }
        await model.reload()
        #expect(model.loadFailure == nil)
        EditorScreenTests.update(controller, model)
        try await Self.wait { controller.picturesSettled && figureKey()?.contains("|ok|") == true }
        #expect(figureKey()?.contains("|ok|") == true)
    }

    /// A redraw in the other colours keeps the block at the pane's top where it was.
    @Test @MainActor func placeKeptAcrossARedraw() async throws {
        let (model, controller, window) = try await EditorScreenTests.laidOut(.document)
        defer { window.close() }
        try await Self.wait { controller.picturesSettled }
        let target = try #require(model.placed.first { $0.block.src == "## Results" }).at
        model.scrollRequest = EditorModel.ScrollRequest(ref: BlockRef(file: .document, at: target), wash: false)
        EditorScreenTests.update(controller, model)
        try await Task.sleep(for: .milliseconds(200))
        controller.readerMoved()
        #expect(controller.topBlock() == target)
        let clip = controller.scrollView.contentView
        func offset() throws -> CGFloat {
            let range = try #require(controller.range(of: target))
            let frame = try #require(controller.fragmentFrames(NSRange(location: range.location, length: 1)).first)
            return clip.bounds.minY - frame.minY
        }
        let before = try offset()
        window.appearance = NSAppearance(named: .darkAqua)
        controller.appearanceChanged()
        #expect(controller.segments.allSatisfy { $0.key.hasPrefix("dD|") })
        try await Task.sleep(for: .milliseconds(300))
        #expect(controller.topBlock() == target)
        #expect(abs(try offset() - before) < 1)
    }

    // MARK: Beside the text

    /// Two quotes one after the other each draw a bar of their own, with the gap between them
    /// left clear.
    @Test @MainActor func adjacentQuotesDrawTwoBars() async throws {
        let app = Self.app(document: "# Quotes\n\n> The first quote, on a line of its own.\n\n> The second quote, after a gap.")
        let (model, controller, window) = await Self.laidOut(app, .document)
        defer { window.close() }
        let quotes = model.placed.filter { $0.block.src.hasPrefix("> ") }.map(\.at)
        try #require(quotes.count == 2)
        let first = try #require(controller.drawnIndex(for: quotes[0]))
        let second = try #require(controller.drawnIndex(for: quotes[1]))
        let top = try #require(controller.blockFrame(first))
        let bottom = try #require(controller.blockFrame(second))
        let textView = controller.textView
        let x = textView.textContainerOrigin.x + 1
        let rect = CGRect(x: x - 8, y: top.midY, width: 16, height: bottom.midY - top.midY)
        let bitmap = try #require(textView.bitmapImageRepForCachingDisplay(in: rect))
        textView.cacheDisplay(in: rect, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / rect.width
        func brightness(atY y: CGFloat) -> CGFloat {
            let color = bitmap.colorAt(x: Int((x - rect.minX) * scale), y: Int((y - rect.minY) * scale))
            return color?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0
        }
        // The first quote's own bar, beside its text.
        #expect(brightness(atY: top.midY + 2) < 0.97)
        // Nothing in the gap.
        #expect(brightness(atY: (top.maxY + bottom.minY) / 2) > 0.97)
    }

    /// A legacy scroller that comes once the text is drawn narrows the pane, the scroll view's
    /// frame unchanged: the column is measured again for what the scroller leaves, so a
    /// block's frame (the wash's, the selected blocks') and a contents row's page number keep
    /// to the text.
    @Test @MainActor func columnFollowsALegacyScroller() async throws {
        let contents = "Introduction . . . . . . 1\nMethod . . . . . . 3\nResults . . . . . . 12"
        let app = Self.app(document: EditorScreenTests.markdown + "\n\n## Contents\n\n" + contents)
        let model = EditorModel(documentID: 77, api: app.api, caches: app.caches, userID: 7, defaults: UserDefaults(suiteName: UUID().uuidString)!, saveDelay: .milliseconds(50))
        await model.load()
        let controller = EditorController(model: model, file: .document, hooks: EditorHooks())
        let scrollView = controller.scrollView
        scrollView.scrollerStyle = .legacy
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        // Measured while the text is empty, with no scroller; then the text comes.
        window.contentView = scrollView
        EditorScreenTests.update(controller, model)
        let measure = ReaderMeasure(margins: .standard)
        let pane = scrollView.frame.width
        try await Self.wait {
            window.layoutIfNeeded()
            return scrollView.contentSize.width < pane && controller.textView.textContainerInset.width == measure.inset(pane: pane, scroller: pane - scrollView.contentSize.width)
        }
        let scroller = pane - scrollView.contentSize.width
        #expect(scroller > 0)
        #expect(controller.textView.textContainerInset.width == measure.inset(pane: pane, scroller: scroller))
        #expect(abs(controller.columnWidth - measure.column(pane: pane, scroller: scroller)) <= 1)
        let origin = controller.textView.textContainerOrigin
        let results = try #require(model.placed.first { $0.block.src == "## Results" }).at
        let index = try #require(controller.drawnIndex(for: results))
        let frame = try #require(controller.blockFrame(index))
        #expect(frame.minX == origin.x)
        #expect(frame.maxX == origin.x + controller.columnWidth)
        // The last row's page number on its own line, inside the column.
        let toc = try #require(model.placed.first { $0.block.src == contents }).at
        let rows = try #require(controller.range(of: toc))
        let text = controller.textView.string as NSString
        let title = text.range(of: "Results", options: [], range: rows)
        let page = text.range(of: "12", options: [], range: rows)
        let titleRect = try #require(controller.rects(title, type: .standard).first)
        let pageRect = try #require(controller.rects(page, type: .standard).first)
        #expect(abs(pageRect.minY - titleRect.minY) < 0.5)
        #expect(pageRect.maxX <= origin.x + controller.columnWidth + 0.5)
    }

    /// A numbered item's text starts where a bullet's does, at the list's indent, and its
    /// wrapped lines start under its first; from 10 on the number pushes its text in, the
    /// wrapped lines with it.
    @Test @MainActor func listItemsKeepTheirTextEdge() async throws {
        let long = "described at length, so that its text runs past the column's end and wraps onto a second line, as a long step in a paper does"
        let items = (1...10).map { "\($0). Step \($0) is \(long)." }
        let app = Self.app(document: "- A bullet item.\n\n" + items.joined(separator: "\n"), notes: "")
        let (_, controller, window) = await Self.laidOut(app, .document)
        defer { window.close() }
        let text = controller.textView.string as NSString
        // The lines of the item holding `words`, from those words to the item's end.
        func lines(_ words: String) throws -> [CGRect] {
            let found = text.range(of: words)
            try #require(found.location != NSNotFound)
            let end = NSMaxRange(text.paragraphRange(for: found)) - 1
            return controller.rects(NSRange(location: found.location, length: end - found.location), type: .standard)
        }
        let bullet = try #require(try lines("A bullet item.").first)
        #expect(abs(bullet.minX - (controller.textView.textContainerOrigin.x + 20)) < 0.5)
        for number in [1, 9] {
            let item = try lines("Step \(number) is")
            try #require(item.count >= 2)
            #expect(abs(item[0].minX - bullet.minX) < 0.5)
            #expect(abs(item[1].minX - item[0].minX) < 0.5)
        }
        let tenth = try lines("Step 10 is")
        try #require(tenth.count >= 2)
        #expect(tenth[0].minX > bullet.minX + 0.5)
        #expect(abs(tenth[1].minX - tenth[0].minX) < 0.5)
    }

    /// A box wider than the column hands a click on its sideways scroller to the scroller,
    /// and keeps every other click.
    @Test @MainActor func wideBoxScrollerTakesItsClicks() throws {
        let box = BlockBox.code(text: String(repeating: "wide_identifier_", count: 40), type: .document())
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let view = BlockBoxView(box: box)
        container.addSubview(view)
        view.frame = CGRect(x: 20, y: 20, width: 300, height: BlockBoxView.height(box, width: 300) + 20)
        view.layout()
        let scroll = try #require(view.subviews.lazy.compactMap { $0 as? NSScrollView }.first)
        // A scroller that shows: an overlay one takes clicks once the pointer brought it up,
        // a legacy one always.
        scroll.scrollerStyle = .legacy
        scroll.tile()
        let bar = try #require(scroll.horizontalScroller)
        let onBar = container.convert(CGPoint(x: bar.frame.midX, y: bar.frame.midY), from: scroll)
        #expect(view.hitTest(onBar) is NSScroller)
        let inside = container.convert(CGPoint(x: view.bounds.midX, y: 2), from: view)
        #expect(view.hitTest(inside) === view)
    }

    /// The backlink marker's press holds its controller weakly: a closed document's text
    /// goes with it.
    @Test @MainActor func backlinkMarkerKeepsNoController() async throws {
        weak var gone: EditorController?
        do {
            let (model, controller, window) = try await EditorScreenTests.laidOut(.document, size: CGSize(width: 1440, height: 900))
            try await Self.wait { controller.picturesSettled }
            let target = try #require(model.markers.keys.first)
            controller.scroll(to: target, wash: false)
            try await Task.sleep(for: .milliseconds(200))
            controller.gutter.refresh()
            #expect(controller.textView.subviews.contains { ($0 as? GutterButton)?.toolTip == String(localized: "editor.menu.see_excerpt") && !$0.isHidden })
            gone = controller
            window.contentView = nil
            window.close()
        }
        try await Self.wait { gone == nil }
        #expect(gone == nil)
    }

    /// A click on another box while one box's editor is open shows the new one's editor, and
    /// the first one's going leaves the new block open.
    @Test @MainActor func secondBoxShowsItsEditor() async throws {
        let (model, controller, window) = try await EditorScreenTests.laidOut(.document)
        window.orderFrontRegardless()
        defer {
            controller.editor.popover?.close()
            window.close()
        }
        let formula = try #require(model.placed.first { $0.block.src.hasPrefix("$$") }).at
        let table = try #require(model.placed.first { $0.block.src.hasPrefix("| Method") }).at
        await model.open(BlockRef(file: .document, at: formula))
        controller.showBoxEditor()
        let first = try #require(controller.editor.popover)
        await model.close()
        controller.applyPlan()
        await model.open(BlockRef(file: .document, at: table))
        controller.showBoxEditor()
        #expect(controller.editor.popover != nil)
        #expect(controller.editor.popover !== first)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.editing?.ref.at == table)
    }

    /// *Show in Original* stays in the block menu of a parse that kept no original, disabled
    /// (docs/ios-editor.md § The block menu).
    @Test @MainActor func showInOriginalIsDisabledWithoutAnOriginal() async throws {
        let (model, controller, window) = try await EditorScreenTests.laidOut(.document)
        defer { window.close() }
        let at = try #require(model.placed(.document).first?.at)
        let title = String(localized: "editor.menu.show_in_original", bundle: .main)
        for kept in [true, false] {
            var hooks = EditorHooks(onReveal: { _, _ in })
            hooks.hasOriginal = kept
            controller.update(model: model, hooks: hooks, inputs: controller.inputs)
            let item = try #require(controller.blockMenu(at).items.first { $0.title == title } as? ActionItem)
            #expect(item.validateMenuItem(item) == kept)
        }
    }

    /// A block menu's action chosen after the server's copy replaced the file is dropped:
    /// its places were read from the text before (docs/mac.md § Screens, *Document*).
    @Test @MainActor func aBlockMenuActionAfterTheCopyWasReplacedIsDropped() async throws {
        let serving = Locked("# Title\n\nOne.\n\nTwo.")
        let app = Self.app(document: "", notes: "", serving: serving)
        let (model, controller, window) = await Self.laidOut(app, .document)
        defer { window.close() }
        let two = try #require(model.placed(.document).first { $0.block.src == "Two." })
        let menu = controller.blockMenu(two.at)
        let delete = try #require(menu.items.firstIndex { $0.title == String(localized: "editor.menu.delete", bundle: .main) })

        serving.withLock { $0 = "# Title\n\nZero.\n\nOne.\n\nTwo." }
        await model.reload()
        try #require(model.text(.document) == "# Title\n\nZero.\n\nOne.\n\nTwo.")
        menu.performActionForItem(at: delete)
        try await Self.wait { model.status != nil }

        #expect(model.text(.document) == "# Title\n\nZero.\n\nOne.\n\nTwo.")
        #expect(model.status?.text == String(localized: "editor.status.changed_underneath", table: "Core"))
        #expect(!model.canUndo)
    }

    /// The notes replaced while a document block's menu is open leave its action be.
    @Test @MainActor func aBlockMenuActionAfterTheOtherFileWasReplacedGoes() async throws {
        let serving = Locked("# Title\n\nOne.\n\nTwo.")
        let servingNotes = Locked("Mine.")
        let app = Self.app(document: "", notes: "", serving: serving, servingNotes: servingNotes)
        let (model, controller, window) = await Self.laidOut(app, .document)
        defer { window.close() }
        let two = try #require(model.placed(.document).first { $0.block.src == "Two." })
        let menu = controller.blockMenu(two.at)
        let delete = try #require(menu.items.firstIndex { $0.title == String(localized: "editor.menu.delete", bundle: .main) })

        servingNotes.withLock { $0 = "The agent's." }
        await model.reload()
        try #require(model.text(.notes) == "The agent's.")
        menu.performActionForItem(at: delete)
        try await Self.wait { model.text(.document) != "# Title\n\nOne.\n\nTwo." }

        #expect(model.text(.document) == "# Title\n\nOne.")
        #expect(model.canUndo)
    }

    /// *Insert Image…* and *Quote in Notes* from a block menu opened before the server's copy
    /// replaced the document are dropped with the note; the picture's panel never opens.
    @Test @MainActor func insertImageAndQuoteAfterTheCopyWasReplacedAreDropped() async throws {
        let serving = Locked("# Title\n\nOne.\n\nTwo.")
        let app = Self.app(document: "", notes: "", serving: serving)
        let (model, controller, window) = await Self.laidOut(app, .document)
        defer { window.close() }
        let two = try #require(model.placed(.document).first { $0.block.src == "Two." })
        let menu = controller.blockMenu(two.at)
        let insert = try #require(menu.items.firstIndex { $0.title == String(localized: "editor.menu.insert_image", bundle: .main) })
        let quote = try #require(menu.items.firstIndex { $0.title == String(localized: "editor.menu.quote", bundle: .main) })

        serving.withLock { $0 = "# Title\n\nZero.\n\nOne.\n\nTwo." }
        await model.reload()
        try #require(model.text(.document) == "# Title\n\nZero.\n\nOne.\n\nTwo.")
        menu.performActionForItem(at: insert)
        #expect(window.attachedSheet == nil)
        #expect(model.status?.text == String(localized: "editor.status.changed_underneath", table: "Core"))

        model.dismissStatus()
        menu.performActionForItem(at: quote)
        try await Self.wait { model.status != nil }
        #expect(model.text(.notes) == "")
        #expect(model.status?.text == String(localized: "editor.status.changed_underneath", table: "Core"))
    }

    /// The document replaced while a notes block's menu is open leaves its action be.
    @Test @MainActor func aNotesBlockActionAfterTheDocumentWasReplacedGoes() async throws {
        let serving = Locked("# Title\n\nOne.")
        let app = Self.app(document: "", notes: "Keep.\n\nDrop.", serving: serving)
        let (model, controller, window) = await Self.laidOut(app, .notes, size: CGSize(width: 340, height: 700))
        defer { window.close() }
        let drop = try #require(model.placed(.notes).first { $0.block.src == "Drop." })
        let menu = controller.blockMenu(drop.at)
        let delete = try #require(menu.items.firstIndex { $0.title == String(localized: "editor.menu.delete", bundle: .main) })

        serving.withLock { $0 = "# Title\n\nThe agent's." }
        await model.reload()
        try #require(model.text(.document) == "# Title\n\nThe agent's.")
        menu.performActionForItem(at: delete)
        try await Self.wait { model.text(.notes) != "Keep.\n\nDrop." }

        #expect(model.text(.notes) == "Keep.")
        #expect(model.canUndo)
    }

    /// An action from the menu of a block below the open one acts on that block, though the
    /// typing that split the open one in two is handed on only as the action closes it.
    @Test @MainActor func anActionBelowAnOpenBlockFindsItsBlockAfterTheWriteBack() async throws {
        let (model, controller, window) = try await EditorScreenTests.laidOut(.document)
        defer { window.close() }
        let below = try #require(model.placed(.document).first { $0.block.src.hasPrefix("我們發現線上 tokenizer") })
        _ = try await Self.open(controller, model, at: "Masked image modeling needs")
        let opened = try #require(model.editing?.ref.at)
        try #require(below.at.page == opened.page && below.at.index == opened.index + 1)
        let editor = try #require(controller.editorRange)
        controller.textView.setSelectedRange(NSRange(location: NSMaxRange(editor), length: 0))
        controller.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        controller.textView.insertText("Split off.", replacementRange: controller.textView.selectedRange())
        let menu = controller.blockMenu(below.at)
        let delete = try #require(menu.items.firstIndex { $0.title == String(localized: "editor.menu.delete", bundle: .main) })
        menu.performActionForItem(at: delete)
        try await Self.wait { model.editing == nil && !model.text(.document).contains("我們發現線上 tokenizer") }
        #expect(model.text(.document).contains("Split off."))
        #expect(model.text(.document).contains("Masked image modeling needs"))
    }

    /// Inline code's room stays at the code's two ends while the open block is typed in:
    /// the character typed beside it is restyled, not left with the room it inherited.
    @Test @MainActor func inlineCodeRoomFollowsTyping() async throws {
        let app = Self.app(document: "Use `DINO` here.", notes: "")
        let (model, controller, window) = await Self.laidOut(app, .document)
        defer { window.close() }
        let block = try await Self.open(controller, model, at: "Use `DINO` here.")
        let storage = try #require(controller.textView.textStorage)
        let dino = (storage.string as NSString).range(of: "DINO", options: [], range: block)
        controller.textView.insertText("S", replacementRange: NSRange(location: NSMaxRange(dino), length: 0))
        var code: [NSRange] = []
        var kerned: [Int] = []
        let whole = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.emaMarks, in: whole) { value, run, _ in
            if InlineMarks(rawValue: value as? Int ?? 0).contains(.code) { code.append(run) }
        }
        storage.enumerateAttribute(.kern, in: whole) { value, run, _ in
            if (value as? CGFloat ?? 0) != 0 { kerned.append(contentsOf: run.location..<NSMaxRange(run)) }
        }
        let run = try #require(code.count == 1 ? code.first : nil)
        #expect(kerned == [run.location - 1, NSMaxRange(run) - 1])
    }

    // MARK: Dropping blocks

    /// The handle's drag of the blocks `first` to `last`, as `startDrag` begins it.
    @MainActor static func drag(_ controller: EditorController, _ model: EditorModel, _ first: BlockAt, _ last: BlockAt) {
        model.dragging = (controller.file, first, last, model.markdown(controller.file, first: first, last: last))
        controller.dragSince = model.replacements(controller.file)
    }

    /// Drops the drag on the lower half of `target`'s block, then ends the drag's session as
    /// the handle does: a task that clears the drag, queued after the drop's own.
    @MainActor static func drop(_ controller: EditorController, _ model: EditorModel, after target: BlockAt) throws -> Bool {
        let frame = try #require(controller.drawnIndex(for: target).flatMap { controller.blockFrame($0) })
        let drag = try #require(model.dragging)
        let point = controller.textView.convert(CGPoint(x: frame.midX, y: frame.maxY - 2), to: nil)
        let dropped = controller.textView.performDragOperation(StubDrop(drag.markdown, at: point))
        Task { @MainActor in model.dragging = nil }
        return dropped
    }

    /// A drop while the open block's typing is still being written back moves the blocks:
    /// the drag's blocks are taken as it lands, not after the write-back, by which time the
    /// drag's session has ended and cleared them.
    @Test @MainActor func aDropWhileTheOpenBlockIsWrittenBackMovesTheBlocks() async throws {
        let app = Self.app(document: "# Title\n\nOne.\n\nTwo.\n\nThree.", notes: "")
        let (model, controller, window) = await Self.laidOut(app, .document)
        defer { window.close() }
        let title = try #require(model.placed(.document).first { $0.block.src == "# Title" }).at
        let three = try #require(model.placed(.document).first { $0.block.src == "Three." }).at
        let one = try await Self.open(controller, model, at: "One.")
        controller.textView.insertText(" Typed.", replacementRange: NSRange(location: NSMaxRange(one), length: 0))
        controller.flushEditor()
        #expect(model.saver(.document).isDirty)

        Self.drag(controller, model, three, three)
        #expect(try Self.drop(controller, model, after: title))
        try await Self.wait { model.editing == nil && model.text(.document).hasPrefix("# Title\n\nThree.") }

        #expect(model.text(.document) == "# Title\n\nThree.\n\nOne. Typed.\n\nTwo.")
        #expect(model.dragging == nil)
        #expect(model.canUndo)
    }

    /// A drop after the server's copy replaced the file since the drag began is dropped with
    /// the note: its blocks were read from the text before.
    @Test @MainActor func aDropAfterTheCopyWasReplacedIsDropped() async throws {
        let serving = Locked("# Title\n\nOne.\n\nTwo.")
        let app = Self.app(document: "", notes: "", serving: serving)
        let (model, controller, window) = await Self.laidOut(app, .document)
        defer { window.close() }
        let title = try #require(model.placed(.document).first { $0.block.src == "# Title" }).at
        let two = try #require(model.placed(.document).first { $0.block.src == "Two." }).at
        Self.drag(controller, model, two, two)

        serving.withLock { $0 = "# Title\n\nZero.\n\nOne.\n\nTwo." }
        await model.reload()
        try #require(model.text(.document) == "# Title\n\nZero.\n\nOne.\n\nTwo.")
        EditorScreenTests.update(controller, model)
        #expect(try Self.drop(controller, model, after: title))
        try await Self.wait { model.status != nil }

        #expect(model.text(.document) == "# Title\n\nZero.\n\nOne.\n\nTwo.")
        #expect(model.status?.text == String(localized: "editor.status.changed_underneath", table: "Core"))
        #expect(model.dragging == nil)
        #expect(!model.canUndo)
    }
}

/// A drop of `text` at a point of a window, as AppKit hands one to the view under it; its
/// pasteboard is its own.
@MainActor
final class StubDrop: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("EmaPaperTests.\(UUID().uuidString)"))
    let draggingLocation: NSPoint

    init(_ text: String, at point: NSPoint) {
        draggingLocation = point
        draggingPasteboard.clearContents()
        draggingPasteboard.setString(text, forType: .string)
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
