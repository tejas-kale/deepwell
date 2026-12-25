import Foundation
import Observation
import DeepwellModel
import DeepwellLibrary
import DeepwellIndex
import DeepwellMenu
import DeepwellMagazines
import DeepwellCuration
import DeepwellUI
import DeepwellNarration

/// The phone's view of the library: the per-device SQLite index (Application Support, built from the container and
/// kept current by `LibraryWatcher`'s NSMetadataQuery) and the active Current Focus.
@Observable
@MainActor
final class FocusLibrary {
    let location: LibraryLocation
    var folder: URL { location.url }

    /// nil until Current Focus has loaded once.
    private(set) var focus: CurrentFocus?
    /// The bundle limits and reading speed set on the Mac, from the iCloud key-value store.
    private(set) var sizing = FocusSizing(store: NSUbiquitousKeyValueStore.default)

    // Library tab (ticket 19): the whole index, filtered and searched like the Mac's list.
    /// Full-text search over the per-device index (title, author, tags, body); empty lists everything.
    var searchText = "" { didSet { if searchText != oldValue { reloadLibrary() } } }
    var filter = ItemFilter() { didSet { if filter != oldValue { reloadLibrary() } } }
    private(set) var libraryItems: [IndexedItem] = []
    private(set) var tagSummaries: [TagSummary] = []
    private(set) var errorMessage: String?
    /// True until the first index sync after launch has finished: rows for items not indexed yet say "Loading".
    private(set) var isIndexing = true
    /// Number of evicted iCloud files still downloading as of the latest sync pass.
    private(set) var pendingDownloads = 0
    /// Ticket 20: issues handed to the Mac (a `.pending.json` marker) that have no articles yet: "Splitting on Mac".
    private(set) var pendingIssues: [PendingIssue] = []
    /// Ticket 17: how each Current Focus item's files stand on this device (kept downloaded for offline use), by item id.
    private(set) var pinStates: [String: OfflinePins.State] = [:]

    @ObservationIgnored private var byID: [String: IndexedItem] = [:]
    private(set) var allItems: [Item] = []
    private(set) var focusSession: FocusSession?
    private(set) var index: LibraryIndex?
    private(set) var annotationsModel: LibraryAnnotationsModel?
    private(set) var annotationsRevision = 0
    @ObservationIgnored private var sizingObserver: NSObjectProtocol?
    @ObservationIgnored private var sync: LibrarySync?
    @ObservationIgnored private var watcher: LibraryWatcher?
    @ObservationIgnored private var menuPresenter: SharedFilePresenter?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var pinTask: Task<Void, Never>?
    @ObservationIgnored private var pinned: [OfflinePins.Pin] = []

    @ObservationIgnored private let onSynced: @MainActor () -> Void
    @ObservationIgnored private let onFocusLoaded: @MainActor () -> Void

