#if os(macOS)
import SwiftUI
import DeepwellNarration

/// Toolbar button for `ReaderView` and `BookReaderView` that triggers local Fish Audio generation
/// and immediately transitions to live progress (spinner + compact stage, completion, or error).
/// Clicking while a job is queued, active, completed, or failed opens `LocalNarrationQueuePopover`.
public struct LocalNarrationToolbarButton: View {
    public let queue: LocalNarrationQueue
    public let folder: URL?
    public let subject: String
    public let disabled: Bool
    public let onGenerate: () -> Void

    @State private var internalShowPopover = false
    private let externalShowPopover: Binding<Bool>?

    public init(
        queue: LocalNarrationQueue,
        folder: URL?,
        subject: String = "article",
        disabled: Bool = false,
        popoverPresented: Binding<Bool>? = nil,
        onGenerate: @escaping () -> Void
    ) {
        self.queue = queue
        self.folder = folder
        self.subject = subject
        self.disabled = disabled
        self.externalShowPopover = popoverPresented
        self.onGenerate = onGenerate
    }

    private var showPopoverBinding: Binding<Bool> {
        externalShowPopover ?? $internalShowPopover
    }

    var queueItem: LocalNarrationQueueItem? {
        guard let folder else { return nil }
        return queue.item(forFolder: folder)
    }

    var presentation: LocalNarrationToolbarPresentation {
        LocalNarrationToolbarPresentation(item: queueItem, subject: subject)
    }

    func triggerTap() {
        let state = presentation
        switch state.action {
        case .generate:
            guard !disabled else { return }
            onGenerate()
        case .openPopover:
            showPopoverBinding.wrappedValue.toggle()
        }
    }

    public var body: some View {
        let state = presentation
        Button {
            triggerTap()
        } label: {
            HStack(spacing: 6) {
                if let indicator = state.indicator {
                    LocalNarrationStatusIcon(indicator: indicator, useSpinnerForQueued: true)
                } else if let symbol = state.systemImage {
                    Image(systemName: symbol)
                }
                Text(state.label)
                    .foregroundStyle(state.isError ? AnyShapeStyle(Ayu.red) : AnyShapeStyle(.primary))
                    .lineLimit(1)
            }
        }
        .disabled(state.action == .generate && disabled)
        .help(state.helpText)
        .popover(isPresented: showPopoverBinding, arrowEdge: .bottom) {
            LocalNarrationQueuePopover(queue: queue)
                .ayuTheme()
        }
    }
}

/// Shared status icon rendered by both the reader toolbar button and rows in `LocalNarrationQueuePopover`.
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
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(queue.items) { item in
                            LocalNarrationQueueRow(item: item) {
                                queue.cancel(id: item.id)
                            }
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
    let onCancel: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            LocalNarrationStatusIcon(indicator: item.state.statusIndicator)
                .frame(width: 16, height: 16)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.callout)
                    .lineLimit(2)
                Text(item.state.statusText)
                    .font(.caption)
                    .foregroundStyle(isFailed ? AnyShapeStyle(Ayu.red) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if !item.state.isTerminal {
                Button(action: onCancel) {
                    Image(systemName: "xmark.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(item.state == .queued ? "Remove from queue" : "Cancel job")
            }
        }
    }

    private var isFailed: Bool {
        item.state.statusIndicator == .failed
    }
}
#endif
