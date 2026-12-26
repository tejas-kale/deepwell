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

    func testQueueAudioToolbarButtonSupportsAllFourBehavioursAndSidebarActivityCard() async throws {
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

        var alertOpen = false
        var enqueueCalls = 0
        let button = QueueAudioToolbarButton(
            queue: queue,
            folder: folder,
            subject: "article",
            regenerateAlertPresented: Binding(get: { alertOpen }, set: { alertOpen = $0 })
        ) {
            enqueueCalls += 1
            queue.enqueue([.article(item: item, body: "First paragraph.\n\nSecond paragraph.", folder: folder, pronunciations: [:])])
        }

        // 1. Idle & no finished local audio: renders cleanly and enqueues on click.
        let host = NSHostingView(rootView: button)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(button.tapAction, .enqueue)
        XCTAssertEqual(button.systemImage, "waveform.badge.plus")

        button.triggerTap()
        XCTAssertEqual(enqueueCalls, 1)
        XCTAssertFalse(alertOpen)

        // 2. Already queued/active: ignores duplicate click.
        XCTAssertEqual(button.tapAction, .ignoreAlreadyActive)
        button.triggerTap()
        XCTAssertEqual(enqueueCalls, 1, "second click while queued/active must be ignored")
        XCTAssertEqual(queue.items.count, 1)

        // Render the Mail-style sidebar activity card and popover against the live queue.
        let card = LocalNarrationSidebarActivityCard(queue: queue)
        XCTAssertTrue(card.presentation.isVisible)
        let cardHost = NSHostingView(rootView: card)
        cardHost.layoutSubtreeIfNeeded()

        let popoverHost = NSHostingView(rootView: LocalNarrationQueuePopover(queue: queue))
        popoverHost.layoutSubtreeIfNeeded()

        await gate.open()
        await queue.waitUntilIdle()

        XCTAssertTrue(NarrationSession.hasLocalNarration(in: folder))
        XCTAssertEqual(card.presentation.stageText, "Audio ready")

        // 4. Finished local audio: shows checkmark icon and clicking opens the two-option regenerate confirmation alert.
        XCTAssertEqual(button.systemImage, "waveform.badge.checkmark")
        XCTAssertNotNil(NSImage(systemSymbolName: button.systemImage, accessibilityDescription: nil))
        XCTAssertEqual(button.tapAction, .confirmRegenerate)
        button.triggerTap()
        XCTAssertTrue(alertOpen)
        XCTAssertEqual(enqueueCalls, 1)

        // Choosing "Regenerate Audio Only" clears local audio and enqueues fresh.
        button.triggerRegenerateAudioOnly()
        XCTAssertEqual(enqueueCalls, 2)
        await queue.waitUntilIdle()
        XCTAssertTrue(NarrationSession.hasLocalNarration(in: folder))

        // Choosing "Re-annotate and Regenerate" clears audio + annotations and enqueues fresh.
        button.triggerReannotateAndRegenerate()
        XCTAssertEqual(enqueueCalls, 3)
        await queue.waitUntilIdle()
        XCTAssertTrue(NarrationSession.hasLocalNarration(in: folder))

        // Sidebar visibility helper drives collapsed-sidebar status bar fallback.
        XCTAssertTrue(LibrarySplitVisibility.isSidebarVisible(.all))
        XCTAssertFalse(LibrarySplitVisibility.isSidebarVisible(.doubleColumn))
        XCTAssertFalse(LibrarySplitVisibility.isSidebarVisible(.detailOnly))
    }

    func testBookReaderQueueAudioButtonRetriesFailedChapterDirectly() async throws {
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
            wordsPerMinute: 230,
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

        var alertOpen = false
        var enqueueCalls = 0
        let chapterButton = QueueAudioToolbarButton(
            queue: queue,
            folder: chapterFolder,
            subject: "chapter",
            regenerateAlertPresented: Binding(get: { alertOpen }, set: { alertOpen = $0 })
        ) {
            enqueueCalls += 1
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
        XCTAssertEqual(enqueueCalls, 1)
        XCTAssertFalse(alertOpen)

        await queue.waitUntilIdle()

        guard case .failed = queue.item(forFolder: chapterFolder)?.state else {
            return XCTFail("expected chapter job to fail")
        }
        guard case .retryFailed(let failedID) = chapterButton.tapAction else {
            return XCTFail("expected direct retry action for failed chapter, got \(chapterButton.tapAction)")
        }
        XCTAssertTrue(queue.canRetry(id: failedID))

        // Recover worker and click Queue Audio: must retry directly without opening alert or creating a duplicate entry.
        stub.failMessage = nil
        chapterButton.triggerTap()
        XCTAssertFalse(alertOpen)
        XCTAssertEqual(enqueueCalls, 1, "direct retry must reuse retained queue entry rather than duplicating")
        await queue.waitUntilIdle()

        XCTAssertEqual(queue.item(forFolder: chapterFolder)?.state, .done)
        XCTAssertTrue(NarrationSession.hasLocalNarration(in: chapterFolder))
        XCTAssertEqual(chapterButton.systemImage, "waveform.badge.checkmark")
    }

    func testToolbarRegenerateSurfacesResetFailureWithoutEnqueuing() async throws {
        let stub = ToolbarWorkerStub(audioData: Self.makePlayableM4A())
        let queue = LocalNarrationQueue(
            baseURLProvider: { URL(string: "http://127.0.0.1:8765")! },
            transport: stub,
            pollInterval: 0.005
        )

        let articleURL = tempDir.appendingPathComponent("2026-12-20-readonly.md")
        let folder = NarrationSession.folder(forItemFile: articleURL)
        let item = Item(id: "article-ro", type: .article, title: "Read Only")
        queue.enqueue([.article(item: item, body: "First paragraph.\n\nSecond paragraph.", folder: folder, pronunciations: [:])])
        await queue.waitUntilIdle()
        XCTAssertTrue(NarrationSession.hasLocalNarration(in: folder))

        // Lock folder permissions so clearing audio/manifest fails.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        var resetError: String?
        var enqueueCalls = 0
        let button = QueueAudioToolbarButton(
            queue: queue,
            folder: folder,
            subject: "article",
            resetErrorMessage: Binding(get: { resetError }, set: { resetError = $0 })
        ) {
            enqueueCalls += 1
        }

        button.triggerRegenerateAudioOnly()
        XCTAssertNotNil(resetError, "reset failure must be surfaced to the user")
        XCTAssertEqual(enqueueCalls, 0, "must not enqueue when clearing local audio fails")

        resetError = nil
        button.triggerReannotateAndRegenerate()
        XCTAssertNotNil(resetError, "reset failure must be surfaced for Re-annotate and Regenerate")
        XCTAssertEqual(enqueueCalls, 0, "must not enqueue when clearing audio and annotations fails")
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
    var failMessage: String?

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
