import XCTest
import DeepwellModel
import DeepwellLibrary
@testable import DeepwellMagazines

final class ArticleReimportTests: XCTestCase {
    @MainActor
    func testTimeoutDiscardsLateExtractionAndAllowsRetry() async throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let file = lib.appendingPathComponent("article.md")
        let doc = ItemDocument(item: Item(type: .article, title: "Test"), body: "Original")
        let original = FrontmatterCodec.encode(doc)
        try CoordinatedFile.write(original, to: file)
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        do {
            try await ArticleReimport.importWeb(doc, at: file, timeout: .milliseconds(50)) {
                await Task.detached {
                    for await _ in gate.stream {}
                }.value
                return "Late"
            }
            XCTFail("Expected timeout")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertEqual(try CoordinatedFile.readString(file), original)
        try await ArticleReimport.importWeb(doc, at: file) { "Retry" }
        XCTAssertEqual(try FrontmatterCodec.decode(CoordinatedFile.readString(file)).body
            .trimmingCharacters(in: .whitespacesAndNewlines), "Retry")
    }

    private func makeTOCShiftedIssue(at url: URL) throws {
        // Spine document 0 splits into 3 units at TOC anchors (shifting later chapters by +2),
        // with no unlisted StartOfArticle sections.
        let front = """
        <h1 id="intro">Editorial</h1><p>Welcome to the issue.</p>
        <h1 id="letters">Letters</h1><p>Readers write back about last season.</p>
        <h1 id="notes">Notes</h1><p>Short dispatches from around the league.</p>
        """
        let nav = """
        <nav epub:type="toc">
        <a href="text/ch0.xhtml#intro">Editorial</a>
        <a href="text/ch0.xhtml#letters">Letters</a>
        <a href="text/ch0.xhtml#notes">Notes</a>
        <a href="text/ch1.xhtml">Complexity and Simplicity</a>
        <a href="text/ch2.xhtml">The Arteta Empire</a>
        </nav>
        """
        let complexity = """
        <h1>Complexity and Simplicity</h1>
        <p>Tactical systems often oscillate between rigid structure and fluid improvisation across eras.</p>
        """
        let arteta = """
        <h1>The Arteta Empire</h1>
        <img src="../image/arteta.png" alt="Mikel Arteta" />
        <p>The manager's power at Arsenal extends far beyond the dugout, binding the club to his vision.</p>
        <p>On the final day of the season, Martin Odegaard lifted the league trophy on the turf.</p>
        """
        try Fixtures.makeEPUB(
            at: url,
            chapters: [front, complexity, arteta],
            extraManifest: #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            extraFiles: ["nav.xhtml": nav, "image/arteta.png": "PNGDATA"]
        )
    }

    func testShiftedIndexReimportFindsChapterCopiesImagesAndUpdatesFrontmatter() throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let source = lib.appendingPathComponent("blizzard.epub")
        try makeTOCShiftedIssue(at: source)
        let ref = try IssueStore.stage(source, intoLibrary: lib)

        // Saved before TOC-anchor splitting: unit 3 now holds "Complexity and Simplicity",
        // while "The Arteta Empire" shifted to unit 4.
        var item = Item(type: .magazineArticle, title: "The Arteta Empire", tags: ["football"], issueID: ref.id)
        IssuePosition.write(start: 3, end: 3, to: &item)
        let oldBody = """
        The Arteta Empire
        The manager's power at Arsenal extends far beyond the dugout, binding the club to his vision.
        On the final day of the season, Martin Odegaard lifted the league trophy on the turf.
        """
        let file = lib.appendingPathComponent("arteta.md")
        try CoordinatedFile.write(FrontmatterCodec.encode(ItemDocument(item: item, body: oldBody)), to: file)
        let saved = try FrontmatterCodec.decode(CoordinatedFile.readString(file))

        let chapter = try ArticleReimport.chapter(saved, in: lib)
        XCTAssertTrue(chapter.body.contains("The Arteta Empire"))
        XCTAssertTrue(chapter.body.contains("![Mikel Arteta](issues/\(ref.id)/OEBPS/image/arteta.png)"))
        XCTAssertFalse(chapter.body.contains("Complexity and Simplicity"))

        try ArticleReimport.replace(saved, at: file, with: chapter)
        let updated = try FrontmatterCodec.decode(CoordinatedFile.readString(file))
        XCTAssertEqual(IssuePosition.read(updated.item)?.start, 4)
        XCTAssertEqual(IssuePosition.read(updated.item)?.end, 4)
        XCTAssertEqual(updated.body, chapter.body)
        XCTAssertEqual(updated.item.tags, ["football"])

