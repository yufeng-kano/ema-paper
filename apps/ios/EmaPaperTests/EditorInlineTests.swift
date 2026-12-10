import Foundation
import Testing
@testable import EmaPaper

// Inline content and the math delimiter rules, by the web's own cases
// (apps/web/app/lib/markdown.test.ts, richdoc.test.ts; docs/web.md § Result viewer, *Math*).

@Suite struct EditorMathDelimiterTests {
    @Test func dollarsMakeAFormulaButPricesStayPrices() {
        #expect(Inline.parseInline("Qingwen Bu$^{1,2}$, Yanting Yang$^2$") == [
            .text("Qingwen Bu"), .math(tex: "^{1,2}"), .text(", Yanting Yang"), .math(tex: "^2"),
        ])
        #expect(Inline.parseInline("costs $5 and $6 total") == [.text("costs $5 and $6 total")])
        #expect(Inline.parseInline("cost $5 and variable $x$") == [.text("cost $5 and variable "), .math(tex: "x")])
    }

    @Test func aSpanClosesAtBraceDepthZero() {
        let tex = #"\text{\sout{$E'_v = 1$}}"#
        #expect(Inline.parseInline("w/o Visual: $\(tex)$") == [.text("w/o Visual: "), .math(tex: tex)])
        let cases = #"\begin{cases} \text{\sout{$a = 1,$}} \\ b = \bcancel{2} \end{cases}"#
        #expect(Inline.parseInline("$\(cases)$ ends") == [.math(tex: cases), .text(" ends")])
    }

    @Test func anEscapedDollarOrACodeSpanOpensNothing() {
        #expect(Inline.parseInline(#"costs \$5 and \$6"#) == [.text("costs $5 and $6")])
        #expect(Inline.parseInline("write `$x$` literally") == [.text("write "), .code("$x$", src: "`$x$`"), .text(" literally")])
        #expect(Inline.parseInline("cost $5 and `$x$`") == [.text("cost $5 and "), .code("$x$", src: "`$x$`")])
        #expect(Inline.parseInline("a ` b $x$") == [.text("a ` b "), .math(tex: "x")])
        #expect(Inline.parseInline(#"show \` then $x$ and `code`"#) == [.text("show ` then "), .math(tex: "x"), .text(" and "), .code("code", src: "`code`")])
    }

    @Test func latexParenthesesAreInlineMath() {
        #expect(Inline.parseInline(#"the student \( g_{\theta_s} \) is"#) == [.text("the student "), .math(tex: #"g_{\theta_s}"#), .text(" is")])
        #expect(Inline.parseInline(#"a \\(b\) c"#) == [.text(#"a \(b) c"#)])
        #expect(Inline.parseInline(#"`\(x\)`"#) == [.code(#"\(x\)"#, src: #"`\(x\)`"#)])
    }

    @Test func bracketsAreMathOnlyAroundTeXSoAReferenceStaysOne() {
        #expect(Inline.parseInline(#"so \[ x^2 \] holds"#) == [.text("so "), .math(tex: "x^2"), .text(" holds")])
        #expect(Inline.parseInline(#"see \[87\] and \[12]"#) == [.text("see [87] and [12]")])
        #expect(Inline.parseInline(#"\[x^2\] and \[y^2\]"#) == [.math(tex: "x^2"), .text(" and "), .math(tex: "y^2")])
        #expect(Inline.parseInline(#"\[87] Seonghyeon Ye, Joel Jang"#) == [.text("[87] Seonghyeon Ye, Joel Jang")])
    }

    @Test func anUnderscoreInAFormulaIsNeverEmphasis() {
        #expect(Inline.parseInline("$a_{1}$ and $b_{2}$") == [.math(tex: "a_{1}"), .text(" and "), .math(tex: "b_{2}")])
        #expect(Inline.parseInline("*a $b*c$ d") == [.text("*a "), .math(tex: "b*c"), .text(" d")])
    }

    @Test func emphasisPairsAcrossAFormula() {
        #expect(Inline.parseInline(#"**Figure 1: $8\times 8$ patches.**"#) == [
            .strong([.text("Figure 1: "), .math(tex: #"8\times 8"#), .text(" patches.")], src: #"**Figure 1: $8\times 8$ patches.**"#),
        ])
        #expect(Inline.parseInline("_$x$_") == [.em([.math(tex: "x")], src: "_$x$_")])
        #expect(Inline.parseInline(#"**loss \(L\)**"#) == [.strong([.text("loss "), .math(tex: "L")], src: #"**loss \(L\)**"#)])
        #expect(Inline.parseInline(#"A<sup>$\dagger$</sup>"#) == [.text("A"), .sup([.math(tex: #"\dagger"#)], src: #"<sup>$\dagger$</sup>"#)])
    }

    @Test func theOtherInlineShapes() {
        #expect(Inline.parseInline("usage_log and café_value and 測試_變數") == [.text("usage_log and café_value and 測試_變數")])
        #expect(Inline.parseInline("***text***") == [.em([.strong([.text("text")], src: "**text**")], src: "***text***")])
        #expect(Inline.parseInline(#"\*literal\*"#) == [.text("*literal*")])
        #expect(Inline.parseInline(#"C:\path and 5\n"#) == [.text(#"C:\path and 5\n"#)])
        #expect(Inline.parseInline(#"*path\\*"#) == [.em([.text(#"path\"#)], src: #"*path\\*"#)])
        #expect(Inline.parseInline("UniVLA<br>(Ours)") == [.text("UniVLA"), .br(src: "<br>"), .text("(Ours)")])
        #expect(Inline.parseInline("H<sub>2</sub>O") == [.text("H"), .sub([.text("2")], src: "<sub>2</sub>"), .text("O")])
    }

    @Test func aSectionLinkIsReadInTheNotesAlone() {
        let text = "[3.2 The $x$ case](#32-the-x-case)"
        #expect(Inline.parseInline(text, InlineOptions(cites: true)) == [
            .cite([.text("3.2 The "), .math(tex: "x"), .text(" case")], label: "3.2 The x case", anchor: "32-the-x-case", src: text),
        ])
        #expect(Inline.parseInline("[link](#a)") == [.text("[link](#a)")])
    }
}

