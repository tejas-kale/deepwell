import SwiftUI
import DeepwellUI
import AVFoundation
import DeepwellKindle
import DeepwellMenu
import DeepwellNarration
import DeepwellTagging

private let settingsTabWidth: CGFloat = 500

/// The Mac's Settings window: General, Weekly Menu, Listen, Kindle, Accounts.
struct SettingsView: View {
    let tagging: TaggingController
    let kindle: KindleController
    let preferences: Preferences
    /// Library root, for the pronunciation map (nil while the library is still opening).
    let libraryFolder: URL?

    var body: some View {
        TabView {
            GeneralSettingsView(preferences: preferences).tabItem { Label("General", systemImage: "gearshape") }
            MenuSettingsView(preferences: preferences).tabItem { Label("Weekly Menu", systemImage: "square.stack") }
            ListenSettingsView(preferences: preferences, libraryFolder: libraryFolder).tabItem { Label("Listen", systemImage: "headphones") }
            KindleSettingsView(kindle: kindle).tabItem { Label("Kindle", systemImage: "book") }
            AccountsSettingsView(tagging: tagging, openRouter: OpenRouterAccount.shared, gemini: GeminiAccount.shared).tabItem { Label("Accounts", systemImage: "key") }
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

private enum AccountProvider: String, Identifiable {
    case anthropic
    case openRouter
    case gemini

    var id: String { rawValue }

    var name: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openRouter: "OpenRouter"
        case .gemini: "Google AI Studio"
        }
    }

    var caption: String {
        switch self {
        case .anthropic: "Tagging, weekly menu"
        case .openRouter: "Listen, Kindle covers"
        case .gemini: "Listen with Gemini voices"
        }
    }

    var prompt: String {
        switch self {
        case .anthropic: "sk-ant-…"
        case .openRouter: "sk-or-…"
        case .gemini: "AIza…"
        }
    }

    var removeMessage: String {
        switch self {
        case .anthropic: "New captures stay untagged until you add a key again."
        case .openRouter: "Listen (OpenRouter models) and Kindle cover art stop until you add a key again."
        case .gemini: "Listen with Gemini voices stops until you add a key again."
        }
    }
}

/// The Accounts tab: the Anthropic, OpenRouter and Google AI Studio keys, all synced iCloud Keychain items (docs/tagging.md, Keys).
private struct AccountsSettingsView: View {
    let tagging: TaggingController
    let openRouter: OpenRouterAccount
    let gemini: GeminiAccount
    @State private var editingProvider: AccountProvider?

    var body: some View {
        Form {
            Section {
                accountRow(.anthropic, hasKey: tagging.hasKey, hint: tagging.keyHint)
                accountRow(.openRouter, hasKey: openRouter.hasKey, hint: openRouter.keyHint)
                accountRow(.gemini, hasKey: gemini.hasKey, hint: gemini.keyHint)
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
        .sheet(item: $editingProvider) { provider in
            AccountKeySheet(
                provider: provider,
                hasKey: hasKey(for: provider),
                saveKey: { try save(key: $0, for: provider) },
                removeKey: { try remove(for: provider) }
            )
        }
    }

    private func accountRow(_ provider: AccountProvider, hasKey: Bool, hint: String?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.name)
                Text(provider.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if hasKey {
                Text(hint ?? "Added")
                    .font(.body.monospaced())
                    .foregroundStyle(.secondary)
                Button("Edit…") { editingProvider = provider }
            } else {
                Button("Add Key…") { editingProvider = provider }
            }
        }
    }

    private func hasKey(for provider: AccountProvider) -> Bool {
        switch provider {
        case .anthropic: tagging.hasKey
        case .openRouter: openRouter.hasKey
        case .gemini: gemini.hasKey
        }
    }

    private func save(key: String, for provider: AccountProvider) throws {
        switch provider {
        case .anthropic: try tagging.saveKey(key)
        case .openRouter: try openRouter.save(key)
        case .gemini: try gemini.save(key)
        }
    }

    private func remove(for provider: AccountProvider) throws {
        switch provider {
        case .anthropic: try tagging.removeKey()
        case .openRouter: try openRouter.remove()
        case .gemini: try gemini.remove()
        }
    }
}

private struct AccountKeySheet: View {
    let provider: AccountProvider
    let hasKey: Bool
    let saveKey: (String) throws -> Void
    let removeKey: () throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var confirmRemove = false
    @State private var error: String?

