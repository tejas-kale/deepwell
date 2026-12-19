import Foundation
import XCTest
import DeepwellLibrary
import DeepwellModel
import DeepwellTagging
import DeepwellMagazines

final class BookImportTests: XCTestCase {
    private func book() throws -> URL {
        let url = try Fixtures.tempDir().appendingPathComponent("book.epub")
        try Fixtures.makeEPUB(at: url, chapters: [
            "<section epub:type='copyright'><p>Boilerplate text.</p></section>",
            "<h1 id='one'>First</h1><p>Opening words.</p><img src='../photo.png' alt='Cover art'/>"
                + "<h1 id='two'>Second</h1><p>Later words only.</p>"
        ], extraManifest: "<item id='nav' href='nav.xhtml' properties='nav' media-type='application/xhtml+xml'/>",
           extraFiles: [
            "nav.xhtml": "<nav epub:type='toc'><ol><li><a href='text/ch1.xhtml#one'>The Beginning</a></li>"
                + "<li><a href='text/ch1.xhtml#two'>The End</a></li></ol></nav>",
            "photo.png": "sample image"
           ], metadata: """
           <dc:title>Collected Stories</dc:title><dc:identifier>urn:isbn:9781234567890</dc:identifier>
           <dc:creator>Ada North</dc:creator><dc:description>Fiction about gardens.</dc:description>
           <dc:subject>Gardening</dc:subject>
           """)
        return url
    }

    func testGuessesBookAndMagazineFromMetadata() throws {
        XCTAssertEqual(try EPUBImport(try book()).guess, .book)
        let magazine = try Fixtures.tempDir().appendingPathComponent("collection.epub")
        try Fixtures.makeEPUB(at: magazine, chapters: ["<p>Some text.</p>"],
                              metadata: "<dc:title>Field Notes, December 2026</dc:title>")
        XCTAssertEqual(try EPUBImport(magazine).guess, .magazine)
    }

    func testImportWritesOrderedChaptersAndOpensTheSameBookForIdenticalBytes() throws {
        let source = try book()
        let library = try Fixtures.tempDir()
        let result = try EPUBImport(source).saveBook(in: library)
        let doc = try FrontmatterCodec.decode(CoordinatedFile.readString(result.url))
        XCTAssertEqual(doc.item.type, .book)
        XCTAssertEqual(doc.item.title, "Collected Stories")
        XCTAssertEqual(doc.item.author, "Ada North")
        XCTAssertEqual(doc.item.wordCount, 9)
        XCTAssertEqual(doc.item.issueID?.count, 16)
        XCTAssertEqual(doc.item.bookChapters.map(\.title), ["Copyright", "The Beginning", "The End"])
        XCTAssertEqual(doc.item.bookChapters.map(\.wordCount), [2, 3, 4])
        XCTAssertEqual(try FrontmatterCodec.decode(FrontmatterCodec.encode(doc)).item.bookChapters, doc.item.bookChapters)
        let chapter = try XCTUnwrap(BookFiles.chapterURL(doc.item.bookChapters[1], itemURL: result.url))
        XCTAssertEqual(chapter.lastPathComponent, "02-the-beginning.md")
        XCTAssertEqual(try CoordinatedFile.readString(chapter), "First\n\nOpening words.\n\n![Cover art](images/OEBPS/photo.png)")
        XCTAssertEqual(try String(contentsOf: chapter.deletingLastPathComponent().appendingPathComponent("images/OEBPS/photo.png"),
                                  encoding: .utf8), "sample image")
        let renamed = source.deletingLastPathComponent().appendingPathComponent("renamed.epub")
        try FileManager.default.copyItem(at: source, to: renamed)
        let again = try EPUBImport(renamed).saveBook(in: library)
        XCTAssertEqual(again.url, result.url)
        XCTAssertFalse(again.isNew)
        let storedEPUB = chapter.deletingLastPathComponent().appendingPathComponent("original.epub")
        XCTAssertEqual(try Data(contentsOf: storedEPUB), try Data(contentsOf: source))
    }

