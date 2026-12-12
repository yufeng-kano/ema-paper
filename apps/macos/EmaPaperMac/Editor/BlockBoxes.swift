import AppKit

/// A block drawn in a box of its own inside the text, the width of the column: a display
/// formula, code, a table, a figure or an inserted image (docs/ios-editor.md § Reading). Each
/// is one attachment character whose view TextKit 2 places; the ones that must keep their
/// lines scroll sideways in their own box (docs/web.md § Body margins).
enum BlockBox: Sendable {
    case math(tex: String, type: ReaderType, dark: Bool)
    case code(text: String, type: ReaderType)
    case table(header: [String], rows: [[String]], type: ReaderType, dark: Bool)
    /// `path` nil for a placeholder nothing can be fetched for; `failed` once the request
    /// answered nothing. The picture itself is `Pictures`'.
    case picture(path: String?, figure: Bool, failed: Bool)
}

/// The attachment a box is drawn by.
final class BlockAttachment: NSTextAttachment {
    let box: BlockBox

    init(_ box: BlockBox) {
        self.box = box
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = true
        // An empty picture: without one the attachment draws the generic document icon,
        // stretched over the box, under its view.
        image = NSImage(size: CGSize(width: 1, height: 1))
    }

    required init?(coder: NSCoder) {
        fatalError("not coded")
    }

    override func viewProvider(for parentView: NSView?, location: any NSTextLocation, textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        let provider = BlockBoxProvider(textAttachment: self, parentView: parentView, textLayoutManager: textContainer?.textLayoutManager, location: location)
        provider.tracksTextAttachmentViewBounds = true
        return provider
    }
}

/// Makes a box's view and sizes it to the column.
final class BlockBoxProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        guard let attachment = textAttachment as? BlockAttachment else { return }
        let box = attachment.box
        view = MainActor.assumeIsolated { BlockBoxView(box: box) }
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?,
        proposedLineFragment: CGRect, position: CGPoint
    ) -> CGRect {
        guard let attachment = textAttachment as? BlockAttachment else { return .zero }
        let box = attachment.box
        let width = max(40, proposedLineFragment.width - position.x - 1)
        let height = MainActor.assumeIsolated { BlockBoxView.height(box, width: width) }
        return CGRect(x: 0, y: 0, width: width, height: height)
    }
}

/// What a box hands its clicks to: the text view it sits in.
@MainActor
protocol BlockBoxRouter: AnyObject {
    func boxPressed(_ box: NSView)
    func boxMenu(_ box: NSView) -> NSMenu?
}

/// A box's view. It takes every click but its sideways scroller's, so a press opens the
/// block's editor rather than selecting inside it, and hands sideways scrolling to its own
/// scroller.
@MainActor
final class BlockBoxView: NSView {
    let box: BlockBox
    private var scroller: NSScrollView?
    private var content: NSView?
    private var tagLabel: NSTextField?

    override var isFlipped: Bool { true }

