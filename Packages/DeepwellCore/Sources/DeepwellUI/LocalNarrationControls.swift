#if os(macOS)
import SwiftUI
import DeepwellNarration

/// Dedicated, always-active toolbar button (`Queue Audio`) for `ReaderView` and `BookReaderView`.
/// - Not in queue and no finished local audio: enqueues immediately.
/// - Already queued or active: ignores the click (no duplicate entry).
/// - Failed: retries directly, reusing cached annotations and completed chunks.
/// - Already has finished local audio: shows a confirmation alert with Regenerate Audio Only
///   and Re-annotate and Regenerate actions.
public struct QueueAudioToolbarButton: View {
    public let queue: LocalNarrationQueue
    public let folder: URL?
    public let subject: String
    public let disabled: Bool
    public let onEnqueue: () -> Void

    @State private var internalShowRegenerateAlert = false
    @State private var internalResetError: String?
    private let externalShowRegenerateAlert: Binding<Bool>?
    private let externalResetError: Binding<String?>?

    public init(
        queue: LocalNarrationQueue,
        folder: URL?,
        subject: String = "article",
        disabled: Bool = false,
        regenerateAlertPresented: Binding<Bool>? = nil,
        resetErrorMessage: Binding<String?>? = nil,
        onEnqueue: @escaping () -> Void
    ) {
        self.queue = queue
        self.folder = folder
        self.subject = subject
        self.disabled = disabled
        self.externalShowRegenerateAlert = regenerateAlertPresented
        self.externalResetError = resetErrorMessage
        self.onEnqueue = onEnqueue
    }

    private var showRegenerateAlertBinding: Binding<Bool> {
        externalShowRegenerateAlert ?? $internalShowRegenerateAlert
    }

    private var resetErrorBinding: Binding<String?> {
        externalResetError ?? $internalResetError
    }

    var queueItem: LocalNarrationQueueItem? {
        guard let folder else { return nil }
        return queue.item(forFolder: folder)
    }

    var hasFinishedLocalAudio: Bool {
        guard let folder else { return false }
        return NarrationSession.hasLocalNarration(in: folder)
    }

    var systemImage: String {
        hasFinishedLocalAudio ? "waveform.badge.checkmark" : "waveform.badge.plus"
    }

    var tapAction: QueueAudioTapAction {
        LocalNarrationQueue.queueAudioAction(
            forItem: queueItem,
            hasFinishedLocalAudio: hasFinishedLocalAudio
        )
    }

    func triggerTap() {
        guard !disabled else { return }
        switch tapAction {
        case .enqueue:
            onEnqueue()
        case .ignoreAlreadyActive:
            break
        case .retryFailed(let id):
            if queue.canRetry(id: id) {
                queue.retry(id: id)
            } else {
                if let folder { queue.clearTerminal(forFolder: folder) }
                onEnqueue()
            }
        case .confirmRegenerate:
            showRegenerateAlertBinding.wrappedValue = true
        }
    }

    func triggerRegenerateAudioOnly() {
        triggerRegenerate(clearAnnotations: false)
    }

    func triggerReannotateAndRegenerate() {
        triggerRegenerate(clearAnnotations: true)
    }

    private func triggerRegenerate(clearAnnotations: Bool) {
        if let folder {
            do {
                try queue.prepareRegenerate(forFolder: folder, clearAnnotations: clearAnnotations)
            } catch {
                resetErrorBinding.wrappedValue = error.localizedDescription
                return
            }
        }
        onEnqueue()
    }

    public var body: some View {
        Button {
            triggerTap()
        } label: {
            Label("Queue Audio", systemImage: systemImage)
        }
        .disabled(disabled)
        .help("Queue local Fish Audio narration for this \(subject)")
        .alert("Local audio already exists", isPresented: showRegenerateAlertBinding) {
            Button("Regenerate Audio Only") {
                triggerRegenerateAudioOnly()
            }
            Button("Re-annotate and Regenerate") {
                triggerReannotateAndRegenerate()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Choose whether to reuse saved annotations or re-annotate this \(subject) before synthesising local audio.")
        }
        .alert(
            "Could not reset local audio",
            isPresented: Binding(
                get: { resetErrorBinding.wrappedValue != nil },
                set: { if !$0 { resetErrorBinding.wrappedValue = nil } }
            )
        ) {
            Button("OK", role: .cancel) { resetErrorBinding.wrappedValue = nil }
        } message: {
            Text(resetErrorBinding.wrappedValue ?? "")
        }
    }
}

/// Mail-style activity card pinned to the bottom of the macOS sidebar, showing live queue progress
/// and opening `LocalNarrationQueuePopover` when clicked.
public struct LocalNarrationSidebarActivityCard: View {
    public let queue: LocalNarrationQueue
    @State private var internalShowPopover = false
    private let externalShowPopover: Binding<Bool>?