@Suite struct EditorCanonicalTests {
    private func reading(_ markdown: String) -> [BlockKind] {
        Markdown.parseBlocks(markdown).map(\.kind)
    }

    @Test func anEditedBlockReadsBackAsItWasDrawn() {
        let markdown = [
            Canonical.serialize(.heading(level: 1, [.text("Title", [])])),
            Canonical.serialize(.paragraph([
                .text("Costs $5 and ", []), .text("bold", .bold), .text(" a*b_c usage_log ", []), .math("G_t", []), .hardBreak, .text("x", [.italic, .bold]),
            ])),
            Canonical.serialize(.paragraph([.text("# not a heading", [])])),
            Canonical.serialize(.paragraph([.text("1. not a list", [])])),
            Canonical.serialize(.list(ordered: false, start: 1, items: [[.text("one", [])], [.text("two", [])]])),
        ].joined(separator: "\n\n")
        #expect(reading(markdown) == [
            .heading(text: "Title", level: 1),
            .paragraph(text: #"Costs $5 and **bold** a\*b_c usage_log $G_t$<br>***x***"#),
            .paragraph(text: ##"\# not a heading"##),
            .paragraph(text: #"1\. not a list"#),
            .list(ordered: false, items: ["one", "two"], start: nil),
        ])
    }

    @Test func whatIsTypedStaysAsTyped() {
        // A formula right before a digit, and a literal dollar right before a formula.
        let digit = Canonical.serializeInline([.math("x", []), .text("2 apples", [])])
        #expect(Canonical.runs(digit).count == 2)
        #expect(Canonical.serialize(.paragraph([.text("price $", []), .math("x", [])])) == #"price \$$x$"#)
        // A sentence ending in a dot leader stays a sentence; a fence inside code does not close it.
        let leader = Canonical.serialize(.paragraph([.text("Wait.... 5", [])]))
        #expect(reading(leader) == [.paragraph(text: leader)])
        #expect(reading(Canonical.serialize(.codeBlock(language: nil, text: "a\n```\nb"))).count == 1)
        for text in [#"$a\$"#, "cost $a`b$ x", "Wait.....5"] {
            let line = Canonical.serialize(.paragraph([.text(text, [])]))
            #expect(Inline.inlinePlain(Markdown.parseBlocks(line).first.map { block in
                if case .paragraph(let value) = block.kind { return value }
                return ""
            } ?? "") == text)
        }
    }

    @Test func spaceStaysOutsideTheMarkersAndRulesAreEscaped() {
        #expect(Canonical.serializeInline([.text(" bold ", .bold)]) == " **bold** ")
        #expect(Canonical.serialize(.paragraph([.text("> not a quote", [])])) == #"\> not a quote"#)
        #expect(Canonical.serialize(.paragraph([.text("---", [])])) == #"\---"#)
        #expect(Canonical.serialize(.list(ordered: false, start: 1, items: [[.text("first", [])], [.text("---", [])]])) == "- first\n- \\---")
        #expect(Canonical.quoteLines("a\n\nb") == "> a\n>\n> b")
        #expect(Canonical.captionLine("# Figure 2\n\nmore") == "Figure 2 more")
        #expect(Canonical.captionLine("- 1. a") == #"1\. a"#)
    }

    @Test func aTableKeepsItsRuleRowAndEscapesAPipe() {
        let src = "| a | b |\n|:--|--:|\n| 1 | 2 |"
        let markdown = Canonical.serialize(.table(rows: [[[.text("a", [])], [.text("b", [])]], [[.text("x|y", [])], [.text("2", [])]]], src: src))
        #expect(markdown == "| a | b |\n|:--|--:|\n| x\\|y | 2 |")
        #expect(reading(markdown) == [.table(header: ["a", "b"], rows: [["x|y", "2"]])])
    }

    @Test(arguments: [
        "First line of prose\ncontinues here.",
        #"## 2.1 The $\pi_\theta$ gradient"#,
        "Some _italic_ and __strong__ and `code` text.",
        #"As shown in \[87] and \*not emphasis\*."#,
        "5. five\n6. six",
        "| A | B |\n|:--|--:|\n| 1<br>2 | **3** |",
        "$$\n\\nabla J(\\theta) = 1 \\tag{2.3}\n$$",
        "```py\nprint(1)\n  indented\n```",
        "It cost $5 and $6 in total.",
        "**THYAGATURU<sup>1</sup>, (Senior Member, IEEE)** <sup>1</sup>Intel, H<sub>2</sub>O",
        #"A<sup>$n$</sup>, *the $k$ value* and **loss \(L\)**"#,
        "> ## Said\n> first line\n>second\n>\n> - a\n> - b",
    ])
    func theCanonicalFormReadsAsTheSameBlock(markdown: String) {
        // An unchanged block is written as its bytes; its canonical form, which a change
        // writes, must read as the very block the reader saw.
        for block in Markdown.parseBlocks(markdown) {
            #expect(Canonical.writeBack(Canonical.node(block), original: block) == block.src)
            let canonical = Canonical.canonical(block)
            let again = Markdown.parseBlocks(canonical)
            #expect(again.count == 1)
            #expect(again.first.map { Inline.blockPlain($0) } == Inline.blockPlain(block))
            #expect(again.first?.kindName == block.kindName)
        }
    }

    @Test func turnIntoIsAPureFunctionOfTheSource() {
        #expect(Canonical.convertBlock("Some **bold** and $x$", to: .heading) == "## Some **bold** and $x$")
        #expect(Canonical.convertBlock("# Title", to: .subheading) == "### Title")
        #expect(Canonical.convertBlock("## 1. Intro", to: .paragraph) == #"1\. Intro"#)
        #expect(Canonical.convertBlock("# Title", to: .heading) == nil)
        #expect(Canonical.convertBlock("Plain.", to: .paragraph) == nil)
        #expect(Canonical.convertBlock("| a |\n| --- |\n| 1 |", to: .paragraph) == nil)
        #expect(Canonical.convertBlock("![fig1](sightread://p1/0,0,1,1)", to: .quote) == nil)
        #expect(Canonical.convertBlock("Item text", to: .bulleted) == "- Item text")
        #expect(Canonical.convertBlock("- a\n- b", to: .paragraph) == "a\n\nb")
        #expect(Canonical.convertBlock("- a\n- b", to: .subheading) == "### a\n\n### b")
        #expect(Canonical.convertBlock("- a\n- b", to: .numbered) == "1. a\n2. b")
        #expect(Canonical.convertBlock("5. a\n6. b", to: .bulleted) == "- a\n- b")
        #expect(Canonical.convertBlock("$$\nx\n$$", to: .quote) == "> $$\n> x\n> $$")
        #expect(Canonical.convertBlock("> ## Said\n>\n> text", to: .paragraph) == "## Said\n\ntext")
        #expect(Canonical.convertBlock("> one\n>\n> - a\n> - b", to: .heading) == "## one\n\n## a\n\n## b")
        #expect(Canonical.convertBlock("$E = mc^2$", to: .formula) == "$$\nE = mc^2\n$$")
        #expect(Canonical.convertBlock("a + b", to: .formula) == "$$\na + b\n$$")
        #expect(Canonical.convertBlock("- x\n- y", to: .formula) == "$$\nx\ny\n$$")
        #expect(Canonical.convertBlock("> quoted", to: .code) == "```\n> quoted\n```")
        #expect(Canonical.convertBlock("```\na*b\nc\n```", to: .paragraph) == #"a\*b<br>c"#)
        #expect(Canonical.convertBlock("$$\na\n= b\n$$", to: .paragraph) == "$a = b$")
        #expect(Canonical.convertBlock("$$\nx\n$$", to: .bulleted) == "- $x$")
    }

    @Test func theInlineMathInputRuleFindsTheSpanTheViewerDraws() {
        #expect(Canonical.inlineMathAtEnd("the formula $x$")?.tex == "x")
        #expect(Canonical.inlineMathAtEnd("the formula $x$")?.index == 12)
        #expect(Canonical.inlineMathAtEnd(#"$\text{\sout{$E$}}$"#)?.tex == #"\text{\sout{$E$}}"#)
        #expect(Canonical.inlineMathAtEnd("costs $5 and $") == nil)
        #expect(Canonical.inlineMathAtEnd(#"an escaped \$x$"#) == nil)
        #expect(Canonical.inlineMathAtEnd("display $$x$") == nil)
    }
}

