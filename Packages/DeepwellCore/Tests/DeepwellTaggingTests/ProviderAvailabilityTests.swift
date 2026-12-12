import XCTest
import DeepwellModel
import DeepwellLibrary
@testable import DeepwellTagging

final class ProviderAvailabilityTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-prov-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testNoKeysDisablesAllProviderFeaturesWithoutBlockingCoreUse() {
        let availability = ProviderAvailability(
            anthropic: InMemoryAPIKeyStore(key: nil),
            openRouter: InMemoryAPIKeyStore(key: nil),
            gemini: InMemoryAPIKeyStore(key: nil)
        )
        XCTAssertFalse(availability.canTag)
        XCTAssertFalse(availability.canBuildWeeklyMenu)
        XCTAssertFalse(availability.canSplitMagazines)
        XCTAssertFalse(availability.canGenerateKindleCovers)
        XCTAssertFalse(availability.hasOpenRouter)
        XCTAssertFalse(availability.hasGemini)
    }

    func testPartialKeysEnableOnlyMatchingFeatures() {
        let openRouterOnly = ProviderAvailability(
            anthropic: InMemoryAPIKeyStore(key: nil),
            openRouter: InMemoryAPIKeyStore(key: "sk-or-test"),
            gemini: InMemoryAPIKeyStore(key: nil)
        )
        XCTAssertFalse(openRouterOnly.canTag)
        XCTAssertFalse(openRouterOnly.canBuildWeeklyMenu)
        XCTAssertFalse(openRouterOnly.canSplitMagazines)
        XCTAssertTrue(openRouterOnly.canGenerateKindleCovers)
        XCTAssertTrue(openRouterOnly.hasOpenRouter)
        XCTAssertFalse(openRouterOnly.hasGemini)

        let anthropicOnly = ProviderAvailability(
            anthropic: InMemoryAPIKeyStore(key: "sk-ant-test"),
            openRouter: InMemoryAPIKeyStore(key: nil),
            gemini: InMemoryAPIKeyStore(key: nil)
        )
        XCTAssertTrue(anthropicOnly.canTag)
        XCTAssertTrue(anthropicOnly.canBuildWeeklyMenu)
        XCTAssertTrue(anthropicOnly.canSplitMagazines)
        XCTAssertFalse(anthropicOnly.canGenerateKindleCovers)
    }

    func testTaggingRequestExcludesAnnotationHighlightsAndNotes() async throws {
        let item = Item(id: "item-secret", type: .article, title: "Public Essay")
        try ItemFileWriter.write(ItemDocument(item: item, body: "A public paragraph about compilers."), into: tempDir)

        let store = AnnotationStore(library: tempDir)
        try store.addHighlight(
            itemID: item.id,
            anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 8, quote: "A public"),
            note: "PRIVATE_HIGHLIGHT_NOTE_98765"
        )
        try store.addArticleNote(itemID: item.id, note: "PRIVATE_ARTICLE_NOTE_54321")

        let capturedBody = Box<String>()
        let keys = InMemoryAPIKeyStore(key: "sk-ant-test")
        let model = AnthropicTaggingModel(
            keys: keys,
            transport: StubTransport { req in
                capturedBody.value = req.httpBody.flatMap { String(data: $0, encoding: .utf8) }
                let data = try JSONSerialization.data(withJSONObject: [
                    "content": [["type": "text", "text": "{\"summary\": \"About compilers.\", \"tags\": [\"compilers\"]}"]]
                ])
                return (data, 200)
            }
        )
        let service = TaggingService(library: TempLibrary(url: tempDir), model: model, keys: keys)
        let summary = await service.processPending()

        XCTAssertEqual(summary.tagged.count, 1)
        let sent = try XCTUnwrap(capturedBody.value)
        XCTAssertTrue(sent.contains("Public Essay"))
        XCTAssertFalse(sent.contains("PRIVATE_HIGHLIGHT_NOTE_98765"))
        XCTAssertFalse(sent.contains("PRIVATE_ARTICLE_NOTE_54321"))
    }
}
