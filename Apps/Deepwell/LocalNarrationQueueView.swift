import SwiftUI
import DeepwellUI
import DeepwellNarration

/// Compact status button in the Mac status bar (used when the sidebar is collapsed) showing live
/// local Fish Audio queue progress and opening a popover with per-item progress, retry, cancellation, and cleanup controls.
struct LocalNarrationStatusButton: View {
    let queue: LocalNarrationQueue
    @State private var showPopover = false

    private var presentation: LocalNarrationActivityPresentation {
        queue.activityPresentation
    }

    var body: some View {
        let state = presentation
        Button { showPopover.toggle() } label: {
            HStack(spacing: 6) {
                if state.isActive || state.indicator == .queued {
                    ProgressView().controlSize(.mini)
                } else if state.isError {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Ayu.red)
                } else {
                    Image(systemName: "waveform")
                        .foregroundStyle(Ayu.accent)
                }
                Text(state.compactSummary)
                    .font(.caption)
                    .foregroundStyle(state.isError ? AnyShapeStyle(Ayu.red) : AnyShapeStyle(.secondary))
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
