import SwiftUI
import XCTest
@testable import DeepwellUI
import DeepwellIndex
import DeepwellLibrary
import DeepwellModel
#if os(macOS)
import AppKit
#endif

final class LibrarySplitVisibilityTests: XCTestCase {
    func testPaneLayoutsExposeMenuTitlesIconsAndVisibilitiesInOrder() {
        XCTAssertEqual(LibraryPaneLayout.allCases, [.readerOnly, .listAndReader, .all])

        XCTAssertEqual(LibraryPaneLayout.readerOnly.title, "Show Reader Only")
        XCTAssertEqual(LibraryPaneLayout.readerOnly.systemImage, "rectangle")
        XCTAssertEqual(LibraryPaneLayout.readerOnly.shortcutKey, "1")
        XCTAssertEqual(LibraryPaneLayout.readerOnly.visibility, .detailOnly)
        XCTAssertTrue(LibraryPaneLayout.readerOnly.isSelected(for: .detailOnly))
        XCTAssertFalse(LibraryPaneLayout.readerOnly.isSelected(for: .all))

        XCTAssertEqual(LibraryPaneLayout.listAndReader.title, "Show List and Reader")
        XCTAssertEqual(LibraryPaneLayout.listAndReader.systemImage, "rectangle.split.2x1")
        XCTAssertEqual(LibraryPaneLayout.listAndReader.shortcutKey, "2")
        XCTAssertEqual(LibraryPaneLayout.listAndReader.visibility, .doubleColumn)
        XCTAssertTrue(LibraryPaneLayout.listAndReader.isSelected(for: .doubleColumn))

        XCTAssertEqual(LibraryPaneLayout.all.title, "Show Sidebar, List and Reader")
        XCTAssertEqual(LibraryPaneLayout.all.systemImage, "rectangle.split.3x1")
        XCTAssertEqual(LibraryPaneLayout.all.shortcutKey, "3")
        XCTAssertEqual(LibraryPaneLayout.all.visibility, .all)
        XCTAssertTrue(LibraryPaneLayout.all.isSelected(for: .all))
    }

