import SwiftUI
import AppKit
import UniformTypeIdentifiers
import DeepwellUI
import AVFoundation
import DeepwellKindle
import DeepwellMenu
import DeepwellNarration
import DeepwellTagging

private let settingsTabWidth: CGFloat = 500

/// Settings tabs, so other windows can open Settings on a given tab (the codex-bridge card opens Accounts).
/// The raw values are what `SettingsTabSelection` (DeepwellUI) writes.
enum SettingsTab: String {
    case general, menu, listen, kindle
    case accounts = "accounts"
    static let storageKey = SettingsTabSelection.storageKey
}

/// The Mac's Settings window: General, Weekly Menu, Listen, Kindle, Accounts.
struct SettingsView: View {
    let tagging: TaggingController
    let codex: CodexBridgeStatus
    let kindle: KindleController
    let localNarration: LocalNarrationQueue
    let preferences: Preferences
    /// Library root, for the pronunciation map (nil while the library is still opening).
    let libraryFolder: URL?

    @AppStorage(SettingsTab.storageKey) private var selectedTab = SettingsTab.general.rawValue

    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsView(preferences: preferences).tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general.rawValue)
            MenuSettingsView(preferences: preferences).tabItem { Label("Weekly Menu", systemImage: "square.stack") }
                .tag(SettingsTab.menu.rawValue)
            ListenSettingsView(preferences: preferences, localNarration: localNarration, libraryFolder: libraryFolder).tabItem { Label("Listen", systemImage: "headphones") }
                .tag(SettingsTab.listen.rawValue)
            KindleSettingsView(kindle: kindle).tabItem { Label("Kindle", systemImage: "book") }
                .tag(SettingsTab.kindle.rawValue)
            AccountsSettingsView(tagging: tagging, codex: codex, openRouter: OpenRouterAccount.shared, gemini: GeminiAccount.shared).tabItem { Label("Accounts", systemImage: "key") }
                .tag(SettingsTab.accounts.rawValue)
        }
        .ayuTheme()
    }
}

private struct GeneralSettingsView: View {
    @Bindable var preferences: Preferences

