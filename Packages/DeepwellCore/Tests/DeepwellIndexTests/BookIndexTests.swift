import Foundation
import XCTest
import DeepwellIndex
import DeepwellLibrary
import DeepwellModel

final class BookIndexTests: XCTestCase {
    func testChaptersAreSearchableUnderTheBookWhenTheyArrive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bookURL = BookFiles.folder(in: root).appendingPathComponent("example.md")
        try FileManager.default.createDirectory(at: BookFiles.assets(forItemAt: bookURL), withIntermediateDirectories: true)
        let chapter = BookChapter(title: "Chapter One", fileName: "01-chapter-one.md", wordCount: 1)
        var item = Item(id: "example", type: .book, title: "Example")
        item.bookDetails = BookDetails(chapters: [chapter])
        try CoordinatedFile.write(FrontmatterCodec.encode(ItemDocument(item: item, body: "")), to: bookURL)
        let index = try LibraryIndex()
        let sync = LibrarySync(root: root, index: index)
        try sync.sync()
        XCTAssertEqual(try index.list().map(\.relativePath), ["books/example.md"])

        let chapterURL = try XCTUnwrap(BookFiles.chapterURL(chapter, itemURL: bookURL))
        // A chapter can contain a literal frontmatter example. Its path still makes it chapter content.
        let example = ItemDocument(item: Item(type: .article, title: "Example frontmatter"), body: "peppercorn")
        try CoordinatedFile.write(FrontmatterCodec.encode(example), to: chapterURL)
        try sync.sync()
        XCTAssertEqual(try index.list().map(\.relativePath), ["books/example.md"])
        XCTAssertEqual(try index.search("peppercorn", filter: ItemFilter(type: .book)).map(\.item.id), ["example"])
        XCTAssertEqual(try sync.sync().skipped, 1)
    }
}
