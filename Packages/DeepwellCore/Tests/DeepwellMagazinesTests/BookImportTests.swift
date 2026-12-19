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
        let novel = try book()
        XCTAssertEqual(try EPUBImport(novel).guess, .book)
        XCTAssertEqual(IssueInbox.Kind.guess(for: novel, fallbackTitle: "Issue 12"), .book)
        let magazine = try Fixtures.tempDir().appendingPathComponent("collection.epub")
        try Fixtures.makeEPUB(at: magazine, chapters: ["<p>Some text.</p>"],
                              metadata: "<dc:title>Field Notes, December 2026</dc:title>")
        XCTAssertEqual(try EPUBImport(magazine).guess, .magazine)
        XCTAssertEqual(IssueInbox.Kind.guess(for: magazine, fallbackTitle: "Collection"), .magazine)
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

    func testPhoneRoutesEachChoiceAndWritesTheSameBookAsMac() throws {
        let source = try book()
        let inbox = IssueInbox(directory: try Fixtures.tempDir())
        let phone = try Fixtures.tempDir(), mac = try Fixtures.tempDir()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try inbox.enqueue(source, kind: .book)
        try inbox.enqueue(source, name: "Field Notes", kind: .magazine)

        let result = MobilePublicationIngestor.drain(inbox: inbox, intoLibrary: phone, device: "iPhone", now: now)
        let imported = try XCTUnwrap(result.books.first)
        let expected = try EPUBImport(source).saveBook(in: mac)
        XCTAssertTrue(imported.isNew)
        let phoneDoc = try FrontmatterCodec.decode(CoordinatedFile.readString(imported.url))
        let macDoc = try FrontmatterCodec.decode(CoordinatedFile.readString(expected.url))
        // captured_at reflects the moment of import.
        XCTAssertEqual(phoneDoc.item.bookDetails, macDoc.item.bookDetails)
        var phoneItem = phoneDoc.item, macItem = macDoc.item
        phoneItem.capturedAt = macItem.capturedAt
        phoneItem.bookDetails = nil
        macItem.bookDetails = nil
        XCTAssertEqual(phoneItem, macItem)
        XCTAssertEqual(phoneDoc.body, macDoc.body)
        for chapter in macDoc.item.bookChapters {
            let fromPhone = try XCTUnwrap(BookFiles.chapterURL(chapter, itemURL: imported.url))
            let fromMac = try XCTUnwrap(BookFiles.chapterURL(chapter, itemURL: expected.url))
            XCTAssertEqual(try Data(contentsOf: fromPhone), try Data(contentsOf: fromMac))
        }
        let issue = try XCTUnwrap(result.magazines.first)
        let marker = try XCTUnwrap(PendingIssue.read(issueID: issue.issueID, inLibrary: phone))
        XCTAssertEqual(marker.title, "Field Notes")
        XCTAssertEqual(marker.sharedFrom, "iPhone")
        XCTAssertEqual(marker.sharedAt, now)
        let staged = try XCTUnwrap(IssueStore.url(for: issue.issueID, in: phone))
        XCTAssertEqual(try Data(contentsOf: staged), try Data(contentsOf: source))
        XCTAssertTrue(inbox.pending().isEmpty)

        try inbox.enqueue(source, name: "Renamed", kind: .book)
        let retried = MobilePublicationIngestor.drain(inbox: inbox, intoLibrary: phone, device: "iPhone")
        XCTAssertEqual(retried.books.map(\.url), [imported.url])
        XCTAssertEqual(retried.books.map(\.isNew), [false])
        XCTAssertTrue(inbox.pending().isEmpty)
    }

    func testPhoneLeavesABookQueuedWhenItCannotWriteTheLibrary() throws {
        let inbox = IssueInbox(directory: try Fixtures.tempDir())
        let source = try book()
        try inbox.enqueue(source, kind: .book)

        // Using a file as the library makes the import fail to create the books folder.
        let result = MobilePublicationIngestor.drain(inbox: inbox, intoLibrary: source, device: "iPhone")
        XCTAssertTrue(result.books.isEmpty)
        XCTAssertTrue(result.refusals.isEmpty)
        XCTAssertEqual(result.retryMessages.count, 1)
        XCTAssertTrue(result.retryMessages[0].contains("book.epub"))
        XCTAssertEqual(inbox.pending().count, 1)

        let retried = MobilePublicationIngestor.drain(inbox: inbox, intoLibrary: try Fixtures.tempDir(), device: "iPhone")
        XCTAssertTrue(try XCTUnwrap(retried.books.first).isNew)
        XCTAssertTrue(inbox.pending().isEmpty)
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

    func testPhoneTaggerOnlyTagsTheBookInItsCaptureLedger() async throws {
        let library = try Fixtures.tempDir()
        let inbox = IssueInbox(directory: try Fixtures.tempDir())
        try inbox.enqueue(try book(), kind: .book)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let ledger = CaptureLedger(defaults: defaults)
        let imported = MobilePublicationIngestor.drain(inbox: inbox, intoLibrary: library, device: "iPhone") { url in
            ledger.record("books/\(url.lastPathComponent)")
        }
        let result = try XCTUnwrap(imported.books.first)
        let otherSource = try Fixtures.tempDir().appendingPathComponent("another.epub")
        try Fixtures.makeEPUB(at: otherSource, chapters: ["<p>Some text.</p>"])
        let other = try EPUBImport(otherSource).saveBook(in: library)

        let keys = InMemoryAPIKeyStore(key: "key")
        let transport = BookTaggingTransport()
        let service = TaggingService(library: DirAccess(url: library), model: AnthropicTaggingModel(keys: keys, transport: transport),
                                     keys: keys)
        let first = await PhoneTaggingRun.run(service: service, ledger: ledger)
        let second = await PhoneTaggingRun.run(service: service, ledger: ledger)
        XCTAssertEqual(first.tagged, [result.url.deletingPathExtension().lastPathComponent])
        XCTAssertTrue(second.tagged.isEmpty)
        XCTAssertTrue(ledger.isEmpty)
        XCTAssertEqual(try FrontmatterCodec.decode(CoordinatedFile.readString(result.url)).item.tags, ["gardening"])
        XCTAssertTrue(try FrontmatterCodec.decode(CoordinatedFile.readString(other.url)).item.tags.isEmpty)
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

        let inbox = IssueInbox(directory: dir.appendingPathComponent("MagazineInbox"))
        try inbox.enqueue(encrypted, kind: .book)
        try inbox.enqueue(broken, kind: .book)
        let refused = MobilePublicationIngestor.drain(inbox: inbox, intoLibrary: library, device: "iPhone")
        XCTAssertTrue(refused.books.isEmpty)
        XCTAssertTrue(refused.magazines.isEmpty)
        XCTAssertEqual(refused.refusals.count, 2)
        XCTAssertTrue(refused.refusals.contains { $0.contains("locked.epub") && $0.contains("encrypted") })
        XCTAssertTrue(refused.refusals.contains { $0.contains("broken.epub") && $0.contains("ZIP") })
        XCTAssertTrue(inbox.pending().isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.path), [])
    }

    func testCoverExtractionForEPUB3EPUB2FallbackAndNoCover() throws {
        let library = try Fixtures.tempDir()

        // 1. EPUB 3 cover-image property
        let epub3 = try Fixtures.tempDir().appendingPathComponent("epub3.epub")
        try Fixtures.makeEPUB(
            at: epub3,
            chapters: ["<p>Opening chapter.</p><img src='../inline.png' alt='Inline'/>"],
            extraManifest: "<item id='cov' href='images/front.jpg' media-type='image/jpeg' properties='cover-image'/>",
            extraFiles: [
                "images/front.jpg": "EPUB3COVER",
                "inline.png": "INLINEIMG",
            ],
            metadata: "<dc:title>EPUB Three Book</dc:title><dc:identifier>urn:isbn:9780000000001</dc:identifier>"
        )
        let res3 = try EPUBImport(epub3).saveBook(in: library)
        let doc3 = try FrontmatterCodec.decode(CoordinatedFile.readString(res3.url))
        XCTAssertEqual(doc3.item.bookDetails?.cover, "cover.jpg")
        let cover3 = try XCTUnwrap(BookFiles.coverURL(forItem: doc3.item, at: res3.url))
        XCTAssertEqual(try String(contentsOf: cover3, encoding: .utf8), "EPUB3COVER")

        // 2. EPUB 2 <meta name="cover" content="..."/>
        let epub2 = try Fixtures.tempDir().appendingPathComponent("epub2.epub")
        try Fixtures.makeEPUB(
            at: epub2,
            chapters: ["<p>Opening chapter.</p><img src='../inline.png' alt='Inline'/>"],
            extraManifest: "<item id='cover-img-id' href='art/jacket.png' media-type='image/png'/>",
            extraFiles: [
                "art/jacket.png": "EPUB2COVER",
                "inline.png": "INLINEIMG",
            ],
            metadata: "<dc:title>EPUB Two Book</dc:title><dc:identifier>urn:isbn:9780000000002</dc:identifier><meta name='cover' content='cover-img-id'/>"
        )
        let res2 = try EPUBImport(epub2).saveBook(in: library)
        let doc2 = try FrontmatterCodec.decode(CoordinatedFile.readString(res2.url))
        XCTAssertEqual(doc2.item.bookDetails?.cover, "cover.png")
        let cover2 = try XCTUnwrap(BookFiles.coverURL(forItem: doc2.item, at: res2.url))
        XCTAssertEqual(try String(contentsOf: cover2, encoding: .utf8), "EPUB2COVER")

        // 3. Fallback: first image of the first spine document
        let fallback = try Fixtures.tempDir().appendingPathComponent("fallback.epub")
        try Fixtures.makeEPUB(
            at: fallback,
            chapters: [
                "<p>Intro.</p><img src='../first.png' alt='First'/><img src='../second.png' alt='Second'/>",
                "<p>Chapter two.</p><img src='../later.png' alt='Later'/>",
            ],
            extraFiles: [
                "first.png": "FALLBACKCOVER",
                "second.png": "SECONDIMG",
                "later.png": "LATERIMG",
            ],
            metadata: "<dc:title>Fallback Book</dc:title><dc:identifier>urn:isbn:9780000000003</dc:identifier>"
        )
        let resFallback = try EPUBImport(fallback).saveBook(in: library)
        let docFallback = try FrontmatterCodec.decode(CoordinatedFile.readString(resFallback.url))
        XCTAssertEqual(docFallback.item.bookDetails?.cover, "cover.png")
        let coverFallback = try XCTUnwrap(BookFiles.coverURL(forItem: docFallback.item, at: resFallback.url))
        XCTAssertEqual(try String(contentsOf: coverFallback, encoding: .utf8), "FALLBACKCOVER")

        // 4. Book with no cover (only an image in a later spine document)
        let noCover = try Fixtures.tempDir().appendingPathComponent("nocover.epub")
        try Fixtures.makeEPUB(
            at: noCover,
            chapters: [
                "<p>Plain text opening chapter.</p>",
                "<p>Chapter two.</p><img src='../later.png' alt='Later'/>",
            ],
            extraFiles: ["later.png": "LATERIMG"],
            metadata: "<dc:title>Plain Book</dc:title><dc:identifier>urn:isbn:9780000000004</dc:identifier>"
        )
        let resNone = try EPUBImport(noCover).saveBook(in: library)
        let docNone = try FrontmatterCodec.decode(CoordinatedFile.readString(resNone.url))
        XCTAssertNil(docNone.item.bookDetails?.cover)
        XCTAssertNil(BookFiles.coverURL(forItem: docNone.item, at: resNone.url))
    }

    func testCoverFallbackUsesNonLinearFirstSpineDocumentWithoutChangingChapterOrder() throws {
        let dir = try Fixtures.tempDir()
        let epub = dir.appendingPathComponent("nonlinear-cover.epub")
        let fm = FileManager.default
        let staging = dir.appendingPathComponent("staging", isDirectory: true)
        try fm.createDirectory(at: staging.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try fm.createDirectory(at: staging.appendingPathComponent("OEBPS/text"), withIntermediateDirectories: true)
        try "application/epub+zip".write(to: staging.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)
        try """
        <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """.write(to: staging.appendingPathComponent("META-INF/container.xml"), atomically: true, encoding: .utf8)
        try "<html><body><img src='../cover.png' alt='Cover'/></body></html>"
            .write(to: staging.appendingPathComponent("OEBPS/text/cover.xhtml"), atomically: true, encoding: .utf8)
        try "<html><body><h1>Chapter One</h1><p>Story begins.</p><img src='../figure.png' alt='Figure'/></body></html>"
            .write(to: staging.appendingPathComponent("OEBPS/text/ch1.xhtml"), atomically: true, encoding: .utf8)
        try "NONLINEARCOVER".write(to: staging.appendingPathComponent("OEBPS/cover.png"), atomically: true, encoding: .utf8)
        try "CHAPTERFIGURE".write(to: staging.appendingPathComponent("OEBPS/figure.png"), atomically: true, encoding: .utf8)
        try """
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Non-Linear Cover Book</dc:title>
            <dc:identifier>urn:isbn:9780000000005</dc:identifier>
          </metadata>
          <manifest>
            <item id="covpage" href="text/cover.xhtml" media-type="application/xhtml+xml"/>
            <item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="covpage" linear="no"/>
            <itemref idref="c1"/>
          </spine>
        </package>
        """.write(to: staging.appendingPathComponent("OEBPS/content.opf"), atomically: true, encoding: .utf8)
        try Fixtures.run("/usr/bin/zip", ["-X0q", epub.path, "mimetype"], in: staging)
        try Fixtures.run("/usr/bin/zip", ["-Xrq", epub.path, "META-INF", "OEBPS"], in: staging)

        let library = try Fixtures.tempDir()
        let result = try EPUBImport(epub).saveBook(in: library)
        let doc = try FrontmatterCodec.decode(CoordinatedFile.readString(result.url))
        XCTAssertEqual(doc.item.bookChapters.map(\.title), ["Chapter One"])
        XCTAssertEqual(doc.item.bookDetails?.cover, "cover.png")
        let coverURL = try XCTUnwrap(BookFiles.coverURL(forItem: doc.item, at: result.url))
        XCTAssertEqual(try String(contentsOf: coverURL, encoding: .utf8), "NONLINEARCOVER")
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
