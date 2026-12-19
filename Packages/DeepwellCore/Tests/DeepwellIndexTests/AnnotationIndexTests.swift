import XCTest
@testable import DeepwellIndex
@testable import DeepwellLibrary
@testable import DeepwellModel

final class AnnotationIndexTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-ann-idx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    @discardableResult
    private func writeItem(id: String, type: ItemType = .article, title: String, body: String) throws -> URL {
        let item = Item(id: id, type: type, title: title)
        return try ItemFileWriter.write(ItemDocument(item: item, body: body), into: tempDir)
    }

    func testArticleAnnotationsAreScopedToCurrentArticle() throws {
        try writeItem(id: "art-1", title: "First Article", body: "Alpha paragraph.")
        try writeItem(id: "art-2", title: "Second Article", body: "Beta paragraph.")

        let store = AnnotationStore(library: tempDir)
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        try store.addHighlight(itemID: "art-1", anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 5, quote: "Alpha"), note: "First note", id: "a1", now: t1)
        try store.addHighlight(itemID: "art-2", anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 4, quote: "Beta"), note: "Second note", id: "a2", now: t1)
        try store.addArticleNote(itemID: "art-1", note: "Will be deleted", id: "a3", now: t1)
        try store.delete(itemID: "art-1", annotationID: "a3", now: t1.addingTimeInterval(10))

        let index = try LibraryIndex()
        let sync = LibrarySync(root: tempDir, index: index)
        try sync.sync()

        let art1Annotations = try index.annotations(forItemID: "art-1")
        XCTAssertEqual(art1Annotations.map(\.id), ["a1"])

        let art2Annotations = try index.annotations(forItemID: "art-2")
        XCTAssertEqual(art2Annotations.map(\.id), ["a2"])
    }

    func testSearchAnnotationsFindsHighlightsAndNotesAcrossLibrary() throws {
        try writeItem(id: "art-1", type: .article, title: "Spaceflight Notes", body: "Orbits follow ellipses.")
        try writeItem(id: "mag-1", type: .magazineArticle, title: "Bread Craft", body: "Flour and water.")

        let store = AnnotationStore(library: tempDir)
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_060)
        try store.addHighlight(
            itemID: "art-1",
            anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 6, quote: "Orbits"),
            note: "Check Kepler's third law",
            id: "h1",
            now: t1
        )
        try store.addArticleNote(
            itemID: "mag-1",
            note: "Sourdough hydration ratio works best at seventy percent",
            id: "n1",
            now: t2
        )

        let index = try LibraryIndex()
        try LibrarySync(root: tempDir, index: index).sync()

        let keplerHits = try index.searchAnnotations("Kepler")
        XCTAssertEqual(keplerHits.count, 1)
        XCTAssertEqual(keplerHits[0].annotation.id, "h1")
        XCTAssertEqual(keplerHits[0].itemTitle, "Spaceflight Notes")
        XCTAssertEqual(keplerHits[0].itemType, .article)
        XCTAssertEqual(keplerHits[0].annotation.anchor?.blockIndex, 0)

        let breadHits = try index.searchAnnotations("sourdough")
        XCTAssertEqual(breadHits.count, 1)
        XCTAssertEqual(breadHits[0].annotation.id, "n1")
        XCTAssertEqual(breadHits[0].itemTitle, "Bread Craft")
        XCTAssertEqual(breadHits[0].itemType, .magazineArticle)

        let all = try index.searchAnnotations("")
        XCTAssertEqual(all.map(\.annotation.id), ["n1", "h1"])

        // Item search stays separate from annotations.
        let itemHits = try index.search("Kepler")
        XCTAssertTrue(itemHits.isEmpty)
    }

    func testSyncUpdatesRemovesAndRebuildsAnnotations() throws {
        try writeItem(id: "art-1", title: "Essay", body: "Important sentence here.")
        let store = AnnotationStore(library: tempDir)
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_060)
        let t3 = Date(timeIntervalSince1970: 1_700_000_120)

        try store.addHighlight(itemID: "art-1", anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 9, quote: "Important"), note: "Draft note", id: "h1", now: t1)

        let index = try LibraryIndex()
        let sync = LibrarySync(root: tempDir, index: index)
        try sync.sync()
        XCTAssertEqual(try index.searchAnnotations("Draft").count, 1)

        // Edit note and bump file mtime
        try store.updateNote(itemID: "art-1", annotationID: "h1", note: "Revised insight", now: t2)
        let annURL = AnnotationStore.url(forItemID: "art-1", inLibrary: tempDir)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: annURL.path)

        try sync.sync()
        XCTAssertTrue(try index.searchAnnotations("Draft").isEmpty)
        XCTAssertEqual(try index.searchAnnotations("Revised").count, 1)

        // Rebuild recovers the same annotation
        try sync.rebuild()
        XCTAssertEqual(try index.searchAnnotations("Revised").count, 1)

        // Delete annotation and bump mtime
        try store.delete(itemID: "art-1", annotationID: "h1", now: t3)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: annURL.path)

        try sync.sync()
        XCTAssertTrue(try index.annotations(forItemID: "art-1").isEmpty)
        XCTAssertTrue(try index.listAnnotations().isEmpty)
    }

    func testExistingItemsWithoutAnnotationsSyncCleanly() throws {
        try writeItem(id: "plain-1", title: "Plain Article", body: "No annotations at all.")
        let index = try LibraryIndex()
        try LibrarySync(root: tempDir, index: index).sync()

        XCTAssertEqual(index.count, 1)
        XCTAssertTrue(try index.annotations(forItemID: "plain-1").isEmpty)
        XCTAssertTrue(try index.listAnnotations().isEmpty)
    }

    func testSearchAnnotationsFindsBookHighlightWithBookTitleAndChapter() throws {
        let booksDir = BookFiles.folder(in: tempDir)
        let bookAssets = booksDir.appendingPathComponent("book-42", isDirectory: true)
        try FileManager.default.createDirectory(at: bookAssets, withIntermediateDirectories: true)
        try "First chapter prose.".write(to: bookAssets.appendingPathComponent("01-first.md"), atomically: true, encoding: .utf8)
        try "Celestial mechanics govern every comet.".write(to: bookAssets.appendingPathComponent("02-second.md"), atomically: true, encoding: .utf8)

        var book = Item(id: "book-42", type: .book, title: "Atlas of Comets", author: "Halley", issueID: "book-42")
        book.bookDetails = BookDetails(chapters: [
            BookChapter(title: "First", fileName: "01-first.md", wordCount: 3),
            BookChapter(title: "Second", fileName: "02-second.md", wordCount: 5),
        ])
        let bookFile = booksDir.appendingPathComponent("book-42.md")
        try FrontmatterCodec.encode(ItemDocument(item: book, body: "First chapter prose."))
            .write(to: bookFile, atomically: true, encoding: .utf8)

        let store = AnnotationStore(library: tempDir)
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        try store.addHighlight(
            itemID: "book-42",
            anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 19, quote: "Celestial mechanics", chapter: 1),
            note: "Key orbital principle",
            id: "bh-1",
            now: t1
        )

        let index = try LibraryIndex()
        try LibrarySync(root: tempDir, index: index).sync()

        let hits = try index.searchAnnotations("Celestial")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].annotation.id, "bh-1")
        XCTAssertEqual(hits[0].itemTitle, "Atlas of Comets")
        XCTAssertEqual(hits[0].itemType, .book)
        XCTAssertEqual(hits[0].itemPath, "books/book-42.md")
        XCTAssertEqual(hits[0].annotation.anchor?.chapter, 1)
        XCTAssertEqual(hits[0].annotation.anchor?.blockIndex, 0)
    }
}