    var body: some View {
        Form {
            Section {
                Toggle("Bring Deepwell to the front", isOn: $preferences.bringToFrontOnSave)
            } header: {
                Text("When you save from Safari or the Share menu")
            } footer: {
                Text("Off: the item is saved in the background and you stay where you are.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Nudge me when I fall behind", isOn: $preferences.nudge.enabled)
                DatePicker("Nudge time", selection: nudgeTime, displayedComponents: .hourAndMinute)
                    .disabled(!preferences.nudge.enabled)
            } header: {
                Text("Nudges")
            } footer: {
                Text("One evening notification when your focus falls behind the week's pace, synced to your iPhone through iCloud.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: settingsTabWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The nudge time (minutes after midnight) as a time of day today, for the picker.
    private var nudgeTime: Binding<Date> {
        Binding(
            get: { preferences.nudge.time(on: Date(), calendar: .current) ?? Date() },
            set: { preferences.nudge.minuteOfDay = NudgeSettings.minuteOfDay(of: $0, calendar: .current) })
    }
}

/// How Build Menu / Rebuild works: common model and sizing controls in the tab, with the prompt editor and advanced
/// limits behind sheets.
private struct MenuSettingsView: View {
    @Bindable var preferences: Preferences
    @State private var showPromptSheet = false
    @State private var showAdvancedSheet = false
    private static let models = [("Opus 5.5", "claude-opus-5-5"), ("Sonnet 5.5", "claude-sonnet-5-5"), ("Haiku 5.5", "claude-haiku-5-5")]

    var body: some View {
        let z = preferences.menu
        Form {
            Section {
                Picker("Model", selection: $preferences.menu.model) {
                    ForEach(Self.models, id: \.1) { name, id in Text(name).tag(id) }
                    if !Self.models.contains(where: { $0.1 == z.model }) { Text(z.model).tag(z.model) }   // set elsewhere
                }
                Picker("Effort", selection: $preferences.menu.effort) {
                    ForEach(MenuSettings.efforts, id: \.self) { Text($0.capitalized).tag($0) }
                }
            }

            Section {
                LabeledContent("Bundle length") {
                    HStack(spacing: 6) {
                        TextField("Shortest bundle",
                                  value: Binding(
                                      get: { z.minBundleMinutes },
                                      set: { preferences.menu.minBundleMinutes = min(max($0, 15), preferences.menu.maxBundleMinutes) }),
                                  format: .number.grouping(.never))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 52)
                        Text("to").foregroundStyle(.secondary)
                        TextField("Longest bundle",
                                  value: Binding(
                                      get: { z.maxBundleMinutes },
                                      set: { preferences.menu.maxBundleMinutes = min(max($0, max(15, preferences.menu.minBundleMinutes)), 1200) }),
                                  format: .number.grouping(.never))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 52)
                        Text("min").foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
                    }
                }
                NumberRow("Bundles to choose from", value: $preferences.menu.maxBundles, in: 1...10, unit: "bundles")
                NumberRow("Reading speed", value: $preferences.menu.wordsPerMinute, in: 50...1000, unit: "words/min")
            } footer: {
                Text("Bundles longer than this lose their deepest items.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Button("Edit Prompt…") { showPromptSheet = true }
                Spacer()
                Button("Advanced…") { showAdvancedSheet = true }
            }
        }
        .formStyle(.grouped)
        .frame(width: settingsTabWidth)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $showPromptSheet) { MenuPromptSheet(preferences: preferences) }
        .sheet(isPresented: $showAdvancedSheet) { MenuAdvancedSheet(preferences: preferences) }
    }
}

private struct MenuPromptSheet: View {
    @Bindable var preferences: Preferences
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextEditor(text: $preferences.menu.promptTemplate)
                        .font(.body.monospaced())
                        .frame(height: 220)
                } header: {
                    Text("Prompt")
                } footer: {
                    Text("{max_minutes}, {min_minutes}, {min_items} and {max_bundles} are filled in from the sizes above. "
                         + "The item list and recently picked topics are sent after it. Replies are always JSON.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            HStack {
                Button("Restore Default Prompt") { preferences.menu.promptTemplate = MenuPrompt.defaultTemplate }
                    .disabled(preferences.menu.promptTemplate == MenuPrompt.defaultTemplate)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: settingsTabWidth)
        .ayuTheme()
    }
}

private struct MenuAdvancedSheet: View {
    @Bindable var preferences: Preferences
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    NumberRow("Fewest items per bundle", value: $preferences.menu.minItems, in: 1...50, unit: "items")
                    NumberRow("Items sent to the model", value: $preferences.menu.maxCandidates, in: 10...2000, unit: "newest")
                    NumberRow("Recent topics to avoid", value: $preferences.menu.recentPicks, in: 0...52, unit: "picks")
                } header: {
                    Text("Advanced")
                } footer: {
                    Text("Thinking shares the 16k-token reply budget: high or max effort can run out before the answer.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            HStack {
                Button("Restore All Defaults") {
                    preferences.menu = MenuSettings()
                    preferences.nudge = NudgeSettings()
                }
                .disabled(preferences.menu == MenuSettings() && preferences.nudge == NudgeSettings())
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: settingsTabWidth)
        .ayuTheme()
    }
}

/// One synced API key provider as Accounts shows and edits it.
private struct AccountEntry: Identifiable {
    let id: String
    let name: String
    let caption: String
    let prompt: String
    let removeMessage: String
    let hasKey: Bool
    let hint: String?
    let save: (String) throws -> Void
    let remove: () throws -> Void
}

/// The Accounts tab: Codex through codex-bridge, then the Anthropic, OpenRouter and Google AI Studio keys, all synced
/// iCloud Keychain items (docs/tagging.md, Keys and Codex bridge).
private struct AccountsSettingsView: View {
    let tagging: TaggingController
    let codex: CodexBridgeStatus
    let openRouter: OpenRouterAccount
    let gemini: GeminiAccount
    @State private var editingAccount: AccountEntry?