    func testPaneLayoutInitialisesFromSplitViewVisibility() {
        XCTAssertEqual(LibraryPaneLayout(visibility: .detailOnly), .readerOnly)
        XCTAssertEqual(LibraryPaneLayout(visibility: .doubleColumn), .listAndReader)
        XCTAssertEqual(LibraryPaneLayout(visibility: .all), .all)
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
    func testMacSplitViewPreservesLayoutAcrossFocusCapturesAndAnnotations() throws {
        _ = NSApplication.shared

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("deepwell-split-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let focusItem = Item(id: "item-focus", type: .article, title: "Focus Article", sourceURL: URL(string: "https://example.com/focus"))
        let captureItem = Item(id: "item-capture", type: .article, title: "Captured Article", sourceURL: URL(string: "https://example.com/capture"))
        let annotatedItem = Item(id: "item-annotated", type: .article, title: "Annotated Article", sourceURL: URL(string: "https://example.com/annotated"))
        let focusPath = try ItemFileWriter.write(ItemDocument(item: focusItem, body: "Body for Focus Article"), into: tmp)
            .path.replacingOccurrences(of: tmp.path + "/", with: "")
        let capturePath = try ItemFileWriter.write(ItemDocument(item: captureItem, body: "Body for Captured Article"), into: tmp)
            .path.replacingOccurrences(of: tmp.path + "/", with: "")
        let annotatedPath = try ItemFileWriter.write(ItemDocument(item: annotatedItem, body: "Body for Annotated Article"), into: tmp)
            .path.replacingOccurrences(of: tmp.path + "/", with: "")

        let index = try LibraryIndex()
        try LibrarySync(root: tmp, index: index).sync()

        let articleAnnotations = ArticleAnnotationsModel(itemID: annotatedItem.id, library: tmp, index: index)
        _ = try XCTUnwrap(articleAnnotations.addHighlight(
            anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 10, quote: "Body for A"),
            note: "Important passage"
        ))
        let annotationsModel = LibraryAnnotationsModel(index: index, library: tmp)
        let annotationHit = try XCTUnwrap(annotationsModel.results.first)

        enum SectionMode { case currentFocus, allCaptures, annotations }

        final class HarnessState: ObservableObject {
            @Published var columns: NavigationSplitViewVisibility = .all
            @Published var section: SectionMode = .currentFocus
            @Published var selection: String?
            @Published var renderedReaderPath: String?

            func setLayout(_ layout: LibraryPaneLayout) {
                withAnimation(LibrarySplitVisibility.transitionAnimation) {
                    columns = layout.visibility
                }
            }

            func focus(_ pane: LibraryPane) {
                columns = LibrarySplitVisibility.afterFocusPane(pane, current: columns)
            }
        }

        struct HarnessView: View {
            @ObservedObject var state: HarnessState
            let annotationsModel: LibraryAnnotationsModel
            let entries: [(path: String, title: String)]

            var body: some View {
                MacLibrarySplitView(columns: $state.columns) {
                    Text("Sidebar")
                } content: {
                    Group {
                        switch state.section {
                        case .currentFocus:
                            List(entries.prefix(1), id: \.path, selection: $state.selection) { entry in
                                Text(entry.title).tag(entry.path)
                            }
                        case .allCaptures:
                            List(entries, id: \.path, selection: $state.selection) { entry in
                                Text(entry.title).tag(entry.path)
                            }
                        case .annotations:
                            LibraryAnnotationsView(model: annotationsModel) { hit in
                                state.selection = hit.itemPath
                            }
                        }
                    }
                } detail: {
                    Group {
                        if let path = state.selection,
                           let title = entries.first(where: { $0.path == path })?.title {
                            Text(title)
                                .onAppear { state.renderedReaderPath = path }
                                .id(path)
                        } else {
                            Text("Select an item")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }

        let state = HarnessState()
        let entries = [
            (path: focusPath, title: focusItem.title),
            (path: capturePath, title: captureItem.title),
            (path: annotatedPath, title: annotatedItem.title),
        ]
        let host = NSHostingController(rootView: HarnessView(state: state, annotationsModel: annotationsModel, entries: entries))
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

        let splitVC = try XCTUnwrap(findSplitViewController(in: window), "Expected NSSplitViewController inside MacLibrarySplitView")
        let settleSeconds = LibrarySplitVisibility.transitionDuration + 0.2
        XCTAssertEqual(splitVC.splitViewItems.count, 3)

        // 1. Current Focus: selecting and re-activating keeps .all unchanged and updates the reader.
        state.section = .currentFocus
        state.selection = focusPath
        pumpRunLoop(seconds: settleSeconds)
        XCTAssertEqual(state.renderedReaderPath, focusPath)
        XCTAssertEqual(state.columns, .all)
        XCTAssertFalse(splitVC.splitViewItems[0].isCollapsed, "Sidebar stays visible on Current Focus select")
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed, "List stays visible on Current Focus select")

        // Re-activating the same already-selected article keeps .all unchanged.
        state.selection = focusPath
        pumpRunLoop()
        XCTAssertEqual(state.renderedReaderPath, focusPath)
        XCTAssertEqual(state.columns, .all)
        XCTAssertFalse(splitVC.splitViewItems[0].isCollapsed)
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed)

        // 2. All Captures in .doubleColumn: selecting and re-activating leaves list and reader visible.
        state.setLayout(.listAndReader)
        pumpRunLoop(seconds: settleSeconds)
        state.section = .allCaptures
        state.selection = capturePath
        pumpRunLoop()
        XCTAssertEqual(state.renderedReaderPath, capturePath)
        XCTAssertEqual(state.columns, .doubleColumn)
        XCTAssertTrue(splitVC.splitViewItems[0].isCollapsed, "Sidebar stays collapsed in .doubleColumn")
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed, "List stays visible in .doubleColumn")

        // 3. Annotations: opening an annotation from LibraryAnnotationsView updates the reader without collapsing panes.
        state.setLayout(.all)
        pumpRunLoop(seconds: settleSeconds)
        state.section = .annotations
        window.layoutIfNeeded()
        pumpRunLoop(seconds: 0.2)
        let contentView = splitVC.splitViewItems[1].viewController.view
        contentView.layoutSubtreeIfNeeded()
        let annotationsTable = try XCTUnwrap(findTableView(in: contentView), "Expected NSTableView inside LibraryAnnotationsView")
        XCTAssertEqual(annotationsTable.numberOfRows, 1, "Expected LibraryAnnotationsView to render the annotation row")
        let annotationsView = LibraryAnnotationsView(model: annotationsModel) { hit in
            state.selection = hit.itemPath
        }
        annotationsView.onOpen(annotationHit)
        pumpRunLoop()
        XCTAssertEqual(state.selection, annotationHit.itemPath)
        XCTAssertEqual(state.renderedReaderPath, annotationHit.itemPath)
        XCTAssertEqual(state.columns, .all)
        XCTAssertFalse(splitVC.splitViewItems[0].isCollapsed, "Sidebar stays visible on Annotations select")
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed, "List stays visible on Annotations select")

        // 4. In .detailOnly, selecting an article keeps .detailOnly, and ⌘1 / ⌘2 restore columns.
        state.setLayout(.readerOnly)
        pumpRunLoop(seconds: settleSeconds)
        state.selection = focusPath
        pumpRunLoop()
        XCTAssertEqual(state.renderedReaderPath, focusPath)
        XCTAssertEqual(state.columns, .detailOnly)
        XCTAssertTrue(splitVC.splitViewItems[0].isCollapsed)
        XCTAssertTrue(splitVC.splitViewItems[1].isCollapsed)

        state.focus(.sidebar)
        pumpRunLoop(seconds: settleSeconds)
        XCTAssertEqual(state.columns, .all)
        XCTAssertFalse(splitVC.splitViewItems[0].isCollapsed, "⌘1 restores sidebar")
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed, "⌘1 restores list")

        state.setLayout(.readerOnly)
        pumpRunLoop(seconds: settleSeconds)
        state.focus(.list)
        pumpRunLoop(seconds: settleSeconds)
        XCTAssertEqual(state.columns, .all)
        XCTAssertFalse(splitVC.splitViewItems[0].isCollapsed, "⌘2 restores sidebar from .detailOnly")
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed, "⌘2 restores list from .detailOnly")

