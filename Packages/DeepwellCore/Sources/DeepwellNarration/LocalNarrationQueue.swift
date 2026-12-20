import Foundation
import Observation
import DeepwellModel
import DeepwellTagging

/// A request to generate local Fish Audio narration for one article, magazine article, or book chapter.
public struct LocalNarrationJobRequest: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var itemID: String
    public var title: String
    public var folder: URL
    public var script: NarrationScript

    public init(id: UUID = UUID(), itemID: String, title: String, folder: URL, script: NarrationScript) {
        self.id = id
        self.itemID = itemID
        self.title = title
        self.folder = folder
        self.script = script
    }

    public static func article(
        id: UUID = UUID(),
        item: Item,
        body: String,
        folder: URL,
        pronunciations: [String: String]
    ) -> LocalNarrationJobRequest {
        let script = NarrationScript.build(
            item: item,
            body: body,
            pronunciations: pronunciations,
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice
        )
        return LocalNarrationJobRequest(id: id, itemID: item.id, title: item.title, folder: folder, script: script)
    }

    public static func chapter(
        id: UUID = UUID(),
        itemID: String,
        chapterTitle: String,
        chapterBody: String,
        folder: URL,
        pronunciations: [String: String]
    ) -> LocalNarrationJobRequest {
        let script = NarrationScript.buildChapter(
            title: chapterTitle,
            body: chapterBody,
            pronunciations: pronunciations,
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice
        )
        return LocalNarrationJobRequest(id: id, itemID: itemID, title: chapterTitle, folder: folder, script: script)
    }
}

/// Observable lifecycle state of one queued local narration job.
public enum LocalNarrationJobState: Equatable, Sendable {
    case queued
    case annotating
    case rendering(completed: Int, total: Int)
    case encoding
    case done
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .annotating, .rendering, .encoding: true
        default: false
        }
    }

    public var isTerminal: Bool {
        switch self {
        case .done, .failed: true
        default: false
        }
    }

    public var statusText: String {
        switch self {
        case .queued:
            return "Queued"
        case .annotating:
            return "Annotating…"
        case .rendering(let completed, let total):
            if total > 0 {
                return "Rendering paragraph \(min(completed + 1, total)) of \(total)"
            }
            return "Rendering…"
        case .encoding:
            return "Encoding…"
        case .done:
            return "Done"
        case .failed(let message):
            return message
        }
    }
}

/// One entry in `LocalNarrationQueue`.
public struct LocalNarrationQueueItem: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var itemID: String
    public var title: String
    public var folder: URL
    public var state: LocalNarrationJobState
    public var workerJobID: String?
    public var enqueuedAt: Date
}

/// Strictly sequential FIFO background queue for Mac local Fish Audio generation.
/// Enforces at most one active job on the localhost worker at a time.
@Observable
@MainActor
public final class LocalNarrationQueue {
    public private(set) var items: [LocalNarrationQueueItem] = []

    @ObservationIgnored private var pendingRequests: [UUID: LocalNarrationJobRequest] = [:]
    @ObservationIgnored private var workerTask: Task<Void, Never>?
    @ObservationIgnored private var activeJobTask: Task<Void, Never>?
    @ObservationIgnored private var activeItemID: UUID?
    @ObservationIgnored private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    private let baseURLProvider: () -> URL?
    private let rawURLProvider: () -> String
    private let transport: HTTPTransport
    private let pollInterval: TimeInterval
    private let durationOf: (URL) -> TimeInterval?
    private let now: () -> Date
    private let onStateChange: ((LocalNarrationQueueItem) -> Void)?

    public init(
        baseURLProvider: @escaping () -> URL,
        transport: HTTPTransport = URLSessionTransport(),
        pollInterval: TimeInterval = 1.0,
        durationOf: @escaping (URL) -> TimeInterval? = NarrationSession.audioDuration,
        now: @escaping () -> Date = Date.init,
        onStateChange: ((LocalNarrationQueueItem) -> Void)? = nil
    ) {
        self.baseURLProvider = { baseURLProvider() }
        self.rawURLProvider = { baseURLProvider().absoluteString }
        self.transport = transport
        self.pollInterval = pollInterval
        self.durationOf = durationOf
        self.now = now
        self.onStateChange = onStateChange
    }

