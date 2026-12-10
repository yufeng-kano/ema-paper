import CoreGraphics
import Foundation
import Observation
import PDFKit
import SwiftUI

/// One open document's original: the jump from a block to its place, the zoom and find
/// requests a bar or a menu makes, and what a switch of view keeps — the download, the
/// opened PDF with its password, the find text, the page and the zoom
/// (docs/ios-originals.md § The controller).
@MainActor
@Observable
final class OriginalController {
    /// A jump the Editor asked for: a 1-based page and a `yxyx_norm1000` box of its frame,
    /// empty for a block that is not a figure.
    struct Reveal: Equatable {
        let id = UUID()
        let page: Int
        let box: [Int]
    }

    /// The way back after a jump: the pill's text and what pressing it does.
    struct Back {
        let label: String
        let action: @MainActor () -> Void

        init(label: String, action: @escaping @MainActor () -> Void) {
            self.label = label
            self.action = action
        }
    }

    /// A zoom a button, a key or a menu asked for, which the view on screen carries out.
    enum ZoomCommand: Equatable {
        case zoomIn, zoomOut, actualSize, fit
        /// A scale (1 is 100%), or for an image on an iPhone a multiple of fit.
        case scale(Double)
        case fitMultiple(Double)
    }

    struct ZoomRequest: Equatable {
        let id = UUID()
        let command: ZoomCommand
    }

    // MARK: The jump

    /// The jump waiting to land, until the view on screen has landed it.
    private(set) var pendingReveal: Reveal?
    /// The jump landed and still shown: its outline and its way back.
    private(set) var activeReveal: Reveal?
    private(set) var back: Back?

    /// Shows the block's place: the page's top, or the box centred and outlined.
    func reveal(page: Int, box: [Int]) {
        reveal(page: page, box: box, back: nil)
    }

    /// The jump with the way back to the document.
    func reveal(page: Int, box: [Int], back: Back?) {
        let reveal = Reveal(page: page, box: box)
        pendingReveal = reveal
        activeReveal = reveal
        self.back = back
    }

    /// The view landed the jump.
    func revealLanded(_ reveal: Reveal) {
        if pendingReveal == reveal {
            pendingReveal = nil
        }
    }

    /// Drops the outline and the way back: on the way back, a scroll away, or the view closing.
    func dismissReveal() {
        pendingReveal = nil
        activeReveal = nil
        back = nil
    }

    /// Runs the way back, and drops the pill and the outline with it.
    func goBack() {
        let action = back?.action
        dismissReveal()
        action?()
    }

    /// A page picked in the page field, 0-based: its top one gap under the pane's top.
    struct PageRequest: Equatable {
        let id = UUID()
        let index: Int
    }

    private(set) var pageRequest: PageRequest?

    func go(toPage index: Int) {
        pageRequest = PageRequest(index: index)
    }

    // MARK: Zoom and find

    private(set) var zoomRequest: ZoomRequest?
    /// The zoom on screen, as the view reports it; nil until it is known.
    var zoomScale: Double?
    var isFit = true

    func zoomIn() { zoom(.zoomIn) }
    func zoomOut() { zoom(.zoomOut) }
    func zoomToActualSize() { zoom(.actualSize) }
    func zoomToFit() { zoom(.fit) }

    func zoom(_ command: ZoomCommand) {
        zoomRequest = ZoomRequest(command: command)
    }

    let find = PDFFind()

    /// Opens the find bar, on a PDF.
    func showFind() {
        guard pdfReady else { return }
        find.isPresented = true
        findFocusRequest += 1
    }

    /// Bumped to put focus in the find field.
    private(set) var findFocusRequest = 0

    /// Whether the PDF's thumbnails show; nil for the platform's own choice.
    var showsThumbnails: Bool?

    // MARK: What a switch of view keeps

    @ObservationIgnored private var loaders: [String: OriginalLoader] = [:]

    /// The download of `source`, made once per route.
    func loader(for source: OriginalSource, document: Library.Document, api: APIClient, caches: AccountCaches) -> OriginalLoader {
        if let loader = loaders[source.path] {
            return loader
        }
        let loader = OriginalLoader(source: source, document: document, api: api, caches: caches)
        loaders[source.path] = loader
        return loader
    }

    /// The opened PDF, unlocked or not, for the file it was opened from.
    var pdf: OpenedPDF?
    /// The PDF's pages show: it is open and unlocked, and find can run.
    var pdfReady = false
    /// The page (0-based) and zoom last shown, restored when the PDF view comes back.
    @ObservationIgnored var lastPageIndex: Int?
    @ObservationIgnored var lastScale: Double?
    @ObservationIgnored var lastWasFit = true

    /// What the view learned of a picture or a video, for the More menu.
    var pixelSize: CGSize?
    var duration: Double?

    // MARK: One per document

    private struct Entry {
        weak var model: DocumentModel?
        let controller: OriginalController
    }

    private static var entries: [ObjectIdentifier: Entry] = [:]

    /// The document's own controller, made on first use and dropped with the model.
    static func of(_ model: DocumentModel) -> OriginalController {
        entries = entries.filter { $0.value.model != nil }
        let key = ObjectIdentifier(model)
        if let entry = entries[key] {
            return entry.controller
        }
        let controller = OriginalController()
        entries[key] = Entry(model: model, controller: controller)
        return controller
    }
}

/// A PDF opened from a downloaded file: locked until its password is given.
@MainActor
final class OpenedPDF {
    let file: URL
    let document: PDFDocument?

    init(file: URL) {
        self.file = file
        document = PDFDocument(url: file)
    }

    var isLocked: Bool { document?.isLocked ?? false }
}

/// The Original view's actions, for a menu bar: published as a focused scene value while an
/// Original view shows (docs/ios-originals.md § The controller).
struct OriginalCommands {
    let zoomIn: @MainActor () -> Void
    let zoomOut: @MainActor () -> Void
    let actualSize: @MainActor () -> Void
    let fit: @MainActor () -> Void
    /// Nil where the view has no find: an image, a video, a text file.
    let find: (@MainActor () -> Void)?
}

extension FocusedValues {
    @Entry var originalCommands: OriginalCommands?
}
