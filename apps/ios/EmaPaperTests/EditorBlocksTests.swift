import Foundation
import Testing
@testable import EmaPaper

// The block model against the web's own fixtures (apps/web/app/lib/markdown.test.ts): the
// app and the browser must read and write a document the same way (docs/ios-editor.md § One
// parser, the web's).

/// A block as the reader sees it: its kind and what it reads as, its bytes left out.
private func kinds(_ markdown: String) -> [[String]] {
    Markdown.parse(markdown).map { $0.blocks.map(\.kindName) }
}

private func lines(_ lines: String...) -> String {
    lines.joined(separator: "\n")
}

@Suite struct EditorRoundTripTests {
    /// One of every shape the parser knows, in the layout the pipeline assembles.
    static let document = lines(
        "<!-- page: 1 -->",
        "## 1.1 Sequential decision making",
        "",
        "An agent interacts with an environment over a sequence of discrete",
        "time steps, observing a **state** and a reward $r_t$.",
        "",
        "- First item",
        "  wrapped onto a second line",
        "- Second item",
        "",
        "1. Alpha",
        "2) Beta",
        "",
        "| Policy | Return |",
        "| --- | --- |",
        #"| Random \| noise | 1.2 |"#,
        "",
        "Region | Revenue",
        "--- | ---",
        "APAC | 1,204",
        "",
        "$$",
        #"\begin{aligned}"#,
        "E &= mc^2",
        #"\end{aligned}"#,
        "$$",
        "",
        #"$$G_t = r_t + \gamma r_{t+1} \tag{1.6}$$"#,
        "",
        "```python",
        "def f(x):",
        "    return x + 1",
        "```",
        "",
        "![fig1](sightread://p1/120,60,480,940)",
        "Figure 1. The agent-environment loop.",
        "",
        "<!-- page: 2 -->",
        "### Contents",
        "",
        "**1 Introduction** **13**",
        "1.1 Sequential decision making . . . . . . . 13",
        "1.2 Canonical models.....17",
        "",
        "<!-- page: 3 -->"
    )

