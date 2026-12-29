import SwiftUI
import DeepwellUI
import DeepwellModel
import DeepwellIndex
import DeepwellLibrary
import DeepwellMenu
import DeepwellNarration

extension Notification.Name {
    /// Library > Weekly Menu: show the menu in the Current Focus column.
    static let deepwellOpenMenu = Notification.Name("deepwell.openMenu")
    /// Library > Build New Focus > Automatic: rebuild the menu and show it, ready to pick the new focus.
    static let deepwellBuildFocus = Notification.Name("deepwell.buildFocus")
    /// Library > Build New Focus > Manual: open the New Focus sheet.
    static let deepwellNewManualFocus = Notification.Name("deepwell.newManualFocus")
    static let deepwellManageTags = Notification.Name("deepwell.manageTags")
    static let deepwellRebuildIndex = Notification.Name("deepwell.rebuildIndex")
    /// Library > Send Focus to Kindle.
    static let deepwellSendToKindle = Notification.Name("deepwell.sendToKindle")
}

/// Three columns: sidebar (Current Focus, All Captures, filters) | list | reader.
struct LibraryView: View {
    @State private var model: LibraryModel
    @State private var selection: String?
    @State private var menu: MenuController?
    @State private var nudge: NudgeController?
    @State private var focusFlow = MacBuildFocusState()
    @State private var reviewingFocus = false
    @State private var showTags = false
    @Binding var columns: NavigationSplitViewVisibility
    @FocusState private var pane: Pane?
    @State private var scroller = ReaderScroller()
    @State private var pendingAnnotationTarget: AnnotationScrollTarget?
    /// Set when the focus was already sent once: asks before sending again.
    @State private var resendDate: Date?

    let tagging: TaggingController
    let kindle: KindleController
    let localNarration: LocalNarrationQueue
    let onGenerateLocalAudio: ([IndexedItem]) -> Void
    let onGenerateLocalAudioForItem: (Item, String, URL) -> Void
    let onGenerateLocalAudioForChapter: (String, String, String, String, URL) -> Void
    let onClearNarration: ([IndexedItem]) -> Void

    /// The model is made by `AppModel`, never here: this `init` runs on every redraw of `RootView`.
    init(
        model: LibraryModel,
        tagging: TaggingController,
        kindle: KindleController,
        localNarration: LocalNarrationQueue,
        onGenerateLocalAudio: @escaping ([IndexedItem]) -> Void,
        onGenerateLocalAudioForItem: @escaping (Item, String, URL) -> Void,
        onGenerateLocalAudioForChapter: @escaping (String, String, String, String, URL) -> Void,
        onClearNarration: @escaping ([IndexedItem]) -> Void,
        columns: Binding<NavigationSplitViewVisibility>
    ) {
        _model = State(initialValue: model)
        self.tagging = tagging
        self.kindle = kindle
        self.localNarration = localNarration
        self.onGenerateLocalAudio = onGenerateLocalAudio
        self.onGenerateLocalAudioForItem = onGenerateLocalAudioForItem
        self.onGenerateLocalAudioForChapter = onGenerateLocalAudioForChapter
        self.onClearNarration = onClearNarration
        _columns = columns
    }