    public init(
        queue: LocalNarrationQueue,
        popoverPresented: Binding<Bool>? = nil
    ) {
        self.queue = queue
        self.externalShowPopover = popoverPresented
    }

    private var showPopoverBinding: Binding<Bool> {
        externalShowPopover ?? $internalShowPopover
    }

    var presentation: LocalNarrationActivityPresentation {
        queue.activityPresentation
    }

    public var body: some View {
        let state = presentation
        if state.isVisible {
            VStack(spacing: 0) {
                Divider()
                Button {
                    showPopoverBinding.wrappedValue.toggle()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            LocalNarrationStatusIcon(indicator: state.indicator)
                                .frame(width: 14, height: 14)
                            Text(state.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        Text(state.stageText)
                            .font(.caption2)
                            .foregroundStyle(state.isError ? AnyShapeStyle(Ayu.red) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                        if let progress = state.progress {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .controlSize(.small)
                        }
                        if let footer = state.footerText {
                            Text(footer)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: showPopoverBinding, arrowEdge: .trailing) {
                    LocalNarrationQueuePopover(queue: queue)
                        .ayuTheme()
                }
            }
            .background(Ayu.panel)
        }
    }
}

/// Shared status icon rendered by the sidebar activity card, status bar, and rows in `LocalNarrationQueuePopover`.
struct LocalNarrationStatusIcon: View {
    let indicator: LocalNarrationJobState.StatusIndicator
    var useSpinnerForQueued: Bool = false

    var body: some View {
        switch indicator {
        case .queued:
            if useSpinnerForQueued {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
            }
        case .active:
            ProgressView().controlSize(.mini)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Ayu.red)
        }
    }
}

/// Popover listing queued, active, completed, and failed local Fish Audio jobs on Mac.
public struct LocalNarrationQueuePopover: View {
    public let queue: LocalNarrationQueue

    public init(queue: LocalNarrationQueue) {
        self.queue = queue
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Local Audio Queue")
                    .font(.headline)
                Spacer()
                if queue.pendingCount > 0 {
                    Text("\(queue.pendingCount) queued")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if queue.items.isEmpty {
                Text("No local audio jobs.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(20)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(queue.items) { item in
                            LocalNarrationQueueRow(
                                item: item,
                                canRetry: queue.canRetry(id: item.id),
                                onRetry: { queue.retry(id: item.id) },
                                onCancel: { queue.cancel(id: item.id) }
                            )
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 280)
            }

            if queue.failedCount > 0 || queue.doneCount > 0 {
                Divider()
                HStack {
                    if queue.failedCount > 0 {
                        Button("Clear Failed") { queue.clearFailed() }
                            .buttonStyle(.borderless)
                    }
                    Spacer()
                    if queue.doneCount > 0 {
                        Button("Clear Done") { queue.clearCompleted() }
                            .buttonStyle(.borderless)
                    }
                }
                .font(.caption)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .frame(width: 340)
    }
}

private struct LocalNarrationQueueRow: View {
    let item: LocalNarrationQueueItem
    let canRetry: Bool
    let onRetry: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            LocalNarrationStatusIcon(indicator: item.state.statusIndicator)
                .frame(width: 16, height: 16)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.callout)
                    .lineLimit(2)
                Text(item.state.statusText)
                    .font(.caption)
                    .foregroundStyle(isFailed ? AnyShapeStyle(Ayu.red) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                if let speakers = item.speakerSummary {
                    Text(speakers).font(.caption).textSelection(.enabled)
                }
                if let problem = item.imageProblem {
                    DisclosureGroup(problem.summary) {
                        Text(problem.detail)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if item.state.isActive, let progress = item.state.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                }
            }
            Spacer(minLength: 4)
            if !item.state.isTerminal {
                Button(action: onCancel) {
                    Image(systemName: "xmark.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(item.state == .queued ? "Remove from queue" : "Cancel job")
            } else if isFailed, canRetry {
                Button("Retry", action: onRetry)
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Retry failed job from the first missing chunk")
            }
        }
    }

    private var isFailed: Bool {
        item.state.statusIndicator == .failed
    }
}
#endif
