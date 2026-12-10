import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The image pane: the picture in its zoom view once decoded, or the sheet for a file the
/// system cannot draw (docs/ios-originals.md § The image view).
struct ImageOriginalView: View {
    let file: URL
    let name: String
    let controller: OriginalController
    let export: () -> Void
    let quickLook: () -> Void
    @State private var decoded: (image: NSImage, picture: ImageDecoder.Picture)?
    @State private var failed = false

    var body: some View {
        Group {
            if let decoded {
                ImageZoomRepresentable(
                    image: decoded.image, picture: decoded.picture, file: file, name: name,
                    controller: controller,
                    zoomRequest: controller.zoomRequest,
                    pendingReveal: controller.pendingReveal,
                    activeRevealID: controller.activeReveal?.id
                )
                .contextMenu {
                    Button("action.copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([decoded.image])
                    }
                    ShareLink(item: file) { Text("originals.share") }
                    Button("originals.export", action: export)
                    Divider()
                    Button("originals.zoom.fit_window") { controller.zoomToFit() }
                    Button("originals.zoom.actual_size") { controller.zoomToActualSize() }
                }
                .overlay(alignment: .bottom) {
                    if let back = controller.back {
                        BackPill(label: back.label) { controller.goBack() }
                            .padding(.bottom, 20)
                    }
                }
                .onDisappear { controller.dismissReveal() }
            } else if failed {
                StateSheet(systemImage: "photo.badge.exclamationmark", title: Text("originals.image.failed"), message: Text("originals.image.failed.body")) {
                    Button("action.quick_look", action: quickLook).buttonStyle(.borderedProminent)
                    Button("originals.export", action: export)
                }
            } else {
                DelayedSpinner()
            }
        }
        .task(id: file) {
            decoded = nil
            failed = false
            let picture = await Task.detached(priority: .userInitiated) { ImageDecoder.decode(file) }.value
            guard !Task.isCancelled else { return }
            if let picture {
                // An animated GIF within the budget animates in the image view; anything else
                // is the upright bitmap at one pixel per point.
                let image = picture.isAnimated ? NSImage(contentsOf: file) : NSImage(cgImage: picture.cgImage, size: picture.pixelSize)
                decoded = image.map { ($0, picture) }
            }
            failed = decoded == nil
            controller.pixelSize = picture?.pixelSize
        }
    }
}

/// Decodes a picture off the main actor with ImageIO, which reads the pixels as they are: the
/// photo turned upright by its orientation, an animated GIF's frames counted against the
/// budget (300 frames, 100 million pixels), and nothing for a file it cannot read — an SVG
/// included, which Quick Look shows (docs/ios-originals.md § The image view).
enum ImageDecoder {
    static let maxFrames = 300
    static let maxAnimatedPixels = 100_000_000

    /// A decoded picture. `CGImage` is immutable, so it crosses from the decoding task.
    struct Picture: @unchecked Sendable {
        let cgImage: CGImage
        /// Its size in pixels, upright.
        let pixelSize: CGSize
        let hasAlpha: Bool
        /// A GIF of several frames within the budget: the file itself animates.
        let isAnimated: Bool
    }

    nonisolated static func decode(_ file: URL) -> Picture? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard width > 0, height > 0 else { return nil }
        let count = CGImageSourceGetCount(source)
        if CGImageSourceGetType(source) as String? == UTType.gif.identifier, count > 1, count <= maxFrames, width * height * count <= maxAnimatedPixels,
           let first = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return Picture(cgImage: first, pixelSize: CGSize(width: width, height: height), hasAlpha: hasAlpha(first), isAnimated: true)
        }
        // The thumbnail of the whole size, with the orientation applied: the picture upright.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return Picture(cgImage: image, pixelSize: CGSize(width: image.width, height: image.height), hasAlpha: hasAlpha(image), isAnimated: false)
    }

    nonisolated static func hasAlpha(_ image: CGImage) -> Bool {
        [.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo)
    }
}