    /// Searching from Current Focus searches all captures.
    private var showsFocus: Bool { model.section == .focus && model.searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        commandBoundSplitView
            .ayuTheme()
            .task(id: model.index != nil) {
                if menu == nil, let i = model.index { menu = MenuController(index: i, location: model.location) }
                if focusFlow.flushPendingAutomatic(isReady: menu != nil) {
                    openMenu()
                    menu?.rebuild()
                }
                if focusFlow.flushPendingManual(snapshot: menu?.focusSession.snapshot, isSaving: menu?.focusSession.isSaving ?? false) {
                    showCurrentFocus(browsingMenu: false)
                }
                if let id = UserNotificationNudgeScheduler.pendingItemID { openNudgeItem(id) }
            }
            .onChange(of: menu?.focusSession.snapshot != nil) { _, ready in
                guard ready else { return }
                if focusFlow.flushPendingManual(snapshot: menu?.focusSession.snapshot, isSaving: menu?.focusSession.isSaving ?? false) {
                    showCurrentFocus(browsingMenu: false)
                }
            }
            .task(id: menu?.state.queue != nil) {
                // Wait for the first queue so the launch nudge can evaluate its actual pace.
                if nudge == nil, let menu, menu.state.queue != nil {
                    nudge = NudgeController { await menu.focusForNudge() }
                }
            }
            .onChange(of: model.bookSelection, initial: true) { _, book in
                guard let book else { return }
                pendingAnnotationTarget = nil
                selection = book.path
            }
            .onChange(of: model.revision) { menu?.refreshItems() }
            .onChange(of: model.focusRevision) { menu?.focusSession.refresh() }
            .alert("Send this focus to Kindle again?", isPresented: Binding(get: { resendDate != nil }, set: { if !$0 { resendDate = nil } })) {
                Button("Send Again") { resendDate = nil; sendToKindle(force: true) }
                Button("Cancel", role: .cancel) { resendDate = nil }
            } message: {
                Text("It was already sent on \(resendDate?.formatted(date: .abbreviated, time: .shortened) ?? "").")
            }
            .sheet(isPresented: $showTags) { TagsView(model: model).ayuTheme() }
            .modifier(MacFocusSheets(menu: menu, draft: $focusFlow.manualDraft, reviewing: $reviewingFocus) {
                focusFlow.didSaveFocus()
                showCurrentFocus(browsingMenu: false)
            })
            .safeAreaInset(edge: .bottom) { statusBar }
    }

    private var commandBoundSplitView: some View {
        splitView
            .onReceive(NotificationCenter.default.publisher(for: .deepwellOpenNudgeItem)) { n in
                if let id = n.object as? String { openNudgeItem(id) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .deepwellOpenMenu)) { _ in openMenu() }
            .onReceive(NotificationCenter.default.publisher(for: .deepwellBuildFocus)) { _ in
                openMenu()
                if focusFlow.triggerAutomatic(isReady: menu != nil) {
                    menu?.rebuild()   // no-op while a build is already running
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .deepwellNewManualFocus)) { _ in
                openManualFocus()
            }
            .onReceive(NotificationCenter.default.publisher(for: .deepwellManageTags)) { _ in showTags = true }
            .onReceive(NotificationCenter.default.publisher(for: .deepwellRebuildIndex)) { _ in model.rebuildIndex() }
            .onReceive(NotificationCenter.default.publisher(for: .deepwellFocusPane)) { n in
                guard let p = (n.object as? String).flatMap(Pane.init(rawValue:)) else { return }
                setColumns(LibrarySplitVisibility.afterFocusPane(p, current: columns))
                pane = p
            }
            .onReceive(NotificationCenter.default.publisher(for: .deepwellSendToKindle)) { _ in sendToKindle() }
    }

