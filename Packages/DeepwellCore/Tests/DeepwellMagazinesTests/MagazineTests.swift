import XCTest
import CoreGraphics
import CoreText
import DeepwellModel
import DeepwellLibrary
import DeepwellTagging
@testable import DeepwellMagazines

// Fixtures are generated at test time (not recorded from a real magazine): a PDF drawn with CoreText, one text page
// per entry, and an EPUB zipped with /usr/bin/zip (so the deflate path is exercised).

enum Fixtures {
    static let pages = [
        "Issue 12  Contents\nThe Quiet Compiler ... page 2\nOcean Farms ... page 4",
        "The Quiet Compiler\nBy Ada North\nCompilers rarely get credit for staying out of the way.",
        "More about the quiet compiler and its optimisation passes.",
        "Ocean Farms\nBy Bo Reef\nKelp is the crop of the decade.",
        "More kelp, more reefs.",
    ]

    static func makePDF(at url: URL, pages: [String] = pages, title: String? = "Tech Quarterly 12") throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        var info: [CFString: Any] = [:]
        if let title { info[kCGPDFContextTitle] = title }
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else { throw CocoaError(.fileWriteUnknown) }
        for text in pages {
            ctx.beginPDFPage(nil)
            var y: CGFloat = 700
            for line in text.components(separatedBy: "\n") {
                let attr = NSAttributedString(string: line, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 18, nil)])
                ctx.textPosition = CGPoint(x: 72, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                y -= 28
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    /// `extraFiles`: more files under OEBPS (path -> content), e.g. a nav document or an NCX; `extraManifest`: their
    /// `<item>` lines.
    static func makeEPUB(at url: URL, chapters: [String], extraManifest: String = "", extraFiles: [String: String] = [:],
                         metadata: String = "<dc:title>Field Notes Monthly</dc:title>", encryption: String? = nil, extraSpine: String = "") throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("OEBPS/text"), withIntermediateDirectories: true)
        try "application/epub+zip".write(to: dir.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)
        try """
        <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """.write(to: dir.appendingPathComponent("META-INF/container.xml"), atomically: true, encoding: .utf8)
        if let encryption {
            try encryption.write(to: dir.appendingPathComponent("META-INF/encryption.xml"), atomically: true, encoding: .utf8)
        }
        var manifest = "", spine = ""
        for (i, c) in chapters.enumerated() {
            manifest += "<item id=\"c\(i)\" href=\"text/ch\(i).xhtml\" media-type=\"application/xhtml+xml\"/>"
            spine += "<itemref idref=\"c\(i)\"/>"
            try "<html><head><title>x</title><style>p{}</style></head><body>\(c)</body></html>"
                .write(to: dir.appendingPathComponent("OEBPS/text/ch\(i).xhtml"), atomically: true, encoding: .utf8)
        }
        for (path, content) in extraFiles {
            try fm.createDirectory(at: dir.appendingPathComponent("OEBPS/\(path)").deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: dir.appendingPathComponent("OEBPS/\(path)"), atomically: true, encoding: .utf8)
        }
        manifest += extraManifest
        try """
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\(metadata)</metadata><manifest>\(manifest)</manifest><spine>\(spine)\(extraSpine)</spine></package>
        """.write(to: dir.appendingPathComponent("OEBPS/content.opf"), atomically: true, encoding: .utf8)
        try? fm.removeItem(at: url)
        try run("/usr/bin/zip", ["-X0q", url.path, "mimetype"], in: dir)
        try run("/usr/bin/zip", ["-Xrq", url.path, "META-INF", "OEBPS"], in: dir)
    }

    static func run(_ tool: String, _ args: [String], in dir: URL) throws {
        #if os(macOS)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.currentDirectoryURL = dir
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 { throw CocoaError(.fileWriteUnknown) }
        #else
        throw XCTSkip("Generating an EPUB fixture requires the macOS zip command.")
        #endif
    }

    static func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("mag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
}

