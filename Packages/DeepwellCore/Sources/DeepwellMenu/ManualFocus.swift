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

    public mutating func moveItem(_ id: String, by offset: Int) {
        guard let index = itemIDs.firstIndex(of: id), itemIDs.indices.contains(index + offset) else { return }
        itemIDs.swapAt(index, index + offset)
    }

    public mutating func removeItem(_ id: String) {
        itemIDs.removeAll { $0 == id }
    }
}

public enum ManualFocusDevice: Equatable, Sendable {
    case iPhone
    case iPad
    case mac
}

public enum ManualFocusSheetPurpose: Equatable, Sendable {
    case create
    case edit
}

/// Cancel and confirm controls for the manual focus sheet. iPhone creation uses symbols;
/// iPad uses titles; Mac keeps both in the bottom action row.
public struct ManualFocusSheetActions: Equatable, Sendable {
    public struct Button: Equatable, Sendable {
        /// Visible title, and the VoiceOver label when the control is a symbol.
        public let title: String
        public let symbolName: String?
        public let isEnabled: Bool
    }

    public static let newFocusTitle = "New Focus"
    public static let newFocusSymbol = "plus"
    public static let editFocusTitle = "Edit Focus"

    /// Current Focus shows New Focus on iPhone and iPad; Mac moves creation to Library → Build New Focus.
    public static func showsNewFocusInCurrentFocus(device: ManualFocusDevice) -> Bool {
        device != .mac
    }

    public let title: String
    public let leading: Button
    public let trailing: Button
    public let usesBottomActionRow: Bool

    /// `problems` is the preview's full list, so an invalid draft disables confirm without a separate flag.
    public init(device: ManualFocusDevice, purpose: ManualFocusSheetPurpose, problems: [String], saving: Bool = false) {
        let creating = purpose == .create
        let iconButtons = creating && device == .iPhone
        title = creating ? Self.newFocusTitle : "Edit Current Focus"
        leading = Button(title: "Cancel", symbolName: iconButtons ? "xmark" : nil, isEnabled: !saving)
        trailing = Button(
            title: creating ? "Create Focus" : "Save",
            symbolName: iconButtons ? "checkmark" : nil,
            isEnabled: problems.isEmpty && !saving
        )
        usesBottomActionRow = creating && device == .mac
    }
}

/// Whether the sheet is still showing the draft. Cancel and a successful save dismiss it; a save error does not.
public struct ManualFocusSaveState: Equatable, Sendable {
    public var saving = false
    public var error: String?
    public private(set) var dismissed = false

    public init() {}

    public mutating func cancel() {
        guard !saving else { return }
        dismissed = true
    }

    public mutating func beginSave() {
        saving = true
        error = nil
    }

    public mutating func endSave(error message: String?) {
        saving = false
        if let message {
            error = message
        } else {
            dismissed = true
        }
    }
}

public enum ManualFocusCopy {
    /// Shown on a new sheet while another focus is already active. Editing keeps the same list.
    public static func replacementNotice(hasActiveFocus: Bool, isEditing: Bool) -> String? {
        guard hasActiveFocus, !isEditing else { return nil }
        return "This replaces the active focus as Current Focus."
    }

    /// Subtle footer indicator for the Mac manual creation sheet, using the configured inclusive limits.
    public static func timeIndicator(remainingMinutes: Int, limits: FocusSizing) -> String {
        "\(remainingMinutes) / \(limits.minimum)–\(limits.maximum) min"
    }
}

/// Title and tag search for the captures offered inside the focus sheet.
public enum ManualFocusSearch {
    public static func matching(_ candidates: [MenuCandidate], query: String) -> [MenuCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return candidates }
        return candidates.filter { candidate in
            candidate.title.localizedStandardContains(trimmed)
                || candidate.tags.contains { $0.localizedStandardContains(trimmed) }
        }
    }

    /// VoiceOver label for a row that adds a capture, including the minutes the sheet is budgeting.
    public static func addLabel(for capture: MenuCandidate) -> String {
        "Add \(capture.title), \(capture.minutes) min left"
    }
}

/// Pending multi-selection state for the Mac Add Captures pop-up.
public struct ManualFocusCapturePicker: Equatable, Sendable {
    public var query = ""
    public private(set) var pendingIDs: [String] = []

    public init() {}

    public func available(from candidates: [MenuCandidate], excluding confirmedIDs: [String]) -> [MenuCandidate] {
        let excluded = Set(confirmedIDs)
        return ManualFocusSearch.matching(candidates, query: query)
            .filter { !excluded.contains($0.id) }
    }

    public func isSelected(_ id: String) -> Bool {
        pendingIDs.contains(id)
    }

    public mutating func toggle(_ id: String) {
        if let index = pendingIDs.firstIndex(of: id) {
            pendingIDs.remove(at: index)
        } else {
            pendingIDs.append(id)
        }
    }

    public mutating func finish(into draft: inout ManualFocusDraft) {
        let existing = Set(draft.itemIDs)
        for id in pendingIDs where !existing.contains(id) {
            draft.itemIDs.append(id)
        }
        cancel()
    }

