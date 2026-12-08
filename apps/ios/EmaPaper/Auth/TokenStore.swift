import Foundation

/// The grant the app holds: the client id and the token pair, in the Keychain and nowhere
/// else, and the one place a refresh happens (docs/ios.md § Signing in).
///
/// A refresh token is single use, so refreshes are serialized here: requests answered 401
/// at once share one refresh, and one that used a token already replaced takes the new one
/// without refreshing again.
actor TokenStore {
    static let clientKey = "oauth.client_id"
    static let tokensKey = "oauth.tokens"

    private let oauth: OAuthClient
    private let secrets: SecretStore
    private var tokens: Tokens?
    private var refreshing: Task<Tokens, Error>?
    /// Counts the sign-outs: a refresh that began before one does not store what it is issued.
    private var signOuts = 0

    /// Yields each time a refresh was refused and the tokens were deleted.
    nonisolated let signedOut: AsyncStream<Void>
    private let signedOutContinuation: AsyncStream<Void>.Continuation

    init(oauth: OAuthClient, secrets: SecretStore) {
        self.oauth = oauth
        self.secrets = secrets
        tokens = secrets.read(Self.tokensKey).flatMap { try? JSONDecoder().decode(Tokens.self, from: $0) }
        (signedOut, signedOutContinuation) = AsyncStream.makeStream()
    }

    var accessToken: String? { tokens?.accessToken }

    /// The client id, registering the app on its first sign-in.
    func clientID() async throws -> String {
        if let stored = secrets.read(Self.clientKey) {
            return String(decoding: stored, as: UTF8.self)
        }
        let registered = try await oauth.register()
        secrets.write(Self.clientKey, Data(registered.utf8))
        return registered
    }

    /// A client id the server no longer knows: the next sign-in registers again.
    func forgetClient() {
        secrets.delete(Self.clientKey)
    }

    func store(_ issued: Tokens) {
        tokens = issued
        secrets.write(Self.tokensKey, (try? JSONEncoder().encode(issued)) ?? Data())
    }

    /// The access token to send again after `stale` was answered 401.
    func refreshedToken(replacing stale: String) async throws -> String {
        guard let current = tokens else {
            throw SignedOutError()
        }
        if current.accessToken != stale {
            return current.accessToken
        }
        if refreshing == nil {
            refreshing = Task { try await refresh(current) }
        }
        return try await refreshing!.value.accessToken
    }

    private func refresh(_ current: Tokens) async throws -> Tokens {
        defer { refreshing = nil }
        let began = signOuts
        do {
            let issued = try await oauth.refresh(current.refreshToken, clientID: try await clientID())
            if signOuts == began {
                store(issued)
            }
            return issued
        } catch let error as OAuthError where error.error == OAuthError.invalidGrant || error.error == OAuthError.invalidClient {
            if error.error == OAuthError.invalidClient {
                forgetClient()
            }
            deleteTokens()
            signedOutContinuation.yield()
            throw SignedOutError()
        }
    }

    /// Revokes the grant, then deletes the tokens whatever that answered. The client id stays.
    ///
    /// The tokens go first, so no refresh starts from here on. One already out is waited
    /// for, and it is the pair it was issued that is revoked: the one held is spent by then.
    func signOut() async {
        let held = tokens
        signOuts += 1
        deleteTokens()
        let latest = (try? await refreshing?.value) ?? held
        if let latest, let stored = secrets.read(Self.clientKey) {
            try? await oauth.revoke(latest.refreshToken, clientID: String(decoding: stored, as: UTF8.self))
        }
    }

    private func deleteTokens() {
        tokens = nil
        secrets.delete(Self.tokensKey)
    }
}
