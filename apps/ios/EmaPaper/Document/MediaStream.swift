@preconcurrency import AVFoundation
import os
import UniformTypeIdentifiers

/// Feeds the system's player a kept file in the ranges it asks for, from `…/file` with the
/// bearer token in a header, so a video starts before it has all arrived and a seek reads
/// only what it needs (docs/ios.md § The document view).
final class MediaStream: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    /// What a ranged answer says of the whole file.
    struct Information: Equatable {
        /// The uniform type identifier of the answer's media type.
        let contentType: String?
        let length: Int64
    }

    /// A scheme of the app's own, so that every read of the asset comes here. The address
    /// names nothing and carries no token.
    let asset: AVURLAsset
    private let api: APIClient
    private let path: String
    private let tasks = OSAllocatedUnfairLock<[ObjectIdentifier: Task<Void, Never>]>(initialState: [:])

    init(api: APIClient, path: String, fileExtension: String) {
        self.api = api
        self.path = path
        asset = AVURLAsset(url: URL(string: "emapaper-media://file/original.\(fileExtension)")!)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: DispatchQueue(label: "emapaper.media-stream"))
    }

    /// The `Range` header for `length` bytes from `offset`, or for all that follow it.
    static func rangeHeader(offset: Int64, length: Int64, toEnd: Bool) -> String {
        toEnd ? "bytes=\(offset)-" : "bytes=\(offset)-\(offset + length - 1)"
    }

    /// The whole file's type and length from a 206 answer; nil for any other answer, a 200
    /// included: a server that ignores `Range` cannot be streamed from.
    static func information(from response: HTTPURLResponse) -> Information? {
        guard response.statusCode == 206,
              let total = response.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap({ Int64($0) })
        else {
            return nil
        }
        let mediaType = response.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return Information(contentType: mediaType.flatMap { UTType(mimeType: $0)?.identifier }, length: total)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let wanted = loadingRequest.dataRequest else {
            return false
        }
        var request = api.request("GET", path)
        request.setValue(
            Self.rangeHeader(
                offset: wanted.currentOffset,
                length: Int64(wanted.requestedLength) - (wanted.currentOffset - wanted.requestedOffset),
                toEnd: wanted.requestsAllDataToEndOfResource
            ),
            forHTTPHeaderField: "Range"
        )
        let id = ObjectIdentifier(loadingRequest)
        let task = Task { [api, tasks] in
            do {
                let (bytes, response) = try await api.bytes(for: request)
                guard let information = Self.information(from: response) else {
                    throw URLError(.badServerResponse)
                }
                if let asked = loadingRequest.contentInformationRequest {
                    asked.contentType = information.contentType
                    asked.contentLength = information.length
                    asked.isByteRangeAccessSupported = true
                }
                var buffer = Data()
                for try await byte in bytes {
                    buffer.append(byte)
                    if buffer.count >= 1 << 16 {
                        wanted.respond(with: buffer)
                        buffer.removeAll(keepingCapacity: true)
                    }
                }
                wanted.respond(with: buffer)
                loadingRequest.finishLoading()
            } catch {
                // A read the player gave up on has nobody to tell.
                if !Task.isCancelled {
                    loadingRequest.finishLoading(with: error)
                }
            }
            tasks.withLock { $0[id] = nil }
        }
        tasks.withLock { $0[id] = task }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        tasks.withLock { $0.removeValue(forKey: ObjectIdentifier(loadingRequest)) }?.cancel()
    }
}