    public mutating func cancel() {
        pendingIDs.removeAll()
        query = ""
    }
}

/// Mac Library → Build New Focus command routing (Automatic vs Manual) and startup deferral.
public struct MacBuildFocusState: Sendable {
    public var browsingMenu = false
    public var manualDraft: ManualFocusDraft?
    public private(set) var pendingManual = false
    public private(set) var pendingAutomatic = false

    public init() {}

    /// Opens the Weekly Menu and returns `true` when the menu controller is ready to start a rebuild.
    public mutating func triggerAutomatic(isReady: Bool) -> Bool {
        browsingMenu = true
        guard isReady else {
            pendingAutomatic = true
            return false
        }
        pendingAutomatic = false
        return true
    }

    /// Opens the New Focus sheet once the focus snapshot is ready. Returns `true` when Current Focus
    /// should be revealed to show conflict resolution instead of opening a new draft.
    public mutating func triggerManual(snapshot: FocusSnapshot?, isSaving: Bool) -> Bool {
        guard !isSaving else { return false }
        guard let snapshot else {
            pendingManual = true
            return false
        }
        pendingManual = false
        if let draft = snapshot.newFocusDraft() {
            manualDraft = draft
            return false
        }
        if snapshot.offersResolveFocusChanges {
            browsingMenu = false
            return true
        }
        return false
    }

    /// Runs a deferred Automatic rebuild once the menu controller is ready.
    public mutating func flushPendingAutomatic(isReady: Bool) -> Bool {
        guard pendingAutomatic, isReady else { return false }
        pendingAutomatic = false
        browsingMenu = true
        return true
    }

    /// Runs a deferred Manual request once the first focus snapshot arrives.
    public mutating func flushPendingManual(snapshot: FocusSnapshot?, isSaving: Bool) -> Bool {
        guard pendingManual else { return false }
        return triggerManual(snapshot: snapshot, isSaving: isSaving)
    }

    public mutating func didSaveFocus() {
        browsingMenu = false
    }
}

/// Where a draft's remaining time sits against the inclusive shortest and longest bundle.
public enum ManualFocusBudget: Equatable, Sendable {
    case short(minutes: Int)
    case withinRange
    case over(minutes: Int)

    /// Shown beside the capture controls while someone is still choosing.
    public var note: String? {
        switch self {
        case .short(let minutes): "\(minutes) more min needed"
        case .withinRange: nil
        case .over(let minutes): "\(minutes) min over the limit"
        }
    }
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
    /// Problems other than the time budget. The sheet shows `budget.note` for the limits.
    public let guidance: [String]
    public let budget: ManualFocusBudget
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
        var guidance: [String] = []
        func reject(_ message: String) {
            problems.append(message)
            guidance.append(message)
        }
        if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            reject("Enter a title.")
        }
        for id in draft.itemIDs {
            guard seen.insert(id).inserted else {
                reject("Each capture can appear once.")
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
                    : ReadingTime.fullMinutes(item, wordsPerMinute: sizing.wordsPerMinute)
                entries.append(MenuEntry(itemID: id, title: title, minutes: minutes ?? 0, reason: ""))
            }
        }
        if entries.count != rows.count {
            reject("Remove captures that are unavailable, completed outside this list or missing a duration.")
        }
        let total = rows.reduce(0) { total, row in
            let (minutes, overflow) = total.addingReportingOverflow(row.remainingMinutes ?? 0)
            return overflow ? Int.max : minutes
        }
        if rows.isEmpty { reject("Add a capture.") }
        let budget: ManualFocusBudget
        if total < sizing.minimum {
            budget = .short(minutes: sizing.minimum - total)
        } else if total > sizing.maximum {
            budget = .over(minutes: total - sizing.maximum)
        } else {
            budget = .withinRange
        }
        if let note = budget.note { problems.append(note) }
        return Self(rows: rows, candidates: candidates, remainingMinutes: total, problems: problems,
                    guidance: guidance, budget: budget, entries: entries)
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

    /// + New Focus stays in the column header or navigation toolbar, except while revisions conflict.
    public var offersNewFocus: Bool { choices.isEmpty }
    /// Edit Focus sits with the active manual list, and only when that list is not in conflict.
    public var offersEditFocus: Bool { choices.isEmpty && queue?.manualID != nil }
    /// Resolve Focus Changes stays available when independently saved revisions compete.
    public var offersResolveFocusChanges: Bool { !choices.isEmpty }
    /// Unavailable versions or a conflict, shown with the focus rather than in the New Focus row.
    public var needsFocusAttention: Bool { hasUnavailableVersions || offersResolveFocusChanges }
    /// True when revision files are still syncing from iCloud and no resolved focus head is available yet.
    public var isSyncingFocus: Bool { queue == nil && hasUnavailableVersions }

    /// A blank draft when New Focus is available. Nil while revisions conflict.
    public func newFocusDraft() -> ManualFocusDraft? {
        guard offersNewFocus else { return nil }
        return manualDraft(editing: false)
    }

    /// The current manual list when Edit Focus is available.
    public func editFocusDraft() -> ManualFocusDraft? {
        guard offersEditFocus else { return nil }
        return manualDraft(editing: true)
    }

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
