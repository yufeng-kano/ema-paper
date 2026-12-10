import CoreGraphics
import Foundation
import Testing
@testable import EmaPaper

private func approx(_ a: CGRect?, _ b: CGRect, accuracy: Double = 0.0001) -> Bool {
    guard let a else { return false }
    return abs(a.minX - b.minX) < accuracy && abs(a.minY - b.minY) < accuracy
        && abs(a.width - b.width) < accuracy && abs(a.height - b.height) < accuracy
}

/// docs/ios-originals.md § The jump from the document: `yxyx_norm1000` of the page frame
/// into PDFKit's page space.
@Suite struct PageFrameTests {
    private let sheet = CGRect(x: 0, y: 0, width: 600, height: 800)

    @Test func anUnrotatedPageMeasuresYDownFromTheTopOfItsFrame() {
        // The top-left quarter of the page as shown is the upper half of page space's y.
        #expect(approx(PageFrame.pageRect(box: [0, 0, 500, 500], cropBox: sheet, mediaBox: sheet, rotation: 0), CGRect(x: 0, y: 400, width: 300, height: 400)))
        #expect(approx(PageFrame.pageRect(box: [0, 0, 1000, 1000], cropBox: sheet, mediaBox: sheet, rotation: 0), sheet))
    }

    @Test func aCropBoxInsideItsMediaBoxIsTheFrame() {
        let crop = CGRect(x: 50, y: 100, width: 500, height: 600)
        #expect(approx(PageFrame.pageRect(box: [0, 0, 1000, 1000], cropBox: crop, mediaBox: sheet, rotation: 0), crop))
        // 20–40% across, 10–30% down: x 150…250, y from the frame's top 640 down to 520.
        #expect(approx(PageFrame.pageRect(box: [100, 200, 300, 400], cropBox: crop, mediaBox: sheet, rotation: 0), CGRect(x: 150, y: 520, width: 100, height: 120)))
    }

    @Test(arguments: [
        // A clockwise turn moves the page's bottom-left corner to the top-left of the view.
        (90, CGRect(x: 0, y: 0, width: 300, height: 400)),
        (180, CGRect(x: 300, y: 0, width: 300, height: 400)),
        (270, CGRect(x: 300, y: 400, width: 300, height: 400)),
        (-90, CGRect(x: 300, y: 400, width: 300, height: 400)),
        (450, CGRect(x: 0, y: 0, width: 300, height: 400)),
    ])
    func theTopLeftQuarterAsShownFollowsTheRotation(rotation: Int, expected: CGRect) {
        #expect(approx(PageFrame.pageRect(box: [0, 0, 500, 500], cropBox: sheet, mediaBox: sheet, rotation: rotation), expected))
    }

    @Test func aRotatedFrameKeepsItsOffset() {
        let crop = CGRect(x: 50, y: 100, width: 500, height: 600)
        // The view's top-left corner of a page turned by 90 is the frame's bottom-left.
        let corner = PageFrame.point(u: 0, v: 0, frame: crop, rotation: 90)
        #expect(corner == CGPoint(x: 50, y: 100))
        #expect(approx(PageFrame.pageRect(box: [0, 0, 1000, 1000], cropBox: crop, mediaBox: sheet, rotation: 90), crop))
        // A sliver along the view's top edge is a sliver along the frame's left edge.
        #expect(approx(PageFrame.pageRect(box: [0, 0, 100, 1000], cropBox: crop, mediaBox: sheet, rotation: 90), CGRect(x: 50, y: 100, width: 50, height: 600)))
    }

