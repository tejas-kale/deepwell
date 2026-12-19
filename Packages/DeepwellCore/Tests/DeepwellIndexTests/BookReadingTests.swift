import Foundation
import XCTest
import DeepwellIndex
import DeepwellLibrary
import DeepwellModel

final class BookReadingTests: XCTestCase {
    func testSavingPositionPreservesFrontmatterAndOnlyWritesTheItem() throws {
        let (url, chapters) = try makeBook()
        let chapterBytes = try chapters.map { try CoordinatedFile.read($0) }
        let chapterInodes = try chapters.map(inode)
        let position = BookPosition(chapter: 1, block: 3, fraction: 0.5, wordOffset: 150)

        try ItemFileUpdater.setBookPosition(position, at: url)

        let text = try CoordinatedFile.readString(url)
        let document = try FrontmatterCodec.decode(text)
        XCTAssertTrue(text.contains("book_position: "))
        XCTAssertEqual(document.item.bookPosition, position)
        XCTAssertEqual(document.item.progress, 0.625)
        XCTAssertEqual(document.item.bookChapters.map(\.wordCount), [100, 300])
        XCTAssertTrue(document.item.extraFrontmatter.contains("custom: [one, two]"))
        XCTAssertEqual(document.item.tags, ["books"])
        XCTAssertEqual(document.body, "Opening excerpt.")
        XCTAssertEqual(try chapters.map { try CoordinatedFile.read($0) }, chapterBytes)
        XCTAssertEqual(try chapters.map(inode), chapterInodes)
    }

    func testOpeningAndFinishingBookAndMarkingItUnread() throws {
        let (url, _) = try makeBook()
        let finished = Date(timeIntervalSince1970: 1_800_000_000)
        let opened = try ItemFileUpdater.openBook(at: url).item
        XCTAssertEqual(opened.status, .reading)
        XCTAssertEqual(opened.progress, 0)
        XCTAssertNil(opened.finishedAt)

        let firstEnd = BookPosition(chapter: 0, block: 1, fraction: 1, wordOffset: 100)
        let first = try ItemFileUpdater.setBookPosition(firstEnd, reachedChapterEnd: true, at: url, now: finished).item
        XCTAssertEqual(first.status, .reading)

        let almostDone = BookPosition(chapter: 1, block: 5, fraction: 0.9, wordOffset: 296)
        let almost = try ItemFileUpdater.setBookPosition(almostDone, at: url, now: finished).item
        XCTAssertEqual(almost.status, .reading)
        XCTAssertEqual(almost.progress, 0.99)
        XCTAssertEqual(almostDone.remainingWords(in: almost.bookChapters), 4)
        let back = try ItemFileUpdater.setBookPosition(firstEnd, at: url).item
        XCTAssertEqual(back.bookPosition, firstEnd)
        XCTAssertEqual(back.progress, 0.25)

        let end = BookPosition(chapter: 1, block: 5, fraction: 1, wordOffset: 300)
        let done = try ItemFileUpdater.setBookPosition(end, reachedChapterEnd: true, at: url, now: finished).item
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(done.finishedAt, finished)
        XCTAssertEqual(done.progress, 1)
        XCTAssertEqual(try ItemFileUpdater.openBook(at: url).item, done)

        let unread = try ItemFileUpdater.setStatus(.unread, at: url).item
        XCTAssertEqual(unread.status, .unread)
        XCTAssertNil(unread.finishedAt)
        XCTAssertEqual(unread.progress, 0)
        XCTAssertEqual(unread.bookPosition, BookPosition(chapter: 0))
        XCTAssertEqual(try ItemFileUpdater.openBook(at: url).item.bookPosition, BookPosition(chapter: 0))

        let manual = try ItemFileUpdater.setStatus(.done, at: url, now: finished).item
        XCTAssertEqual(manual.status, .done)
        XCTAssertEqual(manual.finishedAt, finished)
    }

    func testBookProgressWithOneWordLeftRoundTripsBelowOne() throws {
        let (url, _) = try makeBook(secondChapterWords: 40_000)
        try ItemFileUpdater.setBookPosition(BookPosition(chapter: 1, block: 100, wordOffset: 39_999), at: url)
        let reopened = try ItemFileUpdater.openBook(at: url).item
        XCTAssertEqual(reopened.progress, 40_099.0 / 40_100.0)
        XCTAssertEqual(reopened.status, .reading)
    }

    @MainActor
    func testRapidPositionChangesWriteOnlyTheLatestPosition() async throws {
        let (url, _) = try makeBook()
        let item = try ItemFileUpdater.openBook(at: url).item
        let saved = expectation(description: "The last position is saved")
        saved.assertForOverFulfill = true
        let session = BookReadingSession(item: item, url: url, saveDelay: .milliseconds(30)) { saved.fulfill() }
        let start = BookPosition(chapter: 0, block: 1, wordOffset: 50)
        let latest = BookPosition(chapter: 0, block: 2, wordOffset: 75)
        session.track(start)
        session.track(latest)
        XCTAssertNil(try FrontmatterCodec.decode(CoordinatedFile.readString(url)).item.bookPosition)
        await fulfillment(of: [saved], timeout: 2)
        session.flush()
        XCTAssertEqual(try FrontmatterCodec.decode(CoordinatedFile.readString(url)).item.bookPosition, latest)
    }

    private func inode(_ url: URL) throws -> NSNumber {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)
    }

    private func makeBook(secondChapterWords: Int = 300) throws -> (URL, [URL]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let url = BookFiles.folder(in: folder).appendingPathComponent("example.md")
        try FileManager.default.createDirectory(at: BookFiles.assets(forItemAt: url), withIntermediateDirectories: true)
        var item = Item(type: .book, title: "Example", tags: ["books"], extraFrontmatter: ["custom: [one, two]"])
        item.bookDetails = BookDetails(chapters: [
            BookChapter(title: "One", fileName: "01-one.md", wordCount: 100),
            BookChapter(title: "Two", fileName: "02-two.md", wordCount: secondChapterWords),
        ])
        try CoordinatedFile.write(FrontmatterCodec.encode(ItemDocument(item: item, body: "Opening excerpt.")), to: url)
        let chapters = try item.bookChapters.map { try XCTUnwrap(BookFiles.chapterURL($0, itemURL: url)) }
        for (index, chapter) in chapters.enumerated() {
            try CoordinatedFile.write("Chapter \(index + 1).\n", to: chapter)
        }
        return (url, chapters)
    }
}
