import SwiftUI
import XCTest
@testable import DeepwellUI
#if os(macOS)
import AppKit
#endif

final class LibrarySplitVisibilityTests: XCTestCase {
    func testPaneLayoutsExposeMenuTitlesIconsAndVisibilitiesInOrder() {
        XCTAssertEqual(LibraryPaneLayout.allCases, [.readerOnly, .listAndReader, .all])

        XCTAssertEqual(LibraryPaneLayout.readerOnly.title, "Show Reader Only")
        XCTAssertEqual(LibraryPaneLayout.readerOnly.systemImage, "rectangle")
        XCTAssertEqual(LibraryPaneLayout.readerOnly.visibility, .detailOnly)

        XCTAssertEqual(LibraryPaneLayout.listAndReader.title, "Show List and Reader")
        XCTAssertEqual(LibraryPaneLayout.listAndReader.systemImage, "rectangle.split.2x1")
        XCTAssertEqual(LibraryPaneLayout.listAndReader.visibility, .doubleColumn)

        XCTAssertEqual(LibraryPaneLayout.all.title, "Show Sidebar, List and Reader")
        XCTAssertEqual(LibraryPaneLayout.all.systemImage, "rectangle.split.3x1")
        XCTAssertEqual(LibraryPaneLayout.all.visibility, .all)
    }

    func testPaneLayoutInitialisesFromSplitViewVisibility() {
        XCTAssertEqual(LibraryPaneLayout(visibility: .detailOnly), .readerOnly)
        XCTAssertEqual(LibraryPaneLayout(visibility: .doubleColumn), .listAndReader)
        XCTAssertEqual(LibraryPaneLayout(visibility: .all), .all)
    }

