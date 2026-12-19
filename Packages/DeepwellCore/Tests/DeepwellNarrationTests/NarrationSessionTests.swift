import XCTest
import DeepwellModel
import DeepwellTagging
import DeepwellTranscription
@testable import DeepwellNarration
@testable import DeepwellUI

/// Records speech requests and answers each with fake MP3 bytes, or with the next queued status.
final class SpeechStub: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [[String: Any]] = []
    private var _headers: [[String: String]] = []
    /// Status codes to answer with, in order, before succeeding.
    var failures: [(Int, String)] = []
    var contentType = "audio/mpeg"
    /// Awaited after a request is recorded and before it is answered, to hold a reply back.
    var beforeReply: (@Sendable (String) async -> Void)?

    var requests: [[String: Any]] { lock.withLock { _requests } }
    var inputs: [String] { requests.map { $0["input"] as! String } }
    var headers: [[String: String]] { lock.withLock { _headers } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let (code, body): (Int, String) = lock.withLock {
            _requests.append(json)
            _headers.append(request.allHTTPHeaderFields ?? [:])
            return failures.isEmpty ? (200, "MP3:" + (json["input"] as! String)) : failures.removeFirst()
        }
        if let beforeReply { await beforeReply(json["input"] as! String) }
        let type = code == 200 ? contentType : "application/json"
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                                                 headerFields: ["Content-Type": type])!)
    }
}

/// "Hears" each chunk's audio as the words it was asked to say, one every half second, with optional edits.
final class EchoTranscriber: Transcriber, @unchecked Sendable {
    var edit: ([String]) -> [String] = { $0 }
    /// Edits after timing: each word keeps its true time (index × 0.5 s), so a dropped stretch leaves a gap.
    var editTimed: ([TimedWord]) -> [TimedWord] = { $0 }
    var error: Error?
    func transcribe(audioFile: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [TimedWord] {
        if let error { throw error }
        let text = String(decoding: try Data(contentsOf: audioFile), as: UTF8.self).replacingOccurrences(of: "MP3:", with: "")
        let words = edit(text.split(whereSeparator: \.isWhitespace).map(String.init))
        return editTimed(words.enumerated().map { TimedWord(start: Double($0.offset) * 0.5, text: $0.element) })
    }
}

@MainActor
final class NarrationSessionTests: XCTestCase {
    var library: URL!
    var itemFile: URL!
    let keys = InMemoryAPIKeyStore(key: "sk-or-secret")

    override func setUp() async throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent("narration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        itemFile = library.appendingPathComponent("2026-11-11-essay-abcd1234.md")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: library) }

    let item = Item(type: .article, title: "On Wells", author: "Ada Lovelace")

    let body = """
    # Digging deep

    The well was old. It had been dug by hand in 1890. Nobody knew how deep it went.

    ```
    let x = 1
    ```

    ![A well](https://example.com/well.png)

    Photo by someone.

    - Rope and bucket
    - A **heavy** stone lid

    > Water finds its level.

    Read more at https://example.com/wells today.
    """

    func session(body: String? = nil, settings: NarrationSettings = NarrationSettings(), pronunciations: [String: String] = [:],
                 transport: SpeechStub, transcriber: Transcriber? = nil, duration: TimeInterval = 10) -> NarrationSession {
        NarrationSession(item: item, body: body ?? self.body, folder: NarrationSession.folder(forItemFile: itemFile),
                         settings: settings, pronunciations: pronunciations, keys: keys, transport: transport,
                         transcriber: transcriber, durationOf: { _ in duration }, retryDelays: [0, 0, 0])
    }

    private var folder: URL { NarrationSession.folder(forItemFile: itemFile) }
    private func files() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }
    private func manifest() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as! [String: Any]
    }

    private func prepareAll(_ s: NarrationSession) async throws {
        for i in s.script.chunks.indices { _ = try await s.prepare(chunk: i) }
    }

    // MARK: Script

    func testScriptSpeaksIntroAndProseAndSkipsCodeImagesCaptionsAndURLs() async throws {
        let stub = SpeechStub()
        let s = session(transport: stub)
        await s.open()
        try await prepareAll(s)
        let spoken = stub.inputs.joined(separator: "\n\n")
        XCTAssertTrue(spoken.hasPrefix("On Wells. By Ada Lovelace."), spoken)
        XCTAssertTrue(spoken.contains("Digging deep."), "headings are spoken with a full stop")
        XCTAssertTrue(spoken.contains("Rope and bucket."), "list items end as sentences")
        XCTAssertTrue(spoken.contains("A heavy stone lid."), "inline Markdown is spoken as displayed")
        XCTAssertTrue(spoken.contains("Water finds its level."))
        XCTAssertFalse(spoken.contains("let x"), "code is skipped")
        XCTAssertFalse(spoken.contains("Photo by someone"), "captions are skipped")
        XCTAssertFalse(spoken.contains("example.com"), "URLs are not read out")
        XCTAssertTrue(spoken.contains("Read more at today."))
    }

