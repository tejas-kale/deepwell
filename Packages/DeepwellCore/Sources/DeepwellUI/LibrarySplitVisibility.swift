import SwiftUI
#if os(macOS)
import AppKit
import QuartzCore
#endif

/// The three library columns, for View > Focus Sidebar / List / Reader (⌘1 / ⌘2 / ⌘3).
public enum LibraryPane: String, Hashable, Sendable {
    case sidebar, list, reader
}

/// The three pane layouts for the Mac library window (View menu, ⌃1 / ⌃2 / ⌃3).
public enum LibraryPaneLayout: String, CaseIterable, Hashable, Sendable {
    case readerOnly
    case listAndReader
    case all

    public var title: String {
        switch self {
        case .readerOnly: "Show Reader Only"
        case .listAndReader: "Show List and Reader"
        case .all: "Show Sidebar, List and Reader"
        }
    }

    public var systemImage: String {
        switch self {
        case .readerOnly: "rectangle"
        case .listAndReader: "rectangle.split.2x1"
        case .all: "rectangle.split.3x1"
        }
    }

    public var shortcutKey: KeyEquivalent {
        switch self {
        case .readerOnly: "1"
        case .listAndReader: "2"
        case .all: "3"
        }
    }

    public var visibility: NavigationSplitViewVisibility {
        switch self {
        case .readerOnly: .detailOnly
        case .listAndReader: .doubleColumn
        case .all: .all
        }
    }

    public func isSelected(for visibility: NavigationSplitViewVisibility) -> Bool {
        LibraryPaneLayout(visibility: visibility) == self
    }

    public init(visibility: NavigationSplitViewVisibility) {
        switch visibility {
        case .detailOnly:
            self = .readerOnly
        case .doubleColumn:
            self = .listAndReader
        default:
            self = .all
        }
    }
}

/// Column visibility transitions for the Mac three-column library (sidebar | list | reader).
public enum LibrarySplitVisibility {
    /// Duration used for animated transitions between Mac split-view pane layouts.
    public static let transitionDuration: TimeInterval = 0.25

    /// SwiftUI animation matching the AppKit split-view column transition.
    public static var transitionAnimation: Animation {
        .easeInOut(duration: transitionDuration)
    }

    /// True when the leftmost sidebar column is visible (`.all` layout); false when collapsed (`.doubleColumn` or `.detailOnly`).
    public static func isSidebarVisible(_ visibility: NavigationSplitViewVisibility) -> Bool {
        LibraryPaneLayout(visibility: visibility) == .all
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
    /// On macOS, a three-column `NavigationSplitView` rewrites `.detailOnly` back to `.doubleColumn`
    /// and can also write stale states back when an animated transition is interrupted. Presenting
    /// `.doubleColumn` for `.detailOnly` and ignoring SwiftUI write-backs lets `syncMacSplitViewColumns`
    /// remain the single source of truth syncing `NSSplitViewController` changes back to `visibility`.
    public static func macSplitViewBinding(
        for visibility: Binding<NavigationSplitViewVisibility>
    ) -> Binding<NavigationSplitViewVisibility> {
        Binding(
            get: {
                visibility.wrappedValue == .detailOnly ? .doubleColumn : visibility.wrappedValue
            },
            set: { _ in }
        )
    }
    #endif
}

#if os(macOS)
/// View menu layout commands (`Show Reader Only`, `Show List and Reader`, `Show Sidebar, List and Reader`)
/// with active checkmarks, explicit pane icons, and `⌃1` to `⌃3` shortcuts.
public struct LibraryPaneLayoutMenuItems: View {
    let visibility: NavigationSplitViewVisibility
    let onSelect: (LibraryPaneLayout) -> Void

    public init(
        visibility: NavigationSplitViewVisibility,
        onSelect: @escaping (LibraryPaneLayout) -> Void
    ) {
        self.visibility = visibility
        self.onSelect = onSelect
    }

    public var body: some View {
        ForEach(LibraryPaneLayout.allCases, id: \.self) { layout in
            Toggle(isOn: Binding(
                get: { layout.isSelected(for: visibility) },
                set: { _ in onSelect(layout) }
            )) {
                Label(layout.title, systemImage: layout.systemImage)
                    .labelStyle(.titleAndIcon)
            }
            .keyboardShortcut(layout.shortcutKey, modifiers: .control)
        }
    }
}

/// Three-column Mac library split view (`sidebar | content | detail`).
/// Keeps `columns` in sync with `NSSplitViewController` and removes the toolbar sidebar toggle button.
public struct MacLibrarySplitView<Sidebar: View, Content: View, Detail: View>: View {
    @Binding var columns: NavigationSplitViewVisibility
    let sidebar: Sidebar
    let content: Content
    let detail: Detail

