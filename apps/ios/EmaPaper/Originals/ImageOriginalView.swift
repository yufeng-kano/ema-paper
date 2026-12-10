import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The image pane: the picture in its zoom view once decoded, or the sheet for a file the
/// system cannot draw (docs/ios-originals.md § The image view).
struct ImageOriginalView: View {
    let file: URL
    let name: String
    let controller: OriginalController
    let export: () -> Void
    let quickLook: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                ImageZoomRepresentable(
                    image: image, file: file, name: name, compact: sizeClass == .compact,
                    controller: controller,
                    zoomRequest: controller.zoomRequest,
                    pendingReveal: controller.pendingReveal,
                    activeRevealID: controller.activeReveal?.id
                )
                .ignoresSafeArea(edges: .bottom)
                .contextMenu {
                    Button("action.copy", systemImage: "doc.on.doc") { UIPasteboard.general.image = image }
                    ShareLink(item: file) { Label("action.share", systemImage: "square.and.arrow.up") }
                    Button("originals.export", systemImage: "square.and.arrow.down", action: export)
                    Divider()
                    Button("originals.zoom.fit_window", systemImage: "arrow.down.right.and.arrow.up.left") { controller.zoomToFit() }
                    Button("originals.zoom.actual_size", systemImage: "1.magnifyingglass") { controller.zoomToActualSize() }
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
            image = nil
            failed = false
            let decoded = await ImageDecoder.load(file)
            guard !Task.isCancelled else { return }
            image = decoded
            failed = decoded == nil
            controller.pixelSize = decoded.map(ImageDecoder.pixelSize)
        }
    }
}

/// A spinner that shows once the wait has taken 0.4 s.
struct DelayedSpinner: View {
    @State private var shows = false

    var body: some View {
        ProgressView()
            .opacity(shows ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                shows = true
            }
            .accessibilityLabel(Text("originals.opening"))
    }
}

/// Decodes a picture off the main actor: a GIF's frames as an animated image within a
/// budget, anything else turned upright by its orientation and decoded for display.
enum ImageDecoder {
    static let maxFrames = 300
    static let maxAnimatedPixels = 100_000_000

    static func load(_ file: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { decode(file) }.value
    }

    nonisolated static func decode(_ file: URL) -> UIImage? {
        if let source = CGImageSourceCreateWithURL(file as CFURL, nil),
           CGImageSourceGetType(source) as String? == UTType.gif.identifier,
           CGImageSourceGetCount(source) > 1,
           let animated = animated(source) {
            return animated
        }
        guard let image = UIImage(contentsOfFile: file.path(percentEncoded: false)) else {
            return nil
        }
        return image.preparingForDisplay() ?? image
    }

    /// Past the frame or pixel budget, nil: the first frame shows instead.
    nonisolated static func animated(_ source: CGImageSource) -> UIImage? {
        let count = CGImageSourceGetCount(source)
        guard count <= maxFrames else { return nil }
        var frames: [UIImage] = []
        var duration = 0.0
        var pixels = 0
        for index in 0..<count {
            guard let frame = CGImageSourceCreateImageAtIndex(source, index, nil) else { return nil }
            pixels += frame.width * frame.height
            guard pixels <= maxAnimatedPixels else { return nil }
            frames.append(UIImage(cgImage: frame))
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            // Browsers draw a delay under 11 ms as 100 ms.
            duration += delay < 0.011 ? 0.1 : delay
        }
        return UIImage.animatedImage(with: frames, duration: duration)
    }

    /// The picture's size in pixels, upright.
    static func pixelSize(_ image: UIImage) -> CGSize {
        CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    static func hasAlpha(_ image: UIImage) -> Bool {
        guard let info = (image.images?.first ?? image).cgImage?.alphaInfo else { return false }
        return [.first, .last, .premultipliedFirst, .premultipliedLast].contains(info)
    }
}

/// The picture in a scroll view: fit to window, the ladder, the double tap, the
/// checkerboard, the jump's outline and the drag out (docs/ios-originals.md § The image view).
final class ImageZoomView: UIScrollView, UIScrollViewDelegate, UIDragInteractionDelegate {
    let imageView = UIImageView()
    private let checker = UIView()
    private let outline = UIView()
    private var dragOut: UIDragInteraction!
    var compact = false {
        didSet { if compact != oldValue { lastBoundsSize = .zero; setNeedsLayout() } }
    }
    var file: URL?
    var suggestedName: String?
    /// Hears the zoom and whether it is fit to window.
    var onZoom: ((Double, Bool) -> Void)?
    private(set) var isFit = true
    private var pixelSize: CGSize = .zero
    private var lastBoundsSize: CGSize = .zero
    /// A box waiting for the first layout.
    private var pendingBox: [Int]?

