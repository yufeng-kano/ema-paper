import Foundation
import Testing
import WebKit
@testable import EmaPaper

@Suite struct PlaceholderTests {
    @Test func figurePlaceholdersAndInsertedImagesPointAtTheAppsScheme() {
        let markdown = """
            <!-- page: 4 -->
            # Results

            ![fig3](sightread://p4/120,80,560,920)
            Figure 3: accuracy against depth.

            ![diagram](figures/img-3f9a0c1d2e4b5a6c.png)
            ![photo](figures/img-00ff00ff00ff00ff.jpg)
            """
        let rewritten = ReaderURL.rewrite(markdown, documentID: 34)
        #expect(rewritten.contains("![fig3](emapaper-doc://doc/34/figures/4/120,80,560,920)\nFigure 3: accuracy against depth."))
        #expect(rewritten.contains("![diagram](emapaper-doc://doc/34/images/img-3f9a0c1d2e4b5a6c.png)"))
        #expect(rewritten.contains("![photo](emapaper-doc://doc/34/images/img-00ff00ff00ff00ff.jpg)"))
        #expect(rewritten.hasPrefix("<!-- page: 4 -->\n# Results"))
        #expect(!rewritten.contains("sightread://"))
    }

    @Test func anythingElseIsLeftAsItIs() {
        // A URL is never an image of the document's, and prose that names the scheme is prose.
        let markdown = """
            ![remote](https://example.invalid/x.png)
            ![other](figures/photo.png)
            ![short](figures/img-abc.png)
            The placeholder scheme is sightread://p1/0,0,10,10 in a result.
            [a link](figures/img-3f9a0c1d2e4b5a6c.gif)
            """
        #expect(ReaderURL.rewrite(markdown, documentID: 34) == markdown)
    }

    @Test func aRewrittenURLResolvesToItsRoute() {
        #expect(ReaderURL.target(for: URL(string: "emapaper-doc://doc/34/figures/4/120,80,560,920")!)
            == .api("/v1/library/documents/34/figures/4/120,80,560,920"))
        #expect(ReaderURL.target(for: URL(string: "emapaper-doc://doc/34/images/img-3f9a0c1d2e4b5a6c.png")!)
            == .api("/v1/library/documents/34/images/img-3f9a0c1d2e4b5a6c.png"))
        #expect(ReaderURL.target(for: ReaderURL.page) == .bundled("index.html"))
        #expect(ReaderURL.target(for: URL(string: "emapaper-doc://reader/fonts/KaTeX_Main-Regular.woff2")!)
            == .bundled("fonts/KaTeX_Main-Regular.woff2"))
    }

    @Test(arguments: [
        "emapaper-doc://doc/34/original",
        "emapaper-doc://doc/34/notes.md",
        "emapaper-doc://doc/34/figures/4/120,80,560",
        "emapaper-doc://doc/34/images/../../../../api/me",
        "emapaper-doc://doc/34/images/img-3f9a0c1d2e4b5a6c.png?download=true",
        "emapaper-doc://api/me",
        "emapaper-doc://reader/../Info.plist",
        "emapaper-doc://reader/fonts/../../Info.plist",
        "emapaper-doc://reader/embedded.mobileprovision",
        "https://example.invalid/doc/34/figures/4/1,2,3,4",
    ])
    func thePageReachesNothingElse(url: String) {
        #expect(ReaderURL.target(for: URL(string: url)!) == nil)
    }
}

@Suite struct NotesTests {
    @MainActor private static func model(_ handler: @escaping StubURLProtocol.Handler) -> DocumentModel {
        let (session, config) = StubURLProtocol.session(handler)
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        let document = try! JSONDecoder().decode(Library.Document.self, from: Data(Self.row.utf8))
        return DocumentModel(document: document, api: APIClient(config: config, session: session, tokens: tokens), caches: AccountCaches(), userID: nil)
    }

    private static let row = #"{"id": 34, "folder_id": null, "name": "iBOT.pdf", "path": "iBOT.pdf", "kind": "pdf", "status": "succeeded", "media_type": null, "page_count": 2, "size_bytes": 10, "original": true}"#

