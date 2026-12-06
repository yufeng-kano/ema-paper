import CryptoKit
import Foundation

/// One sign-in's PKCE pair and `state` (RFC 7636, S256).
struct PKCE: Sendable {
    let verifier: String
    let state: String

    init() {
        verifier = PKCE.randomURLSafe(byteCount: 32)
        state = PKCE.randomURLSafe(byteCount: 16)
    }

    init(verifier: String, state: String) {
        self.verifier = verifier
        self.state = state
    }

    var challenge: String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
    }

    private static func randomURLSafe(byteCount: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<byteCount).map { _ in UInt8.random(in: .min ... .max, using: &generator) }).base64URLEncoded
    }
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
