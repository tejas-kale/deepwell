import Foundation
import DeepwellModel
import DeepwellIndex

/// Progress of the week queue, derived from current item status (nothing stored).
public struct QueueProgress: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        /// The picked entry, with `minutes` as the item's full length now. The saved minutes stay only when the item
        /// is missing or has no known length.
        public var entry: MenuEntry
        public var status: ItemStatus?      // nil: item no longer in the library
        public var progress: Double
    }
    public var rows: [Row]
    public var doneCount: Int { rows.filter { $0.status == .done }.count }
    /// Time-weighted completion, 0...1.
    public var fraction: Double {
        let total = rows.reduce(0) { $0 + $1.entry.minutes }
        guard total > 0 else { return 0 }
        let done = rows.reduce(0.0) { $0 + Double($1.entry.minutes) * $1.progress }
        return done / Double(total)
    }
    public var next: Row? { rows.first { $0.status != nil && $0.status != .done } }

    public static func compute(queue: WeekQueue, items: [Item], wordsPerMinute: Int) -> QueueProgress {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return QueueProgress(rows: queue.entries.map { e in
            guard let i = byID[e.itemID] else { return Row(entry: e, status: nil, progress: 0) }
            var e = e
            e.minutes = ReadingTime.fullMinutes(i, wordsPerMinute: wordsPerMinute) ?? e.minutes
            return Row(entry: e, status: i.status, progress: i.status == .done ? 1 : min(max(i.progress, 0), 1))
        })
    }
}

/// Orchestrates index -> builder -> store.
public final class MenuService: @unchecked Sendable {
    let index: LibraryIndex
    let builder: MenuBuilder?
    let store: MenuStore
    let now: @Sendable () -> Date
    let calendar: Calendar

    public init(index: LibraryIndex, builder: MenuBuilder? = nil, store: MenuStore,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.index = index; self.builder = builder; self.store = store; self.now = now
        calendar = Calendar(identifier: .iso8601)   // weeks start on Monday
    }

    public var state: MenuState { store.focus(synchronize: true).state }

    public func currentFocus(synchronize: Bool = true) -> (state: MenuState, snapshot: FocusSnapshot) {
        let focus = store.focus(synchronize: synchronize)
        return (focus.state, focus.snapshot)
    }

    public func weekStart(of date: Date) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
    }

    /// Topics picked in the last `weeks` weeks (fed to the prompt; ticket 10 can reuse it).
    public func recentTopics(weeks: Int = 4) -> [String] {
        weeks > 0 ? state.history.suffix(weeks).map(\.topic) : []
    }

    /// Builds a fresh menu from unread/unfinished items and persists it. An existing pick (week queue) is kept.
    @discardableResult
    public func rebuild() async throws -> WeeklyMenu {
        guard let builder else { throw MenuError.builderUnavailable }
        let items = try index.list().map(\.item)
        let z = builder.settings
        let bundles = try await builder.build(candidates: MenuCandidate.eligible(from: items, wordsPerMinute: z.wordsPerMinute),
                                              recentTopics: recentTopics(weeks: z.recentPicks))
        let date = now()
        let menu = WeeklyMenu(builtAt: date, weekStart: weekStart(of: date), bundles: bundles)
        try store.saveMenu(menu)
        return menu
    }

    /// Picks bundle `n` of the current menu as this week's queue. Picking again in the same week replaces it.
    @discardableResult
    public func pick(bundleIndex n: Int) throws -> WeekQueue {
        let focus = store.focus(synchronize: true)
        guard focus.snapshot.choices.isEmpty else { throw ManualFocusError.versionsChanged }
        guard let menu = focus.state.menu, menu.bundles.indices.contains(n) else { throw MenuError.noSuchBundle }
        let bundle = menu.bundles[n]
        let queue = WeekQueue(weekStart: menu.weekStart, pickedAt: now(), topic: bundle.topic, entries: bundle.entries)
        try store.revisions.append(FocusRevision(id: UUID(), device: store.revisions.device, queue: queue,
                                                parent: focus.snapshot.revision))
        return queue
    }

    public func manualDraft(editing: Bool) -> ManualFocusDraft {
        currentFocus().snapshot.manualDraft(editing: editing)
    }

    public func preview(_ draft: ManualFocusDraft, sizing: FocusSizing) throws -> ManualFocusPreview {
        ManualFocusPreview.evaluate(draft, items: try index.list().map(\.item), sizing: sizing)
    }

    @discardableResult
    public func saveManual(_ draft: ManualFocusDraft, sizing: FocusSizing,
                           synchronize: Bool = true) throws -> FocusSnapshot {
        let current = store.focus(synchronize: synchronize)
        if current.revisions[draft.id] != nil { return current.snapshot }
        let preview = try preview(draft, sizing: sizing)
        guard preview.problems.isEmpty else { throw ManualFocusError.invalidDraft(preview.problems) }
        let date = now()
        let queue = WeekQueue(weekStart: draft.original?.weekStart ?? weekStart(of: date),
                              pickedAt: draft.original?.pickedAt ?? date,
                              topic: draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
                              entries: preview.entries, manualID: draft.original?.manualID ?? draft.id)
        try store.revisions.append(FocusRevision(id: draft.id, device: store.revisions.device, queue: queue,
                                                parent: draft.base))
        return currentFocus(synchronize: synchronize).snapshot
    }

    /// The observed set guards the decision against a new save arriving while the versions were on screen.
    @discardableResult
    public func resolveFocus(keeping choice: UUID, observed: Set<UUID>) throws -> FocusSnapshot {
        let current = store.focus(synchronize: true)
        guard !current.snapshot.hasUnavailableVersions else { throw ManualFocusError.unavailableVersions }
        guard observed.count > 1, observed.contains(choice), let selected = current.revisions[choice] else {
            throw ManualFocusError.versionsChanged
        }
        let resolution = FocusRevision.resolution(keeping: selected, rejecting: observed.subtracting([choice]))
        if current.revisions[resolution.id] != nil { return current.snapshot }
        guard Set(current.snapshot.choices.map(\.id)) == observed else { throw ManualFocusError.versionsChanged }
        try store.revisions.append(resolution)
        return currentFocus().snapshot
    }

    public func progress(wordsPerMinute: Int) throws -> QueueProgress? {
        guard let q = currentFocus().snapshot.queue else { return nil }
        return QueueProgress.compute(queue: q, items: try index.list().map(\.item), wordsPerMinute: wordsPerMinute)
    }
}
