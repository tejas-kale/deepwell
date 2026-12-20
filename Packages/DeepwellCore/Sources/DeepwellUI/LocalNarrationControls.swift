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

    @State private var showPopover = false

    public init(
        queue: LocalNarrationQueue,
        folder: URL?,
        subject: String = "article",
        disabled: Bool = false,
        onGenerate: @escaping () -> Void
    ) {
        self.queue = queue
        self.folder = folder
        self.subject = subject
        self.disabled = disabled
        self.onGenerate = onGenerate
    }

    private var queueItem: LocalNarrationQueueItem? {
        guard let folder else { return nil }
        return queue.item(forFolder: folder)
    }

    private var presentation: LocalNarrationToolbarPresentation {
        LocalNarrationToolbarPresentation(item: queueItem, subject: subject)
    }

    public var body: some View {
        let state = presentation
        Button {
            switch state.action {
            case .generate:
                onGenerate()
            case .openPopover:
                showPopover.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                if state.showsProgress {
                    ProgressView()
                        .controlSize(.mini)
                } else if let symbol = state.systemImage {
                    Image(systemName: symbol)
                        .foregroundStyle(iconColor(for: state))
                }
                Text(state.label)
                    .foregroundStyle(state.isError ? AnyShapeStyle(Ayu.red) : AnyShapeStyle(.primary))
                    .lineLimit(1)
            }
        }
        .disabled(state.action == .generate && disabled)
        .help(state.helpText)
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            LocalNarrationQueuePopover(queue: queue)
                .ayuTheme()
        }
    }

    private func iconColor(for state: LocalNarrationToolbarPresentation) -> AnyShapeStyle {
        if state.isError { return AnyShapeStyle(Ayu.red) }
        if state.isDone { return AnyShapeStyle(Color.green) }
        return AnyShapeStyle(.primary)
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
            statusIcon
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
        if case .failed = item.state { return true }
        return false
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch item.state {
        case .queued:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .annotating, .rendering, .encoding:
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
#endif