@Suite struct EditorExcerptTests {
    static let document = [
        "<!-- page: 1 -->", "Before any heading, a preface.", "", "## 3.2 Attention", "",
        "An attention function can be described as mapping a query.", "", "We suspect that for large values of $d_k$, the dot products grow.",
    ].joined(separator: "\n")

    @Test func anExcerptGoesUnderItsSectionOnceAndItsMarkerOnTheBlock() {
        let pages = Markdown.parse(Self.document)
        let outline = Outline.entries(pages)
        let passage = Excerpts.passage("We suspect that for large values of $d_k$, the dot products grow.")!
        let section = Outline.sectionOf(outline, at: BlockAt(page: 0, index: 3)).map { ($0.text, $0.slug) }
        let excerpt = Excerpts.markdown(passage: passage, section: section, beginning: "Beginning of the document")
        #expect(excerpt == "> We suspect that for large values of $d_k$, the dot products grow.\n\n[3.2 Attention](#32-attention)")
        let first = Excerpts.append(notes: "My notes.\n", passage: passage, excerpt: excerpt, heading: "## Excerpts")
        #expect(first.notes == "My notes.\n\n## Excerpts\n\n\(excerpt)\n")
        #expect(!first.duplicate)
        let again = Excerpts.append(notes: first.notes, passage: passage, excerpt: excerpt, heading: "## Excerpts")
        #expect(again.duplicate && again.notes == first.notes)
        // A second excerpt goes at the end of the section, in either language's heading.
        let other = Excerpts.markdown(passage: "Before any heading, a preface.", section: nil, beginning: "Beginning of the document")
        let second = Excerpts.append(notes: "## 摘錄\n\n\(excerpt)\n\n## Later", passage: "Before any heading, a preface.", excerpt: other, heading: "## Excerpts")
        #expect(second.notes == "## 摘錄\n\n\(excerpt)\n\n\(other)\n\n## Later")
        // Matched against the document: the passage found within its section, the marker on its block.
        let matches = Excerpts.match(notes: first.notes, pages: pages, outline: outline)
        #expect(matches.count == 1)
        #expect(matches[0].found?.end == BlockAt(page: 0, index: 3))
        #expect(Excerpts.markers(matches)[BlockAt(page: 0, index: 3)]?.count == 1)
    }

