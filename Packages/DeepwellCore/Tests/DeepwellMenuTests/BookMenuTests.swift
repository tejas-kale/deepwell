import XCTest
import DeepwellMenu
import DeepwellModel

final class BookMenuTests: XCTestCase {
    func testBooksAreLeftOutOfWeeklyBundleCandidates() {
        let items = [
            Item(id: "book", type: .book, title: "A short book", wordCount: 4_000),
            Item(id: "article", type: .article, title: "An article", wordCount: 4_000)
        ]
        XCTAssertEqual(MenuCandidate.eligible(from: items).map(\.id), ["article"])
    }
}
