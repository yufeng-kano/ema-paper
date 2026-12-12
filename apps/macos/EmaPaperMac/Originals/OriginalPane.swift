import SwiftUI
import UniformTypeIdentifiers

/// The Original pane (docs/ios-originals.md, docs/mac.md § Screens, *Original*): the view
/// picked from the row, its download, failure and the failed parse's note. Its bar — zoom,
/// find, thumbnails and More — is the window's toolbar, which the document's screen builds;
/// export and Quick Look are the screen's too, handed in here for the views' own sheets.
struct OriginalPane: View {
    let model: DocumentModel
    let controller: OriginalController
    /// Nil for a markdown document and a parse whose original was not kept.
    let source: OriginalSource?
    let loader: OriginalLoader?
    let export: () -> Void
    let quickLook: () -> Void

    var body: some View {
        Group {
            if let source, let loader {
                content(source, loader: loader)
                    .task(id: source.path) {
                        if source.downloadsOnOpen {
                            await loader.load()
                        }
                    }
            } else {
                StateSheet(systemImage: "doc.questionmark", title: Text("original.unavailable")) {}
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The pages' grey stops at the toolbar, which keeps the window's own white
        // (docs/mac.md § Design, *The toolbar*): the two tones part them, with no line of
        // ours. Between the toolbar and the note below, the window draws a hairline of its own.
        .background(Color(nsColor: .underPageBackgroundColor), ignoresSafeAreaEdges: [])
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                // A failed parse opens on its original (docs/ios-originals.md § Loading and
                // failure): a line under the title row, a hairline under it. The status in
                // red with its word, as the Files list's chip has it, then what still works
                // in the secondary colour (docs/mac.md § Design, *Colour*).
                if model.document.status == "failed" {
                    HStack(spacing: 6) {
                        Label("document.failed", systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.red)
                        Text("originals.parse_failed.hint")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .frame(height: 30)
                    .accessibilityElement(children: .combine)
                    Divider()
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        // A jump goes when the Original closes, landed or not: one made while the file
        // downloaded must not land the next time the pane opens (docs/ios-originals.md § The
        // jump from the document).
        .onDisappear { controller.dismissReveal() }
    }

    @ViewBuilder
    private func content(_ source: OriginalSource, loader: OriginalLoader) -> some View {
        switch source.viewer {
        case .pdf, .image:
            switch loader.state {
            case .loaded(let file):
                if source.viewer == .pdf {
                    PDFOriginalView(file: file, controller: controller, export: export, quickLook: quickLook)
                } else {
                    ImageOriginalView(file: file, name: model.document.name, controller: controller, export: export, quickLook: quickLook)
                }
            case .loading(let fraction):
                DownloadProgress(fraction: fraction) { loader.cancel() }
            case .failed(let failure):
                // The file gone has no original to show; any other failure is the download's,
                // which Retry may yet bring once the reader is signed in.
                FailureSheet(failure: failure, title: failure == .gone ? Text("original.unavailable") : Text("originals.failure.title")) {
                    loader.reset()
                    Task { await loader.load() }
                }
            case .idle:
                DelayedSpinner()
            }
        case .player:
            MediaOriginalView(model: model, source: source, loader: loader, controller: controller, export: export, quickLook: quickLook)
                .safeAreaInset(edge: .top, spacing: 0) { DownloadBanner(loader: loader) }
        case .text:
            TextOriginalView(source: source)
                .safeAreaInset(edge: .top, spacing: 0) { DownloadBanner(loader: loader) }
        case .noPreview:
            noPreview(loader)
        }
    }

    /// Nothing is downloaded until the reader asks; then Quick Look shows the file in the
    /// pane (docs/ios-originals.md § A file with no preview).
    @ViewBuilder
    private func noPreview(_ loader: OriginalLoader) -> some View {
        switch loader.state {
        case .idle:
            StateSheet(systemImage: glyph, title: Text("originals.no_preview.title"), message: Text("originals.no_preview.body")) {
                Button { Task { await loader.load() } } label: { downloadLabel }
            }
        case .loading(let fraction):
            DownloadProgress(fraction: fraction) { loader.cancel() }
        case .loaded(let file):
            QuickLookView(file: file)
        case .failed(let failure):
            FailureSheet(failure: failure, title: Text("originals.no_preview.title")) {
                loader.reset()
                Task { await loader.load() }
            }
        }
    }

    private var downloadLabel: Text {
        if let size = model.document.sizeBytes {
            Text("originals.download.size \(OriginalFacts.size(size))")
        } else {
            Text("originals.download")
        }
    }

    /// The file's own glyph, by its type.
    private var glyph: String {
        guard let type = OriginalKind.type(name: model.document.name, mediaType: model.document.mediaType) else {
            return "doc"
        }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .spreadsheet) { return "tablecells" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
        if type.conforms(to: .sourceCode) || type.conforms(to: .html) { return "chevron.left.forwardslash.chevron.right" }
        if type.conforms(to: .font) { return "textformat" }
        return "doc"
    }
}
