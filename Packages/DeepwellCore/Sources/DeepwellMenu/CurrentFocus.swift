import Foundation
import DeepwellModel

/// The active queue and its current progress on this device.
public struct CurrentFocus: Equatable, Sendable {
    /// The active queue, if one has been picked or saved.
    public var queue: WeekQueue?
    /// The queue's rows in pick order with each item's current status and progress, from the device's own index.
    public var progress: QueueProgress?

    public init(queue: WeekQueue?, items: [Item], wordsPerMinute: Int) {
        self.queue = queue
        self.progress = queue.map { QueueProgress.compute(queue: $0, items: items, wordsPerMinute: wordsPerMinute) }
    }

    /// A queue whose progress is already worked out (the Mac app, from its index).
    public init(queue: WeekQueue?, progress: QueueProgress?) { self.queue = queue; self.progress = progress }

    /// Reads the library's shared focus, including picks saved by older builds. Call off the main thread.
    public static func load(library: URL, items: [Item], wordsPerMinute: Int) -> CurrentFocus {
        let state = MenuStore(url: MenuStore.url(inLibrary: library)).focus(synchronize: true).state
        return CurrentFocus(queue: state.queue, items: items, wordsPerMinute: wordsPerMinute)
    }

    /// Same queue, new item states or reading speed, without reading the file again.
    public func updating(items: [Item], wordsPerMinute: Int) -> CurrentFocus {
        CurrentFocus(queue: queue, items: items, wordsPerMinute: wordsPerMinute)
    }
}