    @Test func aRotationThatIsNoMultipleOf90TurnsNothing() {
        #expect(PageFrame.normalizedRotation(45) == 0)
        #expect(approx(
            PageFrame.pageRect(box: [0, 0, 500, 500], cropBox: sheet, mediaBox: sheet, rotation: 45),
            PageFrame.pageRect(box: [0, 0, 500, 500], cropBox: sheet, mediaBox: sheet, rotation: 0)!
        ))
    }

    @Test func aCropBoxIsClippedToItsMediaBoxAndOneThatMissesItLeavesTheMediaBox() {
        let overhanging = CGRect(x: 500, y: 700, width: 300, height: 300)
        #expect(approx(PageFrame.pageRect(box: [0, 0, 1000, 1000], cropBox: overhanging, mediaBox: sheet, rotation: 0), CGRect(x: 500, y: 700, width: 100, height: 100)))
        let missing = CGRect(x: 700, y: 900, width: 100, height: 100)
        #expect(approx(PageFrame.pageRect(box: [0, 0, 1000, 1000], cropBox: missing, mediaBox: sheet, rotation: 0), sheet))
    }

    @Test func aBoxIsOrderedAndClampedAndOnlyFourNumbersAreOne() {
        let ordered = PageFrame.pageRect(box: [0, 0, 500, 500], cropBox: sheet, mediaBox: sheet, rotation: 0)!
        #expect(approx(PageFrame.pageRect(box: [500, 500, 0, 0], cropBox: sheet, mediaBox: sheet, rotation: 0), ordered))
        #expect(approx(PageFrame.pageRect(box: [-10, 0, 1200, 1000], cropBox: sheet, mediaBox: sheet, rotation: 0), sheet))
        #expect(PageFrame.pageRect(box: [], cropBox: sheet, mediaBox: sheet, rotation: 0) == nil)
        #expect(PageFrame.pageRect(box: [1, 2, 3], cropBox: sheet, mediaBox: sheet, rotation: 0) == nil)
    }

    @Test func anImageBoxIsInThePicturesPixelsYDown() {
        #expect(approx(PageFrame.imageRect(box: [100, 200, 600, 900], size: CGSize(width: 4000, height: 3000)), CGRect(x: 800, y: 300, width: 2800, height: 1500)))
    }
}

/// docs/ios-originals.md § The PDF view, *Find*.
@Suite struct FindTests {
    @Test func ligaturesAndWidthsAreFoldedAndHitsMapBackToThePagesText() {
        let page = FoldedText("ﬁnd the ﬁle")
        let hits = page.hits(of: FoldedText.query("FI"))
        #expect(hits.map(\.location) == [0, 8])
        #expect(hits.map(\.length) == [1, 1])
        #expect(FoldedText("ＡＢＣ").hits(of: FoldedText.query("abc")).map(\.length) == [3])
    }

    @Test func aRunOfWhitespaceIsOneSpace() {
        let hits = FoldedText("deep\n  learning").hits(of: FoldedText.query("  Deep learning "))
        #expect(hits.count == 1)
        #expect(hits.first?.location == 0 && hits.first?.length == 15)
        #expect(FoldedText(" \n\t ").isBlank)
        #expect(!FoldedText("a").isBlank)
    }

    @Test func hitsNeverOverlapAndKeepCharactersWhole() {
        #expect(FoldedText("aaaa").hits(of: Array("aa")).map(\.location) == [0, 2])
        // An e with its combining accent is é, not e.
        let decomposed = FoldedText("cafe\u{301} bar")
        #expect(decomposed.hits(of: Array("cafe")).isEmpty)
        #expect(decomposed.hits(of: FoldedText.query("café")).first?.length == 5)
        // UTF-16 offsets, as PDFKit's ranges are.
        #expect(FoldedText("x😀y").hits(of: Array("y")).first?.location == 3)
    }

    private func hit(_ page: Int, _ location: Int) -> FindHit {
        FindHit(page: page, location: location, length: 3)
    }

    @Test func aNewQueryStartsAtTheCurrentPageAndCountsAsPagesArrive() {
        var state = FindState()
        state.begin(anchorPage: 2, keeping: nil)
        #expect(state.counter == .searching)
        state.add([hit(0, 5)])
        state.add([hit(1, 0), hit(1, 9)])
        #expect(state.counter == .searching)
        state.add([hit(2, 4)])
        #expect(state.counter == .position(4, 4))
        state.add([hit(3, 1)])
        #expect(state.counter == .position(4, 5))
        state.finish(anyText: true)
        #expect(state.currentHit == hit(2, 4))
    }

    @Test func withNoHitAfterTheCurrentPageItWrapsToTheFirst() {
        var state = FindState()
        state.begin(anchorPage: 5, keeping: nil)
        state.add([hit(0, 1), hit(1, 1)])
        #expect(state.current == nil)
        state.finish(anyText: true)
        #expect(state.counter == .position(1, 2))
    }

    @Test func aQueryTypedFurtherKeepsItsHitOrTakesTheNextOne() {
        var kept = FindState()
        kept.begin(anchorPage: 0, keeping: hit(1, 10))
        kept.add([hit(0, 2)])
        kept.add([hit(1, 10), hit(1, 30)])
        #expect(kept.currentHit == hit(1, 10))

        var moved = FindState()
        moved.begin(anchorPage: 0, keeping: hit(1, 10))
        moved.add([hit(0, 2)])
        moved.add([hit(1, 30)])
        #expect(moved.currentHit == hit(1, 30))
    }

