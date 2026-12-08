import Foundation
import Testing
@testable import EmaPaper

/// Deleting the account and the AI notice (docs/ios.md § Screens).
@Suite struct AccountTests {
    /// A signed-in model whose `/api/me` has answered, and what `DELETE /api/account` saw.
    @MainActor private static func model(
        deleting answer: StubURLProtocol.Answer, defaults: UserDefaults = UserDefaults(suiteName: UUID().uuidString)!
    ) async -> (AppModel, MemorySecrets, Locked<[URLRequest]>) {
        let deletes = Locked<[URLRequest]>([])
        let (session, config) = StubURLProtocol.session { request, _ in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/api/me"): return .json(ScreenTests.me)
            case ("DELETE", "/api/account"):
                deletes.withLock { $0.append(request) }
                return answer
            default: return .json("{}", status: 404)
            }
        }
        let secrets = MemorySecrets(clientID: "client-1", tokens: Tokens(accessToken: "a1", refreshToken: "r1"))
        let model = AppModel(config: config, session: session, secrets: secrets, defaults: defaults)
        await model.loadMe()
        return (model, secrets, deletes)
    }

    @Test @MainActor func deletingTheAccountSendsTheRequestAndLeavesAsSignOutLeaves() async throws {
        let (model, secrets, deletes) = await Self.model(deleting: .init(status: 204))
        #expect(model.me != nil)
        try await model.deleteAccount()
        let seen = deletes.withLock { $0 }
        #expect(seen.count == 1)
        #expect(seen.first?.value(forHTTPHeaderField: "Authorization") == "Bearer a1")
        #expect(seen.first?.value(forHTTPHeaderField: "X-Requested-With") == "EmaPaper-iOS")
        #expect(!model.isSignedIn)
        #expect(model.me == nil)
        #expect(model.library == nil)
        #expect(model.cachedUserID == nil)
        #expect(secrets.read(TokenStore.tokensKey) == nil)
    }

    @Test(arguments: [
        (409, "subscription_active"), (409, "checkout_open"), (409, "invalid_request"), (503, "pay_unavailable"),
    ])
    @MainActor func aRefusedDeletionChangesNothing(status: Int, type: String) async {
        let (model, secrets, _) = await Self.model(
            deleting: .json(#"{"error": {"type": "\#(type)", "message": "refused"}}"#, status: status)
        )
        await #expect(throws: APIError(status: status, type: type, message: "refused")) {
            try await model.deleteAccount()
        }
        #expect(model.isSignedIn)
        #expect(model.me != nil)
        #expect(secrets.read(TokenStore.tokensKey) != nil)
    }

    @Test @MainActor func theAINoticeIsAgreedToOncePerAccountOnThisDevice() async {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let (model, _, _) = await Self.model(deleting: .init(status: 204), defaults: defaults)
        #expect(!model.hasAIConsent)
        model.agreeToAI()
        #expect(model.hasAIConsent)

        // The next launch reads it before `/api/me` answers.
        let (session, config) = StubURLProtocol.session { _, _ in .json("{}", status: 404) }
        let secrets = MemorySecrets(clientID: "client-1", tokens: Tokens(accessToken: "a1", refreshToken: "r1"))
        let relaunched = AppModel(config: config, session: session, secrets: secrets, defaults: defaults)
        #expect(relaunched.hasAIConsent)

        // Signed out, nobody has agreed; the same account signing in again has.
        await model.signOut()
        #expect(!model.hasAIConsent)
        let (again, _, _) = await Self.model(deleting: .init(status: 204), defaults: defaults)
        #expect(again.hasAIConsent)
    }

    @Test @MainActor func anotherAccountIsAskedAgainAndADeletedOneIsForgotten() async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let (model, _, _) = await Self.model(deleting: .init(status: 204), defaults: defaults)
        model.agreeToAI()
        let id = try #require(model.me?.user.id)
        defaults.set(true, forKey: "ai.consent.\(id + 1)")
        #expect(defaults.bool(forKey: "ai.consent.\(id)"))
        try await model.deleteAccount()
        #expect(!defaults.bool(forKey: "ai.consent.\(id)"))
        #expect(defaults.bool(forKey: "ai.consent.\(id + 1)"))

        // The account that agreed under another id is not this one.
        let (other, _, _) = await Self.model(deleting: .init(status: 204), defaults: defaults)
        #expect(!other.hasAIConsent)
    }

    @Test @MainActor func agreeingBeforeTheAccountIsKnownRemembersNothing() async {
        let (session, config) = StubURLProtocol.session { _, _ in .json("{}", status: 500) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let model = AppModel(config: config, session: session, secrets: MemorySecrets(), defaults: defaults)
        model.agreeToAI()
        #expect(!model.hasAIConsent)
    }
}
