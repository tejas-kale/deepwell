import AppKit
import Foundation
import Observation
import DeepwellMenu
import DeepwellNarration

extension Notification.Name {
    /// Posted when the nudge switch or time changes in Settings, once the new values are in the key-value store.
    static let deepwellNudgeSettingsChanged = Notification.Name("deepwell.nudgeSettingsChanged")
}

/// App-wide preferences in UserDefaults: how a save from the extensions treats the window, how the weekly menu
/// is built, and the reading nudge. One shared instance, because both the Settings window and the library's
/// `MenuController` read it.
@Observable
@MainActor
final class Preferences {
    static let shared = Preferences()

    private static let foregroundKey = "capture.bringToFront"
    private static let menuKey = "menu.settings"
    private static let nudgeKey = "nudge.settings"
    private static let localFishWorkerURLKey = "narration.localFishWorkerURL"
    private static let localFishAnnotatorModelKey = "narration.localFishAnnotatorModel"

    private let synced: SyncedSettingsStore
    @ObservationIgnored private nonisolated(unsafe) var activeObserver: NSObjectProtocol?

    /// Whether a save from Safari or the Share menu brings Deepwell to the front. Off: it saves in the background.
    /// The extensions always wake the app without activating it; the app activates itself when this is on.
    var bringToFrontOnSave: Bool { didSet { UserDefaults.standard.set(bringToFrontOnSave, forKey: Self.foregroundKey) } }

    var menu: MenuSettings { didSet { saveMenu() } }

    /// Reading nudges on or off, and their time (docs/menu.md, Nudges). Kept here like the menu settings and mirrored
    /// to the iCloud key-value store on every change, where `ReadingNudge` reads them on the Mac and the iPhone.
    var nudge: NudgeSettings {
        didSet {
            guard nudge != oldValue else { return }
            save(nudge, Self.nudgeKey)
            mirrorNudge()
            NotificationCenter.default.post(name: .deepwellNudgeSettingsChanged, object: nil)
        }
    }

    /// Speech model and voice for Listen, synced with iPhone and iPad via iCloud key-value storage.
    var narration: NarrationSettings {
        get { synced.narration }
        set { synced.narration = newValue }
    }

    /// Loopback URL for the Mac-only local Fish Audio worker (not synced to iCloud).
    var localFishWorkerURL: String {
        didSet { UserDefaults.standard.set(localFishWorkerURL, forKey: Self.localFishWorkerURLKey) }
    }

    /// Gemini model ID used by Deepwell to annotate paragraphs with Fish Audio Drama 3 inline cues.
    var localFishAnnotatorModel: String {
        didSet { UserDefaults.standard.set(localFishAnnotatorModel, forKey: Self.localFishAnnotatorModelKey) }
    }

    private init() {
        let d = UserDefaults.standard
        synced = SyncedSettingsStore()
        bringToFrontOnSave = d.object(forKey: Self.foregroundKey) as? Bool ?? true   // the old behaviour
        menu = d.data(forKey: Self.menuKey).flatMap { try? JSONDecoder().decode(MenuSettings.self, from: $0) } ?? MenuSettings()
        nudge = d.data(forKey: Self.nudgeKey).flatMap { try? JSONDecoder().decode(NudgeSettings.self, from: $0) } ?? NudgeSettings()
        localFishWorkerURL = d.string(forKey: Self.localFishWorkerURLKey) ?? LocalFishNarration.defaultWorkerURL
        localFishAnnotatorModel = d.string(forKey: Self.localFishAnnotatorModelKey) ?? LocalFishNarration.defaultAnnotatorModel
        mirrorFocusSizing()
        mirrorNudge()   // the Mac is the only writer of the nudge settings: its values win over the store's
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.synced.refreshFromCloud() }
        }
    }

    deinit {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    /// Writes this Mac's nudge settings into the iCloud key-value store and asks for a sync.
    func mirrorNudge() {
        let store = NSUbiquitousKeyValueStore.default
        nudge.write(to: store)
        store.synchronize()
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }

    private func saveMenu() {
        save(menu, Self.menuKey)
        mirrorFocusSizing()
    }

    private func mirrorFocusSizing() {
        let store = NSUbiquitousKeyValueStore.default
        FocusSizing(menu).write(to: store)
        store.synchronize()
    }

    /// Called for a deepwell://inbox wake-up.
    func handleSaveWakeUp() {
        if bringToFrontOnSave { NSApp.activate(ignoringOtherApps: true) }
    }
}
