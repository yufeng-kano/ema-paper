import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if !targetEnvironment(macCatalyst)
import VisionKit
#endif

/// Where a file comes from: Files, Photos, or the document scanner, whose pages become one
/// PDF (docs/ios.md § Screens, *Upload*). An upload and a chat attachment share the three.
/// The Mac has no document scanner (docs/mac.md § Platform): it is never offered there.
enum FileSource: Identifiable {
    case files, photos, scanner
    var id: Self { self }
}

/// The three buttons, for a menu.
struct FileSourceButtons: View {
    @Binding var source: FileSource?

    var body: some View {
        Button("pick.files", systemImage: "folder") { source = .files }
        Button("pick.photos", systemImage: "photo") { source = .photos }
        #if !targetEnvironment(macCatalyst)
        if VNDocumentCameraViewController.isSupported {
            Button("pick.scan", systemImage: "doc.viewfinder") { source = .scanner }
        }
        #endif
    }
}

extension View {
    /// Presents the picker `source` names and hands each picked file, copied to the
    /// temporary directory, to `onPick`. With `onPicks`, Files may pick several at once and
    /// they come together, as one batch.
    func filePickers(source: Binding<FileSource?>, contentTypes: [UTType], onPick: @escaping (PickedFile) -> Void, onError: @escaping (String) -> Void) -> some View {
        modifier(FilePickers(source: source, contentTypes: contentTypes, onPicks: { $0.forEach(onPick) }, allowsMultiple: false, onError: onError))
    }

    func filePickers(source: Binding<FileSource?>, contentTypes: [UTType], onPicks: @escaping ([PickedFile]) -> Void, onError: @escaping (String) -> Void) -> some View {
        modifier(FilePickers(source: source, contentTypes: contentTypes, onPicks: onPicks, allowsMultiple: true, onError: onError))
    }
}

private struct FilePickers: ViewModifier {
    @Binding var source: FileSource?
    let contentTypes: [UTType]
    let onPicks: ([PickedFile]) -> Void
    let allowsMultiple: Bool
    let onError: (String) -> Void
    @State private var photo: PhotosPickerItem?

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: Binding(get: { source == .files }, set: { if !$0 { source = nil } }),
                allowedContentTypes: contentTypes,
                allowsMultipleSelection: allowsMultiple
            ) { result in
                guard case .success(let urls) = result else { return }
                var picked: [PickedFile] = []
                for url in urls {
                    // A copy, made while the security scope is open: the pick outlives neither.
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)")
                    do {
                        try FileManager.default.copyItem(at: url, to: copy)
                        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
                        picked.append(PickedFile(url: copy, name: url.lastPathComponent, mediaType: type?.preferredMIMEType ?? "application/octet-stream"))
                    } catch {
                        onError(error.localizedDescription)
                    }
                }
                if !picked.isEmpty {
                    onPicks(picked)
                }
            }
            .photosPicker(
                isPresented: Binding(get: { source == .photos }, set: { if !$0 { source = nil } }),
                selection: $photo, matching: .images
            )
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                Task {
                    do {
                        guard let image = try await item.loadTransferable(type: PickedImage.self) else { return }
                        let type = UTType(filenameExtension: image.url.pathExtension)
                        onPicks([PickedFile(
                            url: image.url,
                            name: "\(String(localized: "pick.photo_name")).\(image.url.pathExtension)",
                            mediaType: type?.preferredMIMEType ?? "application/octet-stream"
                        )])
                    } catch {
                        onError(error.localizedDescription)
                    }
                }
            }
            .modifier(ScannerCover(source: $source, onPicks: onPicks, onError: onError))
    }
}

/// The document scanner, full screen; nothing on the Mac, which has none.
private struct ScannerCover: ViewModifier {
    @Binding var source: FileSource?
    let onPicks: ([PickedFile]) -> Void
    let onError: (String) -> Void

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
        #else
        content
            .fullScreenCover(isPresented: Binding(get: { source == .scanner }, set: { if !$0 { source = nil } })) {
                DocumentScanner { result in
                    source = nil
                    switch result {
                    case .success(let url?):
                        onPicks([PickedFile(url: url, name: "\(String(localized: "pick.scan_name")).pdf", mediaType: "application/pdf")])
                    case .success(nil):
                        break
                    case .failure(let error):
                        onError(error.localizedDescription)
                    }
                }
                .ignoresSafeArea()
            }
        #endif
    }
}

/// A photo as the file Photos exports, kept in the temporary directory.
private struct PickedImage: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(received.file.pathExtension)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedImage(url: copy)
        }
    }
}

#if !targetEnvironment(macCatalyst)
/// VisionKit's document scanner. Answers the scan as one PDF in the temporary directory,
/// nil when the reader cancelled.
private struct DocumentScanner: UIViewControllerRepresentable {
    let onFinish: (Result<URL?, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: (Result<URL?, Error>) -> Void

        init(onFinish: @escaping (Result<URL?, Error>) -> Void) {
            self.onFinish = onFinish
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pdf")
            let pages = (0..<scan.pageCount).map(scan.imageOfPage(at:))
            do {
                // One PDF page per scanned page, each the size of its image.
                try UIGraphicsPDFRenderer(bounds: .zero).writePDF(to: url) { context in
                    for page in pages {
                        let bounds = CGRect(origin: .zero, size: page.size)
                        context.beginPage(withBounds: bounds, pageInfo: [:])
                        page.draw(in: bounds)
                    }
                }
                onFinish(.success(url))
            } catch {
                onFinish(.failure(error))
            }
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onFinish(.success(nil))
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            onFinish(.failure(error))
        }
    }
}
#endif