    @Test func aFigureIsQuotedAsItsCaptionAndANakedOneIsNothing() {
        #expect(Excerpts.passage("![fig1](sightread://p1/0,0,1,1)\nFigure 1: curves\n\n> inner") == "Figure 1: curves\n\ninner")
        #expect(Excerpts.passage("![fig1](sightread://p1/0,0,1,1)") == nil)
    }
}

@Suite struct EditorUndoTests {
    @Test func aMoveIsKeptAsTheRunItMoved() {
        let before = Array("A\n\nB\n\nC\n\nD".utf16)
        let after = Array("A\n\nC\n\nB\n\nD".utf16)
        let spans = UndoSpans.diff(before, after)
        #expect(spans.count == 2)
        #expect(UndoSpans.apply(before, spans) == after)
        #expect(UndoSpans.revert(after, spans) == before)
    }

    @Test func aStepUndoesOnlyWhileItsFileIsWhatTheActionLeft() {
        var history = UndoHistory()
        var files: [UndoFile: String] = [.document: "A\n\nB", .notes: "n"]
        history.record(.document, before: "A\n\nB", after: "B\n\nA")
        files[.document] = "B\n\nA"
        history.record(.notes, before: "n", after: "n\n\n> q")
        files[.notes] = "n\n\n> q"
        // Typing in the notes makes their step stale; the document's stays, in order.
        files[.notes] = "n\n\n> q typed"
        let undone = history.undo { files[$0]! }
        #expect(undone?.file == .document && undone?.text == "A\n\nB")
        files[.document] = undone!.text
        #expect(history.undo { files[$0]! } == nil)
        let redone = history.redo { files[$0]! }
        #expect(redone?.text == "B\n\nA")
    }

    @Test func theStackHoldsFiftyStepsAndANewActionEndsTheRedo() {
        var history = UndoHistory()
        var text = ""
        for step in 0..<60 {
            let next = text + "\(step)"
            history.record(.document, before: text, after: next)
            text = next
        }
        #expect(history.done.count == 50)
        _ = history.undo { _ in text }
        #expect(history.canRedo)
        history.record(.document, before: text, after: text + "x")
        #expect(!history.canRedo)
    }

    @Test func aCharacterOutsideThePlaneSurvivesARoundTrip() {
        var history = UndoHistory()
        history.record(.document, before: "😀 a", after: "😁 a")
        let undone = history.undo { _ in "😁 a" }
        #expect(undone?.text == "😀 a")
    }
}