    @Test func stepsWrapBothWays() {
        var state = FindState()
        state.begin(anchorPage: 0, keeping: nil)
        state.add([hit(0, 1), hit(2, 1), hit(4, 1)])
        state.finish(anyText: true)
        state.previous()
        #expect(state.counter == .position(3, 3))
        state.next()
        #expect(state.counter == .position(1, 3))
        state.next()
        #expect(state.counter == .position(2, 3))
    }

    @Test func aFileWithNoTextSaysSoAndOneWithTextAndNoHitSaysNoResults() {
        var scan = FindState()
        scan.begin(anchorPage: 0, keeping: nil)
        scan.finish(anyText: false)
        #expect(scan.counter == .noText)
        #expect(!scan.canStep)

        var none = FindState()
        none.begin(anchorPage: 0, keeping: nil)
        none.finish(anyText: true)
        #expect(none.counter == .noResults)
        none.clear()
        #expect(none.counter == .idle)
    }
}

/// docs/ios-originals.md § Which view shows what.
@Suite struct OriginalSourceTests {
    private func row(kind: String, name: String, mediaType: String? = nil, original: Bool? = nil) -> Library.Document {
        let json: [String: Any?] = [
            "id": 7, "folder_id": nil, "name": name, "path": name, "kind": kind, "status": kind == "file" || kind == "markdown" ? nil : "succeeded",
            "media_type": mediaType, "page_count": nil, "size_bytes": 10, "original": original,
        ]
        let data = try! JSONSerialization.data(withJSONObject: json.mapValues { $0 ?? NSNull() })
        return try! JSONDecoder().decode(Library.Document.self, from: data)
    }

    @Test func aKeptFileIsReadFromItsFileRouteInTheViewItsTypePicks() {
        let cases: [(String, String?, OriginalViewer)] = [
            ("paper.pdf", "application/pdf", .pdf),
            ("photo.heic", "image/heic", .image),
            ("drawing.svg", "image/svg+xml", .image),
            ("clip.bin", "video/mp4", .player),
            ("talk.m4a", nil, .player),
            ("notes.txt", "text/plain", .text),
            ("archive.zip", "application/zip", .noPreview),
        ]
        for (name, mediaType, viewer) in cases {
            let source = OriginalSource.of(row(kind: "file", name: name, mediaType: mediaType))
            #expect(source?.viewer == viewer, "\(name)")
            #expect(source?.path == "/v1/library/documents/7/file")
        }
    }

    @Test func onlyAKeptVideoOrAudioFileStreamsAndOnlyAPDFOrAnImageDownloadsOnOpen() {
        let video = OriginalSource.of(row(kind: "file", name: "clip.mp4", mediaType: "video/mp4"))!
        #expect(video.streams && !video.downloadsOnOpen)
        let zip = OriginalSource.of(row(kind: "file", name: "a.zip"))!
        #expect(!zip.streams && !zip.downloadsOnOpen)
        let text = OriginalSource.of(row(kind: "file", name: "a.txt"))!
        #expect(!text.downloadsOnOpen)
        let pdf = OriginalSource.of(row(kind: "file", name: "a.pdf"))!
        #expect(pdf.downloadsOnOpen && !pdf.streams)
    }

    @Test func aParseIsReadFromItsOriginalByItsKindUnlessNoneWasKept() {
        let pdf = OriginalSource.of(row(kind: "pdf", name: "iBOT.pdf", original: true))
        #expect(pdf == OriginalSource(path: "/v1/library/documents/7/original", viewer: .pdf, streams: false))
        // The library list carries no `original`: the row's kind decides.
        #expect(OriginalSource.of(row(kind: "image", name: "scan", original: nil))?.viewer == .image)
        #expect(OriginalSource.of(row(kind: "pdf", name: "iBOT.pdf", original: false)) == nil)
        #expect(OriginalSource.of(row(kind: "markdown", name: "notes.md")) == nil)
    }
}

/// docs/ios-originals.md § The PDF view, *Zoom*; § The image view.
@Suite struct ZoomTests {
    @Test func aFitBetweenRungsStepsToTheRungAboveOrBelow() {
        let range = Zoom.wideRange(fit: 0.26)
        #expect(Zoom.stepIn(from: 0.26, rungs: Zoom.rungs, range: range) == 0.5)
        #expect(Zoom.stepOut(from: 0.26, rungs: Zoom.rungs, range: range) == 0.25)
        // Whole percentages: 100.4% is 100%.
        #expect(Zoom.stepIn(from: 1.004, rungs: Zoom.rungs, range: range) == 1.25)
        #expect(Zoom.stepIn(from: 5, rungs: Zoom.rungs, range: range) == 5)
        #expect(Zoom.stepOut(from: 0.25, rungs: Zoom.rungs, range: range) == 0.25)
    }

