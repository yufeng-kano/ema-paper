import AppKit

/// The reader's type and spacing, the web's values (docs/web.md § Result viewer, § Body
/// margins; `main.css`, `markdown.css`, `ResultViewer.vue`): the document at the reading
/// sizes, the notes at the side column's UI scale, or at the reading sizes when they fill a
/// pane of their own, as the web's phone layout sets them.
struct ReaderType: Equatable, Sendable {
    var file: UndoFile
    /// The notes as a column beside the document (560 pt wide or less).
    var isColumn: Bool
    /// Set for the text of a table's cell or a caption, at its own size and leading.
    var cell: CGFloat?

    static func document() -> ReaderType { ReaderType(file: .document, isColumn: false) }

    static func notes(width: CGFloat) -> ReaderType { ReaderType(file: .notes, isColumn: width <= 560) }

    /// The same surface's type for a table cell or a caption `size` points tall.
    func cell(_ size: CGFloat) -> ReaderType {
        var type = self
        type.cell = size
        return type
    }

    /// `--text-read` 17, or the column's `--text-sm` 14.
    var body: CGFloat { cell ?? (isColumn ? 14 : 17) }
    /// `--text-read-sm` 15 (tables, formulas, code), or the column's `--text-xs` 12.
    var small: CGFloat { isColumn ? 12 : 15 }
    /// A caption and a fold note: `--text-xs` 12 and `--text-sm` 14.
    var caption: CGFloat { 12 }
    var foldNote: CGFloat { 14 }
    /// The paragraphs' `line-height: 1.75`; a cell's and a caption's 1.6.
    var lineHeight: CGFloat { cell == nil ? 1.75 : 1.6 }
    /// The gap between blocks: `.prose`'s 20 px; the notes' `--rich-gap`, 12 px in the column
    /// and 16 px as a pane.
    var gap: CGFloat {
        if cell != nil { return 0 }
        return switch file {
        case .document: 20
        case .notes: isColumn ? 12 : 16
        }
    }
    /// Between a list's items: `--space-2`, `--space-1` in the column.
    var itemGap: CGFloat { isColumn ? 4 : 8 }
    /// Between the blocks a quote holds: `--space-3`.
    var quoteGap: CGFloat { 12 }
    /// A list's `padding-left`, the markers hanging in it.
    var listIndent: CGFloat { 20 }
    /// A quote's bar and its inset: 2 px and `--space-3`.
    var quoteBar: CGFloat { 2 }
    var quoteIndent: CGFloat { 14 }

    /// The document's two heading sizes (`--display-lg` 28 for `#`–`##`, `--display-sm` 20
    /// below); the notes' three, the side columns' hierarchy (docs/web.md § Notes).
    func headingSize(_ level: Int) -> CGFloat {
        switch file {
        case .document:
            return level <= 2 ? 28 : 20
        case .notes:
            if isColumn {
                return level <= 1 ? 20 : (level == 2 ? 15 : 14)
            }
            return level <= 1 ? 24 : (level == 2 ? 20 : 17)
        }
    }

    func headingWeight(_ level: Int) -> NSFont.Weight {
        switch file {
        case .document: level <= 2 ? .bold : .semibold
        case .notes: level <= 2 ? .bold : .semibold
        }
    }

    func headingLineHeight(_ level: Int) -> CGFloat {
        switch file {
        case .document: level <= 2 ? 1.2 : 1.3
        case .notes: level <= 1 ? 1.3 : (level == 2 ? 1.4 : 1.5)
        }
    }

    /// The tight tracking of the large headings (`--tracking-heading`, -0.015 em).
    func headingKern(_ level: Int) -> CGFloat {
        file == .document && level <= 2 ? -0.015 * headingSize(level) : 0
    }

    /// The notes' `###` and deeper are run-in labels in the softer ink.
    func headingColor(_ level: Int) -> NSColor {
        file == .notes && isColumn && level >= 3 ? .secondaryLabelColor : .labelColor
    }

    /// A notes `##` opens a section under a hairline, except as the first block.
    func hasSectionRule(_ level: Int) -> Bool {
        file == .notes && isColumn && level == 2
    }
}

/// Where the column sits in the pane (docs/web.md § Body margins; docs/mac.md § Screens,
/// *Document*): the step's share of the pane inside its 40 pt side padding, never narrower
/// than the step's column in a 900 pt pane, nor wider than the pane less 32 pt at each side.
/// The step holds at every width, beside the notes and the Agent too, and the column never
/// jumps as the pane narrows: under 900 pt the margins narrow first, then the text. *None*
/// gives the text the pane less 32 pt at each side.
struct ReaderMeasure: Equatable {
    var margins: ReaderMargins
    /// The notes beside the document, a column of their own, keep the column's own padding.
    var isColumn = false

    var fraction: CGFloat {
        switch margins {
        case .none: 1
        case .narrow: 0.85
        case .standard: 0.7
        case .wide: 0.55
        case .widest: 0.4
        }
    }

    /// The column's width in a pane `pane` wide, of which a legacy scroller takes `scroller`
    /// at its right. The notes column pads by 20 pt and gives its text the rest.
    func column(pane: CGFloat, scroller: CGFloat = 0) -> CGFloat {
        let width = pane - scroller
        let whole = max(0, width - (isColumn ? 40 : 64))
        if isColumn || margins == ReaderMargins.none { return whole }
        let step = ((width - 80) * fraction).rounded()
        // The step's column in a 900 pt pane, the narrowest it had when a narrower pane gave
        // the text its whole width (docs/ios-editor.md § Reading): 574 pt at *Standard*.
        let least = ((900 - 80) * fraction).rounded()
        return min(whole, max(step, least))
    }

    /// The left edge of the column, centred in what the scroller leaves.
    func inset(pane: CGFloat, scroller: CGFloat = 0) -> CGFloat {
        ((pane - scroller - column(pane: pane, scroller: scroller)) / 2).rounded(.down)
    }
}
