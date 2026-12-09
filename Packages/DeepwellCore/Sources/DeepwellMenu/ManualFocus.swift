import Foundation
import DeepwellModel

/// The three Weekly Menu settings that apply to manual lists on every device.
public struct FocusSizing: Codable, Equatable, Sendable {
    public let minimum: Int
    public let maximum: Int
    public let wordsPerMinute: Int

    public init(minimum: Int, maximum: Int, wordsPerMinute: Int) {
        self.minimum = minimum
        self.maximum = maximum
        self.wordsPerMinute = wordsPerMinute
    }

    public init(_ settings: MenuSettings = MenuSettings()) {
        self.init(minimum: settings.minBundleMinutes, maximum: settings.maxBundleMinutes,
                  wordsPerMinute: settings.wordsPerMinute)
    }

    private static let key = "focus.sizing"

    public init(store: NudgeKeyValueStore) {
        self = (store.object(forKey: Self.key) as? Data)
            .flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    public func write(to store: NudgeKeyValueStore) {
        if let data = try? JSONEncoder().encode(self) { store.set(data, forKey: Self.key) }
    }
}

public struct ManualFocusDraft: Identifiable, Sendable {
    public let id = UUID()
    public var title: String
    public var itemIDs: [String]
    public var isEditing: Bool { original != nil }
    let base: UUID?
    let original: WeekQueue?
}

public struct ManualFocusPreview: Sendable {
    public struct Row: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let status: ItemStatus?
        public let remainingMinutes: Int?
    }

    public let rows: [Row]
    public let candidates: [MenuCandidate]
    public let remainingMinutes: Int
    public let problems: [String]
    let entries: [MenuEntry]

    public static func evaluate(_ draft: ManualFocusDraft, items: [Item], sizing: FocusSizing) -> Self {
        let candidates = MenuCandidate.eligible(from: items, wordsPerMinute: sizing.wordsPerMinute)
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let original = Dictionary((draft.original?.entries ?? []).map { ($0.itemID, $0) },
                                  uniquingKeysWith: { first, _ in first })
        var rows: [Row] = []
        var entries: [MenuEntry] = []
        var seen = Set<String>()
        var problems: [String] = []
        if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append("Enter a title.")
        }
        for id in draft.itemIDs {
            guard seen.insert(id).inserted else {
                problems.append("Each capture can appear once.")
                continue
            }
            let item = byID[id]
            let previous = original[id]
            let title = item?.title ?? previous?.title ?? id
            let remaining = item.flatMap { item in
                item.status == .done
                    ? (previous == nil ? nil : 0)
                    : MenuSizing.remainingMinutes(item, wordsPerMinute: sizing.wordsPerMinute)
            }
            rows.append(Row(id: id, title: title, status: item?.status, remainingMinutes: remaining))
            if let item, remaining != nil {
                let minutes = item.status == .done ? previous?.minutes
                    : MenuSizing.fullMinutes(item, wordsPerMinute: sizing.wordsPerMinute)
                entries.append(MenuEntry(itemID: id, title: title, minutes: minutes ?? 0, reason: ""))
            }
        }
        if entries.count != rows.count { problems.append("Remove captures that are unavailable, completed outside this list or missing a duration.") }
        let total = rows.reduce(0) { total, row in
            let (minutes, overflow) = total.addingReportingOverflow(row.remainingMinutes ?? 0)
            return overflow ? Int.max : minutes
        }
        if rows.isEmpty { problems.append("Add a capture.") }
        if total < sizing.minimum { problems.append("Add time to reach \(sizing.minimum) min.") }
        if total > sizing.maximum { problems.append("Remove time to stay within \(sizing.maximum) min.") }
        return Self(rows: rows, candidates: candidates, remainingMinutes: total, problems: problems, entries: entries)
    }
}

public struct FocusVersion: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let queue: WeekQueue
    public let savedOnThisDevice: Bool
}

public struct FocusSnapshot: Equatable, Sendable {
    public let queue: WeekQueue?
    public let revision: UUID?
    /// The available versions when independently saved changes compete.
    public let choices: [FocusVersion]
    public let hasUnavailableVersions: Bool

    public func manualDraft(editing: Bool) -> ManualFocusDraft {
        let original = editing && queue?.manualID != nil ? queue : nil
        return ManualFocusDraft(title: original?.topic ?? "", itemIDs: original?.entries.map(\.itemID) ?? [],
                                base: revision, original: original)
    }
}

public enum ManualFocusError: LocalizedError {
    case invalidDraft([String])
    case versionsChanged
    case unavailableVersions

    public var errorDescription: String? {
        switch self {
        case .invalidDraft(let problems): problems.joined(separator: " ")
        case .versionsChanged: "Current Focus changed again. Review the latest versions."
        case .unavailableVersions: "Some versions of Current Focus are unavailable. Try again after syncing."
        }
    }
}
