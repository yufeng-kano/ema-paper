import AppKit
import PDFKit
import SwiftUI

/// PDFKit's view, taking the keys that scroll it by a pane (docs/ios-originals.md § The PDF
/// view, *Keyboard*): Space and Page Down a pane less 40 pt down, ⇧Space and Page Up up,
/// Home and End the first and the last page.
final class OriginalPDFView: PDFView {
    enum Key {
        case pageDown, pageUp, first, last
    }

    var onKey: ((Key) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty, let onKey else {
            super.keyDown(with: event)
            return
        }
        switch event.specialKey {
        case .pageDown: onKey(.pageDown)
        case .pageUp: onKey(.pageUp)
        case .home: onKey(.first)
        case .end: onKey(.last)
        default:
            if event.charactersIgnoringModifiers == " " {
                onKey(event.modifierFlags.contains(.shift) ? .pageUp : .pageDown)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    /// The scroll view PDFKit lays the pages in.
    var pageScrollView: NSScrollView? { documentView?.enclosingScrollView }
}

/// The PDF view and its thumbnails at the leading edge, 120 pt wide, shown at first on the
/// Mac (docs/ios-originals.md § The PDF view, *Thumbnails*).
final class PDFContainerView: NSView {
    let pdfView = OriginalPDFView()
    let thumbnails = PDFThumbnailView()
    private let divider = NSBox()
    var onLayout: (() -> Void)?
    private var thumbnailWidth: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        divider.boxType = .separator
        // A separator box hugs 1 pt high: as the leading line it must not set the height.
        divider.setContentHuggingPriority(.defaultLow, for: .vertical)
        divider.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        for view in [thumbnails, divider, pdfView] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        thumbnailWidth = thumbnails.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            thumbnails.leadingAnchor.constraint(equalTo: leadingAnchor),
            thumbnails.topAnchor.constraint(equalTo: topAnchor),
            thumbnails.bottomAnchor.constraint(equalTo: bottomAnchor),
            thumbnailWidth,
            divider.leadingAnchor.constraint(equalTo: thumbnails.trailingAnchor),
            divider.topAnchor.constraint(equalTo: topAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            pdfView.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        thumbnails.isHidden = true
        divider.isHidden = true
        thumbnails.pdfView = pdfView
        thumbnails.maximumNumberOfColumns = 1
        thumbnails.thumbnailSize = CGSize(width: 84, height: 108)
        // On the pages' own grey, apart by the hairline, with the page numbers at the
        // secondary size (docs/mac.md § Design).
        thumbnails.backgroundColor = .underPageBackgroundColor
        thumbnails.labelFont = .systemFont(ofSize: 11)
        overlayThumbnailScroller()
        NotificationCenter.default.addObserver(self, selector: #selector(preferredScrollerStyleChanged), name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The thumbnails' scroller overlays them, whatever *Show scroll bars* says: a legacy
    /// scroller's lane would take 17 pt of the 120 pt column, a few pages or many, and leave
    /// the thumbnails off its centre. The scroll view is PDFKit's own, a few levels down.
    private func overlayThumbnailScroller() {
        var views: [NSView] = [thumbnails]
        while let view = views.popLast() {
            if let scrollView = view as? NSScrollView {
                scrollView.scrollerStyle = .overlay
                return
            }
            views += view.subviews
        }
    }

    /// The scroll view takes the system's new style on this notification too, perhaps after
    /// this observer: the overlay is set again once it has. Internal for the tests, which call
    /// it rather than post the notification to every scroll view of the process.
    @objc func preferredScrollerStyleChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.overlayThumbnailScroller()
        }
    }

    var thumbnailsShown: Bool { !thumbnails.isHidden }

    func setThumbnails(_ shown: Bool) {
        guard thumbnails.isHidden == shown else { return }
        thumbnailWidth.constant = shown ? 120 : 0
        thumbnails.isHidden = !shown
        divider.isHidden = !shown
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Space and the page keys reach the PDF while it shows. It mounts when the download
        // ends, too: a field the reader is typing in meanwhile (the Agent's composer, the
        // find field) keeps the keys.
        if window != nil {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, !(window.firstResponder is NSText) else { return }
                window.makeFirstResponder(self.pdfView)
            }
        }
    }
}

/// A `PDFDocument` in PDFKit's view: one column that scrolls continuously, the zoom, the
/// jump's landing and outline, find's highlights, links and the page keys
/// (docs/ios-originals.md § The PDF view, § The jump from the document).
struct PDFKitView: NSViewRepresentable {
    let document: PDFDocument
    let controller: OriginalController
    let showsThumbnails: Bool
    /// What changes here comes in as values, so SwiftUI updates the view when they change.
    let zoomRequest: OriginalController.ZoomRequest?
    let pendingReveal: OriginalController.Reveal?
    let pageRequest: OriginalController.PageRequest?
    let activeRevealID: UUID?
    let findStep: Int
    let findHitCount: Int
    let onPage: (_ current: Int, _ total: Int) -> Void
    let onScroll: () -> Void
    let openLink: (URL) -> Void

    /// The gap between pages, and under the pane's top after a jump to a page.
    static let gap: CGFloat = 16

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> PDFContainerView {
        let container = PDFContainerView()
        let view = container.pdfView
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: Self.gap / 2, left: Self.gap, bottom: Self.gap / 2, right: Self.gap)
        view.backgroundColor = .underPageBackgroundColor
        view.delegate = context.coordinator
        view.document = document
        context.coordinator.attach(container)
        return container
    }

    func updateNSView(_ container: PDFContainerView, context: Context) {
        context.coordinator.parent = self
        container.setThumbnails(showsThumbnails)
        context.coordinator.update()
    }

    static func dismantleNSView(_ container: PDFContainerView, coordinator: Coordinator) {
        coordinator.detach()
    }

    /// Fills what it is offered. Left to AppKit, the container fitted the divider's 1 pt: the
    /// pages were a line across the pane.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PDFContainerView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency PDFViewDelegate {
        var parent: PDFKitView
        private weak var container: PDFContainerView?
        private var appliedZoom: UUID?
        private var landed: UUID?
        private var appliedPage: UUID?
        private var appliedFindStep = -1
        private var appliedFindHits = -1
        private var hasOpened = false
        private var outline: (annotation: PDFAnnotation, page: PDFPage)?
        private var observesScrolling = false
        /// Until this moment a scroll is the app's own, and does not drop the jump.
        private var ownScrollUntil = Date.distantPast

        init(parent: PDFKitView) {
            self.parent = parent
            // A request made before this view existed was for the one it replaces.
            appliedZoom = parent.zoomRequest?.id
            appliedPage = parent.pageRequest?.id
        }

        private var view: OriginalPDFView? { container?.pdfView }
        private var controller: OriginalController { parent.controller }

        func attach(_ container: PDFContainerView) {
            self.container = container
            container.onLayout = { [weak self] in self?.laidOut() }
            container.pdfView.onKey = { [weak self] key in self?.key(key) }
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: container.pdfView)
            center.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: container.pdfView)
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            if let view, let page = view.currentPage, let document = view.document {
                controller.lastPageIndex = document.index(for: page)
                controller.lastScale = view.scaleFactor
                controller.lastWasFit = view.autoScales
            }
            removeOutline()
            view?.highlightedSelections = nil
            // The pill and the outline go with the view, once SwiftUI's update is done.
            let controller = controller
            Task { @MainActor in controller.dismissReveal() }
        }

        // MARK: Layout and opening

        private func laidOut() {
            guard let view, view.bounds.width > 0, view.bounds.height > 0, view.document != nil else { return }
            updateRange()
            if !hasOpened {
                hasOpened = true
                open()
            }
            observeScrolling()
            update()
        }

        /// The opening zoom — 100% when the page fits the width, else fit width — or the page
        /// and zoom a switch of view left.
        private func open() {
            guard let view, let document = view.document else { return }
            if let scale = controller.lastScale, !controller.lastWasFit {
                view.autoScales = false
                view.scaleFactor = scale
            } else if controller.lastScale != nil {
                view.autoScales = true
            } else if view.scaleFactorForSizeToFit >= 1 {
                view.autoScales = false
                view.scaleFactor = 1
            } else {
                view.autoScales = true
            }
            if controller.pendingReveal == nil, let index = controller.lastPageIndex, let page = document.page(at: min(index, document.pageCount - 1)) {
                view.layoutDocumentView()
                scrollToTop(of: page)
            }
            reportPage()
            scaleChanged()
        }

        /// The smaller of fit and 25% to 500%.
        private func updateRange() {
            guard let view else { return }
            let fit = view.scaleFactorForSizeToFit
            guard fit > 0 else { return }
            let range = Zoom.wideRange(fit: fit)
            view.minScaleFactor = range.lowerBound
            view.maxScaleFactor = range.upperBound
        }

        private func observeScrolling() {
            guard !observesScrolling, let clip = view?.pageScrollView?.contentView else { return }
            observesScrolling = true
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
        }

        // MARK: What SwiftUI asks for

        func update() {
            guard let view, let document = view.document, !document.isLocked, view.bounds.width > 0, hasOpened else { return }
            if let request = parent.zoomRequest, request.id != appliedZoom {
                appliedZoom = request.id
                zoom(request.command)
            }
            if let request = parent.pageRequest, request.id != appliedPage {
                appliedPage = request.id
                if let page = document.page(at: min(max(request.index, 0), document.pageCount - 1)) {
                    scrollToTop(of: page)
                }
            }
            if let reveal = parent.pendingReveal, reveal.id != landed {
                landed = reveal.id
                land(reveal)
            } else if parent.activeRevealID == nil, outline != nil {
                removeOutline()
            }
            if parent.findStep != appliedFindStep || parent.findHitCount != appliedFindHits {
                let stepped = parent.findStep != appliedFindStep
                appliedFindStep = parent.findStep
                appliedFindHits = parent.findHitCount
                highlightHits(scrollingToCurrent: stepped)
            }
        }

        // MARK: Zoom

        private func zoom(_ command: OriginalController.ZoomCommand) {
            guard let view else { return }
            let range = Zoom.wideRange(fit: view.scaleFactorForSizeToFit)
            let current = Double(view.scaleFactor)
            func set(_ scale: Double) {
                view.autoScales = false
                view.scaleFactor = min(max(scale, range.lowerBound), range.upperBound)
            }
            switch command {
            case .zoomIn: set(Zoom.stepIn(from: current, rungs: Zoom.rungs, range: range))
            case .zoomOut: set(Zoom.stepOut(from: current, rungs: Zoom.rungs, range: range))
            case .actualSize: set(1)
            case .fit: view.autoScales = true
            case .scale(let scale): set(scale)
            case .fitMultiple(let multiple): set(multiple * Double(view.scaleFactorForSizeToFit))
            }
            scaleChanged()
        }

        /// Reported after the update that caused it, never during it.
        @objc private func scaleChanged() {
            guard let view else { return }
            let scale = Double(view.scaleFactor), fit = view.autoScales
            Task { @MainActor [weak self] in
                self?.controller.zoomScale = scale
                self?.controller.isFit = fit
            }
        }

        // MARK: Pages and scrolling

        @objc private func pageChanged() {
            reportPage()
        }

        private func reportPage() {
            guard let view, let document = view.document, let page = view.currentPage else { return }
            let current = document.index(for: page) + 1, total = document.pageCount
            Task { @MainActor [weak self] in self?.parent.onPage(current, total) }
        }

        @objc private func scrolled() {
            Task { @MainActor [weak self] in self?.parent.onScroll() }
            guard Date() > ownScrollUntil, let outline, let clip = view?.pageScrollView?.contentView,
                  let page = clipRect(outline.page.bounds(for: view?.displayBox ?? .cropBox), on: outline.page)
            else { return }
            // The jump goes once its page is more than a pane's height out of view.
            let visible = clip.bounds
            if page.maxY < visible.minY - visible.height || page.minY > visible.maxY + visible.height {
                removeOutline()
                controller.dismissReveal()
            }
        }

        private func key(_ key: OriginalPDFView.Key) {
            guard let view, let document = view.document else { return }
            switch key {
            case .pageDown, .pageUp:
                guard let scroll = view.pageScrollView else {
                    key == .pageDown ? view.goToNextPage(nil) : view.goToPreviousPage(nil)
                    return
                }
                let clip = scroll.contentView
                let step = max(clip.bounds.height - 40 / max(scroll.magnification, 0.01), 1)
                // Down the screen is up the clip view's y unless it is flipped.
                let down = (key == .pageDown) == clip.isFlipped ? step : -step
                setOrigin(CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + down))
            case .first:
                if let page = document.page(at: 0) { view.go(to: page) }
            case .last:
                if let page = document.page(at: document.pageCount - 1) { view.go(to: page) }
            }
        }

        /// A rectangle of a page in the clip view's coordinates, where its bounds are the
        /// part of the pages on screen.
        private func clipRect(_ rect: CGRect, on page: PDFPage) -> CGRect? {
            guard let view, let clip = view.pageScrollView?.contentView else { return nil }
            return clip.convert(view.convert(rect, from: page), from: view)
        }

        /// Scrolls the clip view to `origin`, kept inside the pages.
        private func setOrigin(_ origin: CGPoint) {
            guard let scroll = view?.pageScrollView, let documentView = scroll.documentView else { return }
            let clip = scroll.contentView
            let size = clip.bounds.size
            let frame = documentView.frame
            let clamped = CGPoint(
                x: min(max(origin.x, frame.minX), max(frame.minX, frame.maxX - size.width)),
                y: min(max(origin.y, frame.minY), max(frame.minY, frame.maxY - size.height))
            )
            clip.scroll(to: clamped)
            scroll.reflectScrolledClipView(clip)
        }

        /// Where a rectangle of the clip view lands in the pane.
        private enum Landing {
            /// Its top `gap` points under the pane's top, the sideways offset kept.
            case top
            /// Its centre at the pane's centre.
            case center
            /// Its centre a third of the way down, and sideways to it.
            case third
        }

        /// `keepsSideways` keeps the sideways offset whatever the landing.
        private func show(_ rect: CGRect, _ landing: Landing, keepsSideways: Bool = false) {
            guard let scroll = view?.pageScrollView else { return }
            let clip = scroll.contentView
            let size = clip.bounds.size
            let gap = PDFKitView.gap / max(scroll.magnification, 0.01)
            let x = landing == .top || keepsSideways ? clip.bounds.minX : rect.midX - size.width / 2
            // In a flipped clip view y runs down the screen, else up it.
            let y: CGFloat = switch (landing, clip.isFlipped) {
            case (.top, true): rect.minY - gap
            case (.top, false): rect.maxY + gap - size.height
            case (.center, _): rect.midY - size.height / 2
            case (.third, true): rect.midY - size.height / 3
            case (.third, false): rect.midY - size.height * 2 / 3
            }
            setOrigin(CGPoint(x: x, y: y))
        }

        /// Puts a page's top one gap under the pane's top, keeping the sideways offset.
        func scrollToTop(of page: PDFPage) {
            guard let view else { return }
            guard let rect = clipRect(page.bounds(for: view.displayBox), on: page) else {
                view.go(to: page)
                return
            }
            show(rect, .top)
        }

        // MARK: The jump

        private func land(_ reveal: OriginalController.Reveal) {
            guard let view, let document = view.document, document.pageCount > 0 else { return }
            let index = min(max(reveal.page, 1), document.pageCount) - 1
            guard let page = document.page(at: index) else { return }
            removeOutline()
            view.layoutDocumentView()
            ownScrollUntil = Date().addingTimeInterval(0.5)
            if let rect = PageFrame.pageRect(
                box: reveal.box, cropBox: page.bounds(for: .cropBox), mediaBox: page.bounds(for: .mediaBox), rotation: page.rotation
            ) {
                addOutline(rect, on: page)
                if let shown = clipRect(rect, on: page) {
                    show(shown, .center)
                } else {
                    view.go(to: rect, on: page)
                }
            } else {
                scrollToTop(of: page)
            }
            controller.revealLanded(reveal)
        }

        /// A 2 pt accent border with a wash that goes after 0.7 s (none under Reduce Motion),
        /// added to the page in memory alone: the file exported is the bytes downloaded.
        private func addOutline(_ rect: CGRect, on page: PDFPage) {
            let annotation = PDFAnnotation(bounds: rect.insetBy(dx: -2, dy: -2), forType: .square, withProperties: nil)
            let border = PDFBorder()
            border.lineWidth = 2
            annotation.border = border
            annotation.color = .controlAccentColor
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if !reduceMotion {
                annotation.interiorColor = NSColor.controlAccentColor.withAlphaComponent(0.2)
            }
            page.addAnnotation(annotation)
            outline = (annotation, page)
            guard !reduceMotion else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, let outline = self.outline, outline.annotation === annotation else { return }
                annotation.interiorColor = nil
                self.view?.annotationsChanged(on: outline.page)
            }
        }

        private func removeOutline() {
            guard let outline else { return }
            outline.page.removeAnnotation(outline.annotation)
            self.outline = nil
        }

        // MARK: Find

        /// Every hit a wash of the accent, the current one stronger; scrolls to the current
        /// one when the reader stepped.
        private func highlightHits(scrollingToCurrent: Bool) {
            guard let view, let document = view.document else { return }
            let state = controller.find.state
            guard !state.hits.isEmpty else {
                view.highlightedSelections = nil
                return
            }
            var selections: [PDFSelection] = []
            var current: (selection: PDFSelection, page: PDFPage)?
            // Thousands of hits are counted; the first 2000 and the current one are painted.
            let painted = Set(state.hits.indices.prefix(2000)).union(state.current.map { [$0] } ?? [])
            for index in painted.sorted() {
                let hit = state.hits[index]
                guard let page = document.page(at: hit.page),
                      let selection = page.selection(for: NSRange(location: hit.location, length: hit.length))
                else { continue }
                let isCurrent = index == state.current
                selection.color = NSColor.controlAccentColor.withAlphaComponent(isCurrent ? 0.45 : 0.18)
                selections.append(selection)
                if isCurrent {
                    current = (selection, page)
                }
            }
            view.highlightedSelections = selections
            if scrollingToCurrent, let current {
                scroll(toHit: current.selection, on: current.page)
            }
        }

        /// A hit 48 pt clear of the pane's edges moves nothing; otherwise it goes a third of
        /// the way down, and sideways to it.
        private func scroll(toHit selection: PDFSelection, on page: PDFPage) {
            guard let view, let scroll = view.pageScrollView, let hit = clipRect(selection.bounds(for: page), on: page) else { return }
            let margin = 48 / max(scroll.magnification, 0.01)
            let clear = scroll.contentView.bounds.insetBy(dx: margin, dy: margin)
            guard !clear.contains(hit) else { return }
            show(hit, .third, keepsSideways: hit.minX >= clear.minX && hit.maxX <= clear.maxX)
        }

        // MARK: Links

        /// Web links alone, in the default browser: no other scheme is followed. An internal
        /// link is PDFKit's own and goes to its page.
        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            if url.scheme == "https" || url.scheme == "http" {
                parent.openLink(url)
            }
        }
    }
}
