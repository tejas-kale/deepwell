import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import DeepwellModel
import DeepwellTagging
@testable import DeepwellNarration

/// Image descriptions for local audio, tested through the in-process Gemma describer and pipeline seams.
@MainActor
final class ImageNarrationTests: XCTestCase {
    private var dir: URL!
    private var articleURL: URL { dir.appendingPathComponent("article.md") }
    private var folder: URL { dir.appendingPathComponent("article.narration") }
    private let item = Item(id: "item-1", type: .article, title: "Test Article")

    private static let chartText = "A chart here shows revenue grew fivefold. Anthropic leads at roughly two million per employee."

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("images-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    // MARK: Pipeline and in-process Gemma describer

    func testDescribesChartSkipsPhotoAndReusesSavedResults() async throws {
        let gemma = ImageGemmaStub(
            gates: [
                "people": Self.gateJSON("photo_human_or_animal", human: true),
                "chart": Self.gateJSON("chart"),
            ],
            narrations: ["chart": Self.narrationJSON(Self.chartText)]
        )
        let blocks = blocks("""
        Opening paragraph.

        ![](https://example.test/people.jpg)

        *With the team*

        Revenue climbed "fast".

        ![](https://example.test/chart.png)

        *Revenue per employee*
        """)

        let first = try await pipeline(gemma).prepareNarrations(for: blocks, folder: folder)
        XCTAssertEqual(first, ImageNarrationOutcome(narrations: ["https://example.test/chart.png": Self.chartText]))
        // 2 gate calls (people + chart) + 1 narration call (chart only).
        XCTAssertEqual(gemma.calls.count, 3)
        // Untrusted article text is encoded as quoted JSON separate from instructions.
        let narrationPrompt = try XCTUnwrap(gemma.calls.last?.prompt)
        XCTAssertTrue(narrationPrompt.contains(#""preceding_paragraph":"Revenue climbed \"fast\".""#), narrationPrompt)
        XCTAssertTrue(narrationPrompt.contains(#""caption":"Revenue per employee""#), narrationPrompt)

        let saved = try XCTUnwrap(ImageNarrationSidecar.load(from: folder))
        XCTAssertEqual(saved.entries["https://example.test/people.jpg"]?.shouldNarrate, false)
        XCTAssertEqual(saved.entries["https://example.test/chart.png"]?.narration, Self.chartText)

        let second = try await pipeline(gemma).prepareNarrations(for: blocks, folder: folder)
        XCTAssertEqual(second, first)
        XCTAssertEqual(gemma.calls.count, 3, "Saved results, including the skipped photo, are reused")
    }

    func testVisionGateSkipsPhotosDecorativeAndHumanCharts() async throws {
        let cases: [(String, Bool, Bool)] = [
            ("photo_human_or_animal", true, false),
            ("photo_other", false, false),
            ("decorative", false, false),
            ("chart", true, false),
            ("chart", false, true),
            ("diagram", false, true),
            ("screenshot", false, true),
        ]
        for (category, human, expectedNarrate) in cases {
            let gemma = ImageGemmaStub(
                gates: ["x": Self.gateJSON(category, human: human)],
                narrations: ["x": Self.narrationJSON(Self.chartText)]
            )
            gemma.nextImageName = "x"
            let describer = GemmaImageDescriber(engine: gemma)
            let result = try await describer.describe(imageData: Self.image(), precedingContext: "Context", caption: nil)
            XCTAssertEqual(result.gate.shouldNarrate, expectedNarrate, "category=\(category) human=\(human)")
            XCTAssertEqual(result.narration != nil, expectedNarrate)
            XCTAssertEqual(gemma.calls.count, expectedNarrate ? 2 : 1)
        }
    }

    func testFailedImageIsReportedNotSavedAndRetried() async throws {
        let gemma = ImageGemmaStub(
            gates: ["chart": Self.gateJSON("chart")],
            narrations: ["chart": Self.narrationJSON(Self.chartText)]
        )
        let blocks = blocks("""
        ![](https://example.test/chart.png)

        ![](https://example.test/broken.png)

        ![](https://example.test/broken.png)

        ![](file:///etc/hosts)
        """)

        let first = try await pipeline(gemma).prepareNarrations(for: blocks, folder: folder, imageBase: dir)
        XCTAssertEqual(first.narrations.count, 1)
        XCTAssertEqual(first.problem?.summary, "2 of 3 images couldn't be described")
        XCTAssertEqual(first.problem?.reasons.count, 2)
        XCTAssertTrue(first.problem?.detail.contains("Gemma 4 E2B inference failed") ?? false)
        XCTAssertEqual(ImageNarrationSidecar.load(from: folder)?.entries.count, 1)

        gemma.gates["broken"] = Self.gateJSON("chart")
        gemma.narrations["broken"] = Self.narrationJSON(Self.chartText)
        let second = try await pipeline(gemma).prepareNarrations(for: blocks, folder: folder, imageBase: dir)
        XCTAssertEqual(second.narrations.count, 2)
        XCTAssertEqual(second.problem?.failed, 1)
    }

    func testMissingModelFailsEveryImageAfterOneAttempt() async throws {
        let missingURL = dir.appendingPathComponent(GemmaModelStorage.modelFilename)
        let gemma = ImageGemmaStub(gates: [:], narrations: [:], error: GemmaError.modelMissing(missingURL))
        let outcome = try await pipeline(gemma).prepareNarrations(
            for: blocks("![](https://example.test/a.png)\n\n![](https://example.test/b.png)"), folder: folder)
        XCTAssertEqual(outcome.problem?.summary, "2 of 2 images couldn't be described")
        XCTAssertEqual(outcome.problem?.reasons.count, 1)
        XCTAssertTrue(outcome.problem?.detail.contains(GemmaModelStorage.modelFilename) ?? false)
        XCTAssertEqual(gemma.calls.count, 1)
        XCTAssertNil(ImageNarrationSidecar.load(from: folder))
    }

    func testFailedSaveCountsOnlyLostDescriptions() async throws {
        let gemma = ImageGemmaStub(
            gates: ["people": Self.gateJSON("photo_human_or_animal", human: true), "chart": Self.gateJSON("chart")],
            narrations: ["chart": Self.narrationJSON(Self.chartText)]
        )
        try Data("a file where the folder should be".utf8).write(to: folder)
        let outcome = try await pipeline(gemma).prepareNarrations(
            for: blocks("![](https://example.test/people.jpg)\n\n![](https://example.test/chart.png)"), folder: folder)
        XCTAssertEqual(outcome.narrations, [:])
        XCTAssertEqual(outcome.problem?.summary, "1 of 2 images couldn't be described")
        XCTAssertTrue(outcome.problem?.detail.contains("couldn't be saved") ?? false)
    }

    func testUnusableRepliesAreRejected() async throws {
        let badGates: [String] = [
            "not json",
            #"{"narration":"No category here. At all."}"#,
            Self.gateJSON("kitten"),
        ]
        for badGate in badGates {
            let gemma = ImageGemmaStub(gates: ["x": badGate], narrations: [:])
            gemma.nextImageName = "x"
            let describer = GemmaImageDescriber(engine: gemma)
            do {
                _ = try await describer.describe(imageData: Self.image(), precedingContext: "x", caption: nil)
                XCTFail("Expected rejection for gate: \(badGate)")
            } catch let ImageNarrationError.invalidReply(detail) {
                XCTAssertFalse(detail.isEmpty)
            }
        }

        let badNarrations: [String] = [
            "not json",
            Self.narrationJSON(""),
            Self.narrationJSON("Only one sentence."),
            Self.narrationJSON("One. Two. Three. Four. Five."),
            Self.narrationJSON("```code``` Two sentences here. And another."),
            Self.narrationJSON("# Heading here. And another."),
            Self.narrationJSON(String(repeating: "long ", count: 300) + "text. Another."),
        ]
        for badNarration in badNarrations {
            let gemma = ImageGemmaStub(gates: ["x": Self.gateJSON("chart")], narrations: ["x": badNarration])
            gemma.nextImageName = "x"
            let describer = GemmaImageDescriber(engine: gemma)
            do {
                _ = try await describer.describe(imageData: Self.image(), precedingContext: "x", caption: nil)
                XCTFail("Expected rejection for narration: \(badNarration)")
            } catch let ImageNarrationError.invalidReply(detail) {
                XCTAssertFalse(detail.isEmpty)
            }
        }
    }

    func testImagesAreEncodedAsScaledOpaquePNGs() throws {
        let png = try XCTUnwrap(GemmaImageDescriber.normalizedPNG(Self.image(width: 200, height: 100, type: .gif), maxPixels: 50))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
        XCTAssertEqual([image.width, image.height], [50, 25])
        // The source is fully transparent, so white shows that it was flattened.
        let pixels = try XCTUnwrap(image.dataProvider?.data as Data?)
        XCTAssertEqual(pixels.first, 255)
        XCTAssertNil(GemmaImageDescriber.normalizedPNG(Data("<svg/>".utf8)))
    }

    func testCancellationSavesFinishedImagesAndThrows() async throws {
        let gemma = ImageGemmaStub(
            gates: ["a": Self.gateJSON("chart"), "b": Self.gateJSON("chart")],
            narrations: ["a": Self.narrationJSON(Self.chartText), "b": Self.narrationJSON(Self.chartText)]
        )
        let pipeline = ImageNarrationPipeline(
            describer: GemmaImageDescriber(engine: gemma),
            imageLoader: { url in
                gemma.nextImageName = url.deletingPathExtension().lastPathComponent
                if url.lastPathComponent == "b.png" {
                    withUnsafeCurrentTask { $0?.cancel() }
                    throw URLError(.cancelled)
                }
                return Self.image()
            }
        )
        let blocks = blocks("a chart\n\n![](https://example.test/a.png)\n\n![](https://example.test/b.png)")
        let target = folder
        let task = Task { try await pipeline.prepareNarrations(for: blocks, folder: target) }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(ImageNarrationSidecar.load(from: folder)?.entries.count, 1)
    }

    // MARK: Queue

    func testAudioIsMadeAndQueueReportsPartlyFailedArticle() async throws {
        let worker = SynthesisWorkerStub()
        let gemma = ImageGemmaStub(
            gates: ["chart": Self.gateJSON("chart")],
            narrations: ["chart": Self.narrationJSON(Self.chartText)]
        )
        let queue = queue(worker: worker, gemma: gemma)
        queue.enqueueArticle(item: item, body: """
        The chart paragraph.

        ![](https://example.test/chart.png)

        Another paragraph.

        ![](https://example.test/broken.png)
        """, itemURL: articleURL, pronunciations: [:])
        await queue.waitUntilIdle()

        let entry = try XCTUnwrap(queue.items.first)
        XCTAssertEqual(entry.state, .done)
        XCTAssertEqual(entry.imageProblem?.summary, "1 of 2 images couldn't be described")
        XCTAssertEqual(queue.activityPresentation.footerText, "1 of 2 images couldn't be described")
        XCTAssertTrue(worker.spokenText.contains(Self.chartText), worker.spokenText)
        XCTAssertEqual(ImageNarrationSidecar.load(from: folder)?.spokenNarrations.count, 1)
    }

    func testAudioIsMadeWhenGemmaModelIsMissing() async throws {
        let worker = SynthesisWorkerStub()
        let missingURL = dir.appendingPathComponent(GemmaModelStorage.modelFilename)
        let engine = GemmaEngine(modelURL: { missingURL }, idleUnloadInterval: 0)
        let queue = LocalNarrationQueue(
            workerURLString: { "http://127.0.0.1:8765" },
            transport: worker,
            imageNarrationPipeline: ImageNarrationPipeline(
                describer: GemmaImageDescriber(engine: engine),
                imageLoader: { _ in Self.image() }
            ),
            quoteSpeakerResolver: GemmaQuoteSpeakerResolver(engine: engine),
            beforeSynthesis: { await engine.unload() },
            pollInterval: 0,
            durationOf: { _ in 1 }
        )
        queue.enqueueArticle(
            item: item,
            body: "Text.\n\n![](https://example.test/chart.png)\n\nAda said:\n\n> Hello.",
            itemURL: articleURL,
            pronunciations: [:]
        )
        await queue.waitUntilIdle()

        let entry = try XCTUnwrap(queue.items.first)
        XCTAssertEqual(entry.state, .done)
        XCTAssertEqual(entry.imageProblem?.summary, "1 of 1 image couldn't be described")
        XCTAssertTrue(entry.imageProblem?.detail.contains(GemmaModelStorage.modelFilename) ?? false)
        XCTAssertTrue(entry.speakerSummary?.contains(GemmaModelStorage.modelFilename) ?? false)
    }

    func testGemmaUnloadsBeforeFishAudioSynthesisStarts() async throws {
        let events = EventLog()
        let session = RecordingGemmaSession(
            events: events,
            gateReply: Self.gateJSON("chart"),
            narrationReply: Self.narrationJSON(Self.chartText)
        )
        let engine = GemmaEngine(idleUnloadInterval: 0) {
            events.append("gemma.load")
            return session
        }
        let worker = SynthesisWorkerStub(onJobSubmit: { events.append("fish.submit") })
        let queue = LocalNarrationQueue(
            workerURLString: { "http://127.0.0.1:8765" },
            transport: worker,
            imageNarrationPipeline: ImageNarrationPipeline(
                describer: GemmaImageDescriber(engine: engine),
                imageLoader: { _ in Self.image() }
            ),
            beforeSynthesis: { await engine.unload() },
            pollInterval: 0,
            durationOf: { _ in 1 }
        )
        queue.enqueueArticle(item: item, body: "Intro.\n\n![](https://example.test/chart.png)", itemURL: articleURL, pronunciations: [:])
        await queue.waitUntilIdle()

        let unloadIndex = try XCTUnwrap(events.list.firstIndex(of: "gemma.close"))
        let fishIndex = try XCTUnwrap(events.list.firstIndex(of: "fish.submit"))
        XCTAssertLessThan(unloadIndex, fishIndex, "Gemma must unload before Fish Audio synthesis starts: \(events.list)")
        let loaded = await engine.isLoaded
        XCTAssertFalse(loaded)
    }

    func testBookChapterOpenInReaderDescribesItsImages() async throws {
        try Self.image().write(to: dir.appendingPathComponent("chart.png"))
        let worker = SynthesisWorkerStub()
        let gemma = ImageGemmaStub(
            gates: ["chart": Self.gateJSON("chart")],
            narrations: ["chart": Self.narrationJSON(Self.chartText)]
        )
        gemma.nextImageName = "chart"
        let queue = LocalNarrationQueue(
            workerURLString: { "http://127.0.0.1:8765" }, transport: worker,
            imageNarrationPipeline: ImageNarrationPipeline(
                describer: GemmaImageDescriber(engine: gemma)),
            pollInterval: 0, durationOf: { _ in 1 }
        )
        queue.enqueueBookChapter(itemID: "book:1", chapterTitle: "One", displayTitle: "Book: One",
                                 body: "The chart paragraph.\n\n![](chart.png)", folder: folder, pronunciations: [:])
        queue.enqueueBookChapter(itemID: "book:1", chapterTitle: "One", displayTitle: "Book: One",
                                 body: "Duplicate", folder: folder, pronunciations: [:])
        XCTAssertEqual(queue.items.count, 1)
        await queue.waitUntilIdle()

        XCTAssertEqual(queue.items.first?.state, .done)
        XCTAssertNil(queue.items.first?.imageProblem)
        XCTAssertTrue(worker.spokenText.contains(Self.chartText), worker.spokenText)
    }

    // MARK: Helpers

    private func blocks(_ body: String) -> [ArticleBlock] { ArticleBlocks.blocks(for: body, title: item.title) }

    private func pipeline(_ gemma: ImageGemmaStub) -> ImageNarrationPipeline {
        ImageNarrationPipeline(
            describer: GemmaImageDescriber(engine: gemma),
            imageLoader: { url in
                gemma.nextImageName = url.deletingPathExtension().lastPathComponent
                return Self.image()
            }
        )
    }

    private func queue(worker: SynthesisWorkerStub, gemma: ImageGemmaStub) -> LocalNarrationQueue {
        LocalNarrationQueue(
            workerURLString: { "http://127.0.0.1:8765" }, transport: worker,
            imageNarrationPipeline: pipeline(gemma), pollInterval: 0, durationOf: { _ in 1 }
        )
    }

    private nonisolated static func gateJSON(_ category: String, human: Bool = false) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [
            "category": category,
            "has_prominent_human_or_animal": human,
            "reason": "Because",
        ])
        return String(decoding: data, as: UTF8.self)
    }

    private nonisolated static func narrationJSON(_ narration: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["narration": narration])
        return String(decoding: data, as: UTF8.self)
    }

    /// A fully transparent image.
    private nonisolated static func image(width: Int = 4, height: Int = 4, type: UTType = .png) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }
}

private final class ImageGemmaStub: GemmaJSONGenerating, @unchecked Sendable {
    struct Call { var prompt: String; var sampler: GemmaSamplerConfig }

