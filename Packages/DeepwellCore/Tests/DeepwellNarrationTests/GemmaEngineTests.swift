import XCTest
@testable import DeepwellNarration

final class GemmaEngineTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gemma-engine-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    func testMissingModelThrowsActionableError() async {
        let missingURL = dir.appendingPathComponent(GemmaModelStorage.modelFilename)
        let engine = GemmaEngine(modelURL: { missingURL }, idleUnloadInterval: 0)
        do {
            _ = try await engine.generateJSON(
                imagePNG: nil,
                prompt: "hi",
                schemaJSON: "{}",
                sampler: .deterministic
            )
            XCTFail("Expected modelMissing error")
        } catch let error as GemmaError {
            XCTAssertEqual(error, .modelMissing(missingURL))
            XCTAssertTrue(error.isFatalForRun)
            XCTAssertTrue(error.localizedDescription.contains("Settings → Listen"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let loaded = await engine.isLoaded
        XCTAssertFalse(loaded)
    }

    func testLoadsOnDemandReusesSessionAndUnloadsExplicitly() async throws {
        let tracker = SessionTracker()
        let engine = GemmaEngine(idleUnloadInterval: 0) {
            tracker.recordLoad()
            return StubSession(tracker: tracker, reply: #"{"ok":true}"#)
        }

        let initialLoaded = await engine.isLoaded
        XCTAssertFalse(initialLoaded)
        XCTAssertEqual(tracker.loads, 0)

        let first = try await engine.generateJSON(imagePNG: nil, prompt: "one", schemaJSON: "{}", sampler: .deterministic)
        let second = try await engine.generateJSON(imagePNG: nil, prompt: "two", schemaJSON: "{}", sampler: .deterministic)
        XCTAssertEqual(first, #"{"ok":true}"#)
        XCTAssertEqual(second, #"{"ok":true}"#)
        XCTAssertEqual(tracker.loads, 1)
        XCTAssertEqual(tracker.closes, 0)
        let loadedAfterUse = await engine.isLoaded
        XCTAssertTrue(loadedAfterUse)

        let unloaded = await engine.unload()
        XCTAssertTrue(unloaded)
        XCTAssertEqual(tracker.closes, 1)
        let loadedAfterUnload = await engine.isLoaded
        XCTAssertFalse(loadedAfterUnload)

        let unloadedAgain = await engine.unload()
        XCTAssertFalse(unloadedAgain)

        _ = try await engine.generateJSON(imagePNG: nil, prompt: "three", schemaJSON: "{}", sampler: .deterministic)
        XCTAssertEqual(tracker.loads, 2)
    }

    func testIdleTimeoutUnloadsEngineAndReloadsOnNextRequest() async throws {
        let tracker = SessionTracker()
        let engine = GemmaEngine(idleUnloadInterval: 0.08) {
            tracker.recordLoad()
            return StubSession(tracker: tracker, reply: #"{"ok":true}"#)
        }

        _ = try await engine.generateJSON(imagePNG: nil, prompt: "one", schemaJSON: "{}", sampler: .deterministic)
        let loadedImmediately = await engine.isLoaded
        XCTAssertTrue(loadedImmediately)

        try await Task.sleep(nanoseconds: 220_000_000)

        let loadedAfterIdle = await engine.isLoaded
        XCTAssertFalse(loadedAfterIdle)
        XCTAssertEqual(tracker.closes, 1)

        _ = try await engine.generateJSON(imagePNG: nil, prompt: "two", schemaJSON: "{}", sampler: .deterministic)
        XCTAssertEqual(tracker.loads, 2)
        _ = await engine.unload()
    }

    func testModelStorageImportDetectAndRemove() throws {
        let source = dir.appendingPathComponent("downloaded.litertlm")
        let dest = dir.appendingPathComponent("Models").appendingPathComponent(GemmaModelStorage.modelFilename)
        try Data("fake-model-bytes".utf8).write(to: source)

        XCTAssertFalse(GemmaModelStorage.isModelInstalled(at: dest))
        try GemmaModelStorage.importModel(from: source, to: dest)
        XCTAssertTrue(GemmaModelStorage.isModelInstalled(at: dest))
        XCTAssertEqual(try Data(contentsOf: dest), Data("fake-model-bytes".utf8))

        try GemmaModelStorage.removeModel(at: dest)
        XCTAssertFalse(GemmaModelStorage.isModelInstalled(at: dest))
    }

    #if os(macOS)
    func testLiteRTLMResponseTextExtraction() throws {
        let raw = #"{"role":"assistant","content":[{"type":"text","text":"{\"speaker\": "},{"type":"text","text":"\"Ada\"}"}]}"#
        XCTAssertEqual(try LiteRTLMGemmaSession.extractText(fromResponseJSON: raw), #"{"speaker": "Ada"}"#)

        XCTAssertThrowsError(try LiteRTLMGemmaSession.extractText(fromResponseJSON: "not json"))
    }
    #endif

    @MainActor
    func testDownloaderCancelFollowedByImmediateRetryIgnoresStaleCompletion() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DelayedDownloadURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            DelayedDownloadURLProtocol.reset()
        }

        let dest = dir.appendingPathComponent("Models").appendingPathComponent(GemmaModelStorage.modelFilename)
        let url = URL(string: "https://example.test/gemma-4-E2B-it.litertlm")!
        let downloader = GemmaModelDownloader(modelURL: dest, downloadURL: url, session: session)

        // Start first download, cancel it, and immediately start a second download before the first completes.
        downloader.startDownload()
        try await Task.sleep(nanoseconds: 20_000_000)
        downloader.cancelDownload()
        downloader.startDownload()

        if case .downloading = downloader.state {
            // Expected: second download is active.
        } else {
            XCTFail("Expected second download to remain active, got \(downloader.state)")
        }

        // Wait for both the stale cancellation callback and the second download's completion to settle.
        for _ in 0..<40 {
            if case .installed = downloader.state { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertEqual(downloader.state, .installed(sizeBytes: Int64("second-download-payload".utf8.count)))
        XCTAssertTrue(GemmaModelStorage.isModelInstalled(at: dest))
    }
}

private final class DelayedDownloadURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var requestCount = 0
    private var cancelled = false

    static func reset() {
        lock.withLock { requestCount = 0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let number: Int = Self.lock.withLock {
            Self.requestCount += 1
            return Self.requestCount
        }
        guard let url = request.url else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(number == 1 ? 60 : 120)) { [weak self] in
            guard let self else { return }
            if self.cancelled {
                self.client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
                return
            }
            let payload = Data("second-download-payload".utf8)
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: payload)
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        cancelled = true
    }
}

private final class SessionTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var _loads = 0
    private var _closes = 0

    var loads: Int { lock.withLock { _loads } }
    var closes: Int { lock.withLock { _closes } }

    func recordLoad() { lock.withLock { _loads += 1 } }
    func recordClose() { lock.withLock { _closes += 1 } }
}

private struct StubSession: GemmaInferenceSession {
    let tracker: SessionTracker
    let reply: String

    func generateJSON(
        imagePNG: Data?,
        prompt: String,
        schemaJSON: String,
        sampler: GemmaSamplerConfig,
        maxOutputTokens: Int
    ) async throws -> String {
        reply
    }

    func close() async {
        tracker.recordClose()
    }
}
