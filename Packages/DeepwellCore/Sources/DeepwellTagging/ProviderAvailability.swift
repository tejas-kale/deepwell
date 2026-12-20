import Foundation

/// Per-feature AI provider availability derived from configured API keys and, on the Mac, a reachable codex-bridge.
/// There is no separate "AI enabled" switch: a reachable bridge or a provider's key enables the features that use
/// that provider, and with neither the automatic jobs are skipped and their actions hidden.
public struct ProviderAvailability: Sendable {
    public let hasAnthropic: Bool
    public let hasOpenRouter: Bool
    public let hasGemini: Bool
    /// codex-bridge answered its last check (Mac only; always false on iOS).
    public let codexReachable: Bool

    public init(hasAnthropic: Bool, hasOpenRouter: Bool, hasGemini: Bool, codexReachable: Bool = false) {
        self.hasAnthropic = hasAnthropic
        self.hasOpenRouter = hasOpenRouter
        self.hasGemini = hasGemini
        self.codexReachable = codexReachable
    }

    public init(anthropic: APIKeyStore, openRouter: APIKeyStore, gemini: APIKeyStore, codexReachable: Bool = false) {
        self.hasAnthropic = anthropic.load() != nil
        self.hasOpenRouter = openRouter.load() != nil
        self.hasGemini = gemini.load() != nil
        self.codexReachable = codexReachable
    }

    public var canTag: Bool { codexReachable || hasAnthropic }
    public var canBuildWeeklyMenu: Bool { codexReachable || hasAnthropic }
    public var canSplitMagazines: Bool { codexReachable || hasAnthropic }
    public var canGenerateKindleCovers: Bool { codexReachable || hasOpenRouter }
    public var canAnnotateNarration: Bool { codexReachable || hasGemini }
}
