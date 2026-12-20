import Foundation
import Observation
import DeepwellTagging

/// Thin glue: owns the tagging service, runs it shortly after captures and periodically (retries).
@Observable
@MainActor
final class TaggingController {
    let keys: APIKeyStore
    private let service: TaggingService
    private var timer: Timer?
    private var pendingKick: Task<Void, Never>?

    private(set) var hasKey: Bool
    /// Masked form of the stored key for display, e.g. "sk-ant-…x7Qa"; never the key itself.
    private(set) var keyHint: String?
    private(set) var lastStatus: String?
    private let codex: CodexBridgeStatus
    /// Which provider this controller's passes used (passes never overlap; reset at the start of each).
    private let ledger = MacCodex.ledger()

    /// Tagging can run: codex-bridge answered its last check or the Anthropic key is set.
    var canTag: Bool { codex.isReachable || hasKey }

    init(library: LibraryAccessing, codex: CodexBridgeStatus, keys: APIKeyStore = MacKeys.anthropic) {
        self.keys = keys
        self.codex = codex
        self.hasKey = keys.load() != nil
        self.keyHint = Self.mask(keys.load())
        // Codex first through codex-bridge, then the Anthropic key (docs/tagging.md, Codex bridge).
        self.service = TaggingService(
            library: library,
            model: AnthropicTaggingModel(client: MacCodex.completionClient(ledger: ledger, keys: keys)),
            isReady: { @MainActor in codex.isReachable || keys.load() != nil })
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runNow() }
        }
    }

    /// Call after new items are saved; tags a few seconds later without blocking capture.
    func kick(after delay: TimeInterval = 3) {
        pendingKick?.cancel()
        pendingKick = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.runNow()
        }
    }

    /// A key entered on another device arrives through iCloud Keychain: pick it up on every pass.
    func refreshKey() {
        let key = keys.load()
        if (key != nil) != hasKey { hasKey = key != nil }
        if Self.mask(key) != keyHint { keyHint = Self.mask(key) }
    }

    /// One tagging pass. codex-bridge is checked first (so this also checks it once a minute), then the pass runs.
    func runNow() {
        refreshKey()
        Task { [service, codex, ledger] in
            await codex.checkNow()
            ledger.reset()
            let s = await service.processPending()
            if s.missingKey { self.lastStatus = nil }
            else if let until = s.pausedUntil {
                let done = s.tagged.isEmpty ? "" : MacCodex.describe("Tagged \(s.tagged.count) item(s)", ledger: ledger) + " "
                self.lastStatus = "\(done)Tagging paused until \(until.formatted(date: .omitted, time: .shortened))"
                    + (s.lastError.map { " (\($0))" } ?? "") + "."
            }
            else if s.failed > 0 { self.lastStatus = "\(s.failed) item(s) could not be tagged (\(s.lastError ?? "unknown error")); will retry." }
            else if !s.tagged.isEmpty { self.lastStatus = MacCodex.describe("Tagged \(s.tagged.count) item(s)", ledger: ledger) }
        }
    }

    func saveKey(_ key: String) throws {
        try keys.save(key)
        hasKey = keys.load() != nil
        keyHint = Self.mask(keys.load())
        if hasKey { runNow() }
    }

    func removeKey() throws {
        try keys.delete()
        hasKey = false
        keyHint = nil
    }
}

extension TaggingController {
    static func mask(_ key: String?) -> String? { DeepwellKeys.mask(key) }
}
