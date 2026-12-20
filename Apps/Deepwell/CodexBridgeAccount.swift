import Foundation
import DeepwellKindle
import DeepwellTagging

/// The Mac's one codex-bridge status (docs/tagging.md, Codex bridge). Text and image model calls try Codex through
/// the bridge first and fall back to the API keys; everything that shows or needs the bridge state reads it here.
@MainActor
enum MacCodex {
    static let status = CodexBridgeStatus(hasAnyKey: {
        MacKeys.anthropic.load() != nil || OpenRouterAccount.shared.hasKey || GeminiAccount.shared.hasKey
    })

    /// A ledger for one feature: it records which provider that feature's calls used and forwards to `status`.
    static func ledger() -> CodexCallLedger { CodexCallLedger(forwardingTo: status.reporter) }

    /// Codex first, then the Anthropic key. Used by tagging, the weekly menu and magazine splitting.
    static func completionClient(ledger: CodexCallLedger, keys: APIKeyStore = MacKeys.anthropic) -> CodexFirstClient {
        CodexFirstClient(bridge: status.client, fallback: AnthropicClient(keys: keys), reporter: ledger.reporter)
    }

    /// Codex image generation first, then OpenRouter when its key is set. Nil in the paused state (bridge known to
    /// be down and no OpenRouter key): the cover is then plain and no model request is made.
    static func coverArtist(ledger: CodexCallLedger) -> CoverArtist? {
        let openRouter = OpenRouterAccount.shared
        if status.state == .notRunning && !openRouter.hasKey { return nil }
        return CodexFirstCoverArt(bridge: status.client,
                                  fallback: openRouter.hasKey ? OpenRouterCoverArt(keys: openRouter.keys) : nil,
                                  reporter: ledger.reporter)
    }

    static var availability: ProviderAvailability {
        ProviderAvailability(anthropic: MacKeys.anthropic, openRouter: OpenRouterAccount.shared.keys,
                             gemini: GeminiAccount.shared.keys, codexReachable: status.isReachable)
    }

    /// "Tagged 3 items" + " with the Anthropic API because Codex is not running" when that operation fell back.
    static func describe(_ done: String, ledger: CodexCallLedger) -> String {
        guard let phrase = ledger.fallbackPhrase else { return done + "." }
        return "\(done) \(phrase)."
    }
}