    @Test func everyShapeIsReadAsTheWebReadsIt() {
        #expect(kinds(Self.document) == [
            ["h2", "p", "list", "list", "table", "table", "math", "math", "code", "fig"],
            ["h3", "toc"],
            [],
        ])
        let blocks = Markdown.parse(Self.document)[0].blocks
        #expect(blocks[2].src == "- First item\n  wrapped onto a second line\n- Second item")
        #expect(blocks[2].kind == .list(ordered: false, items: ["First item wrapped onto a second line", "Second item"], start: nil))
        #expect(blocks[4].kind == .table(header: ["Policy", "Return"], rows: [["Random | noise", "1.2"]]))
        #expect(blocks[6].src == "$$\n\\begin{aligned}\nE &= mc^2\n\\end{aligned}\n$$")
        #expect(blocks[8].kind == .code(text: "def f(x):\n    return x + 1", lang: "python"))
        #expect(blocks[9].kind == .figure(id: "fig1", page: 1, bbox: [120, 60, 480, 940], caption: "Figure 1. The agent-environment loop."))
    }

    @Test func parseAndSerializeAreByteStable() {
        #expect(Markdown.serialize(Markdown.parse(Self.document)) == Self.document)
    }

    @Test(arguments: [
        lines("<!-- page: 1 -->", "Text.", "", "---", "", #"\["#, "x^2", #"\]"#),
        lines("# Title", "", "Body."),
        lines("Intro.", "", "<!-- page: 2 -->", "Body."),
        lines("<!-- page: 1 -->", "## Real", "", "> ## Quoted heading", "> text", "", "Body."),
        lines("> Words $x$", ">", "> - item"),
        lines("![shot](figures/img-0123456789abcdef.png)", "The login screen"),
        lines("<!-- page: 1 -->", "First.", "", "<!-- reviewer: check this -->", "", "Second."),
        lines("5. five", "6. six"),
        lines("| A | B |", "|:--|--:|", "| 1<br>2 | **3** |"),
        "",
    ])
    func eachShapeComesBackByteForByte(markdown: String) {
        #expect(Markdown.serialize(Markdown.parse(markdown)) == markdown)
    }

    @Test func aMarkerAfterLeadingTextOfThatPageTakesItIn() {
        #expect(Markdown.serialize(Markdown.parse(lines("# Title", "<!-- page: 1 -->", "Body."))) == "<!-- page: 1 -->\n# Title\n\nBody.")
        #expect(Markdown.serialize([PageBlocks(page: 4, blocks: [])]) == "<!-- page: 4 -->")
    }

    @Test func anEmptyDocumentHasNoPage() {
        #expect(Markdown.parse("").isEmpty)
        #expect(Markdown.appendSource("", "First words.") == "First words.")
        #expect(Markdown.appendSource(lines("<!-- page: 1 -->", "First.", "", "<!-- page: 2 -->"), "Back again.")
            == lines("<!-- page: 1 -->", "First.", "", "<!-- page: 2 -->", "Back again."))
    }

    static let edited = lines(
        "<!-- page: 1 -->", "## Heading", "", "First paragraph.", "", "| A | B |", "| --- | --- |", "| 1 | 2 |", "", "<!-- page: 2 -->", "Second page."
    )

    @Test func anEditTouchesOnlyItsBlock() {
        let one = Markdown.replaceSources(Self.edited, [(BlockAt(page: 0, index: 1), "First paragraph, revised.")])
        #expect(one == Self.edited.replacingOccurrences(of: "First paragraph.", with: "First paragraph, revised."))
        let split = Markdown.replaceSources(Self.edited, [(BlockAt(page: 1, index: 0), "Second page.\n\nAnd a third paragraph.")])
        #expect(Markdown.parse(split)[1].blocks.map(\.kind) == [.paragraph(text: "Second page."), .paragraph(text: "And a third paragraph.")])
        let emptied = Markdown.replaceSources(Self.edited, [(BlockAt(page: 0, index: 2), "   ")])
        #expect(emptied == lines("<!-- page: 1 -->", "## Heading", "", "First paragraph.", "", "<!-- page: 2 -->", "Second page."))
        #expect(Markdown.replaceSources("<!-- page: 1 -->\n\n\nFirst.", []) == "<!-- page: 1 -->\n\n\nFirst.")
    }

    @Test func aCommentStaysThroughAnEditElsewhere() {
        let source = "<!-- page: 1 -->\n\nFirst.\n\n<!-- reviewer: check this -->\n\nSecond."
        #expect(kinds(source) == [["p", "comment", "p"]])
        #expect(Markdown.replaceSources(source, [(BlockAt(page: 0, index: 0), "First, edited.")])
            == "<!-- page: 1 -->\nFirst, edited.\n\n<!-- reviewer: check this -->\n\nSecond.")
    }
}

