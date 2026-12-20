import XCTest
import DeepwellModel
import DeepwellLibrary
@testable import DeepwellTagging

/// Records events from Codex-first clients.
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [CodexBridgeEvent] = []
    var events: [CodexBridgeEvent] { lock.withLock { _events } }
    var reporter: CodexBridgeReporter { { [self] e in lock.withLock { _events.append(e) } } }
}

final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { _requests } }
    func add(_ r: URLRequest) { lock.withLock { _requests.append(r) } }
    func body(_ i: Int) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: requests[i].httpBody ?? Data())) as? [String: Any] ?? [:]
    }
}

private struct MemoryKeys: APIKeyStore {
    let key: String?
    func load() -> String? { key }
    func save(_ key: String) throws {}
    func delete() throws {}
}

private func json(_ obj: Any) -> Data { try! JSONSerialization.data(withJSONObject: obj) }
private let anthropicReply = json(["content": [["type": "text", "text": "from anthropic"]]])

final class CodexBridgeClientTests: XCTestCase {
    func testTextCallSendsHeaderInstructionsInputEffortAndSchema() async throws {
        let log = RequestLog()
        let client = CodexBridgeClient(transport: StubTransport { req in
            log.add(req)
            return (json(["text": "hello"]), 200)
        })
        let text = try await client.text(instructions: "Do it.", input: "data", effort: "medium",
                                         schema: ["type": "object"], timeout: 10)
        XCTAssertEqual(text, "hello")
        let req = log.requests[0]
        XCTAssertEqual(req.url?.absoluteString, "http://127.0.0.1:47615/v1/text")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Codex-Bridge"), "1")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertGreaterThanOrEqual(req.timeoutInterval, 300, "Codex calls wait at least 300 seconds")
        let body = log.body(0)
        XCTAssertEqual(body["instructions"] as? String, "Do it.")
        XCTAssertEqual(body["input"] as? String, "data")
        XCTAssertEqual(body["effort"] as? String, "medium")
        XCTAssertEqual((body["schema"] as? [String: Any])?["type"] as? String, "object")
    }

    func testHealthIsTrueOnlyForOkTrue() async {
        let ok = CodexBridgeClient(transport: StubTransport { req in
            XCTAssertEqual(req.url?.path, "/health")
            XCTAssertEqual(req.httpMethod, "GET")
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-Codex-Bridge"), "1")
            return (json(["ok": true]), 200)
        })
        let isOK = await ok.health()
        XCTAssertTrue(isOK)
        let down = CodexBridgeClient(transport: StubTransport { _ in throw TaggingError.network("Could not connect to the server.") })
        let isDown = await down.health()
        XCTAssertFalse(isDown)
        let wrong = CodexBridgeClient(transport: StubTransport { _ in (json(["ok": false]), 200) })
        let isWrong = await wrong.health()
        XCTAssertFalse(isWrong)
    }

    func testErrorsSayWhetherTheBridgeWasReachable() async {
        let down = CodexBridgeClient(transport: StubTransport { _ in throw TaggingError.network("Could not connect to the server.") })
        do { _ = try await down.text(instructions: "i", input: "x"); XCTFail() }
        catch let e as CodexBridgeError { XCTAssertTrue(e.isUnreachable) }
        catch { XCTFail("\(error)") }

        let failing = CodexBridgeClient(transport: StubTransport { _ in (json(["error": "codex exec exited 1"]), 502) })
        do { _ = try await failing.text(instructions: "i", input: "x"); XCTFail() }
        catch let e as CodexBridgeError {
            XCTAssertEqual(e, .failed(status: 502, message: "codex exec exited 1"))
            XCTAssertFalse(e.isUnreachable)
        } catch { XCTFail("\(error)") }
    }

