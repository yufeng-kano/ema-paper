import Foundation
import Observation
import UniformTypeIdentifiers

/// Why an original could not be read (docs/ios-originals.md § Loading and failure).
enum OriginalFailure: Equatable, Sendable {
    /// No answer, or a 5xx.
    case network
    /// A 401 after the refresh, or no tokens.
    case signedOut
    /// A 404.
    case gone
    /// The reader pressed Cancel.
    case stopped
    /// Any other refusal, with the message to show.
    case refused(String)

    init(_ error: Error) {
        switch error {
        case is SignedOutError:
            self = .signedOut
        case is CancellationError:
            self = .stopped
        case let error as URLError where error.code == .cancelled:
            self = .stopped
        case is URLError:
            self = .network
        case let error as APIError:
            self = switch error.status {
            case 401: .signedOut
            case 404: .gone
            case 500...: .network
            default: .refused(error.localizedDescription)
            }
        default:
            self = .refused(error.localizedDescription)
        }
    }
}

/// Downloads one original to a file in the temporary directory, with its progress; kept by
/// the document's controller so a switch of view does not download it again.
@MainActor
@Observable
final class OriginalLoader {
    enum State: Equatable {
        case idle
        /// The part arrived; nil while the length is not known.
        case loading(Double?)
        case loaded(URL)
        case failed(OriginalFailure)
    }

    let source: OriginalSource
    private(set) var state: State = .idle
    /// The type the server answered with, else the row's.
    private(set) var contentType: UTType?

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let caches: AccountCaches
    @ObservationIgnored private let documentID: Int
    @ObservationIgnored private let name: String
    @ObservationIgnored private var task: Task<Void, Never>?

    init(source: OriginalSource, document: Library.Document, api: APIClient, caches: AccountCaches) {
        self.source = source
        self.api = api
        self.caches = caches
        documentID = document.id
        name = document.name
        contentType = OriginalKind.type(name: document.name, mediaType: document.mediaType)
    }

    var file: URL? {
        if case .loaded(let file) = state { file } else { nil }
    }

    var isLoading: Bool {
        if case .loading = state { true } else { false }
    }

    /// Downloads the file unless it is here or on its way; returns once it has settled.
    func load() async {
        if file != nil {
            return
        }
        if let task {
            await task.value
            return
        }
        state = .loading(nil)
        let task = Task { [api, caches, documentID, name, source] in
            do {
                let (file, response) = try await api.download(source.path) { fraction in
                    Task { @MainActor [weak self] in
                        if case .loading = self?.state { self?.state = .loading(fraction) }
                    }
                }
                // Each view and Quick Look reads the type from the extension, which the
                // server's media type names.
                let answered = response.value(forHTTPHeaderField: "Content-Type")
                let type = OriginalKind.type(name: name, mediaType: answered)
                let fileExtension = type?.preferredFilenameExtension ?? (name as NSString).pathExtension
                let kept = caches.originalFile(documentID: documentID, fileExtension: fileExtension.isEmpty ? "bin" : fileExtension)
                try? FileManager.default.removeItem(at: kept)
                try FileManager.default.moveItem(at: file, to: kept)
                if let type {
                    self.contentType = type
                }
                self.state = .loaded(kept)
            } catch {
                self.state = .failed(Task.isCancelled ? .stopped : OriginalFailure(error))
            }
        }
        self.task = task
        await task.value
        self.task = nil
    }

    func cancel() {
        task?.cancel()
    }

    /// After a failure: forgets it, for a Try Again.
    func reset() {
        if case .failed = state {
            state = .idle
        }
    }
}