    @Test func theRangesFollowTheFit() {
        #expect(Zoom.wideRange(fit: 0.1) == 0.1...5)
        #expect(Zoom.wideRange(fit: 0.8) == 0.25...5)
        #expect(Zoom.phoneRange(fit: 0.25) == 0.25...1.25)
        #expect(Zoom.phoneRange(fit: 0.1) == 0.1...1)
        #expect(Zoom.phoneRungs(fit: 0.1).map(Zoom.percent) == [10, 20, 30, 50, 100])
        // From fit, a phone's + goes to 2× fit and − stays at the floor.
        let range = Zoom.phoneRange(fit: 0.1)
        #expect(Zoom.stepIn(from: 0.1, rungs: Zoom.phoneRungs(fit: 0.1), range: range) == 0.2)
        #expect(Zoom.stepOut(from: 0.1, rungs: Zoom.phoneRungs(fit: 0.1), range: range) == 0.1)
    }

    @Test func fitShowsThePictureWholeAndNeverAbove100Percent() {
        let fit = Zoom.fit(content: CGSize(width: 4032, height: 3024), pane: CGSize(width: 1000, height: 800), gutter: 16)
        #expect(abs(fit - 968.0 / 4032) < 0.0001)
        #expect(Zoom.fit(content: CGSize(width: 200, height: 100), pane: CGSize(width: 1000, height: 800), gutter: 16) == 1)
        // A tall screenshot fits by its height.
        let tall = Zoom.fit(content: CGSize(width: 1000, height: 20000), pane: CGSize(width: 1000, height: 800), gutter: 0)
        #expect(abs(tall - 0.04) < 0.0001)
    }

    @Test func aDoubleTapGoesFromFitAndBackToIt() {
        #expect(Zoom.doubleTap(scale: 0.3, fit: 0.3, isFit: true, phone: false) == 1)
        #expect(Zoom.doubleTap(scale: 1, fit: 0.3, isFit: false, phone: false) == 0.3)
        #expect(Zoom.doubleTap(scale: 1, fit: 1, isFit: true, phone: false) == 2)
        #expect(Zoom.doubleTap(scale: 0.3, fit: 0.3, isFit: true, phone: true) == 0.6)
        #expect(Zoom.doubleTap(scale: 0.9, fit: 0.3, isFit: false, phone: true) == 0.3)
    }

    @Test func thePageFieldGoesToANumberClampedAndCancelsOtherwise() {
        #expect(PageEntry.target("7", current: 3, total: 14) == 7)
        #expect(PageEntry.target(" 5 ", current: 3, total: 14) == 5)
        #expect(PageEntry.target("99", current: 3, total: 14) == 14)
        #expect(PageEntry.target("0", current: 3, total: 14) == 1)
        #expect(PageEntry.target("", current: 3, total: 14) == nil)
        #expect(PageEntry.target("abc", current: 3, total: 14) == nil)
        #expect(PageEntry.target("3", current: 3, total: 14) == nil)
    }
}

@Suite struct OriginalFactsTests {
    @Test func aDurationIsCutToTheSecond() {
        #expect(OriginalFacts.duration(768) == "12:48")
        #expect(OriginalFacts.duration(3723.9) == "1:02:03")
        #expect(OriginalFacts.duration(59.99) == "0:59")
        #expect(OriginalFacts.duration(.infinity) == nil)
        #expect(OriginalFacts.duration(.nan) == nil)
    }

    @Test func dimensionsAndLocation() {
        #expect(OriginalFacts.dimensions(CGSize(width: 4032, height: 3024)) == "4032 × 3024")
        #expect(OriginalFacts.dimensions(.zero) == nil)
        #expect(OriginalFacts.location(path: "Papers/2026/iBOT.pdf") == "Papers/2026")
        #expect(OriginalFacts.location(path: "iBOT.pdf") == nil)
    }