    /// `onSynced`: after each index sync (files arrived or changed), e.g. to tag what this device captured.
    /// `onFocusLoaded`: when the active focus changes, e.g. to schedule the reading nudge.
    init(location: LibraryLocation, onSynced: @escaping @MainActor () -> Void = {},
         onFocusLoaded: @escaping @MainActor () -> Void = {}) {
        self.location = location
        self.onSynced = onSynced
        self.onFocusLoaded = onFocusLoaded
        sizingObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadSizing() }
        }
        NSUbiquitousKeyValueStore.default.synchronize()
        reloadSizing()
        do {
            let index = try LibraryIndex(url: LibraryIndex.defaultIndexURL())
            self.index = index
            self.sync = LibrarySync(root: location.url, index: index)
            self.annotationsModel = LibraryAnnotationsModel(index: index, library: location.url)
            focusSession = FocusSession(index: index, location: location) { [weak self] in self?.updateFocus() }
        } catch {
            errorMessage = "Could not open the index: \(error.localizedDescription)"
            return
        }
        reloadItems()
        scheduleSync()
        watcher = LibraryWatcher(location: location, onChange: { [weak self] in
            Task { @MainActor in self?.scheduleSync() }
        }, onConflicts: { [weak self] urls in
            // Background queue: merge each item's iCloud conflict versions into the current file (ticket 13's rules).
            // Ticket 19: each version's tags are replayed through the tag-ops log first.
            var failures: [String] = []
            let ops = TagOpsLog(library: location.url).load()
            for url in urls {
                do { try ConflictResolver.resolve(url, tagOps: ops) } catch { failures.append(url.lastPathComponent) }
            }
            Task { @MainActor in
                if !failures.isEmpty { self?.errorMessage = "Could not merge iCloud conflicts in: \(failures.joined(separator: ", "))" }
                self?.scheduleSync()
            }
        }, onSharedStateChange: { [weak self] in
            Task { @MainActor in
                self?.focusSession?.refresh()
                self?.annotationsRevision += 1
            }
        })
        // Also observe legacy picks written to menu.json.
        menuPresenter = SharedFilePresenter(url: MenuStore.url(inLibrary: location.url)) { [weak self] in
            Task { @MainActor in self?.focusSession?.refresh() }
        }
    }

    func stop() {
        if let sizingObserver { NotificationCenter.default.removeObserver(sizingObserver) }
        sizingObserver = nil
        watcher?.stop(); watcher = nil
        menuPresenter?.stop(); menuPresenter = nil
        focusSession?.stop()
        syncTask?.cancel(); pinTask?.cancel()
    }

    func entry(id: String) -> IndexedItem? { byID[id] }
    func fileURL(for entry: IndexedItem) -> URL { folder.appendingPathComponent(entry.relativePath) }

    /// Foreground, pull to refresh: re-scan the files and re-read the pick.
    func refresh() {
        NSUbiquitousKeyValueStore.default.synchronize()
        reloadSizing()
        scheduleSync()
        focusSession?.refresh()
        pinned = []   // ask iCloud again: it may have evicted something while the app was away
    }

    /// A new reading speed changes the minutes in the queue, so the focus is worked out again.
    private func reloadSizing() {
        let latest = FocusSizing(store: NSUbiquitousKeyValueStore.default)
        guard latest != sizing else { return }
        sizing = latest
        focus = focus?.updating(items: allItems, wordsPerMinute: latest.wordsPerMinute)
    }

    /// The reader wrote status or progress: show it in the queue now, without waiting for the watcher.
    func itemChanged() {
        reloadItems()
        scheduleSync()
    }

    private func scheduleSync() {
        guard let sync else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            let result: Result<SyncReport, Error> = await Task.detached { Result { try sync.sync() } }.value
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let report):
                self.pendingDownloads = report.placeholders
            case .failure(let e):
                self.errorMessage = "Sync failed: \(e.localizedDescription)"
            }
            self.isIndexing = false
            self.reloadItems()
            self.loadPendingIssues()
            self.onSynced()
        }
    }

    /// Markers in `issues/` whose issue has no article in the index. Reading a marker evicted on this device downloads
    /// it (it's tiny); without it the row still shows, titled by the file name.
    private func loadPendingIssues() {
        let folder = folder
        let split = Set(allItems.filter { $0.type == .magazineArticle }.compactMap(\.issueID))
        Task { [weak self] in
            let list = await Task.detached { () -> [PendingIssue] in
                PendingIssue.markerIDs(inLibrary: folder).filter { !split.contains($0) }.map { id in
                    PendingIssue.read(issueID: id, inLibrary: folder)
                        ?? PendingIssue(issueID: id, file: id, title: IssueStore.url(for: id, in: folder)?
                            .deletingPathExtension().lastPathComponent ?? "Magazine issue")
                }
            }.value
            self?.pendingIssues = list.sorted { ($0.sharedAt ?? .distantPast) > ($1.sharedAt ?? .distantPast) }
        }
    }

    private func updateFocus() {
        guard let snapshot = focusSession?.snapshot else { return }
        focus = CurrentFocus(queue: snapshot.queue, items: allItems, wordsPerMinute: sizing.wordsPerMinute)
        pinFocus()
        onFocusLoaded()
    }

    /// Offline pinning (ticket 17): when the queue or the items' paths change (or when new narration files arrive
    /// from iCloud), asks iCloud to download each queue item's `.md` and `.narration/` folders (including book chapter
    /// sidecars), then checks back (3 s, backing off to a minute) until all are local, asking again for anything still
    /// not downloading.
    private func pinFocus(force: Bool = false) {
        let pins = OfflinePins.pins(queue: focus?.queue, relativePaths: byID.mapValues(\.relativePath), library: folder)
        guard force || pins != pinned else { return }
        pinned = pins
        pinTask?.cancel()
        guard !pins.isEmpty else { pinStates = [:]; return }
        pinTask = Task { [weak self] in
            var delay: Double = 3
            var ask = pins
            while !Task.isCancelled {
                let request = ask
                let states = await Task.detached { () -> [String: OfflinePins.State] in
                    request.forEach { OfflinePins.request($0) }
                    return Dictionary(pins.map { ($0.itemID, OfflinePins.state(of: $0)) }, uniquingKeysWith: { a, _ in a })
                }.value
                guard let self, !Task.isCancelled else { return }
                self.pinStates = states
                ask = pins.filter { states[$0.itemID] == .notDownloaded }
                guard states.values.contains(where: { $0 != .downloaded }) else { return }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(60, delay * 2)
            }
        }
    }

    private func reloadItems() {
        guard let index else { return }
        do {
            let list = try index.list()
            allItems = list.map(\.item)
            byID = Dictionary(list.map { ($0.item.id, $0) }, uniquingKeysWith: { a, _ in a })
            focus = focus?.updating(items: allItems, wordsPerMinute: sizing.wordsPerMinute)
            pinFocus(force: true)
        } catch {
            errorMessage = "Query failed: \(error.localizedDescription)"
        }
        annotationsModel?.reload()
        annotationsRevision += 1
        reloadLibrary()
    }

    /// The Library tab's rows and the tag list, from the index (`search` lists everything for an empty query).
    private func reloadLibrary() {
        guard let index else { return }
        do {
            tagSummaries = try index.tagSummaries()
            if let tag = filter.tag, !tagSummaries.contains(where: { $0.name == tag }) { filter.tag = nil; return }
            libraryItems = try index.search(searchText, filter: filter)
        } catch {
            errorMessage = "Query failed: \(error.localizedDescription)"
        }
    }
}