    private var splitView: some View {
        MacLibrarySplitView(columns: $columns) {
            SidebarView(model: model,
                        focusRemaining: menu?.progress.map { p in p.rows.filter { $0.status != nil && $0.status != .done }.count } ?? 0,
                        localNarration: localNarration,
                        manageTags: { showTags = true }, pane: $pane)
        } content: {
            Group {
                if model.section == .annotations, let annotationsModel = model.annotationsModel {
                    LibraryAnnotationsView(model: annotationsModel) { hit in
                        if let anchor = hit.annotation.anchor {
                            pendingAnnotationTarget = AnnotationScrollTarget(blockIndex: anchor.blockIndex,
                                                                             annotationID: hit.annotation.id,
                                                                             chapter: anchor.chapter)
                        } else {
                            pendingAnnotationTarget = nil
                        }
                        selection = hit.itemPath
                    }
                    .focused($pane, equals: .list)
                    .ayuSurface(Ayu.panel)
                } else if showsFocus, let menu {
                    CurrentFocusView(controller: menu, library: model, selection: $selection,
                                     browsingMenu: $focusFlow.browsingMenu, draft: $focusFlow.manualDraft,
                                     reviewing: $reviewingFocus, onGenerateLocalAudio: onGenerateLocalAudio, pane: $pane)
                        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search all captures")
                } else {
                    ItemList(model: model, selection: $selection, localNarration: localNarration,
                             onGenerateLocalAudio: onGenerateLocalAudio,
                             onClearNarration: onClearNarration, pane: $pane)
                        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search all captures")
                }
            }
        } detail: {
            Group {
                if let path = selection, let entry = model.entry(path: path) {
                    ReaderView(
                        entry: entry,
                        url: model.fileURL(for: entry),
                        libraryFolder: model.folder,
                        index: model.index,
                        initialAnnotationTarget: pendingAnnotationTarget,
                        annotationsRevision: model.annotationsRevision,
                        localNarration: localNarration,
                        onGenerateLocalAudio: { item, body, url in
                            onGenerateLocalAudioForItem(item, body, url)
                        },
                        onGenerateLocalAudioForChapter: { chapterTitle, displayTitle, body, folder in
                            onGenerateLocalAudioForChapter("\(entry.item.id):\(folder.lastPathComponent)", chapterTitle, displayTitle, body, folder)
                        }
                    ) { model.scheduleSync() }
                        .id(entry.relativePath + (model.importVersions[entry.item.id]?.uuidString ?? ""))
                } else {
                    Text("Select an item").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Ayu.background)
            .background(ReaderScrollProbe(scroller: scroller))
            .focusable()
            .focusEffectDisabled()
            .focused($pane, equals: .reader)
            .readerScrollKeys(scroller)
        }
    }

    @ViewBuilder private var statusBar: some View {
        let codexNotice = MacCodex.status.notice
        let hasStandardStatus = model.errorMessage != nil || kindle.status != nil || tagging.lastStatus != nil || codexNotice != nil
        let showCollapsedQueueStatus = localNarration.hasVisibleActivity && !LibrarySplitVisibility.isSidebarVisible(columns)
        if hasStandardStatus || showCollapsedQueueStatus {
            HStack(spacing: 12) {
                if let msg = model.errorMessage {
                    Text(msg).font(.caption).foregroundStyle(Ayu.red)
                } else if let s = kindle.status {
                    HStack(spacing: 6) {
                        if kindle.isSending { ProgressView().controlSize(.mini) }
                        Text(s).font(.caption).foregroundStyle(kindle.statusIsError ? AnyShapeStyle(Ayu.red) : AnyShapeStyle(.secondary))
                    }
                } else if let s = codexNotice {
                    // A weekly menu or magazine pass that used an API key instead of Codex.
                    Text(s).font(.caption).foregroundStyle(.secondary)
                        .onTapGesture { MacCodex.status.notice = nil }
                        .task(id: s) {
                            try? await Task.sleep(nanoseconds: 60_000_000_000)
                            if MacCodex.status.notice == s { MacCodex.status.notice = nil }
                        }
                } else if let s = tagging.lastStatus {
                    Text(s).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if showCollapsedQueueStatus {
                    LocalNarrationStatusButton(queue: localNarration)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
    }

    private func sendToKindle(force: Bool = false) {
        guard let q = menu?.state.queue else {
            kindle.notify("Choose a Current Focus first.")
            return
        }
        if !force, let sent = kindle.lastSent(q) { resendDate = sent; return }
        kindle.send(q, library: model)
    }

    private func setColumns(_ target: NavigationSplitViewVisibility) {
        guard columns != target else { return }
        withAnimation(LibrarySplitVisibility.transitionAnimation) {
            columns = target
        }
    }

    /// A clicked reading nudge: the item in the reader at full width, or Current Focus alone if the item is not
    /// (yet) on this Mac or is already done.
    private func openNudgeItem(_ id: String) {
        UserNotificationNudgeScheduler.pendingItemID = nil
        prepareCurrentFocus(browsingMenu: false)
        if let entry = model.entry(id: id), entry.item.status != .done {
            selection = entry.relativePath
            setColumns(LibrarySplitVisibility.afterOpenNudge(hasReadableItem: true))
            pane = .reader
        } else {
            selection = nil
            setColumns(LibrarySplitVisibility.afterOpenNudge(hasReadableItem: false))
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openMenu() { showCurrentFocus(browsingMenu: true) }

    private func openManualFocus() {
        let shouldRevealConflict = focusFlow.triggerManual(
            snapshot: menu?.focusSession.snapshot,
            isSaving: menu?.focusSession.isSaving ?? false
        )
        menu?.refresh()
        if shouldRevealConflict {
            showCurrentFocus(browsingMenu: false)
        }
    }

    private func prepareCurrentFocus(browsingMenu: Bool) {
        menu?.refresh()
        model.searchText = ""
        model.section = .focus
        focusFlow.browsingMenu = browsingMenu
    }

    /// The Current Focus column, freshly refreshed and out of any search; `browsingMenu` shows the menu in it.
    private func showCurrentFocus(browsingMenu: Bool) {
        prepareCurrentFocus(browsingMenu: browsingMenu)
        setColumns(LibrarySplitVisibility.afterRevealList(current: columns))
    }
}

private struct MacFocusSheets: ViewModifier {
    let menu: MenuController?
    @Binding var draft: ManualFocusDraft?
    @Binding var reviewing: Bool
    let onSaved: () -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if let menu {
            content.manualFocusSheets(draft: $draft, reviewing: $reviewing, session: menu.focusSession,
                                      items: { menu.items }, sizing: { FocusSizing(Preferences.shared.menu) },
                                      onSaved: onSaved)
        } else {
            content
        }
    }
}

// MARK: - Sidebar

private struct SidebarView: View {
    let model: LibraryModel
    let focusRemaining: Int
    let localNarration: LocalNarrationQueue
    let manageTags: () -> Void
    var pane: FocusState<Pane?>.Binding
    /// Folded until you open it; then it stays the way you left it.
    @AppStorage("sidebar.tagsExpanded") private var tagsExpanded = false
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        List(selection: Binding(get: { model.section }, set: { if let s = $0 { model.section = s } })) {
            Section {
                Label("Current Focus", systemImage: "scope")
                    .badge(focusRemaining)
                    .tag(LibrarySection.focus)
                Label("All Captures", systemImage: "tray.full")
                    .badge(model.allItems.count)
                    .tag(LibrarySection.all)
                Label("Annotations", systemImage: "highlighter")
                    .badge(model.annotationCount)
                    .tag(LibrarySection.annotations)
            }
            Section("Type") {
                ForEach(ItemType.allCases, id: \.self) { t in
                    Label(t.displayName, systemImage: t.symbol).badge(model.count(t)).tag(LibrarySection.type(t))
                }
            }
            Section("Status") {
                ForEach(ItemStatus.allCases, id: \.self) { s in
                    Label(s.rawValue.capitalized, systemImage: s.symbol).badge(model.count(s)).tag(LibrarySection.status(s))
                }
            }
            Section(isExpanded: $tagsExpanded) {
                ForEach(model.tagSummaries, id: \.name) { t in
                    Label(t.name, systemImage: t.newCount > 0 ? "tag.fill" : "tag")
                        .badge(t.itemCount)
                        .tag(LibrarySection.tag(t.name))
                        .contextMenu { Button("Manage Tags…", action: manageTags) }
                }
            } header: {
                HStack {
                    Text("Tags")
                    Spacer()
                    Button(action: manageTags) { Image(systemName: "slider.horizontal.3") }
                        .buttonStyle(.borderless).help("Manage Tags")
                }
            }
        }
        .listStyle(.sidebar)
        .focused(pane, equals: .sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                LocalNarrationSidebarActivityCard(queue: localNarration)
                CodexBridgeSidebarCard(status: MacCodex.status) { openSettings() }
            }
        }
        .ayuSurface(Ayu.panel)
        .onChange(of: model.section) { if case .tag = model.section { tagsExpanded = true } }
    }
}

extension ItemType {
    var displayName: String {
        switch self {
        case .article: "Articles"
        case .youtube: "Videos"
        case .podcast: "Podcasts"
        case .magazineArticle: "Magazines"
        case .book: "Books"
        }
    }

    var symbol: String {
        switch self {
        case .article: "doc.text"
        case .youtube: "play.rectangle"
        case .podcast: "waveform"
        case .magazineArticle: "newspaper"
        case .book: "book.closed"
        }
    }
}

extension ItemStatus {
    var symbol: String {
        switch self {
        case .unread: "circle"
        case .reading: "circle.lefthalf.filled"
        case .done: "checkmark.circle"
        }
    }
}

// MARK: - Item list

private struct ItemList: View {
    let model: LibraryModel
    @Binding var selection: String?
    let localNarration: LocalNarrationQueue
    let onGenerateLocalAudio: ([IndexedItem]) -> Void
    let onClearNarration: ([IndexedItem]) -> Void
    var pane: FocusState<Pane?>.Binding

    @State private var selectedPaths: Set<String> = []
    /// The item a Delete was asked for (right click, or the Delete key on the selected row), until confirmed.
    @State private var reimporting: IndexedItem?
    @State private var deleting: IndexedItem?

    private var searching: Bool { !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    private func narratableEntries(for paths: Set<String>) -> [IndexedItem] {
        // Preserve list order so multi-select queues items in the order shown in the list.
        model.items.filter { entry in
            paths.contains(entry.relativePath) && LocalFishNarration.isNarratable(entry.item.type)
        }
    }

    var body: some View {
        List(model.items, id: \.relativePath, selection: $selectedPaths) { entry in
            let coverURL = entry.coverFileName.flatMap {
                BookFiles.coverURL(forItemAt: model.fileURL(for: entry), coverName: $0)
            }
            ItemRow(entry: entry, typeSymbol: entry.item.type.symbol, coverURL: coverURL)
                .tag(entry.relativePath)
        }
        .contextMenu(forSelectionType: String.self) { paths in
            let narratable = narratableEntries(for: paths)
            if !narratable.isEmpty {
                Button(narratable.count > 1 ? "Generate Local Audio (\(narratable.count) items)" : "Generate Local Audio") {
                    onGenerateLocalAudio(narratable)
                }
                Button(narratable.count > 1 ? "Clear Narration (\(narratable.count) items)" : "Clear Narration") {
                    onClearNarration(narratable)
                }
                Divider()
            }
            if paths.count == 1, let only = paths.first, let entry = model.entry(path: only) {
                if entry.item.type == .article || entry.item.type == .magazineArticle {
                    Button("Re-import…") { reimporting = entry }
                        .disabled(model.importing.contains(entry.item.id))
                }
                Button(role: .destructive) { deleting = entry } label: {
                    Label("Trash…", systemImage: "trash")
                }
            }
        }
        .onChange(of: selectedPaths) { _, newValue in
            if newValue.count == 1 {
                selection = newValue.first
            } else if newValue.isEmpty {
                selection = nil
            } else if let current = selection, !newValue.contains(current) {
                selection = newValue.first
            }
        }
        .onChange(of: selection, initial: true) { _, newValue in
            guard selectedPaths.count <= 1 else { return }
            let target: Set<String> = newValue.map { [$0] } ?? []
            if selectedPaths != target { selectedPaths = target }
        }
        .onDeleteCommand { deleting = selection.flatMap { model.entry(path: $0) } }
        .confirmationDialog("Re-import \"\(reimporting?.item.title ?? "")\"?",
                            isPresented: Binding(get: { reimporting != nil }, set: { if !$0 { reimporting = nil } }),
                            presenting: reimporting) { entry in
            Button("Re-import") { model.reimportArticle(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text(entry.item.type == .magazineArticle
                 ? "Replace the saved text with the selected chapter from the original issue?"
                 : "Replace the saved text with the current article from its website?")
        }
        .confirmationDialog("Trash \"\(deleting?.item.title ?? "")\"?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { entry in
            Button("Trash", role: .destructive) {
                let folders = LocalNarrationQueue.narrationFolders(for: [entry], libraryFolder: model.folder)
                localNarration.cancel(folders: folders)
                if selection == entry.relativePath { selection = nil }
                selectedPaths.remove(entry.relativePath)
                model.delete(entry)
            }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text(entry.item.type == .magazineArticle
                 ? "It moves to the Trash and leaves the library on all your devices. Deleting an issue's last article also removes the issue's original file."
                 : "It moves to the Trash and leaves the library on all your devices.")
        }
        .focused(pane, equals: .list)
        .ayuSurface(Ayu.panel)
        .overlay {
            if model.items.isEmpty {
                ContentUnavailableView(searching ? "No matches" : "No items yet",
                                       systemImage: searching ? "magnifyingglass" : "tray",
                                       description: Text(searching ? "" : "Press the Deepwell button in Safari to save a page."))
            }
        }
    }
}
