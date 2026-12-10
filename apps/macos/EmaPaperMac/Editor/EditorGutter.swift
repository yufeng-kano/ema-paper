import AppKit

/// The controls beside the text, never in it (docs/web.md § Editing, *The block handle and
/// its menu*; § Outline, collapse and the way back, *Collapsing a section*; § Notes,
/// *Backlink markers*): the handle of the block under the pointer, a heading's chevron while
/// hovered or collapsed, and the backlink marker of a block quoted in the notes. They are
/// views over the text view, placed from the layout's fragments, so find and copy never see
/// them.
@MainActor
final class EditorGutter {
    weak var controller: EditorController?
    private(set) var hovered: Int?
    private var handle: GutterButton?
    private var pool: [GutterButton] = []

    /// The block under the pointer, whose handle shows.
    func hover(_ point: CGPoint?) {
        let index = point.flatMap { controller?.segmentIndex(atY: $0.y) }
        guard index != hovered else { return }
        hovered = index
        refresh()
    }

    /// The control's 24 pt square, 4 pt from the text.
    static let size: CGFloat = 24

    func refresh() {
        guard let controller else { return }
        let textView = controller.textView
        let model = controller.model
        let left = textView.textContainerOrigin.x
        let roomForTwo = left >= 4 + 2 * Self.size + 8
        var used = 0
        func button(_ symbol: String, _ label: String, at origin: CGPoint, tint: Bool = false, action: @escaping @MainActor (GutterButton) -> Void) -> GutterButton {
            let control: GutterButton
            if used < pool.count {
                control = pool[used]
            } else {
                control = GutterButton()
                pool.append(control)
                textView.addSubview(control)
            }
            used += 1
            control.configure(symbol: symbol, label: label, tint: tint)
            control.frame = CGRect(origin: origin, size: CGSize(width: Self.size, height: Self.size))
            control.onClick = action
            control.onDrag = nil
            control.isHidden = false
            return control
        }
        let visible = textView.visibleRect
        let segments = controller.segments
        if !segments.isEmpty, let lower = controller.segmentIndex(atY: visible.minY), let upper = controller.segmentIndex(atY: visible.maxY) {
            for index in lower...upper {
                guard let at = segments[index].at, let block = segments[index].block else { continue }
                let isHovered = index == hovered
                let isSelected = controller.inputs.selection.contains(at)
                let isHeading = controller.file == .document && block.isHeading && model.slug(at: at) != nil
                let showsHandle = controller.inputs.isEditable && (isHovered || isSelected)
                let collapsed = isHeading && model.isCollapsed(at)
                let showsChevron = isHeading && (collapsed || (isHovered && (roomForTwo || !showsHandle)))
                let marked = controller.file == .document && model.markers[at] != nil
                guard showsHandle || showsChevron || marked, let lines = controller.lineCenters(index) else { continue }
                let y = (lines.first - Self.size / 2).rounded()
                var x = left - 4 - Self.size
                if showsChevron {
                    let label = String(localized: collapsed ? "editor.fold.expand" : "editor.fold.collapse")
                    _ = button(collapsed ? "chevron.right" : "chevron.down", label, at: CGPoint(x: x, y: y)) { _ in
                        model.toggleFold(at)
                    }
                    x -= roomForTwo ? Self.size + 4 : 0
                }
                if showsHandle, !(showsChevron && !roomForTwo) {
                    let control = button("grip.vertical", String(localized: "editor.menu.handle"), at: CGPoint(x: x, y: y)) { [weak controller] control in
                        guard let controller else { return }
                        let menu = controller.blockMenu(at)
                        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: control.bounds.maxY + 4), in: control)
                    }
                    control.onDrag = { [weak controller] control, event in
                        controller?.startDrag(at, from: control, event: event)
                    }
                }
                if marked {
                    _ = button("quote.bubble", String(localized: "editor.menu.see_excerpt"), at: CGPoint(x: left + controller.columnWidth + 4, y: (lines.last - Self.size / 2).rounded()), tint: true) { _ in
                        model.showExcerpt(for: at)
                        controller.hooks.showNotes()
                    }
                }
            }
        }
        for control in pool[used...] {
            control.isHidden = true
        }
    }
}

