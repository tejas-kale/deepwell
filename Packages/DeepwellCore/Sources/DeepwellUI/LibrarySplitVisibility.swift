import SwiftUI

/// The three library columns, for View > Focus Sidebar / List / Reader (⌘1 / ⌘2 / ⌘3).
public enum LibraryPane: String, Hashable, Sendable {
    case sidebar, list, reader
}

/// Column visibility transitions for the Mac three-column library (sidebar | list | reader).
public enum LibrarySplitVisibility {
    /// Selecting an item collapses both sidebar and list so the reader takes the full window width.
    /// Clearing selection leaves the current visibility untouched.
    public static func afterSelectionChange(
        hasSelection: Bool,
        current: NavigationSplitViewVisibility
    ) -> NavigationSplitViewVisibility {
        hasSelection ? .detailOnly : current
    }

    /// Clicking a reading nudge collapses to the reader when the item is readable, or reveals
    /// all columns so Current Focus is visible when the item is missing or already done.
    public static func afterOpenNudge(hasReadableItem: Bool) -> NavigationSplitViewVisibility {
        hasReadableItem ? .detailOnly : .all
    }

    /// Focusing the sidebar always reveals all columns; focusing the list reveals columns when
    /// collapsed to `.detailOnly`, while leaving `.doubleColumn` or `.all` untouched.
    public static func afterFocusPane(
        _ pane: LibraryPane,
        current: NavigationSplitViewVisibility
    ) -> NavigationSplitViewVisibility {
        switch pane {
        case .sidebar:
            .all
        case .list:
            current == .detailOnly ? .all : current
        case .reader:
            current
        }
    }
}