struct DirAccess: LibraryAccessing {
    let url: URL
    func withAccess<T>(_ body: (URL) throws -> T) throws -> T { try body(url) }
}

final class StubSplitter: IssueSplittingModel, @unchecked Sendable {
    var result: Result<[ArticleSpan], Error>
    private(set) var calls = 0
    private(set) var lastUnits: [String] = []
    init(_ r: Result<[ArticleSpan], Error>) { result = r }
    func split(issueTitle: String, units: [String]) async throws -> [ArticleSpan] {
        calls += 1; lastUnits = units
        return try result.get()
    }
}

final class ExtractionTests: XCTestCase {
    func testPDFExtractsPagesAndTitle() throws {
        let dir = try Fixtures.tempDir()
        let url = dir.appendingPathComponent("a.pdf")
        try Fixtures.makePDF(at: url)
        let issue = try IssueExtractor.extract(url)
        XCTAssertEqual(issue.format, .pdf)
        XCTAssertEqual(issue.units.count, 5)
        XCTAssertEqual(issue.title, "Tech Quarterly 12")
        XCTAssertTrue(issue.units[1].contains("Quiet Compiler"))
        XCTAssertTrue(issue.units[3].contains("Kelp"))
    }

    private func makeCrosswordIssue(at url: URL) throws {
        let chapter = """
        <div class="StartOfArticle"><h1><a id="story"></a>Story</h1></div>
        <div><p>First paragraph.</p><p>Last paragraph.</p><p>Publication credit.</p></div>
        <div class="StartOfArticle"><p><a id="answers"></a>Crossword Answers</p></div>
        <div><p>Solutions</p></div>
        <div class="StartOfArticle"><p><a id="bios"></a>Contributors</p></div>
        <div><p>Biography</p></div>
        """
        let nav = """
        <nav epub:type="toc"><a href="text/ch0.xhtml#story">Story</a>
        <a href="text/ch0.xhtml#bios">Contributors</a></nav>
        """
        try Fixtures.makeEPUB(at: url, chapters: [chapter],
                              extraManifest: #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
                              extraFiles: ["nav.xhtml": nav])
    }

    func testLegacyRangeTracksBothChaptersBeforeAndAfterCrossword() throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let url = lib.appendingPathComponent("issue.epub")
        try Fixtures.makeEPUB(at: url, chapters: [
            "<p>Opening</p>", "<p>End</p>",
            """
            <p>Story</p>
            <div class="StartOfArticle"><p><a id="answers"></a>Crossword Answers</p></div>
            """,
            "<p>Contributors</p>", "<p>Biography</p>"
        ])
        let ref = try IssueStore.stage(url, intoLibrary: lib)
        var item = Item(type: .magazineArticle, title: "Article", issueID: ref.id)
        IssuePosition.write(start: 0, end: 1, to: &item)
        let first = ItemDocument(item: item, body: "Opening\n\nOld ending")
        XCTAssertEqual(try ArticleReimport.chapter(first, in: lib).body, "Opening\n\nEnd")

