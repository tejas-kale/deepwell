import Foundation

/// Per-feature AI provider availability derived strictly from configured API keys.
/// There is no separate "AI enabled" switch: adding a provider's key in Settings enables the features
/// that use that provider, and leaving a key unconfigured skips automatic jobs and hides its actions.
public struct ProviderAvailability: Sendable {
    public let hasAnthropic: Bool
    public let hasOpenRouter: Bool
    public let hasGemini: Bool

    public init(hasAnthropic: Bool, hasOpenRouter: Bool, hasGemini: Bool) {
        self.hasAnthropic = hasAnthropic
        self.hasOpenRouter = hasOpenRouter
        self.hasGemini = hasGemini
    }

    public init(anthropic: APIKeyStore, openRouter: APIKeyStore, gemini: APIKeyStore) {
        self.hasAnthropic = anthropic.load() != nil
        self.hasOpenRouter = openRouter.load() != nil
        self.hasGemini = gemini.load() != nil
    }

    public var canTag: Bool { hasAnthropic }
    public var canBuildWeeklyMenu: Bool { hasAnthropic }
    public var canSplitMagazines: Bool { hasAnthropic }
    public var canGenerateKindleCovers: Bool { hasOpenRouter }
}
