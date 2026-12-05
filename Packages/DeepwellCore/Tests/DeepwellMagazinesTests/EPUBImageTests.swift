import XCTest
import DeepwellModel
import DeepwellLibrary
import DeepwellTagging
@testable import DeepwellMagazines

/// Regression: "Garry in Pictures" (The Nightwatchman 55) showed its captions but none of its photos, because the
/// EPUB-to-text step dropped every `<img>`.
final class EPUBImageTests: XCTestCase {
    /// Markup as InDesign exports it: each photo in its own div, the caption in the next one.
    static let chapter = """
    <div class="_idGenObjectLayout-1"><div id="_idContainer028">
    <img class="_idGenObjectAttribute-1" src="../image/Garry family (1971).png" alt="Two men&#xa;in white" />
    </div></div>
    <div id="_idContainer029" class="pagebreak"><p>In Nottingham, with wife Prue, 1971.</p></div>
    """

    static func makeIssue(in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("issue.epub")
        try Fixtures.makeEPUB(at: url, chapters: [chapter], extraFiles: ["image/Garry family (1971).png": "PNGDATA"])
        return url
    }

    func testImageBecomesAMarkdownImageBeforeItsCaption() throws {
        let issue = try IssueExtractor.extract(Self.makeIssue(in: Fixtures.tempDir()), imageFolder: "issues/abc")
        XCTAssertEqual(issue.units[0],
                       "![Two men in white](issues/abc/OEBPS/image/Garry%20family%20%281971%29.png)\n\nIn Nottingham, with wife Prue, 1971.")
        XCTAssertEqual(issue.images, ["OEBPS/image/Garry family (1971).png"])
        // The reader's parser sees an image block, then the caption.
        let blocks = ArticleBlocks.parse(issue.units[0])
        guard case .image(let alt, let u) = blocks.first else { return XCTFail("no image block: \(blocks)") }
        XCTAssertEqual(alt, "Two men in white")
        XCTAssertEqual(u.relativeString, "issues/abc/OEBPS/image/Garry%20family%20%281971%29.png")
    }

    func testImportCopiesPhotosIntoTheLibraryAndDeletionRemovesThem() async throws {
        let lib = try Fixtures.tempDir()
        let ref = try IssueStore.stage(Self.makeIssue(in: Fixtures.tempDir()), intoLibrary: lib)
        let svc = MagazineService(library: DirAccess(url: lib), model: StubSplitter(.success([ArticleSpan(title: "Garry", start: 0, end: 0)])),
                                  keys: InMemoryAPIKeyStore(key: "k"))
        _ = await svc.processPending()

        let md = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: lib, includingPropertiesForKeys: nil).first { $0.pathExtension == "md" })
        let doc = try FrontmatterCodec.decode(String(contentsOf: md, encoding: .utf8))
        guard case .image(_, let link) = ArticleBlocks.parse(doc.body).first else { return XCTFail("no image in \(doc.body)") }
        // The link resolves next to the item file, as the readers and the Kindle packager resolve it.
        let photo = try XCTUnwrap(URL(string: link.relativeString, relativeTo: md.deletingLastPathComponent())?.absoluteURL)
        XCTAssertEqual(try String(contentsOf: photo, encoding: .utf8), "PNGDATA")
        XCTAssertEqual(doc.item.wordCount, 6, "the image line is not words")

        try ItemDeletion.delete(relativePath: md.lastPathComponent, inLibrary: lib, disposal: .remove)
        XCTAssertFalse(FileManager.default.fileExists(atPath: IssueStore.imagesFolder(for: ref.id, in: lib).path))
    }
}