    func testImageDecodesPNG() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let client = CodexBridgeClient(transport: StubTransport { req in
            XCTAssertEqual(req.url?.path, "/v1/image")
            return (json(["png_base64": png.base64EncodedString()]), 200)
        })
        let data = try await client.image(prompt: "art")
        XCTAssertEqual(data, png)
    }

    func testRefusesNonLoopbackBaseURL() async {
        let client = CodexBridgeClient(baseURL: URL(string: "http://example.com:47615")!,
                                       transport: StubTransport { _ in XCTFail("no request"); return (Data(), 200) })
        do { _ = try await client.text(instructions: "i", input: "x"); XCTFail() }
        catch let e as CodexBridgeError { XCTAssertEqual(e, .nonLoopbackURL("http://example.com:47615")) }
        catch { XCTFail("\(error)") }
    }

    func testDefaultTransportRefusesRedirectsThatLeaveLoopback() async {
        XCTAssertTrue(LoopbackOnlyTransport.allowsRedirect(to: URLRequest(url: URL(string: "http://127.0.0.1:47615/v1/text")!)))
        XCTAssertTrue(LoopbackOnlyTransport.allowsRedirect(to: URLRequest(url: URL(string: "http://localhost:47615/health")!)))
        XCTAssertFalse(LoopbackOnlyTransport.allowsRedirect(to: URLRequest(url: URL(string: "https://example.com/steal")!)))
        XCTAssertTrue(CodexBridgeClient().transport is LoopbackOnlyTransport)
        do {
            _ = try await LoopbackOnlyTransport().send(URLRequest(url: URL(string: "https://example.com/")!))
            XCTFail("non-loopback request must be refused")
        } catch let e as CodexBridgeError {
            XCTAssertEqual(e, .nonLoopbackURL("https://example.com/"))
        } catch { XCTFail("\(error)") }
    }

    func testEffortMapsToCodexLevels() {
        XCTAssertEqual(CodexBridgeClient.effort(forAnthropicEffort: nil), "low")
        XCTAssertEqual(CodexBridgeClient.effort(forAnthropicEffort: "low"), "low")
        XCTAssertEqual(CodexBridgeClient.effort(forAnthropicEffort: "medium"), "medium")
        XCTAssertEqual(CodexBridgeClient.effort(forAnthropicEffort: "high"), "high")
        XCTAssertEqual(CodexBridgeClient.effort(forAnthropicEffort: "max"), "high")
    }
}

final class CodexFirstClientTests: XCTestCase {
    private func client(bridge: @escaping @Sendable (URLRequest) throws -> (Data, Int), key: String?,
                        anthropicCalls: Box<Int>, events: EventLog) -> CodexFirstClient {
        CodexFirstClient(
            bridge: CodexBridgeClient(transport: StubTransport(handler: bridge)),
            fallback: AnthropicClient(keys: MemoryKeys(key: key), transport: StubTransport { _ in
                anthropicCalls.value = (anthropicCalls.value ?? 0) + 1
                return (anthropicReply, 200)
            }),
            reporter: events.reporter)
    }

    private func complete(_ c: CodexFirstClient) async throws -> String {
        try await c.complete(model: "claude-haiku-5-5", system: "sys", user: "usr", maxTokens: 100, timeout: 60,
                             effort: nil, schema: nil)
    }

    func testUsesCodexWhenTheBridgeAnswers() async throws {
        let calls = Box(0), events = EventLog()
        let c = client(bridge: { _ in (json(["text": "from codex"]), 200) }, key: "k", anthropicCalls: calls, events: events)
        let text = try await complete(c)
        XCTAssertEqual(text, "from codex")
        XCTAssertEqual(calls.value, 0)
        XCTAssertEqual(events.events, [.codex(succeeded: true, reachable: true)])
    }

    func testFallsBackToTheKeyWhenTheBridgeIsDown() async throws {
        let calls = Box(0), events = EventLog()
        let c = client(bridge: { _ in throw TaggingError.network("Could not connect") }, key: "k", anthropicCalls: calls, events: events)
        let text = try await complete(c)
        XCTAssertEqual(text, "from anthropic")
        XCTAssertEqual(calls.value, 1)
        XCTAssertEqual(events.events, [.codex(succeeded: false, reachable: false), .api(provider: "Anthropic")])
    }

