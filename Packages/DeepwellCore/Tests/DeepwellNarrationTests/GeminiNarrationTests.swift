import XCTest
import DeepwellModel
import DeepwellTagging
@testable import DeepwellNarration

private final class GeminiSpeechStub: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _urls: [URL] = []
    private var _headers: [[String: String]] = []
    private var _bodies: [[String: Any]] = []
    var failures: [(Int, String)] = []
    var responseMimeType = "audio/wav"
    var responseAudio = Data("RIFF\u{24}\0\0\0WAVEfmt ".utf8)

    var urls: [URL] { lock.withLock { _urls } }
    var headers: [[String: String]] { lock.withLock { _headers } }
    var bodies: [[String: Any]] { lock.withLock { _bodies } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let (code, data): (Int, Data) = lock.withLock {
            _urls.append(request.url!)
            _headers.append(request.allHTTPHeaderFields ?? [:])
            _bodies.append(json)
            if !failures.isEmpty {
                let (s, errBody) = failures.removeFirst()
                return (s, Data(errBody.utf8))
            }
            let payload: [String: Any] = [
                "candidates": [[
                    "content": [
                        "parts": [[
                            "inlineData": [
                                "mimeType": responseMimeType,
                                "data": responseAudio.base64EncodedString(),
                            ]
                        ]]
                    ]
                ]]
            ]
            return (200, try! JSONSerialization.data(withJSONObject: payload))
        }
        return (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                                      headerFields: ["Content-Type": "application/json"])!)
    }
}

@MainActor
final class GeminiNarrationTests: XCTestCase {
    var library: URL!
    var itemFile: URL!
    let keys = InMemoryAPIKeyStore(key: "AIzaSySecretKey123456")
    let item = Item(type: .article, title: "On Wells", author: "Ada Lovelace")
    let body = "The well was old. It had been dug by hand in 1890."

