import CryptoKit
import DeepwellIndex
import DeepwellLibrary
import DeepwellMenu
import Foundation
import Network
import Observation

/// Owns the app's local Current Focus and refreshes it when the library or network changes.
@Observable
@MainActor
final class FocusSession {
    private(set) var state = MenuState()
    private(set) var snapshot: FocusSnapshot?
    private(set) var isSaving = false

    let store: MenuStore
    private let service: MenuService
    private let monitor = NWPathMonitor()
    private let usesCloud: Bool
    private var online = false
    private var refreshTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var refreshAgain = false
    private var refreshGeneration = 0
    private var stopped = false
    private let onChange: @MainActor () -> Void

    init(index: LibraryIndex, location: LibraryLocation, onChange: @escaping @MainActor () -> Void = {}) {
        usesCloud = location.isUbiquitous
        self.onChange = onChange
        let url = MenuStore.url(inLibrary: location.url)
        let defaults = UserDefaults.standard
        let key = "focus.device"
        let device = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(device.uuidString, forKey: key)
        let support = try? LibraryIndex.defaultIndexURL().deletingLastPathComponent()
        let libraryID = SHA256.hash(data: Data(location.url.standardizedFileURL.path.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let cache = support?.appendingPathComponent("CurrentFocus", isDirectory: true)
            .appendingPathComponent(libraryID, isDirectory: true)
        store = MenuStore(url: url, cache: usesCloud ? cache : nil, device: device)
        service = MenuService(index: index, store: store)
        if usesCloud {
            monitor.pathUpdateHandler = { [weak self] path in
                let online = path.status == .satisfied
                Task { @MainActor in
                    self?.online = online
                    self?.refresh()
                }
            }
            monitor.start(queue: DispatchQueue(label: "deepwell.focus.network"))
            retryTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    guard let self, !Task.isCancelled else { return }
                    if self.online { self.refresh() }
                }
            }
        }
        refresh()
    }

    deinit { monitor.cancel() }

    func stop() {
        stopped = true
        monitor.cancel()
        retryTask?.cancel()
        refreshTask?.cancel()
    }

    func refresh() {
        guard !stopped else { return }
        guard refreshTask == nil, !isSaving else { refreshAgain = true; return }
        let service = service
        let synchronize = !usesCloud || online
        let needsInitialState = snapshot == nil && usesCloud
        let refreshGeneration = refreshGeneration
        refreshTask = Task { [weak self] in
            if needsInitialState {
                let local = await Task.detached { service.currentFocus(synchronize: false) }.value
                if let self, !Task.isCancelled, self.refreshGeneration == refreshGeneration { self.apply(local) }
            }
            if synchronize || !needsInitialState {
                let latest = await Task.detached { service.currentFocus(synchronize: synchronize) }.value
                if let self, !Task.isCancelled, self.refreshGeneration == refreshGeneration { self.apply(latest) }
            }
            guard let self, !Task.isCancelled else { return }
            self.refreshTask = nil
            if self.refreshAgain {
                self.refreshAgain = false
                self.refresh()
            }
        }
    }

    func readLatestFocus() async -> FocusSnapshot {
        let service = service
        let synchronize = !usesCloud || online
        return await Task.detached { service.currentFocus(synchronize: synchronize).snapshot }.value
    }

    func save(_ draft: ManualFocusDraft, sizing: FocusSizing) async throws {
        try await saveAndRefresh { service in
            _ = try service.saveManual(draft, sizing: sizing, synchronize: false)
        }
    }

    func pick(_ index: Int) async throws {
        try await saveAndRefresh { service in
            _ = try service.pick(bundleIndex: index)
        }
    }

    func resolve(_ choice: FocusVersion, observed: Set<UUID>) async throws {
        try await saveAndRefresh { service in
            _ = try service.resolveFocus(keeping: choice.id, observed: observed)
        }
    }

    private func saveAndRefresh(_ operation: @escaping @Sendable (MenuService) throws -> Void) async throws {
        isSaving = true
        refreshGeneration += 1
        let service = service
        defer {
            isSaving = false
            refreshAgain = false
            refresh()
        }
        let result = try await Task.detached {
            try operation(service)
            return service.currentFocus(synchronize: false)
        }.value
        if !stopped { apply(result) }
    }

    private func apply(_ value: (state: MenuState, snapshot: FocusSnapshot)) {
        if state != value.state { state = value.state }
        if snapshot != value.snapshot {
            snapshot = value.snapshot
            onChange()
        }
    }
}
