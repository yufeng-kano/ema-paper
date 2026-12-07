import CryptoKit
import Foundation

/// One native sign-in's nonce: the provider gets its SHA-256 in hex, the server the raw value
/// (docs/ios.md § Signing in).
struct Nonce: Sendable {
    let raw: String

    init() {
        raw = PKCE.randomURLSafe(byteCount: 32)
    }

    var hashed: String {
        SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Google's sign-in for installed apps, with the deployment's iOS client: its page in the
/// web authentication session, then its code redeemed with the PKCE verifier and no secret.
/// Only the ID token is kept (docs/ios.md § Signing in).
struct GoogleSignIn: Sendable {
    static let authorizeURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!

    let clientID: String
    let session: URLSession
    var tokenURL = GoogleSignIn.tokenURL

    /// The client id reversed, `com.googleusercontent.apps.<id>`, which Google returns to.
    var callbackScheme: String {
        clientID.split(separator: ".").reversed().joined(separator: ".")
    }

    var redirectURI: String {
        "\(callbackScheme):/oauth2callback"
    }

    func authorizeURL(pkce: PKCE, nonce: Nonce) -> URL {
        var components = URLComponents(url: Self.authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: "openid email profile"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "nonce", value: nonce.hashed),
        ]
        return components.url!
    }

    /// The ID token for the code Google sent back, once `state` is this sign-in's.
    func idToken(fromCallback url: URL, pkce: PKCE) async throws -> String {
        let code = try OAuthClient.code(fromCallback: url, state: pkce.state)
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: pkce.verifier),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
        ]
        // URLComponents leaves `+` as it is, which a form reads as a space.
        request.httpBody = Data((components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        struct Issued: Decodable {
            let id_token: String
        }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let issued = try? JSONDecoder().decode(Issued.self, from: data) else {
            throw OAuthCallbackError()
        }
        return issued.id_token
    }
}
