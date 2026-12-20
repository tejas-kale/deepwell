import AppKit
import Foundation
import Observation
import SwiftUI
import DeepwellUI
import DeepwellLibrary
import DeepwellCapture
import DeepwellTagging
import DeepwellPodcasts
import DeepwellMagazines
import DeepwellModel
import DeepwellIndex
import DeepwellNarration

@Observable
@MainActor
final class AppModel {
    /// `opening`: resolving the iCloud container (off the main thread). `migrating`: the one-time move of the old
    /// library folder into the container (docs/storage.md). `ready`: the library is open.
    enum Phase: Equatable { case opening, migrating, ready(LibraryLocation) }

    private(set) var phase: Phase = .opening
    var libraryFolder: URL? { if case .ready(let loc) = phase { loc.url } else { nil } }
    var location: LibraryLocation? { if case .ready(let loc) = phase { loc } else { nil } }
    private(set) var recentSaves: [URL] = []
    var errorMessage: String?
    /// Storage problems shown above the library: iCloud signed out, a migration not finished, an unreachable old folder.
    private(set) var banner: StorageBanner?
    /// The open library's model. Made here, once per location: a SwiftUI view's `init` runs on every redraw, and each
    /// `LibraryModel` starts a full scan and an iCloud query.
    private(set) var library: LibraryModel?
    /// Active three-column split layout, shared between `LibraryView` and the View menu checkmarks.
    var columnVisibility: NavigationSplitViewVisibility = .all

    private let folderStore = LibraryFolderStore()
    /// The pre-ticket-13 picked folder; read only as the migration source.
    private let legacy = LegacyLibraryBookmark(storage: UserDefaultsBookmarkStorage())
    private var opening = false
    private var identityObserver: NSObjectProtocol?
    private let inbox = CaptureInbox(directory: SharedConfig.inboxDirectory)
    private var timer: Timer?
    private let links = SharedLinkIngestor()
    private var resolvingLinks = false
    private var linkRetryAfter = Date.distantPast
    private var epubQueue: [(url: URL, scoped: Bool)] = []
    private var importingEPUBs = false
    let tagging: TaggingController
    let transcription: TranscriptionController
    let magazines: MagazineController
    let kindle = KindleController()
    let localNarration = LocalNarrationQueue(workerURLString: { Preferences.shared.localFishWorkerURL })

    init() {
        MacKeys.migrate()   // ticket 16: before any controller reads a key
        tagging = TaggingController(library: folderStore)
        transcription = TranscriptionController(folderStore: folderStore)
        let tagging = self.tagging
        magazines = MagazineController(library: folderStore) { tagging.kick() }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.drainInbox() }
        }
        // Signing in or out of iCloud (or switching account) moves the library: open it again.
        identityObserver = NotificationCenter.default.addObserver(forName: .NSUbiquityIdentityDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.openLibrary() }
        }
        openLibrary()
    }

    /// Resolves the container and runs any pending migration off the main thread, then opens the library.
    func openLibrary() {
        guard !opening else { return }
        opening = true
        let store = folderStore, legacy = legacy
        Task { @MainActor [self] in
            defer { opening = false }
            let result = await Task.detached {
                LibraryOpener.open(store: store, legacy: legacy, willMigrate: {
                    Task { @MainActor in if self.phase == .opening { self.phase = .migrating } }
                })
            }.value
            banner = StorageBanner(result)
            let wasReady = location != nil
            if library?.location != result.location {
                library = LibraryModel(location: result.location, onLibraryChange: { [weak self] in self?.libraryChanged() })
            }
            phase = .ready(result.location)
            drainInbox()
            importQueuedEPUBs()
            if !wasReady { transcription.start(); magazines.run() }   // resume persisted queues
            // Files still downloading from the old folder: try again shortly instead of only at the next launch.
            if banner?.kind == .migrationIncomplete {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 120 * 1_000_000_000)
                    self?.openLibrary()
                }
            }
        }
    }

    /// Lets the user point at the old library folder when its bookmark no longer resolves, then retries the move.
    func locateOldLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Move into iCloud"
        panel.message = "Choose your old Deepwell library folder. Its contents are moved into iCloud Drive › Deepwell."
        let def = LegacyLibraryBookmark.defaultICloudFolder()
        panel.directoryURL = FileManager.default.fileExists(atPath: def.path) ? def : def.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.standardizedFileURL != libraryFolder?.standardizedFileURL else { return }
        do { try legacy.remember(url); openLibrary() }
        catch { errorMessage = "Could not use that folder: \(error.localizedDescription)" }
    }

    func drainInbox() {
        guard case .ready = phase else { return }
        magazines.drainInbox()
        let result = inbox.drain(into: folderStore)
        if !result.saved.isEmpty { recentSaves = (result.saved.reversed() + recentSaves).prefix(20).map { $0 }; tagging.kick(); transcription.start() }
        resolveLinks()
    }

    /// Links from the Share Extension need the network (podcast lookup, YouTube metadata), so they resolve asynchronously.
    private func resolveLinks() {
        guard !resolvingLinks, Date() >= linkRetryAfter, !inbox.pendingLinks().isEmpty else { return }
        resolvingLinks = true
        Task { @MainActor in
            defer { resolvingLinks = false }
            let outcome = await links.drain(inbox: inbox, into: folderStore)
            if !outcome.saved.isEmpty {
                recentSaves = (outcome.saved.reversed() + recentSaves).prefix(20).map { $0 }
                tagging.kick(); transcription.start()
            }
            if let first = outcome.failures.first { errorMessage = first; linkRetryAfter = Date().addingTimeInterval(60) }  // no hammering while offline
        }
    }
}

