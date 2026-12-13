import XCTest
@testable import DeepwellModel

final class ArticleRenderingTests: XCTestCase {
    func testClippedContentsDistinguishesNestedEntriesFromTopLevelEntries() {
        let blocks = ArticleBlocks.blocks(for: """
        ## Contents

        1.  [First section](#first)
            1.  [First detail](#detail)
        2.  [Second section](#second)
            1.  [Second detail](#second-detail)
        """)

        XCTAssertEqual(blocks, [
            .heading(2, "Contents"),
            .numbered("1.", "[First section](#first)"),
            .numbered("1.", "[First detail](#detail)", indent: 2),
            .numbered("2.", "[Second section](#second)"),
            .numbered("1.", "[Second detail](#second-detail)", indent: 2),
        ])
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

        let targets = ArticleBlocks.sectionTargets(in: blocks)
        XCTAssertEqual(targets, ["intro": 5, "résults": 6, "next": 7, "other": 8])
        XCTAssertEqual(ArticleBlocks.sectionLink(in: blocks[2])?.fragment, "résults")
        XCTAssertEqual(blocks[6].inlineMarkdown, "Results")
        let contents = Array(blocks[1...4])
        XCTAssertTrue(ArticleBlocks.isContentsList(contents, sectionTargets: targets))
        XCTAssertFalse(ArticleBlocks.isContentsList(contents, sectionTargets: [:]))
        XCTAssertFalse(ArticleBlocks.isContentsList(contents + [.numbered("4.", "[External](https://example.test)")],
                                                     sectionTargets: targets))
    }

    func testCitationsResolveNotesInNewAndExistingClips() throws {
        let blocks = ArticleBlocks.blocks(for: """
        Evidence[1](#note-1), [2](#note-2). [Source](https://elsewhere.test/#note-1).

        **2.** An unrelated number.

        ## Notes

        [](#note-1) **1.** First source.

        **2.** Second source.
        """)
        let inline = try XCTUnwrap(blocks[0].inlineMarkdown)
        let links = ArticleBlocks.attributed(inline).runs.compactMap(\.link)
        let targets = ArticleBlocks.sectionTargets(in: blocks)
        XCTAssertEqual(links.map { ArticleBlocks.sectionFragment(in: $0).flatMap { targets[$0] } }, [3, 4, nil])
        XCTAssertEqual(blocks[3].inlineMarkdown, "**1.** First source.")
    }

    func testDuplicateLegacyNoteNumbersHaveNoDestination() {
        let blocks = ArticleBlocks.blocks(for: """
        Evidence[1](#note-1).

        ## Notes

        **1.** A source.

        **1.** Another source.
        """)
        XCTAssertNil(ArticleBlocks.sectionTargets(in: blocks)["note-1"])
    }

    func testSavedExampleKeepsItsLabelAndNestedSupportingPoints() {
        let blocks = ArticleBlocks.blocks(for: """
        - Example A chart shows the shift.
            - Compare the *medians*.
        - Example usage:
            - Pass the chart to the renderer.
        - Example Sentence without a supporting list.
        - Example sentence with lowercase continuation.
        """)
        let marker = ArticleBlocks.badgeMarker
        XCTAssertEqual(blocks, [
            .bullet("\(marker)**Example** A chart shows the shift.", indent: 0),
            .bullet("Compare the *medians*.", indent: 2),
            .bullet("Example usage:", indent: 0),
            .bullet("Pass the chart to the renderer.", indent: 2),
            .bullet("\(marker)**Example** Sentence without a supporting list.", indent: 0),
            .bullet("Example sentence with lowercase continuation.", indent: 0),
        ])
    }