@Suite struct EditorShapeTests {
    @Test func displayMathTakesBothSpellingsAndAReferenceStaysProse() {
        let blocks = Markdown.parseBlocks(lines(#"\[ E = mc^2 \]"#, "", #"\[87] A. Author, A title."#, "", #"\[87\]"#))
        #expect(blocks.map(\.kind) == [.math(text: "E = mc^2"), .paragraph(text: #"\[87] A. Author, A title."#), .paragraph(text: #"\[87\]"#)])
        let line = #"\[x^2\] and \[y^2\]"#
        #expect(Markdown.parseBlocks(line).map(\.kind) == [.paragraph(text: line)])
        #expect(Markdown.parseBlocks(lines("where:", "$$x = 1$$")).map(\.kind) == [.paragraph(text: "where:"), .math(text: "x = 1")])
        #expect(Markdown.parseBlocks(lines("$$x$$ where x is small", "", "Next.")).map(\.kindName) == ["p", "p"])
    }

    @Test func anUnclosedFenceStopsAtItsPage() {
        let pages = Markdown.parse(lines("<!-- page: 1 -->", "$$", "x", "<!-- page: 2 -->", "After."))
        #expect(pages.map { $0.blocks.map(\.kindName) } == [["math"], ["p"]])
    }

    @Test func aRuleIsNotAListAndEndsOne() {
        #expect(Markdown.parseBlocks(lines("* * *", "", "___", "", "- item")).map(\.kindName) == ["hr", "hr", "list"])
        for rule in ["- - -", "* * *", "---"] {
            #expect(Markdown.parseBlocks(lines("- Item", rule, "Footnote.")).map(\.kindName) == ["list", "hr", "p"])
        }
    }

    @Test func aContentsRunKeepsItsLines() {
        let rows = ["**2 Value-based RL** **31**", "2.1 Basic concepts . . . . . . 31", "Part one"]
        guard case .toc(let entries) = Markdown.parseBlocks(rows.joined(separator: "\n"))[0].kind else {
            Issue.record("not a contents run")
            return
        }
        #expect(entries.map { $0.title + $0.leader + ($0.page ?? "") } == rows)
        #expect(entries[2] == TocEntry(title: "Part one", leader: "", page: nil))
        #expect(Markdown.parseBlocks(lines("The year was", "1984 and so on... and then", "chapter 7")).map(\.kindName) == ["p"])
    }

    @Test func aFigureCaptionIsTheNextLineUnlessItStartsABlock() {
        #expect(Markdown.parseBlocks(lines("![fig1](sightread://p1/0,0,1,1)", "## Next")).first?.caption == nil)
        #expect(Markdown.parseBlocks(lines("<!-- page: 4 -->", "![fig2](sightread://p7/1,2,3,4)")).first?.kind == .figure(id: "fig2", page: 7, bbox: [1, 2, 3, 4], caption: nil))
        // Only the image store's names are images: a URL stays text.
        #expect(Markdown.parseBlocks("![x](https://example.invalid/x.png)").map(\.kindName) == ["p"])
    }

    @Test func aQuotesHeadingIsNotASection() {
        let pages = Markdown.parse(lines("<!-- page: 1 -->", "## Real", "", "> ## Quoted heading", "> text", "", "Body."))
        #expect(Outline.entries(pages).map(\.plain) == ["Real"])
        #expect(Markdown.sectionSource(pages, at: BlockAt(page: 0, index: 0)) == "## Real\n\n> ## Quoted heading\n> text\n\nBody.")
    }

    @Test func slugsNumberRepeatsAsGitHubDoes() {
        let pages = Markdown.parse(lines("## 3.2 Attention", "", "## Exercises", "", "## Exercises"))
        #expect(Outline.entries(pages).map(\.slug) == ["32-attention", "exercises", "exercises-1"])
    }

    @Test func blocksReadAsTheirText() {
        let blocks = Markdown.parseBlocks(lines(
            "**Bold** and $x_1$ text", "", "- one", "- *two*", "", "| A | B |", "| --- | --- |", "| 1 | **2** |", "",
            "![fig1](sightread://p1/0,0,1,1)", "Figure 1: *curves*", "", "> quoted $y$"
        ))
        #expect(blocks.map { Inline.blockPlain($0) } == ["Bold and x_1 text", "one two", "A B 1 2", "Figure 1: curves", "quoted y"])
        #expect(Inline.firstWords("one two three four five six seven eight nine ten") == "one two three four five six seven eight")
        #expect(Inline.firstWords(String(repeating: "注意力機制", count: 20)) == String(repeating: "注意力機制", count: 12))
    }
}

@Suite struct EditorMoveTests {
    static let doc = lines(
        "<!-- page: 1 -->", "## A", "", "one", "", "<!-- note on one -->", "", "two", "", "<!-- page: 2 -->", "three", "", "![fig1](sightread://p2/1,2,3,4)"
    )

    @Test func aMoveIsASpliceThatCarriesItsComment() {
        let moved = Markdown.moveBlocks(Self.doc, from: BlockAt(page: 0, index: 1), to: BlockAt(page: 0, index: 1), target: BlockAt(page: 1, index: 1), after: false)
        #expect(moved?.markdown == lines(
            "<!-- page: 1 -->", "## A", "", "two", "", "<!-- page: 2 -->", "three", "", "one", "", "<!-- note on one -->", "", "![fig1](sightread://p2/1,2,3,4)"
        ))
        #expect(moved?.first == BlockAt(page: 1, index: 1))
        #expect(moved?.last == BlockAt(page: 1, index: 2))
    }