    public init(
        columns: Binding<NavigationSplitViewVisibility>,
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder content: () -> Content,
        @ViewBuilder detail: () -> Detail
    ) {
        self._columns = columns
        self.sidebar = sidebar()
        self.content = content()
        self.detail = detail()
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: LibrarySplitVisibility.macSplitViewBinding(for: $columns)) {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
                .toolbar(removing: .sidebarToggle)
        } content: {
            content
                .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 600)
        } detail: {
            detail
        }
        .syncMacSplitViewColumns($columns)
    }
}

public extension View {
    /// Syncs a three-column macOS `NavigationSplitView` with `NSSplitViewController` so `.detailOnly`
    /// collapses both the sidebar and middle list column while keeping visibility state in sync.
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
        private var hasAppliedInitialVisibility = false
        private var isAnimatingSidebar = false
        private var expectedSidebarCollapsed: Bool?
        private var animationGeneration: UInt64 = 0

        init(visibility: Binding<NavigationSplitViewVisibility>) {
            self.visibility = visibility
        }

        private var effectiveDuration: TimeInterval {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : LibrarySplitVisibility.transitionDuration
        }

        func attachAndApply(from probe: NSView) {
            if splitViewController == nil {
                guard let found = findSplitViewController(from: probe) else { return }
                attach(to: found)
                applyCurrentVisibility(animated: false)
                hasAppliedInitialVisibility = true
                return
            }
            applyCurrentVisibility(animated: hasAppliedInitialVisibility)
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

        private func applyCurrentVisibility(animated: Bool) {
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

            animateColumns(
                sidebar: sidebar,
                content: content,
                wantSidebarCollapsed: wantSidebarCollapsed,
                wantContentCollapsed: wantContentCollapsed,
                animated: animated
            )
        }

        private func animateColumns(
            sidebar: NSSplitViewItem,
            content: NSSplitViewItem,
            wantSidebarCollapsed: Bool?,
            wantContentCollapsed: Bool?,
            animated: Bool
        ) {
            let sidebarNeedsChange = wantSidebarCollapsed.map { sidebar.isCollapsed != $0 } ?? false
            let contentNeedsChange = wantContentCollapsed.map { content.isCollapsed != $0 } ?? false
            guard sidebarNeedsChange || contentNeedsChange else { return }

            let duration = animated ? effectiveDuration : 0
            animationGeneration &+= 1
            let generation = animationGeneration

            if duration <= 0 {
                let wasAnimatingSidebar = isAnimatingSidebar
                if sidebarNeedsChange { isAnimatingSidebar = true }
                defer { isAnimatingSidebar = wasAnimatingSidebar }
                if let wantContentCollapsed, contentNeedsChange {
                    content.isCollapsed = wantContentCollapsed
                }
                if let wantSidebarCollapsed, sidebarNeedsChange {
                    sidebar.isCollapsed = wantSidebarCollapsed
                }
                expectedSidebarCollapsed = nil
                return
            }

            if sidebarNeedsChange {
                isAnimatingSidebar = true
                expectedSidebarCollapsed = wantSidebarCollapsed
            }

            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                context.allowsImplicitAnimation = true
                if let wantContentCollapsed, contentNeedsChange {
                    content.animator().isCollapsed = wantContentCollapsed
                }
                if let wantSidebarCollapsed, sidebarNeedsChange {
                    sidebar.animator().isCollapsed = wantSidebarCollapsed
                }
            } completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.finishAnimation(generation: generation)
                }
            }
        }

        private func finishAnimation(generation: UInt64) {
            guard generation == animationGeneration else { return }
            let expectedSidebar = expectedSidebarCollapsed
            isAnimatingSidebar = false
            expectedSidebarCollapsed = nil

            // Reconcile if the user toggled the sidebar toolbar button while a programmatic animation was in flight.
            if let expectedSidebar,
               let splitVC = splitViewController,
               splitVC.splitViewItems.count >= 3,
               splitVC.splitViewItems[0].isCollapsed != expectedSidebar {
                handleSidebarCollapseChange()
            }
        }

        private func handleSidebarCollapseChange() {
            guard !isAnimatingSidebar,
                  let splitVC = splitViewController,
                  splitVC.splitViewItems.count >= 3 else { return }
            let sidebar = splitVC.splitViewItems[0]
            let content = splitVC.splitViewItems[1]

            if !sidebar.isCollapsed, content.isCollapsed {
                animateColumns(
                    sidebar: sidebar,
                    content: content,
                    wantSidebarCollapsed: nil,
                    wantContentCollapsed: false,
                    animated: true
                )
            }

            DispatchQueue.main.async { [weak self] in
                self?.syncVisibilityFromSplitView()
            }
        }

        private func syncVisibilityFromSplitView() {
            guard !isAnimatingSidebar,
                  let splitVC = splitViewController,
                  splitVC.splitViewItems.count >= 3 else { return }
            let sidebar = splitVC.splitViewItems[0]
            let content = splitVC.splitViewItems[1]

            if !sidebar.isCollapsed {
                if visibility.wrappedValue != .all {
                    visibility.wrappedValue = .all
                }
            } else if !content.isCollapsed, visibility.wrappedValue != .doubleColumn {
                visibility.wrappedValue = .doubleColumn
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
