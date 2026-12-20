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