        IssuePosition.write(start: 3, end: 4, to: &item)
        let saved = ItemDocument(item: item, body: "Contributors\n\nOld biography")
        let zip = try ZipArchive(url: url)
        XCTAssertEqual(try EPUBPackage.openingUnit(for: saved, in: zip).path, "OEBPS/text/ch3.xhtml")
        let file = lib.appendingPathComponent("saved.md")
        try CoordinatedFile.write(FrontmatterCodec.encode(saved), to: file)
        let chapter = try ArticleReimport.chapter(saved, in: lib)
        let body = chapter.body
        XCTAssertEqual(body, "Contributors\n\nBiography")
        try ArticleReimport.replace(saved, at: file, with: chapter)
        let updated = try FrontmatterCodec.decode(CoordinatedFile.readString(file))
        XCTAssertEqual(IssuePosition.read(updated.item)?.start, 4)
        XCTAssertEqual(IssuePosition.read(updated.item)?.end, 5)
        XCTAssertTrue(updated.item.extraFrontmatter.contains(IssuePosition.sectionMarker))
        XCTAssertEqual(try EPUBPackage.openingUnit(for: updated, in: zip).path, "OEBPS/text/ch3.xhtml")
        XCTAssertEqual(try ArticleReimport.chapter(updated, in: lib).body, body)
    }

    func testReimportFindsContributorsAfterUnlistedCrossword() throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let url = lib.appendingPathComponent("issue.epub")
        try makeCrosswordIssue(at: url)
        let ref = try IssueStore.stage(url, intoLibrary: lib)
        var item = Item(type: .magazineArticle, title: "Contributors", issueID: ref.id)
        item.extraFrontmatter = ["issue_start: 1", "issue_end: 1"]
        let saved = ItemDocument(item: item, body: "Contributors\n\nOld biography")
        XCTAssertEqual(try EPUBPackage.openingUnit(for: saved, in: ZipArchive(url: url)).fragment, "bios")
        func reimport(_ body: String) throws -> String {
            try ArticleReimport.chapter(ItemDocument(item: item, body: body), in: lib).body
        }
        XCTAssertEqual(try reimport("Contributors\n\nOld biography"), "Contributors\n\nBiography")
        // The saved title has been edited to another valid heading.
        XCTAssertEqual(try reimport("Story\n\nOld text"),
                       "Story\n\nFirst paragraph.\n\nLast paragraph.\n\nPublication credit.")
        XCTAssertThrowsError(try reimport("Unknown"))

        // A newly saved article can have an edited title. Its section number uses the new layout.
        IssuePosition.write(start: 2, end: 2, to: &item, hasUnlistedSections: true)
        XCTAssertEqual(try reimport("Old text"), "Contributors\n\nBiography")
    }

    func testMagazineSeparatesUnlistedCrosswordFromLastArticle() throws {
        let dir = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("issue.epub")
        try makeCrosswordIssue(at: url)
        XCTAssertEqual(try IssueExtractor.extract(url).units, [
            "Story\n\nFirst paragraph.\n\nLast paragraph.\n\nPublication credit.",
            "Crossword Answers\n\nSolutions", "Contributors\n\nBiography"
        ])
    }

    func testEPUBExtractsSpineAndTitle() throws {
        let dir = try Fixtures.tempDir()
        let url = dir.appendingPathComponent("a.epub")
        try Fixtures.makeEPUB(at: url, chapters: ["<h1>Contents</h1><p>One &amp; two</p>", "<h1>Alpha</h1><p>First story.</p>", "<h1>Beta</h1><p>Second story.</p>"])
        let issue = try IssueExtractor.extract(url)
        XCTAssertEqual(issue.format, .epub)
        XCTAssertEqual(issue.title, "Field Notes Monthly")
        XCTAssertEqual(issue.units.count, 3)
        XCTAssertTrue(issue.units[0].contains("One & two"))
        XCTAssertFalse(issue.units[1].contains("<"))
        XCTAssertTrue(issue.units[2].contains("Second story."))
    }

    /// A whole issue exported as one XHTML file (InDesign): the table of contents points at anchors inside it.
    private static let singleDocument = """
    <div><p>Masthead</p><p><a href="ch0.xhtml#a1">Alpha</a></p></div><span id="p1"/>
    <div><h1><a id="a1"></a>Alpha</h1><p>First&#160;story.</p>
    <p>It goes<br/>on.</p></div>
    <h1 id="a2">Beta</h1><p>Second story.</p>
    """

    func testEPUBSingleDocumentIsCutAtNavAnchors() throws {
        let dir = try Fixtures.tempDir()
        let url = dir.appendingPathComponent("a.epub")
        let nav = """
        <html xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="toc"><ol><li><a href="text/ch0.xhtml#a1">Alpha</a></li><li><a href="text/ch0.xhtml#a2">Beta</a></li></ol></nav>
        <nav epub:type="page-list"><ol><li><a href="text/ch0.xhtml#p1">1</a></li></ol></nav>
        </body></html>
        """
        try Fixtures.makeEPUB(at: url, chapters: [Self.singleDocument],
                              extraManifest: "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>",
                              extraFiles: ["nav.xhtml": nav])
        // One unit per article, paragraphs kept apart by a blank line; the page-list anchor (p1) is not a cut.
        XCTAssertEqual(try IssueExtractor.extract(url).units,
                       ["Masthead\n\nAlpha", "Alpha\n\nFirst story.\n\nIt goes\non.", "Beta\n\nSecond story."])
        let doc = "OEBPS/text/ch0.xhtml"
        XCTAssertEqual(try EPUBPackage.parse(ZipArchive(url: url)).units,
                       [EPUBUnit(path: doc), EPUBUnit(path: doc, fragment: "a1"), EPUBUnit(path: doc, fragment: "a2")])
    }

    func testEPUBSingleDocumentIsCutAtNCXAnchorsWithoutNav() throws {
        let dir = try Fixtures.tempDir()
        let url = dir.appendingPathComponent("a.epub")
        let ncx = """
        <?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
        <navPoint id="n1"><navLabel><text>Alpha</text></navLabel><content src="text/ch0.xhtml#a1"/></navPoint>
        <navPoint id="n2"><navLabel><text>Beta</text></navLabel><content src="text/ch0.xhtml#a2"/></navPoint>
        </navMap><pageList><pageTarget id="p"><navLabel><text>1</text></navLabel><content src="text/ch0.xhtml#p1"/></pageTarget></pageList></ncx>
        """
        try Fixtures.makeEPUB(at: url, chapters: [Self.singleDocument],
                              extraManifest: "<item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>",
                              extraFiles: ["toc.ncx": ncx])
        let units = try IssueExtractor.extract(url).units
        XCTAssertEqual(units.count, 3)
        XCTAssertTrue(units[2].hasPrefix("Beta"))
    }

    func testUnsupportedFile() {
        XCTAssertThrowsError(try IssueExtractor.extract(URL(fileURLWithPath: "/tmp/x.txt")))
    }
}