    private var draftIsEmpty: Bool { draft.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    SecureField("API key", text: $draft, prompt: Text(provider.prompt))
                        .onSubmit { if !draftIsEmpty { save() } }
                    if let error { Text(error).foregroundStyle(Ayu.red) }
                } header: {
                    Text(provider.name)
                } footer: {
                    Text(provider.caption)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            HStack {
                if hasKey {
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
        .confirmationDialog("Remove the \(provider.name) API key?", isPresented: $confirmRemove) {
            Button("Remove Key", role: .destructive) {
                do {
                    try removeKey()
                    error = nil
                    dismiss()
                } catch {
                    self.error = "Keychain error: \(error.localizedDescription)"
                }
            }
        } message: {
            Text(provider.removeMessage)
        }
    }

    private func save() {
        guard !draftIsEmpty else { return }
        do {
            try saveKey(draft)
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

    var body: some View {
        Form {
            Section {
                TextField("Kindle address", text: $kindle.settings.kindleAddress, prompt: Text("name@kindle.com"))
                TextField("Sender", text: $kindle.settings.sender, prompt: Text("you@gmail.com"))
            } header: {
                Text("Send to Kindle")
            } footer: {
                Text("Add the sender to Amazon's Approved Personal Document E-mail List (Manage Your Content and Devices > Preferences).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("SMTP server") {
                TextField("Server", text: $kindle.settings.smtp.host)
                Picker("Security", selection: Binding(get: { kindle.settings.smtp.security }, set: { s in
                    kindle.settings.smtp.security = s
                    kindle.settings.smtp.port = s == .startTLS ? 587 : 465
                })) {
                    Text("STARTTLS").tag(SMTPSettings.Security.startTLS)
                    Text("SSL/TLS").tag(SMTPSettings.Security.implicitTLS)
                }
                TextField("Port", value: $kindle.settings.smtp.port, format: .number.grouping(.never))
                TextField("Username", text: $kindle.settings.smtp.username, prompt: Text("same as sender"))
                SecretRow(label: "Password", prompt: "Gmail app password", stored: kindle.hasPassword,
                          save: kindle.savePassword, remove: kindle.removePassword)
            }
            Section {
                LabeledContent("OpenRouter key", value: OpenRouterAccount.shared.hasKey ? "Set" : "Not set")
            } header: {
                Text("Cover art")
            } footer: {
                Text("Optional. Uses the OpenRouter key in Settings > AI. Without one, or if image generation fails, a plain cover is used.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: settingsTabWidth)
        .fixedSize(horizontal: false, vertical: true)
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

/// Listen: speech model and voice, and the pronunciation map.
private struct ListenSettingsView: View {
    @Bindable var preferences: Preferences
    let libraryFolder: URL?

    private var voices: [String] {
        NarrationSettings.voicesByModel.first { $0.model == preferences.narration.model }?.voices ?? []
    }

    var body: some View {
        let n = preferences.narration
        Form {
            Section {
                Picker("Model", selection: Binding(get: { n.model }, set: { m in
                    preferences.narration = NarrationSettings(model: m, voice: NarrationSettings.defaultVoice(for: m))
                })) {
                    ForEach(NarrationSettings.voicesByModel, id: \.model) { Text($0.name).tag($0.model) }
                    if !NarrationSettings.voicesByModel.contains(where: { $0.model == n.model }) { Text(n.model).tag(n.model) }
                }
                Picker("Voice", selection: $preferences.narration.voice) {
                    ForEach(voices, id: \.self) { Text($0.components(separatedBy: ":").first ?? $0).tag($0) }
                    if !voices.contains(n.voice) { Text(n.voice).tag(n.voice) }
                }
                TextField("Voice ID", text: $preferences.narration.voice)
                    .font(.body.monospaced())
            } header: {
                Text("Voice")
            } footer: {
                Text("Any OpenRouter or Gemini speech voice ID can be typed in. Changing the voice re-narrates articles as you listen to them.")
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
                Text("Whole words, any case. Saved as pronunciations.yml in the library (readcast's format), so it syncs. "
                     + "Built-in entries are greyed out; overriding one copies it to your list.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: settingsTabWidth, height: 620)
    }
}

/// Written → Spoken table over the user's pronunciations.yml, with the bundled entries shown greyed out.
private struct PronunciationEditor: View {
    let store: PronunciationStore
    let settings: NarrationSettings

    struct Row: Identifiable, Equatable { let id = UUID(); var written: String; var spoken: String }

    @State private var rows: [Row] = []
    @State private var search = ""
    @State private var loaded = false
    @State private var error: String?
    @State private var previewing: UUID?
    @State private var audio: AVAudioPlayer?

    private var userKeys: Set<String> { Set(rows.map { $0.written.lowercased() }) }
    private func matches(_ w: String, _ s: String) -> Bool {
        search.isEmpty || w.localizedCaseInsensitiveContains(search) || s.localizedCaseInsensitiveContains(search)
    }
    private var bundled: [(String, String)] {
        PronunciationStore.bundled.filter { !userKeys.contains($0.key.lowercased()) && matches($0.key, $0.value) }
            .sorted { $0.key.lowercased() < $1.key.lowercased() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Search", text: $search, prompt: Text("Search pronunciations"))
                Button { rows.insert(Row(written: "", spoken: ""), at: 0); search = "" } label: { Label("Add", systemImage: "plus") }
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Written").font(.caption).foregroundStyle(.secondary)
                    Text("Spoken").font(.caption).foregroundStyle(.secondary)
                    Color.clear.frame(width: 1, height: 1)
                }
                ForEach($rows) { $row in
                    if matches(row.written, row.spoken) || row.written.isEmpty {
                        GridRow {
                            TextField("Written", text: $row.written, prompt: Text("beehiiv")).labelsHidden()
                            TextField("Spoken", text: $row.spoken, prompt: Text("beehive")).labelsHidden()
                            HStack(spacing: 4) {
                                previewButton(row.id, row.spoken)
                                Button { rows.removeAll { $0.id == row.id } } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless).help("Remove")
                            }
                        }
                    }
                }
                ForEach(bundled, id: \.0) { w, s in
                    GridRow {
                        Text(w).foregroundStyle(.tertiary)
                        Text(s).foregroundStyle(.tertiary)
                        HStack(spacing: 4) {
                            previewButton(nil, s)
                            Button("Override") { rows.insert(Row(written: w, spoken: s), at: 0) }
                                .buttonStyle(.borderless).font(.caption)
                        }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(Ayu.red).font(.caption) }
        }
        .onAppear {
            guard !loaded else { return }
            rows = store.load().sorted { $0.key.lowercased() < $1.key.lowercased() }.map { Row(written: $0.key, spoken: $0.value) }
            loaded = true
        }
        .onChange(of: rows) { save() }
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

    private func previewButton(_ id: UUID?, _ spoken: String) -> some View {
        Button { preview(id, spoken) } label: {
            if previewing == id && previewing != nil { ProgressView().controlSize(.mini) } else { Image(systemName: "play.circle") }
        }
        .buttonStyle(.borderless)
        .disabled(spoken.trimmingCharacters(in: .whitespaces).isEmpty || !hasSpeechKey)
        .help(hasSpeechKey ? "Hear it in the current voice" : "Add a \(settings.provider.displayName) key to preview")
    }

    private func preview(_ id: UUID?, _ spoken: String) {
        previewing = id ?? UUID()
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