    func testSavedListBadgesRecoverSolutionAndMatchExplicitBadgeMarkers() throws {
        let marker = ArticleBlocks.badgeMarker
        let blocks = ArticleBlocks.blocks(for: """
        2. Solution **Automatically maintaining context with agents:** Orgs found it hard.
        3. Problem **Why?** Details follow.
        - \(marker)**Problem** needs a fix.
        - \(marker)**Étape 2**
        - **Why?** Details follow.
        - **Where Shift 1 ends:** Leading orgs are nearly there.
        - **Monday** We shipped the update.
        """)
        XCTAssertEqual(blocks, [
            .numbered("2.", "\(marker)**Solution** **Automatically maintaining context with agents:** Orgs found it hard."),
            .numbered("3.", "\(marker)**Problem** **Why?** Details follow."),
            .bullet("\(marker)**Problem** needs a fix.", indent: 0),
            .bullet("\(marker)**Étape 2**", indent: 0),
            .bullet("**Why?** Details follow.", indent: 0),
            .bullet("**Where Shift 1 ends:** Leading orgs are nearly there.", indent: 0),
            .bullet("**Monday** We shipped the update.", indent: 0),
        ])

        for (index, expected) in [(0, "Solution"), (1, "Problem"), (2, "Problem"), (3, "Étape 2")] {
            let raw = try XCTUnwrap(blocks[index].inlineMarkdown)
            let attr = ArticleBlocks.attributed(raw)
            let badge = try XCTUnwrap(ArticleBlocks.listBadgeRange(in: raw, attributed: attr))
            XCTAssertEqual(String(attr[badge].characters), expected)
        }
        // Marker must not leak into plain text seen by narration or annotations.
        XCTAssertEqual(ArticleBlocks.plainText(try XCTUnwrap(blocks[2].inlineMarkdown)), "Problem needs a fix.")

        for index in [4, 5, 6] {
            let raw = try XCTUnwrap(blocks[index].inlineMarkdown)
            let attr = ArticleBlocks.attributed(raw)
            XCTAssertNil(ArticleBlocks.listBadgeRange(in: raw, attributed: attr))
        }
    }

    func testCitationRangesMatchParsedFootnotesAndIgnoreSectionLinks() throws {
        let blocks = ArticleBlocks.blocks(for: """
        ## [](#installation) Installation

        Curator agents fill in structured fields.[19](#note-19) Evidence[1](#fn:1). Also see[1](#note-1), [2](#note-2) and [4](#custom-source). See section [2](#installation). In [2024](https://example.test/2024) check array[0].

        [](#custom-source) **4.** Custom note paragraph.
        """)
        let targets = ArticleBlocks.sectionTargets(in: blocks)
        let headingFragments = Set(targets.filter { if case .heading = blocks[$0.value] { true } else { false } }.keys)
        let noteFragments = Set(targets.keys).subtracting(headingFragments)

        let bodyAttr = ArticleBlocks.attributed(try XCTUnwrap(blocks[1].inlineMarkdown))
        let texts = ArticleBlocks.citationRanges(
            in: bodyAttr,
            noteFragments: noteFragments,
            headingFragments: headingFragments
        ).map { String(bodyAttr[$0].characters) }
        XCTAssertEqual(texts, ["19", "[1]", "1", ", ", "2", "4"])

        let noteLine = ArticleBlocks.attributed("[19](#fnref:19) Source note.")
        XCTAssertEqual(ArticleBlocks.citationRanges(in: noteLine), [])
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

    func testIndentedFencedCodeBlocksPreserveRelativeIndentationAndIgnoreListMarkers() {
        let markdown = """
        - Semantic Layer (deterministic, SQL-compilable)

            ```yaml
            semantic_model: crm_leads
            table: prod.gtm.fct_leads
            measures:
              - name: qualified_leads
                agg: count_distinct
            ```

        - Context Layer (informal operational knowledge + skills)

            ```
            - Deprecated table: Ignore raw.salesforce_leads_v1.
            - Historical break: On Aug 12, 2026, threshold rose from 70 to 80.
            ```
        """
        XCTAssertEqual(ArticleBlocks.blocks(for: markdown), [
            .bullet("Semantic Layer (deterministic, SQL-compilable)", indent: 0),
            .code("""
            semantic_model: crm_leads
            table: prod.gtm.fct_leads
            measures:
              - name: qualified_leads
                agg: count_distinct
            """),
            .bullet("Context Layer (informal operational knowledge + skills)", indent: 0),
            .code("""
            - Deprecated table: Ignore raw.salesforce_leads_v1.
            - Historical break: On Aug 12, 2026, threshold rose from 70 to 80.
            """),
        ])
    }

    func testLongerIndentedCodeFenceIsNotClosedByInnerTripleBackticks() {
        let markdown = """
        - Nested markdown example

            ````markdown
            ```yaml
            - item: one
            ```
            ````
        """
        XCTAssertEqual(ArticleBlocks.blocks(for: markdown), [
            .bullet("Nested markdown example", indent: 0),
            .code("""
            ```yaml
            - item: one
            ```
            """),
        ])
    }
}
