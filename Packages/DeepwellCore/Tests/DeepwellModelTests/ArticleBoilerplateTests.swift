import XCTest
@testable import DeepwellModel

/// Page furniture is dropped by `ArticleBlocks.blocks(for:)`, the seam the reader and narration both use.
final class ArticleBoilerplateTests: XCTestCase {
    func testDropsListenToThisStoryFromTheReaderAndSpeech() {
        let markdown = """
        Listen to this story

        The bank raised rates on Thursday.
        """
        XCTAssertEqual(
            ArticleBlocks.blocks(for: markdown),
            [.paragraph("The bank raised rates on Thursday.")]
        )
    }

    func testDropsListenToThisStoryWhenItIsOnlyALink() {
        let markdown = """
        [Listen to this story](https://example.com/audio)

        The bank raised rates on Thursday.
        """
        XCTAssertEqual(
            ArticleBlocks.blocks(for: markdown),
            [.paragraph("The bank raised rates on Thursday.")]
        )
    }

    func testDropsListenToThisStoryWithPunctuationEmphasisOrOtherBlocks() {
        let markdown = """
        Listen to this story.

        *Listen to this story*

        *Listen to this story*.

        [Listen to this story](https://example.com/audio).

        # Listen to this story

        > Listen to this story

        - Listen to this story

        The bank raised rates on Thursday.
        """
        XCTAssertEqual(
            ArticleBlocks.blocks(for: markdown),
            [.paragraph("The bank raised rates on Thursday.")]
        )
    }

    func testKeepsASentenceThatMentionsListening() {
        let markdown = "Readers can listen to this story again after the rate decision."
        XCTAssertEqual(
            ArticleBlocks.blocks(for: markdown),
            [.paragraph("Readers can listen to this story again after the rate decision.")]
        )
    }
}
