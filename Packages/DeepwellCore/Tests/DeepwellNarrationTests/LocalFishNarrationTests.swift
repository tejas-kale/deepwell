import XCTest
import DeepwellModel
import DeepwellTagging
import DeepwellTranscription
@testable import DeepwellNarration

@MainActor
final class LocalFishNarrationTests: XCTestCase {
    var library: URL!
    var itemFile: URL!

    override func setUp() async throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent("local-fish-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        itemFile = library.appendingPathComponent("2026-12-20-essay-abcd1234.md")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: library)
    }

    private var folder: URL { NarrationSession.folder(forItemFile: itemFile) }

    private let item = Item(type: .article, title: "On Wells", author: "Ada Lovelace")

    private let body = """
    # Digging deep

    The well was old. It had been dug by hand in 1890.

    > Water finds its level.
    """

    // MARK: - Slice 1: Golden-set artefacts and manifest persistence

    func testWriteCompletedLocalNarrationCreatesAudioManifestAndFourGoldenSetFiles() throws {
        let script = NarrationScript.build(
            item: item,
            body: body,
            pronunciations: [:],
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice
        )
        XCTAssertEqual(script.chunks.count, 1, "local Fish narration should produce a single stitched chunk")

        let sourceText = script.plainText
        let annotatedText = "[calm] " + sourceText
        let payload = LocalWorkerAnnotationPayload(
            sourceText: sourceText,
            annotatedText: annotatedText,
            annotatorModel: "gemini-2.5-flash",
            promptVersion: "v1",
            fishSettings: ["tempo": .number(1.25), "temperature": .number(0.7)],
            fallbackParagraphs: []
        )

        let audioBytes = Data("FAKE-M4A-AUDIO".utf8)
        let createdAt = Date(timeIntervalSince1970: 1_766_188_800)

        try LocalNarrationStore.writeCompleted(
            script: script,
            audioData: audioBytes,
            fileExtension: "m4a",
            duration: 42.5,
            estimatedDuration: false,
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice,
            annotation: payload,
            to: folder,
            createdAt: createdAt
        )

        let files = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        XCTAssertTrue(files.contains("manifest.json"))
        XCTAssertTrue(files.contains(LocalNarrationArtefacts.sourceText))
        XCTAssertTrue(files.contains(LocalNarrationArtefacts.geminiAnnotatedText))
        XCTAssertTrue(files.contains(LocalNarrationArtefacts.editableAnnotatedText))
        XCTAssertTrue(files.contains(LocalNarrationArtefacts.metadataJSON))

        let audioFile = try XCTUnwrap(files.first { $0.hasSuffix(".m4a") })
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(audioFile)), audioBytes)

        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent(LocalNarrationArtefacts.sourceText), encoding: .utf8),
            sourceText
        )
        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent(LocalNarrationArtefacts.geminiAnnotatedText), encoding: .utf8),
            annotatedText
        )
        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent(LocalNarrationArtefacts.editableAnnotatedText), encoding: .utf8),
            annotatedText
        )

        let metaData = try Data(contentsOf: folder.appendingPathComponent(LocalNarrationArtefacts.metadataJSON))
        let meta = try JSONDecoder.narration.decode(LocalNarrationMetadata.self, from: metaData)
        XCTAssertEqual(meta.annotatorModel, "gemini-2.5-flash")
        XCTAssertEqual(meta.promptVersion, "v1")
        XCTAssertEqual(meta.fishModel, LocalFishNarration.defaultModel)
        XCTAssertEqual(meta.fishSettings["tempo"], .number(1.25))
        XCTAssertEqual(meta.createdAt, createdAt)
        XCTAssertEqual(meta.preservedEditedAnnotations, false)

        let manifestData = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder.narration.decode(NarrationManifest.self, from: manifestData)
        XCTAssertEqual(manifest.model, LocalFishNarration.defaultModel)
        XCTAssertEqual(manifest.voice, LocalFishNarration.defaultVoice)
        let chunkRec = try XCTUnwrap(manifest.chunks[script.chunks[0].key])
        XCTAssertEqual(chunkRec.file, audioFile)
        XCTAssertEqual(chunkRec.duration, 42.5, accuracy: 0.001)
        XCTAssertEqual(chunkRec.starts.count, script.words.count)
    }

    func testRerunPreservesHumanEditsInEditableAnnotationFile() throws {
        let script = NarrationScript.build(
            item: item,
            body: body,
            pronunciations: [:],
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice
        )
        let sourceText = script.plainText
        let firstPayload = LocalWorkerAnnotationPayload(
            sourceText: sourceText,
            annotatedText: "[calm] " + sourceText,
            annotatorModel: "gemini-2.5-flash",
            promptVersion: "v1",
            fishSettings: [:],
            fallbackParagraphs: []
        )

        try LocalNarrationStore.writeCompleted(
            script: script,
            audioData: Data("M4A-1".utf8),
            fileExtension: "m4a",
            duration: 40,
            estimatedDuration: false,
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice,
            annotation: firstPayload,
            to: folder
        )

        // Human edits the editable file.
        let humanEdited = "[warm][slow] " + sourceText
        let editableURL = folder.appendingPathComponent(LocalNarrationArtefacts.editableAnnotatedText)
        try Data(humanEdited.utf8).write(to: editableURL, options: .atomic)

        // Re-running local generation writes fresh Gemini output without clobbering human edits.
        let secondPayload = LocalWorkerAnnotationPayload(
            sourceText: sourceText,
            annotatedText: "[wry] " + sourceText,
            annotatorModel: "gemini-2.5-flash",
            promptVersion: "v2",
            fishSettings: [:],
            fallbackParagraphs: []
        )
        try LocalNarrationStore.writeCompleted(
            script: script,
            audioData: Data("M4A-2".utf8),
            fileExtension: "m4a",
            duration: 41,
            estimatedDuration: false,
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice,
            annotation: secondPayload,
            to: folder
        )

        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent(LocalNarrationArtefacts.geminiAnnotatedText), encoding: .utf8),
            "[wry] " + sourceText
        )
        XCTAssertEqual(
            try String(contentsOf: editableURL, encoding: .utf8),
            humanEdited,
            "human edits must not be silently overwritten on re-run"
        )
        let metaData = try Data(contentsOf: folder.appendingPathComponent(LocalNarrationArtefacts.metadataJSON))
        let meta = try JSONDecoder.narration.decode(LocalNarrationMetadata.self, from: metaData)
        XCTAssertEqual(meta.preservedEditedAnnotations, true)
    }

    // MARK: - Slice 2: Cross-device local Fish playback preference and orphan cleanup

    func testFreshSessionWithDifferentCloudModelPlaysLocalFishWithZeroCloudCalls() async throws {
        let localScript = NarrationScript.build(
            item: item,
            body: body,
            pronunciations: [:],
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice
        )
        let payload = LocalWorkerAnnotationPayload(
            sourceText: localScript.plainText,
            annotatedText: "[calm] " + localScript.plainText,
            annotatorModel: "gemini-2.5-flash",
            promptVersion: "v1"
        )
        try LocalNarrationStore.writeCompleted(
            script: localScript,
            audioData: Data("MP3:local-fish-audio".utf8),
            fileExtension: "m4a",
            duration: 30,
            estimatedDuration: false,
            annotation: payload,
            to: folder
        )

        // Simulate an iPhone configured for Gemini cloud TTS with no API key (or a stubbed transport).
        let cloudStub = SpeechStub()
        let phoneSettings = NarrationSettings(model: "gemini-3.8-flash-tts", voice: "Kore")
        let session = NarrationSession(
            item: item,
            body: body,
            folder: folder,
            settings: phoneSettings,
            pronunciations: [:],
            keys: InMemoryAPIKeyStore(key: nil),
            transport: cloudStub,
            transcriber: nil,
            durationOf: { _ in 30 },
            retryDelays: [0]
        )

        await session.open()

        XCTAssertTrue(session.isUsingLocalNarration)
        XCTAssertEqual(session.activeModel, LocalFishNarration.defaultModel)
        XCTAssertEqual(session.statuses, [.ready])
        XCTAssertEqual(session.script.chunks.count, 1)

        let prepared = try await session.prepare(chunk: 0)
        XCTAssertEqual(prepared.file.pathExtension, "m4a")
        XCTAssertEqual(prepared.duration, 30, accuracy: 0.001)
        XCTAssertEqual(cloudStub.requests.count, 0, "must never call OpenRouter or Google AI Studio when local Fish narration is ready")

        // Saving listening position must keep the local Fish model in manifest.json.
        session.setPosition(word: 3)
        let manifestData = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder.narration.decode(NarrationManifest.self, from: manifestData)
        XCTAssertEqual(manifest.model, LocalFishNarration.defaultModel)
        XCTAssertEqual(manifest.position?.word, 3)
    }

    func testOpeningSessionPreservesGoldenSetFilesWhilePruningOrphanAudio() async throws {
        let localScript = NarrationScript.build(
            item: item,
            body: body,
            pronunciations: [:],
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice
        )
        let payload = LocalWorkerAnnotationPayload(
            sourceText: localScript.plainText,
            annotatedText: "[calm] " + localScript.plainText,
            annotatorModel: "gemini-2.5-flash",
            promptVersion: "v1"
        )
        try LocalNarrationStore.writeCompleted(
            script: localScript,
            audioData: Data("AUDIO".utf8),
            fileExtension: "m4a",
            duration: 30,
            estimatedDuration: false,
            annotation: payload,
            to: folder
        )

        // Drop orphaned audio files alongside the golden-set files.
        let orphanMP3 = folder.appendingPathComponent("stale-chunk.mp3")
        let orphanM4A = folder.appendingPathComponent("stale-chunk.m4a")
        try Data("OLD".utf8).write(to: orphanMP3)
        try Data("OLD".utf8).write(to: orphanM4A)

        let session = NarrationSession(
            item: item,
            body: body,
            folder: folder,
            settings: NarrationSettings(model: "microsoft/mai-voice-2-flash", voice: "en-US-Harper:MAI-Voice-2"),
            pronunciations: [:],
            keys: InMemoryAPIKeyStore(key: "sk-or-test"),
            transport: SpeechStub(),
            transcriber: nil,
            durationOf: { _ in 30 },
            retryDelays: [0]
        )

        await session.open()

        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        XCTAssertFalse(remaining.contains("stale-chunk.mp3"), "orphaned mp3 should be pruned")
        XCTAssertFalse(remaining.contains("stale-chunk.m4a"), "orphaned m4a should be pruned")
        for artefact in LocalNarrationArtefacts.fileNames {
            XCTAssertTrue(remaining.contains(artefact), "golden-set file \(artefact) must be preserved")
        }
    }

    func testLocalFishPlaceholderAudioIsRecognisedAsReadyWithoutCloudCalls() async throws {
        let localScript = NarrationScript.build(
            item: item,
            body: body,
            pronunciations: [:],
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice
        )
        let payload = LocalWorkerAnnotationPayload(
            sourceText: localScript.plainText,
            annotatedText: "[calm] " + localScript.plainText,
            annotatorModel: "gemini-2.5-flash",
            promptVersion: "v1"
        )
        try LocalNarrationStore.writeCompleted(
            script: localScript,
            audioData: Data("AUDIO".utf8),
            fileExtension: "m4a",
            duration: 30,
            estimatedDuration: false,
            annotation: payload,
            to: folder
        )

        // Replace real audio file with its iCloud placeholder (.file.m4a.icloud) to simulate an evicted file on iPhone.
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let audioName = try XCTUnwrap(files.first { $0.hasSuffix(".m4a") })
        let audioURL = folder.appendingPathComponent(audioName)
        try FileManager.default.removeItem(at: audioURL)
        let placeholderURL = folder.appendingPathComponent(".\(audioName).icloud")
        try Data("placeholder".utf8).write(to: placeholderURL)

        let cloudStub = SpeechStub()
        let session = NarrationSession(
            item: item,
            body: body,
            folder: folder,
            settings: NarrationSettings(model: "gemini-3.8-flash-tts", voice: "Kore"),
            pronunciations: [:],
            keys: InMemoryAPIKeyStore(key: "AIza-test"),
            transport: cloudStub,
            transcriber: nil,
            durationOf: { _ in 30 },
            retryDelays: [0]
        )

        await session.open()

        XCTAssertTrue(session.isUsingLocalNarration)
        XCTAssertEqual(session.statuses, [.ready])
        XCTAssertTrue(FileManager.default.fileExists(atPath: placeholderURL.path), "placeholder must not be pruned")
        XCTAssertEqual(cloudStub.requests.count, 0)
    }

    // MARK: - Slice 3: Local Fish worker client and sequential FIFO queue

    func testQueueExecutesMultipleItemsStrictlySequentiallyAndWritesOutputs() async throws {
        let stub = LocalWorkerStub()
        let folder1 = library.appendingPathComponent("first.narration")
        let folder2 = library.appendingPathComponent("second.narration")

        let item1 = Item(id: "item-1", type: .article, title: "First Essay")
        let item2 = Item(id: "item-2", type: .article, title: "Second Essay")

        let req1 = LocalNarrationJobRequest.article(item: item1, body: "First paragraph.\n\nSecond paragraph.", folder: folder1, pronunciations: [:])
        let req2 = LocalNarrationJobRequest.article(item: item2, body: "Another essay body.", folder: folder2, pronunciations: [:])

        var observedStates: [LocalNarrationJobState] = []
        let queue = LocalNarrationQueue(
            baseURLProvider: { URL(string: "http://127.0.0.1:8765")! },
            transport: stub,
            pollInterval: 0.005,
            durationOf: { _ in 18.0 },
            onStateChange: { item in
                if item.itemID == "item-1" { observedStates.append(item.state) }
            }
        )

        queue.enqueue([req1, req2])
        await queue.waitUntilIdle()

        XCTAssertEqual(stub.submittedItemIDs, ["item-1", "item-2"], "must execute in FIFO order")
        XCTAssertEqual(stub.maxConcurrentJobs, 1, "must never run two worker jobs concurrently")
        XCTAssertTrue(observedStates.contains(.annotating))
        XCTAssertTrue(observedStates.contains(.rendering(completed: 1, total: 2)))
        XCTAssertTrue(observedStates.contains(.encoding))
        XCTAssertEqual(observedStates.last, .done)

        for f in [folder1, folder2] {
            let names = Set(try FileManager.default.contentsOfDirectory(atPath: f.path))
            XCTAssertTrue(names.contains("manifest.json"))
            XCTAssertTrue(names.contains { $0.hasSuffix(".m4a") })
            for artefact in LocalNarrationArtefacts.fileNames {
                XCTAssertTrue(names.contains(artefact), "missing \(artefact) in \(f.lastPathComponent)")
            }
        }

        // End-to-end check: open the generated folder in a fresh cloud-configured NarrationSession.
        let cloudStub = SpeechStub()
        let session = NarrationSession(
            item: item1,
            body: "First paragraph.\n\nSecond paragraph.",
            folder: folder1,
            settings: NarrationSettings(model: "gemini-3.8-flash-tts", voice: "Kore"),
            pronunciations: [:],
            keys: InMemoryAPIKeyStore(key: nil),
            transport: cloudStub,
            transcriber: nil,
            durationOf: { _ in 18.0 }
        )
        await session.open()
        XCTAssertTrue(session.isUsingLocalNarration)
        XCTAssertEqual(session.statuses, [.ready])
        _ = try await session.prepare(chunk: 0)
        XCTAssertEqual(cloudStub.requests.count, 0)
    }

    func testFailedWorkerResponseRecordsReadableErrorAndContinuesQueue() async throws {
        let stub = LocalWorkerStub()
        stub.failItemIDs["item-fail"] = "MLX ran out of memory"

        let folder1 = library.appendingPathComponent("fail.narration")
        let folder2 = library.appendingPathComponent("ok.narration")
        let req1 = LocalNarrationJobRequest.article(
            item: Item(id: "item-fail", type: .article, title: "Failing Article"),
            body: "Some text.",
            folder: folder1,
            pronunciations: [:]
        )
        let req2 = LocalNarrationJobRequest.article(
            item: Item(id: "item-ok", type: .article, title: "Succeeding Article"),
            body: "Other text.",
            folder: folder2,
            pronunciations: [:]
        )

        let queue = LocalNarrationQueue(
            baseURLProvider: { URL(string: "http://127.0.0.1:8765")! },
            transport: stub,
            pollInterval: 0.005,
            durationOf: { _ in 12.0 }
        )

        queue.enqueue([req1, req2])
        await queue.waitUntilIdle()

        XCTAssertEqual(stub.submittedItemIDs, ["item-fail", "item-ok"])
        let failed = try XCTUnwrap(queue.items.first { $0.itemID == "item-fail" })
        if case .failed(let msg) = failed.state {
            XCTAssertTrue(msg.contains("MLX ran out of memory"), msg)
        } else {
            XCTFail("expected failed state, got \(failed.state)")
        }

        let succeeded = try XCTUnwrap(queue.items.first { $0.itemID == "item-ok" })
        XCTAssertEqual(succeeded.state, .done)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder2.appendingPathComponent("manifest.json").path))

        queue.clearFailed()
        XCTAssertEqual(queue.items.map(\.itemID), ["item-ok"])
    }

    func testUnreachableWorkerGivesActionableLaunchAgentMessage() async throws {
        let unreachable = UnreachableTransport()
        let folder1 = library.appendingPathComponent("unreachable.narration")
        let req = LocalNarrationJobRequest.article(
            item: Item(id: "item-1", type: .article, title: "Offline Check"),
            body: "Hello world.",
            folder: folder1,
            pronunciations: [:]
        )
        let queue = LocalNarrationQueue(
            baseURLProvider: { URL(string: "http://127.0.0.1:8765")! },
            transport: unreachable,
            pollInterval: 0.005
        )
        queue.enqueue([req])
        await queue.waitUntilIdle()

        let item = try XCTUnwrap(queue.items.first)
        if case .failed(let msg) = item.state {
            XCTAssertTrue(msg.localizedCaseInsensitiveContains("LaunchAgent"), msg)
            XCTAssertTrue(msg.contains("127.0.0.1:8765"), msg)
        } else {
            XCTFail("expected failed state, got \(item.state)")
        }
    }

    func testCancelPendingItemPreventsSubmission() async throws {
        let gate = AsyncGate()
        let stub = LocalWorkerStub()
        stub.beforeSubmit = { itemID in
            if itemID == "item-1" { await gate.wait() }
        }

        let req1 = LocalNarrationJobRequest.article(
            item: Item(id: "item-1", type: .article, title: "First"),
            body: "First body.",
            folder: library.appendingPathComponent("one.narration"),
            pronunciations: [:]
        )
        let req2 = LocalNarrationJobRequest.article(
            item: Item(id: "item-2", type: .article, title: "Second"),
            body: "Second body.",
            folder: library.appendingPathComponent("two.narration"),
            pronunciations: [:]
        )

        let queue = LocalNarrationQueue(
            baseURLProvider: { URL(string: "http://127.0.0.1:8765")! },
            transport: stub,
            pollInterval: 0.005,
            durationOf: { _ in 10.0 }
        )

        queue.enqueue([req1, req2])
        // Cancel the second item while the first is still running.
        queue.cancel(id: req2.id)
        await gate.open()
        await queue.waitUntilIdle()

        XCTAssertEqual(stub.submittedItemIDs, ["item-1"])
        XCTAssertFalse(queue.items.contains { $0.itemID == "item-2" })
    }

    func testHealthCheckParsesWorkerReadiness() async throws {
        let stub = LocalWorkerStub()
        let queue = LocalNarrationQueue(
            baseURLProvider: { URL(string: "http://127.0.0.1:8765")! },
            transport: stub
        )
        let result = await queue.checkHealth()
        switch result {
        case .success(let health):
            XCTAssertTrue(health.ready)
            XCTAssertEqual(health.modelID, "mlx-community/fish-audio-drama-3-4bit")
            XCTAssertTrue(health.mlxAudioAvailable)
            XCTAssertTrue(health.ffmpegAvailable)
            XCTAssertTrue(health.referenceClipReady)
        case .failure(let error):
            XCTFail("unexpected error: \(error)")
        }
    }

    func testClearNarrationRemovesAudioManifestAndGoldenSetFiles() throws {
        let script = NarrationScript.build(
            item: item,
            body: body,
            pronunciations: [:],
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice
        )
        let payload = LocalWorkerAnnotationPayload(
            sourceText: script.plainText,
            annotatedText: "[calm] " + script.plainText,
            annotatorModel: "gemini-2.5-flash",
            promptVersion: "v1"
        )
        try LocalNarrationStore.writeCompleted(
            script: script,
            audioData: Data("AUDIO".utf8),
            fileExtension: "m4a",
            duration: 20,
            estimatedDuration: false,
            annotation: payload,
            to: folder
        )
        XCTAssertTrue(NarrationSession.hasLocalNarration(in: folder))

        try NarrationSession.clearNarration(in: folder)

        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(NarrationSession.hasLocalNarration(in: folder))
    }
}