extension AppModel {
    /// Ticket 20: the library changed under us (NSMetadataQuery: a file arrived from the phone or another Mac, or a
    /// download finished). Split any pending issue and queue any `needs_transcript` item, wherever it was captured.
    /// Both passes are cheap when there's nothing to do and never run twice at once.
    func libraryChanged() {
        guard case .ready = phase else { return }
        magazines.run()
        transcription.start()
    }

    /// Switches the Mac library window to one of the View menu pane layouts with a smooth transition.
    func setPaneLayout(_ layout: LibraryPaneLayout) {
        guard columnVisibility != layout.visibility else { return }
        withAnimation(LibrarySplitVisibility.transitionAnimation) {
            columnVisibility = layout.visibility
        }
    }

    /// Queues one or more library items (articles, magazine articles, or all chapters of selected books)
    /// for sequential local Fish Audio generation.
    func enqueueLocalAudio(entries: [IndexedItem]) {
        guard let libraryFolder else { return }
        let narratable = entries.filter {
            $0.item.type == .article || $0.item.type == .magazineArticle || $0.item.type == .book
        }
        guard !narratable.isEmpty else { return }
        let pronunciations = PronunciationStore(libraryFolder: libraryFolder).merged()
        Task { [weak self] in
            let requests: [LocalNarrationJobRequest] = await Task.detached {
                var out: [LocalNarrationJobRequest] = []
                for entry in narratable {
                    let itemURL = libraryFolder.appendingPathComponent(entry.relativePath)
                    try? await ICloudPlaceholder.ensureLocal(itemURL)
                    guard let raw = try? String(contentsOf: itemURL, encoding: .utf8),
                          let doc = try? FrontmatterCodec.decode(raw) else { continue }
                    if doc.item.type == .book {
                        for chapter in doc.item.bookChapters {
                            guard let chapterURL = BookFiles.chapterURL(chapter, itemURL: itemURL),
                                  let folder = NarrationSession.folder(forBookChapter: chapter, itemFile: itemURL) else { continue }
                            try? await ICloudPlaceholder.ensureLocal(chapterURL)
                            guard let body = try? String(contentsOf: chapterURL, encoding: .utf8) else { continue }
                            out.append(.chapter(
                                itemID: "\(doc.item.id):\(chapterURL.lastPathComponent)",
                                chapterTitle: "\(doc.item.title): \(chapter.title)",
                                chapterBody: body,
                                folder: folder,
                                pronunciations: pronunciations
                            ))
                        }
                    } else {
                        out.append(.article(
                            item: doc.item,
                            body: doc.body,
                            folder: NarrationSession.folder(forItemFile: itemURL),
                            pronunciations: pronunciations
                        ))
                    }
                }
                return out
            }.value
            self?.localNarration.enqueue(requests)
        }
    }

    /// Queues an already-loaded article or magazine article for local Fish Audio generation.
    func enqueueLocalAudio(item: Item, body: String, itemURL: URL) {
        guard let libraryFolder else { return }
        let pronunciations = PronunciationStore(libraryFolder: libraryFolder).merged()
        let request = LocalNarrationJobRequest.article(
            item: item,
            body: body,
            folder: NarrationSession.folder(forItemFile: itemURL),
            pronunciations: pronunciations
        )
        localNarration.enqueue([request])
    }

    /// Queues a single book chapter for local Fish Audio generation.
    func enqueueLocalAudio(itemID: String, chapterTitle: String, chapterBody: String, folder: URL) {
        guard let libraryFolder else { return }
        let pronunciations = PronunciationStore(libraryFolder: libraryFolder).merged()
        let request = LocalNarrationJobRequest.chapter(
            itemID: itemID,
            chapterTitle: chapterTitle,
            chapterBody: chapterBody,
            folder: folder,
            pronunciations: pronunciations
        )
        localNarration.enqueue([request])
    }

