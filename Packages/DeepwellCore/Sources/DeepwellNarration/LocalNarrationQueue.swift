import Foundation
import Observation
import DeepwellModel
import DeepwellLibrary
import DeepwellIndex
import DeepwellTagging

/// A request to generate local Fish Audio narration for one article, magazine article, or book chapter.
public struct LocalNarrationJobRequest: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var itemID: String
    /// Display title shown in the queue UI and sent as metadata to the worker.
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

    /// Builds a book chapter request. `chapterTitle` must match `chapter.title` used during playback so the
    /// manifest chunk key matches; `displayTitle` (optional) is shown in the queue UI.
    public static func chapter(
        id: UUID = UUID(),
        itemID: String,
        chapterTitle: String,
        displayTitle: String? = nil,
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
        return LocalNarrationJobRequest(
            id: id,
            itemID: itemID,
            title: displayTitle ?? chapterTitle,
            folder: folder,
            script: script
        )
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

    /// Shared visual status indicator used by both the reader toolbar button and queue popover rows.
    public enum StatusIndicator: Equatable, Sendable {
        case queued
        case active
        case done
        case failed
    }

    public var statusIndicator: StatusIndicator {
        switch self {
        case .queued: .queued
        case .annotating, .rendering, .encoding: .active
        case .done: .done
        case .failed: .failed
        }
    }

    /// Short stage text suitable for compact toolbar controls.
    public var compactStatusText: String {
        switch self {
        case .queued:
            return "Queued"
        case .annotating:
            return "Annotating…"
        case .rendering(let completed, let total):
            if total > 0 {
                return "Rendering \(min(completed, total))/\(total)"
            }
            return "Rendering…"
        case .encoding:
            return "Encoding…"
        case .done:
            return "Audio Ready"
        case .failed:
            return "Audio Failed"
        }
    }
}

