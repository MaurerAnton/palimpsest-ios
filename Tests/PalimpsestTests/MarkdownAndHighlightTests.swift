// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import PalimpsestCore

/// Ports MdTest.kt and verifies Markdown parsing, previews, formulas, tables, code highlighting, alignment.
final class MarkdownAndHighlightTests: XCTestCase {

    func testBlocks() {
        let body = """
        # Title
        Some *text*
        continues here

        - one
        - [ ] todo
        - [x] done
        2. second
        > quote
        > more
        ---
        ```
        code **not bold**
        ```
        """
        let blocks = Md.parse(body)
        XCTAssertEqual(blocks.count, 9)
        XCTAssertEqual(blocks[0], .heading(level: 1, text: "Title", align: .start))
        XCTAssertEqual(blocks[1], .paragraph(text: "Some *text*\ncontinues here", align: .start, indent: 0))
        XCTAssertEqual(blocks[2], .bullet(indent: 0, text: "one"))
        XCTAssertEqual(blocks[3], .task(indent: 0, checked: false, text: "todo", line: 5))
        XCTAssertEqual(blocks[4], .task(indent: 0, checked: true, text: "done", line: 6))
        XCTAssertEqual(blocks[5], .numbered(indent: 0, number: "2", text: "second"))
        XCTAssertEqual(blocks[6], .quote(text: "quote\nmore"))
        XCTAssertEqual(blocks[7], .rule)
        XCTAssertEqual(blocks[8], .code(text: "code **not bold**", lang: ""))
    }

    func testPreviewsDrawStylesWithoutMarkers() {
        let plain = Md.previewPlain("# Liste\n**Brot** und *K\u{00E4}se*, `code`, [link](https://x.y)")
        XCTAssertEqual(plain, "Liste\nBrot und K\u{00E4}se, code, link")
        XCTAssertEqual(Md.previewPlain("# Liste"), "Liste")
    }

    func testEmptyTaskAndBoldAreNotBullets() {
        XCTAssertEqual(Md.parse("- [ ]"), [.task(indent: 0, checked: false, text: "", line: 0)])
        let boldBlocks = Md.parse("**bold** start")
        XCTAssertEqual(boldBlocks.count, 1)
        if case .paragraph = boldBlocks[0] {} else { XCTFail("Expected paragraph") }
    }

    func testToggleTaskTouchesOnlyThatLine() {
        let body = "- [ ] a\nnot a [ ] task\n- [x] b"
        XCTAssertEqual(Md.toggleTask(body: body, line: 0), "- [x] a\nnot a [ ] task\n- [x] b")
        XCTAssertEqual(Md.toggleTask(body: body, line: 2), "- [ ] a\nnot a [ ] task\n- [ ] b")
        XCTAssertEqual(Md.toggleTask(body: body, line: 1), body)
        XCTAssertEqual(Md.toggleTask(body: body, line: 9), body)
    }

    func testInlineTokens() {
        let input = "a **b** *c* ~~d~~ `e` [f](https://x.y) https://z.org/p."
        let tokens = Md.parseInline(input)
        let reconstructed = tokens.map { tok -> String in
            switch tok {
            case .text(let s): return s
            case .code(let s): return "`\(s)`"
            case .bold(let s): return "**\(s)**"
            case .strike(let s): return "~~\(s)~~"
            case .italic(let s): return "*\(s)*"
            case .link(let l, let u): return "[\(l)](\(u))"
            case .url(let u): return u
            case .formula(let f): return "$\(f)$"
            }
        }.joined()
        XCTAssertTrue(reconstructed.contains("**b**"))
        XCTAssertTrue(reconstructed.contains("*c*"))
        XCTAssertTrue(reconstructed.contains("~~d~~"))
        XCTAssertTrue(reconstructed.contains("`e`"))
        XCTAssertTrue(reconstructed.contains("[f](https://x.y)"))
        XCTAssertTrue(reconstructed.contains("https://z.org/p"))
    }

    func testInlineFormulas() {
        func formulas(_ s: String) -> [String] {
            Md.parseInline(s).compactMap { tok in
                if case .formula(let f) = tok { return f }
                return nil
            }
        }
        XCTAssertEqual(formulas("so $x^2$ and $a_1 + b_2$."), ["x^2", "a_1 + b_2"])
        XCTAssertEqual(formulas("from $5 to $10, US$3, $ x$, $x $, \\$y$"), [])
        XCTAssertEqual(formulas("`$x$`"), [])
        let boldFormulas = Md.parseInline("**$x$**").compactMap { tok -> String? in
            if case .bold(let inner) = tok {
                return Md.parseInline(inner).compactMap { t -> String? in
                    if case .formula(let f) = t { return f }
                    return nil
                }.first
            }
            return nil
        }
        XCTAssertEqual(boldFormulas, ["x"])
    }

