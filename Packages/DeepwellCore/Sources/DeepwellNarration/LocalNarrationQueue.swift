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
    var passages: [QuotePassage] = []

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
        pronunciations: [String: String],
        imageNarrations: [String: String] = [:]
    ) -> LocalNarrationJobRequest {
        let script = NarrationScript.build(
            item: item,
            body: body,
            pronunciations: pronunciations,
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice,
            imageNarrations: imageNarrations
        )
        var request = LocalNarrationJobRequest(id: id, itemID: item.id, title: item.title, folder: folder, script: script)
        if item.type == .article {
            request.passages = QuotePassage.article(ArticleBlocks.readerBody(body, item: item), title: item.title)
            if let fingerprint = try? QuotePassage.fingerprint(request.passages),
               let saved = QuoteSpeakers.load(folder, fingerprint: fingerprint) {
                request.script = saved.applying(to: script, model: LocalFishNarration.defaultModel)
            }
        }
        return request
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
        pronunciations: [String: String],
        imageNarrations: [String: String] = [:]
    ) -> LocalNarrationJobRequest {
        let script = NarrationScript.buildChapter(
            title: chapterTitle,
            body: chapterBody,
            pronunciations: pronunciations,
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice,
            imageNarrations: imageNarrations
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
    case annotating(chunk: Int, total: Int)
    case synthesising(completed: Int, total: Int)
    case done
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .annotating, .synthesising: true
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
        case .annotating(let chunk, let total):
            if total > 0 {
                return "Annotating chunk \(min(max(chunk, 1), total)) of \(total)"
            }
            return "Annotating…"
        case .synthesising(let completed, let total):
            if total > 0 {
                return "Synthesising chunk \(min(completed + 1, total)) of \(total)"
            }
            return "Synthesising…"
        case .done:
            return "Done"
        case .failed(let message):
            return message
        }
    }

    /// Determinate progress fraction in `0...1` when chunk counts are known.
    public var progress: Double? {
        switch self {
        case .queued:
            return 0
        case .annotating(let chunk, let total):
            guard total > 0 else { return nil }
            return Double(max(0, min(chunk - 1, total))) / Double(total)
        case .synthesising(let completed, let total):
            guard total > 0 else { return nil }
            return Double(max(0, min(completed, total))) / Double(total)
        case .done:
            return 1
        case .failed:
            return nil
        }
    }

    /// Shared visual status indicator used by the sidebar activity card, status bar, and queue popover rows.
    public enum StatusIndicator: Equatable, Sendable {
        case queued
        case active
        case done
        case failed
    }

    public var statusIndicator: StatusIndicator {
        switch self {
        case .queued: .queued
        case .annotating, .synthesising: .active
        case .done: .done
        case .failed: .failed
        }
    }
}

/// Decision for a click on the always-active `Queue Audio` toolbar button.
public enum QueueAudioTapAction: Equatable, Sendable {
    case enqueue
    case ignoreAlreadyActive
    case retryFailed(UUID)
    case confirmRegenerate
}

/// Pure presentation model for the Mail-style sidebar activity card and collapsed-sidebar status bar fallback.
public struct LocalNarrationActivityPresentation: Equatable, Sendable {
    public var isVisible: Bool
    public var title: String
    public var stageText: String
    public var progress: Double?
    public var footerText: String?
    public var indicator: LocalNarrationJobState.StatusIndicator
    public var compactSummary: String

    public var isError: Bool { indicator == .failed }
    public var isActive: Bool { indicator == .active }

