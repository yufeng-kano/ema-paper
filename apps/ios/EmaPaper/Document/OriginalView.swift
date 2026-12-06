import AVKit
import PDFKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// How an original is shown, by its type (docs/ios.md § The document view).
enum OriginalKind: Equatable {
    case pdf, image, media, text, other

    /// By the server's media type first, else by the name's extension.
    init(name: String, mediaType: String? = nil) {
        let type = mediaType.flatMap { UTType(mimeType: $0) } ?? UTType(filenameExtension: (name as NSString).pathExtension)
        self = if type?.conforms(to: .pdf) == true {
            .pdf
        } else if type?.conforms(to: .image) == true {
            .image
        } else if type?.conforms(to: .audiovisualContent) == true {
            .media
        } else if type?.conforms(to: .text) == true {
            .text
        } else {
            .other
        }
    }
}

/// The original: PDFKit for a PDF, a zoomable image view for an image, the system's player
/// for a video and an audio file, the text of a text file, and Quick Look and Share for
/// the rest. A kept video or audio file is played as it arrives; everything else is shown
/// from the bytes downloaded to a file.
struct OriginalView: View {
    let model: DocumentModel
    /// The file Quick Look shows.
    @State private var preview: URL?
    /// Whether the system can play the file: nil until it has said.
    @State private var isPlayable: Bool?
    /// A kept video or audio file read in ranges, and whether the player takes it that way:
    /// nil until it has said, false when the file has to be downloaded whole instead.
    @State private var stream: MediaStream?
    @State private var streams: Bool?

    private var isKeptMedia: Bool {
        model.document.kind == "file" && OriginalKind(name: model.document.name, mediaType: model.document.mediaType) == .media
    }

    var body: some View {
        Group {
            if isKeptMedia, streams != false {
                if let stream, streams == true {
                    PlayerView(asset: stream.asset)
                } else {
                    ProgressView()
                }
            } else if let file = model.originalFile {
                switch OriginalKind(name: file.lastPathComponent) {
                case .pdf:
                    PDFFileView(file: file).ignoresSafeArea(edges: .bottom)
                case .image:
                    if let image = UIImage(contentsOfFile: file.path(percentEncoded: false)) {
                        ZoomableImageView(image: image)
                    } else {
                        noPreview(file, title: "original.no_preview", hint: "original.no_preview.hint", systemImage: "photo")
                    }
                case .media:
                    switch isPlayable {
                    case true: PlayerView(asset: AVURLAsset(url: file))
                    case false: noPreview(file, title: "original.cannot_play", hint: "original.cannot_play.hint", systemImage: "play.slash")
                    default: ProgressView()
                    }
                case .text:
                    if let text = try? String(contentsOf: file, encoding: .utf8) {
                        ScrollView {
                            Text(text)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                        }
                    } else {
                        noPreview(file, title: "original.no_preview", hint: "original.no_preview.hint", systemImage: "doc")
                    }
                case .other:
                    noPreview(file, title: "original.no_preview", hint: "original.no_preview.hint", systemImage: "doc")
                }
            } else if model.isLoadingOriginal {
                VStack(spacing: 16) {
                    if let progress = model.originalProgress {
                        ProgressView(value: progress).frame(maxWidth: 240)
                    } else {
                        ProgressView()
                    }
                    Button("action.cancel") { model.cancelOriginal() }
                }
            } else {
                ContentUnavailableView {
                    Label("original.unavailable", systemImage: "doc.questionmark")
                } actions: {
                    Button("action.retry") { Task { await model.loadOriginal() } }
                }
            }
        }
        .quickLookPreview($preview)
        .task {
            if isKeptMedia {
                // Made once: the player keeps the first asset, and an asset without its
                // stream has nobody to answer its reads.
                let stream = self.stream ?? model.mediaStream()
                self.stream = stream
                streams = (try? await stream.asset.load(.isPlayable)) ?? false
                // Read in ranges or not at all: a server that ignores `Range`, and a file
                // the player refuses, are downloaded whole.
                if streams == true {
                    return
                }
            }
            await model.loadOriginal()
        }
        .task(id: model.originalFile) {
            if let file = model.originalFile, OriginalKind(name: file.lastPathComponent) == .media {
                isPlayable = (try? await AVURLAsset(url: file).load(.isPlayable)) ?? false
            }
        }
    }

    private func noPreview(_ file: URL, title: LocalizedStringKey, hint: LocalizedStringKey, systemImage: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(hint)
        } actions: {
            Button("action.quick_look") { preview = file }
            ShareLink("action.share", item: file)
        }
    }
}

/// The system's player, with its own controls, full screen, AirPlay and Picture in Picture.
private struct PlayerView: UIViewControllerRepresentable {
    let asset: AVURLAsset

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        // Sound plays with the ring switch off, as in any player.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let controller = AVPlayerViewController()
        controller.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player?.pause()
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