    private var accounts: [AccountEntry] {
        [
            AccountEntry(
                id: "anthropic",
                name: "Anthropic",
                caption: "Tagging, weekly menu, magazines, when Codex isn't running",
                prompt: "sk-ant-…",
                removeMessage: "Tagging, the weekly menu and magazine splitting then use only Codex, and stop whenever codex-bridge isn't running.",
                hasKey: tagging.hasKey,
                hint: tagging.keyHint,
                save: tagging.saveKey,
                remove: tagging.removeKey
            ),
            AccountEntry(
                id: "openRouter",
                name: "OpenRouter",
                caption: "Listen, and Kindle covers when Codex isn't running",
                prompt: "sk-or-…",
                removeMessage: "Listen with OpenRouter models stops, and Kindle covers use only Codex (a plain cover whenever codex-bridge isn't running).",
                hasKey: openRouter.hasKey,
                hint: openRouter.keyHint,
                save: openRouter.save,
                remove: openRouter.remove
            ),
            AccountEntry(
                id: "gemini",
                name: "Google AI Studio",
                caption: "Listen with Gemini voices, and audio cues when Codex isn't running",
                prompt: "AIza…",
                removeMessage: "Listen with Gemini voices stops, and audio cues use only Codex (plain text whenever codex-bridge isn't running).",
                hasKey: gemini.hasKey,
                hint: gemini.keyHint,
                save: gemini.save,
                remove: gemini.remove
            )
        ]
    }

    var body: some View {
        Form {
            Section {
                CodexBridgeAccountRow(status: codex)
            }
            Section {
                ForEach(accounts) { account in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.name)
                            Text(account.caption)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if account.hasKey {
                            Text(account.hint ?? "Added")
                                .font(.body.monospaced())
                                .foregroundStyle(.secondary)
                            Button("Edit…") { editingAccount = account }
                        } else {
                            Button("Add Key…") { editingAccount = account }
                        }
                    }
                }
            } footer: {
                Text("Keys sync through iCloud Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: settingsTabWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            tagging.refreshKey()
            openRouter.reload()
            gemini.reload()
        }
        .sheet(item: $editingAccount) { account in
            AccountKeySheet(account: account)
        }
    }
}

private struct AccountKeySheet: View {
    let account: AccountEntry

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var confirmRemove = false
    @State private var error: String?

    private var draftIsEmpty: Bool { draft.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    SecureField("API key", text: $draft, prompt: Text(account.prompt))
                        .onSubmit { if !draftIsEmpty { save() } }
                    if let error { Text(error).foregroundStyle(Ayu.red) }
                } header: {
                    Text(account.name)
                } footer: {
                    Text(account.caption)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            HStack {
                if account.hasKey {
                    Button("Remove Key…", role: .destructive) { confirmRemove = true }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draftIsEmpty)
            }
            .padding()
        }
        .frame(width: 420)
        .ayuTheme()
        .confirmationDialog("Remove the \(account.name) API key?", isPresented: $confirmRemove) {
            Button("Remove Key", role: .destructive) {
                do {
                    try account.remove()
                    error = nil
                    dismiss()
                } catch {
                    self.error = "Keychain error: \(error.localizedDescription)"
                }
            }
        } message: {
            Text(account.removeMessage)
        }
    }

    private func save() {
        guard !draftIsEmpty else { return }
        do {
            try account.save(draft)
            error = nil
            dismiss()
        } catch {
            self.error = "Keychain error: \(error.localizedDescription)"
        }
    }
}

/// Kindle delivery: addresses and SMTP server (UserDefaults) and SMTP password (Keychain).
private struct KindleSettingsView: View {
    @Bindable var kindle: KindleController
    @State private var showMailServer = false

