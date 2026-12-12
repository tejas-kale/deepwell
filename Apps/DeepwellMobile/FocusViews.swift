import SwiftUI
import DeepwellUI
import DeepwellModel
import DeepwellIndex
import DeepwellMenu
import DeepwellNarration

/// What the iPad sidebar (and the iPhone tab bar) offers. Library (browse, filter, search, tags) is ticket 19.
enum MobileSection: String, Hashable, CaseIterable, Identifiable {
    case focus, library, annotations, settings
    static let padSections: [MobileSection] = [.focus, .library, .annotations]
    var id: Self { self }
    var title: String {
        switch self {
        case .focus: "Current Focus"; case .library: "Library"; case .annotations: "Annotations"; case .settings: "Settings"
        }
    }
    var symbol: String {
        switch self {
        case .focus: "scope"; case .library: "books.vertical"; case .annotations: "highlighter"; case .settings: "gearshape"
        }
    }
}

/// This week's picked bundle, in pick order, with each item's length and reason and the time-weighted progress.
/// Rows carry their item id as the list's selection/navigation value.
struct FocusQueueList: View {
    let library: FocusLibrary
    /// iPad: the selected row drives the reader column. iPhone: nil, rows push with NavigationLink.
    var selection: Binding<String?>?
    @State private var sizing = FocusSizing(store: NSUbiquitousKeyValueStore.default)
    @State private var draft: ManualFocusDraft?
    @State private var reviewing = false

    var body: some View {
        Group {
            if let focus = library.focus {
                if let queue = focus.queue, let progress = focus.progress {
                    list(queue: queue, progress: progress)
                } else if library.focusSession?.snapshot?.isSyncingFocus == true {
                    ProgressView("Syncing Current Focus from iCloud…")
                } else {
                    VStack(spacing: 12) {
                        if showsFocusStatus { focusBanner }
                        ContentUnavailableView {
                            Label("No Current Focus", systemImage: "scope")
                        } description: {
                            Text("Create a manual focus here or pick a bundle from the Weekly Menu on your Mac.")
                        }
                    }
                }
            } else {
                VStack(spacing: 12) {
                    if showsFocusStatus { focusBanner }
                    ProgressView("Loading Current Focus…")
                }
            }
        }
        .navigationTitle("Current Focus")
        .toolbar {
            if library.focusSession?.snapshot?.offersNewFocus == true {
                ToolbarItem(placement: .primaryAction) {
                    NewFocusButton(enabled: library.focusSession?.isSaving != true, action: beginNewFocus)
                }
            }
        }
        .modifier(FocusSheets(library: library, sizing: sizing, draft: $draft, reviewing: $reviewing))
        .task {
            NSUbiquitousKeyValueStore.default.synchronize()
            sizing = FocusSizing(store: NSUbiquitousKeyValueStore.default)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSUbiquitousKeyValueStore.didChangeExternallyNotification)) { _ in
            sizing = FocusSizing(store: NSUbiquitousKeyValueStore.default)
        }
        .refreshable { library.refresh() }
    }

    @ViewBuilder private func list(queue: WeekQueue, progress: QueueProgress) -> some View {
        let rows = Array(progress.rows.enumerated())
        if let selection {
            List(selection: selection) {
                header(queue: queue, progress: progress)
                Section { ForEach(rows, id: \.offset) { n, row in rowView(n, row).tag(row.entry.itemID) } }
            }
            .ayuSurface(Ayu.panel)
        } else {
            List {
                header(queue: queue, progress: progress)
                Section {
                    ForEach(rows, id: \.offset) { n, row in
                        if library.entry(id: row.entry.itemID) != nil {
                            NavigationLink(value: row.entry.itemID) { rowView(n, row) }
                        } else {
                            rowView(n, row)
                        }
                    }
                }
            }
            .ayuSurface(Ayu.panel)
        }
    }

    private func header(queue: WeekQueue, progress: QueueProgress) -> some View {
        let total = progress.rows.reduce(0) { $0 + $1.entry.minutes }
        let left = progress.rows.reduce(0.0) { $0 + Double($1.entry.minutes) * (1 - $1.progress) }
        return Section {
            VStack(alignment: .leading, spacing: 8) {
                if showsFocusStatus { focusBanner }
                HStack {
                    Text(queue.topic).font(.title3.weight(.semibold))
                    Spacer()
                    if library.focusSession?.snapshot?.offersEditFocus == true {
                        Button(ManualFocusSheetActions.editFocusTitle, action: beginEdit)
                            .buttonStyle(.borderless)
                    }
                }
                ProgressView(value: progress.fraction).tint(Ayu.accent)
                Text("\(progress.doneCount) of \(progress.rows.count) done · \(Int(progress.fraction * 100))% · \(Self.minutes(Int(left.rounded()))) left of \(Self.minutes(total))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private func rowView(_ n: Int, _ row: QueueProgress.Row) -> some View {
        let entry = library.entry(id: row.entry.itemID)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: row.status?.symbol ?? "questionmark.circle")
                .foregroundStyle(row.status == .done ? Ayu.green : Ayu.accent)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.entry.title).font(.body.weight(.medium))
                    .strikethrough(row.status == .done, color: .secondary)
                HStack(spacing: 6) {
                    if let type = entry?.item.type { Image(systemName: type.symbol) }
                    Text(Self.minutes(row.entry.minutes))
                    if row.status == .reading { Text("· \(Int(row.progress * 100))%") }
                    if let pin = library.pinStates[row.entry.itemID] { PinBadge(state: pin) }
                }
                .font(.caption).foregroundStyle(.secondary)
                if entry?.item.needsTranscript == true { TranscriptPendingLabel() }
                if !row.entry.reason.isEmpty {
                    Text(row.entry.reason).font(.callout).foregroundStyle(.secondary)
                }
                if row.status == nil {
                    Text(library.isIndexing || library.pendingDownloads > 0 ? "Loading from iCloud…" : "No longer in the library")
                        .font(.caption).foregroundStyle(Ayu.red)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(n + 1). \(row.entry.title)")
    }

    private var showsFocusStatus: Bool {
        library.focusSession?.snapshot?.needsFocusAttention == true
    }

    @ViewBuilder private var focusBanner: some View {
        if let session = library.focusSession {
            ManualFocusBanner(session: session, reviewing: $reviewing)
        }
    }

    private func beginNewFocus() {
        draft = library.focusSession?.snapshot?.newFocusDraft()
    }

    private func beginEdit() {
        draft = library.focusSession?.snapshot?.editFocusDraft()
    }

    static func minutes(_ m: Int) -> String {
        m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min")
    }
}

private struct FocusSheets: ViewModifier {
    let library: FocusLibrary
    let sizing: FocusSizing
    @Binding var draft: ManualFocusDraft?
    @Binding var reviewing: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if let session = library.focusSession {
            content.manualFocusSheets(draft: $draft, reviewing: $reviewing, session: session,
                                      items: { library.allItems }, sizing: { sizing })
        } else {
            content
        }
    }
}