    init(box: BlockBox) {
        self.box = box
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: 40))
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("not coded")
    }

    // MARK: Sizes

    private static let mathPadding: CGFloat = 4

    /// The box's height at a width, as its layout below draws it.
    static func height(_ box: BlockBox, width: CGFloat) -> CGFloat {
        switch box {
        case .math(let tex, let type, let dark):
            if let rendered = MathRenderer.render(tex, size: type.body * 1.1, dark: dark, display: true) {
                return ceil(rendered.image.size.height) + 2 * mathPadding
            }
            return codeText(tex, type: type, secondary: true).boundingRect(with: CGSize(width: 1e6, height: 1e6), options: [.usesLineFragmentOrigin]).height.rounded(.up)
        case .code(let text, let type):
            return codeText(text, type: type, secondary: false).boundingRect(with: CGSize(width: 1e6, height: 1e6), options: [.usesLineFragmentOrigin]).height.rounded(.up)
        case .table(let header, let rows, let type, let dark):
            return TableGridView.Layout(header: header, rows: rows, type: type, dark: dark, width: width).size.height
        case .picture(let path, _, _):
            guard let image = path.flatMap(picture) else { return 210 }
            let size = fitted(image, width: width)
            return size.height + 2
        }
    }

    private static func picture(_ path: String) -> NSImage? {
        Pictures.cached(path, caches: PictureSource.caches, userID: PictureSource.userID)
    }

    /// A crop at its own size, never wider than the column (`max-width: 100%`).
    private static func fitted(_ image: NSImage, width: CGFloat) -> CGSize {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return CGSize(width: 1, height: 1) }
        let scale = min(1, (width - 2) / size.width)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    /// Code, or a formula's source where it cannot be typeset: the mono face at the small
    /// size, `line-height: 1.7`, its lines kept.
    static func codeText(_ text: String, type: ReaderType, secondary: Bool) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = (type.small * 1.7).rounded()
        style.lineBreakMode = .byClipping
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: type.small, weight: .regular),
            .foregroundColor: secondary ? NSColor.secondaryLabelColor : NSColor.labelColor,
            .paragraphStyle: style,
        ])
    }

    // MARK: Building

    private func build() {
        switch box {
        case .math(let tex, let type, let dark):
            if let rendered = MathRenderer.render(tex, size: type.body * 1.1, dark: dark, display: true) {
                let image = NSImageView(image: rendered.image)
                image.imageScaling = .scaleNone
                image.imageAlignment = .alignCenter
                image.setAccessibilityLabel(tex)
                image.frame = CGRect(origin: .zero, size: rendered.image.size)
                embed(image)
                if let tag = rendered.tag, !tag.isEmpty {
                    let label = NSTextField(labelWithString: "(\(tag))")
                    label.font = .systemFont(ofSize: type.body)
                    label.textColor = .secondaryLabelColor
                    addSubview(label)
                    tagLabel = label
                }
            } else {
                embed(label(Self.codeText(tex, type: type, secondary: true)))
            }
        case .code(let text, let type):
            embed(label(Self.codeText(text, type: type, secondary: false)))
        case .table(let header, let rows, let type, let dark):
            embed(TableGridView(header: header, rows: rows, type: type, dark: dark))
        case .picture(let path, let figure, let failed):
            if let image = path.flatMap(Self.picture) {
                let view = NSImageView(image: image)
                view.imageScaling = .scaleProportionallyUpOrDown
                view.wantsLayer = true
                view.layer?.borderWidth = 1
                view.layer?.borderColor = NSColor.separatorColor.cgColor
                addSubview(view)
                content = view
            } else {
                addSubview(PictureFrame(figure: figure, pending: !failed && path != nil))
                content = subviews.last
            }
        }
    }

    private func label(_ text: NSAttributedString) -> NSTextField {
        let field = NSTextField(labelWithAttributedString: text)
        field.isSelectable = false
        field.sizeToFit()
        return field
    }

    private func embed(_ view: NSView) {
        addSubview(view)
        content = view
    }

    /// Lays the content out in `area`: directly while it fits, in a sideways scroller of its
    /// own only when it is wider, as the web's `overflow-x: auto` boxes do.
    private func place(_ size: CGSize, in area: CGRect) {
        guard let content else { return }
        if size.width <= area.width + 0.5 {
            if content.superview !== self {
                addSubview(content)
                scroller?.removeFromSuperview()
                scroller = nil
            }
            content.frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: size.height)
            return
        }
        if scroller == nil {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasHorizontalScroller = true
            scroll.hasVerticalScroller = false
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.verticalScrollElasticity = .none
            scroll.documentView = content
            addSubview(scroll)
            scroller = scroll
        }
        scroller?.frame = area
        content.frame = CGRect(origin: .zero, size: size)
    }

    override func layout() {
        super.layout()
        let bounds = self.bounds
        switch box {
        case .math:
            let tagWidth = tagLabel.map { $0.fittingSize.width + 12 } ?? 0
            if let tagLabel {
                let size = tagLabel.fittingSize
                tagLabel.frame = CGRect(x: bounds.width - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            }
            let area = CGRect(x: 0, y: 0, width: max(0, bounds.width - tagWidth), height: bounds.height)
            // The formula centred in the column, as `.katex-display` is; the tag at the right.
            let width = (content as? NSImageView)?.image?.size.width ?? content?.fittingSize.width ?? 0
            place(CGSize(width: max(width, area.width), height: bounds.height), in: area)
            if width <= area.width, tagWidth > 0, let content {
                // Centred in the whole column, not in what the tag leaves.
                let centred = ((bounds.width - width) / 2).rounded()
                content.frame = CGRect(x: min(centred, area.width - width), y: 0, width: width, height: bounds.height)
            }
        case .code:
            let size = content?.fittingSize ?? .zero
            place(CGSize(width: max(size.width, bounds.width), height: bounds.height), in: bounds)
        case .table(let header, let rows, let type, let dark):
            let layout = TableGridView.Layout(header: header, rows: rows, type: type, dark: dark, width: bounds.width)
            place(layout.size, in: bounds)
        case .picture(let path, _, _):
            if let image = path.flatMap(Self.picture) {
                let size = Self.fitted(image, width: bounds.width)
                content?.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: 0, width: size.width + 2, height: size.height + 2)
            } else {
                content?.frame = bounds
            }
        }
    }

    // MARK: Events

    private var router: BlockBoxRouter? {
        var view = superview
        while let current = view {
            if let router = current as? BlockBoxRouter { return router }
            view = current.superview
        }
        return nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        // The sideways scroller of a box wider than the column is clicked and dragged itself.
        if let bar = scroller?.horizontalScroller, let parent = bar.superview, let hit = bar.hitTest(parent.convert(point, from: superview)) {
            return hit
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1 {
            router?.boxPressed(self)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        router?.boxMenu(self)
    }

    override func scrollWheel(with event: NSEvent) {
        if let scroller, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            scroller.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}

/// Where the boxes read pictures from: the open document's account, set by the editor
/// before it draws.
@MainActor
enum PictureSource {
    static var caches = AccountCaches()
    static var userID: Int?
}

/// The dashed frame in a picture's place: one not fetched yet, or not there.
@MainActor
private final class PictureFrame: NSView {
    let figure: Bool
    let pending: Bool

    override var isFlipped: Bool { true }

    init(figure: Bool, pending: Bool) {
        self.figure = figure
        self.pending = pending
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("not coded")
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        NSColor.quaternaryLabelColor.withAlphaComponent(0.06).setFill()
        rect.fill()
        let path = NSBezierPath(rect: rect)
        path.lineWidth = 1
        path.setLineDash([5, 4], count: 2, phase: 0)
        NSColor.separatorColor.setStroke()
        path.stroke()
        guard !pending else { return }
        let text = (figure ? String(localized: "editor.figure.pending") : String(localized: "editor.image.pending"))
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
        let size = (text as NSString).size(withAttributes: attributes)
        var y = (bounds.height - size.height) / 2
        if let symbol = NSImage(systemSymbolName: figure ? "text.viewfinder" : "photo", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 20, weight: .regular).applying(.init(hierarchicalColor: .secondaryLabelColor))) {
            let symbolSize = symbol.size
            let top = (bounds.height - symbolSize.height - 8 - size.height) / 2
            symbol.draw(in: CGRect(x: (bounds.width - symbolSize.width) / 2, y: top, width: symbolSize.width, height: symbolSize.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            y = top + symbolSize.height + 8
        }
        (text as NSString).draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: y), withAttributes: attributes)
    }
}

/// A table as the web draws it (`markdown.css`, `.md-table`): the header in the small faint
/// face, hairlines under the rows, no outer frame; at least the column's width, wider tables
/// scrolling in their box. A cell is capped at 36 ch and wraps.
@MainActor
final class TableGridView: NSView {
    @MainActor
    struct Layout {
        var cells: [[NSAttributedString]]
        var columns: [CGFloat]
        var rowHeights: [CGFloat]
        var size: CGSize

        static let padY: CGFloat = 7
        static let padRight: CGFloat = 16

        init(header: [String], rows: [[String]], type: ReaderType, dark: Bool, width: CGFloat) {
            let count = max(header.count, rows.map(\.count).max() ?? 0, 1)
            let pad: ([String]) -> [String] = { row in (0..<count).map { $0 < row.count ? row[$0] : "" } }
            let headType = type.cell(11)
            let bodyType = type.cell(type.small)
            func text(_ source: String, header: Bool) -> NSAttributedString {
                let runs = Canonical.runs(source).map { run -> InlineRun in
                    if header, case .text(let text, let own) = run { return .text(text, own.union(.bold)) }
                    return run
                }
                let attributed = ProseRenderer.attributed([ProseLine(style: LineStyle(kind: .paragraph), runs: runs)], type: header ? headType : bodyType, dark: dark)
                // Inline code in a cell: the run's own fill in the chip's colour, without the
                // room the text view's rounded chip takes.
                let whole = NSRange(location: 0, length: attributed.length)
                attributed.removeAttribute(.kern, range: whole)
                attributed.enumerateAttribute(.emaMarks, in: whole) { value, run, _ in
                    if InlineMarks(rawValue: value as? Int ?? 0).contains(.code) {
                        attributed.addAttribute(.backgroundColor, value: NSColor(named: "Chip") ?? .quaternarySystemFill, range: run)
                    }
                }
                if header {
                    attributed.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: attributed.length))
                }
                return attributed
            }
            cells = [pad(header).map { text($0, header: true) }] + rows.map { pad($0).map { text($0, header: false) } }
            let cap = ("0" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: type.small)]).width * 36
            var natural = [CGFloat](repeating: 24, count: count)
            for row in cells {
                for (column, cell) in row.enumerated() {
                    natural[column] = max(natural[column], min(cap, ceil(cell.size().width) + 1))
                }
            }
            let total = natural.reduce(0) { $0 + $1 + Self.padRight }
            if total < width {
                // `min-width: 100%`: the room left is shared in proportion.
                let extra = width - total
                let sum = natural.reduce(0, +)
                natural = natural.map { $0 + extra * $0 / max(1, sum) }
            }
            columns = natural
            rowHeights = cells.map { row in
                row.enumerated().map { column, cell in
                    ceil(cell.boundingRect(with: CGSize(width: natural[column], height: 1e6), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
                }.max() ?? 0
            }.map { $0 + 2 * Self.padY }
            size = CGSize(width: max(width, natural.reduce(0) { $0 + $1 + Self.padRight }).rounded(.up), height: rowHeights.reduce(0, +).rounded(.up))
        }
    }

    let header: [String]
    let rows: [[String]]
    let type: ReaderType
    let dark: Bool

    override var isFlipped: Bool { true }

    init(header: [String], rows: [[String]], type: ReaderType, dark: Bool) {
        self.header = header
        self.rows = rows
        self.type = type
        self.dark = dark
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("not coded")
    }

    override func draw(_ dirtyRect: NSRect) {
        let layout = Layout(header: header, rows: rows, type: type, dark: dark, width: bounds.width)
        var y: CGFloat = 0
        for (index, row) in layout.cells.enumerated() {
            var x: CGFloat = 0
            let height = layout.rowHeights[index]
            for (column, cell) in row.enumerated() {
                let width = layout.columns[column]
                cell.draw(with: CGRect(x: x, y: y + Layout.padY, width: width, height: height - 2 * Layout.padY), options: [.usesLineFragmentOrigin, .usesFontLeading])
                x += width + Layout.padRight
            }
            y += height
            if index < layout.cells.count - 1 {
                NSColor.separatorColor.setFill()
                CGRect(x: 0, y: y - 1, width: bounds.width, height: 1).fill()
            }
        }
    }
}
