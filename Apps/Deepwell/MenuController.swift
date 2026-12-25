import Foundation
import Observation
import DeepwellIndex
import DeepwellMenu
import DeepwellModel
import DeepwellTagging
import DeepwellLibrary

/// Thin glue over `MenuService`; all logic is in DeepwellMenu.
@Observable
@MainActor
final class MenuController {
    let focusSession: FocusSession
    var state: MenuState { focusSession.state }
    private(set) var items: [Item] = []
    var progress: QueueProgress? { currentFocus.progress }
    /// The picked queue and its progress, as of the last `refresh()`, at the current reading speed.
    var currentFocus: CurrentFocus { CurrentFocus(queue: state.queue, items: items, wordsPerMinute: settings.wordsPerMinute) }
    private(set) var isBuilding = false
    private(set) var errorMessage: String?
    /// Codex through codex-bridge is reachable or the Anthropic key is set.
    var canBuildWeeklyMenu: Bool { MacCodex.availability.canBuildWeeklyMenu }
    private let index: LibraryIndex

    /// Made per use so a change in Settings > Weekly Menu applies to the next build. `ledger` records which provider
    /// this build used.
    private func service(ledger: CodexCallLedger) -> MenuService {
        MenuService(index: index, builder: .using(MacCodex.completionClient(ledger: ledger), settings: settings),
                    store: focusSession.store)
    }
    private var settings: MenuSettings { Preferences.shared.menu }

    init(index: LibraryIndex, location: LibraryLocation) {
        self.index = index
        let session = FocusSession(index: index, location: location)
        focusSession = session
        refresh()
        let store = session.store
        Task {
            let result = await Task.detached { Result { try store.adoptLegacy(from: MenuStore.legacyURL()) } }.value
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
            session.refresh()
        }
    }

    func refresh() {
        refreshItems()
        focusSession.refresh()
    }

    func refreshItems() {
        if let list = try? index.list() { items = list.map(\.item) }
    }

    func focusForNudge() async -> CurrentFocus {
        let snapshot = await focusSession.readLatestFocus()
        refreshItems()
        return CurrentFocus(queue: snapshot.queue, items: items, wordsPerMinute: settings.wordsPerMinute)
    }

    func rebuild() {
        guard !isBuilding, canBuildWeeklyMenu else { return }
        let ledger = MacCodex.ledger()
        let service = self.service(ledger: ledger)
        let settings = self.settings
        isBuilding = true
        errorMessage = nil
        Task {
            do {
                try await service.rebuild()
                if let phrase = ledger.fallbackPhrase {
                    MacCodex.status.notice = "Built the weekly menu \(phrase)."
                }
            }
            catch TaggingError.missingAPIKey { errorMessage = "Start codex-bridge or set your Anthropic API key in Settings first." }
            catch TaggingError.codex(let message) { errorMessage = "\(message) Set an Anthropic API key in Settings to use it instead." }
            catch MenuError.notEnoughItems(let n, let minutes) {
                errorMessage = "Not enough to build a bundle yet: \(n) unread item\(n == 1 ? "" : "s") with a known length, "
                    + "\(formatMinutes(minutes)) in total. A bundle needs at least \(settings.minItems) items and "
                    + "\(formatMinutes(settings.minBundleMinutes)) (Settings > Weekly Menu)."
            }
            catch MenuError.invalidModelOutput(let why) {
                errorMessage = "The model's answer couldn't be used, twice. Try Rebuild again.\n\nDetails: \(why)"
            }
            catch TaggingError.api(let status, let message) { errorMessage = "Anthropic API error \(status): \(message)" }
            catch TaggingError.network(let message) { errorMessage = "Network problem: \(message)" }
            catch { errorMessage = "Could not build the menu: \(error.localizedDescription)" }
            isBuilding = false
            refresh()
        }
    }

    func pick(_ n: Int) async -> Bool {
        do {
            try await focusSession.pick(n)
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}