    public init(items: [LocalNarrationQueueItem]) {
        guard !items.isEmpty else {
            self.isVisible = false
            self.title = ""
            self.stageText = ""
            self.progress = nil
            self.footerText = nil
            self.indicator = .done
            self.compactSummary = ""
            return
        }

        let active = items.first { $0.state.isActive }
        let queued = items.filter { $0.state == .queued }
        let failed = items.filter {
            if case .failed = $0.state { return true }
            return false
        }
        let done = items.filter { $0.state == .done }

        self.isVisible = true

        if let active {
            self.title = active.title
            self.stageText = active.state.statusText
            self.progress = active.state.progress
            self.indicator = .active
            var footerParts: [String] = []
            if !queued.isEmpty { footerParts.append("\(queued.count) queued") }
            if !failed.isEmpty { footerParts.append("\(failed.count) failed") }
            self.footerText = footerParts.isEmpty ? nil : footerParts.joined(separator: ", ")
            let suffix = footerParts.isEmpty ? "" : " (\(footerParts.joined(separator: ", ")))"
            self.compactSummary = "Local Audio: \(active.state.statusText)\(suffix)"
            return
        }

        if let firstQueued = queued.first {
            self.title = firstQueued.title
            self.stageText = queued.count == 1 ? "Queued" : "\(queued.count) queued"
            self.progress = 0
            self.indicator = .queued
            var footerParts: [String] = []
            if queued.count > 1 { footerParts.append("\(queued.count - 1) more queued") }
            if !failed.isEmpty { footerParts.append("\(failed.count) failed") }
            self.footerText = footerParts.isEmpty ? nil : footerParts.joined(separator: ", ")
            self.compactSummary = "Local Audio: \(queued.count) queued"
            return
        }

        if let firstFailed = failed.first {
            self.title = failed.count == 1 ? firstFailed.title : "Local Audio Failed"
            self.stageText = failed.count == 1 ? firstFailed.state.statusText : "\(failed.count) failed"
            self.progress = nil
            self.indicator = .failed
            self.footerText = failed.count > 1 ? "\(failed.count) items failed" : nil
            self.compactSummary = "Local Audio: \(failed.count) failed"
            return
        }

        let lastDone = done.last
        let imageProblems = done.compactMap(\.imageProblem)
        self.title = done.count == 1 ? (lastDone?.title ?? "Local Audio Ready") : "Local Audio Ready"
        self.stageText = done.count == 1 ? "Audio ready" : "\(done.count) items ready"
        self.progress = nil
        self.indicator = .done
        if done.count == 1 {
            self.footerText = imageProblems.first?.summary
        } else if !imageProblems.isEmpty {
            self.footerText = "\(imageProblems.count) with images that couldn't be described"
        } else {
            self.footerText = nil
        }
        self.compactSummary = "Local Audio: \(done.count) ready"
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
    public var speakerSummary: String?
    /// Set when some images have no description. The audio is still made.
    public var imageProblem: ImageNarrationProblem?
}

/// Strictly sequential FIFO background queue for Mac local Fish Audio generation.
/// Enforces at most one active job on the localhost worker at a time.
@Observable
@MainActor
public final class LocalNarrationQueue {
    public private(set) var items: [LocalNarrationQueueItem] = []

    private enum PendingSource {
        case ready(LocalNarrationJobRequest)
        case article(item: Item, body: String, folder: URL, imageBase: URL, pronunciations: [String: String])
        case bookChapter(itemID: String, chapterTitle: String, displayTitle: String, body: String, folder: URL, imageBase: URL, pronunciations: [String: String])
        case articleFile(itemID: String, title: String, itemURL: URL, folder: URL, pronunciations: [String: String])
        case bookChapterFile(itemID: String, chapterTitle: String, displayTitle: String, chapterURL: URL, folder: URL, pronunciations: [String: String])
        case bookFile(itemID: String, title: String, itemURL: URL, pronunciations: [String: String])
    }

    @ObservationIgnored private var pendingSources: [UUID: PendingSource] = [:]
    @ObservationIgnored private var retainedSources: [UUID: PendingSource] = [:]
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
    private let geminiRetryDelays: [TimeInterval]
    /// Mac: codex-bridge. Annotation tries one Codex call per article first and uses Gemini when it fails.
    private let codexBridge: CodexBridgeClient?
    private let bridgeReporter: CodexBridgeReporter
    /// False when the bridge is known to be down: the job then skips the Codex request and goes straight to Gemini
    /// (or clean text without a Gemini key), so the paused state makes no model request.
    private let shouldTryCodex: () -> Bool
    private let imageNarrationPipeline: ImageNarrationPipeline?
    private let quoteSpeakerResolver: (any QuoteSpeakerResolving)?
    /// Runs right before Fish Audio synthesis starts (used on Mac to unload in-process Gemma 4 E2B so it does not
    /// compete with Drama 3 for Metal memory).
    private let beforeSynthesis: (@Sendable () async -> Void)?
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
        geminiRetryDelays: [TimeInterval] = FishDrama3Annotator.defaultRetryDelays,
        codexBridge: CodexBridgeClient? = nil,
        bridgeReporter: @escaping CodexBridgeReporter = CodexBridgeReporting.none,
        shouldTryCodex: @escaping () -> Bool = { true },
        imageNarrationPipeline: ImageNarrationPipeline? = nil,
        quoteSpeakerResolver: (any QuoteSpeakerResolving)? = nil,
        beforeSynthesis: (@Sendable () async -> Void)? = nil,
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
        self.geminiRetryDelays = geminiRetryDelays
        self.codexBridge = codexBridge
        self.bridgeReporter = bridgeReporter
        self.shouldTryCodex = shouldTryCodex
        self.imageNarrationPipeline = imageNarrationPipeline
        self.quoteSpeakerResolver = quoteSpeakerResolver
        self.beforeSynthesis = beforeSynthesis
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
        geminiRetryDelays: [TimeInterval] = FishDrama3Annotator.defaultRetryDelays,
        codexBridge: CodexBridgeClient? = nil,
        bridgeReporter: @escaping CodexBridgeReporter = CodexBridgeReporting.none,
        shouldTryCodex: @escaping () -> Bool = { true },
        imageNarrationPipeline: ImageNarrationPipeline? = nil,
        quoteSpeakerResolver: (any QuoteSpeakerResolving)? = nil,
        beforeSynthesis: (@Sendable () async -> Void)? = nil,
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
        self.geminiRetryDelays = geminiRetryDelays
        self.codexBridge = codexBridge
        self.bridgeReporter = bridgeReporter
        self.shouldTryCodex = shouldTryCodex
        self.imageNarrationPipeline = imageNarrationPipeline
        self.quoteSpeakerResolver = quoteSpeakerResolver
        self.beforeSynthesis = beforeSynthesis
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