    public init(
        workerURLString: @escaping () -> String,
        transport: HTTPTransport = URLSessionTransport(),
        pollInterval: TimeInterval = 1.0,
        durationOf: @escaping (URL) -> TimeInterval? = NarrationSession.audioDuration,
        now: @escaping () -> Date = Date.init,
        onStateChange: ((LocalNarrationQueueItem) -> Void)? = nil
    ) {
        self.rawURLProvider = workerURLString
        self.baseURLProvider = { try? LocalFishWorkerClient.parseBaseURL(workerURLString()) }
        self.transport = transport
        self.pollInterval = pollInterval
        self.durationOf = durationOf
        self.now = now
        self.onStateChange = onStateChange
    }

    public var activeItem: LocalNarrationQueueItem? {
        items.first { $0.state.isActive }
    }

    public var pendingCount: Int {
        items.filter { $0.state == .queued }.count
    }

    public var failedCount: Int {
        items.filter { if case .failed = $0.state { return true }; return false }.count
    }

    public var doneCount: Int {
        items.filter { $0.state == .done }.count
    }

    public var isRunning: Bool {
        workerTask != nil
    }

    public var hasVisibleActivity: Bool {
        !items.isEmpty
    }

    /// Appends requests in FIFO order, skipping folders already queued or actively generating,
    /// and starts the single sequential background runner.
    public func enqueue(_ requests: [LocalNarrationJobRequest]) {
        for req in requests {
            let folderKey = req.folder.standardizedFileURL
            let alreadyPendingOrActive = items.contains {
                $0.folder.standardizedFileURL == folderKey && !$0.state.isTerminal
            }
            if alreadyPendingOrActive { continue }
            pendingRequests[req.id] = req
            let entry = LocalNarrationQueueItem(
                id: req.id,
                itemID: req.itemID,
                title: req.title,
                folder: req.folder,
                state: .queued,
                workerJobID: nil,
                enqueuedAt: now()
            )
            items.append(entry)
            onStateChange?(entry)
        }
        startIfNeeded()
    }

    /// Cancels a pending queued item (removing it so it never starts) or cancels the currently active item.
    public func cancel(id: UUID) {
        if activeItemID == id {
            let workerJobID = items.first { $0.id == id }?.workerJobID
            activeJobTask?.cancel()
            pendingRequests.removeValue(forKey: id)
            items.removeAll { $0.id == id }
            if let workerJobID, let url = baseURLProvider() {
                let client = LocalFishWorkerClient(baseURL: url, transport: transport)
                Task { await client.cancelJob(jobID: workerJobID) }
            }
            return
        }
        guard let idx = items.firstIndex(where: { $0.id == id && $0.state == .queued }) else { return }
        pendingRequests.removeValue(forKey: id)
        items.remove(at: idx)
    }

    /// Removes all failed items from the queue list.
    public func clearFailed() {
        items.removeAll {
            if case .failed = $0.state { return true }
            return false
        }
    }

    /// Removes all completed items from the queue list.
    public func clearCompleted() {
        items.removeAll { $0.state == .done }
    }

    /// Checks live worker readiness against `GET /health`.
    public func checkHealth() async -> Result<LocalWorkerHealth, LocalWorkerError> {
        let raw = rawURLProvider()
        let url: URL
        do {
            url = try LocalFishWorkerClient.parseBaseURL(raw)
        } catch let e as LocalWorkerError {
            return .failure(e)
        } catch {
            return .failure(.invalidURL(raw))
        }
        let client = LocalFishWorkerClient(baseURL: url, transport: transport)
        do {
            return .success(try await client.health())
        } catch let e as LocalWorkerError {
            return .failure(e)
        } catch {
            return .failure(.unreachable(url))
        }
    }