    private let lock = NSLock()
    private let error: Error?
    private var _gates: [String: String]
    private var _narrations: [String: String]
    private var _calls: [Call] = []
    private var _nextImageName: String?

    init(gates: [String: String], narrations: [String: String], error: Error? = nil) {
        _gates = gates
        _narrations = narrations
        self.error = error
    }

    var gates: [String: String] {
        get { lock.withLock { _gates } }
        set { lock.withLock { _gates = newValue } }
    }
    var narrations: [String: String] {
        get { lock.withLock { _narrations } }
        set { lock.withLock { _narrations = newValue } }
    }
    var calls: [Call] { lock.withLock { _calls } }
    var nextImageName: String? {
        get { lock.withLock { _nextImageName } }
        set { lock.withLock { _nextImageName = newValue } }
    }

    func generateJSON(
        imagePNG: Data?,
        prompt: String,
        schemaJSON: String,
        sampler: GemmaSamplerConfig,
        maxOutputTokens: Int
    ) async throws -> String {
        lock.withLock { _calls.append(Call(prompt: prompt, sampler: sampler)) }
        if let error { throw error }
        let name = nextImageName ?? ""
        if prompt.contains("Classify it as one of") {
            guard let reply = gates[name] else {
                throw GemmaError.inferenceFailed("unknown image")
            }
            return reply
        }
        guard let reply = narrations[name] else {
            throw GemmaError.inferenceFailed("missing narration")
        }
        return reply
    }
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _list: [String] = []
    var list: [String] { lock.withLock { _list } }
    func append(_ event: String) { lock.withLock { _list.append(event) } }
}

private struct RecordingGemmaSession: GemmaInferenceSession {
    let events: EventLog
    let gateReply: String
    let narrationReply: String

