import Foundation
import DeepwellLibrary

/// The Weekly Menu and the pick history saved before Current Focus revisions were introduced.
public struct MenuState: Codable, Equatable, Sendable {
    public var menu: WeeklyMenu?
    public var queue: WeekQueue?
    /// Generated picks are grouped by week. Each manual list has its own record.
    public var history: [PickRecord] = []
    public init(menu: WeeklyMenu? = nil, queue: WeekQueue? = nil, history: [PickRecord] = []) {
        self.menu = menu; self.queue = queue; self.history = history
    }
}

public final class MenuStore: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    let revisions: FocusRevisions

    /// A device cache lets Current Focus be read and saved without accessing iCloud.
    public init(url: URL, cache: URL? = nil, device: UUID = UUID()) {
        self.url = url
        self.revisions = FocusRevisions(shared: url.deletingLastPathComponent(), local: cache, device: device)
    }

    /// The shared-state folder inside the library. Hidden, so the indexer and the migration's item scan skip it.
    public static let sharedFolderName = ".deepwell"

    /// `<library>/.deepwell/menu.json`.
    public static func url(inLibrary library: URL) -> URL {
        library.appendingPathComponent(sharedFolderName, isDirectory: true).appendingPathComponent("menu.json")
    }

    /// The store for `library`, creating `.deepwell/` if needed.
    public convenience init(libraryFolder library: URL, cache: URL? = nil, device: UUID = UUID(),
                            fileManager fm: FileManager = .default) throws {
        let url = Self.url(inLibrary: library)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        self.init(url: url, cache: cache, device: device)
    }

    /// Where menu.json lived before ticket 13: `~/Library/Application Support/Deepwell/menu.json`.
    public static func legacyURL(fileManager fm: FileManager = .default) -> URL? {
        (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false))?
            .appendingPathComponent("Deepwell/menu.json")
    }

    public enum Adoption: Equatable, Sendable { case nothingToMove, moved, keptExisting }

    /// One-time move of the old Application Support menu.json to this store's URL. Copies (coordinated) before it
    /// deletes. If this store already has a file, it wins and the old one is left where it is, untouched.
    @discardableResult
    public func adoptLegacy(from legacy: URL?, fileManager fm: FileManager = .default) throws -> Adoption {
        guard let legacy, fm.fileExists(atPath: legacy.path) else { return .nothingToMove }
        lock.lock(); defer { lock.unlock() }
        if fm.fileExists(atPath: url.path) { return .keptExisting }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try CoordinatedFile.copy(legacy, to: url, fileManager: fm)
        guard fm.contentsEqual(atPath: legacy.path, andPath: url.path) else { return .keptExisting }
        try fm.removeItem(at: legacy)
        return .moved
    }

    public func load(synchronize: Bool = true) -> MenuState {
        let cache = revisions.local?.appendingPathComponent("menu.json")
        if synchronize || cache == nil, let data = try? CoordinatedFile.read(url), let state = try? decode(data) {
            if let cache {
                try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? CoordinatedFile.updateData(cache) { _ in data }
            }
            return state
        }
        // The atomic cache write leaves the previous copy readable while a shared read waits for a download.
        if let cache, let data = try? Data(contentsOf: cache), let state = try? decode(data) { return state }
        return MenuState()
    }

    public func save(_ state: MenuState) throws {
        try lock.withLock { try CoordinatedFile.write(encode(state), to: url) }
    }

    /// Keep a legacy pick or any unrelated fields that were written while the builder was running.
    func saveMenu(_ menu: WeeklyMenu) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try CoordinatedFile.updateData(url) { data in
                var state = try data.map(decode) ?? MenuState()
                state.menu = menu
                return try encode(state)
            }
        }
    }

    func focus(synchronize: Bool) -> (state: MenuState, snapshot: FocusSnapshot, revisions: [UUID: FocusRevision]) {
        var state = load(synchronize: synchronize)
        let (all, waiting) = revisions.read(synchronize: synchronize)
        let (heads, hasMissingParents) = revisions.heads(all)
        if let active = heads.first {
            state.queue = active.queue
            state.history = FocusRevisions.history(from: active, revisions: all, legacy: state.history)
        } else if waiting || hasMissingParents {
            state.queue = nil
        }
        let choices = heads.count > 1 ? heads.map {
            FocusVersion(id: $0.id, queue: $0.queue, savedOnThisDevice: $0.device == revisions.device)
        } : []
        let snapshot = FocusSnapshot(queue: state.queue, revision: heads.first?.id, choices: choices,
                                     hasUnavailableVersions: waiting || hasMissingParents)
        return (state, snapshot, all)
    }

    private func decode(_ data: Data) throws -> MenuState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MenuState.self, from: data)
    }

    private func encode(_ state: MenuState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(state)
    }
}
