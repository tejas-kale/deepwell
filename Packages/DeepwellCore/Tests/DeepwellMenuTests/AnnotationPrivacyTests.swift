import XCTest
import DeepwellModel
import DeepwellLibrary
import DeepwellIndex
import DeepwellTagging
@testable import DeepwellMenu

final class AnnotationPrivacyTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-menu-priv-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testWeeklyMenuPromptExcludesAnnotationHighlightsAndNotes() async throws {
        let store = AnnotationStore(library: tempDir)
        for i in 0..<18 {
            let id = String(format: "c%02d", i)
            let item = Item(id: id, type: .article, title: "Article \(i)", wordCount: 9_000, tags: ["topic-\(i % 3)"])
            try ItemFileWriter.write(ItemDocument(item: item, body: "Body for article \(i)."), into: tempDir)
            try store.addHighlight(
                itemID: id,
                anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 4, quote: "Body"),
                note: "SECRET_PASSAGE_NOTE_\(i)"
            )
            try store.addArticleNote(itemID: id, note: "SECRET_ARTICLE_NOTE_\(i)")
        }

        let index = try LibraryIndex()
        try LibrarySync(root: tempDir, index: index).sync()
        XCTAssertEqual(try index.listAnnotations().count, 36)

        let scripted = ScriptedModel([
            """
            {"bundles":[
              {"topic":"Alpha","items":[{"id":"c00","reason":"r"},{"id":"c01","reason":"r"},{"id":"c02","reason":"r"},{"id":"c03","reason":"r"},{"id":"c04","reason":"r"}]},
              {"topic":"Beta","items":[{"id":"c05","reason":"r"},{"id":"c06","reason":"r"},{"id":"c07","reason":"r"},{"id":"c08","reason":"r"},{"id":"c09","reason":"r"}]},
              {"topic":"Gamma","items":[{"id":"c10","reason":"r"},{"id":"c11","reason":"r"},{"id":"c12","reason":"r"},{"id":"c13","reason":"r"},{"id":"c14","reason":"r"}]}
            ]}
            """
        ])
        let items = try index.list().map(\.item)
        let candidates = MenuCandidate.eligible(from: items)
        let builder = MenuBuilder(model: scripted)
        _ = try await builder.build(candidates: candidates, recentTopics: [])

        let prompt = try XCTUnwrap(scripted.prompts.first)
        XCTAssertTrue(prompt.contains("Article 0"))
        XCTAssertFalse(prompt.contains("SECRET_PASSAGE_NOTE"))
        XCTAssertFalse(prompt.contains("SECRET_ARTICLE_NOTE"))
    }
}