    func testSelectingAnItemCollapsesToDetailOnly() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterSelectionChange(hasSelection: true, current: .all),
            .detailOnly
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterSelectionChange(hasSelection: true, current: .doubleColumn),
            .detailOnly
        )
    }

    func testClearingSelectionPreservesCurrentVisibility() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterSelectionChange(hasSelection: false, current: .all),
            .all
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterSelectionChange(hasSelection: false, current: .doubleColumn),
            .doubleColumn
        )
    }

    func testOpeningAReadableNudgeCollapsesToDetailOnly() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterOpenNudge(hasReadableItem: true),
            .detailOnly
        )
    }

    func testOpeningAnUnreadableNudgeShowsAllColumns() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterOpenNudge(hasReadableItem: false),
            .all
        )
    }

    func testRevealingListRestoresColumnsWhenCollapsedAndPreservesOpenLayouts() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterRevealList(current: .detailOnly),
            .all
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterRevealList(current: .doubleColumn),
            .doubleColumn
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterRevealList(current: .all),
            .all
        )
    }

    func testFocusingSidebarAlwaysShowsAllColumns() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.sidebar, current: .detailOnly),
            .all
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.sidebar, current: .doubleColumn),
            .all
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.sidebar, current: .all),
            .all
        )
    }

    func testFocusingListRevealsColumnsWhenCollapsedAndPreservesOpenLayouts() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.list, current: .detailOnly),
            .all
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.list, current: .doubleColumn),
            .doubleColumn
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.list, current: .all),
            .all
        )
    }

    func testFocusingReaderLeavesVisibilityUnchanged() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.reader, current: .detailOnly),
            .detailOnly
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.reader, current: .doubleColumn),
            .doubleColumn
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.reader, current: .all),
            .all
        )
    }

    #if os(macOS)
    @MainActor
    func testMacSplitViewCollapsesBothColumnsOnSelectAndRestoresViaToggleAndShortcuts() throws {
        _ = NSApplication.shared

        final class HarnessState: ObservableObject {
            @Published var columns: NavigationSplitViewVisibility = .all
            @Published var selection: String?

            func select(_ path: String?) {
                selection = path
                columns = LibrarySplitVisibility.afterSelectionChange(
                    hasSelection: path != nil,
                    current: columns
                )
            }

            func activate(_ path: String) {
                selection = path
                columns = LibrarySplitVisibility.afterSelectionChange(
                    hasSelection: true,
                    current: columns
                )
            }

            func focus(_ pane: LibraryPane) {
                columns = LibrarySplitVisibility.afterFocusPane(pane, current: columns)
            }
        }

        struct HarnessView: View {
            @ObservedObject var state: HarnessState

            var body: some View {
                NavigationSplitView(columnVisibility: LibrarySplitVisibility.macSplitViewBinding(for: $state.columns)) {
                    Text("Sidebar")
                        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
                } content: {
                    Text("List")
                        .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 600)
                } detail: {
                    Text(state.selection ?? "Select an item")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .syncMacSplitViewColumns($state.columns)
            }
        }

        let state = HarnessState()
        let host = NSHostingController(rootView: HarnessView(state: state))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.orderBack(nil)
        window.layoutIfNeeded()
        pumpRunLoop()

        let splitVC = try XCTUnwrap(findSplitViewController(in: window), "Expected NSSplitViewController inside NavigationSplitView")
        XCTAssertEqual(splitVC.splitViewItems.count, 3)
        XCTAssertFalse(splitVC.splitViewItems[0].isCollapsed, "Sidebar starts visible")
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed, "List starts visible")

        // 1. Selecting an article collapses both sidebar and list.
        state.select("articles/one.md")
        pumpRunLoop(seconds: 0.4)
        let afterSelect = splitVC.splitViewItems.map { "collapsed=\($0.isCollapsed),canCollapse=\($0.canCollapse)" }.joined(separator: "; ")
        XCTAssertEqual(state.columns, .detailOnly)
        XCTAssertTrue(splitVC.splitViewItems[0].isCollapsed, "Sidebar collapses: \(afterSelect)")
        XCTAssertTrue(splitVC.splitViewItems[1].isCollapsed, "List collapses: \(afterSelect)")

        // 2. Toolbar sidebar toggle brings columns back from .detailOnly.
        splitVC.toggleSidebar(nil)
        pumpRunLoop(seconds: 0.4)
        let afterToggle = splitVC.splitViewItems.map { "collapsed=\($0.isCollapsed),canCollapse=\($0.canCollapse)" }.joined(separator: "; ")
        XCTAssertNotEqual(state.columns, .detailOnly, "After toggle: \(afterToggle)")
        XCTAssertFalse(splitVC.splitViewItems[0].isCollapsed, "Toolbar toggle restores sidebar: \(afterToggle)")
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed, "Toolbar toggle restores list: \(afterToggle)")

        // 3. Re-activating the same already-selected article collapses both columns again.
        state.activate("articles/one.md")
        pumpRunLoop()
        XCTAssertEqual(state.columns, .detailOnly)
        XCTAssertTrue(splitVC.splitViewItems[0].isCollapsed, "Re-activating the same item collapses sidebar")
        XCTAssertTrue(splitVC.splitViewItems[1].isCollapsed, "Re-activating the same item collapses list")

        // 4. ⌘1 (Focus Sidebar) brings both columns back.
        state.focus(.sidebar)
        pumpRunLoop()
        XCTAssertEqual(state.columns, .all)
        XCTAssertFalse(splitVC.splitViewItems[0].isCollapsed, "⌘1 restores sidebar")
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed, "⌘1 restores list")

        // 5. Collapse again, then ⌘2 (Focus List) brings both columns back.
        state.activate("articles/one.md")
        pumpRunLoop()
        XCTAssertTrue(splitVC.splitViewItems[0].isCollapsed)
        XCTAssertTrue(splitVC.splitViewItems[1].isCollapsed)

        state.focus(.list)
        pumpRunLoop()
        XCTAssertEqual(state.columns, .all)
        XCTAssertFalse(splitVC.splitViewItems[0].isCollapsed, "⌘2 restores sidebar from .detailOnly")
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed, "⌘2 restores list from .detailOnly")

        window.close()
    }

    @MainActor
    func testMacSplitViewTransitionsAcrossAllLayoutsAndStaysInSync() throws {
        _ = NSApplication.shared
        XCTAssertGreaterThan(LibrarySplitVisibility.transitionDuration, 0)

        final class HarnessState: ObservableObject {
            @Published var columns: NavigationSplitViewVisibility = .all

            func setLayout(_ layout: LibraryPaneLayout) {
                withAnimation(LibrarySplitVisibility.transitionAnimation) {
                    columns = layout.visibility
                }
            }

            func focus(_ pane: LibraryPane) {
                withAnimation(LibrarySplitVisibility.transitionAnimation) {
                    columns = LibrarySplitVisibility.afterFocusPane(pane, current: columns)
                }
            }
        }

        struct HarnessView: View {
            @ObservedObject var state: HarnessState

            var body: some View {
                NavigationSplitView(columnVisibility: LibrarySplitVisibility.macSplitViewBinding(for: $state.columns)) {
                    Text("Sidebar")
                        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
                } content: {
                    Text("List")
                        .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 600)
                } detail: {
                    Text("Reader")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .syncMacSplitViewColumns($state.columns)
            }
        }

        let state = HarnessState()
        let host = NSHostingController(rootView: HarnessView(state: state))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.orderBack(nil)
        window.layoutIfNeeded()
        pumpRunLoop()

        let splitVC = try XCTUnwrap(findSplitViewController(in: window))
        let settleSeconds = LibrarySplitVisibility.transitionDuration + 0.2

        func assertLayout(
            _ expected: LibraryPaneLayout,
            sidebarCollapsed: Bool,
            contentCollapsed: Bool,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            XCTAssertEqual(LibraryPaneLayout(visibility: state.columns), expected, file: file, line: line)
            XCTAssertEqual(splitVC.splitViewItems[0].isCollapsed, sidebarCollapsed, "sidebar", file: file, line: line)
            XCTAssertEqual(splitVC.splitViewItems[1].isCollapsed, contentCollapsed, "content", file: file, line: line)
        }

        // All 6 ordered pairs among .all, .listAndReader, .readerOnly.
        state.setLayout(.listAndReader)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.listAndReader, sidebarCollapsed: true, contentCollapsed: false)

        state.setLayout(.readerOnly)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.readerOnly, sidebarCollapsed: true, contentCollapsed: true)

        state.setLayout(.listAndReader)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.listAndReader, sidebarCollapsed: true, contentCollapsed: false)

        state.setLayout(.all)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.all, sidebarCollapsed: false, contentCollapsed: false)

        state.setLayout(.readerOnly)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.readerOnly, sidebarCollapsed: true, contentCollapsed: true)

        state.setLayout(.all)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.all, sidebarCollapsed: false, contentCollapsed: false)

        // Toolbar sidebar toggle stays in sync from .all, .listAndReader, and .readerOnly.
        splitVC.toggleSidebar(nil)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.listAndReader, sidebarCollapsed: true, contentCollapsed: false)

        splitVC.toggleSidebar(nil)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.all, sidebarCollapsed: false, contentCollapsed: false)

        state.setLayout(.readerOnly)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.readerOnly, sidebarCollapsed: true, contentCollapsed: true)

        splitVC.toggleSidebar(nil)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.all, sidebarCollapsed: false, contentCollapsed: false)

        // Rapid back-to-back transitions settle in the final target layout without KVO clobbering state.
        state.setLayout(.readerOnly)
        pumpRunLoop(seconds: 0.03)
        state.setLayout(.listAndReader)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.listAndReader, sidebarCollapsed: true, contentCollapsed: false)

        state.focus(.sidebar)
        pumpRunLoop(seconds: 0.03)
        state.setLayout(.readerOnly)
        pumpRunLoop(seconds: settleSeconds)
        assertLayout(.readerOnly, sidebarCollapsed: true, contentCollapsed: true)

        window.close()
    }

    @MainActor
    private func pumpRunLoop(seconds: TimeInterval = 0.05) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    @MainActor
    private func findSplitViewController(in window: NSWindow) -> NSSplitViewController? {
        if let vc = window.contentViewController, let found = findSplitViewController(in: vc) {
            return found
        }
        guard let root = window.contentView else { return nil }
        return findSplitView(in: root)?.delegate as? NSSplitViewController
    }

    @MainActor
    private func findSplitViewController(in vc: NSViewController) -> NSSplitViewController? {
        if let split = vc as? NSSplitViewController { return split }
        for child in vc.children {
            if let found = findSplitViewController(in: child) { return found }
        }
        return nil
    }

    @MainActor
    private func findSplitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        for subview in view.subviews {
            if let found = findSplitView(in: subview) { return found }
        }
        return nil
    }
    #endif
}