/// Centres a picture smaller than the pane less its gutters, and leaves the gutter beyond
/// each edge of a larger one.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let documentView else { return rect }
        let frame = documentView.frame
        let gutter = ImageZoomView.gutter / max(enclosingScrollView?.magnification ?? 1, 0.01)
        rect.origin.x = rect.width >= frame.width + 2 * gutter
            ? frame.midX - rect.width / 2
            : min(max(proposedBounds.origin.x, frame.minX - gutter), frame.maxX + gutter - rect.width)
        rect.origin.y = rect.height >= frame.height + 2 * gutter
            ? frame.midY - rect.height / 2
            : min(max(proposedBounds.origin.y, frame.minY - gutter), frame.maxY + gutter - rect.height)
        return rect
    }
}

/// The light checkerboard behind a transparent picture: 16 pt squares of white and #e5e5ea
/// in both appearances, which do not grow with the zoom.
final class CheckerView: NSView {
    var magnification: CGFloat = 1 {
        didSet { if magnification != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // A view draws past its bounds unless it clips (macOS 14): the squares stay on the picture.
        let rect = dirtyRect.intersection(bounds)
        guard !rect.isEmpty else { return }
        NSColor.white.setFill()
        rect.fill()
        NSColor(red: 0xe5 / 255, green: 0xe5 / 255, blue: 0xea / 255, alpha: 1).setFill()
        let side = 16 / max(magnification, 0.01)
        let first = (column: Int(rect.minX / side), row: Int(rect.minY / side))
        let last = (column: Int(rect.maxX / side), row: Int(rect.maxY / side))
        for row in first.row...last.row {
            for column in first.column...last.column where (row + column) % 2 == 1 {
                CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side).intersection(rect).fill()
            }
        }
    }
}

/// The picture at one pixel per point: the checkerboard, the image, the jump's outline, and
/// the drag that pans a picture larger than the pane or takes a fitting one out as its file.
final class ImageCanvas: NSView, NSDraggingSource {
    let checker = CheckerView()
    let imageView = NSImageView()
    let outline = NSView()
    var file: URL?
    var suggestedName: String?
    private var lastDrag: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        for view in [checker, imageView, outline] {
            view.autoresizingMask = [.width, .height]
            view.frame = bounds
            addSubview(view)
        }
        imageView.imageScaling = .scaleAxesIndependently
        imageView.animates = true
        imageView.isEditable = false
        // The canvas handles the mouse: the image view would start a drag of its own.
        imageView.unregisterDraggedTypes()
        outline.autoresizingMask = []
        outline.wantsLayer = true
        outline.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    private var scrollView: NSScrollView? { enclosingScrollView }

    /// Whether the picture is larger than the pane: a drag pans it then.
    private var overflows: Bool {
        guard let scrollView else { return false }
        let visible = scrollView.contentView.bounds
        return frame.width > visible.width + 0.5 || frame.height > visible.height + 0.5
    }