/// A 24 pt control in the gutter: its glyph faint, filled when hovered; a press runs it, a
/// drag hands the drag on (the handle's).
@MainActor
final class GutterButton: NSView, NSDraggingSource {
    var onClick: (@MainActor (GutterButton) -> Void)?
    var onDrag: (@MainActor (GutterButton, NSEvent) -> Void)?
    private let image = NSImageView()
    private var isHovered = false {
        didSet { needsDisplay = true }
    }
    private var area: NSTrackingArea?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        image.imageScaling = .scaleNone
        addSubview(image)
    }

    required init?(coder: NSCoder) {
        fatalError("not coded")
    }

    func configure(symbol: String, label: String, tint: Bool) {
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .medium))
        image.contentTintColor = tint ? .controlAccentColor : .tertiaryLabelColor
        setAccessibilityLabel(label)
        setAccessibilityRole(.button)
        toolTip = label
    }

    override func layout() {
        super.layout()
        image.frame = bounds
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered else { return }
        NSColor.quaternaryLabelColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: onDrag == nil ? .arrow : .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                onClick?(self)
                return
            }
            let moved = hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y)
            if moved > 3, let onDrag {
                onDrag(self, event)
                return
            }
        }
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.move, .copy]
    }

    /// A drag that landed nowhere carries no blocks any more. Taken after the drop's own
    /// task, which reads the blocks first.
    nonisolated func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        MainActor.assumeIsolated {
            let model = (superview as? EditorTextView)?.controller?.model
            Task { @MainActor in model?.dragging = nil }
        }
    }
}

extension EditorController {
    var columnWidth: CGFloat {
        textView.textContainer?.size.width ?? 0
    }

    /// The segment at a height of the text view.
    func segmentIndex(atY y: CGFloat) -> Int? {
        let origin = textView.textContainerOrigin
        guard let fragment = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: max(0, y - origin.y))) else {
            return segments.isEmpty ? nil : (y < origin.y ? 0 : segments.count - 1)
        }
        return segmentIndex(at: offset(fragment.rangeInElement.location))
    }

    /// The middle of a segment's first and last line, where the gutter's controls centre.
    func lineCenters(_ index: Int) -> (first: CGFloat, last: CGFloat)? {
        let range = range(ofSegment: index)
        guard let textRange = textRange(NSRange(location: range.location, length: max(1, range.length))) else { return nil }
        let origin = textView.textContainerOrigin
        var first: CGFloat?
        var last: CGFloat = 0
        layoutManager.enumerateTextLayoutFragments(from: textRange.location, options: [.ensuresLayout]) { fragment in
            guard fragment.rangeInElement.location.compare(textRange.endLocation) == .orderedAscending else { return false }
            let frame = fragment.layoutFragmentFrame
            for line in fragment.textLineFragments {
                let bounds = line.typographicBounds
                // A tall line keeps its glyphs at its foot: the centre of a 24 pt glyph box
                // there, or of a box's top while it is a box.
                let glyphs = min(bounds.height, 22)
                let center = origin.y + frame.minY + bounds.maxY - glyphs / 2
                if first == nil {
                    first = bounds.height > 60 ? origin.y + frame.minY + bounds.minY + 16 : center
                }
                last = bounds.height > 60 ? origin.y + frame.minY + bounds.maxY - 16 : center
            }
            return true
        }
        return first.map { ($0, last) }
    }

    // MARK: Dragging blocks

    /// A drag of a block's handle carries the blocks' markdown as text, so a drop on another
    /// app or the composer pastes it (docs/ios-editor.md § Editing, *Moving*).
    func startDrag(_ at: BlockAt, from control: GutterButton, event: NSEvent) {
        let run: (first: BlockAt, last: BlockAt)
        if let selection = model.selection, selection.file == file, selection.first <= at, at <= selection.last {
            run = (selection.first, selection.last)
        } else {
            run = (at, at)
        }
        let markdown = model.markdown(file, first: run.first, last: run.last)
        model.dragging = (file, run.first, run.last, markdown)
        let item = NSDraggingItem(pasteboardWriter: markdown as NSString)
        let image = NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: nil) ?? NSImage()
        item.setDraggingFrame(control.bounds, contents: image)
        control.beginDraggingSession(with: [item], event: event, source: control)
    }

    /// Where a drag over the text would land: the block under it and which half.
    func dropTarget(at point: CGPoint) -> (at: BlockAt?, after: Bool, line: CGFloat)? {
        guard let index = segmentIndex(atY: point.y) else { return (nil, false, textView.textContainerOrigin.y) }
        guard let at = segments[index].at, let frame = blockFrame(index) else { return nil }
        let after = point.y > frame.midY
        return (at, after, after ? frame.maxY + type.gap / 2 : frame.minY - type.gap / 2)
    }
}