    /// Suspends until the sequential runner has finished every queued item.
    public func waitUntilIdle() async {
        guard workerTask != nil else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    // MARK: Sequential runner

    private func startIfNeeded() {
        guard workerTask == nil else { return }
        guard items.contains(where: { $0.state == .queued }) else { return }
        workerTask = Task { [weak self] in
            await self?.drain()
        }
    }

    private func drain() async {
        defer {
            workerTask = nil
            activeItemID = nil
            let waiters = idleWaiters
            idleWaiters.removeAll()
            for w in waiters { w.resume() }
        }

        while let next = items.first(where: { $0.state == .queued }) {
            guard let request = pendingRequests.removeValue(forKey: next.id) else {
                items.removeAll { $0.id == next.id }
                continue
            }
            activeItemID = next.id
            let jobTask = Task<Void, Never> { @MainActor [weak self] in
                await self?.process(request)
            }
            activeJobTask = jobTask
            await jobTask.value
            activeJobTask = nil
            activeItemID = nil
        }
    }

    private func process(_ request: LocalNarrationJobRequest) async {
        guard !request.script.words.isEmpty, !request.script.plainText.isEmpty else {
            updateState(id: request.id, state: .failed("No spoken text found in this item."))
            return
        }

        let client: LocalFishWorkerClient
        do {
            let url = try LocalFishWorkerClient.parseBaseURL(rawURLProvider())
            client = LocalFishWorkerClient(baseURL: url, transport: transport)
        } catch {
            updateState(id: request.id, state: .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            return
        }

        do {
            updateState(id: request.id, state: .annotating)
            let jobID = try await client.submitJob(
                itemID: request.itemID,
                title: request.title,
                text: request.script.plainText,
                paragraphs: request.script.paragraphs
            )
            try Task.checkCancellation()
            setWorkerJobID(id: request.id, workerJobID: jobID)

            var finalStatus: LocalWorkerJobStatus?
            while true {
                try Task.checkCancellation()
                let status = try await client.jobStatus(jobID: jobID)
                try Task.checkCancellation()

                switch status.status.lowercased() {
                case "queued", "annotating":
                    updateState(id: request.id, state: .annotating)
                case "rendering", "synthesizing", "synthesising":
                    updateState(id: request.id, state: .rendering(completed: status.completedParagraphs, total: status.totalParagraphs))
                case "encoding", "postprocessing":
                    updateState(id: request.id, state: .encoding)
                case "completed", "done":
                    finalStatus = status
                case "failed", "error":
                    throw LocalWorkerError.jobFailed(status.error ?? "Local worker failed.")
                default:
                    updateState(id: request.id, state: .annotating)
                }

                if finalStatus != nil { break }
                if pollInterval > 0 {
                    try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
                }
            }

            guard let completed = finalStatus else { return }
            let audio = try await client.downloadAudio(
                jobID: jobID,
                audioURL: completed.audioURL,
                fallbackFormat: completed.audioFormat
            )
            try Task.checkCancellation()

            let annotation: LocalWorkerAnnotationPayload
            if let inline = completed.annotation {
                annotation = inline
            } else {
                annotation = try await client.downloadAnnotation(jobID: jobID, annotationURL: completed.annotationURL)
            }
            try Task.checkCancellation()

            let (duration, estimated) = measureDuration(audioData: audio.data, fileExtension: audio.fileExtension, words: request.script.words)
            try LocalNarrationStore.writeCompleted(
                script: request.script,
                audioData: audio.data,
                fileExtension: audio.fileExtension,
                duration: duration,
                estimatedDuration: estimated,
                model: LocalFishNarration.defaultModel,
                voice: LocalFishNarration.defaultVoice,
                annotation: annotation,
                to: request.folder,
                createdAt: now()
            )
            updateState(id: request.id, state: .done)
        } catch is CancellationError {
            // Cancelled by user; item was already removed in cancel(id:).
        } catch {
            updateState(id: request.id, state: .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
        }
    }

    private func measureDuration(audioData: Data, fileExtension: String, words: [ScriptWord]) -> (TimeInterval, Bool) {
        let fm = FileManager.default
        let tempURL = fm.temporaryDirectory.appendingPathComponent("deepwell-local-\(UUID().uuidString).\(fileExtension)")
        defer { try? fm.removeItem(at: tempURL) }
        if (try? audioData.write(to: tempURL)) != nil, let measured = durationOf(tempURL), measured > 0 {
            return (measured, false)
        }
        return (NarrationSession.estimatedDuration(words), true)
    }

    private func updateState(id: UUID, state: LocalNarrationJobState) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        guard items[idx].state != state else { return }
        items[idx].state = state
        onStateChange?(items[idx])
    }

    private func setWorkerJobID(id: UUID, workerJobID: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].workerJobID = workerJobID
    }
}
