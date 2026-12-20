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

    /// Codex first, then the Anthropic key. Used by tagging, the weekly menu and magazine splitting.
    static func completionClient(keys: APIKeyStore = MacKeys.anthropic) -> CodexFirstClient {
        CodexFirstClient(bridge: status.client, fallback: AnthropicClient(keys: keys), reporter: status.reporter)
    }

    /// Codex image generation first, then OpenRouter when its key is set.
    static func coverArtist() -> CoverArtist {
        let openRouter = OpenRouterAccount.shared
        return CodexFirstCoverArt(bridge: status.client,
                                  fallback: openRouter.hasKey ? OpenRouterCoverArt(keys: openRouter.keys) : nil,
                                  reporter: status.reporter)
    }

    static var availability: ProviderAvailability {
        ProviderAvailability(anthropic: MacKeys.anthropic, openRouter: OpenRouterAccount.shared.keys,
                             gemini: GeminiAccount.shared.keys, codexReachable: status.isReachable)
    }

    /// "Tagged 3 items" + " with the Anthropic API because Codex is not running" when the pass fell back.
    static func describe(_ done: String, apiCallsBefore: Int) -> String {
        guard let phrase = status.fallbackPhrase(since: apiCallsBefore) else { return done + "." }
        return "\(done) \(phrase)."
    }
}
