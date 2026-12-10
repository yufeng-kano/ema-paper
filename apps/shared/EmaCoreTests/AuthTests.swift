import CryptoKit
import Foundation
import Testing
@testable import EmaPaper

@Suite struct PKCETests {
    @Test func challengeIsTheS256OfTheVerifier() {
        // RFC 7636 appendix B.
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "s")
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func aFreshPairIsURLSafeAndLongEnough() {
        let pkce = PKCE()
        #expect(pkce.verifier.count >= 43)
        #expect(pkce.verifier.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        #expect(pkce.state != PKCE().state)
    }

    @Test func authorizeURLCarriesTheChallengeAndTheState() throws {
        let (session, config) = StubURLProtocol.session { _, _ in .json("{}") }
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "state-1")
        let url = OAuthClient(config: config, session: session).authorizeURL(clientID: "client-1", pkce: pkce)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(url.path() == "/oauth/authorize")
        #expect(url.host() == config.apiURL.host())
        #expect(query == [
            "response_type": "code",
            "client_id": "client-1",
            "redirect_uri": "emapaper-test://oauth/callback",
            "code_challenge": "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
            "code_challenge_method": "S256",
            "state": "state-1",
        ])
        // The verifier never leaves the app in a URL.
        #expect(!url.absoluteString.contains(pkce.verifier))
    }
}

@Suite struct CallbackTests {
    @Test func takesTheCodeWhenTheStateIsItsOwn() throws {
        let url = URL(string: "emapaper-test://oauth/callback?code=abc&state=mine")!
        #expect(try OAuthClient.code(fromCallback: url, state: "mine") == "abc")
    }

    @Test(arguments: [
        "emapaper-test://oauth/callback?code=abc&state=theirs",
        "emapaper-test://oauth/callback?code=abc",
        "emapaper-test://oauth/callback?state=mine",
        "emapaper-test://oauth/callback?error=access_denied&state=mine",
        "emapaper-test://oauth/callback?error=access_denied&code=abc&state=mine",
    ])
    func refusesAnyOtherCallback(callback: String) {
        #expect(throws: OAuthCallbackError.self) {
            try OAuthClient.code(fromCallback: URL(string: callback)!, state: "mine")
        }
    }
}

