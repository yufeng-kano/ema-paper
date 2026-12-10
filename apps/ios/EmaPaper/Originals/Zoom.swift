import CoreGraphics

/// The zoom of a PDF and of an image: the ladder, the ranges, the fit and the double tap
/// (docs/ios-originals.md § The PDF view, *Zoom*; § The image view). A scale of 1 is 100%.
enum Zoom {
    /// The rungs −, + and the keys step on, on an iPad and the Mac.
    static let rungs: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4, 5]
    /// The zoom menu's percentages.
    static let presets: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]
    /// The image's multiples of fit on an iPhone.
    static let phoneMultiples: [Double] = [1, 2, 3, 5]

    /// Rungs are compared as whole percentages.
    static func percent(_ scale: Double) -> Int {
        Int((scale * 100).rounded())
    }

    /// The smaller of fit and 25% to 500%.
    static func wideRange(fit: Double) -> ClosedRange<Double> {
        min(fit, 0.25)...5
    }

    /// From fit to the larger of five times fit and 100%.
    static func phoneRange(fit: Double) -> ClosedRange<Double> {
        fit...max(5 * fit, 1)
    }

    /// The image's rungs on an iPhone: its multiples of fit, then the ceiling.
    static func phoneRungs(fit: Double) -> [Double] {
        phoneMultiples.map { $0 * fit } + [phoneRange(fit: fit).upperBound]
    }

    /// The next rung above `scale`, kept inside `range`.
    static func stepIn(from scale: Double, rungs: [Double], range: ClosedRange<Double>) -> Double {
        let next = rungs.sorted().first { percent($0) > percent(scale) } ?? range.upperBound
        return min(max(next, range.lowerBound), range.upperBound)
    }

    /// The next rung below `scale`, kept inside `range`.
    static func stepOut(from scale: Double, rungs: [Double], range: ClosedRange<Double>) -> Double {
        let next = rungs.sorted().last { percent($0) < percent(scale) } ?? range.lowerBound
        return min(max(next, range.lowerBound), range.upperBound)
    }

    /// The scale that shows a picture whole inside the pane less its gutter, never above 100%.
    static func fit(content: CGSize, pane: CGSize, gutter: Double) -> Double {
        guard content.width > 0, content.height > 0 else {
            return 1
        }
        let width = max(pane.width - 2 * gutter, 1), height = max(pane.height - 2 * gutter, 1)
        return min(width / content.width, height / content.height, 1)
    }

    /// Where a double tap goes: from fit to 100% (200% where fit is 100%) on a wide pane, to
    /// 2× fit on an iPhone; from any other zoom back to fit.
    static func doubleTap(scale: Double, fit: Double, isFit: Bool, phone: Bool) -> Double {
        guard isFit || percent(scale) == percent(fit) else {
            return fit
        }
        if phone {
            return 2 * fit
        }
        return percent(fit) >= 100 ? 2 : 1
    }
}

/// The page field of the page indicator: what a commit goes to.
enum PageEntry {
    /// The page to go to, clamped to 1…`total`; nil for a blank or non-number entry, and for
    /// the page already current.
    static func target(_ text: String, current: Int, total: Int) -> Int? {
        guard total > 0, let number = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        let page = min(max(number, 1), total)
        return page == current ? nil : page
    }
}
