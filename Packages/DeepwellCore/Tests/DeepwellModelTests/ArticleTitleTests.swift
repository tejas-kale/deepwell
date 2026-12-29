import XCTest
@testable import DeepwellModel

final class ArticleTitleTests: XCTestCase {
    func testWrappedMagazineParagraphAcrossSections() {
        let item = Item(type: .magazineArticle, title: "Title",
                        extraFrontmatter: ["issue_start: 3", "issue_end: 4"])
        let body = "First.\nWrapped.\n\nSecond."
        XCTAssertEqual(ArticleBlocks.readerBody(body, item: item), body)
    }

    func testOlderMagazineParagraphsAcrossSections() {
        let item = Item(type: .magazineArticle, title: "Title",
                        extraFrontmatter: ["issue_start: 3", "issue_end: 4"])
        let body = ArticleBlocks.readerBody("A\nB\n\nC\nD", item: item)
        XCTAssertEqual(body, "A\n\nB\n\nC\n\nD")
    }

    func testOlderMagazineParagraphs() {
        let item = Item(type: .magazineArticle, title: "Title")
        let body = ArticleBlocks.readerBody("Title\nFirst.\nSecond.", item: item)
        XCTAssertEqual(ArticleBlocks.blocks(for: body, title: item.title), [.paragraph("First."), .paragraph("Second.")])
        let current = "First.\nWrapped.\n\nSecond."
        XCTAssertEqual(ArticleBlocks.readerBody(current, item: item), current)
        XCTAssertEqual(ArticleBlocks.readerBody("A\nB", item: Item(type: .article, title: "A")), "A\nB")
    }

    func testSuppressesExtractedTitleInExistingMagazineBody() {
        XCTAssertEqual(ArticleBlocks.blocks(for: "100% human written\n\nScott Oliver rages against the machine.", title: "100% human written"),
                       [.paragraph("Scott Oliver rages against the machine.")])
    }

    func testMatchesInlineFormattingAndWhitespace() {
        XCTAssertEqual(ArticleBlocks.blocks(for: "# **Human written**\n\nStory.", title: "Human   written"), [.paragraph("Story.")])
    }

    func testPreservesNonmatchingOpeningAndLaterTitleReferences() {
        let md = "Opening paragraph.\n\n# Human written\n\nStory."
        XCTAssertEqual(ArticleBlocks.blocks(for: md, title: "Human written"), ArticleBlocks.blocks(for: md))
        XCTAssertEqual(ArticleBlocks.blocks(for: "Human written is the title.\n\nStory.", title: "Human written").count, 2)
    }
}
