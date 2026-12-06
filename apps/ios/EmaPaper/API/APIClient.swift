import Foundation
import os

/// Every request the app makes to the API (docs/ios.md § The API client).
actor APIClient {
    let config: AppConfig
    private let session: URLSession
    private let tokens: TokenStore

    init(config: AppConfig, session: URLSession, tokens: TokenStore) {
        self.config = config
        self.session = session
        self.tokens = tokens
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            // The API writes ISO 8601 with microseconds, which the system's parser refuses:
            // the fraction is dropped, a second being all the app shows.
            let text = try decoder.singleValueContainer().decode(String.self)
            let whole = text.replacing(/\.\d+/, with: "")
            guard let date = try? Date(whole, strategy: .iso8601) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a date: \(text)"))
            }
            return date
        }
        return decoder
    }()

    // MARK: Requests

    nonisolated func request(_ method: String, _ path: String, query: [URLQueryItem] = []) -> URLRequest {
        var components = URLComponents(url: config.apiURL, resolvingAgainstBaseURL: false)!
        components.path += path
        if !query.isEmpty {
            components.queryItems = query
        }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        return request
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try Self.decoder.decode(T.self, from: try await data(for: request("GET", path, query: query)).0)
    }

    /// A JSON body in, a JSON answer out.
    func send<T: Decodable>(_ method: String, _ path: String, json body: some Encodable & Sendable) async throws -> T {
        var request = request(method, path)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try Self.decoder.decode(T.self, from: try await data(for: request).0)
    }

    /// The answer's body once the request succeeded; an `APIError` for any other status.
    @discardableResult
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await authorized(request) { [session] in try await session.data(for: $0) }
        guard (200..<300).contains(response.statusCode) else {
            throw APIError(status: response.statusCode, body: data)
        }
        return (data, response)
    }

    /// A body sent from a file on disk, never from memory.
    func upload(_ request: URLRequest, fromFile file: URL) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await authorized(request) { [session] in try await session.upload(for: $0, fromFile: file) }
        guard (200..<300).contains(response.statusCode) else {
            throw APIError(status: response.statusCode, body: data)
        }
        return (data, response)
    }

    /// The answer's body in the pieces the session receives it in, whatever its status, for
    /// a caller that reads a large body without holding it or walking it byte by byte.
    /// Dropping the stream, or cancelling the task that reads it, cancels the request.
    func chunks(for request: URLRequest) async throws -> (AsyncThrowingStream<Data, Error>, HTTPURLResponse) {
        try await authorized(request) { [session] request in
            let (chunks, feed) = AsyncThrowingStream.makeStream(of: Data.self, throwing: Error.self)
            let task = session.dataTask(with: request)
            let delegate = ChunkDelegate(feed: feed)
            task.delegate = delegate
            feed.onTermination = { _ in task.cancel() }
            let response = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { answered in
                    delegate.answered.withLock { $0 = answered }
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
            return (chunks, response)
        }
    }

    /// The answer's body as a file in the temporary directory, which the caller moves or
    /// deletes. `progress` hears the part written so far, when the answer says its length.
    func download(_ path: String, progress: @Sendable (Double) -> Void = { _ in }) async throws -> (URL, HTTPURLResponse) {
        let (chunks, response) = try await chunks(for: request("GET", path))
        guard (200..<300).contains(response.statusCode) else {
            var body = Data()
            for try await chunk in chunks {
                body.append(chunk)
            }
            throw APIError(status: response.statusCode, body: body)
        }
        let kept = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        FileManager.default.createFile(atPath: kept.path(percentEncoded: false), contents: nil)
        do {
            let handle = try FileHandle(forWritingTo: kept)
            defer { try? handle.close() }
            var written: Int64 = 0
            for try await chunk in chunks {
                try handle.write(contentsOf: chunk)
                written += Int64(chunk.count)
                if response.expectedContentLength > 0 {
                    progress(Double(written) / Double(response.expectedContentLength))
                }
            }
            // A cancelled read ends the stream without an error.
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: kept)
            throw error
        }
        return (kept, response)
    }

    /// An SSE stream's events, until the server ends it or the consumer stops reading.
    nonisolated func events(_ path: String, after: Int) -> AsyncThrowingStream<SSEEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = request("GET", path, query: [URLQueryItem(name: "after", value: String(after))])
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    // Longer than the server's keepalive, so an idle stream is not a dead one.
                    request.timeoutInterval = 60
                    let (bytes, response) = try await authorized(request) { [session] in try await session.bytes(for: $0) }
                    guard response.statusCode == 200 else {
                        var body = Data()
                        for try await byte in bytes.prefix(65536) {
                            body.append(byte)
                        }
                        throw APIError(status: response.statusCode, body: body)
                    }
                    var parser = SSEParser()
                    var line: [UInt8] = []
                    for try await byte in bytes {
                        line.append(byte)
                        if byte == UInt8(ascii: "\n") {
                            for event in parser.feed(line) {
                                continuation.yield(event)
                            }
                            line.removeAll(keepingCapacity: true)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: The bearer

    /// Sends `request` with the access token and the header every mutation needs. A 401
    /// refreshes once and sends it again (docs/ios.md § Signing in, *Refreshing*).
    private func authorized<Body: Sendable>(
        _ request: URLRequest,
        run: @Sendable (URLRequest) async throws -> (Body, URLResponse)
    ) async throws -> (Body, HTTPURLResponse) {
        guard let token = await tokens.accessToken else {
            throw SignedOutError()
        }
        var request = request
        request.setValue("EmaPaper-iOS", forHTTPHeaderField: "X-Requested-With")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        var (body, response) = try await run(request)
        if (response as? HTTPURLResponse)?.statusCode == 401 {
            let fresh = try await tokens.refreshedToken(replacing: token)
            request.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
            (body, response) = try await run(request)
        }
        guard let response = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (body, response)
    }
}

/// Hands one data task's answer and then its body, piece by piece, to `APIClient.chunks`.
private final class ChunkDelegate: NSObject, URLSessionDataDelegate, Sendable {
    let answered = OSAllocatedUnfairLock<CheckedContinuation<URLResponse, Error>?>(initialState: nil)
    private let feed: AsyncThrowingStream<Data, Error>.Continuation

    init(feed: AsyncThrowingStream<Data, Error>.Continuation) {
        self.feed = feed
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        answered.withLock { $0.take() }?.resume(returning: response)
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        feed.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // A request that failed before any answer.
        answered.withLock { $0.take() }?.resume(throwing: error ?? URLError(.badServerResponse))
        feed.finish(throwing: error)
    }
}