    init() {
        super.init(frame: .zero)
        delegate = self
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .secondarySystemBackground
        bouncesZoom = true
        decelerationRate = .fast
        checker.backgroundColor = UIColor(patternImage: Self.checkerTile)
        checker.isUserInteractionEnabled = false
        addSubview(checker)
        imageView.isUserInteractionEnabled = true
        imageView.accessibilityIgnoresInvertColors = true
        addSubview(imageView)
        outline.isUserInteractionEnabled = false
        outline.isHidden = true
        outline.layer.borderColor = tintColor.cgColor
        imageView.addSubview(outline)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        dragOut = UIDragInteraction(delegate: self)
        dragOut.isEnabled = true
        imageView.addInteraction(dragOut)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setImage(_ image: UIImage) {
        zoomScale = 1
        imageView.image = image
        pixelSize = ImageDecoder.pixelSize(image)
        imageView.frame = CGRect(origin: .zero, size: pixelSize)
        contentSize = pixelSize
        checker.isHidden = !ImageDecoder.hasAlpha(image)
        isFit = true
        lastBoundsSize = .zero
        setNeedsLayout()
    }

    private var gutter: CGFloat { compact ? 0 : 16 }
    private var fit: Double { Zoom.fit(content: pixelSize, pane: bounds.size, gutter: gutter) }
    private var range: ClosedRange<Double> { compact ? Zoom.phoneRange(fit: fit) : Zoom.wideRange(fit: fit) }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard pixelSize != .zero, bounds.width > 0, bounds.height > 0 else { return }
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            let range = range
            minimumZoomScale = range.lowerBound
            maximumZoomScale = range.upperBound
            // Fit keeps fitting; a custom zoom keeps its scale inside the new range.
            zoomScale = isFit ? fit : min(max(Double(zoomScale), range.lowerBound), range.upperBound)
            recenter()
            report()
        }
        if let box = pendingBox {
            pendingBox = nil
            showOutline(box)
        }
    }

