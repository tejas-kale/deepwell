import Foundation
import XCTest
import DeepwellNarration
import DeepwellTagging

private final class InMemoryKeyValueStore: SyncedKeyValueStore {
    var values: [String: Any] = [:]
    var setCount = 0
    var synchronizeCount = 0

    func object(forKey key: String) -> Any? { values[key] }

    func set(_ value: Any?, forKey key: String) {
        setCount += 1
        values[key] = value
    }

    @discardableResult
    func synchronize() -> Bool {
        synchronizeCount += 1
        return true
    }
}

@MainActor
final class SyncedSettingsStoreTests: XCTestCase {
    private var suiteNames: [String] = []

    override func tearDown() {
        for name in suiteNames {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        suiteNames.removeAll()
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let name = "deepwell.test.synced-settings.\(UUID().uuidString)"
        suiteNames.append(name)
        return UserDefaults(suiteName: name)!
    }

    func testRoundTripWriteSyncsTaggingModelAndNarrationAcrossDevices() {
        let cloud = InMemoryKeyValueStore()
        let center = NotificationCenter()
        let deviceA = SyncedSettingsStore(cloud: cloud, local: makeDefaults(), notificationCenter: center)

        let customNarration = NarrationSettings(model: "gemini-3.8-flash-tts", voice: "Kore")
        deviceA.taggingModel = "claude-sonnet-5-5"
        deviceA.narration = customNarration

        let deviceBDefaults = makeDefaults()
        let deviceB = SyncedSettingsStore(cloud: cloud, local: deviceBDefaults, notificationCenter: center)
        XCTAssertEqual(deviceB.taggingModel, "claude-sonnet-5-5")
        XCTAssertEqual(deviceB.narration, customNarration)
        XCTAssertEqual(deviceBDefaults.string(forKey: SyncedSettingsStore.taggingModelKey), "claude-sonnet-5-5")
        let cachedNarration = deviceBDefaults.data(forKey: SyncedSettingsStore.narrationKey)
            .flatMap { try? JSONDecoder().decode(NarrationSettings.self, from: $0) }
        XCTAssertEqual(cachedNarration, customNarration)
    }

    func testExternalChangeNotificationUpdatesInMemoryStateAndLocalCacheWithoutEchoing() throws {
        let cloud = InMemoryKeyValueStore()
        let center = NotificationCenter()
        let local = makeDefaults()
        let store = SyncedSettingsStore(cloud: cloud, local: local, notificationCenter: center)
        let setsBeforeRemote = cloud.setCount

        let remoteNarration = NarrationSettings(model: "gemini-3.8-flash-lite-tts", voice: "Puck")
        cloud.values[SyncedSettingsStore.taggingModelKey] = "claude-sonnet-5-5"
        cloud.values[SyncedSettingsStore.narrationKey] = try JSONEncoder().encode(remoteNarration)

        center.post(name: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud)

        XCTAssertEqual(store.taggingModel, "claude-sonnet-5-5")
        XCTAssertEqual(store.narration, remoteNarration)
        XCTAssertEqual(local.string(forKey: SyncedSettingsStore.taggingModelKey), "claude-sonnet-5-5")
        let cached = local.data(forKey: SyncedSettingsStore.narrationKey)
            .flatMap { try? JSONDecoder().decode(NarrationSettings.self, from: $0) }
        XCTAssertEqual(cached, remoteNarration)
        XCTAssertEqual(cloud.setCount, setsBeforeRemote, "applying a remote change must not echo writes back to iCloud")
    }

    func testFallsBackToDefaultsWhenCloudAndLocalAreEmptyWithoutWritingToCloud() {
        let cloud = InMemoryKeyValueStore()
        let center = NotificationCenter()
        let store = SyncedSettingsStore(cloud: cloud, local: makeDefaults(), notificationCenter: center)

        XCTAssertEqual(store.taggingModel, AnthropicTaggingModel.defaultModel)
        XCTAssertEqual(store.narration, NarrationSettings())
        XCTAssertEqual(cloud.setCount, 0)
        XCTAssertTrue(cloud.values.isEmpty)
    }

    func testFallsBackToLocalDefaultsWithoutWritingToCloudAndUpdatesWhenCloudArrives() throws {
        let cloud = InMemoryKeyValueStore()
        let center = NotificationCenter()
        let local = makeDefaults()
        let localNarration = NarrationSettings(model: "microsoft/mai-voice-2", voice: "en-US-Harper:MAI-Voice-2")
        local.set("claude-sonnet-5-5", forKey: SyncedSettingsStore.taggingModelKey)
        local.set(try JSONEncoder().encode(localNarration), forKey: SyncedSettingsStore.narrationKey)

        let store = SyncedSettingsStore(cloud: cloud, local: local, notificationCenter: center)
        XCTAssertEqual(store.taggingModel, "claude-sonnet-5-5")
        XCTAssertEqual(store.narration, localNarration)
        XCTAssertEqual(cloud.setCount, 0, "launch must not overwrite iCloud with a stale local preference")
        XCTAssertTrue(cloud.values.isEmpty)

        // When iCloud delivers values after initialisation, they supersede the local fallback.
        let cloudNarration = NarrationSettings(model: "gemini-3.8-flash-tts", voice: "Zephyr")
        cloud.values[SyncedSettingsStore.taggingModelKey] = "claude-haiku-5-5"
        cloud.values[SyncedSettingsStore.narrationKey] = try JSONEncoder().encode(cloudNarration)
        center.post(name: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud)

        XCTAssertEqual(store.taggingModel, "claude-haiku-5-5")
        XCTAssertEqual(store.narration, cloudNarration)
        XCTAssertEqual(local.string(forKey: SyncedSettingsStore.taggingModelKey), "claude-haiku-5-5")
        let cachedNarration = local.data(forKey: SyncedSettingsStore.narrationKey)
            .flatMap { try? JSONDecoder().decode(NarrationSettings.self, from: $0) }
        XCTAssertEqual(cachedNarration, cloudNarration)
        XCTAssertEqual(cloud.setCount, 0)
    }

    func testRefreshFromCloudSynchronizesAndAppliesRemoteValues() throws {
        let cloud = InMemoryKeyValueStore()
        let center = NotificationCenter()
        let local = makeDefaults()
        let store = SyncedSettingsStore(cloud: cloud, local: local, notificationCenter: center)
        let syncsBefore = cloud.synchronizeCount

        let updated = NarrationSettings(model: "deepgram/flux-tts:free", voice: "flux-haley-en")
        cloud.values[SyncedSettingsStore.taggingModelKey] = "claude-sonnet-5-5"
        cloud.values[SyncedSettingsStore.narrationKey] = try JSONEncoder().encode(updated)

        store.refreshFromCloud()

        XCTAssertGreaterThan(cloud.synchronizeCount, syncsBefore)
        XCTAssertEqual(store.taggingModel, "claude-sonnet-5-5")
        XCTAssertEqual(store.narration, updated)
    }
}