    override func mouseDown(with event: NSEvent) {
        lastDrag = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = lastDrag else { return }
        if overflows, let scrollView {
            let point = event.locationInWindow
            let magnification = max(scrollView.magnification, 0.01)
            let clip = scrollView.contentView
            var origin = clip.bounds.origin
            origin.x -= (point.x - last.x) / magnification
            // The canvas is flipped and the window is not.
            origin.y += (point.y - last.y) / magnification
            clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin)
            scrollView.reflectScrolledClipView(clip)
            lastDrag = point
        } else if let named = namedCopy() {
            lastDrag = nil
            let item = NSDraggingItem(pasteboardWriter: named as NSURL)
            item.setDraggingFrame(bounds, contents: imageView.image)
            beginDraggingSession(with: [item], event: event, source: self)
        }
    }

    override func mouseUp(with event: NSEvent) {
        lastDrag = nil
    }

    /// The file under the document's name, in a folder of its own, for a drop in Finder.
    private func namedCopy() -> URL? {
        guard let file else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "drag-\(UUID().uuidString)")
        let named = folder.appending(path: suggestedName ?? file.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: named)
            return named
        } catch {
            return nil
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

/// The picture in a scroll view: fit to window, the ladder, the double click, pinch, the
/// checkerboard and the jump's outline (docs/ios-originals.md § The image view).
final class ImageZoomView: NSScrollView {
    static let gutter: CGFloat = 16
    let canvas = ImageCanvas()
    /// Hears the zoom and whether it is fit to window.
    var onZoom: ((Double, Bool) -> Void)?
    private(set) var isFit = true
    private var pixelSize: CGSize = .zero
    private var lastSize: CGSize = .zero
    /// A box waiting for the first layout.
    private var pendingBox: [Int]?

    init() {
        super.init(frame: .zero)
        contentView = CenteringClipView()
        documentView = canvas
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        backgroundColor = .underPageBackgroundColor
        let doubleClick = NSClickGestureRecognizer(target: self, action: #selector(doubleClicked(_:)))
        doubleClick.numberOfClicksRequired = 2
        addGestureRecognizer(doubleClick)
        NotificationCenter.default.addObserver(self, selector: #selector(endedLiveMagnify), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(liveMagnified), name: NSScrollView.willStartLiveMagnifyNotification, object: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setImage(_ image: NSImage, pixelSize: CGSize, hasAlpha: Bool) {
        magnification = 1
        canvas.imageView.image = image
        self.pixelSize = pixelSize
        canvas.frame = CGRect(origin: .zero, size: pixelSize)
        canvas.checker.isHidden = !hasAlpha
        isFit = true
        lastSize = .zero
        needsLayout = true
    }

    private var fit: Double { Zoom.fit(content: pixelSize, pane: contentSize, gutter: Self.gutter) }
    private var range: ClosedRange<Double> { Zoom.wideRange(fit: fit) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard pixelSize != .zero, contentSize.width > 0, contentSize.height > 0 else { return }
        if contentSize != lastSize {
            lastSize = contentSize
            let range = range
            minMagnification = range.lowerBound
            maxMagnification = range.upperBound
            // Fit keeps fitting; a custom zoom keeps its scale inside the new range.
            magnification = isFit ? fit : min(max(Double(magnification), range.lowerBound), range.upperBound)
            settle()
        }
        if let box = pendingBox {
            pendingBox = nil
            showOutline(box)
        }
    }

    /// After a zoom: the clip view constrained again, the outline's and the squares' widths
    /// kept at their screen size, and the zoom reported.
    private func settle() {
        let clip = contentView
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds).origin)
        reflectScrolledClipView(clip)
        canvas.checker.magnification = magnification
        canvas.outline.layer?.borderWidth = 2 / max(magnification, 0.01)
        let scale = Double(magnification), fit = isFit
        Task { @MainActor [weak self] in self?.onZoom?(scale, fit) }
    }

    @objc private func liveMagnified() {
        isFit = false
    }

    @objc private func endedLiveMagnify() {
        // A pinch down to the floor where the floor is fit is fit itself.
        isFit = Zoom.percent(Double(magnification)) == Zoom.percent(fit)
        settle()
    }

    // MARK: Zoom

    func apply(_ command: OriginalController.ZoomCommand) {
        guard pixelSize != .zero, contentSize.width > 0 else { return }
        switch command {
        case .zoomIn: setZoom(Zoom.stepIn(from: Double(magnification), rungs: Zoom.rungs, range: range))
        case .zoomOut: setZoom(Zoom.stepOut(from: Double(magnification), rungs: Zoom.rungs, range: range))
        case .actualSize: setZoom(1)
        case .fit: fitToWindow()
        case .scale(let scale): setZoom(scale)
        case .fitMultiple(let multiple): setZoom(multiple * fit)
        }
    }

    private func fitToWindow() {
        isFit = true
        magnification = fit
        settle()
    }

    /// A zoom about a point of the picture, the pane's centre by default.
    private func setZoom(_ scale: Double, about point: CGPoint? = nil) {
        let range = range
        let target = min(max(scale, range.lowerBound), range.upperBound)
        if Zoom.percent(target) == Zoom.percent(fit), target == range.lowerBound {
            fitToWindow()
            return
        }
        isFit = false
        let visible = contentView.bounds
        setMagnification(target, centeredAt: point ?? CGPoint(x: visible.midX, y: visible.midY))
        settle()
    }

    @objc private func doubleClicked(_ gesture: NSClickGestureRecognizer) {
        let target = Zoom.doubleTap(scale: Double(magnification), fit: fit, isFit: isFit, phone: false)
        if Zoom.percent(target) == Zoom.percent(fit) {
            fitToWindow()
        } else {
            setZoom(target, about: gesture.location(in: canvas))
        }
    }

    // MARK: The jump

    /// Outlines a box of the picture and centres it, at the zoom the view is at.
    func showOutline(_ box: [Int]) {
        guard contentSize.width > 0, pixelSize != .zero, lastSize != .zero else {
            pendingBox = box
            return
        }
        guard let rect = PageFrame.imageRect(box: box, size: pixelSize), let layer = canvas.outline.layer else {
            hideOutline()
            return
        }
        let outline = canvas.outline
        outline.frame = rect
        outline.isHidden = false
        layer.borderWidth = 2 / max(magnification, 0.01)
        layer.borderColor = NSColor.controlAccentColor.cgColor
        layer.backgroundColor = NSColor.clear.cgColor
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let wash = CABasicAnimation(keyPath: "backgroundColor")
            wash.fromValue = NSColor.controlAccentColor.withAlphaComponent(0.2).cgColor
            wash.toValue = NSColor.clear.cgColor
            wash.duration = 0.7
            layer.add(wash, forKey: "wash")
        }
        let clip = contentView
        let size = clip.bounds.size
        let origin = CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2)
        clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: origin, size: size)).origin)
        reflectScrolledClipView(clip)
    }

    func hideOutline() {
        pendingBox = nil
        canvas.outline.isHidden = true
    }

    var isOutlineShown: Bool { !canvas.outline.isHidden }
}

