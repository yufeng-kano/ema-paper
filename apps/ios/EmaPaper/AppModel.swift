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

    init(config: AppConfig, session: URLSession, secrets: SecretStore, defaults: UserDefaults = .standard, caches: AccountCaches = AccountCaches()) {
        self.config = config
        self.defaults = defaults
        self.caches = caches
        oauth = OAuthClient(config: config, session: session)
        tokens = TokenStore(oauth: oauth, secrets: secrets)
        api = APIClient(config: config, session: session, tokens: tokens)
        // Read here, not through the actor, so the first frame is the right screen. A
        // signed-out launch sends no request.
        isSignedIn = secrets.read(TokenStore.tokensKey) != nil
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

    /// The whole sign-in (docs/ios.md § Signing in). `authenticate` opens the authorization
    /// page in the system's web authentication session and returns the callback URL.
    func signIn(authenticate: (URL) async throws -> URL) async {
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            let clientID = try await tokens.clientID()
            let pkce = PKCE()
            let callback: URL
            do {
                callback = try await authenticate(oauth.authorizeURL(clientID: clientID, pkce: pkce))
            } catch {
                return  // the reader closed the sheet
            }
            let code = try OAuthClient.code(fromCallback: callback, state: pkce.state)
            do {
                await tokens.store(try await oauth.redeem(code: code, verifier: pkce.verifier, clientID: clientID))
            } catch let refusal as OAuthError where refusal.error == OAuthError.invalidClient {
                await tokens.forgetClient()
                throw refusal
            }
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

    private func leave() {
        caches.deleteAll()
        defaults.removeObject(forKey: Self.userIDKey)
        me = nil
        library = nil
        isSignedIn = false
    }
}
