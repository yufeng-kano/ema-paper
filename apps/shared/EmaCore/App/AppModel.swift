import Foundation
import Observation

/// The app's one piece of shared state: whether a reader is signed in, and who.
@MainActor
@Observable
final class AppModel {
    private static let userIDKey = "account.user_id"

    let config: AppConfig
    let api: APIClient
    private let oauth: OAuthClient
    /// Nil when the deployment has no Google client of type iOS.
    let google: GoogleSignIn?
    private let tokens: TokenStore
    private let defaults: UserDefaults
    let caches: AccountCaches

    private(set) var isSignedIn: Bool
    private(set) var isSigningIn = false
    /// `GET /api/me`, nil until it answered.
    private(set) var me: Me?
    /// The signed-in reader's library; nil on the sign-in screen.
    private(set) var library: LibraryModel?
    var error: String?
    /// The reader agreed, on this device and for this account, to their content going to
    /// the model providers (docs/ios.md § Screens, *The AI notice*).
    private(set) var hasAIConsent = false
    /// The documents last opened on this device, newest first, at most eight: the Mac's File ›
    /// Open Recent and its search palette's empty state (docs/mac.md § Windows and menus,
    /// *The main window*). Kept per account in the defaults, forgotten at sign-out.
    private(set) var recentDocuments: [Int] = []

    init(config: AppConfig, session: URLSession, secrets: SecretStore, defaults: UserDefaults = .standard, caches: AccountCaches = AccountCaches(), googleTokenURL: URL = GoogleSignIn.tokenURL) {
        self.config = config
        self.defaults = defaults
        self.caches = caches
        oauth = OAuthClient(config: config, session: session)
        google = config.googleClientID.map { GoogleSignIn(clientID: $0, session: session, tokenURL: googleTokenURL) }
        tokens = TokenStore(oauth: oauth, secrets: secrets)
        api = APIClient(config: config, session: session, tokens: tokens)
        // Read here, not through the actor, so the first frame is the right screen. A
        // signed-out launch sends no request.
        isSignedIn = secrets.read(TokenStore.tokensKey) != nil
        hasAIConsent = cachedUserID.map { defaults.bool(forKey: "ai.consent.\($0)") } ?? false
        recentDocuments = cachedUserID.flatMap { defaults.array(forKey: "recent.documents.\($0)") as? [Int] } ?? []
        if isSignedIn {
            library = LibraryModel(api: api, caches: caches, cachedUserID: cachedUserID)
        }
    }

    /// The user id the caches on disk belong to, nil when there are none to show.
    var cachedUserID: Int? {
        defaults.object(forKey: Self.userIDKey) as? Int
    }

    /// Runs for the app's life: a refused refresh anywhere shows the sign-in screen.
    func watchSignOut() async {
        for await _ in tokens.signedOut {
            leave()
        }
    }

    /// The web sign-in (docs/ios.md § Signing in). `authenticate` opens the authorization
    /// page in the system's web authentication session and returns the callback URL.
    func signIn(authenticate: (URL) async throws -> URL) async {
        await signIn { clientID in
            let pkce = PKCE()
            let callback: URL
            do {
                callback = try await authenticate(self.oauth.authorizeURL(clientID: clientID, pkce: pkce))
            } catch {
                return nil  // the reader closed the sheet
            }
            let code = try OAuthClient.code(fromCallback: callback, state: pkce.state)
            return try await self.oauth.redeem(code: code, verifier: pkce.verifier, clientID: clientID)
        }
    }

    /// Google's native sign-in. `authenticate` opens Google's page in the web authentication
    /// session and returns the callback URL on the scheme it is given.
    func signInWithGoogle(authenticate: (URL, String) async throws -> URL) async {
        guard let google else { return }
        await signIn { clientID in
            let pkce = PKCE()
            let nonce = Nonce()
            let callback: URL
            do {
                callback = try await authenticate(google.authorizeURL(pkce: pkce, nonce: nonce), google.callbackScheme)
            } catch {
                return nil  // the reader closed the page
            }
            let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if items.contains(where: { $0.name == "error" && $0.value == "access_denied" }) {
                return nil  // the reader cancelled on Google's page
            }
            let idToken = try await google.idToken(fromCallback: callback, pkce: pkce)
            return try await self.trade(idToken: idToken, provider: "google", nonce: nonce, authorizationCode: nil, clientID: clientID)
        }
    }

