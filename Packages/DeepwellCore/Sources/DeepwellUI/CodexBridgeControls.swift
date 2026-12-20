#if os(macOS)
import SwiftUI
import DeepwellTagging

/// The coloured dot for a codex-bridge state: green connected, orange using API keys, red paused, grey not checked.
struct CodexBridgeDot: View {
    let dot: CodexBridgeStatus.Presentation.Dot

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }

    private var color: Color {
        switch dot {
        case .green: Ayu.green
        case .orange: Ayu.orange
        case .red: Ayu.red
        case .grey: Color.secondary
        }
    }
}

/// Card at the foot of the Mac sidebar, built like `LocalNarrationSidebarActivityCard`: whether codex-bridge is
/// reachable and when it was last checked. Clicking it opens `CodexBridgePopover`.
public struct CodexBridgeSidebarCard: View {
    public let status: CodexBridgeStatus
    let onOpenAccounts: () -> Void
    @State private var internalShowPopover = false
    private let externalShowPopover: Binding<Bool>?

    public init(status: CodexBridgeStatus, popoverPresented: Binding<Bool>? = nil, onOpenAccounts: @escaping () -> Void) {
        self.status = status
        self.externalShowPopover = popoverPresented
        self.onOpenAccounts = onOpenAccounts
    }

    private var showPopoverBinding: Binding<Bool> { externalShowPopover ?? $internalShowPopover }

    var presentation: CodexBridgeStatus.Presentation { status.presentation }

    /// What a click on the card does (tests call it directly).
    func triggerTap() { showPopoverBinding.wrappedValue.toggle() }

    public var body: some View {
        let state = presentation
        VStack(spacing: 0) {
            Divider()
            Button(action: triggerTap) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        CodexBridgeDot(dot: state.dot)
                            .frame(width: 14, height: 14)
                        Text("Codex: \(state.title)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(state.isPaused ? AnyShapeStyle(Ayu.red) : AnyShapeStyle(.primary))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    Text(state.detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Codex through codex-bridge on \(status.address)")
            .popover(isPresented: showPopoverBinding, arrowEdge: .trailing) {
                CodexBridgePopover(status: status) {
                    showPopoverBinding.wrappedValue = false
                    onOpenAccounts()
                }
                .ayuTheme()
            }
        }
        .background(Ayu.panel)
    }
}

/// Details behind the sidebar card: the bridge address, Codex and API call counts since launch, Check Now and Open Accounts.
public struct CodexBridgePopover: View {
    public let status: CodexBridgeStatus
    let onOpenAccounts: () -> Void

    public init(status: CodexBridgeStatus, onOpenAccounts: @escaping () -> Void) {
        self.status = status
        self.onOpenAccounts = onOpenAccounts
    }

    func triggerCheckNow() async { await status.checkNow() }
    func triggerOpenAccounts() { onOpenAccounts() }

    public var body: some View {
        let state = status.presentation
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                CodexBridgeDot(dot: state.dot)
                Text(state.title)
                    .font(.headline)
                    .foregroundStyle(state.isPaused ? AnyShapeStyle(Ayu.red) : AnyShapeStyle(.primary))
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("Address").foregroundStyle(.secondary)
                    Text(status.address).font(.callout.monospaced())
                }
                GridRow {
                    Text("Codex calls").foregroundStyle(.secondary)
                    Text("\(status.codexCalls)")
                }
                GridRow {
                    Text("API calls").foregroundStyle(.secondary)
                    Text("\(status.apiCalls)")
                }
            }
            .font(.callout)
            Text("Counts since Deepwell started. \(state.detail).")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            HStack {
                Button("Check Now") { Task { await triggerCheckNow() } }
                    .disabled(status.isChecking)
                Spacer()
                Button("Open Accounts", action: triggerOpenAccounts)
            }
        }
        .padding(12)
        .frame(width: 300)
    }
}

/// The Codex row at the top of Settings > Accounts: the login it uses, its status and Check Now, with the text below
/// explaining the current state.
public struct CodexBridgeAccountRow: View {
    public let status: CodexBridgeStatus

    public init(status: CodexBridgeStatus) { self.status = status }

    func triggerCheckNow() async { await status.checkNow() }

    public var body: some View {
        let state = status.presentation
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Codex")
                    Text("ChatGPT login, through codex-bridge")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    CodexBridgeDot(dot: state.dot)
                    Text(state.title)
                        .foregroundStyle(state.isPaused ? AnyShapeStyle(Ayu.red) : AnyShapeStyle(.secondary))
                }
                Button("Check Now") { Task { await triggerCheckNow() } }
                    .disabled(status.isChecking)
            }
            Text(state.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