    @Test func aCharacterCutAtTheLimitIsDroppedNotReplaced() {
        let accented = Data("hé".utf8)
        #expect(TextPreview.decode(accented) == "hé")
        #expect(TextPreview.decode(accented.prefix(2)) == "h")
        let emoji = Data("a😀".utf8)
        #expect(TextPreview.decode(emoji.prefix(4)) == "a")
        #expect(TextPreview.decode(emoji) == "a😀")
        #expect(TextPreview.decode(Data("plain".utf8)) == "plain")
        #expect(TextPreview.decode(Data()) == "")
    }

    @Test func aFailureIsClassedByItsCause() {
        #expect(OriginalFailure(APIError(status: 401, type: "auth", message: "")) == .signedOut)
        #expect(OriginalFailure(SignedOutError()) == .signedOut)
        #expect(OriginalFailure(APIError(status: 404, type: "invalid_request", message: "")) == .gone)
        #expect(OriginalFailure(APIError(status: 503, type: "upstream", message: "")) == .network)
        #expect(OriginalFailure(URLError(.notConnectedToInternet)) == .network)
        #expect(OriginalFailure(URLError(.cancelled)) == .stopped)
        guard case .refused = OriginalFailure(APIError(status: 402, type: "insufficient_credits", message: "")) else {
            Issue.record("A 402 is the server's refusal, not a lost connection")
            return
        }
    }
}

/// The Originals part's routes, on stubs.
@Suite struct OriginalsAPITests {
    private func api(_ handler: @escaping StubURLProtocol.Handler) -> APIClient {
        let (session, config) = StubURLProtocol.session(handler)
        let tokens = TokenStore(
            oauth: OAuthClient(config: config, session: session),
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r"))
        )
        return APIClient(config: config, session: session, tokens: tokens)
    }

    @Test func convertAsksForTheDocumentToOpenOnItsText() async throws {
        let seen = Locked<[(String, String, String?, Data)]>([])
        let client = api { request, body in
            seen.withLock { $0.append((request.httpMethod ?? "", request.url!.path(), request.value(forHTTPHeaderField: "X-Requested-With"), body)) }
            return .json(#"{"id": 7}"#)
        }
        try await client.convert(documentID: 7, view: "markdown")
        let sent = try #require(seen.withLock { $0 }.first)
        #expect(sent.0 == "POST" && sent.1 == "/api/library/documents/7/convert")
        #expect(sent.2 == "EmaPaper-iOS")
        #expect(try JSONSerialization.jsonObject(with: sent.3) as? [String: String] == ["view": "markdown"])
    }

    @Test func aRefusedConversionIsThrownWithItsType() async {
        let client = api { _, _ in
            .json(#"{"error": {"type": "insufficient_credits", "message": "Not enough credits."}}"#, status: 402)
        }
        await #expect(throws: APIError(status: 402, type: "insufficient_credits", message: "Not enough credits.")) {
            try await client.convert(documentID: 7, view: "markdown")
        }
    }

    @Test func theTextsFirstBytesComeFromOneRangedRead() async throws {
        let ranges = Locked<[String?]>([])
        let client = api { request, _ in
            ranges.withLock { $0.append(request.value(forHTTPHeaderField: "Range")) }
            switch request.url!.path() {
            case "/ranged": return StubURLProtocol.Answer(status: 206, headers: ["Content-Range": "bytes 0-3/10"], body: Data("abcd".utf8))
            case "/whole": return StubURLProtocol.Answer(status: 200, headers: ["Content-Length": "10"], body: Data("abcdefghij".utf8))
            case "/empty": return StubURLProtocol.Answer(status: 416, headers: [:], body: Data())
            case "/short": return StubURLProtocol.Answer(status: 206, headers: ["Content-Range": "bytes 0-2/3"], body: Data("abc".utf8))
            default: return .json(#"{"error": {"type": "invalid_request", "message": "gone"}}"#, status: 404)
            }
        }
        let ranged = try await client.prefix("/ranged", limit: 4)
        #expect(ranged == FilePrefix(data: Data("abcd".utf8), total: 10, isCut: true))
        // A server that ignores the range is read only as far as the limit.
        let whole = try await client.prefix("/whole", limit: 4)
        #expect(whole.data == Data("abcd".utf8) && whole.isCut)
        #expect(try await client.prefix("/empty", limit: 4) == FilePrefix(data: Data(), total: 0, isCut: false))
        #expect(try await client.prefix("/short", limit: 4).isCut == false)
        await #expect(throws: APIError.self) { try await client.prefix("/gone", limit: 4) }
        #expect(ranges.withLock { $0 }.allSatisfy { $0 == "bytes=0-3" })
    }
}
