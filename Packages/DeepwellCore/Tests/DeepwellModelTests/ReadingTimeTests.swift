import XCTest
import DeepwellModel

final class ReadingTimeTests: XCTestCase {
    func testArticleUsesTheReadingSpeed() {
        let article = Item(type: .article, title: "What Happens to Data Analytics After AGI?", wordCount: 7_650)
        XCTAssertEqual(ReadingTime.label(article, wordsPerMinute: 150), "51 min read")
        XCTAssertEqual(ReadingTime.label(article, wordsPerMinute: 230), "34 min read")
    }

    func testPartMinutesRoundUp() {
        // 10.004 minutes: the reader used to say 10 where the focus list said 11.
        XCTAssertEqual(ReadingTime.fullMinutes(Item(type: .article, title: "a", wordCount: 2_301), wordsPerMinute: 230), 11)
        XCTAssertEqual(ReadingTime.fullMinutes(Item(type: .article, title: "a", wordCount: 2_300), wordsPerMinute: 230), 10)
    }

    func testReadingProgressDoesNotChangeTheFullTime() {
        let article = Item(type: .article, title: "a", wordCount: 1_500, status: .reading, progress: 0.6)
        XCTAssertEqual(ReadingTime.label(article, wordsPerMinute: 150), "10 min read")
    }

    func testDurationWinsOverWords() {
        XCTAssertEqual(ReadingTime.fullMinutes(Item(type: .youtube, title: "v", wordCount: 9_000, durationMinutes: 42),
                                               wordsPerMinute: 150), 42)
    }

    func testUnknownLengthHasNoLabel() {
        XCTAssertNil(ReadingTime.label(Item(type: .article, title: "a"), wordsPerMinute: 150))
    }

    func testBookTimeLeftUsesTheReadingSpeed() {
        var book = Item(type: .book, title: "b")
        book.bookDetails = BookDetails(chapters: [BookChapter(title: "1", fileName: "1.md", wordCount: 1_000),
                                                  BookChapter(title: "2", fileName: "2.md", wordCount: 1_001)])
        XCTAssertEqual(ReadingTime.label(book, wordsPerMinute: 100), "21 min left")
        book.bookPosition = BookPosition(chapter: 1)
        XCTAssertEqual(ReadingTime.label(book, wordsPerMinute: 100), "11 min left")
        book.status = .done
        XCTAssertEqual(ReadingTime.label(book, wordsPerMinute: 100), "0 min left")
    }
}
