import SwiftUI
import DeepwellUI

@main
struct DeepwellApp: App {
    @State private var model = AppModel()

    init() {
        // The notification delegate must be in place before launch finishes, so a click on a reading nudge that
        // launched the app is still routed (docs/menu.md, Nudges).
        _ = UserNotificationNudgeScheduler.shared
    }

    var body: some Scene {
        // A single window: `WindowGroup` opens a new window (and a second library index) for every deepwell:// wake-up.
        Window("Deepwell", id: "main") {
            RootView(model: model)
                .frame(minWidth: 1000, minHeight: 560)
                .onOpenURL { url in   // deepwell://inbox wake-up from the extensions, or a PDF/EPUB opened via the Dock icon
                    if url.isFileURL { model.importMagazines([url]) }
                    else { model.drainInbox(); Preferences.shared.handleSaveWakeUp() }
                }
        }
        .commands {
            CommandGroup(after: .sidebar) {
                Divider()
                paneLayoutToggle(.readerOnly, key: "1")
                paneLayoutToggle(.listAndReader, key: "2")
                paneLayoutToggle(.all, key: "3")
                Divider()
                Button("Focus Sidebar") { focus(.sidebar) }.keyboardShortcut("1", modifiers: .command)
                Button("Focus List") { focus(.list) }.keyboardShortcut("2", modifiers: .command)
                Button("Focus Reader") { focus(.reader) }.keyboardShortcut("3", modifiers: .command)
            }
            CommandMenu("Library") {
                Menu("Build New Focus") {
                    if model.tagging.hasKey {
                        Button("Automatic") { NotificationCenter.default.post(name: .deepwellBuildFocus, object: nil) }
                            .keyboardShortcut("n", modifiers: [.command, .shift])
                    }
                    Button("Manual") { NotificationCenter.default.post(name: .deepwellNewManualFocus, object: nil) }
                }
                if model.tagging.hasKey {
                    Button("Weekly Menu") { NotificationCenter.default.post(name: .deepwellOpenMenu, object: nil) }
                        .keyboardShortcut("m", modifiers: [.command, .shift])
                }
                Button("Manage Tags…") { NotificationCenter.default.post(name: .deepwellManageTags, object: nil) }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Button("Send Focus to Kindle") { NotificationCenter.default.post(name: .deepwellSendToKindle, object: nil) }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                Divider()
                Button("Rebuild Index") { NotificationCenter.default.post(name: .deepwellRebuildIndex, object: nil) }
            }
            CommandMenu("Reader") {
                Button("Listen / Pause") { NotificationCenter.default.post(name: .deepwellListen, object: nil) }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
            }
        }
        Settings { SettingsView(tagging: model.tagging, kindle: model.kindle, preferences: Preferences.shared, libraryFolder: model.libraryFolder) }
    }

    private func paneLayoutToggle(_ layout: LibraryPaneLayout, key: KeyEquivalent) -> some View {
        Toggle(isOn: Binding(
            get: { LibraryPaneLayout(visibility: model.columnVisibility) == layout },
            set: { _ in model.setPaneLayout(layout) }
        )) {
            Label(layout.title, systemImage: layout.systemImage)
        }
        .keyboardShortcut(key, modifiers: .control)
    }

    private func focus(_ p: Pane) { NotificationCenter.default.post(name: .deepwellFocusPane, object: p.rawValue) }
}
