import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The original: PDFKit for a PDF and a zoomable image view for an image, on the bytes
/// downloaded to a file (docs/ios.md § The document view).
struct OriginalView: View {
    let model: DocumentModel
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if let file = model.originalFile {
                let type = UTType(filenameExtension: file.pathExtension)
                if type?.conforms(to: .pdf) == true {
                    PDFFileView(file: file).ignoresSafeArea(edges: .bottom)
                } else if type?.conforms(to: .image) == true, let image = UIImage(contentsOfFile: file.path(percentEncoded: false)) {
                    ZoomableImageView(image: image)
                } else {
                    // A file of another kind is the web app's to show (docs/ios.md § Scope).
                    ContentUnavailableView {
                        Label("original.no_preview", systemImage: "doc")
                    } actions: {
                        Button("account.open_web") { openURL(app.config.webURL) }
                    }
                }
            } else if model.isLoadingOriginal {
                ProgressView()
            } else {
                ContentUnavailableView("original.unavailable", systemImage: "doc.questionmark")
            }
        }
        .task { await model.loadOriginal() }
    }
}

private struct PDFFileView: UIViewRepresentable {
    let file: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: file)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

private struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.frame = scrollView.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.addSubview(imageView)
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 8
        scrollView.delegate = context.coordinator
        context.coordinator.imageView = imageView
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {}

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var imageView: UIImageView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    }
}