    func testWordsPointAtTheTextTheReaderShows() {
        let s = session(transport: SpeechStub())
        let blocks = ArticleBlocks.blocks(for: body)
        let located = s.script.words.filter { $0.location != nil }
        XCTAssertFalse(located.isEmpty)
        for w in located {
            let loc = w.location!
            let plain = Array(ArticleBlocks.plainText(blocks[loc.block].inlineMarkdown!))
            XCTAssertEqual(String(plain[loc.range]), w.written)
        }
        XCTAssertTrue(s.script.words.prefix(5).allSatisfy { $0.location == nil }, "intro words are not in the body")
        let heavy = located.first { $0.written == "heavy" }!
        XCTAssertEqual(heavy.spoken, "heavy", "bold markers are not part of the word")
    }

    func testSentencesKeepTitlesAndInitialsWithTheirNames() {
        let s = session(body: "Dr. Smith met J. Doe. They talked.", transport: SpeechStub())
        let sentences = s.script.sentences.map { r in s.script.words[r].map(\.written).joined(separator: " ") }
        XCTAssertEqual(Array(sentences.suffix(2)), ["Dr. Smith met J. Doe.", "They talked."])
    }

    func testPronunciationsChangeOnlyTheSpokenText() async throws {
        let stub = SpeechStub()
        let s = session(body: "I read Beehiiv's posts on GitHub Pages daily.",
                        pronunciations: ["beehiiv": "beehive", "GitHub Pages": "git hub pages"], transport: stub)
        await s.open()
        try await prepareAll(s)
        XCTAssertTrue(stub.inputs.joined().contains("I read beehive's posts on git hub pages daily."), stub.inputs.joined())
        XCTAssertTrue(s.script.words.contains { $0.written == "Beehiiv's" })
        XCTAssertTrue(s.script.words.contains { $0.written == "Pages" && $0.spoken.isEmpty })
    }

    func testPronunciationFileInTheLibraryOverridesTheBundledMap() throws {
        let store = PronunciationStore(libraryFolder: library)
        XCTAssertEqual(PronunciationStore.bundled["beehiiv"], "beehive", "readcast's map is bundled")
        try store.save(["Beehiiv": "bee hive", "Nguyen": "win", "a: b": "quoted \"key\""])
        XCTAssertEqual(store.load(), ["Beehiiv": "bee hive", "Nguyen": "win", "a: b": "quoted \"key\""], "round-trips through YAML")
        let merged = store.merged()
        XCTAssertEqual(merged["Beehiiv"], "bee hive")
        XCTAssertNil(merged["beehiiv"], "keys merge case-insensitively")
        let s = session(body: "Beehiiv by Nguyen.", pronunciations: merged, transport: SpeechStub())
        XCTAssertTrue(s.script.chunks.map(\.text).joined().contains("bee hive by win."))
    }

    func testReadsReadcastStyleYAML() {
        let parsed = PronunciationStore.parse("""
        # comment
        beehiiv: beehive
        'O''Reilly': oh riley   # trailing comment
        "Nginx": "engine x"
        """)
        XCTAssertEqual(parsed, ["beehiiv": "beehive", "O'Reilly": "oh riley", "Nginx": "engine x"])
    }

    // MARK: Chunking

    func testFirstChunkIsShortAndLaterChunksRespectLimits() {
        let para = (1...60).map { "Sentence number \($0) is here." }.joined(separator: " ")   // ~300 words
        let long = Array(repeating: para, count: 3).joined(separator: "\n\n")
        let s = session(body: long, transport: SpeechStub())
        let chunks = s.script.chunks
        let first = s.script.words[chunks[0].words].count
        XCTAssertLessThanOrEqual(first, 20, "playback starts after a sentence or two")
        XCTAssertGreaterThan(chunks.count, 3)
        for c in chunks {
            XCTAssertLessThanOrEqual(c.text.split(separator: " ").count, 350)
            XCTAssertLessThanOrEqual(c.text.count, 1900)
        }
        // Chunks tile the script.
        XCTAssertEqual(chunks.first!.words.lowerBound, 0)
        XCTAssertEqual(chunks.last!.words.upperBound, s.script.words.count)
        for (a, b) in zip(chunks, chunks.dropFirst()) { XCTAssertEqual(a.words.upperBound, b.words.lowerBound) }
    }

