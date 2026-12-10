import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import EmaPaper

/// The document's and the original's fixes, on the fixture answers of `DocumentScreenTests`:
/// the pane each window keeps, the jump the Original's closing drops, find typed before the
/// PDF opens, the keys a text field keeps, and the names a file leaves under.
@Suite(.serialized) struct DocumentFixTests {
    /// A pane picked in another window writes the pane last shown; a document already open
    /// stays on its own pane and downloads nothing.
    @Test @MainActor func paneStaysPerWindow() async throws {
        let (app, library, asked) = try await DocumentScreenTests.signedIn()
        let models = try DocumentScreenTests.models(13, app: app, library: library)
        let state = WindowState()
        state.go(.document(13))
        let defaults = DocumentScreenTests.settings(pane: "document")
        let window = Self.host(DocumentScreen(documentID: 13, library: library, models: models).environment(state), app: app, defaults: defaults)
        defer { window.close() }
        try await DocumentScreenTests.wait { models.editor.isLoaded }
        // Another window's switch, picked to Original.
        defaults.set("original", forKey: "document.pane")
        try await Task.sleep(for: .milliseconds(600))
        #expect(!asked.withLock { $0.contains("/v1/library/documents/13/original") })
        #expect(OriginalController.of(models.document).pdf == nil)
    }

    /// A jump made while the Original could not land it — the file downloading, cancelled or
    /// damaged — goes when the pane closes: no stale box or Back pill the next time.
    @Test @MainActor func jumpGoesWithThePane() async throws {
        let (app, library, _) = try await DocumentScreenTests.signedIn()
        let models = try DocumentScreenTests.models(13, app: app, library: library)
        let controller = OriginalController.of(models.document)
        let shown = Shown()
        let window = Self.host(PaneHost(shown: shown, model: models.document, controller: controller), app: app, defaults: DocumentScreenTests.settings(pane: "original"))
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        controller.reveal(page: 2, box: [100, 100, 400, 900], back: OriginalController.Back(label: "Back") {})
        #expect(controller.pendingReveal != nil)
        shown.value = false
        try await DocumentScreenTests.wait { controller.pendingReveal == nil && controller.activeReveal == nil && controller.back == nil }
    }

    /// A query typed in the toolbar's field before the PDF opened is searched once it does.
    @Test @MainActor func findTypedBeforeThePDFOpens() async throws {
        let (app, library, _) = try await DocumentScreenTests.signedIn()
        let models = try DocumentScreenTests.models(13, app: app, library: library)
        let controller = OriginalController.of(models.document)
        controller.find.query = "attention"
        let state = WindowState()
        state.go(.document(13))
        let window = DocumentScreenTests.host(DocumentScreen(documentID: 13, library: library, models: models).environment(state), app: app, pane: "original")
        defer { window.close() }
        try await DocumentScreenTests.wait { controller.pdfReady }
        try await DocumentScreenTests.wait { controller.find.state.hits.count == 3 }
        controller.find.close()
    }

    /// The PDF view mounts when its download ends: a text view the reader is typing in keeps
    /// the keys, and with none the PDF takes them.
    @Test @MainActor func pdfViewLeavesTypingAlone() async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        window.contentView = content
        window.orderFrontRegardless()
        defer { window.close() }
        let composer = NSTextView(frame: CGRect(x: 0, y: 0, width: 300, height: 40))
        content.addSubview(composer)
        #expect(window.makeFirstResponder(composer))
        content.addSubview(PDFContainerView(frame: CGRect(x: 0, y: 60, width: 320, height: 240)))
        // The container takes focus on the main queue's next turn.
        await Self.mainQueueTurn()
        #expect(window.firstResponder === composer)
        window.makeFirstResponder(nil)
        let idle = PDFContainerView(frame: CGRect(x: 320, y: 60, width: 320, height: 240))
        content.addSubview(idle)
        await Self.mainQueueTurn()
        #expect(window.firstResponder === idle.pdfView)
    }

    /// Share…, Quick Look, Open in Default App and the drag out hand over the file under the
    /// document's name: a link, safe for a file system, with the type's extension, one per
    /// document and made again for a new download.
    @Test func namedLink() throws {
        let manager = FileManager.default
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let kept = root.appending(path: "21.pdf")
        try Data("first".utf8).write(to: kept)
        let named = NamedOriginal.link(kept, name: "Smith 2020.pdf")
        #expect(named.lastPathComponent == "Smith 2020.pdf")
        #expect(named.deletingLastPathComponent().lastPathComponent == "21")
        #expect(try Data(contentsOf: named) == Data("first".utf8))
        // A name whose extension names no PDF takes the kept file's; a slash is no folder.
        #expect(NamedOriginal.link(kept, name: "Smith et al. 2020").lastPathComponent == "Smith et al. 2020.pdf")
        #expect(NamedOriginal.link(kept, name: "Results/Discussion.pdf").lastPathComponent == "Results-Discussion.pdf")
        let photo = root.appending(path: "15.jpeg")
        try Data("photo".utf8).write(to: photo)
        #expect(NamedOriginal.link(photo, name: "IMG_0001.JPG").lastPathComponent == "IMG_0001.JPG")
        // A new download replaces the kept file: the link is made again, and the old name's
        // link is gone.
        try manager.removeItem(at: kept)
        try Data("second".utf8).write(to: kept)
        let again = NamedOriginal.link(kept, name: "Smith 2020.pdf")
        #expect(try Data(contentsOf: again) == Data("second".utf8))
        #expect(try manager.contentsOfDirectory(atPath: again.deletingLastPathComponent().path(percentEncoded: false)) == ["Smith 2020.pdf"])
    }

    /// The exporter adds the extension of the type it is given: the name's own goes only when
    /// it names that type and the type has one.
    @Test func exportName() throws {
        #expect(NamedOriginal.exportName("Attention Is All You Need.pdf", contentType: .pdf) == "Attention Is All You Need")
        #expect(NamedOriginal.exportName("Smith et al. 2020", contentType: .pdf) == "Smith et al. 2020")
        #expect(NamedOriginal.exportName("Report v1.2", contentType: .pdf) == "Report v1.2")
        #expect(NamedOriginal.exportName("IMG_0001.JPG", contentType: .jpeg) == "IMG_0001")
        // A type the server does not know is stored as `application/octet-stream`, which has
        // no extension to add.
        let unknown = try #require(UTType(mimeType: "application/octet-stream"))
        #expect(NamedOriginal.exportName("model.xyzzy", contentType: unknown) == "model.xyzzy")
        #expect(NamedOriginal.exportName("slides.key", contentType: .pdf) == "slides.key")
        #expect(NamedOriginal.exportName("notes.txt", contentType: nil) == "notes.txt")
    }

    /// A window that stays open on `defaults` while a test drives it; the caller closes it.
    @MainActor static func host(_ view: some View, app: AppModel, defaults: UserDefaults) -> NSWindow {
        let root = view.environment(app).defaultAppStorage(defaults)
        let window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.setContentSize(CGSize(width: 900, height: 600))
        window.orderFrontRegardless()
        return window
    }

    /// Returns once the main queue has run what was queued on it before.
    @MainActor static func mainQueueTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

/// Whether the Original pane shows, switched by a test.
@MainActor @Observable private final class Shown {
    var value = true
}

/// The Original pane of a document with no original, until the test closes it.
private struct PaneHost: View {
    let shown: Shown
    let model: DocumentModel
    let controller: OriginalController

    var body: some View {
        if shown.value {
            OriginalPane(model: model, controller: controller, source: nil, loader: nil, export: {}, quickLook: {})
        } else {
            Color.clear
        }
    }
}