        window.close()
    }

    @MainActor
    func testMacSplitViewRemovesToolbarSidebarToggle() throws {
        _ = NSApplication.shared

        final class HarnessState: ObservableObject {
            @Published var columns: NavigationSplitViewVisibility = .all
            @Published var searchText = ""
        }

        struct HarnessView: View {
            @ObservedObject var state: HarnessState

            var body: some View {
                MacLibrarySplitView(columns: $state.columns) {
                    Text("Sidebar")
                } content: {
                    Text("List")
                        .searchable(text: $state.searchText, placement: .toolbar, prompt: "Search")
                } detail: {
                    Text("Reader")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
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
        pumpRunLoop(seconds: 0.2)

        let itemIDs = (window.toolbar?.items ?? []).map(\.itemIdentifier)
        XCTAssertFalse(itemIDs.isEmpty, "Expected toolbar to be populated with the search item")
        XCTAssertFalse(
            itemIDs.contains(.toggleSidebar),
            "Expected .toggleSidebar to be removed from toolbar, got \(itemIDs.map(\.rawValue))"
        )
        XCTAssertFalse(
            itemIDs.contains { $0.rawValue.localizedCaseInsensitiveContains("toggleSidebar") },
            "Expected no sidebar toggle item in toolbar, got \(itemIDs.map(\.rawValue))"
        )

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
                        .toolbar(removing: .sidebarToggle)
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
    func testMacSplitViewSecondToolbarClickDuringListRestoreReconcilesAndSurvivesRedraw() throws {
        _ = NSApplication.shared

        final class HarnessState: ObservableObject {
            @Published var columns: NavigationSplitViewVisibility = .all
            @Published var redrawTick = 0

            func setLayout(_ layout: LibraryPaneLayout) {
                withAnimation(LibrarySplitVisibility.transitionAnimation) {
                    columns = layout.visibility
                }
            }
        }

        struct HarnessView: View {
            @ObservedObject var state: HarnessState

            var body: some View {
                NavigationSplitView(columnVisibility: LibrarySplitVisibility.macSplitViewBinding(for: $state.columns)) {
                    Text("Sidebar \(state.redrawTick)")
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

        state.setLayout(.readerOnly)
        pumpRunLoop(seconds: settleSeconds)
        XCTAssertEqual(LibraryPaneLayout(visibility: state.columns), .readerOnly)
        XCTAssertTrue(splitVC.splitViewItems[0].isCollapsed)
        XCTAssertTrue(splitVC.splitViewItems[1].isCollapsed)

        // First toolbar click opens Sidebar and starts List opening animation.
        // Second click closes Sidebar before the List animation finishes.
        splitVC.toggleSidebar(nil)
        pumpRunLoop(seconds: 0.03)
        splitVC.toggleSidebar(nil)
        pumpRunLoop(seconds: settleSeconds)

        XCTAssertEqual(LibraryPaneLayout(visibility: state.columns), .listAndReader)
        XCTAssertTrue(splitVC.splitViewItems[0].isCollapsed, "Second toolbar click must keep sidebar collapsed")
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed, "List remains open after second toolbar click")

        // A subsequent SwiftUI redraw must not reopen the sidebar.
        state.redrawTick += 1
        pumpRunLoop(seconds: 0.1)
        XCTAssertEqual(LibraryPaneLayout(visibility: state.columns), .listAndReader)
        XCTAssertTrue(splitVC.splitViewItems[0].isCollapsed, "Later redraw must not reopen sidebar")
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed)

        window.close()
    }

    @MainActor
    func testMacSplitViewAnimatesPaneWidthSmoothlyAndSyncsMenuCommandsAndFocus() throws {
        _ = NSApplication.shared

        final class HarnessState: ObservableObject {
            @Published var columns: NavigationSplitViewVisibility = .all
            @Published var requestedPane: LibraryPane?

            func setLayout(_ layout: LibraryPaneLayout) {
                withAnimation(LibrarySplitVisibility.transitionAnimation) {
                    columns = layout.visibility
                }
            }

            func focus(_ pane: LibraryPane) {
                withAnimation(LibrarySplitVisibility.transitionAnimation) {
                    columns = LibrarySplitVisibility.afterFocusPane(pane, current: columns)
                }
                requestedPane = pane
            }
        }

        struct HarnessView: View {
            @ObservedObject var state: HarnessState
            @FocusState private var focusedPane: LibraryPane?
            let onFocusChange: (LibraryPane?) -> Void

            var body: some View {
                VStack(spacing: 0) {
                    Menu("View") {
                        LibraryPaneLayoutMenuItems(visibility: state.columns) { layout in
                            state.setLayout(layout)
                        }
                    }
                    NavigationSplitView(columnVisibility: LibrarySplitVisibility.macSplitViewBinding(for: $state.columns)) {
                        Text("Sidebar")
                            .focusable()
                            .focused($focusedPane, equals: .sidebar)
                            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
                    } content: {
                        Text("List")
                            .focusable()
                            .focused($focusedPane, equals: .list)
                            .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 600)
                    } detail: {
                        Text("Reader")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .focusable()
                            .focused($focusedPane, equals: .reader)
                    }
                    .syncMacSplitViewColumns($state.columns)
                }
                .onChange(of: state.requestedPane) { _, target in
                    focusedPane = target
                }
                .onChange(of: focusedPane) { _, value in
                    onFocusChange(value)
                }
            }
        }

        let state = HarnessState()
        var observedFocus: LibraryPane?
        let host = NSHostingController(rootView: HarnessView(state: state) { observedFocus = $0 })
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

        // Move to .listAndReader first so the List pane is visible and measurable.
        state.setLayout(.listAndReader)
        pumpRunLoop(seconds: settleSeconds)
        let detailView = splitVC.splitViewItems[2].viewController.view
        let startDetailWidth = detailView.frame.width
        XCTAssertTrue(LibraryPaneLayout.listAndReader.isSelected(for: state.columns))
        XCTAssertFalse(LibraryPaneLayout.readerOnly.isSelected(for: state.columns))

        // Transition to .readerOnly and sample the detail pane width mid-animation.
        state.setLayout(.readerOnly)
        var sampledDetailWidths: [CGFloat] = []
        for _ in 0..<18 {
            pumpRunLoop(seconds: 0.015)
            sampledDetailWidths.append(detailView.frame.width)
        }
        pumpRunLoop(seconds: 0.2)
        let endDetailWidth = detailView.frame.width
        XCTAssertGreaterThan(endDetailWidth, startDetailWidth + 100, "Reader pane expands when list collapses")
        XCTAssertTrue(LibraryPaneLayout.readerOnly.isSelected(for: state.columns))

        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let hasIntermediateFrame = sampledDetailWidths.contains { width in
                width > startDetailWidth + 5 && width < endDetailWidth - 5
            }
            XCTAssertTrue(
                hasIntermediateFrame,
                "Expected animated intermediate widths between \(startDetailWidth) and \(endDetailWidth), got \(sampledDetailWidths)"
            )
        }

        // Verify focusing a hidden pane reveals columns and updates menu checkmark state.
        state.focus(.sidebar)
        pumpRunLoop(seconds: settleSeconds)
        XCTAssertTrue(LibraryPaneLayout.all.isSelected(for: state.columns))
        XCTAssertFalse(splitVC.splitViewItems[0].isCollapsed)
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed)
        XCTAssertEqual(state.requestedPane, .sidebar)

        state.setLayout(.readerOnly)
        pumpRunLoop(seconds: settleSeconds)
        state.focus(.list)
        pumpRunLoop(seconds: settleSeconds)
        XCTAssertTrue(LibraryPaneLayout.all.isSelected(for: state.columns))
        XCTAssertFalse(splitVC.splitViewItems[1].isCollapsed)
        XCTAssertEqual(state.requestedPane, .list)
        _ = observedFocus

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

    @MainActor
    private func findTableView(in root: NSView) -> NSTableView? {
        if let table = root as? NSTableView { return table }
        for subview in root.subviews {
            if let found = findTableView(in: subview) { return found }
        }
        return nil
    }
    #endif
}