    /// Removes narration folders (audio, manifest, and golden-set artefacts) for the given items.
    func clearNarration(entries: [IndexedItem]) {
        guard let libraryFolder else { return }
        for entry in entries {
            let itemURL = libraryFolder.appendingPathComponent(entry.relativePath)
            if entry.item.type == .book {
                if let raw = try? String(contentsOf: itemURL, encoding: .utf8),
                   let doc = try? FrontmatterCodec.decode(raw) {
                    for chapter in doc.item.bookChapters {
                        if let folder = NarrationSession.folder(forBookChapter: chapter, itemFile: itemURL) {
                            try? NarrationSession.clearNarration(in: folder)
                        }
                    }
                }
            } else {
                try? NarrationSession.clearNarration(in: NarrationSession.folder(forItemFile: itemURL))
            }
        }
    }

    /// Entry point for PDF and EPUB files opened in the Mac app.
    func importDocuments(_ urls: [URL]) {
        let pdfs = urls.filter { IssueFormat(pathExtension: $0.pathExtension) == .pdf }
        if !pdfs.isEmpty {
            if case .ready = phase { magazines.importFiles(pdfs) }
            else { errorMessage = "The library is still opening. Try again in a moment." }
        }
        for url in urls where IssueFormat(pathExtension: url.pathExtension) == .epub {
            epubQueue.append((url, url.startAccessingSecurityScopedResource()))
        }
        importQueuedEPUBs()
    }

    private func importQueuedEPUBs() {
        guard case .ready = phase, !importingEPUBs, !epubQueue.isEmpty else { return }
        importingEPUBs = true
        let store = folderStore
        Task {
            defer { importingEPUBs = false }
            while !epubQueue.isEmpty {
                let pending = epubQueue.removeFirst()
                do {
                    let epub = try await Task.detached {
                        defer { if pending.scoped { pending.url.stopAccessingSecurityScopedResource() } }
                        return try EPUBImport(pending.url)
                    }.value
                    switch confirmImport(epub) {
                    case .book:
                        let result = try await Task.detached { try store.withAccess { try epub.saveBook(in: $0) } }.value
                        library?.openBook(at: result.url)
                        if result.isNew { tagging.kick() }
                    case .magazine:
                        await magazines.importEPUB(epub)
                    case nil: break
                    }
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Could not import \(pending.url.lastPathComponent)"
                    alert.informativeText = (error as? EPUBImportError)?.failureReason ?? error.localizedDescription
                    alert.runModal()
                }
            }
        }
    }

    private func confirmImport(_ epub: EPUBImport) -> EPUBImport.Kind? {
        let alert = NSAlert()
        alert.messageText = "Import \(epub.fileName)"
        alert.informativeText = "Choose how to add this EPUB to your library."
        let choice = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 220, height: 28))
        choice.addItems(withTitles: EPUBImport.Kind.allCases.map(\.rawValue))
        choice.selectItem(withTitle: epub.guess.rawValue)
        alert.accessoryView = choice
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return choice.titleOfSelectedItem.flatMap(EPUBImport.Kind.init(rawValue:))
    }
}

/// What the banner above the library says (nil: nothing to report).
struct StorageBanner: Equatable {
    enum Kind: Equatable { case signedOut, migrationIncomplete, oldFolderUnreachable }
    let kind: Kind
    let message: String

    init?(_ o: LibraryOpening) {
        if case .local = o.location {
            kind = .signedOut
            message = "iCloud Drive is not available to Deepwell (signed out, or turned off for Deepwell), so your library "
                + "is in a folder on this Mac only and does not sync. Turn it on in System Settings › Apple Account › iCloud; "
                + "items saved meanwhile then move into iCloud Drive › Deepwell."
        } else if !o.incomplete.isEmpty {
            let n = o.incomplete.values.reduce(0) { $0 + $1.pending.count + $1.failed.count }
            kind = .migrationIncomplete
            message = "\(n) file\(n == 1 ? "" : "s") could not be moved into iCloud Drive › Deepwell yet "
                + "(iCloud may still be downloading them). They are still in the old folder; nothing was deleted. "
                + "Deepwell keeps trying every few minutes."
        } else if o.legacyUnreachable {
            kind = .oldFolderUnreachable
            message = "Your old library folder could not be opened, so it has not been moved into iCloud Drive › Deepwell."
        } else {
            return nil
        }
    }
}