    func testFallsBackWhenCodexFailsBehindAReachableBridge() async throws {
        let calls = Box(0), events = EventLog()
        let c = client(bridge: { _ in (json(["error": "login expired"]), 502) }, key: "k", anthropicCalls: calls, events: events)
        _ = try await complete(c)
        XCTAssertEqual(events.events, [.codex(succeeded: false, reachable: true), .api(provider: "Anthropic")])
    }

    func testAnUnusableCodexReplyFallsBackToTheKey() async throws {
        let calls = Box(0), events = EventLog()
        let c = client(bridge: { _ in (json(["text": "not what the feature wants"]), 200) }, key: "k",
                       anthropicCalls: calls, events: events)
        let value = try await c.complete(model: "m", system: "s", user: "u", maxTokens: 10, timeout: 60, effort: nil,
                                         schema: nil, parse: { reply -> String in
            guard reply == "from anthropic" else { throw TaggingError.malformedResponse }
            return reply
        })
        XCTAssertEqual(value, "from anthropic")
        XCTAssertEqual(calls.value, 1)
        XCTAssertEqual(events.events, [.codex(succeeded: false, reachable: true), .api(provider: "Anthropic")])
    }

    func testWithoutAKeyReportsTheCodexErrorNotMissingKey() async {
        let calls = Box(0), events = EventLog()
        let c = client(bridge: { _ in throw TaggingError.network("Could not connect") }, key: nil, anthropicCalls: calls, events: events)
        do { _ = try await complete(c); XCTFail() }
        catch TaggingError.codex(let message) { XCTAssertTrue(message.contains("not running"), message) }
        catch { XCTFail("\(error)") }
        XCTAssertEqual(calls.value, 0)
        XCTAssertEqual(events.events, [.codex(succeeded: false, reachable: false)])
    }

