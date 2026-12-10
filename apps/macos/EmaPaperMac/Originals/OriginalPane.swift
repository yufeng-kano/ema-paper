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
                ContentUnavailableView("original.unavailable", systemImage: "doc.questionmark")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .underPageBackgroundColor))
        .safeAreaInset(edge: .top, spacing: 0) {
            // A failed parse opens on its original (docs/ios-originals.md § Loading and failure).
            if model.document.status == "failed" {
                VStack(spacing: 0) {
                    Label("originals.parse_failed", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    Divider()
                }
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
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
                FailureSheet(failure: failure, title: Text("original.unavailable")) {
                    loader.reset()
                    Task { await loader.load() }
                }
            case .idle:
                DelayedSpinner()
            }
        case .player:
            MediaOriginalView(model: model, source: source, loader: loader, controller: controller, export: export, quickLook: quickLook)
                .safeAreaInset(edge: .top, spacing: 0) { downloadBanner(loader) }
        case .text:
            TextOriginalView(source: source)
                .safeAreaInset(edge: .top, spacing: 0) { downloadBanner(loader) }
        case .noPreview:
            noPreview(loader)
        }
    }

    /// A download the reader asked for while the view shows something else: a streamed
    /// video, a text file's first bytes.
    @ViewBuilder
    private func downloadBanner(_ loader: OriginalLoader) -> some View {
        if case .loading(let fraction) = loader.state {
            HStack(spacing: 12) {
                if let fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("action.cancel") { loader.cancel() }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor))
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
                    .buttonStyle(.borderedProminent)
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