    func testDisplayFormulas() {
        let blocks = Md.parse("before\n$$E = mc^2$$\n$$\n\\frac{a}{b}\n\\sum x\n$$\nafter\n$$\nunclosed")
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks[0], .paragraph(text: "before", align: .start, indent: 0))
        XCTAssertEqual(blocks[1], .math(tex: "E = mc^2"))
        XCTAssertEqual(blocks[2], .math(tex: "\\frac{a}{b}\n\\sum x"))
        XCTAssertEqual(blocks[3], .paragraph(text: "after\n$$\nunclosed", align: .start, indent: 0))
    }

    func testPreviewsShowFormulasAsTex() {
        XCTAssertEqual(Md.previewPlain("sum $x^2$\n$$\nE=mc^2\n$$\nnext"), "sum x^2\nE=mc^2\nnext")
        XCTAssertEqual(Md.previewPlain("a\n$$\n\\frac{1}{2}"), "a\n$$\n\\frac{1}{2}")
        XCTAssertEqual(Md.previewFormulas("sum $x^2$\n$$E=mc^2$$\n$y$"), ["E=mc^2", "x^2", "y"])
    }

    func testTables() {
        let blocks = Md.parse("before\n| a | b \\| c | d |\n|:--|:-:|--:|\n| 1 | **2** |\n| x | y | z | extra |\nafter\n\nno | table\n--- | ---- | -")
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks[0], .paragraph(text: "before", align: .start, indent: 0))
        XCTAssertEqual(blocks[1], .table(
            header: ["a", "b | c", "d"],
            align: [.start, .center, .end],
            rows: [["1", "**2**", ""], ["x", "y", "z"]]
        ))
        XCTAssertEqual(blocks[2], .paragraph(text: "after", align: .start, indent: 0))
        XCTAssertEqual(blocks[3], .paragraph(text: "no | table\n--- | ---- | -", align: .start, indent: 0))
        XCTAssertEqual(Md.parse("text\n---"), [.paragraph(text: "text", align: .start, indent: 0), .rule])
    }

    func testCodeIsHighlightedByLanguage() {
        XCTAssertEqual(Md.parse("```Kotlin\nval x = 1\n```"), [.code(text: "val x = 1", lang: "kotlin")])

        func tokens(_ code: String, _ lang: String) -> [(String, CodeTokenKind)] {
            CodeHighlighter.highlight(code: code, lang: lang).filter { $0.kind != .plain }.map { ($0.text, $0.kind) }
        }

        let kotlin = tokens("fun f() = \"a // b\" + 42 // note", "kotlin")
        XCTAssertEqual(kotlin.map { $0.0 }, ["fun", "\"a // b\"", "42", "// note"])
        XCTAssertEqual(kotlin.map { $0.1 }, [.keyword, .string, .number, .comment])

        let py = tokens("def f(): return None # x2", "py").filter { $0.0 != "return" }
        XCTAssertEqual(py.map { $0.0 }, ["def", "None", "# x2"])
        XCTAssertEqual(py.map { $0.1 }, [.keyword, .number, .comment])

        let rust = tokens("fn f<'a>(c = 'x')", "rust")
        XCTAssertEqual(rust.map { $0.0 }, ["fn", "'x'"])
        XCTAssertEqual(rust.map { $0.1 }, [.keyword, .string])

        let sql = tokens("SELECT 'v'", "sql")
        XCTAssertEqual(sql.map { $0.0 }, ["SELECT", "'v'"])
        XCTAssertEqual(sql.map { $0.1 }, [.keyword, .string])

        XCTAssertTrue(tokens("val x = 1", "").isEmpty)
    }

    func testEmbedsAndAlignment() {
        let id = "0123456789abcdef0123456789abcdef"
        let body = [
            ":-: # Centred title",
            Md.embedLine(id: id, align: .start, size: .s),
            "plain",
            "--: right one",
            "--: right two",
            "![](att:\(id))",
            "![left m](att:\(id.dropLast()))"
        ].joined(separator: "\n")
        let blocks = Md.parse(body)
        XCTAssertEqual(blocks.count, 6)
        XCTAssertEqual(blocks[0], .heading(level: 1, text: "Centred title", align: .center))
        XCTAssertEqual(blocks[1], .embed(id: id, align: .start, size: .s))
        XCTAssertEqual(blocks[2], .paragraph(text: "plain", align: .start, indent: 0))
        XCTAssertEqual(blocks[3], .paragraph(text: "right one\nright two", align: .end, indent: 0))
        XCTAssertEqual(blocks[4], .embed(id: id, align: .center, size: .l))
        if case .paragraph = blocks[5] {} else { XCTFail("Bad id should be paragraph") }
        XCTAssertEqual(Md.embedLine(id: id, align: .start, size: .s), "![left s](att:\(id))")
    }

    func testWordsAndIndentedParagraphs() {
        XCTAssertEqual(Md.wordCount("Hello, world! It's"), 4)
        let (blocks, starts) = Md.parseLines("top\n  inner\n  more\n\tdeeper\n    two\nback")
        XCTAssertEqual(starts, [0, 1, 4, 5])
        XCTAssertEqual(blocks, [
            .paragraph(text: "top", align: .start, indent: 0),
            .paragraph(text: "inner\nmore\ndeeper", align: .start, indent: 1),
            .paragraph(text: "two", align: .start, indent: 2),
            .paragraph(text: "back", align: .start, indent: 0)
        ])
    }
}