    func testTaggingModelGoesThroughTheSeam() async throws {
        let log = RequestLog()
        let codex = CodexFirstClient(
            bridge: CodexBridgeClient(transport: StubTransport { req in
                log.add(req)
                return (json(["text": #"{"summary":"About rivers.","tags":["geography","rivers"]}"#]), 200)
            }),
            fallback: AnthropicClient(keys: MemoryKeys(key: nil)))
        let s = try await AnthropicTaggingModel(client: codex).suggest(title: "Rivers", text: "Body", vocabulary: [], librarySize: 1)
        XCTAssertEqual(s.tags, ["geography", "rivers"])
        let body = log.body(0)
        XCTAssertEqual(body["effort"] as? String, "low", "tagging asks Codex for low effort")
        XCTAssertNotNil(body["schema"])
        XCTAssertTrue((body["input"] as? String)?.contains("Body") == true, "article text goes in as data")
    }
}

@MainActor
final class CodexBridgeStatusTests: XCTestCase {
    func testPresentationFollowsReachabilityAndKeys() async {
        let up = Box(true), hasKey = Box(true)
        let status = CodexBridgeStatus(
            client: CodexBridgeClient(transport: StubTransport { _ in
                if up.value == true { return (json(["ok": true]), 200) }
                throw TaggingError.network("Could not connect")
            }),
            hasAnyKey: { hasKey.value ?? false },
            now: { Date(timeIntervalSince1970: 0) })
        XCTAssertEqual(status.presentation.title, "Checking…")
        XCTAssertEqual(status.presentation.detail, "Not checked yet")

        await status.checkNow()
        XCTAssertEqual(status.presentation.dot, .green)
        XCTAssertEqual(status.presentation.title, "Connected")
        XCTAssertTrue(status.presentation.detail.hasPrefix("Checked "))

        up.value = false
        await status.checkNow()
        XCTAssertEqual(status.presentation.dot, .orange)
        XCTAssertEqual(status.presentation.title, "Not running, using API keys")

        hasKey.value = false
        XCTAssertEqual(status.presentation.dot, .red)
        XCTAssertEqual(status.presentation.title, "Not running, AI features paused")
        XCTAssertTrue(status.presentation.isPaused)
    }

    func testCountsEveryAnsweredCodexRequestAndEachAPICall() async {
        let status = CodexBridgeStatus(client: CodexBridgeClient(transport: StubTransport { _ in (Data(), 500) }), hasAnyKey: { true })
        await status.reporter(.codex(succeeded: true, reachable: true))
        await status.reporter(.codex(succeeded: false, reachable: true))
        XCTAssertEqual(status.codexCalls, 2, "a request the bridge answered with an error still counts")
        await status.reporter(.codex(succeeded: false, reachable: false))
        XCTAssertEqual(status.codexCalls, 2, "an unanswered request is not a Codex call")
        XCTAssertEqual(status.state, .notRunning)
        await status.reporter(.api(provider: "Anthropic"))
        XCTAssertEqual(status.apiCalls, 1)
    }

    func testLedgersAttributeFallbacksToTheirOwnOperation() async {
        let status = CodexBridgeStatus(client: CodexBridgeClient(transport: StubTransport { _ in (Data(), 500) }), hasAnyKey: { true })
        let menu = CodexCallLedger(forwardingTo: status.reporter)
        let fish = CodexCallLedger(forwardingTo: status.reporter)
        await menu.reporter(.codex(succeeded: true, reachable: true))
        await fish.reporter(.codex(succeeded: false, reachable: false))
        await fish.reporter(.api(provider: "Gemini"))
        XCTAssertNil(menu.fallbackPhrase, "the menu used Codex; Fish's fallback is not the menu's")
        XCTAssertEqual(fish.fallbackPhrase, "with the Gemini API because Codex is not running")
        XCTAssertEqual(status.apiCalls, 1)
        XCTAssertEqual(status.codexCalls, 1)

        let splitter = CodexCallLedger()
        await splitter.reporter(.codex(succeeded: false, reachable: true))
        await splitter.reporter(.api(provider: "Anthropic"))
        XCTAssertEqual(splitter.fallbackPhrase, "with the Anthropic API because the Codex call failed")
        splitter.reset()
        XCTAssertNil(splitter.fallbackPhrase)
    }
}

final class CodexReadinessTests: XCTestCase {
    func testAvailabilityCountsAReachableBridge() {
        let none = ProviderAvailability(hasAnthropic: false, hasOpenRouter: false, hasGemini: false)
        XCTAssertFalse(none.canTag)
        XCTAssertFalse(none.canGenerateKindleCovers)
        let bridge = ProviderAvailability(hasAnthropic: false, hasOpenRouter: false, hasGemini: false, codexReachable: true)
        XCTAssertTrue(bridge.canTag)
        XCTAssertTrue(bridge.canBuildWeeklyMenu)
        XCTAssertTrue(bridge.canSplitMagazines)
        XCTAssertTrue(bridge.canGenerateKindleCovers)
        XCTAssertTrue(bridge.canAnnotateNarration)
    }

    func testTaggingRunsWithoutAKeyWhenReady() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-ready-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try ItemFileWriter.write(ItemDocument(item: Item(type: .article, title: "Rivers"), body: "Body"), into: dir)
        let model = StubModel(.success(["geography", "rivers"]))
        let notReady = TaggingService(library: TempLibrary(url: dir), model: model, isReady: { false })
        let skipped = await notReady.processPending()
        XCTAssertTrue(skipped.missingKey)
        XCTAssertTrue(model.calls.isEmpty)
        let ready = TaggingService(library: TempLibrary(url: dir), model: model, isReady: { true })
        let s = await ready.processPending()
        XCTAssertFalse(s.missingKey)
        XCTAssertEqual(model.calls.count, 1)
    }
}