final class SplitParsingTests: XCTestCase {
    func testParsesFencedJSONAndRepairs() throws {
        let reply = """
        Here you go:
        ```json
        [{"title":"B","author":null,"start":3,"end":9},
         {"title":"A","author":"Ada","start":1,"end":4},
         {"title":"Dup","start":1,"end":2},
         {"title":"","start":0,"end":0},
         {"title":"Far","start":99,"end":100}]
        ```
        """
        let spans = try SplitParser.parse(reply, unitCount: 5)
        XCTAssertEqual(spans, [ArticleSpan(title: "A", author: "Ada", start: 1, end: 3),
                               ArticleSpan(title: "B", start: 3, end: 4)])
    }

    func testGarbageThrows() {
        XCTAssertThrowsError(try SplitParser.parse("no json", unitCount: 5))
        XCTAssertThrowsError(try SplitParser.parse("[]", unitCount: 5))
    }

    func testPromptCarriesUnitMarkers() {
        let p = SplitPrompt.user(issueTitle: "T", units: ["a", "b"])
        XCTAssertTrue(p.contains("[unit 0]") && p.contains("[unit 1]"))
    }

    func testAnthropicSplitterRequestAndParse() async throws {
        struct T: HTTPTransport {
            let captured: Box
            func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
                captured.body = r.httpBody
                let reply = #"{"content":[{"type":"text","text":"[{\"title\":\"X\",\"start\":0,\"end\":1}]"}]}"#
                return (Data(reply.utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        final class Box: @unchecked Sendable { var body: Data? }
        let box = Box()
        let m = AnthropicIssueSplitter(keys: InMemoryAPIKeyStore(key: "k"), transport: T(captured: box))
        let spans = try await m.split(issueTitle: "I", units: ["p1", "p2"])
        XCTAssertEqual(spans, [ArticleSpan(title: "X", start: 0, end: 1)])
        let json = try JSONSerialization.jsonObject(with: box.body!) as! [String: Any]
        XCTAssertEqual(json["model"] as? String, "claude-sonnet-5-5")
    }

    func testUnusableCodexSplitFallsBackToAnthropic() async throws {
        struct Route: HTTPTransport {
            func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let reply: String
                if r.url?.host == "127.0.0.1" {
                    reply = #"{"text":"Sorry, I can't find a table of contents."}"#   // a 200 that SplitParser rejects
                } else {
                    reply = #"{"content":[{"type":"text","text":"[{\"title\":\"X\",\"start\":0,\"end\":1}]"}]}"#
                }
                return (Data(reply.utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let client = CodexFirstClient(bridge: CodexBridgeClient(transport: Route()),
                                      fallback: AnthropicClient(keys: InMemoryAPIKeyStore(key: "k"), transport: Route()))
        let spans = try await AnthropicIssueSplitter(client: client).split(issueTitle: "I", units: ["p1", "p2"])
        XCTAssertEqual(spans, [ArticleSpan(title: "X", start: 0, end: 1)], "Anthropic's split, after Codex's unusable reply")
    }
}

final class ImportTests: XCTestCase {
    func testReimportOnlySelectedChapter() throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let source = lib.appendingPathComponent("issue.epub")
        try Fixtures.makeEPUB(at: source, chapters: ["<p>Other</p>", "<p>First.</p><p>Second.</p>", "<p>Next</p>"])
        let ref = try IssueStore.stage(source, intoLibrary: lib)
        var item = Item(type: .magazineArticle, title: "Story", tags: ["football"], issueID: ref.id)
        IssuePosition.write(start: 1, end: 1, to: &item)
        let url = lib.appendingPathComponent("story.md")
        try CoordinatedFile.write(FrontmatterCodec.encode(ItemDocument(item: item, body: "First.\nOld second.")), to: url)
        let saved = try FrontmatterCodec.decode(CoordinatedFile.readString(url))
        let chapter = try ArticleReimport.chapter(saved, in: lib)
        let body = chapter.body
        XCTAssertEqual(body, "First.\n\nSecond.")
        XCTAssertThrowsError(try ArticleReimport.replace(saved, at: url, with: " "))
        try ArticleReimport.replace(saved, at: url, with: chapter)
        XCTAssertThrowsError(try ArticleReimport.replace(saved, at: url, with: "Stale"))
        let updated = try FrontmatterCodec.decode(CoordinatedFile.readString(url))
        XCTAssertEqual(updated.body, body)
        XCTAssertEqual(updated.item.id, item.id)
        XCTAssertEqual(updated.item.tags, item.tags)
        XCTAssertEqual(updated.item.wordCount, 2)
        IssuePosition.write(start: 1, end: 99, to: &item)
        XCTAssertThrowsError(try ArticleReimport.chapter(ItemDocument(item: item, body: "Old"), in: lib))
    }

    func testStageStoresOriginalOnce() throws {
        let lib = try Fixtures.tempDir(), src = try Fixtures.tempDir()
        let pdf = src.appendingPathComponent("My Issue.pdf")
        try Fixtures.makePDF(at: pdf)
        let a = try IssueStore.stage(pdf, intoLibrary: lib)
        let b = try IssueStore.stage(pdf, intoLibrary: lib)
        XCTAssertTrue(a.isNew); XCTAssertFalse(b.isNew)
        XCTAssertEqual(a.id, b.id)
        XCTAssertEqual(a.id.count, 16)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: IssueStore.issuesFolder(in: lib).path).count, 1)
        XCTAssertEqual(IssueStore.url(for: a.id, in: lib)?.lastPathComponent, a.url.lastPathComponent)
        XCTAssertTrue(a.url.lastPathComponent.hasSuffix("-my-issue.pdf"))
    }

    func testInboxHandoff() throws {
        let lib = try Fixtures.tempDir(), src = try Fixtures.tempDir(), inbox = try Fixtures.tempDir()
        let epub = src.appendingPathComponent("m.epub")
        try Fixtures.makeEPUB(at: epub, chapters: ["<p>x</p>"])
        let box = MagazineInbox(directory: inbox)
        try box.enqueue(epub)
        XCTAssertThrowsError(try box.enqueue(src.appendingPathComponent("n.txt")))
        XCTAssertEqual(box.pending().count, 1)
        let staged = box.drain(into: DirAccess(url: lib))
        XCTAssertEqual(staged.count, 1)
        XCTAssertEqual(box.pending().count, 0)
        XCTAssertEqual(IssueStore.all(in: lib).count, 1)
    }

    private func items(in lib: URL) throws -> [ItemDocument] {
        try FileManager.default.contentsOfDirectory(at: lib, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { try FrontmatterCodec.decode(String(contentsOf: $0, encoding: .utf8)) }
    }

    func testSplitPDFIntoLinkedArticles() async throws {
        let lib = try Fixtures.tempDir(), src = try Fixtures.tempDir()
        let pdf = src.appendingPathComponent("issue.pdf")
        try Fixtures.makePDF(at: pdf)
        let ref = try IssueStore.stage(pdf, intoLibrary: lib)
        let model = StubSplitter(.success([ArticleSpan(title: "The Quiet Compiler", author: "Ada North", start: 1, end: 2),
                                           ArticleSpan(title: "Ocean Farms", start: 3, end: 4)]))
        let svc = MagazineService(library: DirAccess(url: lib), model: model, keys: InMemoryAPIKeyStore(key: "k"))
        let s = await svc.processPending()
        XCTAssertEqual(s.articles, 2)
        let docs = try items(in: lib)
        XCTAssertEqual(docs.count, 2)
        XCTAssertTrue(docs.allSatisfy { $0.item.type == .magazineArticle && $0.item.issueID == ref.id && $0.item.tags.isEmpty })
        let ocean = try XCTUnwrap(docs.first { $0.item.title == "Ocean Farms" })
        XCTAssertEqual(IssuePosition.read(ocean.item)?.start, 3)
        XCTAssertEqual(IssuePosition.read(ocean.item)?.end, 4)
        XCTAssertTrue(ocean.body.contains("Kelp"))
        XCTAssertFalse(ocean.body.contains("Quiet Compiler"))
        XCTAssertGreaterThan(ocean.item.wordCount ?? 0, 3)
        // Second pass: nothing pending, no second model call, original still stored once.
        _ = await svc.processPending()
        XCTAssertEqual(model.calls, 1)
        XCTAssertEqual(try items(in: lib).count, 2)
    }

    func testSplitEPUB() async throws {
        let lib = try Fixtures.tempDir(), src = try Fixtures.tempDir()
        let epub = src.appendingPathComponent("issue.epub")
        try Fixtures.makeEPUB(at: epub, chapters: ["<h1>Contents</h1>", "<h1>Alpha</h1><p>First story.</p>", "<h1>Beta</h1><p>Second story.</p>"])
        _ = try IssueStore.stage(epub, intoLibrary: lib)
        let model = StubSplitter(.success([ArticleSpan(title: "Alpha", start: 1, end: 1), ArticleSpan(title: "Beta", start: 2, end: 2)]))
        let svc = MagazineService(library: DirAccess(url: lib), model: model, keys: InMemoryAPIKeyStore(key: "k"))
        _ = await svc.processPending()
        let docs = try items(in: lib)
        XCTAssertEqual(docs.map(\.item.title).sorted(), ["Alpha", "Beta"])
        XCTAssertTrue(try XCTUnwrap(docs.first { $0.item.title == "Beta" }).body.contains("Second story."))
        XCTAssertEqual(model.lastUnits.count, 3)
    }

    func testFailureLeavesIssuePendingThenFallsBack() async throws {
        let lib = try Fixtures.tempDir(), src = try Fixtures.tempDir()
        let pdf = src.appendingPathComponent("issue.pdf")
        try Fixtures.makePDF(at: pdf)
        _ = try IssueStore.stage(pdf, intoLibrary: lib)
        let model = StubSplitter(.failure(TaggingError.network("offline")))
        let clock = Clock()
        let svc = MagazineService(library: DirAccess(url: lib), model: model, keys: InMemoryAPIKeyStore(key: "k"),
                                  baseDelay: 10, maxAttempts: 2, now: { clock.now })
        var s = await svc.processPending()
        XCTAssertEqual(s.failed, 1)
        XCTAssertEqual(try items(in: lib).count, 0)
        s = await svc.processPending()                       // backoff
        XCTAssertEqual(s.skippedBackoff, 1)
        clock.now = clock.now.addingTimeInterval(60)
        s = await svc.processPending()                       // second failure hits maxAttempts -> whole-issue item
        XCTAssertEqual(s.fallbacks, 1)
        let docs = try items(in: lib)
        XCTAssertEqual(docs.count, 1)
        XCTAssertEqual(docs[0].item.title, "Tech Quarterly 12")
        XCTAssertEqual(IssuePosition.read(docs[0].item)?.end, 4)
    }

    func testMissingKeyKeepsIssuePending() async throws {
        let lib = try Fixtures.tempDir(), src = try Fixtures.tempDir()
        let pdf = src.appendingPathComponent("issue.pdf")
        try Fixtures.makePDF(at: pdf)
        _ = try IssueStore.stage(pdf, intoLibrary: lib)
        let model = StubSplitter(.success([]))
        let svc = MagazineService(library: DirAccess(url: lib), model: model, keys: InMemoryAPIKeyStore(key: nil))
        let s = await svc.processPending()
        XCTAssertTrue(s.missingKey)
        XCTAssertEqual(model.calls, 0)
        XCTAssertEqual(try items(in: lib).count, 0)
    }

    func testScannedPDFWithoutTextBecomesSingleItemWithoutModel() async throws {
        let lib = try Fixtures.tempDir(), src = try Fixtures.tempDir()
        let pdf = src.appendingPathComponent("scan.pdf")
        try Fixtures.makePDF(at: pdf, pages: ["", ""], title: nil)
        _ = try IssueStore.stage(pdf, intoLibrary: lib)
        let model = StubSplitter(.success([]))
        let svc = MagazineService(library: DirAccess(url: lib), model: model, keys: InMemoryAPIKeyStore(key: nil))
        _ = await svc.processPending()
        XCTAssertEqual(model.calls, 0)
        let docs = try items(in: lib)
        XCTAssertEqual(docs.count, 1)
        XCTAssertTrue(docs[0].body.contains("No text could be extracted"))
    }

    func testArticlesAreTaggedViaTaggingService() async throws {
        let lib = try Fixtures.tempDir(), src = try Fixtures.tempDir()
        let pdf = src.appendingPathComponent("issue.pdf")
        try Fixtures.makePDF(at: pdf)
        _ = try IssueStore.stage(pdf, intoLibrary: lib)
        let keys = InMemoryAPIKeyStore(key: "k")
        let access = DirAccess(url: lib)
        let mag = MagazineService(library: access, model: StubSplitter(.success([ArticleSpan(title: "Ocean Farms", start: 3, end: 4)])), keys: keys)
        _ = await mag.processPending()
        struct Tags: TaggingModel {
            func suggest(title: String, text: String, vocabulary: [TagUsage], librarySize: Int) async throws -> TagSuggestion {
                TagSuggestion(tags: ["Aquaculture"], summary: "Fish farming.")
            }
        }
        let tagging = TaggingService(library: access, model: Tags(), keys: keys)
        let r = await tagging.processPending()
        XCTAssertEqual(r.tagged.count, 1)
        let doc = try XCTUnwrap(try items(in: lib).first)
        XCTAssertEqual(doc.item.tags, ["aquaculture"])
        XCTAssertNotNil(doc.item.issueID)
        XCTAssertNotNil(IssuePosition.read(doc.item))   // position survives the tag rewrite
    }
}

final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }
