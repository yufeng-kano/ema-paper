import Foundation
@testable import EmaPaper

/// No test reaches a network (docs/ios.md § Tests): every `URLSession` here runs on this
/// protocol, which answers from a handler the test registered for its own host. Tests run
/// in parallel, so each uses a host of its own.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Answer: Sendable {
        var status = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body = Data()

        static func json(_ text: String, status: Int = 200) -> Answer {
            Answer(status: status, body: Data(text.utf8))
        }
    }

    typealias Handler = @Sendable (URLRequest, Data) -> Answer

    private static let handlers = Locked<[String: Handler]>([:])

    /// A session and a config whose requests to a fresh host go to `handler`.
    static func session(_ handler: @escaping Handler) -> (URLSession, AppConfig) {
        let host = "\(UUID().uuidString.lowercased()).invalid"
        handlers.withLock { $0[host] = handler }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let config = AppConfig(
            apiURL: URL(string: "https://\(host)")!,
            webURL: URL(string: "https://web.\(host)")!,
            redirectURI: "emapaper-test://oauth/callback"
        )
        return (URLSession(configuration: configuration), config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // URLSession hands a protocol the body as a stream, never as `httpBody`.
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(buffer, count: read)
            }
            stream.close()
        }
        guard let url = request.url, let handler = Self.handlers.withLock({ $0[url.host() ?? ""] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let answer = handler(request, body)
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// The Keychain's stand-in.
final class MemorySecrets: SecretStore {
    private let values = Locked<[String: Data]>([:])

    init(clientID: String? = nil, tokens: Tokens? = nil) {
        if let clientID {
            write(TokenStore.clientKey, Data(clientID.utf8))
        }
        if let tokens {
            write(TokenStore.tokensKey, try! JSONEncoder().encode(tokens))
        }
    }

    func read(_ key: String) -> Data? { values.withLock { $0[key] } }
    func write(_ key: String, _ value: Data) { values.withLock { $0[key] = value } }
    func delete(_ key: String) { values.withLock { $0[key] = nil } }
}

/// A form body's fields.
func formFields(_ body: Data) -> [String: String] {
    var components = URLComponents()
    components.percentEncodedQuery = String(decoding: body, as: UTF8.self)
    return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
}

/// A value several threads of a test touch: what a stub handler records.
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) {
        self.value = value
    }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