@Suite struct SignInTests {
    @Test @MainActor func registersOnceRedeemsWithTheVerifierAndKeepsTheTokens() async throws {
        let requests = Locked<[(String, Data)]>([])
        let (session, config) = StubURLProtocol.session { request, body in
            requests.withLock { $0.append((request.url!.path(), body)) }
            switch request.url!.path() {
            case "/oauth/register": return .json(#"{"client_id": "client-1"}"#, status: 201)
            case "/oauth/token": return .json(#"{"access_token": "a1", "refresh_token": "r1", "token_type": "Bearer", "expires_in": 3600, "scope": "parse library organize chat"}"#)
            default: return .json("{}", status: 404)
            }
        }
        let secrets = MemorySecrets()
        let model = AppModel(config: config, session: session, secrets: secrets, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        #expect(!model.isSignedIn)

        let challenge = Locked("")
        await model.signIn { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            challenge.withLock { $0 = query.first { $0.name == "code_challenge" }!.value! }
            let state = query.first { $0.name == "state" }!.value!
            return URL(string: "emapaper-test://oauth/callback?code=the-code&state=\(state)")!
        }

        #expect(model.isSignedIn)
        #expect(model.error == nil)
        let seen = requests.withLock { $0 }
        #expect(seen.map(\.0) == ["/oauth/register", "/oauth/token"])
        let registration = try JSONDecoder().decode(JSONValue.self, from: seen[0].1)
        #expect(registration["redirect_uris"] == .array([.string("emapaper-test://oauth/callback")]))
        let form = formFields(seen[1].1)
        #expect(form["grant_type"] == "authorization_code")
        #expect(form["code"] == "the-code")
        #expect(form["client_id"] == "client-1")
        #expect(form["redirect_uri"] == "emapaper-test://oauth/callback")
        #expect(PKCE(verifier: form["code_verifier"]!, state: "").challenge == challenge.withLock { $0 })
        #expect(secrets.read(TokenStore.clientKey) == Data("client-1".utf8))
        #expect(try JSONDecoder().decode(Tokens.self, from: secrets.read(TokenStore.tokensKey)!) == Tokens(accessToken: "a1", refreshToken: "r1"))
    }

    @Test @MainActor func aCallbackWithAnotherStateRedeemsNothing() async {
        let paths = Locked<[String]>([])
        let (session, config) = StubURLProtocol.session { request, _ in
            paths.withLock { $0.append(request.url!.path()) }
            return .json(#"{"client_id": "client-1"}"#, status: 201)
        }
        let model = AppModel(config: config, session: session, secrets: MemorySecrets(), defaults: UserDefaults(suiteName: UUID().uuidString)!)
        await model.signIn { _ in URL(string: "emapaper-test://oauth/callback?code=the-code&state=forged")! }
        #expect(!model.isSignedIn)
        #expect(model.error != nil)
        #expect(paths.withLock { $0 } == ["/oauth/register"])
    }

    /// A deployment that does not take the app's redirect URI: the reader is told so in the
    /// app's own words, and the sign-in sheet never opens.
    @Test @MainActor func aRefusedRegistrationSaysTheServerDoesNotTakeTheApp() async {
        let (session, config) = StubURLProtocol.session { _, _ in
            .json(#"{"error": "invalid_redirect_uri", "error_description": "redirect_uri must use https: emapaper-test://oauth/callback"}"#, status: 400)
        }
        let model = AppModel(config: config, session: session, secrets: MemorySecrets(), defaults: UserDefaults(suiteName: UUID().uuidString)!)
        await model.signIn { _ in
            Issue.record("the sign-in sheet opened")
            return URL(string: "emapaper-test://oauth/callback")!
        }
        #expect(!model.isSignedIn)
        #expect(model.error == String(localized: "error.signin_unavailable", table: "Core"))
    }

    @Test @MainActor func signingOutRevokesAndDeletesTheTokensButKeepsTheClient() async {
        let revoked = Locked<[String: String]>([:])
        let (session, config) = StubURLProtocol.session { request, body in
            if request.url!.path() == "/oauth/revoke" {
                revoked.withLock { $0 = formFields(body) }
            }
            // Whatever the server answers, the tokens go.
            return .json("{}", status: 500)
        }
        let secrets = MemorySecrets(clientID: "client-1", tokens: Tokens(accessToken: "a1", refreshToken: "r1"))
        let model = AppModel(config: config, session: session, secrets: secrets, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        #expect(model.isSignedIn)
        await model.signOut()
        #expect(!model.isSignedIn)
        #expect(revoked.withLock { $0 } == ["token": "r1", "client_id": "client-1"])
        #expect(secrets.read(TokenStore.tokensKey) == nil)
        #expect(secrets.read(TokenStore.clientKey) == Data("client-1".utf8))
    }
}

extension SignInTests {
    @Test func signingOutWhileARefreshIsOutLeavesNoTokensAndRevokesTheNewPair() async throws {
        let refreshBegan = Locked(false)
        let release = Locked(false)
        let revoked = Locked<[String]>([])
        let (session, config) = StubURLProtocol.session { request, body in
            switch request.url!.path() {
            case "/oauth/token":
                refreshBegan.withLock { $0 = true }
                // Held until the sign-out has begun.
                while !release.withLock({ $0 }) {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                return .json(#"{"access_token": "a2", "refresh_token": "r2", "token_type": "Bearer", "expires_in": 3600, "scope": "chat"}"#)
            case "/oauth/revoke":
                revoked.withLock { $0.append(formFields(body)["token"] ?? "") }
                return .json("{}")
            default: return .json("{}", status: 404)
            }
        }
        let secrets = MemorySecrets(clientID: "client-1", tokens: Tokens(accessToken: "a1", refreshToken: "r1"))
        let tokens = TokenStore(oauth: OAuthClient(config: config, session: session), secrets: secrets)

        let refresh = Task { try await tokens.refreshedToken(replacing: "a1") }
        while !refreshBegan.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let signOut = Task { await tokens.signOut() }
        try await Task.sleep(for: .milliseconds(100))
        release.withLock { $0 = true }
        await signOut.value
        _ = try? await refresh.value

        #expect(await tokens.accessToken == nil)
        #expect(secrets.read(TokenStore.tokensKey) == nil)
        #expect(revoked.withLock { $0 } == ["r2"])
    }

    @Test @MainActor func theAccountIsAskedForAgainUntilItAnswers() async {
        let asked = Locked(0)
        let (session, config) = StubURLProtocol.session { request, _ in
            guard request.url!.path() == "/api/me" else { return .json("{}", status: 404) }
            return asked.withLock { $0 += 1; return $0 } < 3
                ? .json(#"{"error": {"type": "internal", "message": "Try again"}}"#, status: 500)
                : .json(Fixtures.me)
        }
        let model = AppModel(
            config: config, session: session,
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r")),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            caches: AccountCaches(cachesRoot: .temporaryDirectory.appending(path: UUID().uuidString), originalsRoot: .temporaryDirectory.appending(path: UUID().uuidString))
        )
        await model.loadMe()
        #expect(model.me == nil && model.error != nil)
        await model.loadMeUntilAnswered(firstWait: .milliseconds(10))
        #expect(model.me != nil && model.error == nil)
        #expect(asked.withLock { $0 } == 3)
    }
}

@Suite struct RefreshTests {
    /// A server that knows one live access token and rotates it on each refresh.
    private static func rotatingServer(refreshes: Locked<[String]>) -> StubURLProtocol.Handler {
        { request, body in
            if request.url!.path() == "/oauth/token" {
                let form = formFields(body)
                let count = refreshes.withLock { seen in
                    seen.append(form["refresh_token"] ?? "")
                    return seen.count
                }
                // A refresh token is single use: only the first one presented is honoured.
                guard form["grant_type"] == "refresh_token", form["refresh_token"] == "r1", count == 1 else {
                    return .json(#"{"error": "invalid_grant", "error_description": "used"}"#, status: 400)
                }
                return .json(#"{"access_token": "a2", "refresh_token": "r2", "token_type": "Bearer", "expires_in": 3600, "scope": "chat"}"#)
            }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer a2" else {
                return .json(#"{"error": {"type": "auth", "message": "expired"}}"#, status: 401)
            }
            return .json(#"{"conversations": []}"#)
        }
    }

    @Test func two401sAtOnceRefreshOnce() async throws {
        let refreshes = Locked<[String]>([])
        let (session, config) = StubURLProtocol.session(Self.rotatingServer(refreshes: refreshes))
        let secrets = MemorySecrets(clientID: "client-1", tokens: Tokens(accessToken: "a1", refreshToken: "r1"))
        let tokens = TokenStore(oauth: OAuthClient(config: config, session: session), secrets: secrets)
        let api = APIClient(config: config, session: session, tokens: tokens)

        async let first: ConversationList = api.get("/api/library/conversations")
        async let second: ConversationList = api.get("/api/library/documents/1/conversations")
        async let third: ConversationList = api.get("/api/library/documents/2/conversations")
        _ = try await (first, second, third)

        #expect(refreshes.withLock { $0 } == ["r1"])
        #expect(await tokens.accessToken == "a2")
        #expect(try JSONDecoder().decode(Tokens.self, from: secrets.read(TokenStore.tokensKey)!) == Tokens(accessToken: "a2", refreshToken: "r2"))
    }

    @Test func aRequestThatUsedAReplacedTokenTakesTheNewOneWithoutRefreshing() async throws {
        let refreshes = Locked<[String]>([])
        let (session, config) = StubURLProtocol.session(Self.rotatingServer(refreshes: refreshes))
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "client-1", tokens: Tokens(accessToken: "a1", refreshToken: "r1"))
        )
        #expect(try await tokens.refreshedToken(replacing: "a1") == "a2")
        #expect(try await tokens.refreshedToken(replacing: "a1") == "a2")
        #expect(refreshes.withLock { $0 } == ["r1"])
    }

    @Test func aRefusedRefreshSignsOut() async throws {
        let (session, config) = StubURLProtocol.session { request, _ in
            request.url!.path() == "/oauth/token"
                ? .json(#"{"error": "invalid_grant", "error_description": "expired"}"#, status: 400)
                : .json(#"{"error": {"type": "auth", "message": "expired"}}"#, status: 401)
        }
        let secrets = MemorySecrets(clientID: "client-1", tokens: Tokens(accessToken: "a1", refreshToken: "r1"))
        let tokens = TokenStore(oauth: OAuthClient(config: config, session: session), secrets: secrets)
        let api = APIClient(config: config, session: session, tokens: tokens)

        await #expect(throws: SignedOutError.self) {
            let _: ConversationList = try await api.get("/api/library/conversations")
        }
        #expect(await tokens.accessToken == nil)
        #expect(secrets.read(TokenStore.tokensKey) == nil)
        #expect(secrets.read(TokenStore.clientKey) != nil)
        var signedOut = tokens.signedOut.makeAsyncIterator()
        await signedOut.next()
    }

    @Test func everyRequestCarriesTheBearerAndTheHeader() async throws {
        let headers = Locked<[String: String]>([:])
        let (session, config) = StubURLProtocol.session { request, _ in
            headers.withLock { $0 = request.allHTTPHeaderFields ?? [:] }
            return .json(#"{"conversations": []}"#)
        }
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "client-1", tokens: Tokens(accessToken: "a1", refreshToken: "r1"))
        )
        let _: ConversationList = try await APIClient(config: config, session: session, tokens: tokens).get("/api/library/conversations")
        #expect(headers.withLock { $0["Authorization"] } == "Bearer a1")
        #expect(headers.withLock { $0["X-Requested-With"] } == "EmaPaper-iOS")
    }

    /// A build pointed at one server never reads or deletes what another server issued. The
    /// data protection keychain answers only a signed app: an unsigned Mac test host skips it.
    @Test(.enabled(if: KeychainStore.isAvailable, "the Keychain needs a signed build"))
    func theKeychainKeepsEachServersGrantApart() {
        let config = { AppConfig(apiURL: URL(string: $0)!, webURL: URL(string: $0)!, redirectURI: "emapaper://oauth/callback") }
        let production = KeychainStore(service: KeychainStore.service(for: config("https://api.example.invalid")) + " test")
        let local = KeychainStore(service: KeychainStore.service(for: config("http://localhost:8010")) + " test")
        defer { production.delete("k"); local.delete("k") }
        production.write("k", Data("grant".utf8))
        #expect(local.read("k") == nil)
        local.delete("k")
        #expect(production.read("k") == Data("grant".utf8))
    }
}

@Suite struct NativeSignInTests {
    static let issued = #"{"access_token": "a1", "refresh_token": "r1", "token_type": "Bearer", "expires_in": 3600, "scope": "parse library organize chat"}"#

    static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor static func model(google: String? = nil, apple: Bool = false, handler: @escaping StubURLProtocol.Handler) -> (AppModel, MemorySecrets) {
        let (session, stub) = StubURLProtocol.session(handler)
        let config = AppConfig(apiURL: stub.apiURL, webURL: stub.webURL, redirectURI: stub.redirectURI, signInWithApple: apple, googleClientID: google)
        let secrets = MemorySecrets()
        let model = AppModel(
            config: config, session: session, secrets: secrets,
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            googleTokenURL: stub.apiURL.appending(path: "/google/token")
        )
        return (model, secrets)
    }

    @Test func googleReturnsToTheReversedClientID() {
        let google = GoogleSignIn(clientID: "123-abc.apps.googleusercontent.com", session: .shared)
        #expect(google.callbackScheme == "com.googleusercontent.apps.123-abc")
        #expect(google.redirectURI == "com.googleusercontent.apps.123-abc:/oauth2callback")
    }

    @Test @MainActor func googleRedeemsItsCodeAndTradesTheIDTokenWithTheRawNonce() async throws {
        let requests = Locked<[(String, [String: String])]>([])
        let (model, secrets) = Self.model(google: "123-abc.apps.googleusercontent.com") { request, body in
            // The registration's body is JSON, not a form.
            let path = request.url!.path()
            requests.withLock { $0.append((path, path == "/oauth/register" ? [:] : formFields(body))) }
            switch request.url!.path() {
            case "/oauth/register": return .json(#"{"client_id": "client-1"}"#, status: 201)
            case "/google/token": return .json(#"{"access_token": "google-access", "id_token": "google-id-token", "expires_in": 3599}"#)
            case "/oauth/token": return .json(Self.issued)
            default: return .json("{}", status: 404)
            }
        }
        let sent = Locked<[String: String]>([:])
        await model.signInWithGoogle { url, scheme in
            #expect(scheme == "com.googleusercontent.apps.123-abc")
            #expect(url.host() == "accounts.google.com")
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            sent.withLock { $0 = query }
            return URL(string: "\(scheme):/oauth2callback?code=google-code&state=\(query["state"]!)")!
        }

        #expect(model.isSignedIn)
        #expect(model.error == nil)
        let query = sent.withLock { $0 }
        #expect(query["client_id"] == "123-abc.apps.googleusercontent.com")
        #expect(query["redirect_uri"] == "com.googleusercontent.apps.123-abc:/oauth2callback")
        #expect(query["scope"] == "openid email profile")
        #expect(query["code_challenge_method"] == "S256")
        let seen = requests.withLock { $0 }
        #expect(seen.map(\.0) == ["/oauth/register", "/google/token", "/oauth/token"])
        let google = seen[1].1
        #expect(google["grant_type"] == "authorization_code")
        #expect(google["code"] == "google-code")
        #expect(google["client_id"] == "123-abc.apps.googleusercontent.com")
        #expect(google["client_secret"] == nil)
        #expect(PKCE(verifier: google["code_verifier"]!, state: "").challenge == query["code_challenge"])
        let trade = seen[2].1
        #expect(trade["grant_type"] == "urn:ietf:params:oauth:grant-type:token-exchange")
        #expect(trade["subject_token"] == "google-id-token")
        #expect(trade["subject_token_type"] == "urn:ietf:params:oauth:token-type:id_token")
        #expect(trade["provider"] == "google")
        #expect(trade["client_id"] == "client-1")
        #expect(trade["authorization_code"] == nil)
        // Google got the hash; the server gets the raw nonce, which never left in a URL.
        #expect(Self.sha256Hex(trade["nonce"]!) == query["nonce"])
        #expect(trade["nonce"] != query["nonce"])
        #expect(try JSONDecoder().decode(Tokens.self, from: secrets.read(TokenStore.tokensKey)!) == Tokens(accessToken: "a1", refreshToken: "r1"))
    }

    @Test @MainActor func aGoogleCallbackWithAnotherStateRedeemsNothing() async {
        let paths = Locked<[String]>([])
        let (model, _) = Self.model(google: "123-abc.apps.googleusercontent.com") { request, _ in
            paths.withLock { $0.append(request.url!.path()) }
            return .json(#"{"client_id": "client-1"}"#, status: 201)
        }
        await model.signInWithGoogle { _, scheme in URL(string: "\(scheme):/oauth2callback?code=c&state=forged")! }
        #expect(!model.isSignedIn)
        #expect(model.error != nil)
        #expect(paths.withLock { $0 } == ["/oauth/register"])
    }

    @Test @MainActor func closingGooglesPageIsNoError() async {
        let (model, _) = Self.model(google: "123-abc.apps.googleusercontent.com") { _, _ in
            .json(#"{"client_id": "client-1"}"#, status: 201)
        }
        await model.signInWithGoogle { _, _ in throw CancellationError() }
        #expect(!model.isSignedIn)
        #expect(model.error == nil)
    }

    @Test @MainActor func cancellingOnGooglesPageIsNoError() async {
        let paths = Locked<[String]>([])
        let (model, _) = Self.model(google: "123-abc.apps.googleusercontent.com") { request, _ in
            paths.withLock { $0.append(request.url!.path()) }
            return .json(#"{"client_id": "client-1"}"#, status: 201)
        }
        await model.signInWithGoogle { url, scheme in
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "state" }!.value!
            return URL(string: "\(scheme):/oauth2callback?error=access_denied&state=\(state)")!
        }
        #expect(!model.isSignedIn)
        #expect(model.error == nil)
        #expect(paths.withLock { $0 } == ["/oauth/register"])
    }

    @Test @MainActor func aProviderTheServerDoesNotTakeSaysSoInTheAppsWords() async {
        let (model, secrets) = Self.model(apple: true) { request, _ in
            request.url!.path() == "/oauth/register"
                ? .json(#"{"client_id": "client-1"}"#, status: 201)
                : .json(#"{"error": "unauthorized_client", "error_description": "Only the app signs in natively"}"#, status: 400)
        }
        await model.signInWithApple(identityToken: "t", authorizationCode: nil, nonce: Nonce())
        #expect(model.error == String(localized: "error.signin_unavailable", table: "Core"))
        // Registered for another redirect URI: the next sign-in registers again.
        #expect(secrets.read(TokenStore.clientKey) == nil)
    }

    @Test @MainActor func appleTradesItsIdentityTokenAndPassesItsCodeOn() async {
        let trade = Locked<[String: String]>([:])
        let (model, _) = Self.model(apple: true) { request, body in
            switch request.url!.path() {
            case "/oauth/register": return .json(#"{"client_id": "client-1"}"#, status: 201)
            case "/oauth/token":
                trade.withLock { $0 = formFields(body) }
                return .json(Self.issued)
            default: return .json("{}", status: 404)
            }
        }
        let nonce = Nonce()
        await model.signInWithApple(identityToken: "apple-id-token", authorizationCode: "apple-code", nonce: nonce)
        #expect(model.isSignedIn)
        let form = trade.withLock { $0 }
        #expect(form["provider"] == "apple")
        #expect(form["subject_token"] == "apple-id-token")
        #expect(form["authorization_code"] == "apple-code")
        #expect(form["nonce"] == nonce.raw)
        #expect(nonce.hashed == Self.sha256Hex(nonce.raw))
    }

    @Test @MainActor func aRefusedTradeSignsNoOneIn() async {
        let (model, secrets) = Self.model(apple: true) { request, _ in
            request.url!.path() == "/oauth/register"
                ? .json(#"{"client_id": "client-1"}"#, status: 201)
                : .json(#"{"error": "invalid_grant", "error_description": "The sign-in could not be verified"}"#, status: 400)
        }
        await model.signInWithApple(identityToken: "t", authorizationCode: nil, nonce: Nonce())
        #expect(!model.isSignedIn)
        #expect(model.error != nil)
        #expect(secrets.read(TokenStore.tokensKey) == nil)
    }

    @Test @MainActor func aClientTheServerForgotRegistersAgainAndTradesOnce() async {
        let paths = Locked<[String]>([])
        let (model, secrets) = Self.model(apple: true) { request, body in
            let path = request.url!.path()
            let registrations = paths.withLock { $0.append(path); return $0.filter { $0 == "/oauth/register" }.count }
            if path == "/oauth/register" {
                return .json(#"{"client_id": "client-\#(registrations)"}"#, status: 201)
            }
            return formFields(body)["client_id"] == "client-1"
                ? .json(#"{"error": "invalid_client", "error_description": "Unknown client_id"}"#, status: 401)
                : .json(Self.issued)
        }
        await model.signInWithApple(identityToken: "t", authorizationCode: "c", nonce: Nonce())
        #expect(model.isSignedIn)
        #expect(model.error == nil)
        #expect(paths.withLock { $0 } == ["/oauth/register", "/oauth/token", "/oauth/register", "/oauth/token"])
        #expect(secrets.read(TokenStore.clientKey) == Data("client-2".utf8))
    }

    @Test @MainActor func aTradeAnsweredInvalidClientRegistersAgainNextTime() async {
        let (model, secrets) = Self.model(apple: true) { request, _ in
            request.url!.path() == "/oauth/register"
                ? .json(#"{"client_id": "client-1"}"#, status: 201)
                : .json(#"{"error": "invalid_client", "error_description": "Unknown client_id"}"#, status: 401)
        }
        await model.signInWithApple(identityToken: "t", authorizationCode: nil, nonce: Nonce())
        #expect(!model.isSignedIn)
        #expect(secrets.read(TokenStore.clientKey) == nil)
    }
}