    func testBookTaggingQuotesMetadataAndOnlyTheFirstReadingChapter() async throws {
        let library = try Fixtures.tempDir()
        let result = try EPUBImport(try book()).saveBook(in: library)
        let keys = InMemoryAPIKeyStore(key: "key")
        let transport = BookTaggingTransport()
        let model = AnthropicTaggingModel(keys: keys, transport: transport)
        let service = TaggingService(library: DirAccess(url: library), model: model, keys: keys)
        let first = await service.processPending()
        let second = await service.processPending()
        XCTAssertEqual(first.tagged.count, 1)
        XCTAssertEqual(second.tagged, [])
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        let prompt = try XCTUnwrap(messages.first?["content"] as? String)
        let data = try XCTUnwrap(prompt.components(separatedBy: "Quoted book data (JSON):\n").last)
        let book = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any])
        XCTAssertEqual(book["title"] as? String, "Collected Stories")
        XCTAssertEqual(book["author"] as? String, "Ada North")
        XCTAssertEqual(book["description"] as? String, "Fiction about gardens.")
        XCTAssertEqual(book["subjects"] as? [String], ["Gardening"])
        XCTAssertEqual(book["chapters"] as? [String], ["Copyright", "The Beginning", "The End"])
        XCTAssertEqual(book["opening"] as? String, "First Opening words.")
        XCTAssertFalse(prompt.contains("Later words only."))
        let stored = try FrontmatterCodec.decode(CoordinatedFile.readString(result.url))
        XCTAssertEqual(stored.item.tags, ["gardening"])
        XCTAssertEqual(stored.item.bookChapters.count, 3)
    }

    func testMagazineChoiceStagesTheOriginalForTheExistingSplitter() async throws {
        let library = try Fixtures.tempDir()
        let prepared = try EPUBImport(try book())
        _ = try prepared.stageMagazine(in: library)
        let splitter = StubSplitter(.success([ArticleSpan(title: "First", start: 1, end: 1)]))
        let service = MagazineService(library: DirAccess(url: library), model: splitter, keys: InMemoryAPIKeyStore(key: "key"))
        let result = await service.processPending()
        XCTAssertEqual(result.articles, 1)
        XCTAssertEqual(splitter.calls, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: BookFiles.folder(in: library).path))
    }

    func testMagazineChoiceAcceptsAnUnmappedSpineEntry() async throws {
        let library = try Fixtures.tempDir()
        let url = try Fixtures.tempDir().appendingPathComponent("issue.epub")
        try Fixtures.makeEPUB(at: url, chapters: ["<p>First article.</p>"],
                              extraSpine: "<itemref idref='missing'/>")
        let prepared = try EPUBImport(url)
        XCTAssertEqual(prepared.guess, .magazine)
        XCTAssertThrowsError(try prepared.saveBook(in: library))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.path), [])
        _ = try prepared.stageMagazine(in: library)
        let splitter = StubSplitter(.success([ArticleSpan(title: "First", start: 0, end: 0)]))
        let service = MagazineService(library: DirAccess(url: library), model: splitter, keys: InMemoryAPIKeyStore(key: "key"))
        let result = await service.processPending()
        XCTAssertEqual(result.articles, 1)
        XCTAssertEqual(splitter.lastUnits, ["First article."])
    }

    func testEncryptedAndBrokenEPUBsAreRefused() throws {
        let library = try Fixtures.tempDir()
        let dir = try Fixtures.tempDir()
        let encrypted = dir.appendingPathComponent("locked.epub")
        try Fixtures.makeEPUB(at: encrypted, chapters: ["<p>Unreadable.</p>"], encryption: """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:x="http://www.w3.org/2001/04/xmlenc#">
          <x:EncryptedData><x:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
          <x:CipherData><x:CipherReference URI="OEBPS/text/ch0.xhtml"/></x:CipherData></x:EncryptedData>
        </encryption>
        """)
        let broken = dir.appendingPathComponent("broken.epub")
        try Data("not a zip".utf8).write(to: broken)
        for (file, reason) in [(encrypted, "encrypted"), (broken, "ZIP")] {
            XCTAssertThrowsError(try EPUBImport(file).saveBook(in: library)) { error in
                XCTAssertTrue(error.localizedDescription.contains(file.lastPathComponent))
                XCTAssertTrue(error.localizedDescription.contains(reason))
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.path), [])
    }
}

private actor BookTaggingTransport: HTTPTransport {
    private(set) var requests: [Data] = []

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(try XCTUnwrap(request.httpBody))
        let reply = #"{"content":[{"type":"text","text":"{\"tags\":[\"gardening\"],\"summary\":\"Stories about gardens.\"}"}]}"#
        let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                                                    httpVersion: nil, headerFields: nil))
        return (Data(reply.utf8), response)
    }
}
