import Foundation
import Observation
import DeepwellLibrary
import DeepwellTagging
import DeepwellMagazines

/// Thin glue: stages dropped / shared magazine files into `<library>/issues/` (fast, never needs the network),
/// then runs the splitter in the background and hands the new articles to the tagging pass.
@Observable
@MainActor
final class MagazineController {
    private let library: LibraryFolderStore
    private let service: MagazineService
    private let inbox = MagazineInbox(directory: SharedConfig.magazineInboxDirectory)
    private let onNewArticles: () -> Void
    private var timer: Timer?
    /// Which provider this controller's passes used (passes never overlap; reset at the start of each).
    private let ledger = MacCodex.ledger()
    private(set) var status: String?
    /// One pass at a time; a request during a pass runs once after it (each pass lists the whole library).
    @ObservationIgnored private var running = false
    @ObservationIgnored private var runAgain = false

    init(library: LibraryFolderStore, keys: APIKeyStore = MacKeys.anthropic, onNewArticles: @escaping () -> Void) {
        self.library = library
        self.onNewArticles = onNewArticles
        // Ticket 20: claims (`device`) so a second Mac on the same library leaves an issue this one is splitting alone.
        // Codex first through codex-bridge, then the Anthropic key.
        let codex = MacCodex.status
        service = MagazineService(library: library, model: AnthropicIssueSplitter(client: MacCodex.completionClient(ledger: ledger, keys: keys)),
                                  isReady: { @MainActor in codex.isReachable || keys.load() != nil },
                                  device: SharedConfig.deviceName)
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.run() }
        }
    }

    /// Drag-drop, Dock-icon drop and "Open With". Copies immediately (the sandbox grant for a dropped file is short-lived).
    func importFiles(_ urls: [URL]) {
        var staged = 0
        for url in urls where IssueFormat(pathExtension: url.pathExtension) != nil {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                _ = try library.withAccess { try IssueStore.stage(url, intoLibrary: $0) }
                staged += 1
            } catch {
                status = "Could not import \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
        if staged > 0 { status = "Importing \(staged) issue(s)…"; run() }
    }

    func importEPUB(_ epub: EPUBImport) async {
        let library = self.library
        do {
            _ = try await Task.detached { try library.withAccess { try epub.stageMagazine(in: $0) } }.value
            status = "Importing 1 issue…"
            run()
        } catch {
            status = "Could not import \(epub.fileName): \(error.localizedDescription)"
        }
    }

    /// Picks up files the Share Extension left in the app-group inbox.
    func drainInbox() {
        if !inbox.drain(into: library).isEmpty { run() }
    }

    func run() {
        guard !running else { runAgain = true; return }
        running = true
        Task { [service, ledger] in
            ledger.reset()
            let s = await service.processPending()
            self.running = false
            defer { if self.runAgain { self.runAgain = false; self.run() } }
            if s.missingKey { self.status = nil }
            else if let codexError = s.codexError {
                // Codex stopped answering mid-pass and there is no Anthropic key: say so instead of a bare retry.
                self.status = "Could not split \(s.failed) issue(s): \(codexError) Will retry."
                MacCodex.status.notice = self.status
            }
            else if s.failed > 0 { self.status = "\(s.failed) issue(s) could not be split; will retry." }
            else if s.articles > 0 {
                let done = MacCodex.describe("Split \(s.imported.count) issue(s) into \(s.articles) article(s)", ledger: ledger)
                self.status = done
                // The status bar shows fallbacks; a plain success stays out of it.
                if ledger.fallbackPhrase != nil { MacCodex.status.notice = done }
            }
            if s.articles > 0 { self.onNewArticles() }
        }
    }
}