    @Test func aMoveCrossesMarkersAndAFigureKeepsItsPage() throws {
        let moved = try #require(Markdown.moveBlocks(Self.doc, from: BlockAt(page: 1, index: 0), to: BlockAt(page: 1, index: 1), target: BlockAt(page: 0, index: 0), after: false))
        let pages = Markdown.parse(moved.markdown)
        #expect(pages.map(\.page) == [1, 2])
        #expect(pages[0].blocks.map(\.kindName) == ["p", "fig", "h2", "p", "comment", "p"])
        #expect(pages[1].blocks.isEmpty)
        #expect(moved.markdown.hasSuffix("<!-- page: 2 -->"))
    }

    @Test func aMoveAfterATargetLandsPastItsComments() throws {
        let moved = try #require(Markdown.moveBlocks(Self.doc, from: BlockAt(page: 0, index: 0), to: BlockAt(page: 0, index: 0), target: BlockAt(page: 0, index: 1), after: true))
        #expect(Markdown.parse(moved.markdown)[0].blocks.map(\.src) == ["one", "<!-- note on one -->", "## A", "two"])
    }

    @Test func aMoveThatChangesNothingIsNone() {
        #expect(Markdown.moveBlocks(Self.doc, from: BlockAt(page: 0, index: 0), to: BlockAt(page: 0, index: 1), target: BlockAt(page: 0, index: 1), after: true) == nil)
        #expect(Markdown.moveBlocks(Self.doc, from: BlockAt(page: 0, index: 0), to: BlockAt(page: 0, index: 0), target: BlockAt(page: 0, index: 1), after: false) == nil)
        #expect(Markdown.moveBlocks(lines("one", "", "two"), from: BlockAt(page: 0, index: 1), to: BlockAt(page: 0, index: 1), target: BlockAt(page: 0, index: 0), after: false)?.markdown == lines("two", "", "one"))
    }

    @Test func anImageLandsWhereItWasPutWhateverMovedMeanwhile() {
        let markdown = lines("Alpha.", "", "Beta.", "", "Gamma.")
        let near = Markdown.placeNear(markdown, target: BlockAt(page: 0, index: 1), after: true)
        // A block is added above the place while the image uploads.
        let changed = "New first.\n\n" + markdown
        let place = Markdown.findPlace(changed, near)
        #expect(place.target == BlockAt(page: 0, index: 2) && place.after)
        let inserted = Markdown.insertBlocks(changed, target: place.target, after: place.after, src: "![pic](figures/img-0123456789abcdef.png)")
        #expect(inserted?.markdown == lines("New first.", "", "Alpha.", "", "Beta.", "", "![pic](figures/img-0123456789abcdef.png)", "", "Gamma."))
        #expect(Markdown.insertedImageLine(fileName: "My [screen].shot.png", path: "figures/img-0123456789abcdef.png") == "![My screen .shot](figures/img-0123456789abcdef.png)")
    }

    @Test func foldsHideTheirSectionAndAMoveStepsOverOne() {
        let pages = Markdown.parse(lines("## A", "", "a1", "", "### A.1", "", "a2", "", "## B", "", "b1"))
        let placed = Markdown.placed(pages)
        let folds = BlockRules.folds(placed, Outline.entries(pages), collapsed: ["a"])
        #expect(folds.hidden == [BlockAt(page: 0, index: 1), BlockAt(page: 0, index: 2), BlockAt(page: 0, index: 3)])
        #expect(folds.counts[BlockAt(page: 0, index: 0)] == 3)
        let rows = BlockRules.rows(placed, folds)
        #expect(rows.map(\.first) == [BlockAt(page: 0, index: 0), BlockAt(page: 0, index: 4), BlockAt(page: 0, index: 5)])
        // b1 moved up steps over B, then over the whole fold of A.
        let up = BlockRules.moveTarget(rows, run: (BlockAt(page: 0, index: 4), BlockAt(page: 0, index: 4)), down: true)
        #expect(up?.target == BlockAt(page: 0, index: 5) && up?.after == true)
        let down = BlockRules.moveTarget(rows, run: (BlockAt(page: 0, index: 4), BlockAt(page: 0, index: 4)), down: false)
        #expect(down?.target == BlockAt(page: 0, index: 0) && down?.after == false)
    }

