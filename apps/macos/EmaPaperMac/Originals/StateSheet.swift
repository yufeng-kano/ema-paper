import SwiftUI
import UniformTypeIdentifiers

/// The state sheet every original's view uses for a failure, a password or a file with no
/// preview, and the document's own empty states: a glyph, a title, the cause and the actions
/// under it (docs/ios-originals.md § Loading and failure), at docs/mac.md § Design's sizes —
/// the title 17 pt semibold, the cause 13 pt in the secondary colour. The system's empty
/// view holds them: the title row over it stays without a hairline, as over the Files list.
struct StateSheet<Actions: View>: View {
    let systemImage: String
    let title: Text
    let message: Text?
    @ViewBuilder var actions: () -> Actions

    init(systemImage: String, title: Text, message: Text? = nil, @ViewBuilder actions: @escaping () -> Actions) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.actions = actions
    }

    var body: some View {
        ContentUnavailableView {
            Label {
                title
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
            } icon: {
                Image(systemName: systemImage)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.tertiary)
            }
        } description: {
            if let message {
                message
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        } actions: {
            actions()
        }
    }
}

/// The state sheet for a download that failed, by its cause.
struct FailureSheet: View {
    let failure: OriginalFailure
    let title: Text
    let retry: () -> Void

    var body: some View {
        StateSheet(systemImage: glyph, title: title, message: cause) {
            if failure != .gone, failure != .signedOut {
                Button("action.retry", action: retry)
            }
        }
    }

    private var glyph: String {
        switch failure {
        case .network: "wifi.exclamationmark"
        case .signedOut: "person.crop.circle.badge.exclamationmark"
        case .gone: "doc.questionmark"
        case .stopped: "stop.circle"
        case .refused: "exclamationmark.triangle"
        }
    }

    private var cause: Text {
        switch failure {
        case .network: Text("originals.failure.network")
        case .signedOut: Text("error.signed_out")
        case .gone: Text("originals.failure.gone")
        case .stopped: Text("originals.failure.stopped")
        case .refused(let message): Text(verbatim: message)
        }
    }
}

/// While an original downloads: a bar once its length is known, a spinner before, and
/// Cancel.
struct DownloadProgress: View {
    let fraction: Double?
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            if let fraction {
                ProgressView(value: fraction).frame(maxWidth: 240)
            } else {
                ProgressView()
            }
            Button("action.cancel", action: cancel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("originals.opening"))
    }
}

/// A download the reader asked for while the view shows something else — a streamed video,
/// a text file's first bytes, the document while its original downloads for export — over
/// that view: the bar, and Cancel, in a slim row on the content's white with a hairline
/// under it.
struct DownloadBanner: View {
    let loader: OriginalLoader

    var body: some View {
        if case .loading(let fraction) = loader.state {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if let fraction {
                        ProgressView(value: fraction)
                            .controlSize(.small)
                    } else {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button("action.cancel") { loader.cancel() }
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .frame(height: 34)
                Divider()
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}

/// A spinner that shows once the wait has taken 0.4 s.
struct DelayedSpinner: View {
    @State private var shows = false

    var body: some View {
        ProgressView()
            .opacity(shows ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                shows = true
            }
            .accessibilityLabel(Text("originals.opening"))
    }
}

/// The original's bytes for the system's exporter, read from the downloaded file: the file
/// exported is the server's, never a copy PDFKit re-wrote (docs/ios-originals.md § Export).
struct OriginalFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.item] }

    let file: URL

    init(file: URL) {
        self.file = file
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.featureUnsupported)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: file, options: [])
    }
}

/// A pill at the pane's foot: the page indicator, the way back and the editor's notes sit on
/// it. A slim capsule of material with a hairline, 12 pt (docs/mac.md § Design): it reads
/// over a page, the pages' grey and the text alike.
struct PanePill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(minHeight: 26)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.08), radius: 4, y: 1)
    }
}