    /// Apple's native sign-in, once its sheet answered: the identity token and the code
    /// of the credential, and the raw nonce whose hash the request carried.
    func signInWithApple(identityToken: String, authorizationCode: String?, nonce: Nonce) async {
        await signIn { clientID in
            try await self.trade(idToken: identityToken, provider: "apple", nonce: nonce, authorizationCode: authorizationCode, clientID: clientID)
        }
    }

    /// The native sign-in's trade at the token endpoint. A client the server no longer
    /// knows, or one registered for another redirect URI, registers again and trades once
    /// more: the reader has signed in to the provider already, and its token is still good.
    private func trade(idToken: String, provider: String, nonce: Nonce, authorizationCode: String?, clientID: String) async throws -> Tokens {
        do {
            return try await oauth.exchange(idToken: idToken, provider: provider, nonce: nonce.raw, authorizationCode: authorizationCode, clientID: clientID)
        } catch let refusal as OAuthError where refusal.error == OAuthError.invalidClient || refusal.error == OAuthError.unauthorizedClient {
            await tokens.forgetClient()
            let registered = try await tokens.clientID()
            return try await oauth.exchange(idToken: idToken, provider: provider, nonce: nonce.raw, authorizationCode: authorizationCode, clientID: registered)
        }
    }

    /// What every sign-in shares: the registered client, its tokens kept, the library
    /// opened. `obtain` answers nil when the reader closed the sheet.
    private func signIn(obtain: (String) async throws -> Tokens?) async {
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            let clientID = try await tokens.clientID()
            let issued: Tokens
            do {
                guard let obtained = try await obtain(clientID) else { return }
                issued = obtained
            } catch let refusal as OAuthError where refusal.error == OAuthError.invalidClient || refusal.error == OAuthError.unauthorizedClient {
                // A client the server no longer knows, or one registered for another
                // redirect URI: the next sign-in registers again.
                await tokens.forgetClient()
                throw refusal
            }
            await tokens.store(issued)
            error = nil
            library = LibraryModel(api: api, caches: caches, cachedUserID: nil)
            isSignedIn = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    func loadMe() async {
        do {
            let answer: Me = try await api.get("/api/me")
            if cachedUserID != answer.user.id {
                // Another account's caches are never shown (docs/ios.md § Caches).
                caches.deleteAll()
                defaults.set(answer.user.id, forKey: Self.userIDKey)
            }
            me = answer
            hasAIConsent = defaults.bool(forKey: "ai.consent.\(answer.user.id)")
            recentDocuments = defaults.array(forKey: "recent.documents.\(answer.user.id)") as? [Int] ?? []
            library?.userID = answer.user.id
            error = nil
        } catch is SignedOutError {
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// `loadMe`, tried again while it has never answered, with a wait that doubles up to
    /// 30 s. The caller runs it while the app shows and cancels it when it does not.
    func loadMeUntilAnswered(firstWait: Duration = .seconds(1)) async {
        await loadMe()
        var wait = firstWait
        while me == nil, isSignedIn, !Task.isCancelled {
            do {
                try await Task.sleep(for: wait)
            } catch {
                return  // the app left the front
            }
            wait = min(wait * 2, .seconds(30))
            await loadMe()
        }
    }

    func signOut() async {
        await tokens.signOut()
        leave()
    }

    /// Remembered per user id: another account on this device is asked again.
    func agreeToAI() {
        guard let id = me?.user.id else {
            return
        }
        defaults.set(true, forKey: "ai.consent.\(id)")
        hasAIConsent = true
    }

    /// Puts `documentID` first in `recentDocuments`.
    func noteOpened(_ documentID: Int) {
        guard let id = me?.user.id ?? cachedUserID else {
            return
        }
        recentDocuments = Array(([documentID] + recentDocuments.filter { $0 != documentID }).prefix(8))
        defaults.set(recentDocuments, forKey: "recent.documents.\(id)")
    }

    /// `DELETE /api/account`. A 204 leaves as Sign Out leaves; a refusal is thrown to the
    /// sheet that asked, and nothing here changes.
    func deleteAccount() async throws {
        try await api.data(for: api.request("DELETE", "/api/account"))
        if let id = me?.user.id {
            defaults.removeObject(forKey: "ai.consent.\(id)")
        }
        // The grant went with the account: the tokens are deleted, and the revocation the
        // server refuses is not waited on for anything.
        await tokens.signOut()
        leave()
    }

    private func leave() {
        caches.deleteAll()
        if let id = cachedUserID {
            defaults.removeObject(forKey: "recent.documents.\(id)")
        }
        recentDocuments = []
        defaults.removeObject(forKey: Self.userIDKey)
        me = nil
        hasAIConsent = false
        library = nil
        isSignedIn = false
    }
}
