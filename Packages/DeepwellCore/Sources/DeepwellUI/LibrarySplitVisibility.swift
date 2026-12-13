import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The three library columns, for View > Focus Sidebar / List / Reader (⌘1 / ⌘2 / ⌘3).
public enum LibraryPane: String, Hashable, Sendable {
    case sidebar, list, reader
}

/// Column visibility transitions for the Mac three-column library (sidebar | list | reader).
public enum LibrarySplitVisibility {
    /// Selecting or re-activating an item collapses both sidebar and list so the reader takes the full window width.
    /// Clearing selection or selecting a missing row leaves the current visibility untouched.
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

    /// Revealing the middle list column (for example Weekly Menu or Current Focus) brings the
    /// columns back when collapsed to `.detailOnly`, while preserving `.doubleColumn` or `.all`.
    public static func afterRevealList(
        current: NavigationSplitViewVisibility
    ) -> NavigationSplitViewVisibility {
        current == .detailOnly ? .all : current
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
            afterRevealList(current: current)
        case .reader:
            current
        }
    }

    #if os(macOS)
    /// Adapts a `NavigationSplitViewVisibility` binding for macOS `NavigationSplitView`.
    /// On macOS, a three-column `NavigationSplitView` rewrites `.detailOnly` back to `.doubleColumn`;
    /// presenting `.doubleColumn` to SwiftUI lets `syncMacSplitViewColumns` collapse the middle column
    /// while still letting the toolbar toggle button restore `.all`.
    public static func macSplitViewBinding(
        for visibility: Binding<NavigationSplitViewVisibility>
    ) -> Binding<NavigationSplitViewVisibility> {
        Binding(
            get: {
                visibility.wrappedValue == .detailOnly ? .doubleColumn : visibility.wrappedValue
            },
            set: { newValue in
                if visibility.wrappedValue == .detailOnly, newValue == .doubleColumn {
                    return
                }
                visibility.wrappedValue = newValue
            }
        )
    }
    #endif
}

#if os(macOS)
public extension View {
    /// Syncs a three-column macOS `NavigationSplitView` with `NSSplitViewController` so `.detailOnly`
    /// collapses both the sidebar and middle list column, and clicking the toolbar toggle restores both.
    func syncMacSplitViewColumns(_ visibility: Binding<NavigationSplitViewVisibility>) -> some View {
        background(MacSplitViewColumnSync(visibility: visibility))
    }
}

/// Bridges SwiftUI's `NavigationSplitViewVisibility` to the underlying `NSSplitViewController` on macOS,
/// where SwiftUI otherwise leaves the middle content column non-collapsible (`canCollapse == false`).
private struct MacSplitViewColumnSync: NSViewRepresentable {
    @Binding var visibility: NavigationSplitViewVisibility

    func makeCoordinator() -> Coordinator {
        Coordinator(visibility: $visibility)
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onAttach = { [weak coordinator = context.coordinator] probe in
            coordinator?.attachAndApply(from: probe)
        }
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        context.coordinator.visibility = $visibility
        context.coordinator.attachAndApply(from: nsView)
    }

    final class ProbeView: NSView {
        var onAttach: ((ProbeView) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            onAttach?(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var visibility: Binding<NavigationSplitViewVisibility>
        private weak var splitViewController: NSSplitViewController?
        private var sidebarObservation: NSKeyValueObservation?
        private var isApplyingFromSwiftUI = false

        init(visibility: Binding<NavigationSplitViewVisibility>) {
            self.visibility = visibility
        }

        func attachAndApply(from probe: NSView) {
            if splitViewController == nil {
                guard let found = findSplitViewController(from: probe) else { return }
                attach(to: found)
            }
            applyCurrentVisibility()
        }

        private func attach(to splitVC: NSSplitViewController) {
            splitViewController = splitVC
            guard splitVC.splitViewItems.count >= 3 else { return }
            splitVC.splitViewItems[0].canCollapse = true
            splitVC.splitViewItems[1].canCollapse = true

            sidebarObservation = splitVC.splitViewItems[0].observe(\.isCollapsed, options: [.old, .new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.handleSidebarCollapseChange()
                }
            }
        }

        private func applyCurrentVisibility() {
            guard let splitVC = splitViewController, splitVC.splitViewItems.count >= 3 else { return }
            let sidebar = splitVC.splitViewItems[0]
            let content = splitVC.splitViewItems[1]
            sidebar.canCollapse = true
            content.canCollapse = true

            let wantSidebarCollapsed: Bool
            let wantContentCollapsed: Bool
            switch visibility.wrappedValue {
            case .detailOnly:
                wantSidebarCollapsed = true
                wantContentCollapsed = true
            case .doubleColumn:
                wantSidebarCollapsed = true
                wantContentCollapsed = false
            default:
                wantSidebarCollapsed = false
                wantContentCollapsed = false
            }

            guard sidebar.isCollapsed != wantSidebarCollapsed || content.isCollapsed != wantContentCollapsed else { return }
            isApplyingFromSwiftUI = true
            defer { isApplyingFromSwiftUI = false }
            content.isCollapsed = wantContentCollapsed
            sidebar.isCollapsed = wantSidebarCollapsed
        }

        private func handleSidebarCollapseChange() {
            guard !isApplyingFromSwiftUI,
                  let splitVC = splitViewController,
                  splitVC.splitViewItems.count >= 3 else { return }
            let sidebar = splitVC.splitViewItems[0]
            let content = splitVC.splitViewItems[1]

            if !sidebar.isCollapsed {
                if content.isCollapsed {
                    isApplyingFromSwiftUI = true
                    content.isCollapsed = false
                    isApplyingFromSwiftUI = false
                }
                if visibility.wrappedValue != .all {
                    let binding = visibility
                    DispatchQueue.main.async {
                        if binding.wrappedValue != .all {
                            binding.wrappedValue = .all
                        }
                    }
                }
            } else if !content.isCollapsed, visibility.wrappedValue != .doubleColumn {
                let binding = visibility
                DispatchQueue.main.async {
                    if binding.wrappedValue != .doubleColumn {
                        binding.wrappedValue = .doubleColumn
                    }
                }
            }
        }

        private func findSplitViewController(from view: NSView) -> NSSplitViewController? {
            var current: NSView? = view
            while let node = current {
                if let split = node as? NSSplitView, let controller = split.delegate as? NSSplitViewController {
                    return controller
                }
                current = node.superview
            }
            if let rootVC = view.window?.contentViewController,
               let found = findSplitViewController(in: rootVC) {
                return found
            }
            if let contentView = view.window?.contentView {
                return findSplitView(in: contentView)?.delegate as? NSSplitViewController
            }
            return nil
        }

        private func findSplitViewController(in vc: NSViewController) -> NSSplitViewController? {
            if let split = vc as? NSSplitViewController { return split }
            for child in vc.children {
                if let found = findSplitViewController(in: child) { return found }
            }
            return nil
        }

        private func findSplitView(in view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView { return split }
            for subview in view.subviews {
                if let found = findSplitView(in: subview) { return found }
            }
            return nil
        }
    }
}
#endif
