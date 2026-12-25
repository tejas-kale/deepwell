import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import DeepwellModel
import DeepwellTagging
@testable import DeepwellNarration

/// Image descriptions for local audio, tested through the worker's HTTP interface.
@MainActor
final class ImageNarrationTests: XCTestCase {
    private var dir: URL!
    private var articleURL: URL { dir.appendingPathComponent("article.md") }
    private var folder: URL { dir.appendingPathComponent("article.narration") }
    private let item = Item(id: "item-1", type: .article, title: "Test Article")

    private static let chartText = "A chart here shows revenue grew fivefold. Anthropic leads at roughly two million per employee."
    private static let chart = reply("chart", narration: chartText)
    private static let photo = reply("photo_human_or_animal", human: true)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("images-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    // MARK: Pipeline and worker reply

    func testDescribesChartSkipsPhotoAndReusesSavedResults() async throws {
        let worker = ImageWorkerStub(replies: ["people": Self.photo, "chart": Self.chart])
        let blocks = blocks("""
        Opening paragraph.

        ![](https://example.test/people.jpg)

        *With the team*

        Revenue climbed "fast".

        ![](https://example.test/chart.png)

        *Revenue per employee*
        """)

        let first = try await pipeline(worker).prepareNarrations(for: blocks, folder: folder)
        XCTAssertEqual(first, ImageNarrationOutcome(narrations: ["https://example.test/chart.png": Self.chartText]))
        XCTAssertEqual(worker.requests.map(\.url), Array(repeating: "http://127.0.0.1:8765/images/describe", count: 2))
        // Article text travels in its own fields, apart from any instructions.
        XCTAssertEqual(worker.requests.last?.paragraph, #"Revenue climbed "fast"."#)
        XCTAssertEqual(worker.requests.last?.caption, "Revenue per employee")

        let saved = try XCTUnwrap(ImageNarrationSidecar.load(from: folder))
        XCTAssertEqual(saved.entries["https://example.test/people.jpg"]?.shouldNarrate, false)
        XCTAssertEqual(saved.entries["https://example.test/chart.png"]?.narration, Self.chartText)

        let second = try await pipeline(worker).prepareNarrations(for: blocks, folder: folder)
        XCTAssertEqual(second, first)
        XCTAssertEqual(worker.requests.count, 2, "Saved results, including the skipped photo, are reused")
    }

    func testFailedImageIsReportedNotSavedAndRetried() async throws {
        let worker = ImageWorkerStub(replies: ["chart": Self.chart])
        let blocks = blocks("""
        ![](https://example.test/chart.png)

        ![](https://example.test/broken.png)

        ![](https://example.test/broken.png)

        ![](file:///etc/hosts)
        """)

        let first = try await pipeline(worker).prepareNarrations(for: blocks, folder: folder, imageBase: dir)
        XCTAssertEqual(first.narrations.count, 1)
        XCTAssertEqual(first.problem?.summary, "2 of 3 images couldn't be described")
        XCTAssertEqual(first.problem?.reasons.count, 2)
        XCTAssertTrue(first.problem?.detail.contains("Gemma could not read the image") ?? false)
        XCTAssertEqual(ImageNarrationSidecar.load(from: folder)?.entries.count, 1)

        worker.replies["broken"] = Self.chart
        let second = try await pipeline(worker).prepareNarrations(for: blocks, folder: folder, imageBase: dir)
        XCTAssertEqual(second.narrations.count, 2)
        XCTAssertEqual(second.problem?.failed, 1)
    }

    func testUnreachableWorkerFailsEveryImageAfterOneAttempt() async throws {
        let worker = ImageWorkerStub(replies: [:], error: URLError(.cannotConnectToHost))
        let outcome = try await pipeline(worker).prepareNarrations(
            for: blocks("![](https://example.test/a.png)\n\n![](https://example.test/b.png)"), folder: folder)
        XCTAssertEqual(outcome.problem?.summary, "2 of 2 images couldn't be described")
        XCTAssertEqual(outcome.problem?.reasons.count, 1)
        XCTAssertEqual(worker.requests.count, 1)
        XCTAssertNil(ImageNarrationSidecar.load(from: folder))
    }

    func testFailedSaveCountsOnlyLostDescriptions() async throws {
        let worker = ImageWorkerStub(replies: ["people": Self.photo, "chart": Self.chart])
        try Data("a file where the folder should be".utf8).write(to: folder)
        let outcome = try await pipeline(worker).prepareNarrations(
            for: blocks("![](https://example.test/people.jpg)\n\n![](https://example.test/chart.png)"), folder: folder)
        XCTAssertEqual(outcome.narrations, [:])
        XCTAssertEqual(outcome.problem?.summary, "1 of 2 images couldn't be described")
        XCTAssertTrue(outcome.problem?.detail.contains("couldn't be saved") ?? false)
    }

    func testUnusableRepliesAreRejected() async throws {
        let bad: [[String: Any]] = [
            ["narration": "No category here. At all."],
            Self.reply("kitten"),
            Self.reply("chart"),
            Self.reply("chart", narration: "Only one sentence."),
            Self.reply("chart", narration: "One. Two. Three. Four. Five."),
            Self.reply("chart", narration: "```code``` Two sentences here. And another."),
            Self.reply("chart", narration: "# Heading here. And another."),
            Self.reply("chart", narration: String(repeating: "long ", count: 300) + "text. Another."),
        ]
        for reply in bad {
            let describer = LocalWorkerImageDescriber(
                workerURLString: { "http://127.0.0.1:8765" }, transport: ImageWorkerStub(replies: ["x": reply]))
            do {
                _ = try await describer.describe(imageData: Self.image(), precedingContext: "x", caption: nil)
                XCTFail("Expected rejection: \(reply)")
            } catch let ImageNarrationError.invalidReply(detail) {
                XCTAssertFalse(detail.isEmpty)
            }
        }
    }

    func testImagesNeverGoToANonLoopbackAddress() async {
        let worker = ImageWorkerStub(replies: ["x": Self.chart])
        let describer = LocalWorkerImageDescriber(workerURLString: { "https://example.com" }, transport: worker)
        do {
            _ = try await describer.describe(imageData: Self.image(), precedingContext: "x", caption: nil)
            XCTFail("Expected rejection")
        } catch {
            XCTAssertEqual(error as? LocalWorkerError, .nonLoopbackURL("https://example.com"))
        }
        XCTAssertTrue(worker.requests.isEmpty)
    }

    func testImagesAreSentAsScaledOpaquePNGs() throws {
        let png = try XCTUnwrap(LocalWorkerImageDescriber.workerPNG(Self.image(width: 200, height: 100, type: .gif), maxPixels: 50))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
        XCTAssertEqual([image.width, image.height], [50, 25])
        // The source is fully transparent, so white shows that it was flattened.
        let pixels = try XCTUnwrap(image.dataProvider?.data as Data?)
        XCTAssertEqual(pixels.first, 255)
        XCTAssertNil(LocalWorkerImageDescriber.workerPNG(Data("<svg/>".utf8)))
    }

    func testCancellationSavesFinishedImagesAndThrows() async throws {
        let worker = ImageWorkerStub(replies: ["a": Self.chart, "b": Self.chart])
        let pipeline = ImageNarrationPipeline(
            describer: LocalWorkerImageDescriber(workerURLString: { "http://127.0.0.1:8765" }, transport: worker),
            imageLoader: { url in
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
        let worker = ImageWorkerStub(replies: ["chart": Self.chart])
        let queue = queue(worker)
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

    func testAudioIsMadeWhenWorkerHasNoImageEndpoint() async throws {
        let worker = ImageWorkerStub(replies: [:], imageStatus: 404)
        let queue = queue(worker)
        queue.enqueueArticle(item: item, body: "Text.\n\n![](https://example.test/chart.png)", itemURL: articleURL, pronunciations: [:])
        await queue.waitUntilIdle()

        let entry = try XCTUnwrap(queue.items.first)
        XCTAssertEqual(entry.state, .done)
        XCTAssertEqual(entry.imageProblem?.summary, "1 of 1 image couldn't be described")
        XCTAssertEqual(entry.imageProblem?.reasons, [ImageNarrationError.endpointMissing.localizedDescription])
    }

    func testBookChapterOpenInReaderDescribesItsImages() async throws {
        try Self.image().write(to: dir.appendingPathComponent("chart.png"))
        let worker = ImageWorkerStub(replies: ["chart": Self.chart])
        let queue = LocalNarrationQueue(
            workerURLString: { "http://127.0.0.1:8765" }, transport: worker,
            imageNarrationPipeline: ImageNarrationPipeline(
                describer: LocalWorkerImageDescriber(workerURLString: { "http://127.0.0.1:8765" }, transport: worker)),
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

    /// The image's file name stands in for the paragraph text the stub matches on.
    private func pipeline(_ worker: ImageWorkerStub) -> ImageNarrationPipeline {
        ImageNarrationPipeline(
            describer: LocalWorkerImageDescriber(workerURLString: { "http://127.0.0.1:8765" }, transport: worker),
            imageLoader: { url in
                worker.nextImageName = url.deletingPathExtension().lastPathComponent
                return Self.image()
            }
        )
    }

    private func queue(_ worker: ImageWorkerStub) -> LocalNarrationQueue {
        LocalNarrationQueue(
            workerURLString: { "http://127.0.0.1:8765" }, transport: worker,
            imageNarrationPipeline: pipeline(worker), pollInterval: 0, durationOf: { _ in 1 }
        )
    }

    private nonisolated static func reply(_ category: String, human: Bool = false, narration: String? = nil) -> [String: Any] {
        ["category": category, "has_prominent_human_or_animal": human, "reason": "Because", "narration": narration ?? NSNull()]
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

/// Fake local worker: answers image requests by image name (or a word in the paragraph) and completes every speech job.
private final class ImageWorkerStub: HTTPTransport, @unchecked Sendable {
    struct Request { var url: String; var paragraph: String; var caption: String }

    private let lock = NSLock()
    private let error: Error?
    private let imageStatus: Int?
    private var _replies: [String: [String: Any]]
    private var _requests: [Request] = []
    private var _spoken: [String] = []
    private var _nextImageName: String?

    init(replies: [String: [String: Any]], error: Error? = nil, imageStatus: Int? = nil) {
        _replies = replies
        self.error = error
        self.imageStatus = imageStatus
    }

    var replies: [String: [String: Any]] {
        get { lock.withLock { _replies } }
        set { lock.withLock { _replies = newValue } }
    }
    var requests: [Request] { lock.withLock { _requests } }
    var spokenText: String { lock.withLock { _spoken.joined(separator: "\n") } }
    var nextImageName: String? {
        get { lock.withLock { _nextImageName } }
        set { lock.withLock { _nextImageName = newValue } }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let json = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) as! [String: Any] } ?? [:]
        switch url.path {
        case "/images/describe":
            let paragraph = json["preceding_paragraph"] as! String
            lock.withLock { _requests.append(Request(url: url.absoluteString, paragraph: paragraph, caption: json["caption"] as! String)) }
            if let error { throw error }
            if let imageStatus { return try respond(url, imageStatus, ["detail": "Not Found"]) }
            let name = nextImageName
            guard let reply = replies.first(where: { name.map($0.key.elementsEqual) ?? paragraph.contains($0.key) })?.value else {
                return try respond(url, 502, ["detail": "Gemma could not read the image: unknown image type"])
            }
            return try respond(url, 200, reply)
        case "/jobs":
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