    private static func text(_ body: String, etag: String) -> StubURLProtocol.Answer {
        StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": etag], body: Data(body.utf8))
    }

    @Test @MainActor func aSaveSendsIfMatchWithTheETagItReadAndKeepsTheNewOne() async {
        let saves = Locked<[(String?, String)]>([])
        let model = Self.model { request, body in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/v1/library/documents/34"): return .json(Self.row)
            case ("GET", "/v1/library/documents/34/doc.md"): return Self.text("# iBOT\n\n![fig1](sightread://p1/1,2,3,4)", etag: #""d1""#)
            case ("GET", "/v1/library/documents/34/notes.md"): return Self.text("first", etag: #""n1""#)
            case ("PUT", "/v1/library/documents/34/notes.md"):
                let count = saves.withLock { $0.append((request.value(forHTTPHeaderField: "If-Match"), String(decoding: body, as: UTF8.self))); return $0.count }
                return StubURLProtocol.Answer(headers: ["ETag": "\"n\(count + 1)\""], body: Data(#"{"revision": "x"}"#.utf8))
            default: return .json("{}", status: 404)
            }
        }
        await model.load()
        #expect(model.markdown == "# iBOT\n\n![fig1](emapaper-doc://doc/34/figures/1/1,2,3,4)")
        #expect(model.notes == "first" && !model.notesAreDirty)

        model.notes = "second"
        #expect(model.notesAreDirty)
        await model.saveNotes()
        #expect(!model.notesAreDirty)
        model.notes = "third"
        await model.saveNotes()

        let sent = saves.withLock { $0 }
        #expect(sent.map(\.0) == [#""n1""#, #""n2""#])
        #expect(sent.map(\.1) == ["second", "third"])
        #expect(model.error == nil && model.conflict == nil)
    }

    @Test @MainActor func aConflictOffersBothCopiesAndOverwritesNothing() async throws {
        let saves = Locked<[(String?, String)]>([])
        let model = Self.model { request, body in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/v1/library/documents/34"): return .json(Self.row)
            case ("GET", "/v1/library/documents/34/doc.md"): return Self.text("# iBOT", etag: #""d1""#)
            case ("GET", "/v1/library/documents/34/notes.md"):
                // The first read, then the read after the conflict: the agent wrote meanwhile.
                return saves.withLock { $0.isEmpty } ? Self.text("first", etag: #""n1""#) : Self.text("the agent's", etag: #""n9""#)
            case ("PUT", "/v1/library/documents/34/notes.md"):
                let match = request.value(forHTTPHeaderField: "If-Match")
                saves.withLock { $0.append((match, String(decoding: body, as: UTF8.self))) }
                return match == #""n9""#
                    ? StubURLProtocol.Answer(headers: ["ETag": #""n10""#], body: Data(#"{"revision": "x"}"#.utf8))
                    : .json(#"{"error": {"type": "revision_conflict", "message": "The notes changed since you read them"}}"#, status: 409)
            default: return .json("{}", status: 404)
            }
        }
        await model.load()
        model.notes = "mine"
        await model.saveNotes()

        let conflict = try #require(model.conflict)
        #expect(conflict.mine == "mine" && conflict.theirs == "the agent's")
        // Still the reader's text in the editor, unsaved; only the refused save was sent.
        #expect(model.notes == "mine" && model.notesAreDirty)
        #expect(saves.withLock { $0.count } == 1)

        await model.resolve(conflict, keepingMine: true)
        #expect(saves.withLock { $0.map(\.0) } == [#""n1""#, #""n9""#])
        #expect(model.notes == "mine" && !model.notesAreDirty && model.conflict == nil)
    }

    @Test @MainActor func takingTheSavedCopySendsNothing() async throws {
        let puts = Locked(0)
        let model = Self.model { request, _ in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/v1/library/documents/34"): return .json(Self.row)
            case ("GET", "/v1/library/documents/34/doc.md"): return Self.text("# iBOT", etag: #""d1""#)
            case ("GET", "/v1/library/documents/34/notes.md"): return Self.text(puts.withLock { $0 } == 0 ? "first" : "theirs", etag: #""n1""#)
            default:
                puts.withLock { $0 += 1 }
                return .json(#"{"error": {"type": "revision_conflict", "message": "changed"}}"#, status: 409)
            }
        }
        await model.load()
        model.notes = "mine"
        await model.saveNotes()
        await model.resolve(try #require(model.conflict), keepingMine: false)
        #expect(model.notes == "theirs" && !model.notesAreDirty)
        #expect(puts.withLock { $0 } == 1)
    }
}

extension NotesTests {
    @Test @MainActor func nothingIsSavedBeforeTheNotesAreReadAndAFailedReadIsTriedAgain() async {
        let reads = Locked(0)
        let puts = Locked(0)
        let textFails = Locked(true)
        let model = Self.model { request, _ in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/v1/library/documents/34"): return .json(Self.row)
            case ("GET", "/v1/library/documents/34/doc.md"):
                return textFails.withLock { $0 } ? .json(#"{"error": {"type": "internal", "message": "Try again"}}"#, status: 500) : Self.text("# iBOT", etag: #""d1""#)
            case ("GET", "/v1/library/documents/34/notes.md"):
                return reads.withLock { $0 += 1; return $0 } == 1
                    ? .json(#"{"error": {"type": "internal", "message": "Try again"}}"#, status: 500)
                    : Self.text("first", etag: #""n1""#)
            default:
                puts.withLock { $0 += 1 }
                return .json("{}", status: 500)
            }
        }
        // The text's own read failed, so the notes were never asked for: still a failure to show.
        await model.load()
        #expect(!model.notesAreLoaded && model.notesFailedToLoad && reads.withLock { $0 } == 0)
        textFails.withLock { $0 = false }
        model.error = nil
        await model.load()
        #expect(!model.notesAreLoaded && model.notesFailedToLoad && model.error != nil)
        await model.saveNotes()
        #expect(puts.withLock { $0 } == 0)

        await model.loadNotes()
        #expect(model.notesAreLoaded && !model.notesFailedToLoad)
        #expect(model.notes == "first" && !model.notesAreDirty)
    }

    /// A reload runs on every edit of the agent's and every change of the row's state.
    @Test @MainActor func aReloadNeverReplacesWhatTheReaderTyped() async throws {
        let box = Locked<DocumentModel?>(nil)
        let reads = Locked(0)
        let matches = Locked<[String?]>([])
        let model = Self.model { request, _ in
            switch (request.httpMethod, request.url!.path()) {
            case ("GET", "/v1/library/documents/34"): return .json(Self.row)
            case ("GET", "/v1/library/documents/34/doc.md"): return Self.text("# iBOT", etag: #""d1""#)
            case ("GET", "/v1/library/documents/34/notes.md"):
                let count = reads.withLock { $0 += 1; return $0 }
                if count == 2 {
                    // The reader types while this read is out.
                    let model = box.withLock { $0 }
                    DispatchQueue.main.sync { MainActor.assumeIsolated { model?.notes = "typed meanwhile" } }
                }
                return count == 1 ? Self.text("first", etag: #""n1""#) : Self.text("the agent's", etag: #""n9""#)
            default:
                matches.withLock { $0.append(request.value(forHTTPHeaderField: "If-Match")) }
                return .json(#"{"error": {"type": "revision_conflict", "message": "changed"}}"#, status: 409)
            }
        }
        box.withLock { $0 = model }
        await model.load()
        #expect(model.notes == "first")

        await model.load()
        #expect(model.notes == "typed meanwhile" && model.notesAreDirty)
        // Already typed when a reload starts: kept as well.
        await model.load()
        #expect(model.notes == "typed meanwhile")

        // The save still names the copy the text is based on, so the newer one is offered.
        await model.saveNotes()
        #expect(matches.withLock { $0 } == [#""n1""#])
        #expect(try #require(model.conflict).theirs == "the agent's")
    }

    @Test @MainActor func thePassageIsKeptUnderTheAgentsSheet() {
        let model = Self.model { _, _ in .json("{}", status: 404) }
        model.selectionChanged(to: "a passage", keepingLast: false)
        // The composer took the keyboard and the page lost its selection.
        model.selectionChanged(to: "", keepingLast: true)
        #expect(model.selection == "a passage")
        model.selectionChanged(to: "", keepingLast: false)
        #expect(model.selection == nil)
    }
}

extension ReaderPageTests {
    /// LaTeX's own delimiters, which GPT models write: `\( … \)` and `\[ … \]`, in prose, in
    /// a table and as a block, with underscores that are TeX's and not emphasis.
    @Test @MainActor func drawsLatexDelimitedMath() async throws {
        let (session, config) = StubURLProtocol.session { _, _ in .json("{}", status: 404) }
        let tokens = TokenStore(oauth: OAuthClient(config: config, session: session), secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r")))
        let page = ReaderPage(api: APIClient(config: config, session: session, tokens: tokens), caches: AccountCaches(), userID: { nil }, mode: .document)
        page.show(#"""
            The dimension \(d_{\text{model}}\) and \(W_i^Q \in \mathbb{R}^{d_k}\) are _given_, with $\text{a $x_1$ b}$.

            \[ PE_{(pos,2i)} = \sin(pos/10000^{2i/d_{\text{model}}}) \]

            \[
            V_{p,q}(x) = \mathbb{E}_{y^+ \sim p}[k(x, y^+)] \tag{5}
            \]

            \[87\] A. Author, costs $5 and $6. Two in a line: \[x^2\] and \[y^2\]. Code keeps `\(a_b\)`.

            | Layer | Complexity |
            |-------|------------|
            | Self-Attention | \(O(n^2 \cdot d)\) |
            """#)
        var state: [String: Any] = [:]
        for _ in 0..<200 where state["text"] == nil {
            try await Task.sleep(for: .milliseconds(50))
            state = try await page.webView.callAsyncJavaScript("""
                const content = document.getElementById('content')
                if (!content || !content.innerText) { return {} }
                return {
                  inline: content.querySelectorAll('p .katex').length,
                  display: content.querySelectorAll('.katex-display').length,
                  cell: content.querySelectorAll('td .katex').length,
                  failed: content.querySelectorAll('.tex').length,
                  emphasis: content.querySelectorAll('em').length,
                  code: content.querySelector('p code')?.innerText ?? '',
                  text: content.innerText,
                }
                """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any] ?? [:]
        }
        #expect(state["inline"] as? Int == 5)
        #expect(state["display"] as? Int == 2)
        #expect(state["cell"] as? Int == 1)
        #expect(state["failed"] as? Int == 0)
        // The one emphasis is the prose's `_given_`: no underscore of a formula made another.
        #expect(state["emphasis"] as? Int == 1)
        #expect(state["code"] as? String == #"\(a_b\)"#)
        let text = state["text"] as? String ?? ""
        #expect(text.contains("[87] A. Author, costs $5 and $6."))
        #expect(!text.contains(#"\("#) || text.contains(#"\(a_b\)"#))
        #expect(!text.contains(#"\["#))
    }

    @Test @MainActor func aPageWhoseProcessWasEndedIsDrawnAgain() async throws {
        let (session, config) = StubURLProtocol.session { _, _ in .json("{}", status: 404) }
        let tokens = TokenStore(oauth: OAuthClient(config: config, session: session), secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r")))
        let page = ReaderPage(api: APIClient(config: config, session: session, tokens: tokens), caches: AccountCaches(), userID: { nil }, mode: .document)
        page.show("# Drawn again")
        let script = "return document.getElementById('content')?.innerText ?? ''"
        var text = ""
        for _ in 0..<200 where !text.contains("Drawn again") {
            try await Task.sleep(for: .milliseconds(50))
            text = try await page.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) as? String ?? ""
        }
        #expect(text.contains("Drawn again"))

        // What the system calls when it ended the process; the same markdown is still wanted.
        // The mark tells the page loaded afresh from the one that was there.
        _ = try await page.webView.callAsyncJavaScript("window.before = true", arguments: [:], in: nil, contentWorld: .page)
        page.webViewWebContentProcessDidTerminate(page.webView)
        page.show("# Drawn again")
        let again = "return window.before === true ? '' : (document.getElementById('content')?.innerText ?? '')"
        text = ""
        for _ in 0..<200 where !text.contains("Drawn again") {
            try await Task.sleep(for: .milliseconds(50))
            text = (try? await page.webView.callAsyncJavaScript(again, arguments: [:], in: nil, contentWorld: .page) as? String) ?? ""
        }
        #expect(text.contains("Drawn again"))
    }
}

/// The bundled page itself, in a real web view, on the stub: math is typeset, a figure is
/// fetched through the scheme handler with the token, raw HTML stays text and nothing is
/// asked of the network.
@Suite struct ReaderPageTests {
    @Test @MainActor func drawsMathAndFiguresAndRunsNoScriptOfTheDocuments() async throws {
        // A 1×1 PNG.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
        let requests = Locked<[(String, String?)]>([])
        let (session, config) = StubURLProtocol.session { request, _ in
            requests.withLock { $0.append((request.url!.path(), request.value(forHTTPHeaderField: "Authorization"))) }
            return StubURLProtocol.Answer(headers: ["Content-Type": "image/png"], body: png)
        }
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "the-token", refreshToken: "r"))
        )
        let page = ReaderPage(api: APIClient(config: config, session: session, tokens: tokens), caches: AccountCaches(), userID: { nil }, mode: .document)
        let markdown = ReaderURL.rewrite("""
            <!-- page: 2 -->
            ## Loss

            The loss $L = \\sum_i x_i^2$ costs $5 and $6 here, with H<sub>2</sub>O.

            $$E = mc^2 \\tag{1}$$

            $$
            \\int_0^1 x \\, dx
            $$

            ![fig1](sightread://p2/10,20,300,400)
            Figure 1: the curve.

            ![remote](https://example.invalid/tracker.png)

            <script>window.injected = true</script>
            <img src="https://example.invalid/x.png" onerror="window.injected = true">

            | a | b |
            |---|---|
            | 1 | 2 |
            """, documentID: 34)
        page.show(markdown)

        // The page loads and renders on its own time: wait for the figure to be drawn.
        var state: [String: Any] = [:]
        for _ in 0..<200 {
            let value = try await page.webView.callAsyncJavaScript("""
                if (!document.getElementById('content')) { return {} }
                const figure = document.querySelector('img[alt="fig1"]')
                return {
                  inline: document.querySelectorAll('p .katex').length,
                  display: document.querySelectorAll('.katex-display').length,
                  failedMath: document.querySelectorAll('.tex').length,
                  marker: document.querySelector('.page-marker')?.dataset.page ?? null,
                  figureLoaded: !!figure && figure.complete && figure.naturalWidth === 1,
                  remoteMissing: document.querySelector('img[alt="remote"]')?.classList.contains('missing') ?? false,
                  images: document.querySelectorAll('img').length,
                  scripts: document.querySelectorAll('#content script').length,
                  injected: window.injected === true,
                  sub: document.querySelectorAll('sub').length,
                  tables: document.querySelectorAll('.table table').length,
                  text: document.getElementById('content').innerText,
                  fonts: [...document.fonts].filter((font) => font.status === 'loaded').length,
                }
                """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
            state = value ?? [:]
            if state["figureLoaded"] as? Bool == true, state["remoteMissing"] as? Bool == true {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(state["inline"] as? Int == 1)
        #expect(state["display"] as? Int == 2)
        #expect(state["failedMath"] as? Int == 0)
        #expect(state["marker"] as? String == "2")
        #expect(state["figureLoaded"] as? Bool == true)
        #expect(state["sub"] as? Int == 1)
        #expect(state["tables"] as? Int == 1)
        // Raw HTML is text: no element of the document's making, and no script of its ran.
        #expect(state["images"] as? Int == 2)
        #expect(state["scripts"] as? Int == 0)
        #expect(state["injected"] as? Bool == false)
        let text = try #require(state["text"] as? String)
        #expect(text.contains("<script>window.injected = true</script>"))
        #expect(text.contains("costs $5 and $6 here"))
        // The remote picture was refused by the page's policy, and the one request made is
        // the figure's, through the API client, with the token the page never saw.
        #expect(state["remoteMissing"] as? Bool == true)
        let seen = requests.withLock { $0 }
        #expect(seen.map(\.0) == ["/v1/library/documents/34/figures/2/10,20,300,400"])
        #expect(seen.first?.1 == "Bearer the-token")
    }

    @Test func originalKindFollowsTheFileType() {
        let kinds = ["a.pdf": OriginalKind.pdf, "a.png": .image, "a.heic": .image, "a.m4v": .media, "a.mp4": .media,
                     "a.mov": .media, "a.mp3": .media, "a.m4a": .media, "a.txt": .text, "a.csv": .text, "a.zip": .other, "a": .other]
        for (name, kind) in kinds {
            #expect(OriginalKind(name: name) == kind, "\(name)")
        }
    }

    @Test func originalKindPrefersTheMediaType() {
        #expect(OriginalKind(name: "clip", mediaType: "video/mp4") == .media)
        #expect(OriginalKind(name: "clip.bin", mediaType: "audio/mpeg") == .media)
        #expect(OriginalKind(name: "notes.mp4", mediaType: "text/plain") == .text)
    }

    @Test func mediaStreamAsksForTheRangeThePlayerWants() {
        #expect(MediaStream.rangeHeader(offset: 0, length: 2, toEnd: false) == "bytes=0-1")
        #expect(MediaStream.rangeHeader(offset: 65536, length: 1024, toEnd: false) == "bytes=65536-66559")
        #expect(MediaStream.rangeHeader(offset: 4096, length: 10, toEnd: true) == "bytes=4096-")
    }

    @Test func mediaStreamReadsTheWholeFileFromARangedAnswer() async throws {
        let (session, config) = StubURLProtocol.session { request, _ in
            // The token is in a header, never in the address.
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer a", request.url?.query() == nil else {
                return .json("{}", status: 401)
            }
            return request.value(forHTTPHeaderField: "Range") == "bytes=0-1"
                ? StubURLProtocol.Answer(status: 206, headers: ["Content-Type": "video/mp4; charset=binary", "Content-Range": "bytes 0-1/5000"], body: Data([0, 1]))
                : StubURLProtocol.Answer(status: 200, headers: ["Content-Type": "video/mp4"], body: Data([0, 1, 2]))
        }
        let api = APIClient(config: config, session: session, tokens: TokenStore(oauth: OAuthClient(config: config, session: session), secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))))
        var request = api.request("GET", "/v1/library/documents/7/file")
        request.setValue(MediaStream.rangeHeader(offset: 0, length: 2, toEnd: false), forHTTPHeaderField: "Range")
        let (chunks, ranged) = try await api.chunks(for: request)
        #expect(MediaStream.information(from: ranged) == MediaStream.Information(contentType: "public.mpeg-4", length: 5000))
        var body = Data()
        for try await chunk in chunks {
            body.append(chunk)
        }
        #expect(body == Data([0, 1]))
        // A server that ignores `Range` answers 200: nothing to stream from.
        let whole = try await api.chunks(for: api.request("GET", "/v1/library/documents/7/file")).1
        #expect(MediaStream.information(from: whole) == nil)
    }

    @Test func downloadWritesTheBodyToAFileAndRefusesAnError() async throws {
        let (session, config) = StubURLProtocol.session { request, _ in
            request.url?.path() == "/gone"
                ? .json(#"{"error":{"type":"not_found","message":"gone"}}"#, status: 404)
                : StubURLProtocol.Answer(headers: ["Content-Type": "text/plain", "Content-Length": "3"], body: Data("abc".utf8))
        }
        let api = APIClient(config: config, session: session, tokens: TokenStore(oauth: OAuthClient(config: config, session: session), secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))))
        let (file, _) = try await api.download("/kept")
        #expect(try Data(contentsOf: file) == Data("abc".utf8))
        try FileManager.default.removeItem(at: file)
        await #expect(throws: APIError.self) { try await api.download("/gone") }
    }
}