    override func setUp() async throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent("gemini-narration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        itemFile = library.appendingPathComponent("2026-12-04-wells-abcd1234.md")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: library) }

    private var folder: URL { NarrationSession.folder(forItemFile: itemFile) }

    func testGeminiModelsAndPrebuiltVoicesAreRegistered() {
        let flash = NarrationSettings(model: "gemini-3.8-flash-tts")
        let lite = NarrationSettings(model: "gemini-3.8-flash-lite-tts")
        let openRouter = NarrationSettings(model: "microsoft/mai-voice-2-flash")

        XCTAssertEqual(flash.provider, .gemini)
        XCTAssertEqual(lite.provider, .gemini)
        XCTAssertEqual(openRouter.provider, .openRouter)
        XCTAssertEqual(flash.voice, "Kore")
        XCTAssertEqual(lite.voice, "Kore")
        XCTAssertEqual(NarrationSettings.geminiVoices.count, 30)
        XCTAssertTrue(NarrationSettings.voicesByModel.contains { $0.model == "gemini-3.8-flash-tts" })
        XCTAssertTrue(NarrationSettings.voicesByModel.contains { $0.model == "gemini-3.8-flash-lite-tts" })
    }

    func testGeminiFlashRequestShapeSavesWAVAndCleansOrphans() async throws {
        let stub = GeminiSpeechStub()
        let settings = NarrationSettings(model: "gemini-3.8-flash-tts", voice: "Aoede")
        let s = NarrationSession(item: item, body: body, folder: folder, settings: settings, pronunciations: [:],
                                 keys: keys, transport: stub, transcriber: nil, durationOf: { _ in 4 }, retryDelays: [0])
        await s.open()
        let chunk = try await s.prepare(chunk: 0)

        XCTAssertEqual(stub.urls.count, 1)
        XCTAssertEqual(stub.urls[0].absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash-tts:generateContent")
        XCTAssertEqual(stub.headers[0]["x-goog-api-key"], "AIzaSySecretKey123456")
        XCTAssertNil(stub.headers[0]["Authorization"])

        let req = stub.bodies[0]
        let contents = req["contents"] as? [[String: Any]]
        let parts = contents?.first?["parts"] as? [[String: Any]]
        XCTAssertEqual(parts?.first?["text"] as? String, s.script.chunks[0].text)

        let genConfig = req["generationConfig"] as? [String: Any]
        XCTAssertEqual(genConfig?["responseModalities"] as? [String], ["AUDIO"])
        let speechConfig = genConfig?["speechConfig"] as? [String: Any]
        let voiceConfig = speechConfig?["voiceConfig"] as? [String: Any]
        let prebuilt = voiceConfig?["prebuiltVoiceConfig"] as? [String: Any]
        XCTAssertEqual(prebuilt?["voiceName"] as? String, "Aoede")

        XCTAssertEqual(chunk.file.pathExtension, "wav")
        XCTAssertEqual(try Data(contentsOf: chunk.file), stub.responseAudio)

        // Switching voices cleans up orphaned .wav files on open().
        let other = NarrationSession(item: item, body: body, folder: folder,
                                     settings: NarrationSettings(model: "gemini-3.8-flash-tts", voice: "Charon"),
                                     pronunciations: [:], keys: keys, transport: stub, transcriber: nil,
                                     durationOf: { _ in 4 }, retryDelays: [0])
        await other.open()
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        XCTAssertFalse(remaining.contains { $0.hasSuffix(".wav") })
    }

    func testGeminiFlashLiteWrapsRawL16PCMInWAVHeader() async throws {
        let stub = GeminiSpeechStub()
        let rawPCM = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06])
        stub.responseMimeType = "audio/L16;codec=pcm;rate=24000"
        stub.responseAudio = rawPCM

        let settings = NarrationSettings(model: "gemini-3.8-flash-lite-tts", voice: "Puck")
        let s = NarrationSession(item: item, body: body, folder: folder, settings: settings, pronunciations: [:],
                                 keys: keys, transport: stub, transcriber: nil, durationOf: { _ in 4 }, retryDelays: [0])
        await s.open()
        let chunk = try await s.prepare(chunk: 0)

        XCTAssertEqual(stub.urls[0].absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash-lite-tts:generateContent")
        XCTAssertEqual(chunk.file.pathExtension, "wav")
        let saved = try Data(contentsOf: chunk.file)
        XCTAssertEqual(saved.count, 44 + rawPCM.count)
        XCTAssertEqual(saved.prefix(4), Data("RIFF".utf8))
        XCTAssertEqual(saved.subdata(in: 8..<12), Data("WAVE".utf8))
        XCTAssertEqual(saved.suffix(rawPCM.count), rawPCM)
    }

    func testGeminiRetriesTransientErrorsAndRedactsFailures() async throws {
        let stub = GeminiSpeechStub()
        stub.failures = [(429, #"{"error":{"code":429,"message":"quota"}}"#)]
        let settings = NarrationSettings(model: "gemini-3.8-flash-tts", voice: "Kore")
        let s = NarrationSession(item: item, body: body, folder: folder, settings: settings, pronunciations: [:],
                                 keys: keys, transport: stub, transcriber: nil, durationOf: { _ in 4 }, retryDelays: [0])
        await s.open()
        _ = try await s.prepare(chunk: 0)
        XCTAssertEqual(stub.urls.count, 2)

        // 400 is not retried and never leaks the API key or request text.
        let text = s.script.chunks[1].text
        stub.failures = [(400, #"{"error":{"code":400,"message":"bad input for AIzaSySecretKey123456: \#(text)"}}"#)]
        do { _ = try await s.prepare(chunk: 1); XCTFail("expected 400 failure") } catch {}
        guard case .failed(let msg) = s.statuses[1] else { return XCTFail("\(s.statuses[1])") }
        XCTAssertTrue(msg.hasPrefix("Gemini error 400"), msg)
        XCTAssertFalse(msg.contains("AIzaSySecretKey123456"), msg)
        XCTAssertFalse(msg.contains(text), msg)
    }

    func testGeminiRequestSendsUserRoleAndStyleWithoutChangingTheText() async throws {
        let stub = GeminiSpeechStub()
        let settings = NarrationSettings(model: "gemini-3.8-flash-tts", voice: "Kore")
        let s = NarrationSession(item: item, body: body, folder: folder, settings: settings, pronunciations: [:],
                                 keys: keys, transport: stub, transcriber: nil, durationOf: { _ in 4 }, retryDelays: [0])
        await s.open()
        _ = try await s.prepare(chunk: 0)

        let content = (stub.bodies[0]["contents"] as? [[String: Any]])?.first
        XCTAssertEqual(content?["role"] as? String, "user")
        let part = (content?["parts"] as? [[String: Any]])?.first
        XCTAssertEqual(part?["text"] as? String, s.script.chunks[0].text, "the style is never read aloud")
        let style = (part?["speechMetadata"] as? [String: Any])?["style"] as? String
        XCTAssertEqual(style, SpeechClient.geminiStyle)
        XCTAssertFalse(style?.isEmpty ?? true)
        XCTAssertFalse(s.script.chunks[0].text.contains(SpeechClient.geminiStyle))
    }

    func testGeminiStyleIsPartOfTheChunkKeyAndOpenRouterKeysAreUnchanged() {
        let gemini = NarrationScript.build(item: item, body: body, pronunciations: [:], model: "gemini-3.8-flash-tts", voice: "Kore")
        let c = gemini.chunks[0]
        XCTAssertEqual(c.key, NarrationScript.digest("gemini-3.8-flash-tts", "Kore", c.text, SpeechClient.geminiStyle))

        let openRouter = NarrationScript.build(item: item, body: body, pronunciations: [:],
                                               model: "microsoft/mai-voice-2", voice: "en-US-Harper:MAI-Voice-2")
        let o = openRouter.chunks[0]
        XCTAssertEqual(o.key, NarrationScript.digest("microsoft/mai-voice-2", "en-US-Harper:MAI-Voice-2", o.text))
    }

    func testGeminiPacksLaterChunksLargerAndKeepsTheShortFirstChunk() {
        let para = (1...60).map { "Sentence number \($0) is here." }.joined(separator: " ")   // 300 words
        let long = Array(repeating: para, count: 3).joined(separator: "\n\n")
        func spoken(_ s: NarrationScript, _ c: ScriptChunk) -> Int { s.words[c.words].filter { !$0.spoken.isEmpty }.count }

        let gemini = NarrationScript.build(item: item, body: long, pronunciations: [:], model: "gemini-3.8-flash-lite-tts", voice: "Kore")
        let openRouter = NarrationScript.build(item: item, body: long, pronunciations: [:], model: "microsoft/mai-voice-2", voice: "v")

        XCTAssertLessThanOrEqual(gemini.words[gemini.chunks[0].words].count, NarrationScript.firstChunkWords + 6)
        XCTAssertEqual(gemini.chunks[0].words, openRouter.chunks[0].words, "same fast-start chunk for both providers")
        XCTAssertLessThan(gemini.chunks.count, openRouter.chunks.count)
        XCTAssertTrue(gemini.chunks.dropFirst().contains { spoken(gemini, $0) > 350 }, "later Gemini chunks pass the OpenRouter limit")
        for c in gemini.chunks {
            XCTAssertLessThanOrEqual(spoken(gemini, c), ChunkLimits.gemini.wordLimit)
            XCTAssertLessThanOrEqual(c.text.count, ChunkLimits.gemini.charLimit)
        }
        for c in openRouter.chunks {
            XCTAssertLessThanOrEqual(spoken(openRouter, c), 350)
            XCTAssertLessThanOrEqual(c.text.count, 1900)
        }
        for s in [gemini, openRouter] {
            XCTAssertEqual(s.chunks.first!.words.lowerBound, 0)
            XCTAssertEqual(s.chunks.last!.words.upperBound, s.words.count)
            for (a, b) in zip(s.chunks, s.chunks.dropFirst()) { XCTAssertEqual(a.words.upperBound, b.words.lowerBound) }
        }
    }

    func testALongOpeningSentenceDoesNotJoinTheGeminiFastStartChunk() {
        // About 2,500 characters: within Gemini's later limits, past OpenRouter's.
        let opening = (1...120).map { "word\($0)" }.joined(separator: " ") + " " + String(repeating: "x", count: 1500) + "."
        let titled = Item(type: .article, title: "Wells", author: nil)
        let gemini = NarrationScript.build(item: titled, body: opening, pronunciations: [:], model: "gemini-3.8-flash-tts", voice: "Kore")
        let openRouter = NarrationScript.build(item: titled, body: opening, pronunciations: [:], model: "microsoft/mai-voice-2", voice: "v")
        XCTAssertEqual(openRouter.chunks[0].text, "Wells.")
        XCTAssertEqual(gemini.chunks[0].words, openRouter.chunks[0].words)
    }

    func testGeminiOutOfCreditsIsReportedAsSuch() {
        let msg = NarrationError.api(.gemini, 402, "RESOURCE_EXHAUSTED").errorDescription ?? ""
        XCTAssertTrue(msg.contains("out of credits"), msg)
        XCTAssertTrue(msg.hasPrefix("Gemini"), msg)
        XCTAssertTrue(msg.contains("402"), msg)
        XCTAssertTrue((NarrationError.api(.openRouter, 402, "").errorDescription ?? "").contains("OpenRouter: out of credits"))
    }

    func testGeminiKeyStoreAndMasking() {
        let store = DeepwellKeys.gemini(accessGroup: "TEAM.com.tejaskale.deepwell")
        XCTAssertEqual(store.service, DeepwellKeys.geminiService)
        XCTAssertEqual(store.scope, .synced(accessGroup: "TEAM.com.tejaskale.deepwell"))
        XCTAssertEqual(DeepwellKeys.mask("AIzaSyD1234567890abcd"), "AIza…abcd")
    }
}
