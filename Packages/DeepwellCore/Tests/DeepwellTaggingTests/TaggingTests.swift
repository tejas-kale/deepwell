import XCTest
import DeepwellModel
import DeepwellLibrary
@testable import DeepwellTagging

final class StubModel: TaggingModel, @unchecked Sendable {
    var response: Result<[String], Error>
    private(set) var calls: [(title: String, vocabulary: [String], usage: [TagUsage], librarySize: Int)] = []
    init(_ r: Result<[String], Error>) { response = r }
    func suggest(title: String, text: String, vocabulary: [TagUsage], librarySize: Int) async throws -> TagSuggestion {
        calls.append((title, vocabulary.map(\.name), vocabulary, librarySize))
        return TagSuggestion(tags: try response.get(), summary: "About \(title).")
    }
}

struct TempLibrary: LibraryAccessing {
    let url: URL
    func withAccess<T>(_ body: (URL) throws -> T) throws -> T { try body(url) }
}

struct StubTransport: HTTPTransport {
    var handler: @Sendable (URLRequest) throws -> (Data, Int)
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (d, code) = try handler(request)
        return (d, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }
}

final class Box<T>: @unchecked Sendable {
    var value: T?
    init(_ v: T? = nil) { value = v }
}

private func reply(_ text: String) -> Data {
    try! JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": text]]])
}

final class TaggerTests: XCTestCase {
    func testReusesVocabularyCaseAndSeparatorInsensitively() throws {
        let r = try Tagger.resolve(["Distributed Systems", "ml_ops"], vocabulary: ["distributed-systems", "MLOps"])
        XCTAssertEqual(r.tags, ["distributed-systems", "ml-ops"])
        XCTAssertEqual(r.newTags, ["ml-ops"])
    }
    func testAllReusedMeansNoNewTags() throws {
        let r = try Tagger.resolve(["rust", "databases"], vocabulary: ["rust", "databases", "go"])
        XCTAssertEqual(r.newTags, [])
    }
    func testCapsAtFourDedupesAndDropsBlanks() throws {
        let r = try Tagger.resolve(["a", "A", " ", "b", "c", "d", "e"], vocabulary: [])
        XCTAssertEqual(r.tags, ["a", "b", "c", "d"])
        XCTAssertEqual(r.newTags, ["a", "b", "c", "d"])
    }
    func testEmptySuggestionsThrow() {
        XCTAssertThrowsError(try Tagger.resolve(["", "  "], vocabulary: [])) { XCTAssertEqual($0 as? TaggingError, .noTags) }
    }
}