    var body: some View {
        Form {
            Section {
                TextField("Kindle address", text: $kindle.settings.kindleAddress, prompt: Text("name@kindle.com"))
                TextField("Sender", text: $kindle.settings.sender, prompt: Text("you@gmail.com"))
            } header: {
                Text("Send to Kindle")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Add the sender to Amazon’s Approved Personal Document E-mail List in Manage Your Content and Devices → Preferences.")
                    Text(OpenRouterAccount.shared.hasKey
                         ? "Covers use your OpenRouter key when one is set."
                         : "Add an OpenRouter key in Accounts for generated covers.")
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Mail server") {
                    Text(kindle.settings.smtp.host.isEmpty ? "Not set up" : kindle.settings.smtp.host)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Configure…") { showMailServer = true }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: settingsTabWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { OpenRouterAccount.shared.reload() }
        .sheet(isPresented: $showMailServer) { MailServerSheet(kindle: kindle) }
    }
}

private struct MailServerSheet: View {
    @Bindable var kindle: KindleController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Mail server") {
                    TextField("Server", text: $kindle.settings.smtp.host)
                    Picker("Security", selection: Binding(get: { kindle.settings.smtp.security }, set: { security in
                        kindle.settings.smtp.security = security
                        kindle.settings.smtp.port = security == .startTLS ? 587 : 465
                    })) {
                        Text("STARTTLS").tag(SMTPSettings.Security.startTLS)
                        Text("SSL/TLS").tag(SMTPSettings.Security.implicitTLS)
                    }
                    TextField("Port", value: $kindle.settings.smtp.port, format: .number.grouping(.never))
                    TextField("Username", text: $kindle.settings.smtp.username, prompt: Text("same as sender"))
                    SecretRow(label: "Password", prompt: "Gmail app password", stored: kindle.hasPassword,
                              save: kindle.savePassword, remove: kindle.removePassword)
                }
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: settingsTabWidth)
        .ayuTheme()
    }
}

/// A label, a short right-aligned number field and its unit. Typed values are clamped to `range` when committed
/// (Return or leaving the field).
private struct NumberRow: View {
    let label: String
    let value: Binding<Int>
    let range: ClosedRange<Int>
    let unit: String

    init(_ label: String, value: Binding<Int>, in range: ClosedRange<Int>, unit: String) {
        self.label = label; self.value = value; self.range = range; self.unit = unit
    }

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                TextField(label, value: Binding(get: { value.wrappedValue },
                                                set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) }),
                          format: .number.grouping(.never))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                Text(unit).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
            }
        }
    }
}

/// A Keychain secret: a field to add it, or "Stored" with Replace and Remove.
private struct SecretRow: View {
    let label: String
    let prompt: String
    let stored: Bool
    let save: (String) throws -> Void
    let remove: () throws -> Void
    @State private var draft = ""
    @State private var replacing = false
    @State private var error: String?

