import Foundation
import Testing
@testable import EmaPaper

@Suite struct APIErrorTests {
    @Test func readsTheEnvelope() {
        let body = Data(#"{"error": {"type": "revision_conflict", "message": "The file changed since you read it"}}"#.utf8)
        let error = APIError(status: 409, body: body)
        #expect(error == APIError(status: 409, type: "revision_conflict", message: "The file changed since you read it"))
        // No copy of the app's own for this type: the server's message is shown.
        #expect(error.localizedDescription == "The file changed since you read it")
    }

    @Test func anAnswerThatIsNotTheEnvelopeIsInternal() {
        let error = APIError(status: 502, body: Data("<html>Bad Gateway</html>".utf8))
        #expect(error.type == "internal")
        #expect(error.message.isEmpty)
        #expect(error.localizedDescription == String(localized: "error.generic", table: "Core"))
    }

    @Test func theAppsOwnCopyWinsForTheTypesItHas() {
        let error = APIError(status: 402, type: "insufficient_credits", message: "server wording")
        #expect(error.localizedDescription == String(localized: "error.insufficient_credits", table: "Core"))
    }

    @Test func aRefusedRequestThrowsTheTypedError() async throws {
        let (session, config) = StubURLProtocol.session { _, _ in
            .json(#"{"error": {"type": "invalid_request", "message": "No such document"}}"#, status: 404)
        }
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        let api = APIClient(config: config, session: session, tokens: tokens)
        await #expect(throws: APIError(status: 404, type: "invalid_request", message: "No such document")) {
            let _: Library.Document = try await api.get("/v1/library/documents/9")
        }
    }
}

@Suite struct SSETests {
    private static let stream = """
        id: 7\nevent: text_delta\ndata: {"text": "漢字 and more", "turn_id": "t1"}\n\n\
        : keepalive\n\n\
        id: 8\r\nevent: tool_use\r\ndata: {"id": "u1", "name": "move", "input": {}, "turn_id": "t1"}\r\n\r\n\
        id: 9\nevent: turn_done\ndata: {"turn_id": "t1"}\n\n
        """

    private static let expected = [
        SSEEvent(id: "7", event: "text_delta", data: #"{"text": "漢字 and more", "turn_id": "t1"}"#),
        SSEEvent(id: "8", event: "tool_use", data: #"{"id": "u1", "name": "move", "input": {}, "turn_id": "t1"}"#),
        SSEEvent(id: "9", event: "turn_done", data: #"{"turn_id": "t1"}"#),
    ]

    @Test func readsWholeFrames() {
        var parser = SSEParser()
        #expect(parser.feed(Array(Self.stream.utf8)) == Self.expected)
    }

    /// Every chunk size from one byte up, so each frame, line and multi-byte character is
    /// cut at every place it can be.
    @Test(arguments: 1...40)
    func readsTheSameFramesHoweverTheBytesAreCut(chunkSize: Int) {
        let bytes = Array(Self.stream.utf8)
        var parser = SSEParser()
        var events: [SSEEvent] = []
        for start in stride(from: 0, to: bytes.count, by: chunkSize) {
            events += parser.feed(bytes[start..<min(start + chunkSize, bytes.count)])
        }
        #expect(events == Self.expected)
    }

    @Test func aFrameWithoutItsBlankLineIsNotDispatched() {
        var parser = SSEParser()
        #expect(parser.feed(Array("id: 1\nevent: text_delta\ndata: {}\n".utf8)).isEmpty)
        #expect(parser.feed(Array("\n".utf8)) == [SSEEvent(id: "1", event: "text_delta", data: "{}")])
    }

    @Test func theClientStreamsEventsFromTheResponse() async throws {
        let (session, config) = StubURLProtocol.session { request, _ in
            #expect(request.url?.query() == "after=6")
            return StubURLProtocol.Answer(headers: ["Content-Type": "text/event-stream"], body: Data(Self.stream.utf8))
        }
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        var events: [SSEEvent] = []
        for try await event in APIClient(config: config, session: session, tokens: tokens).events("/api/conversations/3/events", after: 6) {
            events.append(event)
        }
        #expect(events == Self.expected)
    }
}

@Suite struct DecodingTests {
    @Test func datesWithMicrosecondsAndWithout() throws {
        struct Dated: Decodable {
            let at: [Date]
        }
        let dated = try APIClient.decoder.decode(
            Dated.self,
            from: Data(#"{"at": ["2026-12-06T11:58:39.123456Z", "2026-12-06T11:58:39+00:00", "2026-12-06T11:58:39.5+00:00"]}"#.utf8)
        )
        #expect(Set(dated.at.map(\.timeIntervalSince1970)) == [1_796_558_319])
    }
}