final class AnthropicClientTests: XCTestCase {
    func testRequestShapeAndPromptContainsVocabularyWithCounts() async throws {
        let captured = Box<URLRequest>()
        let model = AnthropicTaggingModel(keys: InMemoryAPIKeyStore(key: "sk-test"),
                                          transport: StubTransport { req in
                                              captured.value = req
                                              return (reply("{\"summary\": \"Ownership in Rust.\", \"tags\": [\"rust\"]}"), 200)
                                          })
        let s = try await model.suggest(title: "T", text: "body",
                                        vocabulary: [TagUsage(name: "go", count: 1), TagUsage(name: "rust", count: 3)], librarySize: 9)
        XCTAssertEqual(s, TagSuggestion(tags: ["rust"], summary: "Ownership in Rust."))
        let req = try XCTUnwrap(captured.value)
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-api-key"), "sk-test")
        XCTAssertEqual(req.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: req.httpBody!) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-haiku-5-5")
        let msg = ((body["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
        XCTAssertTrue(msg.contains("rust (3), go (1)"), msg)     // most used first
        XCTAssertTrue(msg.contains("Library size: 9 items"), msg)
        // Room for thinking + answer, low effort, and a JSON schema so the reply is always parseable.
        XCTAssertEqual(body["max_tokens"] as? Int, 2000)
        let config = try XCTUnwrap(body["output_config"] as? [String: Any])
        XCTAssertEqual(config["effort"] as? String, "low")
        let format = try XCTUnwrap(config["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        XCTAssertEqual((format["schema"] as? [String: Any])?["required"] as? [String], ["summary", "tags"])
    }

    func testReplyCutOffByMaxTokensSaysSo() async {
        let truncated = try! JSONSerialization.data(withJSONObject: [
            "stop_reason": "max_tokens", "content": [["type": "thinking", "thinking": ""]]])
        let m = AnthropicTaggingModel(keys: InMemoryAPIKeyStore(key: "k"), transport: StubTransport { _ in (truncated, 200) })
        await assertThrows(m, .incomplete(stopReason: "max_tokens"))
    }

    func testParsesFencedObjectAndFallsBackToBareArray() throws {
        XCTAssertEqual(try AnthropicTaggingModel.parseSuggestion("```json\n{\"summary\": \" S \", \"tags\": [\"a\", \"b\"]}\n```"),
                       TagSuggestion(tags: ["a", "b"], summary: "S"))
        XCTAssertEqual(try AnthropicTaggingModel.parseSuggestion("```json\n[\"a\", \"b\"]\n```"),
                       TagSuggestion(tags: ["a", "b"], summary: ""))
    }

    func testMissingKeyAPIErrorAndMalformed() async {
        let noKey = AnthropicTaggingModel(keys: InMemoryAPIKeyStore(), transport: StubTransport { _ in XCTFail(); return (Data(), 200) })
        await assertThrows(noKey, .missingAPIKey)
        let err = try! JSONSerialization.data(withJSONObject: ["error": ["message": "overloaded"]])
        let api = AnthropicTaggingModel(keys: InMemoryAPIKeyStore(key: "k"), transport: StubTransport { _ in (err, 529) })
        await assertThrows(api, .api(status: 529, message: "overloaded"))
        let bad = AnthropicTaggingModel(keys: InMemoryAPIKeyStore(key: "k"), transport: StubTransport { _ in (reply("no tags here"), 200) })
        await assertThrows(bad, .malformedResponse)
        let net = AnthropicTaggingModel(keys: InMemoryAPIKeyStore(key: "k"), transport: StubTransport { _ in throw TaggingError.network("offline") })
        await assertThrows(net, .network("offline"))
    }

    private func assertThrows(_ m: AnthropicTaggingModel, _ expected: TaggingError, line: UInt = #line) async {
        do { _ = try await m.suggest(title: "", text: "", vocabulary: [], librarySize: 0); XCTFail("no throw", line: line) }
        catch { XCTAssertEqual(error as? TaggingError, expected, line: line) }
    }
}

final class TaggingServiceTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tagging-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    /// Tagged items get a summary unless `summary` is nil (an item tagged before summaries existed).
    func write(_ title: String, tags: [String] = [], extra: [String] = [], summary: String? = "Done.") throws -> URL {
        var item = Item(type: .article, title: title, tags: tags, extraFrontmatter: extra)
        if !tags.isEmpty { item.summary = summary }
        return try ItemFileWriter.write(ItemDocument(item: item, body: "Body of \(title)"), into: dir)
    }
    func read(_ url: URL) throws -> Item { try FrontmatterCodec.decode(String(contentsOf: url, encoding: .utf8)).item }

    func service(_ model: TaggingModel, key: String? = "k", clock: Box<Date>? = nil) -> TaggingService {
        TaggingService(library: TempLibrary(url: dir), model: model, keys: InMemoryAPIKeyStore(key: key),
                       baseDelay: 60, now: { clock?.value ?? Date() })
    }

    func testTagsUntaggedItemSendsExistingVocabularyAndFlagsNewTags() async throws {
        try write("Old", tags: ["rust", "databases"])
        let url = try write("New")
        let stub = StubModel(.success(["Rust", "wasm"]))
        let summary = await service(stub).processPending()
        XCTAssertEqual(summary.tagged.count, 1)
        XCTAssertEqual(Set(stub.calls[0].vocabulary), ["rust", "databases"])
        let item = try read(url)
        XCTAssertEqual(item.tags, ["rust", "wasm"])
        XCTAssertEqual(NewTagFlag.read(item), ["wasm"])
        XCTAssertEqual(item.summary, "About New.")
        XCTAssertEqual(stub.calls[0].librarySize, 2)
    }

    func testItemsTaggedBeforeSummariesAreRetaggedOnceWithoutOldTagsAsVocabulary() async throws {
        try write("Current", tags: ["databases"])
        let legacy = try write("Legacy", tags: ["ai-agents"], summary: nil)
        let stub = StubModel(.success(["machine-learning", "agent-memory"]))
        let svc = service(stub)
        let s = await svc.processPending()
        XCTAssertEqual(s.tagged.count, 1)
        XCTAssertEqual(stub.calls[0].vocabulary, ["databases"])     // "ai-agents" does not steer the re-tag
        let item = try read(legacy)
        XCTAssertEqual(item.tags, ["machine-learning", "agent-memory"])
        XCTAssertEqual(item.summary, "About Legacy.")
        _ = await svc.processPending()
        XCTAssertEqual(stub.calls.count, 1)                         // once only
    }

    func testVocabularyCountsItemsPerTag() async throws {
        try write("A", tags: ["rust", "databases"]); try write("B", tags: ["Rust"])
        try write("Fresh")
        let stub = StubModel(.success(["rust"]))
        _ = await service(stub).processPending()
        XCTAssertEqual(stub.calls[0].usage.sorted { $0.name < $1.name },
                       [TagUsage(name: "databases", count: 1), TagUsage(name: "rust", count: 2)])
    }

    func testSummaryRoundTripsWithQuotesAndNewlines() throws {
        var item = Item(type: .article, title: "t")
        item.summary = "He said \"no\" to\nURLs like a/b."
        let decoded = try FrontmatterCodec.decode(FrontmatterCodec.encode(ItemDocument(item: item, body: "x"))).item
        XCTAssertEqual(decoded.summary, "He said \"no\" to URLs like a/b.")
        var cleared = decoded; cleared.summary = nil
        XCTAssertNil(cleared.summary)
        XCTAssertTrue(cleared.extraFrontmatter.isEmpty)
    }

    func testFlagSurvivesRoundTripAndAlreadyTaggedItemsAreUntouched() async throws {
        let tagged = try write("Tagged", tags: ["go"])
        let before = try String(contentsOf: tagged)
        let url = try write("Fresh", extra: ["custom: keep-me"])
        _ = await service(StubModel(.success(["go", "zig"]))).processPending()
        XCTAssertEqual(try String(contentsOf: tagged), before)
        let text = try String(contentsOf: url)
        XCTAssertTrue(text.contains("new_tags: [\"zig\"]"))
        XCTAssertTrue(text.contains("custom: keep-me"))
        XCTAssertEqual(NewTagFlag.read(try read(url)), ["zig"])
    }

    func testNoNewTagsWritesNoFlag() async throws {
        try write("Old", tags: ["go"])
        let url = try write("Fresh")
        _ = await service(StubModel(.success(["go"]))).processPending()
        XCTAssertFalse(try String(contentsOf: url).contains("new_tags"))
    }

    func testMissingKeyLeavesItemUntaggedAndNeverCallsModel() async throws {
        let url = try write("Fresh")
        let stub = StubModel(.success(["x"]))
        let s = await service(stub, key: nil).processPending()
        XCTAssertTrue(s.missingKey)
        XCTAssertTrue(stub.calls.isEmpty)
        XCTAssertTrue(try read(url).tags.isEmpty)
    }

    func testRateLimitStopsThePassPausesServiceAndDoesNotPenaliseUntriedItems() async throws {
        for t in ["A", "B", "C"] { try write(t) }
        let stub = StubModel(.failure(TaggingError.api(status: 429, message: "rate limited")))
        let clock = Box<Date>(Date())
        let svc = service(stub, clock: clock)
        var s = await svc.processPending()
        XCTAssertEqual(stub.calls.count, 1)                          // stopped at the first 429, no burst
        XCTAssertNotNil(s.pausedUntil)
        s = await svc.processPending()                               // still paused: no call
        XCTAssertEqual(stub.calls.count, 1)
        clock.value = clock.value!.addingTimeInterval(61)
        stub.response = .success(["recovered"])
        s = await svc.processPending()
        XCTAssertEqual(s.tagged.count, 3)                            // all three, none stuck in per-item backoff
    }

    func testFailureLeavesItemUntaggedBacksOffThenRetries() async throws {
        let url = try write("Fresh")
        let stub = StubModel(.failure(TaggingError.malformedResponse))   // item-specific: per-item backoff
        let clock = Box<Date>(Date())
        let svc = service(stub, clock: clock)
        var s = await svc.processPending()
        XCTAssertEqual(s.failed, 1)
        XCTAssertTrue(try read(url).tags.isEmpty)
        s = await svc.processPending()                 // immediately: backing off
        XCTAssertEqual(s.skippedBackoff, 1)
        XCTAssertEqual(stub.calls.count, 1)
        clock.value = clock.value!.addingTimeInterval(61)
        stub.response = .success(["recovered"])
        s = await svc.processPending()
        XCTAssertEqual(s.tagged.count, 1)
        XCTAssertEqual(try read(url).tags, ["recovered"])
    }

    func testNewTagsFromEarlierItemAreVocabularyForLaterOnes() async throws {
        try write("A"); try write("B")
        let stub = StubModel(.success(["fresh-topic"]))
        _ = await service(stub).processPending()
        XCTAssertEqual(stub.calls[1].vocabulary, ["fresh-topic"])
    }
}

final class NewTagFlagTests: XCTestCase {
    func testRoundTripThroughCodecWithSpecialCharacters() throws {
        var item = Item(type: .article, title: "t", tags: ["a\"b", "c"])
        NewTagFlag.write(["a\"b"], to: &item)
        let decoded = try FrontmatterCodec.decode(FrontmatterCodec.encode(ItemDocument(item: item, body: "x"))).item
        XCTAssertEqual(NewTagFlag.read(decoded), ["a\"b"])
        var cleared = decoded; NewTagFlag.write([], to: &cleared)
        XCTAssertTrue(cleared.extraFrontmatter.isEmpty)
    }
}

/// Ticket 19: the prompt's tag list and the model's suggestions go through the tag-ops log.
extension TaggingServiceTests {
    func testVocabularyAndSuggestionsAreReplayedThroughTagOps() async throws {
        try write("Stale copy", tags: ["ml", "draft"])
        try write("Curated", tags: ["machine-learning"])
        let url = try write("New")
        let log = TagOpsLog(library: dir)
        try log.append(TagOp(device: "Mac", op: .rename, from: "ml", to: "machine-learning"))
        try log.append(TagOp(device: "iPhone", op: .delete, from: "draft"))
        let stub = StubModel(.success(["ML", "draft", "wasm"]))
        let summary = await service(stub).processPending()
        XCTAssertEqual(summary.tagged.count, 1)
        XCTAssertEqual(stub.calls[0].usage, [TagUsage(name: "machine-learning", count: 2)])
        let item = try read(url)
        XCTAssertEqual(item.tags, ["machine-learning", "wasm"])
        XCTAssertEqual(NewTagFlag.read(item), ["wasm"])
    }

    func testSuggestionsThatAreAllDeletedCountAsAFailure() async throws {
        let url = try write("New")
        try TagOpsLog(library: dir).append(TagOp(device: "Mac", op: .delete, from: "draft"))
        let summary = await service(StubModel(.success(["Draft"]))).processPending()
        XCTAssertEqual(summary.tagged, [])
        XCTAssertEqual(summary.failed, 1)
        XCTAssertEqual(try read(url).tags, [])
    }
}

final class TaggingErrorLocalizedErrorTests: XCTestCase {
    func testEveryCaseProvidesHumanReadableLocalizedDescription() {
        let cases: [(TaggingError, [String])] = [
            (.missingAPIKey, ["API key", "Settings"]),
            (.network("The request timed out."), ["Network error", "timed out"]),
            (.network("The Internet connection appears to be offline."), ["Network error", "offline"]),
            (.network(""), ["Network error"]),
            (.api(status: 401, message: "invalid x-api-key"), ["401", "API key"]),
            (.api(status: 429, message: ""), ["429", "rate limit"]),
            (.api(status: 503, message: "Service unavailable"), ["503", "unavailable"]),
            (.malformedResponse, ["Unreadable", "response"]),
            (.noTags, ["no usable tags"]),
            (.incomplete(stopReason: "max_tokens"), ["cut off"]),
            (.incomplete(stopReason: "refusal"), ["declined"]),
            (.incomplete(stopReason: "content_filter"), ["stopped before finishing"]),
        ]

        for (error, expectedSubstrings) in cases {
            let description = (error as Error).localizedDescription
            XCTAssertFalse(
                description.contains("DeepwellTagging.TaggingError"),
                "TaggingError.\(error) must not fall back to generic NSError bridge string: \(description)"
            )
            XCTAssertFalse(
                description.contains("The operation couldn"),
                "TaggingError.\(error) must not use generic NSError wording: \(description)"
            )
            for substring in expectedSubstrings {
                XCTAssertTrue(
                    description.localizedCaseInsensitiveContains(substring),
                    "Expected '\(description)' to contain '\(substring)' for \(error)"
                )
            }
            XCTAssertEqual(TaggingService.describe(error), description)
        }
    }

    func testLocalizedDescriptionNeverLeaksArticleTextOrAPIKeys() {
        let articleExcerpt = "Private article prose about quarterly revenue"
        let customSecret = "unrecognised_provider_secret_987654"
        let payloads: [TaggingError] = [
            .network("bad\n\tresponse https://example.com?key=secret123 \(customSecret) \(articleExcerpt)"),
            .api(
                status: 500,
                message: "error sk-ant-api03-verysecretkey AIzaSyDummySecretKey123456 Bearer \(customSecret)\r\n\(articleExcerpt)"
            ),
            .incomplete(stopReason: "unexpected \(customSecret) \(articleExcerpt)"),
        ]

        for error in payloads {
            let description = (error as Error).localizedDescription
            XCTAssertFalse(description.contains("\r"))
            XCTAssertFalse(description.contains("\n"))
            XCTAssertFalse(description.contains("\t"))
            XCTAssertFalse(description.contains("secret123"))
            XCTAssertFalse(description.contains("verysecretkey"))
            XCTAssertFalse(description.contains("DummySecretKey"))
            XCTAssertFalse(description.contains(customSecret))
            XCTAssertFalse(description.contains(articleExcerpt))
            XCTAssertFalse(description.contains("article prose"))
            XCTAssertEqual(TaggingService.describe(error), description)
        }
    }
}