/// Pure toolbar presentation derived from the queue state of a reader item's narration folder.
public struct LocalNarrationToolbarPresentation: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case generate
        case openPopover
    }

    public var label: String
    public var indicator: LocalNarrationJobState.StatusIndicator?
    public var helpText: String
    public var action: Action

    public var showsProgress: Bool {
        indicator == .queued || indicator == .active
    }

    public var isError: Bool {
        indicator == .failed
    }

    public var isDone: Bool {
        indicator == .done
    }

    public var systemImage: String? {
        switch indicator {
        case nil: "waveform.badge.plus"
        case .queued, .active: nil
        case .done: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    public init(item: LocalNarrationQueueItem?, subject: String = "article") {
        guard let item else {
            self.label = "Generate Local Audio"
            self.indicator = nil
            self.helpText = "Generate local Fish Audio narration for this \(subject)"
            self.action = .generate
            return
        }

        self.label = item.state.compactStatusText
        self.indicator = item.state.statusIndicator
        self.action = .openPopover
        switch item.state {
        case .queued:
            self.helpText = "Queued for local audio generation. Click to view progress."
        case .annotating, .rendering, .encoding:
            self.helpText = "\(item.state.statusText). Click to view local audio queue."
        case .done:
            self.helpText = "Local audio is ready. Click to view queue details."
        case .failed(let message):
            self.helpText = "Local audio failed: \(message). Click to view details."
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

    private enum PendingSource {
        case ready(LocalNarrationJobRequest)
        case articleFile(itemID: String, title: String, itemURL: URL, folder: URL, pronunciations: [String: String])
        case bookChapterFile(itemID: String, chapterTitle: String, displayTitle: String, chapterURL: URL, folder: URL, pronunciations: [String: String])
        case bookFile(itemID: String, title: String, itemURL: URL, pronunciations: [String: String])
    }

    @ObservationIgnored private var pendingSources: [UUID: PendingSource] = [:]
    @ObservationIgnored private var cancelledIDs: Set<UUID> = []
    @ObservationIgnored private var workerTask: Task<Void, Never>?
    @ObservationIgnored private var activeJobTask: Task<Void, Never>?
    @ObservationIgnored private var activeItemID: UUID?
    @ObservationIgnored private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    private let baseURLProvider: () -> URL?
    private let rawURLProvider: () -> String
    private let transport: HTTPTransport
    private let geminiKeys: APIKeyStore?
    private let annotatorModelProvider: () -> String
    private let geminiTransport: HTTPTransport
    private let pollInterval: TimeInterval
    private let durationOf: (URL) -> TimeInterval?
    private let now: () -> Date
    private let onStateChange: ((LocalNarrationQueueItem) -> Void)?

    public init(
        baseURLProvider: @escaping () -> URL,
        transport: HTTPTransport = LoopbackURLSessionTransport(),
        geminiKeys: APIKeyStore? = nil,
        annotatorModelID: @escaping () -> String = { LocalFishNarration.defaultAnnotatorModel },
        geminiTransport: HTTPTransport = URLSessionTransport(),
        pollInterval: TimeInterval = 1.0,
        durationOf: @escaping (URL) -> TimeInterval? = NarrationSession.audioDuration,
        now: @escaping () -> Date = Date.init,
        onStateChange: ((LocalNarrationQueueItem) -> Void)? = nil
    ) {
        self.baseURLProvider = { baseURLProvider() }
        self.rawURLProvider = { baseURLProvider().absoluteString }
        self.transport = transport
        self.geminiKeys = geminiKeys
        self.annotatorModelProvider = annotatorModelID
        self.geminiTransport = geminiTransport
        self.pollInterval = pollInterval
        self.durationOf = durationOf
        self.now = now
        self.onStateChange = onStateChange
    }

    public init(
        workerURLString: @escaping () -> String,
        transport: HTTPTransport = LoopbackURLSessionTransport(),
        geminiKeys: APIKeyStore? = nil,
        annotatorModelID: @escaping () -> String = { LocalFishNarration.defaultAnnotatorModel },
        geminiTransport: HTTPTransport = URLSessionTransport(),
        pollInterval: TimeInterval = 1.0,
        durationOf: @escaping (URL) -> TimeInterval? = NarrationSession.audioDuration,
        now: @escaping () -> Date = Date.init,
        onStateChange: ((LocalNarrationQueueItem) -> Void)? = nil
    ) {
        self.rawURLProvider = workerURLString
        self.baseURLProvider = { try? LocalFishWorkerClient.parseBaseURL(workerURLString()) }
        self.transport = transport
        self.geminiKeys = geminiKeys
        self.annotatorModelProvider = annotatorModelID
        self.geminiTransport = geminiTransport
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

    /// Returns the active or queued item targeting `folder`, or otherwise the most recent terminal item
    /// for that folder so the reader toolbar reflects live progress, completion, or errors.
    public func item(forFolder folder: URL) -> LocalNarrationQueueItem? {
        let target = folder.standardizedFileURL
        if let live = items.first(where: { $0.folder.standardizedFileURL == target && !$0.state.isTerminal }) {
            return live
        }
        return items.last(where: { $0.folder.standardizedFileURL == target })
    }

    /// Appends pre-built requests in FIFO order, skipping folders already queued or actively generating,
    /// and starts the single sequential background runner.
    public func enqueue(_ requests: [LocalNarrationJobRequest]) {
        for req in requests {
            let folderKey = req.folder.standardizedFileURL
            if isAlreadyQueuedOrActive(folderKey) { continue }
            pendingSources[req.id] = .ready(req)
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

    /// Reserves FIFO queue positions synchronously at selection time for library entries (articles, magazine articles,
    /// and books), reading files sequentially inside the queue runner so later selections can never jump ahead and
    /// read errors are recorded on the affected item.
    public func enqueueLibraryItems(_ entries: [IndexedItem], libraryFolder: URL) {
        let narratable = entries.filter { LocalFishNarration.isNarratable($0.item.type) }
        guard !narratable.isEmpty else { return }
        let pronunciations = PronunciationStore(libraryFolder: libraryFolder).merged()

        for entry in narratable {
            let itemURL = libraryFolder.appendingPathComponent(entry.relativePath)
            if entry.item.type == .book {
                if !entry.item.bookChapters.isEmpty {
                    for chapter in entry.item.bookChapters {
                        guard let chapterURL = BookFiles.chapterURL(chapter, itemURL: itemURL),
                              let folder = NarrationSession.folder(forBookChapter: chapter, itemFile: itemURL) else { continue }
                        let folderKey = folder.standardizedFileURL
                        if isAlreadyQueuedOrActive(folderKey) { continue }
                        let id = UUID()
                        let displayTitle = "\(entry.item.title): \(chapter.title)"
                        pendingSources[id] = .bookChapterFile(
                            itemID: "\(entry.item.id):\(chapterURL.lastPathComponent)",
                            chapterTitle: chapter.title,
                            displayTitle: displayTitle,
                            chapterURL: chapterURL,
                            folder: folder,
                            pronunciations: pronunciations
                        )
                        let queueItem = LocalNarrationQueueItem(
                            id: id,
                            itemID: "\(entry.item.id):\(chapterURL.lastPathComponent)",
                            title: displayTitle,
                            folder: folder,
                            state: .queued,
                            workerJobID: nil,
                            enqueuedAt: now()
                        )
                        items.append(queueItem)
                        onStateChange?(queueItem)
                    }
                } else {
                    let bookFolder = BookFiles.assets(forItemAt: itemURL)
                    let id = UUID()
                    pendingSources[id] = .bookFile(
                        itemID: entry.item.id,
                        title: entry.item.title,
                        itemURL: itemURL,
                        pronunciations: pronunciations
                    )
                    let queueItem = LocalNarrationQueueItem(
                        id: id,
                        itemID: entry.item.id,
                        title: entry.item.title,
                        folder: bookFolder,
                        state: .queued,
                        workerJobID: nil,
                        enqueuedAt: now()
                    )
                    items.append(queueItem)
                    onStateChange?(queueItem)
                }
            } else {
                let folder = NarrationSession.folder(forItemFile: itemURL)
                let folderKey = folder.standardizedFileURL
                if isAlreadyQueuedOrActive(folderKey) { continue }
                let id = UUID()
                pendingSources[id] = .articleFile(
                    itemID: entry.item.id,
                    title: entry.item.title,
                    itemURL: itemURL,
                    folder: folder,
                    pronunciations: pronunciations
                )
                let queueItem = LocalNarrationQueueItem(
                    id: id,
                    itemID: entry.item.id,
                    title: entry.item.title,
                    folder: folder,
                    state: .queued,
                    workerJobID: nil,
                    enqueuedAt: now()
                )
                items.append(queueItem)
                onStateChange?(queueItem)
            }
        }
        startIfNeeded()
    }

    /// Returns all narration folders affected by the given library entries (for cancellation and clearing).
    public static func narrationFolders(for entries: [IndexedItem], libraryFolder: URL) -> Set<URL> {
        var folders: Set<URL> = []
        for entry in entries {
            let itemURL = libraryFolder.appendingPathComponent(entry.relativePath)
            if entry.item.type == .book {
                let assets = BookFiles.assets(forItemAt: itemURL)
                folders.insert(assets.standardizedFileURL)
                for chapter in entry.item.bookChapters {
                    if let folder = NarrationSession.folder(forBookChapter: chapter, itemFile: itemURL) {
                        folders.insert(folder.standardizedFileURL)
                    }
                }
                if let names = try? FileManager.default.contentsOfDirectory(atPath: assets.path) {
                    for name in names where name.hasSuffix(".narration") {
                        folders.insert(assets.appendingPathComponent(name).standardizedFileURL)
                    }
                }
            } else {
                folders.insert(NarrationSession.folder(forItemFile: itemURL).standardizedFileURL)
            }
        }
        return folders
    }

    /// Cancels all queued or active jobs targeting any of `folders` (or subfolders inside a book's `.assets` directory)
    /// and deletes those narration folders cleanly.
    public func clearNarration(for entries: [IndexedItem], libraryFolder: URL) {
        let folders = Self.narrationFolders(for: entries, libraryFolder: libraryFolder)
        cancel(folders: folders)
        for entry in entries {
            let itemURL = libraryFolder.appendingPathComponent(entry.relativePath)
            if entry.item.type == .book {
                let assets = BookFiles.assets(forItemAt: itemURL)
                if let names = try? FileManager.default.contentsOfDirectory(atPath: assets.path) {
                    for name in names where name.hasSuffix(".narration") {
                        try? NarrationSession.clearNarration(in: assets.appendingPathComponent(name))
                    }
                }
            } else {
                try? NarrationSession.clearNarration(in: NarrationSession.folder(forItemFile: itemURL))
            }
        }
    }

    /// Cancels a pending queued item (removing it so it never starts) or cancels the currently active item.
    public func cancel(id: UUID) {
        cancelledIDs.insert(id)
        if activeItemID == id {
            let workerJobID = items.first { $0.id == id }?.workerJobID
            activeJobTask?.cancel()
            pendingSources.removeValue(forKey: id)
            items.removeAll { $0.id == id }
            if let workerJobID, let url = baseURLProvider() {
                let client = LocalFishWorkerClient(baseURL: url, transport: transport)
                Task { await client.cancelJob(jobID: workerJobID) }
            }
            return
        }
        guard let idx = items.firstIndex(where: { $0.id == id && $0.state == .queued }) else { return }
        pendingSources.removeValue(forKey: id)
        items.remove(at: idx)
    }

    /// Cancels every pending or active job targeting any folder in `folders` (or inside a directory in `folders`).
    public func cancel(folders: Set<URL>) {
        guard !folders.isEmpty else { return }
        let normalised = folders.map { $0.standardizedFileURL.path }
        let matchingIDs = items.compactMap { item -> UUID? in
            guard !item.state.isTerminal else { return nil }
            let path = item.folder.standardizedFileURL.path
            let matches = normalised.contains { target in
                path == target || path.hasPrefix(target + "/")
            }
            return matches ? item.id : nil
        }
        for id in matchingIDs {
            cancel(id: id)
        }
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

    private func isAlreadyQueuedOrActive(_ folderKey: URL) -> Bool {
        items.contains { $0.folder.standardizedFileURL == folderKey && !$0.state.isTerminal }
    }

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
            guard let source = pendingSources.removeValue(forKey: next.id) else {
                items.removeAll { $0.id == next.id }
                continue
            }
            activeItemID = next.id
            let jobTask = Task<Void, Never> { @MainActor [weak self] in
                await self?.runSource(id: next.id, source: source)
            }
            activeJobTask = jobTask
            await jobTask.value
            activeJobTask = nil
            activeItemID = nil
        }
    }

    private func runSource(id: UUID, source: PendingSource) async {
        do {
            let request: LocalNarrationJobRequest
            switch source {
            case .ready(let req):
                request = req
            case .articleFile(_, _, let itemURL, let folder, let pronunciations):
                let doc = try await Task.detached { () throws -> ItemDocument in
                    try await ICloudPlaceholder.ensureLocal(itemURL)
                    let raw = try String(contentsOf: itemURL, encoding: .utf8)
                    return try FrontmatterCodec.decode(raw)
                }.value
                try Task.checkCancellation()
                guard !cancelledIDs.contains(id) else { return }
                request = .article(id: id, item: doc.item, body: doc.body, folder: folder, pronunciations: pronunciations)
            case .bookChapterFile(let itemID, let chapterTitle, let displayTitle, let chapterURL, let folder, let pronunciations):
                let body = try await Task.detached { () throws -> String in
                    try await ICloudPlaceholder.ensureLocal(chapterURL)
                    return try String(contentsOf: chapterURL, encoding: .utf8)
                }.value
                try Task.checkCancellation()
                guard !cancelledIDs.contains(id) else { return }
                request = .chapter(
                    id: id,
                    itemID: itemID,
                    chapterTitle: chapterTitle,
                    displayTitle: displayTitle,
                    chapterBody: body,
                    folder: folder,
                    pronunciations: pronunciations
                )
            case .bookFile(_, let title, let itemURL, let pronunciations):
                let doc = try await Task.detached { () throws -> ItemDocument in
                    try await ICloudPlaceholder.ensureLocal(itemURL)
                    let raw = try String(contentsOf: itemURL, encoding: .utf8)
                    return try FrontmatterCodec.decode(raw)
                }.value
                try Task.checkCancellation()
                guard !cancelledIDs.contains(id) else { return }
                guard !doc.item.bookChapters.isEmpty else {
                    updateState(id: id, state: .failed("No chapters found in \(title)."))
                    return
                }
                // Expand the book into ordered chapter jobs at its reserved position.
                var chapterEntries: [(LocalNarrationQueueItem, PendingSource)] = []
                for chapter in doc.item.bookChapters {
                    guard let chapterURL = BookFiles.chapterURL(chapter, itemURL: itemURL),
                          let folder = NarrationSession.folder(forBookChapter: chapter, itemFile: itemURL) else { continue }
                    if isAlreadyQueuedOrActive(folder.standardizedFileURL) { continue }
                    let cid = UUID()
                    let displayTitle = "\(doc.item.title): \(chapter.title)"
                    let src = PendingSource.bookChapterFile(
                        itemID: "\(doc.item.id):\(chapterURL.lastPathComponent)",
                        chapterTitle: chapter.title,
                        displayTitle: displayTitle,
                        chapterURL: chapterURL,
                        folder: folder,
                        pronunciations: pronunciations
                    )
                    let qi = LocalNarrationQueueItem(
                        id: cid,
                        itemID: "\(doc.item.id):\(chapterURL.lastPathComponent)",
                        title: displayTitle,
                        folder: folder,
                        state: .queued,
                        workerJobID: nil,
                        enqueuedAt: now()
                    )
                    chapterEntries.append((qi, src))
                }
                if let idx = items.firstIndex(where: { $0.id == id }) {
                    items.remove(at: idx)
                    for (offset, (qi, src)) in chapterEntries.enumerated() {
                        pendingSources[qi.id] = src
                        items.insert(qi, at: idx + offset)
                        onStateChange?(qi)
                    }
                }
                return
            }
            await process(request)
        } catch is CancellationError {
            // Cancelled by user.
        } catch {
            if !cancelledIDs.contains(id) {
                updateState(id: id, state: .failed("Could not read item: \(error.localizedDescription)"))
            }
        }
    }

    private func process(_ request: LocalNarrationJobRequest) async {
        guard !cancelledIDs.contains(request.id) else { return }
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
            let annotator = FishDrama3Annotator(keys: geminiKeys, transport: geminiTransport)
            let annotationResult = try await annotator.annotate(
                paragraphs: request.script.paragraphs,
                modelID: annotatorModelProvider()
            )
            try Task.checkCancellation()
            guard !cancelledIDs.contains(request.id) else { return }

            let synthesisParagraphs = annotationResult.synthesisParagraphs
            let synthesisText = synthesisParagraphs.joined(separator: "\n\n")

            let jobID = try await client.submitJob(
                itemID: request.itemID,
                title: request.title,
                text: synthesisText,
                paragraphs: synthesisParagraphs
            )
            try Task.checkCancellation()
            guard !cancelledIDs.contains(request.id) else {
                await client.cancelJob(jobID: jobID)
                return
            }
            setWorkerJobID(id: request.id, workerJobID: jobID)

            var finalStatus: LocalWorkerJobStatus?
            while true {
                try Task.checkCancellation()
                guard !cancelledIDs.contains(request.id) else {
                    await client.cancelJob(jobID: jobID)
                    return
                }
                let status = try await client.jobStatus(jobID: jobID)
                try Task.checkCancellation()

                switch status.status.lowercased() {
                case "queued":
                    break
                case "annotating":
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
                    throw LocalWorkerError.badResponse("unknown job status: \(status.status)")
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

            let annotation = LocalNarrationAnnotationBundle(
                sourceText: request.script.plainText,
                annotatedText: annotationResult.annotatedText,
                annotatorModel: annotationResult.annotatorModel,
                promptVersion: annotationResult.promptVersion,
                fishSettings: completed.fishSettings,
                fallbackParagraphs: annotationResult.fallbackParagraphs,
                paragraphFallbacks: annotationResult.paragraphFallbacks
            )
            try annotation.validate()
            try Task.checkCancellation()

            let duration = try measureVerifiedDuration(audioData: audio.data, fileExtension: audio.fileExtension)

            // Final cancellation check right before touching the narration folder on disk.
            try Task.checkCancellation()
            guard !cancelledIDs.contains(request.id) else { return }

            try LocalNarrationStore.writeCompleted(
                script: request.script,
                audioData: audio.data,
                fileExtension: audio.fileExtension,
                duration: duration,
                estimatedDuration: false,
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
            if !cancelledIDs.contains(request.id) {
                updateState(id: request.id, state: .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
    }

    private func measureVerifiedDuration(audioData: Data, fileExtension: String) throws -> TimeInterval {
        let fm = FileManager.default
        let tempURL = fm.temporaryDirectory.appendingPathComponent("deepwell-local-\(UUID().uuidString).\(fileExtension)")
        defer { try? fm.removeItem(at: tempURL) }
        try audioData.write(to: tempURL)
        guard let measured = durationOf(tempURL), measured > 0 else {
            throw LocalWorkerError.badResponse("downloaded audio could not be played or measured")
        }
        return measured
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