        let copiedImage = IssueStore.imagesFolder(for: ref.id, in: lib).appendingPathComponent("OEBPS/image/arteta.png")
        XCTAssertEqual(try String(contentsOf: copiedImage, encoding: .utf8), "PNGDATA")
        XCTAssertFalse(updated.item.extraFrontmatter.contains(IssuePosition.sectionMarker))
    }

    func testMatchingReimportUpdatesBodyWithImagesAndKeepsPositionIntact() throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let source = lib.appendingPathComponent("blizzard.epub")
        try makeTOCShiftedIssue(at: source)
        let ref = try IssueStore.stage(source, intoLibrary: lib)

        var item = Item(type: .magazineArticle, title: "The Arteta Empire", tags: ["football"], issueID: ref.id)
        IssuePosition.write(start: 4, end: 4, to: &item)
        let oldBody = """
        The Arteta Empire
        The manager's power at Arsenal extends far beyond the dugout, binding the club to his vision.
        On the final day of the season, Martin Odegaard lifted the league trophy on the turf.
        """
        let file = lib.appendingPathComponent("arteta.md")
        try CoordinatedFile.write(FrontmatterCodec.encode(ItemDocument(item: item, body: oldBody)), to: file)
        let saved = try FrontmatterCodec.decode(CoordinatedFile.readString(file))

        let chapter = try ArticleReimport.chapter(saved, in: lib)
        XCTAssertTrue(chapter.body.contains("![Mikel Arteta](issues/\(ref.id)/OEBPS/image/arteta.png)"))
        try ArticleReimport.replace(saved, at: file, with: chapter)

        let updated = try FrontmatterCodec.decode(CoordinatedFile.readString(file))
        XCTAssertEqual(IssuePosition.read(updated.item)?.start, 4)
        XCTAssertEqual(IssuePosition.read(updated.item)?.end, 4)
        XCTAssertEqual(updated.body, chapter.body)
        let copiedImage = IssueStore.imagesFolder(for: ref.id, in: lib).appendingPathComponent("OEBPS/image/arteta.png")
        XCTAssertEqual(try String(contentsOf: copiedImage, encoding: .utf8), "PNGDATA")
    }

    func testShiftedReimportMatchesByBodyOverlapWhenHeadingDiffers() throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let source = lib.appendingPathComponent("blizzard.epub")
        try makeTOCShiftedIssue(at: source)
        let ref = try IssueStore.stage(source, intoLibrary: lib)

        var item = Item(type: .magazineArticle, title: "Arsenal Profile", issueID: ref.id)
        IssuePosition.write(start: 3, end: 3, to: &item)
        // Heading edited or omitted, but body text strongly overlaps unit 4.
        let oldBody = """
        The manager's power at Arsenal extends far beyond the dugout, binding the club to his vision.
        On the final day of the season, Martin Odegaard lifted the league trophy on the turf.
        """
        let file = lib.appendingPathComponent("arteta.md")
        try CoordinatedFile.write(FrontmatterCodec.encode(ItemDocument(item: item, body: oldBody)), to: file)
        let saved = try FrontmatterCodec.decode(CoordinatedFile.readString(file))

        let chapter = try ArticleReimport.chapter(saved, in: lib)
        XCTAssertTrue(chapter.body.contains("The Arteta Empire"))
        try ArticleReimport.replace(saved, at: file, with: chapter)
        let updated = try FrontmatterCodec.decode(CoordinatedFile.readString(file))
        XCTAssertEqual(IssuePosition.read(updated.item)?.start, 4)
        XCTAssertEqual(IssuePosition.read(updated.item)?.end, 4)
    }

    func testShiftedMultiUnitArticleUpdatesBothBounds() throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let source = lib.appendingPathComponent("multi.epub")
        let front = """
        <h1 id="a">A</h1><p>Front A.</p>
        <h1 id="b">B</h1><p>Front B.</p>
        """
        let nav = """
        <nav epub:type="toc">
        <a href="text/ch0.xhtml#a">A</a>
        <a href="text/ch0.xhtml#b">B</a>
        <a href="text/ch1.xhtml">Other</a>
        <a href="text/ch2.xhtml">Long Feature Part 1</a>
        <a href="text/ch3.xhtml">Long Feature Part 2</a>
        </nav>
        """
        let ch1 = "<h1>Other</h1><p>Unrelated essay about cricket pitches in damp weather.</p>"
        let ch2 = "<h1>Long Feature</h1><p>First half of the investigation into European club finances and broadcast rights.</p>"
        let ch3 = "<p>Second half concluding with how smaller leagues adapt to growing revenue gaps.</p>"
        try Fixtures.makeEPUB(
            at: source,
            chapters: [front, ch1, ch2, ch3],
            extraManifest: #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            extraFiles: ["nav.xhtml": nav]
        )
        let ref = try IssueStore.stage(source, intoLibrary: lib)

        // Saved before TOC splitting: range was 2...3, now shifted to 3...4.
        var item = Item(type: .magazineArticle, title: "Long Feature", issueID: ref.id)
        IssuePosition.write(start: 2, end: 3, to: &item)
        let oldBody = """
        Long Feature
        First half of the investigation into European club finances and broadcast rights.
        Second half concluding with how smaller leagues adapt to growing revenue gaps.
        """
        let file = lib.appendingPathComponent("feature.md")
        try CoordinatedFile.write(FrontmatterCodec.encode(ItemDocument(item: item, body: oldBody)), to: file)
        let saved = try FrontmatterCodec.decode(CoordinatedFile.readString(file))

        let chapter = try ArticleReimport.chapter(saved, in: lib)
        XCTAssertTrue(chapter.body.contains("First half of the investigation"))
        XCTAssertTrue(chapter.body.contains("Second half concluding"))
        try ArticleReimport.replace(saved, at: file, with: chapter)

        let updated = try FrontmatterCodec.decode(CoordinatedFile.readString(file))
        XCTAssertEqual(IssuePosition.read(updated.item)?.start, 3)
        XCTAssertEqual(IssuePosition.read(updated.item)?.end, 4)
    }

    func testMismatchRefusalThrowsAndLeavesFileUntouched() throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let source = lib.appendingPathComponent("blizzard.epub")
        try makeTOCShiftedIssue(at: source)
        let ref = try IssueStore.stage(source, intoLibrary: lib)

        var item = Item(type: .magazineArticle, title: "A Completely Different Article", issueID: ref.id)
        IssuePosition.write(start: 3, end: 3, to: &item)
        let oldBody = """
        A Completely Different Article
        This text does not appear in any chapter of the issue and should never be overwritten.
        """
        let file = lib.appendingPathComponent("unrelated.md")
        let originalMarkdown = FrontmatterCodec.encode(ItemDocument(item: item, body: oldBody))
        try CoordinatedFile.write(originalMarkdown, to: file)
        let saved = try FrontmatterCodec.decode(CoordinatedFile.readString(file))

        XCTAssertThrowsError(try ArticleReimport.chapter(saved, in: lib)) { error in
            XCTAssertEqual(error as? ArticleReimport.Failure, .ambiguousSection)
        }
        // File on disk is untouched and no images were copied.
        XCTAssertEqual(try CoordinatedFile.readString(file), originalMarkdown)
        XCTAssertFalse(FileManager.default.fileExists(atPath: IssueStore.imagesFolder(for: ref.id, in: lib).path))
    }

    func testAmbiguousDuplicateHeadingsRefuseWithoutBodyOverlap() throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let source = lib.appendingPathComponent("dupes.epub")
        try Fixtures.makeEPUB(at: source, chapters: [
            "<h1>Other</h1><p>Alpha beta gamma delta.</p>",
            "<h1>Notes</h1><p>First set of notes about training camps.</p>",
            "<h1>Notes</h1><p>Second set of notes about refereeing decisions.</p>"
        ])
        let ref = try IssueStore.stage(source, intoLibrary: lib)

        var item = Item(type: .magazineArticle, title: "Notes", issueID: ref.id)
        IssuePosition.write(start: 0, end: 0, to: &item)
        let saved = ItemDocument(item: item, body: "Notes\n\nCompletely unrelated summary words.")

        XCTAssertThrowsError(try ArticleReimport.chapter(saved, in: lib)) { error in
            XCTAssertEqual(error as? ArticleReimport.Failure, .ambiguousSection)
        }
    }

    func testShiftedMultiUnitArticleExpandsWhenTOCSplittingIncreasesUnitCount() throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let source = lib.appendingPathComponent("expanded.epub")
        let front = """
        <h1 id="a">Editorial</h1><p>Front editorial notes.</p>
        <h1 id="b">Letters</h1><p>Reader letters from last month.</p>
        """
        let other = "<h1>Other</h1><p>Unrelated cricket report from Melbourne.</p>"
        let featurePart1 = """
        <h1 id="part1">Tactical Shift</h1><p>Opening section on pressing traps and midfield rotations across Europe.</p>
        <h2 id="part2">Second Phase</h2><p>Middle section analysing how full-backs invert to overload central channels.</p>
        """
        let featurePart3 = "<p>Closing section on set-piece coaches and marginal gains in knockout ties.</p>"
        let nav = """
        <nav epub:type="toc">
        <a href="text/ch0.xhtml#a">Editorial</a>
        <a href="text/ch0.xhtml#b">Letters</a>
        <a href="text/ch1.xhtml">Other</a>
        <a href="text/ch2.xhtml#part1">Tactical Shift</a>
        <a href="text/ch2.xhtml#part2">Second Phase</a>
        <a href="text/ch3.xhtml">Closing</a>
        </nav>
        """
        try Fixtures.makeEPUB(
            at: source,
            chapters: [front, other, featurePart1, featurePart3],
            extraManifest: #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            extraFiles: ["nav.xhtml": nav]
        )
        let ref = try IssueStore.stage(source, intoLibrary: lib)

        // Saved before TOC splitting: ch2 and ch3 were units 2...3 (span 2).
        // After TOC splitting: ch0 -> units 0...1, ch1 -> unit 2, ch2 -> units 3...4, ch3 -> unit 5 (span 3: 3...5).
        var item = Item(type: .magazineArticle, title: "Tactical Shift", issueID: ref.id)
        IssuePosition.write(start: 2, end: 3, to: &item)
        let oldBody = """
        Tactical Shift
        Opening section on pressing traps and midfield rotations across Europe.
        Second Phase
        Middle section analysing how full-backs invert to overload central channels.
        Closing section on set-piece coaches and marginal gains in knockout ties.
        """
        let file = lib.appendingPathComponent("tactical-shift.md")
        try CoordinatedFile.write(FrontmatterCodec.encode(ItemDocument(item: item, body: oldBody)), to: file)
        let saved = try FrontmatterCodec.decode(CoordinatedFile.readString(file))

        let chapter = try ArticleReimport.chapter(saved, in: lib)
        XCTAssertTrue(chapter.body.contains("Opening section on pressing traps"))
        XCTAssertTrue(chapter.body.contains("Middle section analysing how full-backs invert"))
        XCTAssertTrue(chapter.body.contains("Closing section on set-piece coaches"))

        try ArticleReimport.replace(saved, at: file, with: chapter)
        let updated = try FrontmatterCodec.decode(CoordinatedFile.readString(file))
        XCTAssertEqual(IssuePosition.read(updated.item)?.start, 3)
        XCTAssertEqual(IssuePosition.read(updated.item)?.end, 5)
    }

    func testMatchingSavedRangeSucceedsWhenDuplicateContentExistsElsewhere() throws {
        let lib = try Fixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: lib) }
        let source = lib.appendingPathComponent("duplicate-content.epub")
        let duplicate = """
        <h1>Identical Column</h1>
        <p>Every word of this syndicated column appears identically in two places in the issue.</p>
        """
        try Fixtures.makeEPUB(at: source, chapters: [
            "<h1>Cover</h1><p>Issue cover.</p>",
            duplicate,
            duplicate
        ])
        let ref = try IssueStore.stage(source, intoLibrary: lib)

        // Item title does not equal the heading, but issue_start...issue_end (1...1) is already an exact match.
        var item = Item(type: .magazineArticle, title: "Custom Saved Title", issueID: ref.id)
        IssuePosition.write(start: 1, end: 1, to: &item)
        let oldBody = """
        Identical Column
        Every word of this syndicated column appears identically in two places in the issue.
        """
        let file = lib.appendingPathComponent("column.md")
        try CoordinatedFile.write(FrontmatterCodec.encode(ItemDocument(item: item, body: oldBody)), to: file)
        let saved = try FrontmatterCodec.decode(CoordinatedFile.readString(file))

        let chapter = try ArticleReimport.chapter(saved, in: lib)
        XCTAssertTrue(chapter.body.contains("Identical Column"))
        try ArticleReimport.replace(saved, at: file, with: chapter)

        let updated = try FrontmatterCodec.decode(CoordinatedFile.readString(file))
        XCTAssertEqual(IssuePosition.read(updated.item)?.start, 1)
        XCTAssertEqual(IssuePosition.read(updated.item)?.end, 1)
    }
}