    /// Centres a box smaller than the pane, and leaves the gutter beyond a larger one's edges.
    private func recenter() {
        let content = imageView.frame.size
        let x = max(gutter, (bounds.width - content.width) / 2)
        let y = max(gutter, (bounds.height - content.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        checker.frame = imageView.frame
        outline.layer.borderWidth = 2 / max(zoomScale, 0.01)
        // While the picture is larger than the pane a drag pans it; once it fits, a drag
        // takes it out as its file.
        dragOut.isEnabled = content.width <= bounds.width + 0.5 && content.height <= bounds.height + 0.5
    }

    private func report() {
        let scale = Double(zoomScale), fit = isFit
        Task { @MainActor [weak self] in self?.onZoom?(scale, fit) }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        recenter()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        // A pinch down to the floor where the floor is fit is fit itself.
        isFit = Zoom.percent(Double(scale)) == Zoom.percent(fit)
        report()
    }

    // MARK: Zoom

    func apply(_ command: OriginalController.ZoomCommand) {
        guard pixelSize != .zero, bounds.width > 0 else { return }
        let rungs = compact ? Zoom.phoneRungs(fit: fit) : Zoom.rungs
        switch command {
        case .zoomIn: setZoom(Zoom.stepIn(from: Double(zoomScale), rungs: rungs, range: range))
        case .zoomOut: setZoom(Zoom.stepOut(from: Double(zoomScale), rungs: rungs, range: range))
        case .actualSize: setZoom(1)
        case .fit: fitToWindow(animated: false)
        case .scale(let scale): setZoom(scale)
        case .fitMultiple(let multiple): setZoom(multiple * fit)
        }
    }

    private func fitToWindow(animated: Bool) {
        isFit = true
        setZoomScale(fit, animated: animated)
        recenter()
        report()
    }

    /// A zoom about a point of the picture, the pane's centre by default.
    private func setZoom(_ scale: Double, about point: CGPoint? = nil, animated: Bool = false) {
        let range = range
        let target = min(max(scale, range.lowerBound), range.upperBound)
        if Zoom.percent(target) == Zoom.percent(fit), compact || target == range.lowerBound {
            fitToWindow(animated: animated)
            return
        }
        isFit = false
        let anchor = point ?? convert(CGPoint(x: bounds.midX, y: bounds.midY), to: imageView)
        let size = CGSize(width: bounds.width / CGFloat(target), height: bounds.height / CGFloat(target))
        zoom(to: CGRect(x: anchor.x - size.width / 2, y: anchor.y - size.height / 2, width: size.width, height: size.height), animated: animated)
        recenter()
        report()
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        let target = Zoom.doubleTap(scale: Double(zoomScale), fit: fit, isFit: isFit, phone: compact)
        if Zoom.percent(target) == Zoom.percent(fit) {
            fitToWindow(animated: true)
        } else {
            setZoom(target, about: gesture.location(in: imageView), animated: true)
        }
    }

    // MARK: The jump

    /// Outlines a box of the picture and centres it, at the zoom the view is at.
    func showOutline(_ box: [Int]) {
        guard bounds.width > 0, pixelSize != .zero else {
            pendingBox = box
            return
        }
        guard let rect = PageFrame.imageRect(box: box, size: pixelSize) else {
            hideOutline()
            return
        }
        outline.frame = rect
        outline.layer.borderWidth = 2 / max(zoomScale, 0.01)
        outline.layer.borderColor = tintColor.cgColor
        outline.isHidden = false
        if UIAccessibility.isReduceMotionEnabled {
            outline.backgroundColor = .clear
        } else {
            outline.backgroundColor = tintColor.withAlphaComponent(0.2)
            UIView.animate(withDuration: 0.7) { self.outline.backgroundColor = .clear }
        }
        let target = convert(rect, from: imageView)
        let inset = adjustedContentInset
        let maxX = max(-inset.left, contentSize.width - bounds.width + inset.right)
        let maxY = max(-inset.top, contentSize.height - bounds.height + inset.bottom)
        setContentOffset(CGPoint(
            x: min(max(target.midX - bounds.width / 2, -inset.left), maxX),
            y: min(max(target.midY - bounds.height / 2, -inset.top), maxY)
        ), animated: false)
    }

    func hideOutline() {
        pendingBox = nil
        outline.isHidden = true
    }

    // MARK: Dragging out

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
        guard let file, let provider = NSItemProvider(contentsOf: file) else { return [] }
        provider.suggestedName = suggestedName
        let item = UIDragItem(itemProvider: provider)
        item.localObject = file
        return [item]
    }

    /// Light squares of 16 pt, white and #e5e5ea, the same in both appearances.
    private static let checkerTile: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            UIColor(red: 0xe5 / 255, green: 0xe5 / 255, blue: 0xea / 255, alpha: 1).setFill()
            context.fill(CGRect(x: 16, y: 0, width: 16, height: 16))
            context.fill(CGRect(x: 0, y: 16, width: 16, height: 16))
        }
    }()
}

/// `ImageZoomView` in SwiftUI; the zoom and the jump come in as values.
struct ImageZoomRepresentable: UIViewRepresentable {
    let image: UIImage
    let file: URL
    let name: String
    let compact: Bool
    let controller: OriginalController
    let zoomRequest: OriginalController.ZoomRequest?
    let pendingReveal: OriginalController.Reveal?
    let activeRevealID: UUID?

    final class Coordinator {
        var appliedZoom: UUID?
        var landed: UUID?
        weak var image: UIImage?
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        // A request made before this view existed was for the one it replaces.
        coordinator.appliedZoom = zoomRequest?.id
        return coordinator
    }

    func makeUIView(context: Context) -> ImageZoomView {
        let view = ImageZoomView()
        view.compact = compact
        view.setImage(image)
        context.coordinator.image = image
        view.file = file
        view.suggestedName = name
        view.accessibilityLabel = name
        view.onZoom = { [controller] scale, fit in
            controller.zoomScale = scale
            controller.isFit = fit
        }
        return view
    }

    func updateUIView(_ view: ImageZoomView, context: Context) {
        let coordinator = context.coordinator
        view.compact = compact
        if coordinator.image !== image {
            coordinator.image = image
            view.setImage(image)
        }
        view.file = file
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
