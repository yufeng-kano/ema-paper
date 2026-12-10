import CoreGraphics

/// A box of the page frame, `yxyx_norm1000`, in PDFKit's page space (docs/ios-originals.md
/// § The jump from the document; docs/parsing.md § The page frame).
///
/// The frame is the CropBox clipped to the MediaBox, turned clockwise by the page's
/// rotation. The box is 0–1000 of that frame as shown, y down from its top, so its corners
/// are turned back into the unrotated frame, whose y runs up from its foot.
enum PageFrame {
    /// The rectangle a viewer shows of a page, unrotated, in page space.
    static func frame(cropBox: CGRect, mediaBox: CGRect) -> CGRect {
        let clipped = cropBox.standardized.intersection(mediaBox.standardized)
        // A CropBox that misses the MediaBox leaves nothing; the MediaBox is shown instead.
        return clipped.isNull || clipped.width <= 0 || clipped.height <= 0 ? mediaBox.standardized : clipped
    }

    /// 0, 90, 180 or 270; a rotation that is no multiple of 90 turns nothing.
    static func normalizedRotation(_ rotation: Int) -> Int {
        let turned = ((rotation % 360) + 360) % 360
        return turned % 90 == 0 ? turned : 0
    }

    /// `[ymin, xmin, ymax, xmax]` clamped to 0…1000 and put in order; nil unless four numbers.
    static func normalizedBox(_ box: [Int]) -> (ymin: Int, xmin: Int, ymax: Int, xmax: Int)? {
        guard box.count == 4 else {
            return nil
        }
        let v = box.map { min(max($0, 0), 1000) }
        return (min(v[0], v[2]), min(v[1], v[3]), max(v[0], v[2]), max(v[1], v[3]))
    }

    /// The box in page space; nil when `box` is not four numbers.
    static func pageRect(box: [Int], cropBox: CGRect, mediaBox: CGRect, rotation: Int) -> CGRect? {
        guard let b = normalizedBox(box) else {
            return nil
        }
        let frame = frame(cropBox: cropBox, mediaBox: mediaBox)
        let turn = normalizedRotation(rotation)
        let corners = [
            point(u: Double(b.xmin) / 1000, v: Double(b.ymin) / 1000, frame: frame, rotation: turn),
            point(u: Double(b.xmax) / 1000, v: Double(b.ymax) / 1000, frame: frame, rotation: turn),
        ]
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// A point of the frame as shown — `u` right and `v` down, 0…1 — in page space.
    static func point(u: Double, v: Double, frame f: CGRect, rotation: Int) -> CGPoint {
        // Each case undoes a clockwise turn of the frame by `rotation` degrees.
        switch rotation {
        case 90:
            CGPoint(x: f.minX + v * f.width, y: f.minY + u * f.height)
        case 180:
            CGPoint(x: f.minX + (1 - u) * f.width, y: f.minY + v * f.height)
        case 270:
            CGPoint(x: f.minX + (1 - v) * f.width, y: f.minY + (1 - u) * f.height)
        default:
            CGPoint(x: f.minX + u * f.width, y: f.minY + (1 - v) * f.height)
        }
    }

    /// The box in a picture's own pixels, for an image document: y down from the top.
    static func imageRect(box: [Int], size: CGSize) -> CGRect? {
        guard let b = normalizedBox(box) else {
            return nil
        }
        return CGRect(
            x: Double(b.xmin) / 1000 * size.width, y: Double(b.ymin) / 1000 * size.height,
            width: Double(b.xmax - b.xmin) / 1000 * size.width, height: Double(b.ymax - b.ymin) / 1000 * size.height
        )
    }
}