    /// Queues an article already loaded in the reader, describing its images first.
    public func enqueueArticle(item: Item, body: String, itemURL: URL, pronunciations: [String: String]) {
        let folder = NarrationSession.folder(forItemFile: itemURL)
        enqueue(
            .article(item: item, body: body, folder: folder,
                     imageBase: itemURL.deletingLastPathComponent(), pronunciations: pronunciations),
            itemID: item.id, title: item.title, folder: folder
        )
    }

    /// Queues a book chapter already loaded in the reader, describing its images first. `folder` is the chapter's
    /// narration folder, which sits beside the chapter file. `chapterTitle` must match the title used in playback.
    public func enqueueBookChapter(
        itemID: String, chapterTitle: String, displayTitle: String, body: String, folder: URL, pronunciations: [String: String]
    ) {
        enqueue(
            .bookChapter(itemID: itemID, chapterTitle: chapterTitle, displayTitle: displayTitle, body: body, folder: folder,
                         imageBase: folder.deletingLastPathComponent(), pronunciations: pronunciations),
            itemID: itemID, title: displayTitle, folder: folder
        )
    }

    private func enqueue(_ source: PendingSource, itemID: String, title: String, folder: URL) {
        guard !isAlreadyQueuedOrActive(folder.standardizedFileURL) else { return }
        let entry = LocalNarrationQueueItem(
            id: UUID(), itemID: itemID, title: title, folder: folder, state: .queued, workerJobID: nil, enqueuedAt: now()
        )
        pendingSources[entry.id] = source
        items.append(entry)
        onStateChange?(entry)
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

    /// Pure decision for what clicking the always-active `Queue Audio` button should do for a folder.
    public nonisolated static func queueAudioAction(
        forItem item: LocalNarrationQueueItem?,
        hasFinishedLocalAudio: Bool
    ) -> QueueAudioTapAction {
        if let item {
            if !item.state.isTerminal {
                return .ignoreAlreadyActive
            }
            if case .failed = item.state {
                return .retryFailed(item.id)
            }
        }
        return hasFinishedLocalAudio ? .confirmRegenerate : .enqueue
    }

    /// Presentation snapshot for the sidebar activity card and collapsed-sidebar status bar.
    public var activityPresentation: LocalNarrationActivityPresentation {
        LocalNarrationActivityPresentation(items: items)
    }

    /// True if `id` is a failed job that can be retried directly in place.
    public func canRetry(id: UUID) -> Bool {
        guard let item = items.first(where: { $0.id == id }),
              case .failed = item.state else { return false }
        return retainedSources[id] != nil
    }

    /// Re-queues a failed job in place, reusing any cached annotations and completed audio chunks on disk.
    public func retry(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              case .failed = items[idx].state,
              let source = retainedSources[id] else { return }
        let folderKey = items[idx].folder.standardizedFileURL
        guard !isAlreadyQueuedOrActive(folderKey) else { return }
        cancelledIDs.remove(id)
        pendingSources[id] = source
        items[idx].state = .queued
        items[idx].workerJobID = nil
        items[idx].imageProblem = nil
        onStateChange?(items[idx])
        startIfNeeded()
    }

    /// Removes terminal (`.done` or `.failed`) entries for `folder` before re-enqueuing a fresh regeneration.
    public func clearTerminal(forFolder folder: URL) {
        let folderKey = folder.standardizedFileURL
        let removedIDs = items.filter { $0.folder.standardizedFileURL == folderKey && $0.state.isTerminal }.map(\.id)
        for id in removedIDs { retainedSources.removeValue(forKey: id) }
        items.removeAll { $0.folder.standardizedFileURL == folderKey && $0.state.isTerminal }
    }

    /// Clears local audio (and optionally cached annotations) for `folder` and removes stale terminal
    /// queue entries only after the reset succeeds. Propagates any file deletion failure.
    public func prepareRegenerate(forFolder folder: URL, clearAnnotations: Bool) throws {
        let folderKey = folder.standardizedFileURL
        guard !isAlreadyQueuedOrActive(folderKey) else { return }

        if clearAnnotations {
            try LocalNarrationStore.clearLocalAudioAndAnnotations(in: folder)
        } else {
            try LocalNarrationStore.clearLocalAudio(in: folder)
        }
        clearTerminal(forFolder: folder)
    }

    /// Clears local audio (and optionally cached annotations) for `request.folder` and enqueues `request` fresh.
    /// Propagates any file deletion failure without enqueuing.
    public func regenerate(_ request: LocalNarrationJobRequest, clearAnnotations: Bool) throws {
        let folderKey = request.folder.standardizedFileURL
        guard !isAlreadyQueuedOrActive(folderKey) else { return }
        try prepareRegenerate(forFolder: request.folder, clearAnnotations: clearAnnotations)
        enqueue([request])
    }

    /// Cancels a pending queued item (removing it so it never starts) or cancels the currently active item.
    public func cancel(id: UUID) {
        cancelledIDs.insert(id)
        if activeItemID == id {
            let workerJobID = items.first { $0.id == id }?.workerJobID
            activeJobTask?.cancel()
            pendingSources.removeValue(forKey: id)
            retainedSources.removeValue(forKey: id)
            items.removeAll { $0.id == id }
            if let workerJobID, let url = baseURLProvider() {
                let client = LocalFishWorkerClient(baseURL: url, transport: transport)
                Task { await client.cancelJob(jobID: workerJobID) }
            }
            return
        }
        guard let idx = items.firstIndex(where: { $0.id == id && $0.state == .queued }) else { return }
        pendingSources.removeValue(forKey: id)
        retainedSources.removeValue(forKey: id)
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
        let failedIDs = items.compactMap { item -> UUID? in
            if case .failed = item.state { return item.id }
            return nil
        }
        for id in failedIDs {
            retainedSources.removeValue(forKey: id)
        }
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
            retainedSources[next.id] = source
            activeItemID = next.id
            let jobTask = Task<Void, Never> { @MainActor [weak self] in
                await self?.runSource(id: next.id, source: source)
            }
            activeJobTask = jobTask
            await jobTask.value
            activeJobTask = nil
            activeItemID = nil
            if let current = items.first(where: { $0.id == next.id }), current.state == .done {
                retainedSources.removeValue(forKey: next.id)
            }
        }
    }