// MARK: - Test doubles for Local Fish worker

private actor AsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        let list = waiters
        waiters.removeAll()
        for w in list { w.resume() }
    }
}

private final class UnreachableTransport: HTTPTransport, @unchecked Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.cannotConnectToHost)
    }
}

private final class LocalWorkerStub: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var nextJobNumber = 0
    private var jobs: [String: JobRecord] = [:]
    private var activeJobs = 0
    private var _maxConcurrentJobs = 0
    private var _submittedItemIDs: [String] = []

    var failItemIDs: [String: String] = [:]
    var beforeSubmit: (@Sendable (String) async -> Void)?

    struct JobRecord {
        let itemID: String
        let text: String
        var pollCount: Int
        let failMessage: String?
    }

    var maxConcurrentJobs: Int { lock.withLock { _maxConcurrentJobs } }
    var submittedItemIDs: [String] { lock.withLock { _submittedItemIDs } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let path = url.path
        let method = request.httpMethod ?? "GET"

        if method == "GET", path == "/health" {
            let body: [String: Any] = [
                "status": "ok",
                "ready": true,
                "model_id": "mlx-community/fish-audio-drama-3-4bit",
                "annotator_model_id": "gemini-2.5-flash",
                "mlx_audio_available": true,
                "ffmpeg_available": true,
                "reference_clip_ready": true,
                "busy": false,
            ]
            return try jsonResponse(url: url, code: 200, object: body)
        }

        if method == "POST", path == "/jobs" {
            let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let itemID = json["item_id"] as! String
            let text = json["text"] as! String

            if let beforeSubmit { await beforeSubmit(itemID) }

            let jobID: String = lock.withLock {
                nextJobNumber += 1
                let id = "job-\(nextJobNumber)"
                _submittedItemIDs.append(itemID)
                activeJobs += 1
                _maxConcurrentJobs = max(_maxConcurrentJobs, activeJobs)
                jobs[id] = JobRecord(itemID: itemID, text: text, pollCount: 0, failMessage: failItemIDs[itemID])
                return id
            }
            return try jsonResponse(url: url, code: 202, object: ["job_id": jobID, "status": "queued"])
        }

        if method == "GET", path.hasPrefix("/jobs/"), path.hasSuffix("/audio") {
            let jobID = String(path.dropFirst("/jobs/".count).dropLast("/audio".count))
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "audio/mp4"])!
            return (Data("M4A-AUDIO-\(jobID)".utf8), resp)
        }

        if method == "GET", path.hasPrefix("/jobs/") {
            let jobID = String(path.dropFirst("/jobs/".count))
            let payload: [String: Any] = lock.withLock {
                guard var rec = jobs[jobID] else { return ["status": "failed", "error": "unknown job"] }
                rec.pollCount += 1
                jobs[jobID] = rec
                if let err = rec.failMessage {
                    activeJobs = max(0, activeJobs - 1)
                    return ["job_id": jobID, "status": "failed", "error": err]
                }
                switch rec.pollCount {
                case 1:
                    return ["job_id": jobID, "status": "annotating", "completed_paragraphs": 0, "total_paragraphs": 2]
                case 2:
                    return ["job_id": jobID, "status": "rendering", "completed_paragraphs": 1, "total_paragraphs": 2]
                case 3:
                    return ["job_id": jobID, "status": "encoding", "completed_paragraphs": 2, "total_paragraphs": 2]
                default:
                    activeJobs = max(0, activeJobs - 1)
                    return [
                        "job_id": jobID,
                        "status": "completed",
                        "completed_paragraphs": 2,
                        "total_paragraphs": 2,
                        "audio_url": "/jobs/\(jobID)/audio",
                        "audio_format": "m4a",
                        "annotation": [
                            "source_text": rec.text,
                            "annotated_text": "[calm] " + rec.text,
                            "annotator_model": "gemini-2.5-flash",
                            "prompt_version": "v1",
                            "fish_settings": ["tempo": 1.25],
                            "fallback_paragraphs": [],
                        ],
                    ]
                }
            }
            return try jsonResponse(url: url, code: 200, object: payload)
        }

        return try jsonResponse(url: url, code: 404, object: ["error": "not found"])
    }

    private func jsonResponse(url: URL, code: Int, object: [String: Any]) throws -> (Data, HTTPURLResponse) {
        let data = try JSONSerialization.data(withJSONObject: object)
        let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        return (data, resp)
    }
}
