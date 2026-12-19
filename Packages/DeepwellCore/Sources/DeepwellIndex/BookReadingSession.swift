import Foundation
import Observation
import DeepwellModel

/// The book reader's pending bookmark. The last scroll in a burst is saved after a pause or when the reader closes.
@MainActor
@Observable
public final class BookReadingSession {
    public private(set) var item: Item
    public private(set) var errorMessage: String?

    private let url: URL
    private let saveDelay: Duration
    private let onChanged: () -> Void
    @ObservationIgnored private var pending: (position: BookPosition, reachedEnd: Bool)?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    public init(item: Item, url: URL, saveDelay: Duration = .nanoseconds(ReadingState.saveDelayNanoseconds),
                onChanged: @escaping () -> Void) {
        self.item = item
        self.url = url
        self.saveDelay = saveDelay
        self.onChanged = onChanged
    }

    public func open() {
        save { try ItemFileUpdater.openBook(at: url) }
    }

    public func track(_ position: BookPosition, reachedChapterEnd: Bool = false) {
        let finish = reachedChapterEnd && position.chapter == item.bookChapters.count - 1 && item.status != .done
        if let pending, pending.position == position, !finish { return }
        if pending == nil, item.bookPosition == position, !finish { return }
        pending = (position, finish)
        saveTask?.cancel()
        if finish {
            flush()
        } else {
            saveTask = Task { [weak self, saveDelay] in
                do { try await Task.sleep(for: saveDelay) } catch { return }
                self?.flush()
            }
        }
    }

    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard let pending else { return }
        if save({ try ItemFileUpdater.setBookPosition(pending.position, reachedChapterEnd: pending.reachedEnd, at: url) }) {
            self.pending = nil
        }
    }

    @discardableResult
    public func setStatus(_ status: ItemStatus) -> Bool {
        if status != .unread {
            flush()
            guard pending == nil else { return false }
        }
        guard save({ try ItemFileUpdater.setStatus(status, at: url) }) else { return false }
        saveTask?.cancel()
        saveTask = nil
        pending = nil
        return true
    }

    @discardableResult
    private func save(_ write: () throws -> ItemDocument) -> Bool {
        do {
            let updated = try write().item
            errorMessage = nil
            if updated != item {
                item = updated
                onChanged()
            }
            return true
        } catch {
            errorMessage = "Could not save reading progress. \(error.localizedDescription)"
            return false
        }
    }
}