    // MARK: Generating and saving

    func testPrepareRequestsOpenRouterSpeechAndSavesTheChunk() async throws {
        let stub = SpeechStub()
        let s = session(transport: stub)
        await s.open()
        XCTAssertEqual(s.statuses.first, .missing)
        let p = try await s.prepare(chunk: 0)
        let req = stub.requests[0]
        XCTAssertEqual(req["model"] as? String, "microsoft/mai-voice-2-flash")
        XCTAssertEqual(req["voice"] as? String, "en-US-Harper:MAI-Voice-2")
        XCTAssertEqual(req["response_format"] as? String, "mp3")
        XCTAssertEqual(stub.headers[0]["Authorization"], "Bearer sk-or-secret")
        XCTAssertEqual(s.statuses[0], .ready)
        XCTAssertEqual(try String(contentsOf: p.file, encoding: .utf8), "MP3:" + s.script.chunks[0].text)
        XCTAssertEqual(p.starts.count, s.script.chunks[0].words.count)
        XCTAssertTrue(files().contains("manifest.json"))
        XCTAssertTrue(files().contains(p.file.lastPathComponent))
        XCTAssertEqual(p.file.deletingLastPathComponent().lastPathComponent, "2026-11-11-essay-abcd1234.narration")
    }

    func testConcurrentPreparesOfOneChunkShareOneRequest() async throws {
        let stub = SpeechStub()
        let s = session(transport: stub)
        await s.open()
        async let a = s.prepare(chunk: 0)
        async let b = s.prepare(chunk: 0)
        _ = try await (a, b)
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testASecondSessionReusesSavedAudioWithoutRequests() async throws {
        let first = SpeechStub()
        let s1 = session(transport: first)
        await s1.open()
        try await prepareAll(s1)
        let second = SpeechStub()
        let s2 = session(transport: second)
        await s2.open()
        XCTAssertTrue(s2.statuses.allSatisfy { $0 == .ready })
        try await prepareAll(s2)
        XCTAssertTrue(second.requests.isEmpty)
    }

    func testEditingOneParagraphRegeneratesOnlyThatChunkAndDeletesOrphans() async throws {
        // Paragraph-sized blocks (over the ~120-word packing target), so each is its own chunk.
        let paras = (1...4).map { n in (1...32).map { "Paragraph \(n) word \($0)." }.joined(separator: " ") }
        let rewritten = (1...32).map { "Rewritten sentence \($0) here." }.joined(separator: " ")
        let s1 = session(body: paras.joined(separator: "\n\n"), transport: SpeechStub())
        await s1.open()
        try await prepareAll(s1)
        let before = files()

        var edited = paras
        edited[2] = rewritten
        let stub = SpeechStub()
        let s2 = session(body: edited.joined(separator: "\n\n"), transport: stub)
        await s2.open()
        let stale = s2.statuses.filter { $0 == .missing }.count
        XCTAssertEqual(stale, 1, "\(s2.statuses)")
        XCTAssertEqual(files().count, before.count - 1, "the replaced chunk's audio is removed")
        try await prepareAll(s2)
        XCTAssertEqual(stub.inputs, [rewritten])
    }

    func testChangingTheVoiceRegeneratesLazily() async throws {
        let s1 = session(transport: SpeechStub())
        await s1.open()
        try await prepareAll(s1)
        let stub = SpeechStub()
        let s2 = session(settings: NarrationSettings(model: "microsoft/mai-voice-2", voice: "en-US-Other:MAI-Voice-2"), transport: stub)
        await s2.open()
        XCTAssertTrue(s2.statuses.allSatisfy { $0 == .missing })
        XCTAssertEqual(files(), ["manifest.json"], "audio in the old voice is removed")
        _ = try await s2.prepare(chunk: 0)
        XCTAssertEqual(stub.requests.count, 1, "nothing is generated until it is played")
        XCTAssertEqual(stub.requests[0]["voice"] as? String, "en-US-Other:MAI-Voice-2")
    }

    func testPositionRoundTripsThroughTheManifest() async throws {
        let s1 = session(transport: SpeechStub())
        await s1.open()
        s1.setPosition(word: 17)
        XCTAssertEqual((try manifest()["position"] as? [String: Any])?["word"] as? Int, 17)
        let s2 = session(transport: SpeechStub())
        await s2.open()
        XCTAssertEqual(s2.position, 17)
        XCTAssertEqual(s2.progress(atWord: s2.script.words.count - 1), 1)
    }

    // MARK: Errors

    func testRateLimitsAndServerErrorsAreRetried() async throws {
        let stub = SpeechStub()
        stub.failures = [(429, #"{"error":{"message":"slow down"}}"#), (503, "{}")]
        let s = session(transport: stub)
        await s.open()
        _ = try await s.prepare(chunk: 0)
        XCTAssertEqual(stub.requests.count, 3)
        XCTAssertEqual(s.statuses[0], .ready)
    }

    func testOutOfCreditsFailsTheChunkWithoutLeakingTheKeyOrText() async throws {
        let stub = SpeechStub()
        let s = session(transport: stub)
        await s.open()
        let text = s.script.chunks[0].text
        stub.failures = [(402, #"{"error":{"code":402,"message":"no credits for sk-or-secret: \#(text)"}}"#)]
        do { _ = try await s.prepare(chunk: 0); XCTFail("expected failure") } catch {}
        XCTAssertEqual(stub.requests.count, 1, "402 is not retried")
        guard case .failed(let msg) = s.statuses[0] else { return XCTFail("\(s.statuses[0])") }
        XCTAssertTrue(msg.contains("402"), msg)
        XCTAssertFalse(msg.contains("sk-or-secret"), msg)
        XCTAssertFalse(msg.contains(text), msg)
        XCTAssertFalse(files().contains { $0.hasSuffix(".mp3") })
        // Retry works once credits are back.
        _ = try await s.prepare(chunk: 0)
        XCTAssertEqual(s.statuses[0], .ready)
    }

    func testNonAudioRepliesAreRejected() async throws {
        let stub = SpeechStub()
        stub.contentType = "text/html"
        let s = session(transport: stub)
        await s.open()
        do { _ = try await s.prepare(chunk: 0); XCTFail("expected failure") } catch {}
        guard case .failed(let msg) = s.statuses[0] else { return XCTFail() }
        XCTAssertTrue(msg.contains("text/html"), msg)
    }

    func testMissingKeyFailsWithAHint() async throws {
        let s = NarrationSession(item: item, body: body, folder: folder, settings: NarrationSettings(), pronunciations: [:],
                                 keys: InMemoryAPIKeyStore(key: nil), transport: SpeechStub(), transcriber: nil,
                                 durationOf: { _ in 5 }, retryDelays: [])
        do { _ = try await s.prepare(chunk: 0); XCTFail() } catch { XCTAssertEqual(error as? NarrationError, .missingKey) }
    }

    // MARK: Pacing

    /// Five paragraphs of 130 spoken words: chunk 0 is the 10-word fast start, chunk 1 the other 120 words of
    /// paragraph one, chunks 2 to 5 one paragraph each.
    private var pacingBody: String {
        (0..<5).map { p in (1...26).map { "Sentence number \(p * 26 + $0) is here." }.joined(separator: " ") }
            .joined(separator: "\n\n")
    }

    /// Answers `durationOf` from a queue (`nil`: the length could not be read), then with `fallback`.
    private final class Durations {
        var queue: [TimeInterval?]
        let fallback: TimeInterval
        init(_ queue: [TimeInterval?], fallback: TimeInterval = 60) { self.queue = queue; self.fallback = fallback }
        func next() -> TimeInterval? { queue.isEmpty ? fallback : queue.removeFirst() }
    }

    /// Holds a reply back until `open()`.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var opened = false
        private var waiter: CheckedContinuation<Void, Never>?
        func wait() async {
            await withCheckedContinuation { c in
                let go = lock.withLock { if opened { return true }; waiter = c; return false }
                if go { c.resume() }
            }
        }
        func open() {
            let c = lock.withLock { opened = true; defer { waiter = nil }; return waiter }
            c?.resume()
        }
    }

    private func pacingSession(_ stub: SpeechStub, _ durations: Durations) -> NarrationSession {
        NarrationSession(item: Item(type: .article, title: "", author: nil), body: pacingBody, folder: folder,
                         settings: NarrationSettings(), pronunciations: [:], keys: keys, transport: stub,
                         transcriber: nil, durationOf: { _ in durations.next() }, retryDelays: [0, 0, 0])
    }

    private func spokenCount(_ s: NarrationSession, _ i: Int) -> Int {
        s.script.words[s.script.chunks[i].words].filter { !$0.spoken.isEmpty }.count
    }

    func testPacingBodyHasTheExpectedChunks() {
        let s = pacingSession(SpeechStub(), Durations([]))
        XCTAssertEqual((0..<s.script.chunks.count).map { spokenCount(s, $0) }, [10, 120, 130, 130, 130, 130])
    }

    func testAChunkWhosePaceDriftsIsRetriedAndTheAttemptNearestTheMedianIsKept() async throws {
        let stub = SpeechStub()
        // Chunks 1 and 2 at 120 words a minute; chunk 3's three attempts at 195, 156 and 78 wpm, all more than 15% off.
        let durations = Durations([60, 65, 40, 50, 100])
        let s = pacingSession(stub, durations)
        await s.open()
        _ = try await s.prepare(chunk: 1)
        _ = try await s.prepare(chunk: 2)
        XCTAssertEqual(stub.requests.count, 2)

        stub.failures = [(200, "MP3:fast"), (200, "MP3:closest"), (200, "MP3:slow")]
        let p = try await s.prepare(chunk: 3)
        XCTAssertEqual(stub.requests.count, 5, "one request and two retries")
        XCTAssertEqual(p.duration, 50)
        XCTAssertEqual(String(decoding: try Data(contentsOf: p.file), as: UTF8.self), "MP3:closest")
        let saved = try manifest()["chunks"] as! [String: [String: Any]]
        XCTAssertEqual(saved[s.script.chunks[3].key]?["duration"] as? Double, 50)
        XCTAssertEqual(files().filter { $0.hasSuffix(".mp3") }.count, 3, "no leftover attempt files")
    }

    func testRetryingStopsOnceAnAttemptIsWithinFifteenPercent() async throws {
        let stub = SpeechStub()
        // 195 wpm, then 130 wpm against a 120 wpm median: 8% off, kept.
        let s = pacingSession(stub, Durations([60, 65, 40, 60]))
        await s.open()
        _ = try await s.prepare(chunk: 1)
        _ = try await s.prepare(chunk: 2)
        let p = try await s.prepare(chunk: 3)
        XCTAssertEqual(stub.requests.count, 4)
        XCTAssertEqual(p.duration, 60)
    }

    func testPaceIsNotCheckedWithOnlyOneReferenceChunk() async throws {
        let stub = SpeechStub()
        let s = pacingSession(stub, Durations([60, 20]))
        await s.open()
        _ = try await s.prepare(chunk: 1)
        let p = try await s.prepare(chunk: 2)
        XCTAssertEqual(stub.requests.count, 2, "no retries")
        XCTAssertEqual(p.duration, 20)
    }

    func testShortChunksCountAsReferences() async throws {
        let stub = SpeechStub()
        // Chunk 0 (10 words, 5 s) and chunk 1 (120 words, 60 s) give a median of 120 wpm; chunk 2 at 390 wpm is retried.
        let s = pacingSession(stub, Durations([5, 60, 20, 65]))
        await s.open()
        _ = try await s.prepare(chunk: 0)
        _ = try await s.prepare(chunk: 1)
        let p = try await s.prepare(chunk: 2)
        XCTAssertEqual(stub.requests.count, 4)
        XCTAssertEqual(p.duration, 65)
    }

    func testAnUnmeasurableRetryNeverReplacesAMeasuredAttempt() async throws {
        let stub = SpeechStub()
        // Chunk 3: 195 wpm, then a length that cannot be read, then 260 wpm. 195 wpm is nearest the 120 wpm median.
        let s = pacingSession(stub, Durations([60, 65, 40, nil, 30]))
        await s.open()
        _ = try await s.prepare(chunk: 1)
        _ = try await s.prepare(chunk: 2)
        stub.failures = [(200, "MP3:fast"), (200, "MP3:unknown"), (200, "MP3:slow")]
        let p = try await s.prepare(chunk: 3)
        XCTAssertEqual(stub.requests.count, 5)
        XCTAssertEqual(p.duration, 40)
        XCTAssertEqual(String(decoding: try Data(contentsOf: p.file), as: UTF8.self), "MP3:fast")
        let saved = try manifest()["chunks"] as! [String: [String: Any]]
        XCTAssertNil(saved[s.script.chunks[3].key]?["estimated"])
    }

    func testEstimatedLengthsAreNotReferences() async throws {
        let stub = SpeechStub()
        // Chunk 1's length cannot be read, so chunk 2 is the only reference when chunk 3 is made.
        let s = pacingSession(stub, Durations([nil, 65, 40]))
        await s.open()
        _ = try await s.prepare(chunk: 1)
        _ = try await s.prepare(chunk: 2)
        let p = try await s.prepare(chunk: 3)
        XCTAssertEqual(stub.requests.count, 3, "no retries")
        XCTAssertEqual(p.duration, 40)
        let saved = try manifest()["chunks"] as! [String: [String: Any]]
        XCTAssertEqual(saved[s.script.chunks[1].key]?["estimated"] as? Bool, true)
    }

    func testReferencesFinishedWhileAChunkIsBeingMadeCount() async throws {
        let stub = SpeechStub()
        let s = pacingSession(stub, Durations([60, 65, 40, 50, 100]))
        await s.open()
        let gate = Gate()
        let held = s.script.chunks[3].text
        stub.beforeReply = { input in if input == held { await gate.wait() } }
        let pending = Task { try await s.prepare(chunk: 3) }
        while stub.requests.isEmpty { await Task.yield() }
        // Chunk 3's request is out with no reference chunks yet; 1 and 2 finish before its reply arrives.
        _ = try await s.prepare(chunk: 1)
        _ = try await s.prepare(chunk: 2)
        gate.open()
        let p = try await pending.value
        XCTAssertEqual(stub.requests.count, 5, "chunk 3 is checked against chunks 1 and 2")
        XCTAssertEqual(p.duration, 50)
    }

    func testAFailedRetryKeepsTheBestAttemptSoFar() async throws {
        let stub = SpeechStub()
        let s = pacingSession(stub, Durations([60, 65, 40]))
        await s.open()
        _ = try await s.prepare(chunk: 1)
        _ = try await s.prepare(chunk: 2)
        stub.failures = [(200, "MP3:fast"), (400, #"{"error":"bad"}"#)]
        let p = try await s.prepare(chunk: 3)
        XCTAssertEqual(stub.requests.count, 4)
        XCTAssertEqual(s.statuses[3], .ready)
        XCTAssertEqual(p.duration, 40)
        XCTAssertEqual(String(decoding: try Data(contentsOf: p.file), as: UTF8.self), "MP3:fast")
    }

    // MARK: Timing

    func testAlignmentTimesEveryWordAndNeverGoesBackwards() async throws {
        let echo = EchoTranscriber()
        // Mishear one word, drop another, insert noise.
        echo.edit = { words in
            var w = words
            if w.count > 6 { w[3] = "wobble"; w.remove(at: 5); w.insert("um", at: 2) }
            return w
        }
        let s = session(transport: SpeechStub(), transcriber: echo, duration: 30)
        await s.open()
        let c = 1
        _ = try await s.prepare(chunk: c)
        await s.waitForAlignment()
        let starts = try XCTUnwrap(s.starts(chunk: c))
        XCTAssertEqual(starts.count, s.script.chunks[c].words.count)
        XCTAssertEqual(starts, starts.sorted(), "monotonic")
        XCTAssertEqual(starts[0], 0, accuracy: 0.001)
        // Exactly heard words land on their recognised times (0.5 s apart in the echo).
        let lastHeard = Double(s.script.words[s.script.chunks[c].words].filter { !$0.spoken.isEmpty }.count) * 0.5
        XCTAssertLessThan(starts.last!, lastHeard + 0.01)
        XCTAssertEqual((try manifest()["chunks"] as? [String: [String: Any]])?.values.first { ($0["aligned"] as? Bool) == true } != nil, true)
        XCTAssertGreaterThan(s.timingRevision, 0)
    }

    /// What a real chunk did: the recogniser missed the first part of the audio, and its first heard word ("search")
    /// also occurs early in the script. The early match must not stretch the opening words and squeeze the rest.
    func testAMissedStretchOfAudioDoesNotStretchOrSqueezeTheWords() async throws {
        let filler = (1...30).map { "Item \($0) needs full text search here." }.joined(separator: " ")   // 210 words
        let s = session(body: "Opening words about search engines. " + filler, transport: SpeechStub(), transcriber: nil)
        let c = s.script.chunks.firstIndex { s.script.words[$0.words].contains { $0.written == "Opening" } }!
        let words = Array(s.script.words[s.script.chunks[c].words])
        let truth = words.indices.map { Double($0) * 0.5 }
        let cut = words.count * 6 / 10
        // Heard: nothing before `cut`, then everything with its true time.
        let heard = (cut..<words.count).map { TimedWord(start: truth[$0], text: words[$0].spoken) }
        let starts = try XCTUnwrap(WordAligner.align(words, recognised: heard, duration: truth.last! + 0.5))
        XCTAssertEqual(starts, starts.sorted())
        // After the gap: on the heard times.
        for i in stride(from: cut + 2, to: words.count, by: 7) { XCTAssertEqual(starts[i], truth[i], accuracy: 0.6, "word \(i)") }
        // Inside the gap: spread over it, not crawling (word 5 is "search."; a wrong match would put it at the cut).
        let opening = words.firstIndex { $0.written == "search" }!
        XCTAssertLessThan(starts[opening], truth[cut] / 2)
        for i in stride(from: 1, to: cut, by: 9) { XCTAssertEqual(starts[i], truth[i], accuracy: truth[cut] * 0.35, "word \(i)") }
    }

    func testTimesFromAnOlderAlignerAreRedone() async throws {
        let s1 = session(transport: SpeechStub(), transcriber: EchoTranscriber(), duration: 30)
        await s1.open()
        _ = try await s1.prepare(chunk: 1)
        await s1.waitForAlignment()
        // Rewrite the saved chunk as version 1 with nonsense times.
        let url = folder.appendingPathComponent("manifest.json")
        var m = try JSONDecoder.narration.decode(NarrationManifest.self, from: Data(contentsOf: url))
        let key = s1.script.chunks[1].key
        m.chunks[key]!.alignVersion = nil
        m.chunks[key]!.starts = m.chunks[key]!.starts.map { _ in 29 }
        try JSONEncoder.narration.encode(m).write(to: url)

        let s2 = session(transport: SpeechStub(), transcriber: EchoTranscriber(), duration: 30)
        await s2.open()
        let p = try await s2.prepare(chunk: 1)
        XCTAssertEqual(p.starts.first, 0, "plays on the estimate meanwhile")
        await s2.waitForAlignment()
        let redone = try XCTUnwrap(s2.starts(chunk: 1))
        XCTAssertEqual(redone[1], 0.5, accuracy: 0.01)
        let saved = try JSONDecoder.narration.decode(NarrationManifest.self, from: Data(contentsOf: url)).chunks[key]!
        XCTAssertEqual(saved.alignVersion, WordAligner.version)
    }

    func testWithoutRecognitionTimesAreEstimatedOverTheChunk() async throws {
        let echo = EchoTranscriber()
        echo.error = TranscriptionError.notAuthorized
        let s = session(transport: SpeechStub(), transcriber: echo, duration: 12)
        await s.open()
        let p = try await s.prepare(chunk: 1)
        await s.waitForAlignment()
        XCTAssertEqual(p.starts.first, 0)
        XCTAssertEqual(p.starts, p.starts.sorted())
        XCTAssertLessThan(p.starts.last!, 12)
        XCTAssertEqual(s.starts(chunk: 1), p.starts, "the estimate stands")
        XCTAssertEqual(s.statuses[1], .ready, "audio never waits on alignment")
    }

    func testWordAtAndSeekAgree() async throws {
        let s = session(transport: SpeechStub(), transcriber: EchoTranscriber(), duration: 60)
        await s.open()
        let target = s.script.chunks[1].words.lowerBound + 4
        let (chunk, offset) = try await s.seek(toWord: target)
        await s.waitForAlignment()
        XCTAssertEqual(chunk.index, 1)
        let aligned = try await s.seek(toWord: target)
        XCTAssertEqual(s.wordAt(chunk: 1, time: aligned.offset + 0.01), target)
        XCTAssertEqual(s.wordAt(chunk: 1, time: 0), s.script.chunks[1].words.lowerBound)
        XCTAssertGreaterThanOrEqual(offset, 0)
    }

    func testSquareBracketsAreStrippedFromSpokenTextWithoutMovingHighlights() async throws {
        let md = """
        For example, in Chapter 6, the authors write:

        > \\[Belief in the power of productivity\\] suggests wages should have risen, combin\\[ing\\] tasks.
        """
        let stub = SpeechStub()
        let s = session(body: md, transport: stub)
        await s.open()
        try await prepareAll(s)
        let spoken = stub.inputs.joined(separator: "\n\n")
        XCTAssertFalse(spoken.contains("["), spoken)
        XCTAssertFalse(spoken.contains("]"), spoken)
        XCTAssertTrue(spoken.contains("Belief in the power of productivity suggests wages should have risen, combining tasks."), spoken)

        // The displayed words and highlight ranges still include the literal brackets on screen.
        let blocks = ArticleBlocks.blocks(for: md, title: item.title)
        let bracketed = try XCTUnwrap(s.script.words.first { $0.written == "[Belief" })
        XCTAssertEqual(bracketed.spoken, "Belief")
        let loc = try XCTUnwrap(bracketed.location)
        let plain = Array(ArticleBlocks.plainText(blocks[loc.block].inlineMarkdown!))
        XCTAssertEqual(String(plain[loc.range]), "[Belief")
    }

    func testBookChapterNarrationBuildsScriptFromOneChapterOnly() async throws {
        let booksDir = library.appendingPathComponent("books", isDirectory: true)
        let assetsDir = booksDir.appendingPathComponent("book-99", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let ch1 = BookChapter(title: "The Orchard", fileName: "01-the-orchard.md", wordCount: 6)
        let ch2 = BookChapter(title: "The Meadow", fileName: "02-the-meadow.md", wordCount: 6)
        let ch1Text = "The Orchard\n\nApples ripen slowly in autumn light."
        let ch2Text = "The Meadow\n\nWildflowers sway in the summer breeze."
        try ch1Text.write(to: assetsDir.appendingPathComponent(ch1.fileName), atomically: true, encoding: .utf8)
        try ch2Text.write(to: assetsDir.appendingPathComponent(ch2.fileName), atomically: true, encoding: .utf8)

        let bookURL = booksDir.appendingPathComponent("book-99.md")
        let chapterFolder = try XCTUnwrap(NarrationSession.folder(forBookChapter: ch1, itemFile: bookURL))
        XCTAssertEqual(chapterFolder.lastPathComponent, "01-the-orchard.narration")
        XCTAssertEqual(chapterFolder.deletingLastPathComponent().lastPathComponent, "book-99")

        let stub = SpeechStub()
        let s = NarrationSession(
            chapterTitle: ch1.title,
            chapterBody: ch1Text,
            folder: chapterFolder,
            settings: NarrationSettings(),
            pronunciations: [:],
            keys: keys,
            transport: stub,
            transcriber: nil,
            durationOf: { _ in 5 },
            retryDelays: [0]
        )
        await s.open()
        try await prepareAll(s)

        let spoken = stub.inputs.joined(separator: "\n\n")
        XCTAssertTrue(spoken.hasPrefix("The Orchard."), spoken)
        XCTAssertTrue(spoken.contains("Apples ripen slowly in autumn light."), spoken)
        XCTAssertFalse(spoken.contains("The Meadow"), spoken)
        XCTAssertFalse(spoken.contains("Wildflowers"), spoken)

        // Word locations match ArticleBlocks.blocks(for: chapterBody, title: chapterTitle) used by BookReaderView.
        let blocks = ArticleBlocks.blocks(for: ch1Text, title: ch1.title)
        let apple = try XCTUnwrap(s.script.words.first { $0.written == "Apples" })
        let loc = try XCTUnwrap(apple.location)
        let plain = Array(ArticleBlocks.plainText(blocks[loc.block].inlineMarkdown!))
        XCTAssertEqual(String(plain[loc.range]), "Apples")
    }

    func testStoppingChapterNarrationWhileOpeningCancelsPlaybackAndSpeechRequests() async throws {
        let controller = BookChapterNarrationController()
        let stub = SpeechStub()
        let chapterFolder = library.appendingPathComponent("01-opening.narration", isDirectory: true)

        controller.startOrToggle(
            makeSession: {
                NarrationSession(
                    chapterTitle: "Opening",
                    chapterBody: "Opening\n\nFirst sentence of the chapter.",
                    folder: chapterFolder,
                    settings: NarrationSettings(),
                    pronunciations: [:],
                    keys: self.keys,
                    transport: stub,
                    transcriber: nil,
                    durationOf: { _ in 5 },
                    retryDelays: [0]
                )
            },
            title: "Book: Opening"
        )
        let startedPlayer = try XCTUnwrap(controller.player)
        // Immediately leave the chapter before `session.open()` finishes.
        controller.stop()
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertNil(controller.player)
        XCTAssertEqual(startedPlayer.state, .idle)
        XCTAssertTrue(stub.requests.isEmpty)
    }
}
