import XCTest
@testable import DeepwellModel

final class ArticleRenderingTests: XCTestCase {
    func testClippedContentsDistinguishesNestedEntriesFromTopLevelEntries() {
        let blocks = ArticleBlocks.blocks(for: """
        ## Contents

        1.  [First section](#first)
            1.  [First detail](#detail)
        2.  [Second section](#second)
        """)

        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks[1], .numbered("1.", "[First section](#first)"))
        XCTAssertEqual(blocks[2], .numbered("1.", "[First detail](#detail)", indent: 2))
        XCTAssertEqual(blocks[3], .numbered("2.", "[Second section](#second)"))
    }

    func testClippedContentsTargetsOriginalHeadingIDsAndOlderUnambiguousHeadings() {
        let blocks = ArticleBlocks.blocks(for: """
        ## Contents

        1.  [Overview](#intro)
            1.  [**Detail**](#r%C3%A9sults)
        2.  [Next steps.](#next)
        3.  [Duplicate](#unknown)

        ## [](#intro) Introduction
        ### [](#r%C3%A9sults) Results
        ## Next steps
        ## [](#other) Duplicate
        ## Duplicate
        """)

        XCTAssertEqual(ArticleBlocks.sectionTargets(in: blocks), ["intro": 5, "résults": 6, "next": 7, "other": 8])
        XCTAssertEqual(ArticleBlocks.sectionLink(in: blocks[2])?.fragment, "résults")
        XCTAssertEqual(blocks[6].inlineMarkdown, "Results")
    }

    func testImportedTableKeepsRowsAndInlineFormatting() {
        let markdown = #"""
        Latency changed.

        | statistic | before | after | change |
        | --- | ---: | ---: | ---: |
        | mean | 112 ms | 122 ms | **+9%** |
        | p95 \| tail | 224 ms | 454 ms | **+103%** |

        The tail regressed.
        """#
        let blocks = ArticleBlocks.blocks(for: markdown)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks.first, .paragraph("Latency changed."))
        XCTAssertEqual(blocks.last, .paragraph("The tail regressed."))
        guard case .table(let table) = blocks[1] else { return XCTFail("Expected a table block") }
        XCTAssertEqual(table.columns, [.left, .right, .right, .right])
        XCTAssertEqual(table.rows.map { $0.map { String($0.characters) } }, [
            ["statistic", "before", "after", "change"],
            ["mean", "112 ms", "122 ms", "+9%"],
            ["p95 | tail", "224 ms", "454 ms", "+103%"],
        ])
        XCTAssertEqual(table.rows[1][3].inlinePresentationIntent, .stronglyEmphasized)
    }

    func testSavedHeadingPermalinkAndSidenote() {
        let markdown = """
        ### [§](#one-number)One number

        The p99 says it’s a SEV[1](#fn:1)[1](#fnref:1) SEV, or Severity, is an incident. , the tail doubled.
        """
        let blocks = ArticleBlocks.blocks(for: markdown)
        XCTAssertEqual(blocks.first, .heading(3, "One number"))
        XCTAssertEqual(blocks.dropFirst().compactMap(\.inlineMarkdown).map(ArticleBlocks.plainText), [
            "The p99 says it’s a SEV [1], the tail doubled.",
            "[1] SEV, or Severity, is an incident."
        ])
    }

    func testProseAfterAnImportedImageStaysInTheBody() {
        let url = URL(string: "https://example.test/chart.svg")!
        XCTAssertEqual(ArticleBlocks.blocks(for: """
        ![Chart](\(url))

        This shift affected the whole distribution.
        """), [
            .image(alt: "Chart", url: url),
            .paragraph("This shift affected the whole distribution."),
        ])
    }
}
