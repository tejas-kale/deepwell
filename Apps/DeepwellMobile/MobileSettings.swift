import Foundation
import Observation
import DeepwellTagging
import DeepwellNarration

/// One synced API key as Settings shows it: set or not, a masked hint, replace and remove. The key itself is never
/// shown. The item is the Mac's (iCloud Keychain, ticket 16), so a key entered on either device shows up on the other.
@Observable
@MainActor
final class KeyAccount {
    let store: APIKeyStore
    private(set) var hasKey = false
    private(set) var hint: String?

    init(store: APIKeyStore) {
        self.store = store
        reload()
    }

    /// iCloud Keychain delivers keys from the Mac in the background: re-read when Settings appears or the app returns.
    func reload() {
        let key = store.load()
        hasKey = key != nil
        hint = DeepwellKeys.mask(key)
    }

    func save(_ key: String) throws { try store.save(key); reload() }
    func remove() throws { try store.delete(); reload() }
}

/// Synced settings backed by `NSUbiquitousKeyValueStore` with a local `UserDefaults` cache: the tagging model, and the
/// Listen model and voice. Same keys and encoding as the Mac's `Preferences`.
@Observable
@MainActor
final class MobileSettings {
    static let taggingModels = [("Haiku 5.5", "claude-haiku-5-5"), ("Sonnet 5.5", "claude-sonnet-5-5")]

    let anthropic = KeyAccount(store: DeepwellKeys.anthropic())
    let openRouter = KeyAccount(store: DeepwellKeys.openRouter())
    let gemini = KeyAccount(store: DeepwellKeys.gemini())

    private let synced: SyncedSettingsStore

    var taggingModel: String {
        get { synced.taggingModel }
        set { synced.taggingModel = newValue }
    }

    var narration: NarrationSettings {
        get { synced.narration }
        set { synced.narration = newValue }
    }

    init(synced: SyncedSettingsStore? = nil) {
        self.synced = synced ?? SyncedSettingsStore()
    }

    func reloadKeys() { anthropic.reload(); openRouter.reload(); gemini.reload() }
    func refreshFromCloud() { synced.refreshFromCloud() }

    func speechAccount(for provider: SpeechProvider) -> KeyAccount {
        switch provider {
        case .openRouter: openRouter
        case .gemini: gemini
        }
    }
}