extension FocusLibrary: TagsModel {
    /// Tag curation on the phone (ticket 19): `TagCurator` appends the op to `.deepwell/tag-ops.jsonl` under this
    /// device's name, rewrites the affected files (coordinated) and refreshes their index rows.
    @discardableResult
    func curate(_ action: (TagCurator) throws -> CurationResult) -> CurationResult? {
        guard let index else { return nil }
        let result: CurationResult?
        do {
            let ran = try action(TagCurator(root: folder, index: index, device: SharedConfig.deviceName))
            errorMessage = ran.failed.isEmpty ? nil
                : "\(ran.failed.count) file(s) could not be updated: \(ran.failed.keys.sorted().joined(separator: ", "))"
            result = ran
        } catch {
            errorMessage = "Tag change failed: \(error.localizedDescription)"
            result = nil
        }
        reloadItems()
        return result
    }

    /// "Show Items" in the tag list: the Library filtered to that tag.
    func showItems(tagged tag: String) {
        searchText = ""
        filter = ItemFilter(tag: tag)
    }
}

/// Calls `onChange` when the file at `url` is written by another process (iCloud delivering a new version).
final class SharedFilePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let onChange: @Sendable () -> Void

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.onChange = onChange
        super.init()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
        NSFileCoordinator.addFilePresenter(self)
    }

    func presentedItemDidChange() { onChange() }
    func presentedItemDidGain(_ version: NSFileVersion) { onChange() }
    func stop() { NSFileCoordinator.removeFilePresenter(self) }
}
