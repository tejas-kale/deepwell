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

    func testGeminiKeyStoreAndMasking() {
        let store = DeepwellKeys.gemini(accessGroup: "TEAM.com.tejaskale.deepwell")
        XCTAssertEqual(store.service, DeepwellKeys.geminiService)
        XCTAssertEqual(store.scope, .synced(accessGroup: "TEAM.com.tejaskale.deepwell"))
        XCTAssertEqual(DeepwellKeys.mask("AIzaSyD1234567890abcd"), "AIza…abcd")
    }
}