/// `ImageZoomView` in SwiftUI; the zoom and the jump come in as values.
struct ImageZoomRepresentable: NSViewRepresentable {
    let image: NSImage
    let picture: ImageDecoder.Picture
    let file: URL
    let name: String
    let controller: OriginalController
    let zoomRequest: OriginalController.ZoomRequest?
    let pendingReveal: OriginalController.Reveal?
    let activeRevealID: UUID?

    final class Coordinator {
        var appliedZoom: UUID?
        var landed: UUID?
        weak var image: NSImage?
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        // A request made before this view existed was for the one it replaces.
        coordinator.appliedZoom = zoomRequest?.id
        return coordinator
    }

    func makeNSView(context: Context) -> ImageZoomView {
        let view = ImageZoomView()
        view.setImage(image, pixelSize: picture.pixelSize, hasAlpha: picture.hasAlpha)
        context.coordinator.image = image
        view.canvas.file = file
        view.canvas.suggestedName = name
        view.setAccessibilityLabel(name)
        view.onZoom = { [controller] scale, fit in
            controller.zoomScale = scale
            controller.isFit = fit
        }
        return view
    }

    func updateNSView(_ view: ImageZoomView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.image !== image {
            coordinator.image = image
            view.setImage(image, pixelSize: picture.pixelSize, hasAlpha: picture.hasAlpha)
        }
        view.canvas.file = file
        if let request = zoomRequest, request.id != coordinator.appliedZoom {
            coordinator.appliedZoom = request.id
            view.apply(request.command)
        }
        if let reveal = pendingReveal, reveal.id != coordinator.landed {
            coordinator.landed = reveal.id
            view.showOutline(reveal.box)
            let controller = controller
            Task { @MainActor in controller.revealLanded(reveal) }
        } else if activeRevealID == nil {
            view.hideOutline()
        }
    }
}
