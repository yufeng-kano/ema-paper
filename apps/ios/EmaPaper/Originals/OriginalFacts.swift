import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// The More menu's facts and how they are written (docs/ios-originals.md § The More menu).
enum OriginalFacts {
    /// *12:48* under an hour, *1:02:03* from one, cut to the second; nil when unknown.
    static func duration(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0 else {
            return nil
        }
        let whole = Int(seconds.rounded(.down))
        let (hours, minutes, rest) = (whole / 3600, whole / 60 % 60, whole % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }

    /// *4032 × 3024*: whole pixels, no grouping.
    static func dimensions(_ size: CGSize) -> String? {
        guard size.width > 0, size.height > 0 else {
            return nil
        }
        return "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }

    /// A size as every size in the app: 1000-based.
    static func size(_ bytes: Int) -> String {
        Int64(bytes).formatted(.byteCount(style: .file))
    }

    /// The system's own name for the type.
    static func kind(_ type: UTType?) -> String? {
        type?.localizedDescription
    }

    /// The folder a row sits in, by its path; nil at the top.
    static func location(path: String) -> String? {
        let folder = (path as NSString).deletingLastPathComponent
        return folder.isEmpty || folder == "/" ? nil : folder
    }
}

/// A text file's first bytes as text (docs/ios-originals.md § The text view).
enum TextPreview {
    /// The text file's first 256 KiB.
    static let limit = 262_144

    /// UTF-8, with a character the limit cut in two dropped rather than shown as a
    /// replacement mark.
    static func decode(_ data: Data) -> String {
        let bytes = [UInt8](data)
        var end = bytes.count
        // Walk back over at most three continuation bytes to the sequence's lead byte.
        var index = end - 1
        var continuations = 0
        while index >= 0, continuations < 3, bytes[index] & 0b1100_0000 == 0b1000_0000 {
            index -= 1
            continuations += 1
        }
        if index >= 0 {
            let lead = bytes[index]
            let length = lead >= 0b1111_0000 ? 4 : lead >= 0b1110_0000 ? 3 : lead >= 0b1100_0000 ? 2 : 1
            if length > 1, end - index < length {
                end = index
            }
        }
        return String(decoding: bytes[..<end], as: UTF8.self)
    }
}
