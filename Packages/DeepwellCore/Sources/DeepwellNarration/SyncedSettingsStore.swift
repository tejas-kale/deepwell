import Foundation
import Observation
import DeepwellTagging

/// Seam over `NSUbiquitousKeyValueStore` for syncing non-secret settings across devices.
public protocol SyncedKeyValueStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: SyncedKeyValueStore {}

/// Syncs `tagging.model` and `narration.settings` through iCloud key-value storage (`NSUbiquitousKeyValueStore`)
/// with a local `UserDefaults` cache. Reads from iCloud on launch and foreground, mirrors local edits to iCloud,
/// and observes `didChangeExternallyNotification` to update in-memory state and the local cache.
@Observable
@MainActor
public final class SyncedSettingsStore {
    public static let taggingModelKey = "tagging.model"
    public static let narrationKey = "narration.settings"

    @ObservationIgnored private let cloud: SyncedKeyValueStore
    @ObservationIgnored private let local: UserDefaults
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private nonisolated(unsafe) var observer: NSObjectProtocol?
    @ObservationIgnored private var isApplyingRemote = false

    public var taggingModel: String {
        didSet {
            guard !isApplyingRemote, taggingModel != oldValue else { return }
            local.set(taggingModel, forKey: Self.taggingModelKey)
            cloud.set(taggingModel, forKey: Self.taggingModelKey)
            cloud.synchronize()
        }
    }

    public var narration: NarrationSettings {
        didSet {
            guard !isApplyingRemote, narration != oldValue else { return }
            if let data = try? JSONEncoder().encode(narration) {
                local.set(data, forKey: Self.narrationKey)
                cloud.set(data, forKey: Self.narrationKey)
                cloud.synchronize()
            }
        }
    }

    public init(
        cloud: SyncedKeyValueStore = NSUbiquitousKeyValueStore.default,
        local: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default
    ) {
        self.cloud = cloud
        self.local = local
        self.notificationCenter = notificationCenter

        cloud.synchronize()

        var migratedToCloud = false

        if let remoteModel = Self.nonEmptyString(cloud.object(forKey: Self.taggingModelKey)) {
            self.taggingModel = remoteModel
            local.set(remoteModel, forKey: Self.taggingModelKey)
        } else if let localModel = Self.nonEmptyString(local.string(forKey: Self.taggingModelKey)) {
            self.taggingModel = localModel
            cloud.set(localModel, forKey: Self.taggingModelKey)
            migratedToCloud = true
        } else {
            self.taggingModel = AnthropicTaggingModel.defaultModel
        }

        if let remoteData = cloud.object(forKey: Self.narrationKey) as? Data,
           let remoteNarration = try? JSONDecoder().decode(NarrationSettings.self, from: remoteData) {
            self.narration = remoteNarration
            local.set(remoteData, forKey: Self.narrationKey)
        } else if let localData = local.data(forKey: Self.narrationKey),
                  let localNarration = try? JSONDecoder().decode(NarrationSettings.self, from: localData) {
            self.narration = localNarration
            cloud.set(localData, forKey: Self.narrationKey)
            migratedToCloud = true
        } else {
            self.narration = NarrationSettings()
        }

        if migratedToCloud {
            cloud.synchronize()
        }

        observer = notificationCenter.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.reloadFromCloud() }
            } else {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.reloadFromCloud() }
                }
            }
        }
    }

    deinit {
        if let observer { notificationCenter.removeObserver(observer) }
    }

    /// Asks iCloud for the latest values and updates in-memory state and the local cache.
    public func refreshFromCloud() {
        cloud.synchronize()
        reloadFromCloud()
    }

    private func reloadFromCloud() {
        isApplyingRemote = true
        defer { isApplyingRemote = false }

        if let remoteModel = Self.nonEmptyString(cloud.object(forKey: Self.taggingModelKey)) {
            if taggingModel != remoteModel { taggingModel = remoteModel }
            local.set(remoteModel, forKey: Self.taggingModelKey)
        }

        if let remoteData = cloud.object(forKey: Self.narrationKey) as? Data,
           let remoteNarration = try? JSONDecoder().decode(NarrationSettings.self, from: remoteData) {
            if narration != remoteNarration { narration = remoteNarration }
            local.set(remoteData, forKey: Self.narrationKey)
        }
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }
}
