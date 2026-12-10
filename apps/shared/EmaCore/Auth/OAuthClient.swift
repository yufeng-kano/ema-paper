import Foundation

struct Tokens: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
}

/// An `/oauth/*` refusal, in RFC form: `{"error", "error_description"}` (docs/auth.md § 4).
struct OAuthError: Error, Equatable, Sendable {
    let error: String
    let description: String

    static let invalidGrant = "invalid_grant"
    static let invalidClient = "invalid_client"
    static let unauthorizedClient = "unauthorized_client"
}

extension OAuthError: LocalizedError {
    var errorDescription: String? {
        description.isEmpty ? String(localized: "error.signin_failed", table: "Core") : description
    }
}

/// The sign-in was returned to the app with a `state` it did not send, or with no code.
struct OAuthCallbackError: LocalizedError {
    var errorDescription: String? { String(localized: "error.signin_failed", table: "Core") }
}

/// The app as a public client of the API's authorization server (docs/ios.md § Signing in).
struct OAuthClient: Sendable {
    let config: AppConfig
    let session: URLSession

    func register() async throws -> String {
        struct Registration: Encodable {
            let client_name: String
            let redirect_uris: [String]
        }
        struct Registered: Decodable {
            let client_id: String
        }
        var request = URLRequest(url: config.apiURL.appending(path: "/oauth/register"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            Registration(client_name: "Ema Paper iOS", redirect_uris: [config.redirectURI])
        )
        do {
            let registered: Registered = try await answer(to: request)
            return registered.client_id
        } catch let error as OAuthError where error.error.hasPrefix("invalid_") {
            // The deployment does not take this app's redirect URI: the server's text
            // about it is for whoever runs the server, not for the reader.
            throw OAuthError(error: error.error, description: String(localized: "error.signin_unavailable", table: "Core"))
        }
    }

    func authorizeURL(clientID: String, pkce: PKCE) -> URL {
        var components = URLComponents(
            url: config.apiURL.appending(path: "/oauth/authorize"), resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: pkce.state),
        ]
        return components.url!
    }

    /// The code the authorization server sent back, once `state` is the one this sign-in
    /// sent. An `error` answer, a missing code or another `state` is refused.
    static func code(fromCallback url: URL, state: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        guard value("state") == state, value("error") == nil, let code = value("code"), !code.isEmpty else {
            throw OAuthCallbackError()
        }
        return code
    }

    func redeem(code: String, verifier: String, clientID: String) async throws -> Tokens {
        try await token([
            "grant_type": "authorization_code",
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": config.redirectURI,
            "client_id": clientID,
        ])
    }

    /// The native sign-in: a provider's ID token traded for the app's own tokens (RFC 8693,
    /// docs/auth.md § 4, Native sign-in). `nonce` is the raw one, whose hash the provider got.
    func exchange(idToken: String, provider: String, nonce: String, authorizationCode: String?, clientID: String) async throws -> Tokens {
        var fields = [
            "grant_type": "urn:ietf:params:oauth:grant-type:token-exchange",
            "subject_token": idToken,
            "subject_token_type": "urn:ietf:params:oauth:token-type:id_token",
            "provider": provider,
            "nonce": nonce,
            "client_id": clientID,
        ]
        fields["authorization_code"] = authorizationCode
        do {
            return try await token(fields)
        } catch let error as OAuthError where error.error == "invalid_request" || error.error == OAuthError.unauthorizedClient {
            // The deployment does not take this provider or this client: its text is for
            // whoever runs the server, not for the reader.
            throw OAuthError(error: error.error, description: String(localized: "error.signin_unavailable", table: "Core"))
        }
    }

    func refresh(_ refreshToken: String, clientID: String) async throws -> Tokens {
        try await token([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": clientID,
        ])
    }

    /// RFC 7009. Always answered 200, so nothing is read from it.
    func revoke(_ token: String, clientID: String) async throws {
        _ = try await session.data(for: form("/oauth/revoke", ["token": token, "client_id": clientID]))
    }

    private func token(_ fields: [String: String]) async throws -> Tokens {
        struct Issued: Decodable {
            let access_token: String
            let refresh_token: String
        }
        let issued: Issued = try await answer(to: form("/oauth/token", fields))
        return Tokens(accessToken: issued.access_token, refreshToken: issued.refresh_token)
    }

    private func form(_ path: String, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: config.apiURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // URLComponents leaves `+` as it is, which a form reads as a space.
        var components = URLComponents()
        components.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        return request
    }

    private struct Refusal: Decodable {
        let error: String
        let error_description: String?
    }

    private func answer<T: Decodable>(to request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            let refusal = try? JSONDecoder().decode(Refusal.self, from: data)
            throw OAuthError(error: refusal?.error ?? "server_error", description: refusal?.error_description ?? "")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
