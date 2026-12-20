import SwiftUI
import DeepwellUI
import DeepwellNarration

/// Compact status button in the Mac status bar showing live local Fish Audio queue progress,
/// opening a popover with per-item progress, cancellation, and cleanup controls.
struct LocalNarrationStatusButton: View {
    let queue: LocalNarrationQueue
    @State private var showPopover = false

    private var summary: String {
        if let active = queue.activeItem {
            let remaining = queue.pendingCount
            let suffix = remaining > 0 ? " (\(remaining) queued)" : ""
            return "Local Audio: \(active.state.statusText)\(suffix)"
        }
        if queue.pendingCount > 0 {
            return "Local Audio: \(queue.pendingCount) queued"
        }
        if queue.failedCount > 0 {
            return "Local Audio: \(queue.failedCount) failed"
        }
        return "Local Audio: \(queue.doneCount) ready"
    }

    var body: some View {
        Button { showPopover.toggle() } label: {
            HStack(spacing: 6) {
                if queue.isRunning {
                    ProgressView().controlSize(.mini)
                } else if queue.failedCount > 0 {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Ayu.red)
                } else {
                    Image(systemName: "waveform")
                        .foregroundStyle(Ayu.accent)
                }
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(queue.failedCount > 0 && !queue.isRunning ? AnyShapeStyle(Ayu.red) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            LocalNarrationQueuePopover(queue: queue)
                .ayuTheme()
        }
    }
}

/// Popover listing queued, active, completed, and failed local Fish Audio jobs on Mac.
struct LocalNarrationQueuePopover: View {
    let queue: LocalNarrationQueue

    var body: some View {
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
