import AppKit

/// The text view a file is drawn in (docs/mac.md § Screens, *Document*): TextKit 2, the
/// decorations drawn under the text, a settled selection handed to the controller (which
/// opens the block under a caret), copy as markdown, the boxes' clicks and the pointer's
/// hover for the gutter.
@MainActor
final class EditorTextView: NSTextView, BlockBoxRouter {
    weak var controller: EditorController?
    private var hoverArea: NSTrackingArea?

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        controller?.drawDecorations(in: rect)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting {
            controller?.selectionSettled()
        }
    }

    /// The viewport is laid out here: the gutter's controls follow the fragments as laid out
    /// now, not as estimated before a picture came or the measure changed.
    override func layout() {
        super.layout()
        controller?.gutter.refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        controller?.appearanceChanged()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        controller?.appearanceChanged()
        controller?.didResize()
    }

    // MARK: Copy

    /// Copy hands back markdown (docs/ios-editor.md § Find and copy).
    override func copy(_ sender: Any?) {
        guard let controller, let markdown = controller.markdown(of: selectedRange()) else {
            super.copy(sender)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        controller?.gutter.hover(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        controller?.gutter.hover(nil)
    }

    override func scrollWheel(with event: NSEvent) {
        controller?.readerMoved()
        super.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        controller?.readerMoved()
        if let controller, controller.mouseDown(event, at: convert(event.locationInWindow, from: nil)) {
            return
        }
        super.mouseDown(with: event)
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        controller?.readerMoved()
        if let controller, controller.keyDown(event) {
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, let controller, controller.keyEquivalent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Dropping blocks

    /// A drag of this editor's own blocks lands on a block's upper or lower half; any other
    /// drop is the text view's own.
    private func isBlockDrag(_ info: any NSDraggingInfo) -> Bool {
        guard let dragging = controller?.model.dragging else { return false }
        return info.draggingPasteboard.string(forType: .string) == dragging.markdown
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        isBlockDrag(sender) ? draggingUpdated(sender) : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard isBlockDrag(sender), let controller else { return super.draggingUpdated(sender) }
        let target = controller.dropTarget(at: convert(sender.draggingLocation, from: nil))
        controller.editor.dropLine = target?.line
        needsDisplay = true
        return target == nil ? [] : .move
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        controller?.editor.dropLine = nil
        needsDisplay = true
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isBlockDrag(sender), let controller else { return super.performDragOperation(sender) }
        controller.editor.dropLine = nil
        needsDisplay = true
        guard let target = controller.dropTarget(at: convert(sender.draggingLocation, from: nil)), let text = sender.draggingPasteboard.string(forType: .string) else { return false }
        let ref = target.at.map { BlockRef(file: controller.file, at: $0) }
        let model = controller.model
        // The drag's blocks as it lands: the handle's session ends and clears them while the
        // action may still be writing the open block back.
        let drag = model.dragging
        // A move within the file acts on the blocks as they were when the drag began.
        let since = drag?.file == controller.file ? controller.dragSince : nil
        controller.act(since: since) {
            model.dragging = drag
            _ = await model.drop(text, on: ref, after: target.after)
        }
        return true
    }

    // MARK: Boxes

    func boxPressed(_ box: NSView) {
        controller?.boxPressed(box)
    }

    func boxMenu(_ box: NSView) -> NSMenu? {
        controller?.boxMenu(box)
    }
}
