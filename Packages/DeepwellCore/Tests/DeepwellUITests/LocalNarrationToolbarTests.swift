#if os(macOS)
import AppKit
import AVFoundation
import SwiftUI
import XCTest
import DeepwellModel
import DeepwellLibrary
import DeepwellNarration
import DeepwellTagging
@testable import DeepwellUI

@MainActor
final class LocalNarrationToolbarTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("local-toolbar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testArticleToolbarButtonGeneratesOnFirstClickAndOpensPopoverDuringProgressAndCompletion() async throws {
        let gate = ToolbarAsyncGate()
        let stub = ToolbarWorkerStub(audioData: Self.makePlayableM4A(), gate: gate)
        let queue = LocalNarrationQueue(
            baseURLProvider: { URL(string: "http://127.0.0.1:8765")! },
            transport: stub,
            pollInterval: 0.005
        )

        let articleURL = tempDir.appendingPathComponent("2026-12-20-essay.md")
        let folder = NarrationSession.folder(forItemFile: articleURL)
        let item = Item(id: "article-1", type: .article, title: "Toolbar Essay")

        var popoverOpen = false
        var generateCalls = 0
        let button = LocalNarrationToolbarButton(
            queue: queue,
            folder: folder,
            subject: "article",
            popoverPresented: Binding(get: { popoverOpen }, set: { popoverOpen = $0 })
        ) {
            generateCalls += 1
            queue.enqueue([.article(item: item, body: "First paragraph.\n\nSecond paragraph.", folder: folder, pronunciations: [:])])
        }

        // Idle: renders without crashing and clicking triggers generation, not popover.
        let host = NSHostingView(rootView: button)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(button.presentation.label, "Generate Local Audio")
        XCTAssertEqual(button.presentation.action, .generate)

        button.triggerTap()
        XCTAssertEqual(generateCalls, 1)
        XCTAssertFalse(popoverOpen)

        // Immediately after click, button reflects live queue state and clicking opens the popover.
        XCTAssertEqual(button.presentation.action, .openPopover)
        XCTAssertTrue(button.presentation.showsProgress)

        button.triggerTap()
        XCTAssertEqual(generateCalls, 1, "second click while active must open popover instead of re-enqueuing")
        XCTAssertTrue(popoverOpen)

        // Render the popover itself against the live queue.
        let popoverHost = NSHostingView(rootView: LocalNarrationQueuePopover(queue: queue))
        popoverHost.layoutSubtreeIfNeeded()

        await gate.open()
        await queue.waitUntilIdle()

        XCTAssertEqual(button.presentation.label, "Audio Ready")
        XCTAssertTrue(button.presentation.isDone)
        XCTAssertEqual(button.presentation.action, .openPopover)

        // Clicking when done still opens popover on demand.
        popoverOpen = false
        button.triggerTap()
        XCTAssertTrue(popoverOpen)
    }

    func testBookReaderToolbarButtonTracksChapterFolderAndOpensPopoverOnFailure() async throws {
        let stub = ToolbarWorkerStub(audioData: Self.makePlayableM4A(), failMessage: "MLX worker failed")
        let queue = LocalNarrationQueue(
            baseURLProvider: { URL(string: "http://127.0.0.1:8765")! },
            transport: stub,
            pollInterval: 0.005
        )

        let bookURL = tempDir.appendingPathComponent("2026-12-20-book.md")
        let chapter = BookChapter(title: "Chapter 1", fileName: "ch01.md", wordCount: 10)
        var bookItem = Item(id: "book-1", type: .book, title: "Test Book")
        bookItem.bookDetails = BookDetails(chapters: [chapter])
        let chapterFolder = try XCTUnwrap(NarrationSession.folder(forBookChapter: chapter, itemFile: bookURL))

        // Verify BookReaderView accepts localNarrationQueue and renders cleanly.
        let bookView = BookReaderView(
            item: bookItem,
            url: bookURL,
            localNarrationQueue: queue,
            onGenerateLocalAudio: { chapterTitle, displayTitle, body, folder in
                queue.enqueue([
                    .chapter(
                        itemID: "\(bookItem.id):\(folder.lastPathComponent)",
                        chapterTitle: chapterTitle,
                        displayTitle: displayTitle,
                        chapterBody: body,
                        folder: folder,
                        pronunciations: [:]
                    )
                ])
            },
            onChanged: {}
        )
        let bookHost = NSHostingView(rootView: bookView)
        bookHost.layoutSubtreeIfNeeded()

        var popoverOpen = false
        var generateCalls = 0
        let chapterButton = LocalNarrationToolbarButton(
            queue: queue,
            folder: chapterFolder,
            subject: "chapter",
            popoverPresented: Binding(get: { popoverOpen }, set: { popoverOpen = $0 })
        ) {
            generateCalls += 1
            queue.enqueue([
                .chapter(
                    itemID: "\(bookItem.id):\(chapterFolder.lastPathComponent)",
                    chapterTitle: chapter.title,
                    displayTitle: "\(bookItem.title): \(chapter.title)",
                    chapterBody: "Chapter one text.",
                    folder: chapterFolder,
                    pronunciations: [:]
                )
            ])
        }

        chapterButton.triggerTap()
        XCTAssertEqual(generateCalls, 1)
        XCTAssertFalse(popoverOpen)

        await queue.waitUntilIdle()

        XCTAssertEqual(chapterButton.presentation.label, "Audio Failed")
        XCTAssertTrue(chapterButton.presentation.isError)
        XCTAssertEqual(chapterButton.presentation.action, .openPopover)

        chapterButton.triggerTap()
        XCTAssertTrue(popoverOpen, "clicking failed book chapter button must open queue popover to show error details")
    }

    private static func makePlayableM4A() -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("toolbar-fixture-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let sampleRate = 24_000.0
        let frameCount = AVAudioFrameCount(sampleRate * 0.25)
        let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ]
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        } catch {
            fatalError("Could not build playable M4A fixture: \(error)")
        }
        return (try? Data(contentsOf: url)) ?? Data()
    }
}

private actor ToolbarAsyncGate {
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

private final class ToolbarWorkerStub: HTTPTransport, @unchecked Sendable {
    private let audioData: Data
    private let gate: ToolbarAsyncGate?
    private let failMessage: String?

    init(audioData: Data, gate: ToolbarAsyncGate? = nil, failMessage: String? = nil) {
        self.audioData = audioData
        self.gate = gate
        self.failMessage = failMessage
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let path = url.path
        let method = request.httpMethod ?? "GET"

        if method == "POST", path == "/jobs" {
            if let gate { await gate.wait() }
            return try json(url: url, code: 202, ["job_id": "job-1", "state": "queued"])
        }
        if method == "GET", path == "/jobs/job-1/audio" {
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "audio/mp4"])!
            return (audioData, resp)
        }
        if method == "GET", path == "/jobs/job-1" {
            if let failMessage {
                return try json(url: url, code: 200, ["job_id": "job-1", "state": "failed", "error": failMessage])
            }
            return try json(url: url, code: 200, [
                "job_id": "job-1",
                "state": "completed",
                "completed_paragraphs": 2,
                "total_paragraphs": 2,
                "audio": ["download_url": "/jobs/job-1/audio", "codec": "m4a"],
                "fish_settings": ["tempo": 1.25],
            ])
        }
        return try json(url: url, code: 404, ["error": "not found"])
    }

    private func json(url: URL, code: Int, _ object: [String: Any]) throws -> (Data, HTTPURLResponse) {
        let data = try JSONSerialization.data(withJSONObject: object)
        let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        return (data, resp)
    }
}
#endif
