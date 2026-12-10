import PDFKit
import SwiftUI
import UIKit

/// PDFKit's view, taking the keys that scroll it by a pane (docs/ios-originals.md § The PDF
/// view, *Keyboard*).
final class OriginalPDFView: PDFView {
    enum Key {
        case pageDown, pageUp, first, last
    }

    var onKey: ((Key) -> Void)?

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        func command(_ input: String, _ flags: UIKeyModifierFlags = [], _ action: Selector) -> UIKeyCommand {
            let command = UIKeyCommand(input: input, modifierFlags: flags, action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        return (super.keyCommands ?? []) + [
            command(" ", [], #selector(pageDown)),
            command(" ", .shift, #selector(pageUp)),
            command(UIKeyCommand.inputPageDown, [], #selector(pageDown)),
            command(UIKeyCommand.inputPageUp, [], #selector(pageUp)),
            command(UIKeyCommand.inputHome, [], #selector(first)),
            command(UIKeyCommand.inputEnd, [], #selector(last)),
        ]
    }

    @objc private func pageDown() { onKey?(.pageDown) }
    @objc private func pageUp() { onKey?(.pageUp) }
    @objc private func first() { onKey?(.first) }
    @objc private func last() { onKey?(.last) }

    /// The scroll view PDFKit lays the pages in: the document view's own, else the first
    /// one inside.
    var pageScrollView: UIScrollView? {
        if let scroll = documentView?.superview as? UIScrollView {
            return scroll
        }
        var queue: [UIView] = subviews
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let scroll = view as? UIScrollView {
                return scroll
            }
            queue += view.subviews
        }
        return nil
    }
}

/// The PDF view and, on an iPad and the Mac, its thumbnails at the leading edge.
final class PDFContainerView: UIView {
    let pdfView = OriginalPDFView()
    let thumbnails = PDFThumbnailView()
    var onLayout: (() -> Void)?
    private var thumbnailWidth: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        for view in [thumbnails, pdfView] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        thumbnailWidth = thumbnails.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            thumbnails.leadingAnchor.constraint(equalTo: leadingAnchor),
            thumbnails.topAnchor.constraint(equalTo: topAnchor),
            thumbnails.bottomAnchor.constraint(equalTo: bottomAnchor),
            thumbnailWidth,
            pdfView.leadingAnchor.constraint(equalTo: thumbnails.trailingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        thumbnails.isHidden = true
        thumbnails.pdfView = pdfView
        thumbnails.layoutMode = .vertical
        thumbnails.thumbnailSize = CGSize(width: 84, height: 108)
        thumbnails.backgroundColor = .systemGroupedBackground
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setThumbnails(_ shown: Bool) {
        guard thumbnails.isHidden == shown else { return }
        thumbnailWidth.constant = shown ? 120 : 0
        thumbnails.isHidden = !shown
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Space and the page keys reach the PDF while it shows.
        if window != nil {
            DispatchQueue.main.async { [weak self] in
                _ = self?.pdfView.becomeFirstResponder()
            }
        }
    }
}

/// A `PDFDocument` in PDFKit's view: continuous scroll, the zoom, the jump's landing and
/// outline, find's highlights, links and the page keys (docs/ios-originals.md § The PDF view).
struct PDFKitView: UIViewRepresentable {
    let document: PDFDocument
    let controller: OriginalController
    let compact: Bool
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
    var gap: CGFloat { compact ? 10 : 16 }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PDFContainerView {
        let container = PDFContainerView()
        let view = container.pdfView
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageBreakMargins = UIEdgeInsets(top: gap / 2, left: gap, bottom: gap / 2, right: gap)
        view.backgroundColor = .secondarySystemBackground
        view.delegate = context.coordinator
        view.document = document
        context.coordinator.attach(container)
        return container
    }

    func updateUIView(_ container: PDFContainerView, context: Context) {
        context.coordinator.parent = self
        container.setThumbnails(showsThumbnails && !compact)
        context.coordinator.update()
    }

    static func dismantleUIView(_ container: PDFContainerView, coordinator: Coordinator) {
        coordinator.detach()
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
        private var offsetObservation: NSKeyValueObservation?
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
            offsetObservation?.invalidate()
            offsetObservation = nil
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

        /// The opening zoom, or the page and zoom a switch of view left.
        private func open() {
            guard let view, let document = view.document else { return }
            if let scale = controller.lastScale, !controller.lastWasFit {
                view.autoScales = false
                view.scaleFactor = scale
            } else if parent.compact || controller.lastScale != nil {
                view.autoScales = true
            } else {
                // 100% when the page fits the width, else fit width.
                let fit = view.scaleFactorForSizeToFit
                if fit >= 1 {
                    view.autoScales = false
                    view.scaleFactor = 1
                } else {
                    view.autoScales = true
                }
            }
            if controller.pendingReveal == nil, let index = controller.lastPageIndex, let page = document.page(at: min(index, document.pageCount - 1)) {
                view.layoutDocumentView()
                scrollToTop(of: page)
            }
            reportPage()
            scaleChanged()
        }

        /// From fit width to five times it on an iPhone; the smaller of fit and 25% to 500%
        /// elsewhere.
        private func updateRange() {
            guard let view else { return }
            let fit = view.scaleFactorForSizeToFit
            guard fit > 0 else { return }
            let range = range(fit: fit)
            view.minScaleFactor = range.lowerBound
            view.maxScaleFactor = range.upperBound
        }

        private func range(fit: Double) -> ClosedRange<Double> {
            parent.compact ? fit...(5 * fit) : Zoom.wideRange(fit: fit)
        }

        private func observeScrolling() {
            guard offsetObservation == nil, let scroll = view?.pageScrollView else { return }
            offsetObservation = scroll.observe(\.contentOffset, options: []) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scrolled() }
            }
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
            let fit = view.scaleFactorForSizeToFit
            let range = range(fit: fit)
            let rungs = parent.compact ? Zoom.phoneMultiples.map { $0 * fit } : Zoom.rungs
            let current = view.scaleFactor
            func set(_ scale: Double) {
                view.autoScales = false
                view.scaleFactor = min(max(scale, range.lowerBound), range.upperBound)
            }
            switch command {
            case .zoomIn: set(Zoom.stepIn(from: current, rungs: rungs, range: range))
            case .zoomOut: set(Zoom.stepOut(from: current, rungs: rungs, range: range))
            case .actualSize: set(1)
            case .fit: view.autoScales = true
            case .scale(let scale): set(scale)
            case .fitMultiple(let multiple): set(multiple * fit)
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

        private func scrolled() {
            Task { @MainActor [weak self] in self?.parent.onScroll() }
            guard Date() > ownScrollUntil, let outline, let view, let scroll = view.pageScrollView else { return }
            // The jump goes once its page is more than a pane's height out of view.
            let page = scroll.convert(view.convert(outline.page.bounds(for: view.displayBox), from: outline.page), from: view)
            let visible = scroll.bounds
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
                let step = max(scroll.bounds.height - 40, 40) * (key == .pageDown ? 1 : -1)
                setOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + step), in: scroll, animated: true)
            case .first:
                if let page = document.page(at: 0) { view.go(to: page) }
            case .last:
                if let page = document.page(at: document.pageCount - 1) { view.go(to: page) }
            }
        }

        /// Puts a page's top one gap under the pane's top, keeping the sideways offset.
        func scrollToTop(of page: PDFPage) {
            guard let view else { return }
            guard let scroll = view.pageScrollView else {
                view.go(to: page)
                return
            }
            let rect = scroll.convert(view.convert(page.bounds(for: view.displayBox), from: page), from: view)
            setOffset(CGPoint(x: scroll.contentOffset.x, y: rect.minY - parent.gap), in: scroll, animated: false)
        }

        /// Centres a rectangle of a page in the pane.
        private func center(_ rect: CGRect, on page: PDFPage) {
            guard let view else { return }
            guard let scroll = view.pageScrollView else {
                view.go(to: rect, on: page)
                return
            }
            let target = scroll.convert(view.convert(rect, from: page), from: view)
            setOffset(CGPoint(x: target.midX - scroll.bounds.width / 2, y: target.midY - scroll.bounds.height / 2), in: scroll, animated: false)
        }

        private func setOffset(_ point: CGPoint, in scroll: UIScrollView, animated: Bool) {
            let inset = scroll.adjustedContentInset
            let maxX = max(-inset.left, scroll.contentSize.width - scroll.bounds.width + inset.right)
            let maxY = max(-inset.top, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
            let clamped = CGPoint(x: min(max(point.x, -inset.left), maxX), y: min(max(point.y, -inset.top), maxY))
            scroll.setContentOffset(clamped, animated: animated)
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
                center(rect, on: page)
            } else {
                scrollToTop(of: page)
            }
            controller.revealLanded(reveal)
        }

        /// A 2 pt accent border with a wash that goes after 0.7 s (none under Reduce Motion),
        /// added to the page in memory alone.
        private func addOutline(_ rect: CGRect, on page: PDFPage) {
            let annotation = PDFAnnotation(bounds: rect.insetBy(dx: -2, dy: -2), forType: .square, withProperties: nil)
            let border = PDFBorder()
            border.lineWidth = 2
            annotation.border = border
            annotation.color = .tintColor
            let reduceMotion = UIAccessibility.isReduceMotionEnabled
            if !reduceMotion {
                annotation.interiorColor = UIColor.tintColor.withAlphaComponent(0.2)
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
                selection.color = UIColor.tintColor.withAlphaComponent(isCurrent ? 0.45 : 0.18)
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
            guard let view else { return }
            let rect = selection.bounds(for: page)
            guard let scroll = view.pageScrollView else {
                view.go(to: rect, on: page)
                return
            }
            let hit = scroll.convert(view.convert(rect, from: page), from: view)
            let clear = scroll.bounds.insetBy(dx: 48, dy: 48)
            guard !clear.contains(hit) else { return }
            let x = hit.minX >= clear.minX && hit.maxX <= clear.maxX ? scroll.contentOffset.x : hit.midX - scroll.bounds.width / 2
            setOffset(CGPoint(x: x, y: hit.midY - scroll.bounds.height / 3), in: scroll, animated: false)
        }

        // MARK: Links

        /// Web links alone, by the host: no other scheme is followed.
        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            if url.scheme == "https" || url.scheme == "http" {
                parent.openLink(url)
            }
        }
    }
}