    private func runSource(id: UUID, source: PendingSource) async {
        do {
            let request: LocalNarrationJobRequest
            switch source {
            case .ready(let req):
                request = req
            case .article(let item, let body, let folder, let imageBase, let pronunciations):
                request = try await articleRequest(
                    id: id, item: item, body: body, folder: folder, imageBase: imageBase, pronunciations: pronunciations)
            case .bookChapter(let itemID, let chapterTitle, let displayTitle, let body, let folder, let imageBase, let pronunciations):
                request = try await chapterRequest(
                    id: id, itemID: itemID, chapterTitle: chapterTitle, displayTitle: displayTitle, body: body,
                    folder: folder, imageBase: imageBase, pronunciations: pronunciations)
            case .articleFile(_, _, let itemURL, let folder, let pronunciations):
                let doc = try await Task.detached { () throws -> ItemDocument in
                    try await ICloudPlaceholder.ensureLocal(itemURL)
                    let raw = try String(contentsOf: itemURL, encoding: .utf8)
                    return try FrontmatterCodec.decode(raw)
                }.value
                try Task.checkCancellation()
                guard !cancelledIDs.contains(id) else { return }
                request = try await articleRequest(
                    id: id, item: doc.item, body: doc.body, folder: folder,
                    imageBase: itemURL.deletingLastPathComponent(), pronunciations: pronunciations)
            case .bookChapterFile(let itemID, let chapterTitle, let displayTitle, let chapterURL, let folder, let pronunciations):
                let body = try await Task.detached { () throws -> String in
                    try await ICloudPlaceholder.ensureLocal(chapterURL)
                    return try String(contentsOf: chapterURL, encoding: .utf8)
                }.value
                try Task.checkCancellation()
                guard !cancelledIDs.contains(id) else { return }
                request = try await chapterRequest(
                    id: id, itemID: itemID, chapterTitle: chapterTitle, displayTitle: displayTitle, body: body,
                    folder: folder, imageBase: chapterURL.deletingLastPathComponent(), pronunciations: pronunciations)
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

    private func articleRequest(
        id: UUID, item: Item, body: String, folder: URL, imageBase: URL, pronunciations: [String: String]
    ) async throws -> LocalNarrationJobRequest {
        let images = try await resolveImageNarrations(id: id, body: ArticleBlocks.readerBody(body, item: item), title: item.title, folder: folder, imageBase: imageBase)
        return .article(id: id, item: item, body: body, folder: folder, pronunciations: pronunciations, imageNarrations: images)
    }

    private func chapterRequest(
        id: UUID, itemID: String, chapterTitle: String, displayTitle: String, body: String, folder: URL, imageBase: URL,
        pronunciations: [String: String]
    ) async throws -> LocalNarrationJobRequest {
        let images = try await resolveImageNarrations(id: id, body: body, title: chapterTitle, folder: folder, imageBase: imageBase)
        return .chapter(id: id, itemID: itemID, chapterTitle: chapterTitle, displayTitle: displayTitle, chapterBody: body,
                        folder: folder, pronunciations: pronunciations, imageNarrations: images)
    }

    /// Describes the item's images and records on its queue entry how many failed. Throws when the job was cancelled.
    private func resolveImageNarrations(
        id: UUID,
        body: String,
        title: String,
        folder: URL,
        imageBase: URL
    ) async throws -> [String: String] {
        guard let pipeline = imageNarrationPipeline else {
            return ImageNarrationSidecar.load(from: folder)?.spokenNarrations ?? [:]
        }
        let outcome = try await pipeline.prepareNarrations(
            for: ArticleBlocks.blocks(for: body, title: title),
            folder: folder,
            imageBase: imageBase,
            now: now()
        )
        try Task.checkCancellation()
        guard !cancelledIDs.contains(id) else { throw CancellationError() }
        if let idx = items.firstIndex(where: { $0.id == id }), items[idx].imageProblem != outcome.problem {
            items[idx].imageProblem = outcome.problem
            onStateChange?(items[idx])
        }
        return outcome.narrations
    }

    private func process(_ request: LocalNarrationJobRequest) async {
        guard !cancelledIDs.contains(request.id) else { return }
        guard !request.script.words.isEmpty, !request.script.chunks.isEmpty, !request.script.plainText.isEmpty else {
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

        var request = request
        if request.passages.contains(where: { $0.quote_id != nil }) {
            let summary: String?
            do {
                let fingerprint = try QuotePassage.fingerprint(request.passages)
                let saved: QuoteSpeakers?
                if let cached = QuoteSpeakers.load(request.folder, fingerprint: fingerprint) {
                    saved = cached
                } else if let resolver = quoteSpeakerResolver {
                    let speakers = try await resolver.speakers(for: request.passages)
                    try Task.checkCancellation()
                    guard !cancelledIDs.contains(request.id) else { return }
                    let fresh = QuoteSpeakers(fingerprint: fingerprint, speakers: speakers)
                    try fresh.save(request.folder)
                    saved = fresh
                } else {
                    saved = nil
                }
                if let saved {
                    request.script = saved.applying(to: request.script, model: LocalFishNarration.defaultModel)
                    summary = saved.summary
                } else {
                    summary = nil
                }
            } catch {
                guard !Task.isCancelled, !cancelledIDs.contains(request.id) else { return }
                summary = "Using the narrator for quotes. " + error.localizedDescription
            }
            if let summary, let index = items.firstIndex(where: { $0.id == request.id }) {
                items[index].speakerSummary = summary
                onStateChange?(items[index])
            }
        }

        let rawModel = annotatorModelProvider().trimmingCharacters(in: .whitespacesAndNewlines)
        let annotatorModel = rawModel.isEmpty ? LocalFishNarration.defaultAnnotatorModel : rawModel
        let promptVersion = LocalFishNarration.annotatorPromptVersion
        // With a bridge configured, Gemini requests are API fallbacks: count each one once Codex has been passed over.
        let codexPassedOver = CodexPassedOver()
        let reporter = bridgeReporter
        let annotator = FishDrama3Annotator(
            keys: geminiKeys,
            transport: geminiTransport,
            retryDelays: geminiRetryDelays,
            onGeminiRequest: { if codexPassedOver.value { await reporter(.api(provider: "Gemini")) } }
        )
        let totalChunks = request.script.chunks.count

        let completedIndices = LocalNarrationStore.completedChunkIndices(
            for: request.script,
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice,
            in: request.folder
        )
        let missingIndices = request.script.chunks.indices.filter { !completedIndices.contains($0) }

        // The model named in the golden set: Codex once any chunk of this job was annotated by Codex.
        var bundleModel = annotatorModel
        let codexModel = FishDrama3Annotator.codexAnnotatorModel
        var chunkAnnotations: [Int: FishDrama3ParagraphResult] = [:]
        for (i, chunk) in request.script.chunks.enumerated() {
            if let cached = LocalNarrationStore.loadCachedAnnotation(
                sourceText: chunk.text,
                annotatorModel: annotatorModel,
                promptVersion: promptVersion,
                in: request.folder
            ) {
                chunkAnnotations[i] = cached.asParagraphResult(index: i)
            } else if codexBridge != nil, let cached = LocalNarrationStore.loadCachedAnnotation(
                sourceText: chunk.text,
                annotatorModel: codexModel,
                promptVersion: promptVersion,
                in: request.folder
            ) {
                chunkAnnotations[i] = cached.asParagraphResult(index: i)
                bundleModel = codexModel
            }
        }

        func persistGoldenSet(fishSettings: [String: JSONValue]) throws {
            let ordered: [FishDrama3ParagraphResult] = request.script.chunks.enumerated().map { i, chunk in
                if let existing = chunkAnnotations[i] { return existing }
                if let cached = LocalNarrationStore.loadCachedAnnotation(
                    sourceText: chunk.text,
                    annotatorModel: annotatorModel,
                    promptVersion: promptVersion,
                    in: request.folder
                ) {
                    return cached.asParagraphResult(index: i)
                }
                let clean = FishDrama3Annotator.stripMarkdownEmphasis(chunk.text)
                return FishDrama3ParagraphResult(
                    index: i,
                    sourceText: chunk.text,
                    cleanText: clean,
                    annotatedText: clean,
                    synthesisText: clean,
                    usedFallback: false,
                    fallbackReason: nil,
                    attempts: 0
                )
            }
            let result = FishDrama3AnnotationResult(
                paragraphs: ordered,
                annotatorModel: bundleModel,
                promptVersion: promptVersion
            )
            let bundle = LocalNarrationAnnotationBundle(
                sourceText: request.script.plainText,
                annotatedText: result.annotatedText,
                annotatorModel: bundleModel,
                promptVersion: promptVersion,
                fishSettings: fishSettings,
                fallbackParagraphs: result.fallbackParagraphs,
                paragraphFallbacks: result.paragraphFallbacks
            )
            try bundle.validate()
            try LocalNarrationStore.writeGoldenSet(
                script: request.script,
                annotation: bundle,
                fishModel: LocalFishNarration.defaultModel,
                to: request.folder,
                createdAt: now()
            )
        }

        do {
            if missingIndices.isEmpty {
                try Task.checkCancellation()
                guard !cancelledIDs.contains(request.id) else { return }
                if !chunkAnnotations.isEmpty {
                    try persistGoldenSet(fishSettings: [:])
                }
                updateState(id: request.id, state: .done)
                return
            }

            var completedCount = completedIndices.count
            var lastFishSettings: [String: JSONValue] = [:]

            // Codex first: one call for every chunk that still needs audio and has no saved annotation.
            if let bridge = codexBridge {
                let needed = missingIndices.filter { chunkAnnotations[$0] == nil }
                if !needed.isEmpty, !shouldTryCodex() {
                    codexPassedOver.value = true
                } else if let first = needed.first {
                    updateState(id: request.id, state: .annotating(chunk: first + 1, total: totalChunks))
                    do {
                        let results = try await FishDrama3Annotator.annotateArticleWithCodex(
                            chunks: needed.map { (index: $0, text: request.script.chunks[$0].text) },
                            bridge: bridge,
                            reporter: bridgeReporter
                        )
                        try Task.checkCancellation()
                        guard !cancelledIDs.contains(request.id) else { return }
                        bundleModel = codexModel
                        let createdAt = now()
                        for r in results {
                            chunkAnnotations[r.index] = r
                            try? LocalNarrationStore.saveCachedAnnotation(
                                CachedChunkAnnotation(paragraph: r, annotatorModel: codexModel,
                                                      promptVersion: promptVersion, createdAt: createdAt),
                                in: request.folder
                            )
                        }
                        try? persistGoldenSet(fishSettings: lastFishSettings)
                    } catch is CodexBridgeError {
                        // Gemini (or clean text without a Gemini key) annotates chunk by chunk below, as before.
                        codexPassedOver.value = true
                    }
                }
            }

            let firstIndex = missingIndices[0]
            if chunkAnnotations[firstIndex] == nil {
                updateState(id: request.id, state: .annotating(chunk: firstIndex + 1, total: totalChunks))
                let ann = try await Self.obtainAndCacheAnnotation(
                    chunkIndex: firstIndex,
                    sourceText: request.script.chunks[firstIndex].text,
                    annotator: annotator,
                    modelID: annotatorModel,
                    promptVersion: promptVersion,
                    folder: request.folder,
                    createdAt: now()
                )
                try Task.checkCancellation()
                guard !cancelledIDs.contains(request.id) else { return }
                chunkAnnotations[firstIndex] = ann
                if ann.fallbackReason != "missing_api_key" {
                    try? persistGoldenSet(fishSettings: lastFishSettings)
                }
            }

            // Release in-process Gemma 4 E2B before Fish Audio synthesis starts so they don't compete for Metal memory.
            await beforeSynthesis?()

            for k in 0..<missingIndices.count {
                try Task.checkCancellation()
                guard !cancelledIDs.contains(request.id) else { return }

                let chunkIndex = missingIndices[k]
                let currentAnnotation: FishDrama3ParagraphResult
                if let existing = chunkAnnotations[chunkIndex] {
                    currentAnnotation = existing
                } else {
                    updateState(id: request.id, state: .annotating(chunk: chunkIndex + 1, total: totalChunks))
                    let ann = try await Self.obtainAndCacheAnnotation(
                        chunkIndex: chunkIndex,
                        sourceText: request.script.chunks[chunkIndex].text,
                        annotator: annotator,
                        modelID: annotatorModel,
                        promptVersion: promptVersion,
                        folder: request.folder,
                        createdAt: now()
                    )
                    try Task.checkCancellation()
                    guard !cancelledIDs.contains(request.id) else { return }
                    chunkAnnotations[chunkIndex] = ann
                    if ann.fallbackReason != "missing_api_key" {
                        try? persistGoldenSet(fishSettings: lastFishSettings)
                    }
                    currentAnnotation = ann
                }

                // 1-chunk lookahead: annotate chunk k+1 in parallel while Fish synthesises chunk k.
                var lookaheadTask: Task<FishDrama3ParagraphResult, Error>?
                if k + 1 < missingIndices.count {
                    let nextIndex = missingIndices[k + 1]
                    if chunkAnnotations[nextIndex] == nil {
                        let nextText = request.script.chunks[nextIndex].text
                        let folder = request.folder
                        let timestamp = now()
                        lookaheadTask = Task {
                            try await Self.obtainAndCacheAnnotation(
                                chunkIndex: nextIndex,
                                sourceText: nextText,
                                annotator: annotator,
                                modelID: annotatorModel,
                                promptVersion: promptVersion,
                                folder: folder,
                                createdAt: timestamp
                            )
                        }
                    }
                }

                updateState(id: request.id, state: .synthesising(completed: completedCount, total: totalChunks))

                let synthesisText = QuoteCueAudio.fishSynthesisText(
                    for: currentAnnotation.synthesisText,
                    isQuote: request.script.chunks[chunkIndex].isQuote
                )
                let synthesisParagraphs = synthesisText
                    .components(separatedBy: "\n\n")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }

                do {
                    let jobID = try await client.submitJob(
                        itemID: request.itemID,
                        title: request.title,
                        text: synthesisText,
                        paragraphs: synthesisParagraphs.isEmpty ? [synthesisText] : synthesisParagraphs,
                        voice: request.script.chunks[chunkIndex].voiceOverride
                    )
                    try Task.checkCancellation()
                    guard !cancelledIDs.contains(request.id) else {
                        lookaheadTask?.cancel()
                        await client.cancelJob(jobID: jobID)
                        return
                    }
                    setWorkerJobID(id: request.id, workerJobID: jobID)

                    var finalStatus: LocalWorkerJobStatus?
                    while true {
                        try Task.checkCancellation()
                        guard !cancelledIDs.contains(request.id) else {
                            lookaheadTask?.cancel()
                            await client.cancelJob(jobID: jobID)
                            return
                        }
                        let status = try await client.jobStatus(jobID: jobID)
                        try Task.checkCancellation()

                        switch status.status.lowercased() {
                        case "queued", "annotating", "rendering", "synthesizing", "synthesising", "encoding", "postprocessing":
                            break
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

                    guard let completed = finalStatus else {
                        lookaheadTask?.cancel()
                        return
                    }
                    let audio = try await client.downloadAudio(
                        jobID: jobID,
                        audioURL: completed.audioURL,
                        fallbackFormat: completed.audioFormat
                    )
                    try Task.checkCancellation()

                    let duration = try measureVerifiedDuration(audioData: audio.data, fileExtension: audio.fileExtension)

                    // Final cancellation check right before touching the narration folder on disk.
                    try Task.checkCancellation()
                    guard !cancelledIDs.contains(request.id) else {
                        lookaheadTask?.cancel()
                        return
                    }

                    try LocalNarrationStore.writeChunk(
                        script: request.script,
                        chunkIndex: chunkIndex,
                        audioData: audio.data,
                        fileExtension: audio.fileExtension,
                        duration: duration,
                        estimatedDuration: false,
                        model: LocalFishNarration.defaultModel,
                        voice: LocalFishNarration.defaultVoice,
                        to: request.folder,
                        createdAt: now()
                    )
                    if !completed.fishSettings.isEmpty {
                        lastFishSettings = completed.fishSettings
                    }
                    completedCount += 1
                    setWorkerJobID(id: request.id, workerJobID: nil)
                    try persistGoldenSet(fishSettings: lastFishSettings)
                } catch is CancellationError {
                    lookaheadTask?.cancel()
                    throw CancellationError()
                } catch {
                    if cancelledIDs.contains(request.id) {
                        lookaheadTask?.cancel()
                        return
                    }
                    // On Fish synthesis failure, let the single in-flight lookahead Gemini call settle so
                    // its paid result is persisted to the annotation cache and reflected in golden-set files.
                    if let lookahead = lookaheadTask, k + 1 < missingIndices.count {
                        if let settled = try? await lookahead.value {
                            chunkAnnotations[missingIndices[k + 1]] = settled
                        }
                    }
                    if chunkAnnotations.values.contains(where: { $0.fallbackReason != "missing_api_key" }) {
                        try? persistGoldenSet(fishSettings: lastFishSettings)
                    }
                    throw error
                }

                if let lookahead = lookaheadTask, k + 1 < missingIndices.count {
                    let nextIndex = missingIndices[k + 1]
                    let nextAnnotation = try await lookahead.value
                    try Task.checkCancellation()
                    guard !cancelledIDs.contains(request.id) else { return }
                    chunkAnnotations[nextIndex] = nextAnnotation
                    if nextAnnotation.fallbackReason != "missing_api_key" {
                        try? persistGoldenSet(fishSettings: lastFishSettings)
                    }
                }
            }

            try Task.checkCancellation()
            guard !cancelledIDs.contains(request.id) else { return }
            try persistGoldenSet(fishSettings: lastFishSettings)
            updateState(id: request.id, state: .done)
        } catch is CancellationError {
            // Cancelled by user; item was already removed in cancel(id:).
        } catch {
            if !cancelledIDs.contains(request.id) {
                updateState(id: request.id, state: .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
    }

    private nonisolated static func obtainAndCacheAnnotation(
        chunkIndex: Int,
        sourceText: String,
        annotator: FishDrama3Annotator,
        modelID: String,
        promptVersion: String,
        folder: URL,
        createdAt: Date
    ) async throws -> FishDrama3ParagraphResult {
        if let cached = LocalNarrationStore.loadCachedAnnotation(
            sourceText: sourceText,
            annotatorModel: modelID,
            promptVersion: promptVersion,
            in: folder
        ) {
            return cached.asParagraphResult(index: chunkIndex)
        }

        let result = try await annotator.annotateChunk(
            index: chunkIndex,
            text: sourceText,
            modelID: modelID,
            promptVersion: promptVersion
        )
        try Task.checkCancellation()

        // Persist immediately on return for both successful annotations and verbatim/markup fallbacks,
        // but do not cache `missing_api_key` skips so adding a Gemini key later annotates cleanly.
        if result.fallbackReason != "missing_api_key" {
            let entry = CachedChunkAnnotation(paragraph: result, annotatorModel: modelID,
                                              promptVersion: promptVersion, createdAt: createdAt)
            try LocalNarrationStore.saveCachedAnnotation(entry, in: folder)
        }
        return result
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

    private func setWorkerJobID(id: UUID, workerJobID: String?) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].workerJobID = workerJobID
    }
}

/// Set once a narration job has passed over Codex (failed or skipped), so its Gemini requests count as API fallbacks.
private final class CodexPassedOver: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
