import Foundation
import XCTest
import DeepwellModel
@testable import DeepwellUI

final class BookWordOffsetsTests: XCTestCase {
    func testVisibleTextSharesTheChapterWordCountAndImagesDoNotAdvanceIt() {
        let blocks: [ArticleBlock] = [
            .paragraph("one two"),
            .image(alt: "Chapter illustration", url: URL(fileURLWithPath: "/cover.png")),
            .paragraph("three four five six seven eight"),
        ]
        let offsets = BookWordOffsets(blocks: blocks, chapterWords: 80)

        XCTAssertEqual(offsets.words(before: 0, fraction: 0.5), 10)
        XCTAssertEqual(offsets.words(before: 1, fraction: 0), 20)
        XCTAssertEqual(offsets.words(before: 1, fraction: 1), 20)
        XCTAssertEqual(offsets.words(before: 2, fraction: 0.5), 50)
        XCTAssertEqual(offsets.words(before: 2, fraction: 1), 80)
    }
}
