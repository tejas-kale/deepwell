import Foundation
import XCTest
import DeepwellTagging
@testable import DeepwellNarration

/// A codex-bridge stand-in: `/v1/text` hands the quoted chunks (and whether it is the strict retry) to `handler`.
final class CodexBridgeStub: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (_ chunks: [String], _ strictRetry: Bool) throws -> [String]
    private var _calls: [(chunks: [String], strict: Bool, timeout: TimeInterval)] = []
    var down = false

    init(handler: @escaping @Sendable ([String], Bool) throws -> [String]) { self.handler = handler }

    var calls: [(chunks: [String], strict: Bool, timeout: TimeInterval)] { lock.withLock { _calls } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if down { throw TaggingError.network("Could not connect to the server.") }
        let url = request.url!
        XCTAssertEqual(url.path, "/v1/text")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Codex-Bridge"), "1")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let instructions = body["instructions"] as! String
        let input = try JSONSerialization.jsonObject(with: Data((body["input"] as! String).utf8)) as! [String: [String]]
        XCTAssertNotNil(body["schema"], "the reply is checked against a schema")
        let chunks = input["chunks"]!
        let strict = instructions.contains("CRITICAL VERBATIM CHECK FAILED")
        lock.withLock { _calls.append((chunks, strict, request.timeoutInterval)) }
        let reply = try handler(chunks, strict)
        let text = String(decoding: try JSONSerialization.data(withJSONObject: ["chunks": reply]), as: UTF8.self)
        let data = try JSONSerialization.data(withJSONObject: ["text": text])
        return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

final class FishCodexAnnotationTests: XCTestCase {
    private func annotate(_ texts: [String], stub: CodexBridgeStub) async throws -> [FishDrama3ParagraphResult] {
        try await FishDrama3Annotator.annotateArticleWithCodex(
            chunks: texts.enumerated().map { (index: $0.offset, text: $0.element) },
            bridge: CodexBridgeClient(transport: stub))
    }

    func testOneCallAnnotatesEveryChunk() async throws {
        let stub = CodexBridgeStub { chunks, _ in chunks.map { "[warm] \($0)" } }
        let results = try await annotate(["First chunk.", "*Second* chunk."], stub: stub)
        XCTAssertEqual(stub.calls.count, 1)
        XCTAssertEqual(stub.calls[0].chunks, ["First chunk.", "*Second* chunk."])
        XCTAssertGreaterThanOrEqual(stub.calls[0].timeout, 300)
        XCTAssertEqual(results.map(\.synthesisText), ["[warm] First chunk.", "[warm] Second chunk."])
        XCTAssertTrue(results.allSatisfy { !$0.usedFallback && $0.attempts == 1 })
    }

    func testRetriesOnlyTheChunkThatFailsTheWordCheck() async throws {
        let stub = CodexBridgeStub { chunks, strict in
            if strict { return chunks.map { "[calm] \($0)" } }
            return ["[warm] First chunk.", "[warm] Second chunk with extra words."]
        }
        let results = try await annotate(["First chunk.", "Second chunk."], stub: stub)
        XCTAssertEqual(stub.calls.count, 2)
        XCTAssertEqual(stub.calls[1].chunks, ["Second chunk."])
        XCTAssertTrue(stub.calls[1].strict)
        XCTAssertEqual(results[0].attempts, 1)
        XCTAssertEqual(results[1].synthesisText, "[calm] Second chunk.")
        XCTAssertEqual(results[1].attempts, 2)
        XCTAssertFalse(results[1].usedFallback)
    }

    func testAChunkThatFailsTwiceFallsBackToPlainText() async throws {
        let stub = CodexBridgeStub { chunks, _ in chunks.map { $0.replacingOccurrences(of: "chunk", with: "piece") } }
        let results = try await annotate(["First chunk.", "Second chunk."], stub: stub)
        XCTAssertEqual(stub.calls.count, 3, "one article call plus one retry per failing chunk")
        XCTAssertEqual(results.map(\.synthesisText), ["First chunk.", "Second chunk."])
        XCTAssertEqual(results.map(\.fallbackReason), ["verbatim_mismatch", "verbatim_mismatch"])
    }

    func testAReplyWithTheWrongChunkCountRetriesEachChunk() async throws {
        let stub = CodexBridgeStub { chunks, strict in strict ? chunks : ["only one"] }
        let results = try await annotate(["First chunk.", "Second chunk."], stub: stub)
        XCTAssertEqual(stub.calls.count, 3)
        XCTAssertTrue(results.allSatisfy { !$0.usedFallback && $0.attempts == 2 })
    }

    func testReportsEveryRequest() async throws {
        let stub = CodexBridgeStub { chunks, strict in strict ? chunks : ["[warm] First chunk.", "Second piece."] }
        let log = Reports()
        _ = try await FishDrama3Annotator.annotateArticleWithCodex(
            chunks: [(0, "First chunk."), (1, "Second chunk.")],
            bridge: CodexBridgeClient(transport: stub), reporter: log.reporter)
        XCTAssertEqual(log.events, [.codex(succeeded: true, reachable: true), .codex(succeeded: true, reachable: true)],
                       "the article call and the one retry")
    }

    func testFirstCallFailureIsThrownSoTheCallerCanUseGemini() async {
        let stub = CodexBridgeStub { chunks, _ in chunks }
        stub.down = true
        do { _ = try await annotate(["First chunk."], stub: stub); XCTFail() }
        catch let e as CodexBridgeError { XCTAssertTrue(e.isUnreachable) }
        catch { XCTFail("\(error)") }
    }
}

private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [CodexBridgeEvent] = []
    var events: [CodexBridgeEvent] { lock.withLock { _events } }
    var reporter: CodexBridgeReporter { { [self] e in lock.withLock { _events.append(e) } } }
}