/// Ticket 20: magazine issues shared from this device (or another) that the Mac hasn't split yet. Shown at the top of
/// the Library (the Reading tab that used to hold it was removed).
struct PendingIssuesSection: View {
    let library: FocusLibrary

    var body: some View {
        if !library.pendingIssues.isEmpty {
            Section("Magazine issues") {
                ForEach(library.pendingIssues, id: \.issueID) { issue in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(issue.title).font(.body.weight(.medium))
                        Label("Splitting on Mac", systemImage: "books.vertical")
                            .font(.caption).foregroundStyle(Ayu.accent)
                    }
                }
            }
        }
    }
}

/// Ticket 18: a video or podcast saved without a published transcript; the Mac transcribes it.
struct TranscriptPendingLabel: View {
    var body: some View {
        Label(TranscriptPending.title, systemImage: "waveform.badge.ellipsis")
            .font(.caption).foregroundStyle(Ayu.accent)
    }
}

/// Ticket 17: whether a Current Focus item is downloaded for offline reading and listening.
struct PinBadge: View {
    let state: OfflinePins.State

    var body: some View {
        switch state {
        case .downloaded:
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Ayu.green)
                .accessibilityLabel("Downloaded")
        case .downloading:
            Image(systemName: "arrow.down.circle.dotted").foregroundStyle(Ayu.accent)
                // ui-smells: allow pulse — indicates an active iCloud download
                .symbolEffect(.pulse)
                .accessibilityLabel("Downloading")
        case .notDownloaded:
            Image(systemName: "icloud").foregroundStyle(.secondary)
                .accessibilityLabel("Not downloaded yet")
        }
    }
}