    func generateJSON(
        imagePNG: Data?,
        prompt: String,
        schemaJSON: String,
        sampler: GemmaSamplerConfig,
        maxOutputTokens: Int
    ) async throws -> String {
        events.append("gemma.generate")
        return prompt.contains("Classify it as one of") ? gateReply : narrationReply
    }

    func close() async {
        events.append("gemma.close")
    }
}

/// Synthesis-only worker stub for queue tests (no `/images/describe` or `/quotes/speakers` endpoints).
private final class SynthesisWorkerStub: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _spoken: [String] = []
    private let onJobSubmit: (@Sendable () -> Void)?

    init(onJobSubmit: (@Sendable () -> Void)? = nil) {
        self.onJobSubmit = onJobSubmit
    }

    var spokenText: String { lock.withLock { _spoken.joined(separator: "\n") } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let json = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) as! [String: Any] } ?? [:]
        switch url.path {
        case "/jobs":
            onJobSubmit?()
            lock.withLock { _spoken.append(json["text"] as! String) }
            return try respond(url, 202, ["job_id": "job"])
        case "/jobs/job/audio":
            return (Data("ID3audio".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        default:
            return try respond(url, 200, ["job_id": "job", "state": "completed", "audio_format": "mp3"])
        }
    }

    private func respond(_ url: URL, _ status: Int, _ object: [String: Any]) throws -> (Data, HTTPURLResponse) {
        (try JSONSerialization.data(withJSONObject: object),
         HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