    var body: some View {
        if stored && !replacing {
            LabeledContent(label) {
                HStack {
                    Text("Stored in Keychain").foregroundStyle(.secondary)
                    Button("Replace") { replacing = true }
                    Button("Remove", role: .destructive) { run { try remove() } }
                }
            }
        } else {
            HStack {
                SecureField(label, text: $draft, prompt: Text(prompt)).onSubmit(commit)
                if replacing { Button("Cancel") { replacing = false; draft = "" } }
                Button("Save", action: commit).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        if let error { Text(error).foregroundStyle(Ayu.red) }
    }

    private func commit() {
        guard !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        run { try save(draft); draft = ""; replacing = false }
    }

    private func run(_ f: () throws -> Void) {
        do { try f(); error = nil } catch { self.error = "Keychain error: \(error.localizedDescription)" }
    }
}

/// Listen: speech model and voice, local Fish Audio worker, and the pronunciation map.
private struct ListenSettingsView: View {
    @Bindable var preferences: Preferences
    let localNarration: LocalNarrationQueue
    let libraryFolder: URL?
    @State private var editingCustomVoice = false
    @State private var checkingWorker = false
    @State private var workerStatus: Result<LocalWorkerHealth, LocalWorkerError>?
    @State private var gemmaModel = GemmaModelDownloader()

    private var voices: [String] {
        NarrationSettings.voicesByModel.first { $0.model == preferences.narration.model }?.voices ?? []
    }

    private var voiceSelection: Binding<String?> {
        Binding {
            let voice = preferences.narration.voice
            return editingCustomVoice || !voices.contains(voice) ? nil : voice
        } set: { voice in
            editingCustomVoice = voice == nil
            if let voice { preferences.narration.voice = voice }
        }
    }

    var body: some View {
        let n = preferences.narration
        Form {
            Section {
                Picker("Model", selection: Binding(get: { n.model }, set: { m in
                    editingCustomVoice = false
                    preferences.narration = NarrationSettings(model: m, voice: NarrationSettings.defaultVoice(for: m))
                })) {
                    ForEach(NarrationSettings.voicesByModel, id: \.model) { Text($0.name).tag($0.model) }
                    if !NarrationSettings.voicesByModel.contains(where: { $0.model == n.model }) { Text(n.model).tag(n.model) }
                }
                Picker("Voice", selection: voiceSelection) {
                    ForEach(voices, id: \.self) { Text($0.components(separatedBy: ":").first ?? $0).tag($0) }
                    Text("Custom…").tag(nil as String?)
                }
                if voiceSelection.wrappedValue == nil {
                    TextField("Voice ID", text: $preferences.narration.voice)
                        .font(.body.monospaced())
                        .onAppear { editingCustomVoice = true }
                }
            } header: {
                Text("Voice")
            } footer: {
                Text("Changing the voice regenerates narration as you listen.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                TextField("Worker URL", text: $preferences.localFishWorkerURL, prompt: Text(LocalFishNarration.defaultWorkerURL))
                    .font(.body.monospaced())
                TextField("Annotator model", text: $preferences.localFishAnnotatorModel, prompt: Text(LocalFishNarration.defaultAnnotatorModel))
                    .font(.body.monospaced())
                LabeledContent("Status") {
                    HStack(spacing: 8) {
                        workerStatusLabel
                        Button("Check") { checkWorker() }
                            .disabled(checkingWorker)
                    }
                }
            } header: {
                Text("Local Fish Audio")
            } footer: {
                Text("Fish Audio synthesis settings stay in the local worker's config file. Drama 3 cues are annotated in Deepwell with Codex through codex-bridge, or with your Gemini API key from Accounts when Codex isn't running.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Model") {
                    gemmaStatusView
                }
            } header: {
                Text("On-Device Gemma 4 E2B")
            } footer: {
                Text("Runs inside Deepwell on Metal GPU to describe charts and diagrams and identify block-quote speakers. Stored in Application Support and unloaded automatically when idle or before Fish Audio synthesis.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if let libraryFolder {
                    PronunciationEditor(store: PronunciationStore(libraryFolder: libraryFolder), settings: n)
                } else {
                    Text("The library is still opening.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Pronunciations")
            } footer: {
                Text("Pronunciations match whole words in any case and sync with your library.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: settingsTabWidth, height: 740)
        .task {
            checkWorker()
            gemmaModel.refresh()
        }
    }

    @ViewBuilder
    private var gemmaStatusView: some View {
        switch gemmaModel.state {
        case .installed(let bytes):
            HStack(spacing: 8) {
                Circle().fill(Color.green).frame(width: 8, height: 8)
                Text("Installed (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Remove", role: .destructive) { gemmaModel.removeModel() }
            }
        case .downloading(let progress):
            HStack(spacing: 8) {
                ProgressView(value: progress)
                    .frame(width: 110)
                Text("\(Int(progress * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button("Cancel") { gemmaModel.cancelDownload() }
            }
        case .notInstalled:
            HStack(spacing: 8) {
                Circle().fill(Color.orange).frame(width: 8, height: 8)
                Text("Not installed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Download") { gemmaModel.startDownload() }
                Button("Import…") { pickGemmaModelFile() }
            }
        case .failed(let message):
            VStack(alignment: .trailing, spacing: 4) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(Ayu.red)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Button("Retry Download") { gemmaModel.startDownload() }
                    Button("Import…") { pickGemmaModelFile() }
                }
            }
        }
    }

    private func pickGemmaModelFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Import Model"
        panel.message = "Choose \(GemmaModelStorage.modelFilename) to copy into Deepwell's Application Support folder."
        if let litertType = UTType(filenameExtension: "litertlm") {
            panel.allowedContentTypes = [litertType]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        gemmaModel.importFile(from: url)
    }

    @ViewBuilder
    private var workerStatusLabel: some View {
        if checkingWorker {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("Checking…").font(.caption).foregroundStyle(.secondary)
            }
        } else if let workerStatus {
            switch workerStatus {
            case .success(let health):
                HStack(spacing: 4) {
                    Circle()
                        .fill(health.ready ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(health.ready ? (health.modelID ?? "Connected") : "Not ready")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            case .failure(let error):
                HStack(spacing: 4) {
                    Circle()
                        .fill(Ayu.red)
                        .frame(width: 8, height: 8)
                    Text(error.errorDescription ?? "Unreachable")
                        .font(.caption)
                        .foregroundStyle(Ayu.red)
                        .lineLimit(2)
                }
            }
        } else {
            Text("Not checked").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func checkWorker() {
        checkingWorker = true
        Task {
            workerStatus = await localNarration.checkHealth()
            checkingWorker = false
        }
    }
}

/// Written → Spoken table over the user's pronunciations.yml, with the bundled entries shown greyed out.
private struct PronunciationEditor: View {
    let store: PronunciationStore
    let settings: NarrationSettings

    private struct Row: Identifiable, Equatable {
        enum ID: Hashable {
            case user(UUID)
            case bundled(String)
        }

        let id: ID
        var written: String
        var spoken: String

        init(id: ID = .user(UUID()), written: String, spoken: String) {
            self.id = id
            self.written = written
            self.spoken = spoken
        }
    }

    private struct Cell: Hashable {
        let row: Row.ID
        let column: WritableKeyPath<Row, String>
    }

    @State private var rows: [Row] = []
    @State private var search = ""
    @State private var selection: Row.ID?
    @State private var pendingFocus: Cell?
    @FocusState private var focusedCell: Cell?
    @State private var loaded = false
    @State private var error: String?
    @State private var previewing: Row.ID?
    @State private var audio: AVAudioPlayer?

    private func matches(_ row: Row) -> Bool {
        search.isEmpty || row.written.localizedCaseInsensitiveContains(search)
            || row.spoken.localizedCaseInsensitiveContains(search)
    }

    private var visibleUserRows: [Row] {
        rows.filter { matches($0) || $0.written.isEmpty || focusedCell?.row == $0.id }
    }

    private var visibleRows: [Row] {
        let userKeys = Set(rows.map { $0.written.lowercased() })
        let bundled = PronunciationStore.bundled
            .filter { !userKeys.contains($0.key.lowercased()) }
            .sorted { $0.key.lowercased() < $1.key.lowercased() }
            .map { Row(id: .bundled($0.key), written: $0.key, spoken: $0.value) }
            .filter(matches)
        return visibleUserRows + bundled
    }

    private var selectedUserRow: Row.ID? {
        visibleUserRows.first { $0.id == selection }?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search pronunciations", text: $search)
                .textFieldStyle(.roundedBorder)
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    Table(visibleRows, selection: $selection) {
                        TableColumn("Written") { row in cell(row, "Written", \.written) }
                        TableColumn("Spoken") { row in cell(row, "Spoken", \.spoken) }
                        TableColumn("") { row in previewButton(row.id, row.spoken) }
                            .width(28)
                    }
                    .frame(minHeight: 220)
                    .contextMenu(forSelectionType: Row.ID.self) { ids in
                        if case let .bundled(written)? = ids.first {
                            Button("Override") { override(written) }
                        }
                    } primaryAction: { ids in
                        if case let .bundled(written)? = ids.first { override(written) }
                    }
                    .onChange(of: pendingFocus) { _, cell in
                        guard let cell else { return }
                        proxy.scrollTo(cell.row)
                    }
                }
                Divider()
                HStack(spacing: 0) {
                    barButton("Add pronunciation", symbol: "plus") {
                        search = ""
                        insert(Row(written: "", spoken: ""), focus: \.written)
                    }
                    Divider().frame(height: 20)
                    barButton("Remove pronunciation", symbol: "minus") {
                        guard let id = selectedUserRow else { return }
                        rows.removeAll { $0.id == id }
                        selection = nil
                    }
                    .disabled(selectedUserRow == nil)
                    Spacer()
                }
            }
            .border(.separator)
            if let error { Text(error).foregroundStyle(Ayu.red).font(.caption) }
        }
        .onAppear {
            guard !loaded else { return }
            rows = store.load().sorted { $0.key.lowercased() < $1.key.lowercased() }
                .map { Row(written: $0.key, spoken: $0.value) }
            loaded = true
        }
        .onChange(of: focusedCell) { _, cell in
            if let cell { selection = cell.row }
        }
        .onChange(of: rows) { save() }
    }

    @ViewBuilder
    private func cell(_ row: Row, _ label: String, _ column: WritableKeyPath<Row, String>) -> some View {
        switch row.id {
        case .user:
            let target = Cell(row: row.id, column: column)
            TextField(label, text: Binding {
                rows.first { $0.id == row.id }?[keyPath: column] ?? ""
            } set: { value in
                if let index = rows.firstIndex(where: { $0.id == row.id }) {
                    rows[index][keyPath: column] = value
                }
            })
            .labelsHidden()
            .textFieldStyle(.plain)
            .focused($focusedCell, equals: target)
            .task(id: pendingFocus) {
                if pendingFocus == target {
                    focusedCell = target
                    pendingFocus = nil
                }
            }
        case .bundled:
            Text(row[keyPath: column]).foregroundStyle(.secondary)
        }
    }

    private func barButton(_ label: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(width: 28, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .help(label)
    }

    private func insert(_ row: Row, focus: WritableKeyPath<Row, String>) {
        rows.insert(row, at: 0)
        selection = row.id
        pendingFocus = Cell(row: row.id, column: focus)
    }

    private func override(_ written: String) {
        guard let spoken = PronunciationStore.bundled[written],
              !rows.contains(where: { $0.written.lowercased() == written.lowercased() }) else { return }
        insert(Row(written: written, spoken: spoken), focus: \.spoken)
    }

    private var hasSpeechKey: Bool {
        switch settings.provider {
        case .openRouter: OpenRouterAccount.shared.hasKey
        case .gemini: GeminiAccount.shared.hasKey
        }
    }

    private var speechKeys: APIKeyStore {
        switch settings.provider {
        case .openRouter: OpenRouterAccount.shared.keys
        case .gemini: GeminiAccount.shared.keys
        }
    }

    private func previewButton(_ id: Row.ID, _ spoken: String) -> some View {
        Button { preview(id, spoken) } label: {
            if previewing == id { ProgressView().controlSize(.mini) } else { Image(systemName: "play.circle") }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Preview pronunciation")
        .disabled(spoken.trimmingCharacters(in: .whitespaces).isEmpty || !hasSpeechKey)
        .help(hasSpeechKey ? "Hear it in the current voice" : "Add a \(settings.provider.displayName) key to preview")
    }

    private func preview(_ id: Row.ID, _ spoken: String) {
        previewing = id
        Task {
            defer { previewing = nil }
            do {
                let data = try await previewSpeech(spoken, settings: settings, keys: speechKeys)
                audio = try AVAudioPlayer(data: data)
                audio?.play()
                error = nil
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// Complete rows only; the last spelling of a repeated word wins.
    private func save() {
        var entries: [String: String] = [:]
        for r in rows {
            let w = r.written.trimmingCharacters(in: .whitespaces), s = r.spoken.trimmingCharacters(in: .whitespaces)
            if !w.isEmpty && !s.isEmpty { entries[w] = s }
        }
        guard entries != store.load() else { return }
        do { try store.save(entries); error = nil } catch { self.error = "Could not save pronunciations.yml: \(error.localizedDescription)" }
    }
}