    @Test func aFoldFollowsItsHeadingThroughAnEdit() {
        let before = Markdown.parse(lines("## Exercises", "", "a", "", "## Exercises", "", "b"))
        let after = Markdown.parse(lines("## Exercises", "", "b"))
        let followed = BlockRules.followFolds(["exercises-1"], before: Outline.entries(before), beforePages: before, after: Outline.entries(after), afterPages: after)
        #expect(followed == ["exercises"])
    }

    @Test func theMostRecentHundredDocumentsKeepTheirFolds() {
        var memory: [String: BlockRules.FoldMemoryEntry] = [:]
        for id in 0..<105 {
            memory = BlockRules.remember(memory, id: String(id), slugs: ["a"], now: Double(id))
        }
        #expect(memory.count == 100)
        #expect(memory["0"] == nil && memory["104"] != nil)
        #expect(BlockRules.remember(memory, id: "104", slugs: [], now: 200)["104"] == nil)
    }
}

/// The web's expressions read as JavaScript reads them, where ICU's own classes and anchors
/// differ (docs/ios-editor.md § One parser, the web's). Each answer is what Node gives for the
/// same literal.
@Suite struct EditorPatternTests {
    @Test func whiteSpaceIsJavaScripts() {
        // U+0085 is not white space and U+FEFF is.
        #expect(!Markdown.headingLine.test("#\u{0085}"))
        #expect(Markdown.quoteMarker.test("\u{FEFF}> quoted"))
        #expect(!Pattern(#"(?<=\S)x"#).test("\u{FEFF}x"))
        #expect(Pattern(#"(?<=\S)x"#).test("\u{0085}x"))
        // Inside a class, and `[\s\S]` still takes every unit.
        #expect(Pattern(#"^[^\s`]$"#).test("\u{0085}"))
        #expect(!Pattern(#"^[^\s`]$"#).test("\u{FEFF}"))
        #expect(Pattern(#"^[\s\S]$"#).test("\u{0085}") && Pattern(#"^[\s\S]$"#).test("\u{FEFF}") && Pattern(#"^[\s\S]$"#).test("a"))
        #expect(" \u{0085}a \u{FEFF}".jsTrimmed == "\u{0085}a")
    }

    @Test func digitsAreASCII() {
        #expect(Markdown.listItem.test("1. x"))
        #expect(!Markdown.listItem.test("\u{FF11}. x"))
        #expect(!Markdown.pageMarker.test("<!-- page: \u{0661} -->"))
    }

    @Test func aDotAndTheAnchorsSeeJavaScriptsLineEnds() {
        // `.` takes U+000B, U+000C and U+0085, and stops at the four line ends.
        #expect(Markdown.headingLine.exec("# a\u{0085}")?[2] == "a\u{0085}")
        #expect(Pattern(#"^.$"#).test("\u{000B}") && Pattern(#"^.$"#).test("\u{000C}"))
        #expect(!Pattern(#"^.$"#).test("\u{2028}"))
        // `$` never matches before a final line break.
        #expect(!Markdown.headingLine.test("# a\n"))
        // Multiline: lines end at `\n`, `\r`, U+2028 and U+2029, and a `\r\n` holds two ends.
        #expect(Pattern(#"^x$"#, multiline: true).matches("x\u{0085}x").isEmpty)
        #expect(Pattern(#"^x$"#, multiline: true).matches("x\nx").count == 2)
        #expect(Pattern(#"^x$"#, multiline: true).matches("x\u{2028}x").count == 2)
        #expect(Pattern(#"^x$"#, multiline: true).matches("x\r\nx").map(\.location) == [0, 3])
    }
}
