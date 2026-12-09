import Foundation
import DeepwellModel

/// The active queue and its current progress on this device.
public struct CurrentFocus: Equatable, Sendable {
    /// nil: nothing picked yet (no file, an unreadable one, or a menu without a pick). The phone says
    /// "Build a menu on your Mac".
    public var queue: WeekQueue?
    /// The queue's rows in pick order with each item's current status and progress, from the device's own index.
    public var progress: QueueProgress?

    public init(queue: WeekQueue?, items: [Item]) {
        self.queue = queue
        self.progress = queue.map { QueueProgress.compute(queue: $0, items: items) }
    }

    /// A queue whose progress is already worked out (the Mac app, from its index).
    public init(queue: WeekQueue?, progress: QueueProgress?) { self.queue = queue; self.progress = progress }

    /// Reads `<library>/.deepwell/menu.json` (coordinated, so iCloud downloads an evicted copy first; blocking, call
    /// it off the main thread) and maps it onto `items`.
    public static func load(library: URL, items: [Item]) -> CurrentFocus {
        let state = MenuStore(url: MenuStore.url(inLibrary: library)).focus(synchronize: true).state
        return CurrentFocus(queue: state.queue, items: items)
    }

    /// Same queue, new item states (after an index refresh), without reading the file again.
    public func updating(items: [Item]) -> CurrentFocus { CurrentFocus(queue: queue, items: items) }
}
