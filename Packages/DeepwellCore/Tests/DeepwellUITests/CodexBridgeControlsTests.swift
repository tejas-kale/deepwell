#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import DeepwellTagging
@testable import DeepwellUI

/// A codex-bridge stand-in for `/health`: counts checks and answers while `running` is true.
private final class HealthStub: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _running: Bool
    private var _checks = 0

    init(running: Bool) { _running = running }

    var running: Bool {
        get { lock.withLock { _running } }
        set { lock.withLock { _running = newValue } }
    }
    var checks: Int { lock.withLock { _checks } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        XCTAssertEqual(request.url?.path, "/health")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Codex-Bridge"), "1")
        let up = lock.withLock { _checks += 1; return _running }
        guard up else { throw TaggingError.network("Could not connect to the server.") }
        return (Data(#"{"ok": true}"#.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
final class CodexBridgeControlsTests: XCTestCase {
    private func render<V: View>(_ view: V) {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 200)
        host.layoutSubtreeIfNeeded()
    }

    func testSidebarCardShowsEachStateAndOpensThePopover() async {
        let stub = HealthStub(running: true)
        var hasKey = true
        let status = CodexBridgeStatus(client: CodexBridgeClient(transport: stub), hasAnyKey: { hasKey })
        var popoverOpen = false
        let card = CodexBridgeSidebarCard(
            status: status,
            popoverPresented: Binding(get: { popoverOpen }, set: { popoverOpen = $0 }),
            openSettings: {})
        render(card)

        await status.checkNow()
        render(card)
        XCTAssertEqual(card.presentation.dot, .green)
        XCTAssertEqual(card.presentation.title, "Connected")
        XCTAssertTrue(card.presentation.detail.hasPrefix("Checked "))

        stub.running = false
        await status.checkNow()
        render(card)
        XCTAssertEqual(card.presentation.dot, .orange)
        XCTAssertEqual(card.presentation.title, "Not running, using API keys")

        hasKey = false
        render(card)
        XCTAssertEqual(card.presentation.dot, .red)
        XCTAssertEqual(card.presentation.title, "Not running, AI features paused")
        XCTAssertTrue(card.presentation.isPaused)

        card.triggerTap()
        XCTAssertTrue(popoverOpen, "clicking the card opens the popover")
    }

    func testOpenAccountsFromTheCardSelectsTheAccountsTabAndOpensSettings() async {
        let defaults = UserDefaults(suiteName: "codex-card-\(UUID().uuidString)")!
        defaults.set("general", forKey: SettingsTabSelection.storageKey)
        let status = CodexBridgeStatus(client: CodexBridgeClient(transport: HealthStub(running: true)), hasAnyKey: { true })
        var popoverOpen = false
        var settingsOpened = 0
        let card = CodexBridgeSidebarCard(
            status: status,
            popoverPresented: Binding(get: { popoverOpen }, set: { popoverOpen = $0 }),
            defaults: defaults,
            openSettings: { settingsOpened += 1 })
        card.triggerTap()
        XCTAssertTrue(popoverOpen)
        let popover = card.popover
        render(popover)

        popover.triggerOpenAccounts()
        XCTAssertEqual(settingsOpened, 1)
        XCTAssertEqual(defaults.string(forKey: SettingsTabSelection.storageKey), SettingsTabSelection.accounts,
                       "Settings opens on the Accounts tab")
        XCTAssertFalse(popoverOpen, "the popover closes")
    }

    func testPopoverCheckNowAndOpenAccounts() async {
        let stub = HealthStub(running: false)
        let status = CodexBridgeStatus(client: CodexBridgeClient(transport: stub), hasAnyKey: { true })
        await status.reporter(.codex(succeeded: true, reachable: true))
        await status.reporter(.api(provider: "Anthropic"))
        var openedAccounts = 0
        let popover = CodexBridgePopover(status: status) { openedAccounts += 1 }
        render(popover)
        XCTAssertEqual(status.address, "127.0.0.1:47615")
        XCTAssertEqual(status.codexCalls, 1)
        XCTAssertEqual(status.apiCalls, 1)

        await popover.triggerCheckNow()
        XCTAssertEqual(stub.checks, 1, "Check Now calls /health")
        XCTAssertEqual(status.state, .notRunning)

        stub.running = true
        await popover.triggerCheckNow()
        render(popover)
        XCTAssertEqual(stub.checks, 2)
        XCTAssertEqual(status.presentation.title, "Connected")

        popover.triggerOpenAccounts()
        XCTAssertEqual(openedAccounts, 1)
    }

    func testAccountsRowChecksAndExplainsTheState() async {
        let stub = HealthStub(running: false)
        let status = CodexBridgeStatus(client: CodexBridgeClient(transport: stub), hasAnyKey: { false })
        let row = CodexBridgeAccountRow(status: status)
        render(Form { row }.formStyle(.grouped))

        await row.triggerCheckNow()
        XCTAssertEqual(stub.checks, 1)
        XCTAssertEqual(status.presentation.title, "Not running, AI features paused")
        XCTAssertTrue(status.presentation.explanation.contains("no API key is set"))

        stub.running = true
        await row.triggerCheckNow()
        render(Form { row }.formStyle(.grouped))
        XCTAssertEqual(status.presentation.title, "Connected")
        XCTAssertTrue(status.presentation.explanation.contains("Codex on your ChatGPT login"))
    }
}
#endif
